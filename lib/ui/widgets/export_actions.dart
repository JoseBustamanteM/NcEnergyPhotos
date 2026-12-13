import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../models/project.dart';
import '../../services/drive_service.dart';
import '../theme.dart';
import 'common.dart';

/// Si el usuario puede exportar a Drive, pregunta dónde exportar.
/// Devuelve 'zip', 'drive' o null (canceló). Sin Drive, devuelve 'zip'.
Future<String?> chooseExportTarget(BuildContext context, Project p) async {
  final drive = context.read<DriveService>();
  if (!drive.available) return 'zip';
  return showModalBottomSheet<String>(
    context: context,
    showDragHandle: true,
    builder: (c) => SafeArea(
      child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
          child: Text('Exportar ${p.code}', style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w800)),
        ),
        ListTile(
          minTileHeight: 64,
          leading: const Icon(Icons.add_to_drive, color: NcColors.gold, size: 30),
          title: const Text('Google Drive', style: TextStyle(fontWeight: FontWeight.w700)),
          subtitle: Text('Carpetas con fotos en el Drive de ${drive.email ?? 'la empresa'}. Solo sube lo nuevo.'),
          onTap: () => Navigator.pop(c, 'drive'),
        ),
        ListTile(
          minTileHeight: 64,
          leading: const Icon(Icons.folder_zip_outlined, size: 30),
          title: const Text('Archivo ZIP', style: TextStyle(fontWeight: FontWeight.w700)),
          subtitle: const Text('Para compartir por WhatsApp, correo o guardar en el teléfono'),
          onTap: () => Navigator.pop(c, 'zip'),
        ),
        const SizedBox(height: 8),
      ]),
    ),
  );
}

/// Sube el proyecto al Drive del admin mostrando el avance.
Future<void> exportToDrive(BuildContext context, Project p) async {
  final drive = context.read<DriveService>();
  final progress = ValueNotifier<(String, int, int)>(('Conectando con Drive', 0, 0));
  showDialog<void>(
    context: context,
    barrierDismissible: false,
    builder: (_) => PopScope(
      canPop: false,
      child: AlertDialog(
        title: const Text('Exportando a Google Drive'),
        content: ValueListenableBuilder(
          valueListenable: progress,
          builder: (_, v, _) {
            final (step, done, total) = v;
            return Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(total > 0 ? '$step: $done de $total' : step),
              const SizedBox(height: 14),
              LinearProgressIndicator(value: total > 0 ? done / total : null),
              const SizedBox(height: 10),
              const Text('No cierres la app hasta que termine.', style: TextStyle(color: NcColors.muted)),
            ]);
          },
        ),
      ),
    ),
  );
  DriveExportResult? result;
  Object? error;
  try {
    result = await drive.exportProject(p.id, onProgress: (s, d, t) => progress.value = (s, d, t));
  } catch (e) {
    error = e;
  } finally {
    if (context.mounted) Navigator.of(context, rootNavigator: true).pop();
  }
  if (!context.mounted) return;
  if (error != null) {
    showSnack(context, 'No se pudo exportar a Drive: $error', error: true);
    return;
  }
  final r = result!;
  await showDialog<void>(
    context: context,
    builder: (c) => AlertDialog(
      icon: Icon(r.failed == 0 ? Icons.cloud_done : Icons.warning_amber, color: r.failed == 0 ? NcColors.ok : NcColors.gold),
      title: Text(r.failed == 0 ? 'Listo en Google Drive' : 'Exportado con problemas'),
      content: Text([
        if (r.uploaded > 0) '${r.uploaded} ${r.uploaded == 1 ? 'foto nueva subida' : 'fotos nuevas subidas'}.',
        if (r.uploaded == 0) 'No había fotos nuevas.',
        if (r.already > 0) '${r.already} ya estaban en Drive.',
        if (r.failed > 0) '${r.failed} no se pudieron subir; vuelve a exportar para reintentar.',
        'El reporte CSV quedó actualizado.',
      ].join('\n')),
      actions: [
        TextButton(onPressed: () => Navigator.pop(c), child: const Text('Cerrar')),
        if (r.folderUrl != null)
          FilledButton.icon(
            onPressed: () {
              Navigator.pop(c);
              launchUrl(Uri.parse(r.folderUrl!), mode: LaunchMode.externalApplication);
            },
            icon: const Icon(Icons.open_in_new),
            label: const Text('Abrir en Drive'),
          ),
      ],
    ),
  );
}
