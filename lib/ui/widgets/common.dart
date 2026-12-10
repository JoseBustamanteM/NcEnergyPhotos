import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../services/sync_service.dart';
import '../../utils/format.dart';

class EmptyState extends StatelessWidget {
  const EmptyState({super.key, required this.icon, required this.title, this.subtitle, this.action});
  final IconData icon;
  final String title;
  final String? subtitle;
  final Widget? action;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 64, color: Theme.of(context).colorScheme.outline),
            const SizedBox(height: 12),
            Text(title, style: t.titleMedium, textAlign: TextAlign.center),
            if (subtitle != null) ...[
              const SizedBox(height: 6),
              Text(subtitle!, style: t.bodyMedium, textAlign: TextAlign.center),
            ],
            if (action != null) ...[const SizedBox(height: 16), action!],
          ],
        ),
      ),
    );
  }
}

/// Icono de estado de sincronización en la barra superior.
class SyncIndicator extends StatelessWidget {
  const SyncIndicator({super.key});

  @override
  Widget build(BuildContext context) {
    final sync = context.watch<SyncService>();
    final (IconData icon, String tip) = switch (sync.state) {
      SyncState.syncing => (Icons.sync, 'Sincronizando…'),
      SyncState.offline => (Icons.cloud_off, 'Sin conexión · ${sync.pending} cambios pendientes'),
      SyncState.error => (Icons.sync_problem, 'Error: ${sync.lastError ?? ''}'),
      SyncState.idle => sync.pending > 0
          ? (Icons.cloud_upload_outlined, '${sync.pending} cambios pendientes')
          : (Icons.cloud_done_outlined,
              sync.lastSyncAt == null ? 'Sincronizado' : 'Sincronizado ${fmtDateTime(sync.lastSyncAt!)}'),
    };
    return IconButton(
      tooltip: tip,
      icon: sync.state == SyncState.syncing
          ? SizedBox(
              width: 20,
              height: 20,
              child: CircularProgressIndicator(
                strokeWidth: 2,
                color: IconTheme.of(context).color ?? Colors.white,
              ),
            )
          : Badge(
              isLabelVisible: sync.pending > 0,
              label: Text('${sync.pending}'),
              child: Icon(icon),
            ),
      onPressed: () {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(tip)));
        sync.syncNow();
      },
    );
  }
}

Future<bool> confirm(BuildContext context,
    {required String title, required String message, String ok = 'Aceptar', bool danger = false}) async {
  final r = await showDialog<bool>(
    context: context,
    builder: (c) => AlertDialog(
      title: Text(title),
      content: Text(message),
      actions: [
        TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancelar')),
        FilledButton(
          style: danger ? FilledButton.styleFrom(backgroundColor: Theme.of(c).colorScheme.error) : null,
          onPressed: () => Navigator.pop(c, true),
          child: Text(ok),
        ),
      ],
    ),
  );
  return r ?? false;
}

Future<String?> promptText(BuildContext context,
    {required String title, String? initial, String label = 'Nombre', String ok = 'Guardar'}) {
  final ctrl = TextEditingController(text: initial);
  return showDialog<String>(
    context: context,
    builder: (c) => AlertDialog(
      title: Text(title),
      content: TextField(
        controller: ctrl,
        autofocus: true,
        textCapitalization: TextCapitalization.sentences,
        decoration: InputDecoration(labelText: label),
        onSubmitted: (v) => Navigator.pop(c, v.trim()),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(c), child: const Text('Cancelar')),
        FilledButton(onPressed: () => Navigator.pop(c, ctrl.text.trim()), child: Text(ok)),
      ],
    ),
  );
}

void showSnack(BuildContext context, String msg, {bool error = false}) {
  ScaffoldMessenger.of(context).showSnackBar(SnackBar(
    content: Text(msg),
    backgroundColor: error ? Theme.of(context).colorScheme.error : null,
  ));
}

/// Diálogo modal de "trabajando…" mientras corre [task].
Future<T> runWithProgress<T>(BuildContext context, String message, Future<T> Function() task) async {
  showDialog<void>(
    context: context,
    barrierDismissible: false,
    builder: (_) => PopScope(
      canPop: false,
      child: AlertDialog(
        content: Row(children: [
          const CircularProgressIndicator(),
          const SizedBox(width: 20),
          Expanded(child: Text(message)),
        ]),
      ),
    ),
  );
  try {
    return await task();
  } finally {
    if (context.mounted) Navigator.of(context, rootNavigator: true).pop();
  }
}
