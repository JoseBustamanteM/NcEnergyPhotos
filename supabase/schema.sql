-- =====================================================================
--  NC Energy Fotos · Esquema Supabase v1.0
--  Ejecutar completo en: Supabase → SQL Editor → New query → Run
--
--  En Supabase SOLO se guardan metadatos (proyectos, subcarpetas,
--  cabeceras de fotos y auditoría). Las imágenes quedan en los celulares.
-- =====================================================================

-- ---------------------------------------------------------------- Roles
do $$ begin
  create type public.user_role as enum ('admin', 'tecnico', 'visor');
exception when duplicate_object then null; end $$;

-- -------------------------------------------------------------- Perfiles
create table if not exists public.profiles (
  id          uuid primary key references auth.users(id) on delete cascade,
  email       text not null,
  full_name   text not null default '',
  role        public.user_role not null default 'tecnico',
  active      boolean not null default true,
  created_at  timestamptz not null default now(),
  updated_at  timestamptz not null default now()
);

-- Crea el perfil automáticamente al crear un usuario en Authentication.
-- (El rol NO se toma de los metadatos del usuario, por seguridad: el admin
--  lo asigna editando la tabla profiles.)
create or replace function public.handle_new_user()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  insert into public.profiles (id, email, full_name)
  values (new.id, coalesce(new.email, ''), coalesce(new.raw_user_meta_data->>'full_name', ''))
  on conflict (id) do nothing;
  return new;
end $$;

drop trigger if exists on_auth_user_created on auth.users;
create trigger on_auth_user_created
  after insert on auth.users
  for each row execute function public.handle_new_user();

-- Rol del usuario actual (null si está desactivado o no existe).
create or replace function public.my_role()
returns public.user_role language sql stable security definer set search_path = public as $$
  select role from public.profiles where id = auth.uid() and active
$$;

-- ----------------------------------------------- updated_at del servidor
-- La app sincroniza "lo que cambió desde X" usando esta columna, por eso la
-- fija SIEMPRE el servidor (no el reloj del celular).
create or replace function public.set_updated_at()
returns trigger language plpgsql as $$
begin
  new.updated_at := now();
  return new;
end $$;

-- ------------------------------------------------------------- Proyectos
create table if not exists public.projects (
  id           uuid primary key,
  code         text not null,
  name         text not null,
  description  text not null default '',
  client       text not null default '',
  location     text not null default '',
  status       text not null default 'activo' check (status in ('activo','terminado','archivado')),
  created_by   uuid references auth.users(id),
  created_at   timestamptz not null default now(),
  updated_at   timestamptz not null default now(),
  deleted_at   timestamptz
);
create index if not exists projects_updated_at_idx on public.projects (updated_at);
create unique index if not exists projects_code_uq on public.projects (lower(code)) where deleted_at is null;

-- ----------------------------------------------------------- Subcarpetas
create table if not exists public.folders (
  id          uuid primary key,
  project_id  uuid not null references public.projects(id) on delete cascade,
  name        text not null,
  parent_id   uuid, -- carpeta padre (null = raíz). Sin FK: la app tolera padres ausentes.
  created_by  uuid references auth.users(id),
  created_at  timestamptz not null default now(),
  updated_at  timestamptz not null default now(),
  deleted_at  timestamptz
);
-- v1.1: subcarpetas (para bases creadas antes de esta versión)
alter table public.folders add column if not exists parent_id uuid;
create index if not exists folders_updated_at_idx on public.folders (updated_at);
create index if not exists folders_project_idx on public.folders (project_id);

-- ----------------------------------------------------- Cabeceras de fotos
create table if not exists public.photos (
  id           uuid primary key,
  project_id   uuid not null references public.projects(id) on delete cascade,
  folder_id    uuid references public.folders(id) on delete set null,
  file_name    text not null,
  taken_at     timestamptz not null,
  latitude     double precision,
  longitude    double precision,
  accuracy     double precision,
  note         text not null default '',
  tags         text[] not null default '{}',
  sha256       text not null,
  size_bytes   bigint not null,
  width        int,
  height       int,
  author_id    uuid references auth.users(id),
  author_name  text not null default '',
  device_id    text not null default '',
  source       text not null default 'camara',
  created_at   timestamptz not null default now(),
  updated_at   timestamptz not null default now(),
  deleted_at   timestamptz
);
create index if not exists photos_updated_at_idx on public.photos (updated_at);
create index if not exists photos_project_idx on public.photos (project_id);

-- ------------------------------------------------------------ Auditoría
create table if not exists public.audit_log (
  id          uuid primary key,
  user_id     uuid references auth.users(id),
  user_name   text not null default '',
  action      text not null,
  entity      text not null,
  entity_id   text,
  project_id  text,
  details     text not null default '',
  device_id   text not null default '',
  created_at  timestamptz not null,
  received_at timestamptz not null default now()
);
create index if not exists audit_created_idx on public.audit_log (created_at desc);

-- -------------------------------------------------------------- Triggers
drop trigger if exists trg_profiles_updated on public.profiles;
create trigger trg_profiles_updated before insert or update on public.profiles
  for each row execute function public.set_updated_at();
drop trigger if exists trg_projects_updated on public.projects;
create trigger trg_projects_updated before insert or update on public.projects
  for each row execute function public.set_updated_at();
drop trigger if exists trg_folders_updated on public.folders;
create trigger trg_folders_updated before insert or update on public.folders
  for each row execute function public.set_updated_at();
drop trigger if exists trg_photos_updated on public.photos;
create trigger trg_photos_updated before insert or update on public.photos
  for each row execute function public.set_updated_at();

-- ================================================================== RLS
-- Row Level Security: cada usuario solo puede hacer lo que su rol permite,
-- aunque alguien obtenga la "publishable key" de la app.
alter table public.profiles  enable row level security;
alter table public.projects  enable row level security;
alter table public.folders   enable row level security;
alter table public.photos    enable row level security;
alter table public.audit_log enable row level security;

-- Perfiles: todos los usuarios activos ven nombres; solo admin modifica.
drop policy if exists profiles_select on public.profiles;
create policy profiles_select on public.profiles for select to authenticated
  using (id = auth.uid() or public.my_role() is not null);
drop policy if exists profiles_admin_update on public.profiles;
create policy profiles_admin_update on public.profiles for update to authenticated
  using (public.my_role() = 'admin') with check (public.my_role() = 'admin');

-- Proyectos: todos los activos leen; solo admin crea/edita.
drop policy if exists projects_select on public.projects;
create policy projects_select on public.projects for select to authenticated
  using (public.my_role() is not null);
drop policy if exists projects_insert on public.projects;
create policy projects_insert on public.projects for insert to authenticated
  with check (public.my_role() = 'admin');
drop policy if exists projects_update on public.projects;
create policy projects_update on public.projects for update to authenticated
  using (public.my_role() = 'admin') with check (public.my_role() = 'admin');

-- Subcarpetas: admin y técnicos crean/editan.
drop policy if exists folders_select on public.folders;
create policy folders_select on public.folders for select to authenticated
  using (public.my_role() is not null);
drop policy if exists folders_insert on public.folders;
create policy folders_insert on public.folders for insert to authenticated
  with check (public.my_role() in ('admin', 'tecnico'));
drop policy if exists folders_update on public.folders;
create policy folders_update on public.folders for update to authenticated
  using (public.my_role() in ('admin', 'tecnico'))
  with check (public.my_role() in ('admin', 'tecnico'));

-- Fotos: técnicos solo crean/editan las SUYAS; admin todas.
drop policy if exists photos_select on public.photos;
create policy photos_select on public.photos for select to authenticated
  using (public.my_role() is not null);
drop policy if exists photos_insert on public.photos;
create policy photos_insert on public.photos for insert to authenticated
  with check (
    public.my_role() = 'admin'
    or (public.my_role() = 'tecnico' and author_id = auth.uid())
  );
drop policy if exists photos_update on public.photos;
create policy photos_update on public.photos for update to authenticated
  using (
    public.my_role() = 'admin'
    or (public.my_role() = 'tecnico' and author_id = auth.uid())
  )
  with check (
    public.my_role() = 'admin'
    or (public.my_role() = 'tecnico' and author_id = auth.uid())
  );

-- Auditoría: cada uno inserta la suya; solo admin la lee. Nadie la edita.
drop policy if exists audit_insert on public.audit_log;
create policy audit_insert on public.audit_log for insert to authenticated
  with check (user_id = auth.uid() and public.my_role() is not null);
drop policy if exists audit_select on public.audit_log;
create policy audit_select on public.audit_log for select to authenticated
  using (public.my_role() = 'admin');

-- Nadie borra filas físicamente desde la app (todo es borrado lógico).
-- (No se crean políticas DELETE → DELETE queda prohibido.)

-- ============================================================ Permisos
-- Los proyectos nuevos de Supabase NO otorgan permisos automáticos sobre las
-- tablas: hay que darlos explícitamente. Solo a usuarios con sesión
-- ("authenticated"); los anónimos no tienen acceso a nada. Sin DELETE.
-- (Las políticas RLS de arriba siguen restringiendo qué filas ve/cambia cada rol.)
revoke all on public.profiles, public.projects, public.folders, public.photos, public.audit_log from anon;
grant usage on schema public to authenticated;
grant select, update on public.profiles to authenticated;
grant select, insert, update on public.projects, public.folders, public.photos to authenticated;
grant select, insert on public.audit_log to authenticated;
grant execute on function public.my_role() to authenticated;
revoke execute on function public.my_role() from anon, public;

-- ===================================================== v1.4: fotos en la nube
-- Las imágenes se suben a Supabase Storage (bucket privado "photos") para que
-- todos vean las mismas fotos. Plan gratuito: 1 GB. La app muestra un medidor
-- y el servidor rechaza subidas cuando se llega al 97 % (nunca se cobra).
alter table public.photos add column if not exists in_cloud boolean not null default false;

insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('photos', 'photos', false, 8388608, array['image/jpeg'])
on conflict (id) do update
  set public = false, file_size_limit = 8388608, allowed_mime_types = array['image/jpeg'];

-- Espacio usado en la nube (bytes). Lo usa el medidor y el tope de subida.
create or replace function public.cloud_usage()
returns bigint language sql stable security definer set search_path = public, storage as $$
  select coalesce(sum((metadata->>'size')::bigint), 0)::bigint
  from storage.objects where bucket_id = 'photos'
$$;
revoke execute on function public.cloud_usage() from anon, public;
grant execute on function public.cloud_usage() to authenticated;

-- Rutas: <project_id>/<photo_id>.jpg y <project_id>/<photo_id>.thumb.jpg
drop policy if exists photos_cloud_select on storage.objects;
create policy photos_cloud_select on storage.objects for select to authenticated
  using (bucket_id = 'photos' and public.my_role() is not null);

drop policy if exists photos_cloud_insert on storage.objects;
create policy photos_cloud_insert on storage.objects for insert to authenticated
  with check (
    bucket_id = 'photos'
    and public.my_role() in ('admin', 'tecnico')
    and public.cloud_usage() < 970000000
  );

-- Borrar de la nube: solo fotos que están en la papelera (o el admin).
drop policy if exists photos_cloud_delete on storage.objects;
create policy photos_cloud_delete on storage.objects for delete to authenticated
  using (
    bucket_id = 'photos'
    and (
      public.my_role() = 'admin'
      or (
        public.my_role() = 'tecnico'
        and exists (
          select 1 from public.photos p
          where p.id::text = split_part(storage.filename(name), '.', 1)
            and p.deleted_at is not null
        )
      )
    )
  );

-- ===================================================== v1.5: exportar a Google Drive
-- El admin conecta SU Google Drive una vez. Sus llaves quedan en tablas que
-- solo leen las Edge Functions (service role); ningún teléfono las ve. Los
-- usuarios con permiso suben fotos al Drive del admin sin iniciar sesión en
-- Google: la función crea la subida y el teléfono envía solo los bytes.
alter table public.profiles add column if not exists can_drive boolean not null default false;

create table if not exists public.drive_config (
  id            int primary key default 1 check (id = 1),
  email         text not null,
  refresh_token text not null,
  access_token  text,
  expires_at    timestamptz,
  root_id       text,
  connected_by  uuid references public.profiles(id),
  connected_at  timestamptz not null default now()
);
alter table public.drive_config enable row level security;
revoke all on public.drive_config from anon, authenticated;

create table if not exists public.drive_oauth_states (
  state      text primary key,
  user_id    uuid not null,
  created_at timestamptz not null default now()
);
alter table public.drive_oauth_states enable row level security;
revoke all on public.drive_oauth_states from anon, authenticated;

-- Qué carpeta/archivo de Drive corresponde a cada cosa de la app.
-- key: 'p:<project_id>', 'f:<folder_id>', 'ph:<photo_id>', 'csv:<project_id>'
create table if not exists public.drive_items (
  key         text primary key,
  drive_id    text not null,
  parent_key  text,
  project_id  uuid,
  name        text not null default '',
  updated_at  timestamptz not null default now()
);
create index if not exists idx_drive_items_project on public.drive_items(project_id);
alter table public.drive_items enable row level security;
revoke all on public.drive_items from anon;
grant select on public.drive_items to authenticated;
drop policy if exists drive_items_select on public.drive_items;
create policy drive_items_select on public.drive_items for select to authenticated
  using (public.my_role() is not null);

-- Registro de la función "drive" (diagnóstico; solo lo lee el service role).
create table if not exists public.drive_log (
  id      bigserial primary key,
  at      timestamptz not null default now(),
  status  int not null,
  action  text,
  user_id uuid,
  message text
);
alter table public.drive_log enable row level security;
revoke all on public.drive_log from anon, authenticated;

-- La Edge Function "drive" usa el service role: en este proyecto no tiene
-- permisos automáticos sobre las tablas, se dan solo los necesarios.
grant select on public.profiles to service_role;
grant select, insert, update, delete on public.drive_config, public.drive_oauth_states, public.drive_items to service_role;
grant select, insert, delete on public.drive_log to service_role;
grant usage, select on sequence public.drive_log_id_seq to service_role;

-- ===================================================== v1.6: usuarios desde la app
-- La Edge Function "users" (solo admin) crea, edita y elimina usuarios.
-- Eliminar a alguien con fotos/actividad lo bloquea y oculta (deleted_at),
-- conservando su nombre en el historial.
alter table public.profiles add column if not exists deleted_at timestamptz;
grant select, insert, update on public.profiles to service_role;
grant select on public.photos, public.projects, public.folders, public.audit_log to service_role;
