-- =====================================================================
--  Gestión de usuarios (ejecutar en SQL Editor)
--
--  1) Crear el usuario en: Authentication → Users → Add user → Create new user
--     (correo + contraseña, marcar "Auto Confirm User").
--  2) Asignarle nombre y rol aquí:
-- =====================================================================

-- Hacer administrador:
update public.profiles set role = 'admin', full_name = 'Nombre Apellido'
where email = 'admin@empresa.cl';

-- Técnico (puede sacar/importar fotos y crear subcarpetas):
update public.profiles set role = 'tecnico', full_name = 'Juan Pérez'
where email = 'jperez@empresa.cl';

-- Visualizador (solo ve y exporta):
update public.profiles set role = 'visor', full_name = 'Supervisor'
where email = 'supervisor@empresa.cl';

-- Desactivar a alguien (pierde acceso en su próxima sincronización):
update public.profiles set active = false where email = 'exempleado@empresa.cl';

-- Ver usuarios:
select email, full_name, role, active from public.profiles order by role, email;

-- Auditoría reciente:
select created_at, user_name, action, entity, details
from public.audit_log order by created_at desc limit 200;
