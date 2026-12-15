// Edge Function "users": el administrador gestiona usuarios desde la app.
// Crear, cambiar rol/permisos, desactivar, cambiar contraseña y eliminar.
// Solo responde a usuarios con rol admin activos.
// Despliegue: supabase functions deploy users --no-verify-jwt
import { createClient } from "npm:@supabase/supabase-js@2";

const db = createClient(Deno.env.get("SUPABASE_URL")!, Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!, {
  auth: { persistSession: false },
});

const ROLES = ["admin", "tecnico", "visor"];
const BANNED = "876000h"; // ~100 años: no puede iniciar sesión

class HttpError extends Error {
  constructor(public status: number, message: string) {
    super(message);
  }
}

const json = (body: unknown, status = 200) =>
  new Response(JSON.stringify(body), { status, headers: { "content-type": "application/json" } });

Deno.serve(async (req) => {
  let action: string | null = null;
  let adminId: string | null = null;
  try {
    if (req.method !== "POST") throw new HttpError(405, "Método no permitido");
    const body = await req.json().catch(() => ({}));
    action = typeof body.action === "string" ? body.action : null;
    adminId = await requireAdmin(req);
    const out = await handle(adminId, body);
    if (action !== "list") await log(200, action, adminId, body.id ?? body.email ?? null);
    return json(out);
  } catch (e) {
    const status = e instanceof HttpError ? e.status : 500;
    const message = e instanceof Error ? e.message : String(e);
    console.error(e);
    await log(status, action, adminId, message);
    return json({ error: message }, status);
  }
});

async function requireAdmin(req: Request): Promise<string> {
  const jwt = (req.headers.get("authorization") ?? "").replace(/^Bearer\s+/i, "");
  if (!jwt) throw new HttpError(401, "Sin sesión");
  const { data, error } = await db.auth.getUser(jwt);
  if (error || !data.user) throw new HttpError(401, "Sesión inválida");
  const { data: p } = await db.from("profiles").select("role, active").eq("id", data.user.id).maybeSingle();
  if (!p || !p.active || p.role !== "admin") throw new HttpError(403, "Solo el administrador gestiona usuarios");
  return data.user.id;
}

// deno-lint-ignore no-explicit-any
async function handle(adminId: string, b: any) {
  switch (b.action) {
    case "list":
      return { users: await list() };

    case "create": {
      const email = String(b.email ?? "").trim().toLowerCase();
      const fullName = String(b.full_name ?? "").trim();
      const password = String(b.password ?? "");
      const role = String(b.role ?? "tecnico");
      if (!/^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(email)) throw new HttpError(400, "Correo no válido");
      if (!fullName) throw new HttpError(400, "Falta el nombre");
      if (password.length < 8) throw new HttpError(400, "La contraseña debe tener al menos 8 caracteres");
      if (!ROLES.includes(role)) throw new HttpError(400, "Rol no válido");
      const { data, error } = await db.auth.admin.createUser({
        email,
        password,
        email_confirm: true, // sin correo de confirmación: entra al tiro
        user_metadata: { full_name: fullName },
      });
      if (error || !data.user) {
        const m = (error?.message ?? "").toLowerCase();
        if (m.includes("already") || m.includes("registered") || m.includes("exists")) {
          throw new HttpError(409, "Ya existe un usuario con ese correo");
        }
        throw new HttpError(400, error?.message ?? "No se pudo crear");
      }
      await must(db.from("profiles").upsert({
        id: data.user.id,
        email,
        full_name: fullName,
        role,
        active: true,
        // Visualizador solo mira: nunca exporta a Drive.
        can_drive: role === "tecnico" && b.can_drive === true,
        deleted_at: null,
      }));
      return { id: data.user.id };
    }

    case "update": {
      const id = String(b.id ?? "");
      const patch: Record<string, unknown> = {};
      if (typeof b.full_name === "string" && b.full_name.trim()) patch.full_name = b.full_name.trim();
      if (typeof b.role === "string") {
        if (!ROLES.includes(b.role)) throw new HttpError(400, "Rol no válido");
        patch.role = b.role;
      }
      if (typeof b.can_drive === "boolean") patch.can_drive = b.can_drive;
      if (patch.role === "visor") patch.can_drive = false;
      if (typeof b.active === "boolean") patch.active = b.active;
      if (id === adminId && (patch.active === false || (patch.role && patch.role !== "admin"))) {
        throw new HttpError(400, "No puedes quitarte a ti mismo el rol de administrador ni desactivarte");
      }
      if (patch.role && patch.role !== "admin" || patch.active === false) await ensureAnotherAdmin(id);
      await must(db.from("profiles").update(patch).eq("id", id));
      if (typeof b.active === "boolean") {
        await db.auth.admin.updateUserById(id, { ban_duration: b.active ? "none" : BANNED });
      }
      return { ok: true };
    }

    case "set_password": {
      const id = String(b.id ?? "");
      const password = String(b.password ?? "");
      if (password.length < 8) throw new HttpError(400, "La contraseña debe tener al menos 8 caracteres");
      const { error } = await db.auth.admin.updateUserById(id, { password });
      if (error) throw new HttpError(400, error.message);
      return { ok: true };
    }

    case "delete": {
      const id = String(b.id ?? "");
      if (id === adminId) throw new HttpError(400, "No puedes eliminar tu propia cuenta");
      await ensureAnotherAdmin(id);
      // Si tiene fotos, proyectos o actividad, se conserva el nombre en ese
      // historial: se bloquea y se oculta. Si no, se borra por completo.
      const used = await isReferenced(id);
      if (used) {
        await must(db.from("profiles").update({ active: false, can_drive: false, deleted_at: new Date().toISOString() })
          .eq("id", id));
        await db.auth.admin.updateUserById(id, { ban_duration: BANNED });
        return { ok: true, mode: "blocked" };
      }
      const { error } = await db.auth.admin.deleteUser(id);
      if (error) throw new HttpError(400, error.message);
      return { ok: true, mode: "deleted" };
    }

    default:
      throw new HttpError(400, "Acción desconocida");
  }
}

async function list() {
  const { data: profiles, error } = await db.from("profiles")
    .select("id, email, full_name, role, active, can_drive, created_at")
    .is("deleted_at", null).order("full_name");
  if (error) throw new Error(error.message);
  const last = new Map<string, string | null>();
  for (let page = 1; page < 20; page++) {
    const { data } = await db.auth.admin.listUsers({ page, perPage: 200 });
    for (const u of data?.users ?? []) last.set(u.id, u.last_sign_in_at ?? null);
    if (!data || data.users.length < 200) break;
  }
  return (profiles ?? []).map((p) => ({ ...p, last_sign_in_at: last.get(p.id) ?? null }));
}

async function ensureAnotherAdmin(id: string) {
  const { data } = await db.from("profiles").select("id").eq("role", "admin").eq("active", true).is("deleted_at", null);
  const others = (data ?? []).filter((r) => r.id !== id);
  const { data: target } = await db.from("profiles").select("role").eq("id", id).maybeSingle();
  if (target?.role === "admin" && others.length === 0) {
    throw new HttpError(400, "Debe quedar al menos un administrador activo");
  }
}

async function isReferenced(id: string): Promise<boolean> {
  const checks: [string, string][] = [
    ["photos", "author_id"],
    ["projects", "created_by"],
    ["folders", "created_by"],
    ["audit_log", "user_id"],
    ["drive_config", "connected_by"],
  ];
  for (const [table, col] of checks) {
    const { count } = await db.from(table).select("*", { count: "exact", head: true }).eq(col, id);
    if ((count ?? 0) > 0) return true;
  }
  return false;
}

async function log(status: number, action: string | null, userId: string | null, message: string | null) {
  try {
    await db.from("drive_log").insert({ status, action: `users:${action}`, user_id: userId, message: message?.slice(0, 300) });
  } catch (_) {
    // nunca rompe la respuesta
  }
}

// deno-lint-ignore no-explicit-any
async function must(q: PromiseLike<{ error: any }>) {
  const { error } = await q;
  if (error) throw new Error(error.message);
}
