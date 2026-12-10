import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../config.dart';
import '../../models/photo.dart';
import '../../models/project.dart';
import '../../services/app_services.dart';
import '../../services/auth_service.dart';
import '../../services/data_changes.dart';
import '../../utils/format.dart';
import '../widgets/common.dart';

class TrashScreen extends StatefulWidget {
  const TrashScreen({super.key});

  @override
  State<TrashScreen> createState() => _TrashScreenState();
}

class _TrashScreenState extends State<TrashScreen> {
  List<Photo>? _items;
  Map<String, Project> _projects = {};
  int _lastRev = -1;

  AppServices get _s => context.read<AppServices>();

  Future<void> _load() async {
    final items = await _s.db.trash();
    final projects = <String, Project>{};
    for (final id in items.map((p) => p.projectId).toSet()) {
      final pr = await _s.db.project(id);
      if (pr != null) projects[id] = pr;
    }
    if (mounted) {
      setState(() {
        _items = items;
        _projects = projects;
      });
    }
  }

  Future<void> _restore(Photo p) async {
    final isAdmin = context.read<AuthService>().profile?.isAdmin ?? false;
    final m = ScaffoldMessenger.of(context);
    try {
      final projectWasDeleted = _projects[p.projectId]?.deletedAt != null;
      await _s.photos.restore(p, isAdmin: isAdmin);
      if (projectWasDeleted) {
        m.showSnackBar(const SnackBar(content: Text('Foto restaurada. El proyecto también se restauró.')));
      }
    } on StateError catch (e) {
      m.showSnackBar(SnackBar(content: Text(e.message)));
    }
  }

  @override
  Widget build(BuildContext context) {
    final rev = context.watch<DataChanges>().revision;
    if (rev != _lastRev) {
      _lastRev = rev;
      _load();
    }
    final canEdit = context.watch<AuthService>().profile?.canCapture ?? false;
    final items = _items;
    return Scaffold(
      appBar: AppBar(
        title: const Text('Papelera'),
        actions: [
          if (canEdit && (items?.isNotEmpty ?? false))
            TextButton(
              onPressed: () async {
                if (await confirm(context,
                    title: 'Vaciar papelera',
                    message: 'Se borrarán definitivamente ${items!.length} fotos de este dispositivo.',
                    ok: 'Vaciar',
                    danger: true)) {
                  for (final p in items) {
                    await _s.photos.purge(p);
                  }
                }
              },
              child: const Text('Vaciar', style: TextStyle(color: Colors.white)),
            ),
        ],
      ),
      body: items == null
          ? const Center(child: CircularProgressIndicator())
          : items.isEmpty
              ? const EmptyState(
                  icon: Icons.delete_outline,
                  title: 'La papelera está vacía',
                  subtitle: 'Las fotos eliminadas se guardan aquí ${AppConfig.trashRetentionDays} días.',
                )
              : ListView.builder(
                  itemCount: items.length,
                  itemBuilder: (_, i) {
                    final p = items[i];
                    final daysLeft = AppConfig.trashRetentionDays -
                        DateTime.now().difference(p.deletedAt!).inDays;
                    return ListTile(
                      leading: ClipRRect(
                        borderRadius: BorderRadius.circular(4),
                        child: Image.file(_s.photos.fileOf(p),
                            width: 56, height: 56, fit: BoxFit.cover, cacheWidth: 150,
                            errorBuilder: (_, _, _) => const Icon(Icons.broken_image_outlined)),
                      ),
                      title: Text(p.fileName, maxLines: 1, overflow: TextOverflow.ellipsis),
                      subtitle: Text([
                        if (_projects[p.projectId] != null)
                          '${_projects[p.projectId]!.code}${_projects[p.projectId]!.deletedAt != null ? ' (proyecto eliminado)' : ''}',
                        'Eliminada ${fmtDate(p.deletedAt!)} · se borra en $daysLeft días',
                      ].join('\n')),
                      isThreeLine: _projects[p.projectId] != null,
                      trailing: canEdit
                          ? Row(mainAxisSize: MainAxisSize.min, children: [
                              if (context.read<AuthService>().profile?.canEditPhotoBy(p.authorId) ?? false)
                                IconButton(
                                  tooltip: 'Restaurar',
                                  icon: const Icon(Icons.restore),
                                  onPressed: () => _restore(p),
                                ),
                              IconButton(
                                tooltip: 'Borrar definitivamente',
                                icon: const Icon(Icons.delete_forever),
                                onPressed: () async {
                                  if (await confirm(context,
                                      title: 'Borrar definitivamente',
                                      message: 'No se puede deshacer.',
                                      ok: 'Borrar',
                                      danger: true)) {
                                    await _s.photos.purge(p);
                                  }
                                },
                              ),
                            ])
                          : null,
                    );
                  },
                ),
    );
  }
}
