import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:image_picker/image_picker.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../data/local_db.dart';
import '../../models/photo.dart';
import '../../models/project.dart';
import '../../services/app_services.dart';
import '../../services/auth_service.dart';
import '../../services/data_changes.dart';
import '../../services/settings_service.dart';
import '../../utils/format.dart';
import '../widgets/common.dart';
import '../widgets/update_banner.dart';
import 'import_screen.dart';
import 'project_detail_screen.dart';
import 'project_form_screen.dart';
import 'settings_screen.dart';
import 'trash_screen.dart';
import 'wifi_server_screen.dart';

class ProjectsScreen extends StatefulWidget {
  const ProjectsScreen({super.key});

  @override
  State<ProjectsScreen> createState() => _ProjectsScreenState();
}

class _ProjectsScreenState extends State<ProjectsScreen> {
  List<Project> _projects = [];
  Map<String, ProjectStats> _stats = {};
  bool _loading = true;
  String _query = '';
  int _lastRev = -1;

  AppServices get _s => context.read<AppServices>();

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _s.sync.start());
    if (Platform.isAndroid) WidgetsBinding.instance.addPostFrameCallback((_) => _recoverLostCapture());
  }

  /// En Android, si el sistema cerró la app mientras la cámara estaba
  /// abierta, recupera la foto y la guarda en el proyecto donde se tomó.
  Future<void> _recoverLostCapture() async {
    final pending = _s.settings.pendingCapture;
    final LostDataResponse lost;
    try {
      lost = await ImagePicker().retrieveLostData();
    } catch (_) {
      return;
    }
    await _s.settings.setPendingCapture(null, null);
    final files = lost.files;
    if (lost.isEmpty || files == null || files.isEmpty || pending == null) return;
    final project = await _s.db.project(pending.projectId);
    if (project == null) return;
    final folder = pending.folderId == null ? null : await _s.db.folder(pending.folderId!);
    for (final f in files) {
      try {
        await _s.photos.addPhoto(project: project, folder: folder, sourcePath: f.path, source: PhotoSource.camara);
      } catch (_) {}
    }
    if (mounted) showSnack(context, 'Se recuperó ${files.length} foto(s) en ${project.code}');
  }

  Future<void> _load() async {
    final projects = await _s.db.projects();
    final stats = await _s.db.projectStats();
    if (!mounted) return;
    setState(() {
      _projects = projects;
      _stats = stats;
      _loading = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    final rev = context.watch<DataChanges>().revision;
    if (rev != _lastRev) {
      _lastRev = rev;
      _load();
    }
    final profile = context.watch<AuthService>().profile!;
    final showArchived = context.watch<SettingsService>().showArchived;

    final q = _query.toLowerCase();
    final visible = _projects.where((p) {
      if (!showArchived && p.status == ProjectStatus.archivado) return false;
      if (q.isEmpty) return true;
      return '${p.code} ${p.name} ${p.client} ${p.location}'.toLowerCase().contains(q);
    }).toList();

    return Scaffold(
      appBar: AppBar(
        title: const Text('Proyectos'),
        actions: [
          const SyncIndicator(),
          PopupMenuButton<String>(
            onSelected: _onMenu,
            itemBuilder: (_) => [
              if (profile.canCapture)
                const PopupMenuItem(value: 'import', child: ListTile(leading: Icon(Icons.unarchive_outlined), title: Text('Importar ZIP'))),
              const PopupMenuItem(value: 'wifi', child: ListTile(leading: Icon(Icons.wifi_tethering), title: Text('Pasar al PC (Wi-Fi)'))),
              const PopupMenuItem(value: 'trash', child: ListTile(leading: Icon(Icons.delete_outline), title: Text('Papelera'))),
              CheckedPopupMenuItem(value: 'archived', checked: showArchived, child: const Text('Mostrar archivados')),
              const PopupMenuItem(value: 'settings', child: ListTile(leading: Icon(Icons.settings_outlined), title: Text('Ajustes'))),
            ],
          ),
        ],
      ),
      body: Column(
        children: [
          const UpdateBanner(),
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 12, 12, 4),
            child: TextField(
              decoration: const InputDecoration(
                prefixIcon: Icon(Icons.search),
                hintText: 'Buscar por código, nombre o cliente',
                isDense: true,
              ),
              onChanged: (v) => setState(() => _query = v),
            ),
          ),
          Expanded(
            child: RefreshIndicator(
              onRefresh: () => _s.sync.syncNow(),
              child: _loading
                  ? const Center(child: CircularProgressIndicator())
                  : visible.isEmpty
                      ? ListView(children: [
                          EmptyState(
                            icon: Icons.folder_open,
                            title: _projects.isEmpty ? 'Aún no hay proyectos' : 'Sin resultados',
                            subtitle: _projects.isEmpty
                                ? (profile.canManageProjects
                                    ? 'Crea el primero con el botón +'
                                    : 'Cuando el administrador cree proyectos aparecerán aquí (desliza hacia abajo para sincronizar).')
                                : null,
                          )
                        ])
                      : ListView.separated(
                          padding: const EdgeInsets.only(bottom: 96),
                          itemCount: visible.length,
                          separatorBuilder: (_, _) => const Divider(height: 1),
                          itemBuilder: (_, i) => _ProjectTile(
                            project: visible[i],
                            stats: _stats[visible[i].id] ?? const ProjectStats(),
                          ),
                        ),
            ),
          ),
        ],
      ),
      floatingActionButton: profile.canManageProjects
          ? FloatingActionButton.extended(
              onPressed: () => Navigator.push(
                  context, MaterialPageRoute(builder: (_) => const ProjectFormScreen())),
              icon: const Icon(Icons.add),
              label: const Text('Proyecto'),
            )
          : null,
    );
  }

  Future<void> _onMenu(String v) async {
    switch (v) {
      case 'import':
        await _pickAndImport();
      case 'wifi':
        await Navigator.push(context, MaterialPageRoute(builder: (_) => const WifiServerScreen()));
      case 'trash':
        await Navigator.push(context, MaterialPageRoute(builder: (_) => const TrashScreen()));
      case 'archived':
        _s.settings.showArchived = !_s.settings.showArchived;
      case 'settings':
        await Navigator.push(context, MaterialPageRoute(builder: (_) => const SettingsScreen()));
    }
  }

  Future<void> _pickAndImport() async {
    final files = await FilePicker.pickFiles(type: FileType.custom, allowedExtensions: ['zip']);
    final path = files.isEmpty ? null : files.first.path;
    if (path == null || !mounted) return;
    await Navigator.push(context, MaterialPageRoute(builder: (_) => ImportScreen(zipPath: path)));
  }
}

class _ProjectTile extends StatelessWidget {
  const _ProjectTile({required this.project, required this.stats});
  final Project project;
  final ProjectStats stats;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final statusColor = switch (project.status) {
      ProjectStatus.activo => Colors.green,
      ProjectStatus.terminado => Colors.blueGrey,
      ProjectStatus.archivado => Colors.grey,
    };
    final subtitle = [
      project.name,
      if (project.client.isNotEmpty) project.client,
    ].join(' · ');
    return ListTile(
      leading: CircleAvatar(
        backgroundColor: scheme.primaryContainer,
        child: Text('${stats.localCount}', style: TextStyle(color: scheme.onPrimaryContainer, fontSize: 13)),
      ),
      title: Row(children: [
        Flexible(child: Text(project.code, style: const TextStyle(fontWeight: FontWeight.bold))),
        const SizedBox(width: 8),
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
          decoration: BoxDecoration(
            color: statusColor.withValues(alpha: 0.15),
            borderRadius: BorderRadius.circular(4),
          ),
          child: Text(project.status.label, style: TextStyle(fontSize: 11, color: statusColor)),
        ),
        if (project.dirty) ...[
          const SizedBox(width: 6),
          Icon(Icons.cloud_upload_outlined, size: 16, color: scheme.outline),
        ],
      ]),
      subtitle: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(subtitle, maxLines: 1, overflow: TextOverflow.ellipsis),
          Wrap(spacing: 10, children: [
            Text('${stats.localCount} fotos · ${fmtBytes(stats.localBytes)}',
                style: Theme.of(context).textTheme.bodySmall),
            if (stats.remoteOnlyCount > 0)
              Text('+${stats.remoteOnlyCount} en otros equipos',
                  style: Theme.of(context).textTheme.bodySmall?.copyWith(color: scheme.primary)),
            if (stats.unexportedCount > 0)
              Text('${stats.unexportedCount} sin exportar',
                  style: Theme.of(context).textTheme.bodySmall?.copyWith(color: Colors.orange.shade800)),
          ]),
        ],
      ),
      isThreeLine: true,
      trailing: const Icon(Icons.chevron_right),
      onTap: () => Navigator.push(
        context,
        MaterialPageRoute(builder: (_) => ProjectDetailScreen(projectId: project.id)),
      ),
    );
  }
}
