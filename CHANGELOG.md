# Novedades

Cada sección `## vX.Y.Z` se publica como notas de la versión y se muestra en
la app al tocar "Novedades".

## v1.6.1

- Actualizaciones con menos pasos: la app instala la nueva versión con el instalador de Android. Desde la segunda actualización hecha así, en Android 12 o más nuevo puede instalarse sin preguntar.
- Si falta el permiso "Instalar apps desconocidas", la app abre ese ajuste y, al volver, sigue sola con la instalación.

## v1.6.0

- Nuevo en Ajustes: **Usuarios y permisos** (solo administrador). Crea técnicos, visualizadores u otros administradores sin entrar a Supabase.
- Al crear un usuario, la app propone una contraseña y permite copiarla o enviarla junto con el link de descarga.
- Cambiar rol, dar o quitar Google Drive, desactivar o reactivar cuentas, poner una contraseña nueva y eliminar usuarios. Las fotos de un usuario eliminado se conservan con su nombre.

## v1.5.1

- Conectar Google Drive más claro: antes de abrir Google se muestran los pasos, mientras tanto se ve "Esperando que termines en Google…" y al volver avisa si quedó conectado.
- Google ya no muestra casillas de permisos: la app pide un solo permiso (guardar en Drive), así no se puede quedar sin marcar.

## v1.5.0

Exportar a Google Drive, sin que los técnicos inicien sesión en Google.

- Al exportar un proyecto ahora eliges: **Google Drive** o **Archivo ZIP**.
- En Drive quedan carpetas con las fotos sueltas: NC Energy Fotos / Proyecto / subcarpetas / fotos, más el reporte CSV.
- Exportar de nuevo solo sube las fotos nuevas; si moviste una foto de carpeta, también se mueve en Drive.
- Admin: Ajustes → Google Drive → Conectar (una sola vez) y "Quién puede exportar a Drive" para habilitar técnicos.
- La app solo puede ver lo que ella misma crea en el Drive; el resto de tu Drive queda fuera de su alcance.

## v1.4.1

- Inicio más limpio: se quitó el título "¿Dónde trabajas hoy?"; los proyectos quedan más arriba.

## v1.4.0

Fotos en la nube: todo el equipo ve las mismas fotos, sin pagar nada.

- Cada foto se guarda en el teléfono y se sube sola a la nube gratuita (1 GB, unas 2.400 fotos).
- Las fotos de los compañeros aparecen en cada carpeta con un iconito de nube; al abrirlas se bajan completas.
- Medidor "Nube: X MB de 1 GB" en Inicio, Pendientes y Ajustes. Avisa cuando queda poco; si se llena, las fotos esperan en el teléfono hasta liberar espacio (exportar y eliminar proyectos terminados).
- Al eliminar un proyecto sus fotos quedan 20 días en la Papelera por si fue un error; después se borran del teléfono y de la nube. Exportar no borra nada.
- Al exportar un proyecto se bajan primero las fotos que estén solo en la nube, para que el ZIP quede completo.
- Archivar más fácil (admin): mantén presionado un proyecto para archivarlo, marcarlo terminado o volver a activarlo. Los archivados se ven grises y "Mostrar archivados" aparece solo cuando hay alguno.
- Ajustes: "Subir fotos solo con Wi-Fi" para cuidar los datos móviles.

## v1.3.0

Nuevo diseño con los colores de NC Energy: negro con amarillo suave, que no cansa la vista.

- Inicio: botón grande "Seguir en …" que abre la cámara directo en la última carpeta donde trabajaste.
- Proyectos en tarjetas grandes; se ve de un vistazo cuáles tienen fotos sin exportar.
- Barra inferior con Proyectos, Cámara (botón central) y Pendientes.
- Nueva pantalla Pendientes: lo que falta subir a la nube y las fotos sin respaldar, con botones para exportar ZIP o pasar al PC.
- Carpetas en lista con filas grandes, fáciles de tocar con guantes; botón "Tomar fotos aquí" siempre abajo.
- Cámara: Antes / Durante / Después como botones grandes en un panel bajo la imagen, sin tapar lo que fotografías.

## v1.2.0

- Nueva cámara dentro de la app con ráfaga: tomas todas las fotos seguidas, sin que se detenga a preguntar después de cada una.
- Arriba eliges la etapa (Antes / Durante / Después) y otras etiquetas (Poste, Tablero…). Se aplican a todas las fotos siguientes y puedes cambiarlas sin salir de la cámara.
- Botón "Salir" arriba; abajo, un contador y la miniatura de la última foto.
- Flash, tocar para enfocar y pellizcar para zoom.
- La app recuerda las etiquetas elegidas mientras sigues en el proyecto.
- Ajustes: opción "Usar la cámara del sistema", por si la cámara de la app falla en algún celular.

## v1.1.0

- Carpetas tipo explorador: carpetas amarillas, entras a una carpeta, agregas fotos ahí y vuelves atrás hasta la carpeta principal del proyecto.
- Subcarpetas dentro de subcarpetas, con ruta visible arriba (toca cualquier parte de la ruta para volver).
- Mover fotos a cualquier carpeta desde un árbol de carpetas.
- Al eliminar una carpeta puedes conservar sus fotos (suben a la carpeta de arriba) o mandar todo a la papelera.
- Al eliminar un proyecto, sus fotos van a la papelera en todos los celulares (30 días para recuperarlas). Avisa cuántas fotos no se han exportado.
- Un administrador puede restaurar desde la papelera las fotos de un proyecto eliminado (el proyecto vuelve también).
- El ZIP exportado guarda las fotos de la raíz directo en la carpeta del proyecto y respeta las subcarpetas anidadas; al importar se recrean.

## v1.0.1

- Corregido: la sincronización quedaba girando sin parar y consultaba el servidor continuamente (gasto de batería y datos).
- Cada conexión con el servidor tiene ahora un tiempo máximo, para que una red lenta no deje la sincronización colgada.
- El indicador de sincronización se ve correctamente en modo oscuro.
- Descarga de la app más liviana.

## v1.0.0

Primera versión.

- Proyectos con subcarpetas; fotos con fecha, autor, GPS, etiquetas y notas.
- Marca de agua opcional y calidad configurable.
- Funciona sin internet; sincroniza proyectos y datos de fotos al tener conexión.
- Exportar proyecto a ZIP (carpetas + fotos + reporte para Excel).
- Importar ZIP de otro técnico en el mismo proyecto, sin duplicados.
- Pasar fotos al PC por Wi-Fi con PIN.
- Papelera de 30 días, registro de actividad y bloqueo con huella.
- Actualizaciones automáticas desde la app.
