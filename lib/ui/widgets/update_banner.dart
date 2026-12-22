import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../services/update_service.dart';
import '../../utils/format.dart';

/// Aviso "Hay una versión nueva" con botón para descargar e instalar.
class UpdateBanner extends StatelessWidget {
  const UpdateBanner({super.key});

  @override
  Widget build(BuildContext context) {
    final u = context.watch<UpdateService>();
    final r = u.release;
    if (!u.supported || r == null || u.snoozed && u.state == UpdateState.available) {
      return const SizedBox.shrink();
    }
    if (u.state == UpdateState.idle || u.state == UpdateState.checking) return const SizedBox.shrink();

    final scheme = Theme.of(context).colorScheme;
    return Material(
      color: scheme.tertiaryContainer,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 10, 8, 6),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(children: [
              Icon(Icons.system_update, color: scheme.onTertiaryContainer),
              const SizedBox(width: 12),
              Expanded(
                child: Text(
                  'Nueva versión ${r.version} disponible (tienes ${u.currentVersion})',
                  style: TextStyle(fontWeight: FontWeight.w600, color: scheme.onTertiaryContainer),
                ),
              ),
            ]),
            if (u.state == UpdateState.downloading) ...[
              const SizedBox(height: 8),
              LinearProgressIndicator(value: u.progress),
              const SizedBox(height: 4),
              Text('Descargando… ${((u.progress ?? 0) * 100).round()}% de ${fmtBytes(r.apkSize)}'),
            ],
            if (u.state == UpdateState.installing) ...[
              const SizedBox(height: 8),
              const LinearProgressIndicator(),
              const SizedBox(height: 4),
              const Text('Instalando… la app se reiniciará sola.'),
            ],
            if (u.state == UpdateState.error && u.error != null) ...[
              const SizedBox(height: 6),
              Text(u.error!, style: TextStyle(color: scheme.error)),
            ],
            Row(
              mainAxisAlignment: MainAxisAlignment.end,
              children: [
                TextButton(
                  onPressed: () => _showNotes(context, r),
                  child: const Text('Novedades'),
                ),
                if (u.state != UpdateState.downloading && u.state != UpdateState.installing)
                  TextButton(onPressed: u.snooze, child: const Text('Más tarde')),
                if (u.state != UpdateState.downloading && u.state != UpdateState.installing)
                  FilledButton(
                    onPressed: u.downloadAndInstall,
                    child: Text(u.state == UpdateState.readyToInstall ? 'Instalar' : 'Actualizar'),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  void _showNotes(BuildContext context, AppRelease r) {
    showDialog<void>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text('Versión ${r.version}'),
        content: SingleChildScrollView(child: Text(r.notes.isEmpty ? 'Sin notas.' : r.notes)),
        actions: [TextButton(onPressed: () => Navigator.pop(c), child: const Text('Cerrar'))],
      ),
    );
  }
}
