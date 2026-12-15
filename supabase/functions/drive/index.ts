// Edge Function "drive": exporta fotos al Google Drive del administrador.
//
// - El admin conecta su Drive una vez (OAuth). El refresh token queda en
//   public.drive_config, que solo lee esta función (service role).
// - Un usuario con permiso (admin o profiles.can_drive) pide aquí una "URL de
//   subida" de Google y el teléfono envía directo los bytes: nunca ve las
//   llaves de Google ni inicia sesión.
// - Alcance mínimo "drive.file": la app solo ve los archivos que ella creó.
//
// Secretos (Supabase → Edge Functions → Secrets): GOOGLE_CLIENT_ID, GOOGLE_CLIENT_SECRET.
// Despliegue: supabase functions deploy drive --no-verify-jwt
import { createClient, type SupabaseClient } from "npm:@supabase/supabase-js@2";

const SUPABASE_URL = Deno.env.get("SUPABASE_URL")!;
const SERVICE_KEY = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!;
const CLIENT_ID = Deno.env.get("GOOGLE_CLIENT_ID") ?? "";
const CLIENT_SECRET = Deno.env.get("GOOGLE_CLIENT_SECRET") ?? "";
const REDIRECT_URI = `${SUPABASE_URL}/functions/v1/drive/callback`;
const DONE_PAGE = "https://josebustamantem.github.io/NcEnergyPhotos/drive.html";
// Un solo permiso: así Google muestra solo "Permitir", sin casillas para marcar.
// El correo se obtiene desde Drive (about.get funciona con drive.file).
const SCOPES = "https://www.googleapis.com/auth/drive.file";
const ROOT_NAME = "NC Energy Fotos";
const FOLDER_MIME = "application/vnd.google-apps.folder";

const db = createClient(SUPABASE_URL, SERVICE_KEY, { auth: { persistSession: false } });

class HttpError extends Error {
  constructor(public status: number, message: string) {
    super(message);
  }
}

const json = (body: unknown, status = 200) =>
  new Response(JSON.stringify(body), { status, headers: { "content-type": "application/json" } });

Deno.serve(async (req) => {
  let action: string | null = null;
  let userId: string | null = null;
  try {
    const url = new URL(req.url);
    if (req.method === "GET" && url.pathname.endsWith("/callback")) {
      action = "callback";
      const res = await callback(url);
      await log(res.status, action, null, res.headers.get("location"));
      return res;
    }
    if (req.method !== "POST") throw new HttpError(405, "Método no permitido");
    const body = await req.json().catch(() => ({}));
    action = typeof body.action === "string" ? body.action : null;
    const user = await currentUser(req);
    userId = user.id;
    const out = await handle(user, body);
    if (action !== "uploaded" && action !== "upload_urls") await log(200, action, userId, null);
    return json(out);
  } catch (e) {
    const status = e instanceof HttpError ? e.status : 500;
    const message = e instanceof Error ? e.message : String(e);
    console.error(e);
    await log(status, action, userId, message);
    return json({ error: message }, status);
  }
});

/** Registro breve para diagnóstico (tabla drive_log, solo service role). */
async function log(status: number, action: string | null, userId: string | null, message: string | null) {
  try {
    await db.from("drive_log").insert({ status, action, user_id: userId, message: message?.slice(0, 1000) });
  } catch (_) {
    // el registro nunca debe romper la respuesta
  }
}

// ------------------------------------------------------------------ usuario
type User = { id: string; isAdmin: boolean; canUse: boolean };

async function currentUser(req: Request): Promise<User> {
  const jwt = (req.headers.get("authorization") ?? "").replace(/^Bearer\s+/i, "");
  if (!jwt) throw new HttpError(401, "Sin sesión");
  const { data, error } = await db.auth.getUser(jwt);
  if (error || !data.user) throw new HttpError(401, `Sesión inválida: ${error?.message ?? "sin usuario"}`);
  const { data: p } = await db.from("profiles").select("role, active, can_drive").eq("id", data.user.id)
    .maybeSingle();
  if (!p || !p.active) throw new HttpError(403, "Usuario inactivo");
  const isAdmin = p.role === "admin";
  return { id: data.user.id, isAdmin, canUse: isAdmin || p.can_drive === true };
}

// ------------------------------------------------------------------ acciones
// deno-lint-ignore no-explicit-any
async function handle(user: User, b: any) {
  switch (b.action) {
    case "status": {
      const cfg = await config();
      return {
        configured: CLIENT_ID !== "" && CLIENT_SECRET !== "",
        connected: !!cfg?.refresh_token,
        email: cfg?.refresh_token ? cfg.email : null,
        can_use: user.canUse,
        root_url: cfg?.root_id ? folderUrl(cfg.root_id) : null,
      };
    }
    case "connect_url": {
      if (!user.isAdmin) throw new HttpError(403, "Solo el administrador conecta Google Drive");
      if (!CLIENT_ID || !CLIENT_SECRET) throw new HttpError(503, "Falta configurar Google (ID y secreto de cliente)");
      const state = crypto.randomUUID() + crypto.randomUUID();
      await db.from("drive_oauth_states").delete().lt("created_at", new Date(Date.now() - 3600e3).toISOString());
      await must(db.from("drive_oauth_states").insert({ state, user_id: user.id }));
      const q = new URLSearchParams({
        client_id: CLIENT_ID,
        redirect_uri: REDIRECT_URI,
        response_type: "code",
        scope: SCOPES,
        access_type: "offline",
        prompt: "consent select_account",
        state,
      });
      return { url: `https://accounts.google.com/o/oauth2/v2/auth?${q}` };
    }
    case "disconnect": {
      if (!user.isAdmin) throw new HttpError(403, "Solo el administrador");
      const cfg = await config();
      if (cfg?.refresh_token) {
        await fetch(`https://oauth2.googleapis.com/revoke?token=${encodeURIComponent(cfg.refresh_token)}`, {
          method: "POST",
        }).catch(() => {});
        await must(db.from("drive_config").update({ refresh_token: "", access_token: null, expires_at: null }).eq("id", 1));
      }
      return { ok: true };
    }
    case "folders":
      return await folders(user, b.items ?? []);
    case "upload_urls":
      return await uploadUrls(user, b.items ?? []);
    case "uploaded":
      return await uploaded(user, b.items ?? []);
    default:
      throw new HttpError(400, "Acción desconocida");
  }
}

type FolderReq = { key: string; name: string; parent_key: string | null; project_id: string };

/** Crea (o renombra/mueve) carpetas en orden: padres primero. */
async function folders(user: User, items: FolderReq[]) {
  if (!user.canUse) throw new HttpError(403, "No tienes permiso para exportar a Drive");
  const token = await accessToken();
  const root = await rootFolder(token);
  const keys = items.map((i) => i.key);
  const known = await itemsByKey([...keys, ...items.map((i) => i.parent_key).filter((k): k is string => !!k)]);
  const out: Record<string, string> = {};
  for (const it of items) {
    const parentId = it.parent_key ? (out[it.parent_key] ?? known.get(it.parent_key)?.drive_id) : root;
    if (!parentId) throw new HttpError(400, `Carpeta padre desconocida: ${it.parent_key}`);
    const name = cleanName(it.name);
    const prev = known.get(it.key);
    let id = prev?.drive_id;
    if (id) {
      const f = await gfetch(token, `https://www.googleapis.com/drive/v3/files/${id}?fields=id,name,trashed,parents`)
        .catch(() => null);
      if (!f || f.trashed) {
        id = undefined;
      } else if (f.name !== name || !(f.parents ?? []).includes(parentId)) {
        const q = new URLSearchParams({ fields: "id" });
        const oldParents = (f.parents ?? []).filter((p: string) => p !== parentId);
        if (!(f.parents ?? []).includes(parentId)) {
          q.set("addParents", parentId);
          if (oldParents.length) q.set("removeParents", oldParents.join(","));
        }
        await gfetch(token, `https://www.googleapis.com/drive/v3/files/${id}?${q}`, {
          method: "PATCH",
          body: JSON.stringify({ name }),
        });
      }
    }
    if (!id) {
      const f = await gfetch(token, "https://www.googleapis.com/drive/v3/files?fields=id", {
        method: "POST",
        body: JSON.stringify({ name, mimeType: FOLDER_MIME, parents: [parentId] }),
      });
      id = f.id as string;
    }
    out[it.key] = id!;
    await must(db.from("drive_items").upsert({
      key: it.key,
      drive_id: id,
      parent_key: it.parent_key,
      project_id: it.project_id,
      name,
      updated_at: new Date().toISOString(),
    }));
  }
  return { ids: out, root_url: folderUrl(root) };
}

type UploadReq = {
  key: string;
  name: string;
  parent_key: string;
  project_id: string;
  mime: string;
  size: number;
  replace?: boolean; // true = actualizar el contenido (reporte CSV)
};

/** Devuelve URLs de subida reanudable de Google (el teléfono hace el PUT). */
async function uploadUrls(user: User, items: UploadReq[]) {
  if (!user.canUse) throw new HttpError(403, "No tienes permiso para exportar a Drive");
  if (items.length > 25) throw new HttpError(400, "Máximo 25 por llamada");
  const token = await accessToken();
  const known = await itemsByKey([...items.map((i) => i.key), ...items.map((i) => i.parent_key)]);
  const out: Record<string, { url?: string; exists?: boolean }> = {};
  for (const it of items) {
    const parentId = known.get(it.parent_key)?.drive_id;
    if (!parentId) throw new HttpError(400, `Carpeta desconocida: ${it.parent_key}`);
    const prev = known.get(it.key);
    if (prev && !it.replace) {
      // Ya está en Drive: solo se mueve si cambió de carpeta.
      if (prev.parent_key !== it.parent_key) {
        const f = await gfetch(token, `https://www.googleapis.com/drive/v3/files/${prev.drive_id}?fields=parents`)
          .catch(() => null);
        if (f) {
          const q = new URLSearchParams({ addParents: parentId, removeParents: (f.parents ?? []).join(","), fields: "id" });
          await gfetch(token, `https://www.googleapis.com/drive/v3/files/${prev.drive_id}?${q}`, {
            method: "PATCH",
            body: "{}",
          });
          await must(db.from("drive_items").update({ parent_key: it.parent_key, updated_at: new Date().toISOString() })
            .eq("key", it.key));
        }
      }
      out[it.key] = { exists: true };
      continue;
    }
    const update = prev && it.replace;
    const target = update
      ? `https://www.googleapis.com/upload/drive/v3/files/${prev!.drive_id}?uploadType=resumable&fields=id`
      : "https://www.googleapis.com/upload/drive/v3/files?uploadType=resumable&fields=id";
    const res = await fetch(target, {
      method: update ? "PATCH" : "POST",
      headers: {
        authorization: `Bearer ${token}`,
        "content-type": "application/json; charset=UTF-8",
        "x-upload-content-type": it.mime,
        "x-upload-content-length": String(it.size),
      },
      body: JSON.stringify(update ? { name: cleanName(it.name) } : { name: cleanName(it.name), parents: [parentId] }),
    });
    if (!res.ok) throw new HttpError(502, `Google rechazó la subida (${res.status}): ${await res.text()}`);
    out[it.key] = { url: res.headers.get("location")! };
  }
  return { items: out };
}

type UploadedReq = { key: string; drive_id: string; parent_key: string; project_id: string; name: string };

async function uploaded(user: User, items: UploadedReq[]) {
  if (!user.canUse) throw new HttpError(403, "No tienes permiso para exportar a Drive");
  const now = new Date().toISOString();
  if (items.length) {
    await must(db.from("drive_items").upsert(items.map((i) => ({
      key: i.key,
      drive_id: i.drive_id,
      parent_key: i.parent_key,
      project_id: i.project_id,
      name: i.name,
      updated_at: now,
    }))));
  }
  return { ok: true };
}

// ------------------------------------------------------------------ OAuth
async function callback(url: URL): Promise<Response> {
  const back = (status: string, msg = "") =>
    Response.redirect(`${DONE_PAGE}?status=${status}${msg ? `&msg=${encodeURIComponent(msg)}` : ""}`, 302);
  const state = url.searchParams.get("state") ?? "";
  const code = url.searchParams.get("code");
  if (url.searchParams.get("error")) return back("cancel");
  const { data: st } = await db.from("drive_oauth_states").select("user_id, created_at").eq("state", state).maybeSingle();
  await db.from("drive_oauth_states").delete().eq("state", state);
  if (!st || !code || Date.now() - Date.parse(st.created_at) > 15 * 60e3) return back("error", "Enlace vencido");

  const res = await fetch("https://oauth2.googleapis.com/token", {
    method: "POST",
    headers: { "content-type": "application/x-www-form-urlencoded" },
    body: new URLSearchParams({
      code,
      client_id: CLIENT_ID,
      client_secret: CLIENT_SECRET,
      redirect_uri: REDIRECT_URI,
      grant_type: "authorization_code",
    }),
  });
  const tok = await res.json();
  if (!res.ok || !tok.refresh_token) return back("error", tok.error_description ?? "Google no entregó permiso permanente");
  if (!String(tok.scope ?? "").includes("drive.file")) return back("error", "nodrive");
  const about = await gfetch(tok.access_token, "https://www.googleapis.com/drive/v3/about?fields=user(emailAddress)");
  const email = String(about.user?.emailAddress ?? "cuenta de Google");

  const prev = await config();
  if (prev && prev.email !== email) {
    // Otra cuenta: las carpetas anteriores no son accesibles.
    await db.from("drive_items").delete().neq("key", "");
  }
  await must(db.from("drive_config").upsert({
    id: 1,
    email,
    refresh_token: tok.refresh_token,
    access_token: tok.access_token,
    expires_at: new Date(Date.now() + (tok.expires_in - 60) * 1000).toISOString(),
    root_id: prev && prev.email === email ? prev.root_id : null,
    connected_by: st.user_id,
    connected_at: new Date().toISOString(),
  }));
  await rootFolder(tok.access_token);
  return back("ok", email);
}

// deno-lint-ignore no-explicit-any
async function config(): Promise<any | null> {
  const { data } = await db.from("drive_config").select("*").eq("id", 1).maybeSingle();
  return data;
}

async function accessToken(): Promise<string> {
  const cfg = await config();
  if (!cfg?.refresh_token) throw new HttpError(409, "Google Drive no está conectado. El administrador debe conectarlo en Ajustes.");
  if (cfg.access_token && cfg.expires_at && Date.parse(cfg.expires_at) > Date.now() + 60e3) return cfg.access_token;
  const res = await fetch("https://oauth2.googleapis.com/token", {
    method: "POST",
    headers: { "content-type": "application/x-www-form-urlencoded" },
    body: new URLSearchParams({
      client_id: CLIENT_ID,
      client_secret: CLIENT_SECRET,
      refresh_token: cfg.refresh_token,
      grant_type: "refresh_token",
    }),
  });
  const tok = await res.json();
  if (!res.ok) {
    if (tok.error === "invalid_grant") {
      await db.from("drive_config").update({ refresh_token: "", access_token: null }).eq("id", 1);
      throw new HttpError(409, "Se perdió la conexión con Google Drive. El administrador debe volver a conectarlo.");
    }
    throw new HttpError(502, `Google: ${tok.error_description ?? tok.error}`);
  }
  await db.from("drive_config").update({
    access_token: tok.access_token,
    expires_at: new Date(Date.now() + (tok.expires_in - 60) * 1000).toISOString(),
  }).eq("id", 1);
  return tok.access_token;
}

/** Carpeta "NC Energy Fotos" en la raíz del Drive del admin. */
async function rootFolder(token: string): Promise<string> {
  const cfg = await config();
  if (cfg?.root_id) {
    const f = await gfetch(token, `https://www.googleapis.com/drive/v3/files/${cfg.root_id}?fields=id,trashed`)
      .catch(() => null);
    if (f && !f.trashed) return cfg.root_id;
    await db.from("drive_items").delete().neq("key", ""); // se borró: rehacer todo
  }
  const f = await gfetch(token, "https://www.googleapis.com/drive/v3/files?fields=id", {
    method: "POST",
    body: JSON.stringify({ name: ROOT_NAME, mimeType: FOLDER_MIME }),
  });
  await db.from("drive_config").update({ root_id: f.id }).eq("id", 1);
  return f.id;
}

// ------------------------------------------------------------------ utils
// deno-lint-ignore no-explicit-any
async function gfetch(token: string, url: string, init: RequestInit = {}): Promise<any> {
  const res = await fetch(url, {
    ...init,
    headers: { authorization: `Bearer ${token}`, "content-type": "application/json", ...(init.headers ?? {}) },
  });
  const text = await res.text();
  if (!res.ok) throw new HttpError(res.status === 404 ? 404 : 502, `Google (${res.status}): ${text}`);
  return text ? JSON.parse(text) : {};
}

type Item = { key: string; drive_id: string; parent_key: string | null };

async function itemsByKey(keys: string[]): Promise<Map<string, Item>> {
  const unique = [...new Set(keys)];
  const map = new Map<string, Item>();
  for (let i = 0; i < unique.length; i += 100) {
    const { data, error } = await db.from("drive_items").select("key, drive_id, parent_key")
      .in("key", unique.slice(i, i + 100));
    if (error) throw new Error(error.message);
    for (const r of data ?? []) map.set(r.key, r);
  }
  return map;
}

// deno-lint-ignore no-explicit-any
async function must(q: PromiseLike<{ error: any }>) {
  const { error } = await q;
  if (error) throw new Error(error.message);
}

function cleanName(n: string) {
  return n.trim().slice(0, 200) || "sin nombre";
}

function folderUrl(id: string) {
  return `https://drive.google.com/drive/folders/${id}`;
}

export type { SupabaseClient };
