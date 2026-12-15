# NC Energy Fotos · v1.4

App móvil (Android + iPhone) para registrar **fotografías por proyecto** en
terreno, sin pagar nada: las fotos se guardan en cada celular y, desde la
v1.4, también en la **nube gratuita de Supabase (1 GB)** para que todo el
equipo vea las mismas fotos. Ver [Fotos en la nube](#fotos-en-la-nube-v14).

- **Flutter / Dart**: un solo código para Android e iOS, con interfaz fluida.
- **SQLite local**: la app funciona 100 % sin conexión.
- **Supabase**: usuarios, roles, proyectos compartidos y fotos en la nube (plan gratis).
- **Exportación ZIP**: carpeta del proyecto → subcarpetas → fotos + reporte CSV.
- **Servidor Wi-Fi local**: el PC descarga los ZIP desde el navegador, con PIN.
- **Importar ZIP**: junta en tu celular las fotos de otro técnico, en el mismo
  proyecto y con sus subcarpetas.

---

## 1. Cómo funciona (arquitectura)

```
┌──────────── Celular (Android / iPhone) ─────────────┐        ┌──── Supabase (gratis) ────┐
│                                                     │        │  Auth (usuarios)          │
│  UI Flutter                                         │        │  profiles  (rol)          │
│    │                                                │  sync  │  projects                 │
│  Servicios (fotos, export, import, sync, wifi)      │◀──────▶│  folders                  │
│    │                     │                          │ (solo  │  photos  (SOLO cabecera:  │
│  SQLite local       Carpeta privada de la app       │  meta- │   fecha, GPS, autor, nota,│
│  (fuente de verdad)  └─ photos/<proyecto>/*.jpg     │  datos)│   SHA-256… sin imagen)    │
│                                                     │        │  audit_log                │
│  Servidor Wi-Fi (solo mientras la pantalla abierta) │        └───────────────────────────┘
└───────────────▲─────────────────────────────────────┘
                │ http://192.168.x.x:8080  + PIN
          ┌─────┴─────┐
          │ PC (navegador) → descarga ZIP │
          └───────────┘
```

**Regla clave:** la imagen nunca sube a internet. Supabase solo sabe que *existe*
una foto (quién la tomó, cuándo, dónde, en qué carpeta). Así:

- Todos ven los mismos proyectos y subcarpetas.
- Cada proyecto muestra “**+N fotos en otros equipos**”, para saber a quién pedirle el ZIP.
- El almacenamiento usado en Supabase es mínimo (miles de fotos ≈ pocos MB de
  texto). El plan gratuito incluye 500 MB de base de datos.

### Sincronización (offline-first)
1. Todo se guarda primero en SQLite (funciona sin señal en terreno).
2. Cada cambio queda marcado como *pendiente* (icono de nube con número).
3. Cuando hay internet: **sube** los pendientes y **baja** lo que cambió
   (usando `updated_at` que fija el servidor, no el reloj del celular).
4. Se sincroniza al abrir la app, al recuperar conexión, cada 5 min, al
   deslizar hacia abajo y tras cada cambio.

---

## 2. Servidor Wi-Fi local (“Pasar al PC”)

**No necesitas dominio, VPS ni pagar nada.** El servidor corre **dentro del
celular** y solo existe mientras la pantalla “Pasar al PC (Wi-Fi)” está abierta.

1. Celular y PC en la **misma red Wi-Fi** (o: activa el *hotspot* del celular y
   conecta el PC a él; funciona incluso sin internet, en terreno).
2. En la app: menú ⋮ → **Pasar al PC (Wi-Fi)** → **Encender servidor**.
3. La app muestra una dirección (ej. `http://192.168.1.34:8080`) y un **PIN de
   6 dígitos**.
4. En el PC, abre esa dirección en Chrome/Edge, ingresa el PIN y descarga el
   ZIP de cada proyecto (o ve las fotos una a una).

**Seguridad del servidor:**

| Medida | Detalle |
|---|---|
| PIN aleatorio | Nuevo cada vez que se enciende (6 dígitos, generador criptográfico). |
| Anti fuerza bruta | 5 PIN incorrectos → bloqueo de 5 minutos. |
| Sesión | Cookie aleatoria `HttpOnly` + `SameSite=Strict`, se invalida al apagar. |
| Solo red local | Rechaza conexiones de IPs públicas. Nadie desde internet puede entrar. |
| Auto-apagado | Al salir de la pantalla o tras 15 min sin uso. |
| Cabeceras | `no-store`, `X-Frame-Options`, CSP, sin referrer. |

> ¿Por qué HTTP y no HTTPS? En una red local sin dominio, un certificado HTTPS
> sería autofirmado y el navegador mostraría una alerta roja que confunde a los
> usuarios. El riesgo es bajo (red local + PIN + tiempo limitado). Si la red Wi-Fi
> es pública/compartida, usa el **hotspot del celular**.

**¿Y si quiero un servidor permanente?** Eso sería la fase 2: un PC de la oficina
con una app de escritorio (Flutter también compila para Windows) que reciba los
ZIP automáticamente. No requiere VPS mientras esté en la misma red.

---

## 3. Exportar e importar ZIP

### Estructura del ZIP
```
OT-2026-015_Subestacion_Norte_20261209-1530.zip
└── OT-2026-015_Subestacion_Norte/
    ├── OT-2026-015_20261209-143210_jperez_a1b2c3d4.jpg   ← fotos de la raíz
    ├── Tramo_1/
    │   └── Poste_15/                  ← subcarpetas anidadas
    ├── reporte_fotos.csv              ← se abre en Excel (fecha, autor, GPS, nota, SHA-256…)
    └── _ncenergy_manifest.json        ← permite re-importar en otro celular
```

> Se usa **ZIP** y no RAR: RAR es un formato propietario (crear `.rar` requiere
> licencia de WinRAR), mientras que ZIP se abre nativamente en Windows y macOS.

### Importar el ZIP de otra persona — ¿cómo sabe a qué proyecto va?
El `_ncenergy_manifest.json` contiene el **id del proyecto** (el mismo en
Supabase para todos) y el **id de cada foto y subcarpeta**.

| Caso | Qué hace la app |
|---|---|
| Destino = **mismo proyecto** (lo normal) | Lo preselecciona solo. Conserva ids de fotos y subcarpetas: las fotos que figuraban como “en otros equipos” pasan a estar en tu celular. No se duplica nada en Supabase. |
| Destino = **otro proyecto** (lo eliges) | Las subcarpetas se emparejan **por nombre** (se crean si no existen) y las fotos reciben ids nuevos. |
| El proyecto aún no está en tu celular | Se crea desde el manifest (mismo id). |
| **Foto repetida** | Se omite (mismo id o misma imagen por SHA-256). Puedes importar el mismo ZIP dos veces sin problema. |
| **Foto alterada** | Si el SHA-256 no coincide con el manifest, NO se importa (evidencia íntegra). |
| ZIP genérico (no hecho por la app) | Importa todas las imágenes; las carpetas del ZIP (también anidadas) pasan a ser subcarpetas. |

Para recibir el ZIP: WhatsApp, correo, Drive, AirDrop / Quick Share, cable…
luego menú ⋮ → **Importar ZIP**.

---

## 4. Usuarios y roles

| Rol | Puede |
|---|---|
| **Administrador** | Todo: crear/editar/archivar proyectos, editar cualquier foto. |
| **Técnico** | Tomar e importar fotos, crear subcarpetas, editar/borrar **sus** fotos. |
| **Visualizador** | Ver y exportar. |

Los permisos se aplican **en el servidor** (Row Level Security de Postgres), no
solo en la app: aunque alguien extraiga la llave pública de la app, no puede
saltarse su rol.

**Gestión desde la app (v1.6):** el administrador crea, edita, desactiva y
elimina usuarios en *Ajustes → Usuarios y permisos*, y ahí también da o quita
Google Drive a los técnicos. Lo hace la Edge Function `users`
(`supabase/functions/users`), que solo responde a un administrador activo y usa
la llave de servicio del lado del servidor. Al eliminar a alguien que ya tiene
fotos o actividad, su cuenta queda bloqueada y oculta (para conservar su nombre
en el historial); si no tiene nada, se borra por completo.

---

## 5. Puesta en marcha

### 5.1 Supabase (una vez, ~10 minutos)
1. Crea una cuenta y un proyecto gratis en <https://supabase.com>.
2. **SQL Editor** → pega y ejecuta [`supabase/schema.sql`](supabase/schema.sql).
3. **Authentication → Sign In / Providers → Email**: desactiva
   **“Allow new users to sign up”** (solo el admin crea cuentas).
4. **Authentication → Users → Add user**: crea tu usuario (marca *Auto Confirm*).
5. En SQL Editor, hazte admin (ver [`supabase/admin_users.sql`](supabase/admin_users.sql)):
   ```sql
   update public.profiles set role = 'admin', full_name = 'Tu Nombre' where email = 'tu@correo.cl';
   ```
6. **Project Settings → API**: copia la *Project URL* y la *Publishable key*.

> ⚠️ Plan gratuito: Supabase **pausa** el proyecto tras ~7 días **sin ningún
> uso**. Con la app en uso diario no pasa; si ocurre, se reactiva con un clic en
> el panel. Las fotos no se pierden nunca (están en los celulares).

### 5.2 Compilar la app
Requisitos: [Flutter](https://docs.flutter.dev/get-started/install) 3.50+,
Android Studio (Android) y/o Xcode en un Mac (iPhone).

```bash
cp env.example.json env.json      # y pega tu URL y llave
flutter pub get
flutter run --dart-define-from-file=env.json            # en un celular conectado
flutter build apk --release --dart-define-from-file=env.json   # APK Android
flutter build ipa --release --dart-define-from-file=env.json   # iPhone (requiere Mac + cuenta Apple Developer)
```

Distribución sin tiendas: en Android puedes instalar el APK directamente. En
iPhone se necesita TestFlight o una cuenta Apple Developer (USD 99/año).

### 5.3 Instalación y actualizaciones automáticas (sin compilar en tu PC)
GitHub compila y publica la app solo, con **GitHub Actions** (`.github/workflows/release.yml`).

- **Página de descarga:** <https://josebustamantem.github.io/NcEnergyPhotos/>, con botón de descarga, instrucciones y QR.
- **Link directo al APK más reciente:**
  `https://github.com/JoseBustamanteM/NcEnergyPhotos/releases/latest/download/NcEnergyFotos.apk`

**Para publicar una versión nueva:**
1. Sube `version:` en `pubspec.yaml` (ej. `1.0.0+1` → `1.0.1+1`).
2. Agrega una sección `## v1.0.1` en `CHANGELOG.md` con los cambios.
3. Haz push a la rama principal.

GitHub corre las pruebas, compila el APK firmado y crea la Release `v1.0.1`. Las
apps instaladas lo detectan al abrirse y muestran **“Nueva versión disponible”**.
La app verifica el SHA-256 de la descarga, y Android exige la misma firma.

**Configuración inicial (una vez):**
- *Settings → Secrets and variables → Actions*: `ANDROID_KEYSTORE_BASE64`,
  `ANDROID_KEYSTORE_PASSWORD`, `SUPABASE_URL`, `SUPABASE_KEY`.
- *Settings → Pages → Source*: **GitHub Actions**.

> ⚠️ Guarda en un lugar seguro la llave de firma (`ncenergy-release.jks`) y su
> contraseña. **Si se pierde, las apps instaladas no podrán actualizarse** y habrá
> que desinstalar y volver a instalar (perdiendo las fotos no exportadas).

### 5.4 Pruebas automáticas
```bash
flutter test     # exportación/importación entre 2 "celulares", integridad, servidor Wi-Fi con PIN, etc.
flutter analyze
```

---

## 6. Seguridad y robustez (lo que ya incluye la v1.0)

- Sesión guardada **cifrada** en Keychain (iOS) / Keystore (Android).
- Bloqueo opcional con **huella / Face ID** al abrir y tras N minutos en segundo plano.
- Usuario desactivado por el admin → pierde acceso en la siguiente sincronización.
- Fotos en la **carpeta privada** de la app: no aparecen en la galería y **no se
  pide permiso de almacenamiento**. La cámara se abre con la app del sistema, así
  que en Android tampoco hace falta pedir permiso de cámara.
- Escritura **atómica** (archivo temporal + renombrar): una foto nunca queda a medias.
- Si Android cierra la app con la cámara abierta, la foto se **recupera** al volver.
- **SHA-256** por foto (en Supabase, CSV y manifest) para demostrar integridad.
- **Papelera** 20 días; borrado lógico sincronizado. Al vencer se borra del teléfono y de la nube.
- **Auditoría**: crear, editar, exportar, importar, borrar… (local + Supabase).
- `allowBackup=false` en Android (no se copian datos a respaldos de Google).
- Protección contra ZIP maliciosos al importar (rutas fuera de carpeta, tamaño máximo).
- Marca de agua opcional (proyecto, fecha, usuario, GPS) impresa en la foto.
- Aviso de “**N sin exportar**” por proyecto.

> **Importante para los usuarios:** si se **desinstala la app, se borran sus
> fotos**. Exporten periódicamente (la app muestra cuántas faltan por exportar).

---

## Fotos en la nube (v1.4)

- Cada foto se guarda en el teléfono y se sube en segundo plano (original +
  miniatura) al bucket privado `photos` de Supabase Storage
  (`<proyecto>/<foto>.jpg` y `<proyecto>/<foto>.thumb.jpg`).
- Los demás celulares bajan solo la **miniatura**; el original se baja al
  abrir la foto, al exportar o con ⋮ › "Descargar fotos de la nube".
- **Medidor** (Inicio, Pendientes y Ajustes): plan gratis de 1 GB (≈ 2.400
  fotos). Aviso al 80 %; al 97 % ya no se sube (el servidor también lo
  bloquea) y las fotos esperan en el teléfono hasta que se libere espacio.
- Para liberar espacio: exportar el ZIP y **eliminar el proyecto**. Sus fotos
  van a la Papelera de todos y a los **20 días** se borran del teléfono y de
  la nube. Exportar nunca borra nada.
- Borrar definitivamente algo que está en la nube: solo el admin (o
  automático al vencer los 20 días).
- Opción "Subir fotos solo con Wi-Fi" en Ajustes.
- Reglas de acceso (RLS) en `supabase/schema.sql`, sección v1.4.

---

## Exportar a Google Drive (v1.5)

El admin conecta **su** Google Drive (Gmail) una sola vez; luego él y los
técnicos que habilite exportan con "Exportar → Google Drive", sin iniciar
sesión en Google. Queda: `NC Energy Fotos / CÓDIGO - Nombre / subcarpetas / fotos`
+ `reporte_fotos.csv`. Exportar de nuevo solo sube lo nuevo.

- Edge Function `supabase/functions/drive` guarda el permiso de Google en
  `drive_config` (solo la lee la función) y entrega al teléfono una URL de
  subida de Google: el teléfono nunca ve las llaves.
- Permiso mínimo `drive.file`: la app solo ve lo que ella creó en el Drive.
- Admin: Ajustes → Google Drive → Conectar / "Quién puede exportar a Drive".

Configuración (una vez):
1. https://console.cloud.google.com → nuevo proyecto "NC Energy Fotos".
2. APIs y servicios → Biblioteca → habilitar **Google Drive API**.
3. Google Auth Platform → Marca: nombre "NC Energy Fotos", correo de soporte.
   Público: **Externo**, y luego **Publicar app** (en "Prueba" la conexión
   vence cada 7 días). No requiere verificación: los permisos no son sensibles.
4. Clientes → Crear cliente → **Aplicación web** → URI de redireccionamiento:
   `https://qotekclcyuhndlwhjpbl.supabase.co/functions/v1/drive/callback`
5. Supabase → Edge Functions → Secrets: `GOOGLE_CLIENT_ID` y `GOOGLE_CLIENT_SECRET`.
6. Desplegar: `supabase functions deploy drive --no-verify-jwt`.

---

## 7. Estructura del código

```
lib/
├── main.dart                     arranque, Supabase, inyección de dependencias
├── config.dart                   llaves (vía --dart-define) y constantes
├── models/                       Project, Folder, Photo, Profile
├── data/local_db.dart            SQLite: esquema y consultas
├── services/
│   ├── auth_service.dart         login, perfil/rol, modo offline
│   ├── sync_service.dart         push/pull de metadatos con Supabase
│   ├── cloud_service.dart        fotos en la nube: subir, miniaturas, borrar, medidor
│   ├── drive_service.dart        exportar al Google Drive del admin
│   ├── photo_service.dart        proyectos, subcarpetas, fotos, papelera, GPS
│   ├── image_processing.dart     redimensionar, marca de agua, SHA-256 (en isolate)
│   ├── export_service.dart       ZIP + CSV + manifest
│   ├── import_service.dart       análisis e importación de ZIP
│   ├── wifi_server_service.dart  servidor HTTP local con PIN
│   ├── settings_service.dart     ajustes del usuario
│   └── …
├── ui/screens/                   pantallas
└── utils/                        nombres de archivo seguros, CSV, formatos
supabase/schema.sql               tablas + RLS (seguridad por rol)
test/                             pruebas automáticas
```

---

## 8. Próximas versiones (ideas)

- **1.1** — Checklist de fotos obligatorias por tipo de trabajo; reporte PDF con miniaturas.
- **1.2** — Envío celular→celular por Wi-Fi (sin WhatsApp); importar desde el navegador del PC.
- **1.3** — Mapa de fotos por GPS; búsqueda global.
- **2.0** — App de escritorio (Windows) que recibe y ordena los ZIP; o sincronización
  opcional de imágenes al OneDrive/Google Drive que la empresa ya paga.
