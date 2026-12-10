import 'dart:async';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:image_picker/image_picker.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../data/local_db.dart';
import '../../models/folder.dart';
import '../../models/photo.dart';
import '../../models/project.dart';
import '../../services/app_services.dart';
import '../../services/auth_service.dart';
import '../../services/data_changes.dart';
import '../../services/settings_service.dart';
import '../../services/sync_service.dart';
import '../theme.dart';
import '../widgets/cloud_widgets.dart';
import '../widgets/common.dart';
import '../widgets/update_banner.dart';
import 'import_screen.dart';
import 'pending_screen.dart';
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
  bool _searching = false;
  Object? _lastPlace;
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
    unawaited(_s.cloud.refreshCounts());
    final projects = await _s.db.projects();
    final stats = await _s.db.projectStats();
    final resume = await _resumeTarget(projects);
    if (!mounted) return;
    setState(() {
      _projects = projects;
      _stats = stats;
      _resume = resume;
      _loading = false;
    });
  }

  /// "Seguir donde quedaste": proyecto activo + carpeta de la última sesión.
  Future<({Project project, String? folderId, String label})?> _resumeTarget(List<Project> projects) async {
    final last = _s.settings.lastPlace;
    if (last == null) return null;
    final p = projects.where((x) => x.id == last.projectId && x.status == ProjectStatus.activo).firstOrNull;
    if (p == null) return null;
    String? folderId = last.folderId;
    var label = p.code;
    if (folderId != null) {
      final tree = FolderTree(await _s.db.folders(p.id));
      if (tree.byId.containsKey(folderId)) {
        label = '${p.code} › ${tree.pathName(folderId, sep: ' › ')}';
      } else {
        folderId = null;
      }
    }
    return (project: p, folderId: folderId, label: label);
  }

  ({Project project, String? folderId, String label})? _resume;

  void _openProject(Project p, {String? folderId, bool camera = false}) {
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => ProjectDetailScreen(projectId: p.id, initialFolderId: folderId, openCamera: camera),
      ),
    );
  }

  Future<void> _cameraButton() async {
    final r = _resume;
    if (r != null) return _openProject(r.project, folderId: r.folderId, camera: true);
    final active = _projects.where((p) => p.status == ProjectStatus.activo).toList();
    if (active.isEmpty) {
      showSnack(context, 'No hay proyectos activos para tomar fotos');
      return;
    }
    final picked = await showModalBottomSheet<Project>(
      context: context,
      showDragHandle: true,
      builder: (c) => SafeArea(
        child: ListView(
          shrinkWrap: true,
          children: [
            const Padding(
              padding: EdgeInsets.fromLTRB(20, 0, 20, 8),
              child: Text('¿En qué proyecto tomas fotos?', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800)),
            ),
            for (final p in active)
              ListTile(
                minTileHeight: 60,
                leading: Icon(Icons.folder, color: kFolderYellow, size: 32),
                title: Text(p.code, style: const TextStyle(fontWeight: FontWeight.w800)),
                subtitle: Text(p.name),
                onTap: () => Navigator.pop(c, p),
              ),
          ],
        ),
      ),
    );
    if (picked != null && mounted) _openProject(picked, camera: true);
  }

  @override
  Widget build(BuildContext context) {
    final rev = context.watch<DataChanges>().revision;
    if (rev != _lastRev) {
      _lastRev = rev;
      _load();
    }
    final profile = context.watch<AuthService>().profile!;
    final settings = context.watch<SettingsService>();
    final place = settings.lastPlace;
    if (place != _lastPlace) {
      _lastPlace = place;
      if (rev == _lastRev && !_loading) _load();
    }
    final hasArchived = _projects.any((p) => p.status == ProjectStatus.archivado);
    final showArchived = settings.showArchived && hasArchived;
    final pendingSync = context.watch<SyncService>().pending;

    final q = _query.toLowerCase();
    final visible = _projects.where((p) {
      if (!showArchived && p.status == ProjectStatus.archivado) return false;
      if (q.isEmpty) return true;
      return '${p.code} ${p.name} ${p.client} ${p.location}'.toLowerCase().contains(q);
    }).toList();
    final unexported = _stats.values.fold(0, (sum, s) => sum + s.unexportedCount);
    final resume = profile.canCapture ? _resume : null;

    return Scaffold(
      body: Column(
        children: [
          _header(profile.canCapture, resume, showArchived, hasArchived),
          const UpdateBanner(),
          const Padding(padding: EdgeInsets.fromLTRB(20, 12, 20, 0), child: CloudMeter(compact: true)),
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 14, 8, 6),
            child: Row(
              children: [
                const Expanded(
                  child: Text('Proyectos', style: TextStyle(fontSize: 20, fontWeight: FontWeight.w800)),
                ),
                IconButton(
                  tooltip: 'Buscar',
                  icon: Icon(_searching ? Icons.close : Icons.search),
                  onPressed: () => setState(() {
                    _searching = !_searching;
                    if (!_searching) _query = '';
                  }),
                ),
                if (profile.canManageProjects)
                  IconButton(
                    tooltip: 'Nuevo proyecto',
                    icon: const Icon(Icons.add),
                    onPressed: () =>
                        Navigator.push(context, MaterialPageRoute(builder: (_) => const ProjectFormScreen())),
                  ),
              ],
            ),
          ),
          if (_searching)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
              child: TextField(
                autofocus: true,
                decoration: const InputDecoration(
                  prefixIcon: Icon(Icons.search),
                  hintText: 'Código, nombre o cliente',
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
                  ? ListView(
                      children: [
                        EmptyState(
                          icon: Icons.folder_open,
                          title: _projects.isEmpty ? 'Aún no hay proyectos' : 'Sin resultados',
                          subtitle: _projects.isEmpty
                              ? (profile.canManageProjects
                                    ? 'Crea el primero con el botón + de arriba.'
                                    : 'Cuando el administrador cree proyectos aparecerán aquí (desliza hacia abajo para sincronizar).')
                              : null,
                        ),
                      ],
                    )
                  : GridView.builder(
                      padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
                      gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
                        maxCrossAxisExtent: 260,
                        mainAxisExtent: 136,
                        crossAxisSpacing: 10,
                        mainAxisSpacing: 10,
                      ),
                      itemCount: visible.length,
                      itemBuilder: (_, i) => _ProjectCard(
                        project: visible[i],
                        stats: _stats[visible[i].id] ?? const ProjectStats(),
                        onTap: () => _openProject(visible[i]),
                        onLongPress: profile.canManageProjects ? () => _projectActions(visible[i]) : null,
                      ),
                    ),
            ),
          ),
        ],
      ),
      bottomNavigationBar: _BottomBar(
        canCapture: profile.canCapture,
        pendingBadge: unexported + pendingSync,
        onCamera: _cameraButton,
        onPending: () => Navigator.push(context, MaterialPageRoute(builder: (_) => const PendingScreen())),
      ),
    );
  }

  /// Mantener presionado un proyecto (solo admin): cambiar estado o editar.
  Future<void> _projectActions(Project p) async {
    final r = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      builder: (c) => SafeArea(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          ListTile(
            leading: const Icon(Icons.folder, color: kFolderYellow, size: 32),
            title: Text(p.code, style: const TextStyle(fontWeight: FontWeight.w800)),
            subtitle: Text('${p.name} · ${p.status.label}'),
          ),
          const Divider(height: 1),
          if (p.status != ProjectStatus.activo)
            ListTile(
              leading: const Icon(Icons.play_circle_outline),
              title: const Text('Marcar como activo'),
              subtitle: const Text('Se pueden volver a tomar fotos'),
              onTap: () => Navigator.pop(c, 'activo'),
            ),
          if (p.status != ProjectStatus.terminado)
            ListTile(
              leading: const Icon(Icons.task_alt),
              title: const Text('Marcar como terminado'),
              subtitle: const Text('Ya no se agregan fotos; sigue a la vista'),
              onTap: () => Navigator.pop(c, 'terminado'),
            ),
          if (p.status != ProjectStatus.archivado)
            ListTile(
              leading: const Icon(Icons.inventory_2_outlined),
              title: const Text('Archivar'),
              subtitle: const Text('Se oculta de la lista (menú ⋮ › Mostrar archivados)'),
              onTap: () => Navigator.pop(c, 'archivado'),
            ),
          ListTile(
            leading: const Icon(Icons.edit_outlined),
            title: const Text('Editar datos del proyecto'),
            onTap: () => Navigator.pop(c, 'edit'),
          ),
        ]),
      ),
    );
    if (r == null || !mounted) return;
    if (r == 'edit') {
      await Navigator.push(context, MaterialPageRoute(builder: (_) => ProjectFormScreen(project: p)));
      return;
    }
    final status = ProjectStatus.parse(r);
    await _s.photos.updateProject(p.copyWith(status: status));
    if (mounted) showSnack(context, '${p.code}: ${status.label.toLowerCase()}');
  }

  Widget _header(bool canCapture, ({Project project, String? folderId, String label})? resume, bool showArchived,
      bool hasArchived) {
    return Container(
      decoration: const BoxDecoration(
        color: NcColors.black,
        border: Border(bottom: BorderSide(color: NcColors.gold, width: 2)),
      ),
      child: SafeArea(
        bottom: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 6, 4, 20),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  const Expanded(
                    child: Text.rich(
                      TextSpan(
                        children: [
                          TextSpan(text: 'NC Energy '),
                          TextSpan(
                            text: 'Fotos',
                            style: TextStyle(color: NcColors.gold),
                          ),
                        ],
                      ),
                      style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800),
                    ),
                  ),
                  const SyncIndicator(),
                  PopupMenuButton<String>(
                    tooltip: 'Más opciones',
                    onSelected: _onMenu,
                    itemBuilder: (_) => [
                      if (canCapture)
                        const PopupMenuItem(
                          value: 'import',
                          child: ListTile(leading: Icon(Icons.unarchive_outlined), title: Text('Importar ZIP')),
                        ),
                      const PopupMenuItem(
                        value: 'wifi',
                        child: ListTile(leading: Icon(Icons.wifi_tethering), title: Text('Pasar al PC (Wi-Fi)')),
                      ),
                      const PopupMenuItem(
                        value: 'trash',
                        child: ListTile(leading: Icon(Icons.delete_outline), title: Text('Papelera')),
                      ),
                      if (hasArchived)
                        CheckedPopupMenuItem(
                          value: 'archived',
                          checked: showArchived,
                          child: const Text('Mostrar archivados'),
                        ),
                      const PopupMenuItem(
                        value: 'settings',
                        child: ListTile(leading: Icon(Icons.settings_outlined), title: Text('Ajustes')),
                      ),
                    ],
                  ),
                ],
              ),
              const SizedBox(height: 14),
              Padding(
                padding: const EdgeInsets.only(right: 16),
                child: Text(
                  canCapture ? '¿Dónde trabajas hoy?' : 'Proyectos de la empresa',
                  style: const TextStyle(fontSize: 30, height: 1.1, fontWeight: FontWeight.w800, letterSpacing: -0.4),
                ),
              ),
              if (resume != null) ...[
                const SizedBox(height: 16),
                Padding(
                  padding: const EdgeInsets.only(right: 16),
                  child: _ResumeButton(
                    label: resume.label,
                    onTap: () => _openProject(resume.project, folderId: resume.folderId, camera: true),
                  ),
                ),
              ] else if (canCapture) ...[
                const SizedBox(height: 6),
                const Text(
                  'Elige un proyecto, entra a la carpeta y toca «Tomar fotos aquí».',
                  style: TextStyle(color: NcColors.muted),
                ),
              ],
            ],
          ),
        ),
      ),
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

class _ProjectCard extends StatelessWidget {
  const _ProjectCard({required this.project, required this.stats, required this.onTap, this.onLongPress});
  final Project project;
  final ProjectStats stats;
  final VoidCallback onTap;
  final VoidCallback? onLongPress;

  @override
  Widget build(BuildContext context) {
    final Widget status;
    final archived = project.status == ProjectStatus.archivado;
    if (project.status != ProjectStatus.activo) {
      status = Row(children: [
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(6),
            border: Border.all(color: NcColors.muted.withValues(alpha: 0.6)),
          ),
          child: Text(project.status.label,
              style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: NcColors.muted)),
        ),
        if (stats.visibleCount > 0) ...[
          const SizedBox(width: 6),
          Flexible(
            child: Text('${stats.visibleCount} ${stats.visibleCount == 1 ? 'foto' : 'fotos'}',
                overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 12, color: NcColors.muted)),
          ),
        ],
      ]);
    } else if (stats.unexportedCount > 0) {
      status = Row(
        children: [
          Container(
            width: 8,
            height: 8,
            decoration: const BoxDecoration(color: NcColors.gold, shape: BoxShape.circle),
          ),
          const SizedBox(width: 6),
          Flexible(
            child: Text(
              '${stats.unexportedCount} sin exportar',
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: NcColors.goldSoft),
            ),
          ),
        ],
      );
    } else {
      status = Text(
        stats.visibleCount == 0
            ? 'Sin fotos aún'
            : '${stats.visibleCount} ${stats.visibleCount == 1 ? 'foto' : 'fotos'} · al día',
        style: const TextStyle(fontSize: 13, color: NcColors.muted),
      );
    }
    final card = Card(
      color: archived ? NcColors.bg : null,
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        onLongPress: onLongPress,
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      project.code,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                          fontSize: 21,
                          fontWeight: FontWeight.w800,
                          letterSpacing: -0.3,
                          color: archived ? NcColors.muted : null),
                    ),
                  ),
                  if (project.dirty) const Icon(Icons.cloud_upload_outlined, size: 16, color: NcColors.muted),
                ],
              ),
              const SizedBox(height: 2),
              Text(
                project.name,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontSize: 14, color: NcColors.muted),
              ),
              const Spacer(),
              if (stats.remoteOnlyCount > 0)
                Text(
                  '+${stats.remoteOnlyCount} por llegar de otro celular',
                  style: const TextStyle(fontSize: 12, color: NcColors.muted),
                ),
              status,
            ],
          ),
        ),
      ),
    );
    return archived ? Opacity(opacity: 0.6, child: card) : card;
  }
}

class _ResumeButton extends StatelessWidget {
  const _ResumeButton({required this.label, required this.onTap});
  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: NcColors.gold,
      borderRadius: BorderRadius.circular(18),
      child: InkWell(
        borderRadius: BorderRadius.circular(18),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Row(
            children: [
              Container(
                width: 52,
                height: 52,
                decoration: BoxDecoration(color: NcColors.onGold, borderRadius: BorderRadius.circular(14)),
                child: const Icon(Icons.photo_camera_outlined, color: NcColors.gold, size: 28),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Seguir en $label',
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w800, color: NcColors.onGold),
                    ),
                    const Text(
                      'Abre la cámara al tiro',
                      style: TextStyle(fontSize: 14, fontWeight: FontWeight.w500, color: NcColors.onGold),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _BottomBar extends StatelessWidget {
  const _BottomBar({
    required this.canCapture,
    required this.pendingBadge,
    required this.onCamera,
    required this.onPending,
  });
  final bool canCapture;
  final int pendingBadge;
  final VoidCallback onCamera;
  final VoidCallback onPending;

  @override
  Widget build(BuildContext context) {
    Widget item(IconData icon, String label, bool selected, VoidCallback? onTap, {int badge = 0}) => Expanded(
      child: InkWell(
        onTap: onTap,
        child: SizedBox(
          height: 60,
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Badge(
                isLabelVisible: badge > 0,
                backgroundColor: NcColors.gold,
                textColor: NcColors.onGold,
                label: Text('$badge'),
                child: Icon(icon, color: selected ? NcColors.gold : NcColors.muted),
              ),
              const SizedBox(height: 2),
              Text(
                label,
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                  color: selected ? NcColors.gold : NcColors.muted,
                ),
              ),
            ],
          ),
        ),
      ),
    );
    return Container(
      decoration: const BoxDecoration(
        color: NcColors.surface,
        border: Border(top: BorderSide(color: NcColors.line)),
      ),
      child: SafeArea(
        top: false,
        child: SizedBox(
          height: 76,
          child: Row(
            children: [
              item(Icons.folder, 'Proyectos', true, null),
              if (canCapture)
                Expanded(
                  child: Center(
                    child: Semantics(
                      button: true,
                      label: 'Cámara',
                      child: Material(
                        color: NcColors.gold,
                        shape: const CircleBorder(),
                        child: InkWell(
                          customBorder: const CircleBorder(),
                          onTap: onCamera,
                          child: const SizedBox(
                            width: 60,
                            height: 60,
                            child: Icon(Icons.photo_camera, color: NcColors.onGold, size: 28),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              item(Icons.upload_outlined, 'Pendientes', false, onPending, badge: pendingBadge),
            ],
          ),
        ),
      ),
    );
  }
}
