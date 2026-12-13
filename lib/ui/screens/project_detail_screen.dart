import 'dart:io';

import 'package:image_picker/image_picker.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';
import 'package:share_plus/share_plus.dart';

import '../../config.dart';
import '../../data/local_db.dart';
import '../../models/folder.dart';
import '../../models/photo.dart';
import '../../models/project.dart';
import '../../services/app_services.dart';
import '../../services/auth_service.dart';
import '../../services/data_changes.dart';
import '../../utils/format.dart';
import '../theme.dart';
import '../widgets/cloud_widgets.dart';
import '../widgets/common.dart';
import '../widgets/export_actions.dart';
import '../widgets/folder_picker.dart';
import '../widgets/photo_details_sheet.dart';
import 'camera_capture_screen.dart';
import 'photo_viewer_screen.dart';
import 'project_form_screen.dart';

/// Explorador del proyecto: carpetas amarillas que se abren, fotos de la
/// carpeta actual y "atrás" para subir un nivel.
class ProjectDetailScreen extends StatefulWidget {
  const ProjectDetailScreen({super.key, required this.projectId, this.initialFolderId, this.openCamera = false});
  final String projectId;

  /// Carpeta que se abre al entrar (null = raíz).
  final String? initialFolderId;

  /// Abrir la cámara apenas cargue ("Seguir donde quedaste").
  final bool openCamera;

  @override
  State<ProjectDetailScreen> createState() => _ProjectDetailScreenState();
}

class _ProjectDetailScreenState extends State<ProjectDetailScreen> {
  Project? _project;
  FolderTree _tree = FolderTree(const []);
  List<Photo> _photos = [];
  Map<String?, int> _counts = {};
  ProjectStats _stats = const ProjectStats();

  /// Carpeta abierta (null = raíz del proyecto).
  late String? _currentId = widget.initialFolderId;
  bool _autoOpened = false;
  bool _selectMode = false;
  String? _tag;
  bool _loading = true;
  int _lastRev = -1;
  final Set<String> _selected = {};
  final _picker = ImagePicker();
  bool _busy = false;

  AppServices get _s => context.read<AppServices>();
  bool get _selecting => _selectMode || _selected.isNotEmpty;

  void _endSelection() => setState(() {
        _selected.clear();
        _selectMode = false;
      });
  Folder? get _currentFolder => _currentId == null ? null : _tree.byId[_currentId];

  Future<void> _load() async {
    final db = _s.db;
    final project = await db.project(widget.projectId);
    if (project == null || project.deletedAt != null) {
      if (mounted) Navigator.pop(context);
      return;
    }
    final tree = FolderTree(await db.folders(widget.projectId));
    // Si la carpeta abierta fue eliminada (aquí u otro equipo), sube al
    // primer ancestro que siga existiendo.
    var current = _currentId;
    while (current != null && !tree.byId.containsKey(current)) {
      current = _deletedParent[current];
    }
    final photos = await db.photos(
      widget.projectId,
      folderId: current,
      onlyRoot: current == null,
      tag: _tag,
      withCloud: true,
    );
    final counts = await db.photoCountsByFolder(widget.projectId);
    final stats = (await db.projectStats())[widget.projectId] ?? const ProjectStats();
    if (!mounted) return;
    setState(() {
      _project = project;
      _tree = tree;
      _currentId = current;
      _photos = photos;
      _counts = counts;
      _stats = stats;
      _loading = false;
      _selected.removeWhere((id) => !photos.any((p) => p.id == id));
    });
    if (widget.openCamera && !_autoOpened) {
      _autoOpened = true;
      final profile = context.read<AuthService>().profile;
      if (project.status == ProjectStatus.activo && (profile?.canCapture ?? false)) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) _capture();
        });
      }
    }
  }

  /// Recuerda el padre de cada carpeta visitada (para subir si se borra).
  final Map<String, String?> _deletedParent = {};

  void _open(String? folderId) {
    if (folderId != null) _deletedParent[folderId] = _tree.byId[folderId]?.parentId;
    setState(() {
      _currentId = folderId;
      _selectMode = false;
      _selected.clear();
      _photos = [];
      _loading = true;
    });
    _load();
  }

  /// Fotos de una carpeta incluyendo sus subcarpetas.
  int _totalPhotos(String id) => _tree.descendantsOf(id).fold(0, (sum, f) => sum + (_counts[f] ?? 0));

  @override
  Widget build(BuildContext context) {
    final rev = context.watch<DataChanges>().revision;
    if (rev != _lastRev) {
      _lastRev = rev;
      _load();
    }
    final profile = context.watch<AuthService>().profile!;
    final project = _project;
    if (project == null) {
      return Scaffold(appBar: AppBar(), body: const Center(child: CircularProgressIndicator()));
    }
    final canCapture = profile.canCapture && project.status == ProjectStatus.activo;

    return PopScope(
      canPop: !_selecting && _currentId == null,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) return;
        if (_selecting) {
          _endSelection();
        } else {
          _open(_currentFolder?.parentId);
        }
      },
      child: Scaffold(
        appBar: _selecting ? _selectionBar(profile.canCapture) : null,
        body: Column(
          children: [
            if (!_selecting) _header(project, profile.canManageProjects, canCapture),
            if (_stats.remoteOnlyCount > 0 && _currentId == null)
              MaterialBanner(
                backgroundColor: NcColors.surface,
                leading: const Icon(Icons.cloud_sync_outlined, color: NcColors.gold),
                content: Text('${_stats.remoteOnlyCount} '
                    '${_stats.remoteOnlyCount == 1 ? 'foto aún no se sube' : 'fotos aún no se suben'} '
                    'desde otro celular. Aparecerán aquí cuando ese equipo tenga internet.'),
                actions: const [SizedBox.shrink()],
              ),
            if (project.status != ProjectStatus.activo)
              Container(
                width: double.infinity,
                color: NcColors.surfaceHigh,
                padding: const EdgeInsets.all(10),
                child: Text('Proyecto ${project.status.label.toLowerCase()}: no se pueden agregar fotos.',
                    textAlign: TextAlign.center, style: const TextStyle(color: NcColors.muted)),
              ),
            if (_tag != null)
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: InputChip(
                    avatar: const Icon(Icons.label_outline, size: 18),
                    label: Text('Etiqueta: $_tag'),
                    onDeleted: () {
                      _tag = null;
                      _load();
                    },
                  ),
                ),
              ),
            Expanded(child: _content(canCapture)),
          ],
        ),
        bottomNavigationBar: canCapture && !_selecting ? _captureBar() : null,
      ),
    );
  }

  /// Barra superior negra: atrás (con el nombre de la carpeta de arriba),
  /// acciones, y el nombre de la carpeta con su icono amarillo.
  Widget _header(Project project, bool isAdmin, bool canCapture) {
    final folder = _currentFolder;
    final parentLabel = folder == null
        ? 'Proyectos'
        : (folder.parentId != null && _tree.byId.containsKey(folder.parentId)
            ? _tree.byId[folder.parentId]!.name
            : project.code);
    final ancestors = _tree.ancestry(_currentId);
    final photoTotal = _currentId == null ? _stats.visibleCount : _totalPhotos(_currentId!);
    final pendingUp = _photos.where((p) => p.isLocal && !p.inCloud).length;
    final info = [
      if (folder == null) project.name,
      '$photoTotal ${photoTotal == 1 ? 'foto' : 'fotos'}',
      if (pendingUp > 0) '$pendingUp por subir',
    ].join(' · ');
    return Container(
      decoration: const BoxDecoration(
        color: NcColors.black,
        border: Border(bottom: BorderSide(color: NcColors.gold, width: 2)),
      ),
      child: SafeArea(
        bottom: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(4, 4, 4, 16),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(children: [
              Flexible(
                child: TextButton.icon(
                  style: TextButton.styleFrom(
                    foregroundColor: NcColors.gold,
                    minimumSize: const Size(44, 44),
                    textStyle: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
                  ),
                  onPressed: () => Navigator.maybePop(context),
                  icon: const Icon(Icons.arrow_back_ios_new, size: 20),
                  label: Text(parentLabel, overflow: TextOverflow.ellipsis),
                ),
              ),
              const Spacer(),
              if (canCapture)
                IconButton(
                  tooltip: 'Nueva carpeta aquí',
                  icon: const Icon(Icons.create_new_folder_outlined),
                  onPressed: _newFolder,
                ),
              IconButton(
                tooltip: 'Exportar proyecto',
                icon: const Icon(Icons.ios_share),
                onPressed: _stats.visibleCount == 0 ? null : _exportWhole,
              ),
              _menu(project, isAdmin),
            ]),
            if (ancestors.length > 1)
              SizedBox(
                height: 32,
                child: ListView(
                  scrollDirection: Axis.horizontal,
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                  children: [
                    for (final (i, part) in [
                      (id: null as String?, label: project.code),
                      for (final f in ancestors.take(ancestors.length - 1)) (id: f.id, label: f.name),
                    ].indexed) ...[
                      if (i > 0) const Icon(Icons.chevron_right, size: 18, color: NcColors.muted),
                      InkWell(
                        onTap: () => _open(part.id),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 6),
                          child: Text(part.label, style: const TextStyle(color: NcColors.goldSoft)),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 0),
              child: Row(children: [
                Icon(folder == null ? Icons.home_work_outlined : Icons.folder,
                    size: 40, color: folder == null ? NcColors.text : kFolderYellow),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text(folder?.name ?? project.code,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontSize: 30, height: 1.1, fontWeight: FontWeight.w800, letterSpacing: -0.4)),
                    Text(info,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontSize: 14, color: NcColors.goldSoft)),
                  ]),
                ),
              ]),
            ),
          ]),
        ),
      ),
    );
  }

  Widget _menu(Project project, bool isAdmin) => PopupMenuButton<String>(
        tooltip: 'Más opciones',
        onSelected: (v) async {
          switch (v) {
            case 'select':
              setState(() => _selectMode = true);
            case 'gallery':
              await _fromGallery();
            case 'tag':
              await _pickTagFilter();
            case 'info':
              _showInfo(project);
            case 'download':
              await _downloadCloud();
            case 'edit':
              await Navigator.push(
                  context, MaterialPageRoute(builder: (_) => ProjectFormScreen(project: project)));
            case 'delete':
              await _deleteProject(project);
          }
        },
        itemBuilder: (_) => [
          if (_photos.isNotEmpty)
            const PopupMenuItem(
                value: 'select', child: ListTile(leading: Icon(Icons.checklist), title: Text('Seleccionar fotos'))),
          PopupMenuItem(
              value: 'tag',
              child: ListTile(
                  leading: const Icon(Icons.label_outline),
                  title: Text(_tag == null ? 'Filtrar por etiqueta' : 'Etiqueta: $_tag'))),
          if (_stats.cloudOnlyCount > 0)
            PopupMenuItem(
                value: 'download',
                child: ListTile(
                    leading: const Icon(Icons.cloud_download_outlined),
                    title: const Text('Descargar fotos de la nube'),
                    subtitle: Text('${_stats.cloudOnlyCount} para tener sin internet'))),
          const PopupMenuItem(
              value: 'info', child: ListTile(leading: Icon(Icons.info_outline), title: Text('Información'))),
          if (isAdmin) ...[
            const PopupMenuItem(
                value: 'edit',
                child: ListTile(leading: Icon(Icons.edit_outlined), title: Text('Editar / cambiar estado'))),
            const PopupMenuItem(
                value: 'delete',
                child: ListTile(leading: Icon(Icons.delete_forever_outlined), title: Text('Eliminar proyecto'))),
          ],
        ],
      );

  /// Botón grande "Tomar fotos aquí" + galería, siempre a mano abajo.
  Widget _captureBar() => Container(
        decoration: const BoxDecoration(
          color: NcColors.surface,
          border: Border(top: BorderSide(color: NcColors.line)),
        ),
        child: SafeArea(
          top: false,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              SizedBox(
                width: double.infinity,
                height: 62,
                child: FilledButton.icon(
                  onPressed: _busy ? null : _capture,
                  style: FilledButton.styleFrom(textStyle: const TextStyle(fontSize: 19, fontWeight: FontWeight.w800)),
                  icon: _busy
                      ? const SizedBox(
                          width: 22, height: 22, child: CircularProgressIndicator(strokeWidth: 2.5, color: NcColors.onGold))
                      : const Icon(Icons.photo_camera_outlined, size: 26),
                  label: const Text('Tomar fotos aquí'),
                ),
              ),
              TextButton(
                onPressed: _busy ? null : _fromGallery,
                child: const Text('o agregar desde la galería', style: TextStyle(fontWeight: FontWeight.w600)),
              ),
            ]),
          ),
        ),
      );

  PreferredSizeWidget _selectionBar(bool canEdit) => AppBar(
        leading: IconButton(icon: const Icon(Icons.close), onPressed: _endSelection),
        title: Text(_selected.isEmpty ? 'Toca las fotos' : '${_selected.length} seleccionadas'),
        actions: [
          IconButton(
            tooltip: 'Seleccionar todo',
            icon: const Icon(Icons.select_all),
            onPressed: () => setState(() => _selected.addAll(_photos.map((p) => p.id))),
          ),
          IconButton(
            tooltip: 'Compartir como ZIP',
            icon: const Icon(Icons.ios_share),
            onPressed: _selected.isEmpty ? null : () => _export(only: {..._selected}),
          ),
          if (canEdit) ...[
            IconButton(
              tooltip: 'Mover a carpeta',
              icon: const Icon(Icons.drive_file_move_outline),
              onPressed: _selected.isEmpty ? null : _moveSelected,
            ),
            IconButton(
              tooltip: 'Enviar a papelera',
              icon: const Icon(Icons.delete_outline),
              onPressed: _selected.isEmpty ? null : _trashSelected,
            ),
          ],
        ],
      );

  Widget _content(bool canCapture) {
    if (_loading) return const Center(child: CircularProgressIndicator());
    final folders = _tag == null ? _tree.children(_currentId) : const <Folder>[];
    if (folders.isEmpty && _photos.isEmpty && !canCapture) {
      return EmptyState(
        icon: _currentId == null ? Icons.photo_camera_outlined : Icons.folder_open,
        title: _tag != null
            ? 'Sin fotos con la etiqueta "$_tag" aquí'
            : (_currentId == null ? 'Proyecto vacío' : 'Carpeta vacía'),
      );
    }
    final width = MediaQuery.of(context).size.width;
    final columns = (width / 95).floor().clamp(4, 10);
    final cache = (width / columns * MediaQuery.of(context).devicePixelRatio).round();
    final here = _currentFolder?.name ?? _project!.code;

    return CustomScrollView(
      slivers: [
        SliverPadding(
          padding: const EdgeInsets.fromLTRB(16, 14, 16, 0),
          sliver: SliverList.separated(
            itemCount: folders.length,
            separatorBuilder: (_, _) => const SizedBox(height: 8),
            itemBuilder: (_, i) => _FolderRow(
              folder: folders[i],
              photoCount: _totalPhotos(folders[i].id),
              subfolderCount: _tree.children(folders[i].id).length,
              onTap: () => _open(folders[i].id),
              onMore: canCapture ? () => _folderActions(folders[i]) : null,
            ),
          ),
        ),
        if (canCapture && _tag == null)
          SliverPadding(
            padding: EdgeInsets.fromLTRB(16, folders.isEmpty ? 0 : 8, 16, 0),
            sliver: SliverToBoxAdapter(
              child: _DashedButton(label: '+ Nueva carpeta aquí', onTap: _newFolder),
            ),
          ),
        SliverToBoxAdapter(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(20, 20, 8, 8),
            child: Row(children: [
              Expanded(
                child: Text(
                  _photos.isEmpty ? 'Fotos de $here' : 'Fotos de $here (${_photos.length})',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 19, fontWeight: FontWeight.w800),
                ),
              ),
              if (_photos.isNotEmpty)
                TextButton(onPressed: () => setState(() => _selectMode = true), child: const Text('Seleccionar')),
            ]),
          ),
        ),
        if (_photos.isEmpty)
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 24),
              child: Text(
                _tag != null
                    ? 'No hay fotos con la etiqueta "$_tag" aquí.'
                    : (canCapture
                        ? 'Aún no hay fotos aquí. Toca «Tomar fotos aquí» para empezar.'
                        : 'Aún no hay fotos aquí.'),
                style: const TextStyle(color: NcColors.muted),
              ),
            ),
          )
        else
          SliverPadding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            sliver: SliverGrid(
              gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                crossAxisCount: columns,
                mainAxisSpacing: 4,
                crossAxisSpacing: 4,
              ),
              delegate: SliverChildBuilderDelegate(
                (_, i) => ClipRRect(borderRadius: BorderRadius.circular(8), child: _photoTile(i, cache)),
                childCount: _photos.length,
              ),
            ),
          ),
        const SliverToBoxAdapter(child: SizedBox(height: 24)),
      ],
    );
  }

  Widget _photoTile(int i, int cache) {
    final ph = _photos[i];
    final selected = _selected.contains(ph.id);
    return GestureDetector(
      onTap: () {
        if (_selecting) {
          setState(() => selected ? _selected.remove(ph.id) : _selected.add(ph.id));
        } else {
          Navigator.push(
            context,
            MaterialPageRoute(
              builder: (_) => PhotoViewerScreen(photos: _photos, initialIndex: i, folders: _tree.byId.values.toList()),
            ),
          );
        }
      },
      onLongPress: () => setState(() => selected ? _selected.remove(ph.id) : _selected.add(ph.id)),
      child: Stack(
        fit: StackFit.expand,
        children: [
          Hero(tag: ph.id, child: PhotoThumb(photo: ph, cacheWidth: ph.isLocal ? cache : null)),
          if (ph.note.isNotEmpty || ph.tags.isNotEmpty)
            const Positioned(
              right: 4,
              bottom: 4,
              child: Icon(Icons.sticky_note_2, size: 16, color: Colors.white, shadows: [Shadow(blurRadius: 4)]),
            ),
          if (ph.isLocal && !ph.inCloud)
            const Positioned(
              left: 4,
              bottom: 4,
              child: Icon(Icons.cloud_upload, size: 14, color: Colors.white70, shadows: [Shadow(blurRadius: 4)]),
            ),
          if (_selecting)
            Container(
              color: selected ? NcColors.gold.withValues(alpha: 0.35) : Colors.black26,
              alignment: Alignment.topRight,
              padding: const EdgeInsets.all(4),
              child: Icon(selected ? Icons.check_circle : Icons.radio_button_unchecked,
                  color: selected ? NcColors.gold : Colors.white),
            ),
        ],
      ),
    );
  }

  // ------------------------------------------------------------ Acciones
  /// Etiquetas elegidas la última vez en la cámara (se mantienen mientras
  /// la pantalla del proyecto está abierta).
  Set<String> _cameraTags = {};

  Future<void> _capture() async {
    await _s.settings.setLastPlace(widget.projectId, _currentId);
    if (!mounted) return;
    if (!_s.settings.useSystemCamera) {
      final project = _project!;
      final folder = _currentFolder;
      final label = folder == null ? project.code : '${project.code} / ${_tree.pathName(folder.id)}';
      final r = await Navigator.of(context).push<CameraCaptureResult>(MaterialPageRoute(
        fullscreenDialog: true,
        builder: (_) => CameraCaptureScreen(
          project: project,
          folder: folder,
          destinationLabel: label,
          initialTags: _cameraTags,
        ),
      ));
      if (r == null || !mounted) return;
      _cameraTags = r.tags;
      if (r.fallback) return _captureWithSystemCamera();
      if (r.saved > 0 || r.failed > 0) {
        showSnack(
          context,
          '${r.saved} foto${r.saved == 1 ? '' : 's'} guardada${r.saved == 1 ? '' : 's'}'
          '${r.failed > 0 ? ' · ${r.failed} con error' : ''}',
          error: r.failed > 0,
        );
      }
      return;
    }
    return _captureWithSystemCamera();
  }

  Future<void> _captureWithSystemCamera() async {
    final project = _project!;
    final q = _s.settings.quality;
    var another = true;
    while (another && mounted) {
      another = false;
      final folder = _currentFolder;
      await _s.settings.setPendingCapture(project.id, folder?.id);
      final XFile? shot;
      try {
        shot = await _picker.pickImage(
          source: ImageSource.camera,
          maxWidth: q.maxDimension.toDouble(),
          maxHeight: q.maxDimension.toDouble(),
          imageQuality: q.quality,
        );
      } catch (e) {
        await _s.settings.setPendingCapture(null, null);
        if (mounted) _permissionError('cámara', e);
        return;
      }
      await _s.settings.setPendingCapture(null, null);
      if (shot == null || !mounted) return;

      setState(() => _busy = true);
      Photo photo;
      try {
        photo = await _s.photos.addPhoto(
          project: project,
          folder: folder,
          sourcePath: shot.path,
          source: PhotoSource.camara,
        );
      } catch (e) {
        if (mounted) showSnack(context, 'No se pudo guardar la foto: $e', error: true);
        return;
      } finally {
        _deleteQuietly(shot.path);
        if (mounted) setState(() => _busy = false);
      }
      if (!mounted) return;

      if (_s.settings.askDetailsAfterCapture) {
        final r = await showPhotoDetailsSheet(context,
            photo: photo, folders: _tree.byId.values.toList(), afterCapture: true);
        if (r != null) {
          if (r.note.isNotEmpty || r.tags.isNotEmpty || r.folder?.id != photo.folderId || r.moveToRoot) {
            await _s.photos.updatePhoto(photo, note: r.note, tags: r.tags, folder: r.folder, moveToRoot: r.moveToRoot);
          }
          another = r.another;
        }
      } else {
        // Modo ráfaga: vuelve a abrir la cámara hasta que el usuario cancele.
        another = true;
      }
    }
  }

  Future<void> _fromGallery() async {
    final project = _project!;
    final q = _s.settings.quality;
    final List<XFile> files;
    try {
      files = await _picker.pickMultiImage(
        maxWidth: q.maxDimension.toDouble(),
        maxHeight: q.maxDimension.toDouble(),
        imageQuality: q.quality,
      );
    } catch (e) {
      if (mounted) _permissionError('galería', e);
      return;
    }
    if (files.isEmpty || !mounted) return;
    final folder = _currentFolder;
    var ok = 0;
    await runWithProgress(context, 'Agregando ${files.length} fotos…', () async {
      for (final f in files) {
        try {
          await _s.photos.addPhoto(
            project: project,
            folder: folder,
            sourcePath: f.path,
            source: PhotoSource.galeria,
          );
          ok++;
        } catch (_) {}
        _deleteQuietly(f.path);
      }
    });
    if (mounted) showSnack(context, '$ok de ${files.length} fotos agregadas');
  }

  /// Baja los originales que están solo en la nube (para tenerlos sin
  /// internet o para exportar). Devuelve false si el usuario canceló.
  Future<bool> _downloadCloud({Set<String>? only, bool forExport = false}) async {
    final project = _project!;
    final n = await _s.cloud.cloudOnlyCount(project.id, only: only);
    if (n == 0 || !mounted) return true;
    if (forExport &&
        !await confirm(context,
            title: 'Descargar $n ${n == 1 ? 'foto' : 'fotos'} de la nube',
            message: 'Para armar el ZIP completo hay que bajar $n '
                '${n == 1 ? 'foto que está' : 'fotos que están'} solo en la nube. '
                'Usa internet (conviene Wi-Fi).',
            ok: 'Descargar')) {
      return false;
    }
    if (!mounted) return false;
    final r = await runWithProgress(context, 'Descargando $n fotos de la nube…',
        () => _s.cloud.downloadProject(project.id, only: only));
    if (mounted) {
      showSnack(
          context,
          r.failed == 0
              ? '${r.ok} fotos descargadas'
              : '${r.ok} descargadas · ${r.failed} no se pudieron bajar (¿sin internet?)',
          error: r.failed > 0);
    }
    return true;
  }

  /// Exportar el proyecto completo: ZIP o Google Drive.
  Future<void> _exportWhole() async {
    final project = _project!;
    final target = await chooseExportTarget(context, project);
    if (!mounted || target == null) return;
    if (target == 'drive') {
      await exportToDrive(context, project);
    } else {
      await _export();
    }
  }

  Future<void> _export({Set<String>? only}) async {
    final project = _project!;
    final box = context.findRenderObject() as RenderBox?;
    if (!await _downloadCloud(only: only, forExport: true) || !mounted) return;
    try {
      final result = await runWithProgress(
        context,
        'Generando ZIP…',
        () => _s.exporter.exportProject(project.id, onlyPhotoIds: only),
      );
      if (!mounted) return;
      if (result.missingCount > 0) {
        showSnack(context, '${result.missingCount} fotos no se encontraron en el dispositivo', error: true);
      }
      await SharePlus.instance.share(ShareParams(
        files: [XFile(result.file.path, mimeType: 'application/zip')],
        subject: '${project.code} - ${project.name} (${result.photoCount} fotos)',
        sharePositionOrigin: box == null ? null : box.localToGlobal(Offset.zero) & box.size,
      ));
      if (only != null && mounted) _endSelection();
    } catch (e) {
      if (mounted) showSnack(context, 'Error al exportar: $e', error: true);
    }
  }

  Future<void> _newFolder() async {
    final where = _currentFolder?.name ?? _project!.code;
    final name = await promptText(context, title: 'Nueva carpeta en "$where"', label: 'Nombre (ej: Tramo 1, Poste 15)');
    if (name == null || name.isEmpty) return;
    await _s.photos.createFolder(widget.projectId, name, parentId: _currentId);
  }

  Future<void> _folderActions(Folder f) async {
    final total = _totalPhotos(f.id);
    final action = await showModalBottomSheet<String>(
      context: context,
      builder: (c) => SafeArea(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          ListTile(
            leading: const Icon(Icons.folder, color: kFolderYellow),
            title: Text(f.name, style: const TextStyle(fontWeight: FontWeight.bold)),
            subtitle: Text('$total fotos'),
          ),
          ListTile(leading: const Icon(Icons.folder_open), title: const Text('Abrir'), onTap: () => Navigator.pop(c, 'open')),
          ListTile(leading: const Icon(Icons.edit), title: const Text('Renombrar'), onTap: () => Navigator.pop(c, 'rename')),
          ListTile(
            leading: const Icon(Icons.drive_file_move_outline),
            title: const Text('Eliminar carpeta y conservar fotos'),
            subtitle: const Text('Las fotos y subcarpetas pasan a la carpeta de arriba'),
            onTap: () => Navigator.pop(c, 'delete_keep'),
          ),
          ListTile(
            leading: Icon(Icons.delete_outline, color: Theme.of(c).colorScheme.error),
            title: Text('Eliminar carpeta con su contenido',
                style: TextStyle(color: Theme.of(c).colorScheme.error)),
            subtitle: Text('$total fotos a la Papelera (${AppConfig.trashRetentionDays} días para recuperarlas)'),
            onTap: () => Navigator.pop(c, 'delete_all'),
          ),
        ]),
      ),
    );
    if (!mounted || action == null) return;
    switch (action) {
      case 'open':
        _open(f.id);
      case 'rename':
        final name = await promptText(context, title: 'Renombrar carpeta', initial: f.name);
        if (name != null && name.isNotEmpty) await _s.photos.renameFolder(f, name);
      case 'delete_keep':
        await _s.photos.deleteFolder(f);
        if (mounted) showSnack(context, 'Carpeta "${f.name}" eliminada; su contenido subió un nivel');
      case 'delete_all':
        if (await confirm(context,
            title: 'Eliminar "${f.name}"',
            message: 'La carpeta, sus subcarpetas y $total fotos irán a la Papelera. '
                'Podrás restaurar las fotos durante ${AppConfig.trashRetentionDays} días.',
            ok: 'Eliminar',
            danger: true)) {
          final n = await _s.photos.deleteFolder(f, withContents: true);
          if (mounted) showSnack(context, '$n fotos enviadas a la Papelera');
        }
    }
  }

  /// Fotos seleccionadas que este usuario puede modificar.
  List<Photo> _editableSelected() {
    final profile = context.read<AuthService>().profile!;
    final sel = _photos.where((p) => _selected.contains(p.id)).toList();
    final ok = sel.where((p) => profile.canEditPhotoBy(p.authorId)).toList();
    if (ok.length < sel.length) {
      showSnack(context, '${sel.length - ok.length} fotos son de otros usuarios y no se modificarán');
    }
    return ok;
  }

  Future<void> _moveSelected() async {
    final target = await pickFolder(context, tree: _tree, projectLabel: _project!.code, current: _currentId);
    if (target == null || !mounted) return;
    final toFolder = target.folderId == null ? null : _tree.byId[target.folderId];
    final photos = _editableSelected();
    for (final ph in photos) {
      await _s.photos.updatePhoto(ph, folder: toFolder, moveToRoot: toFolder == null);
    }
    if (mounted) {
      _endSelection();
      showSnack(context, '${photos.length} fotos movidas a "${toFolder?.name ?? _project!.code}"');
    }
  }

  Future<void> _trashSelected() async {
    final n = _selected.length;
    if (!await confirm(context,
        title: 'Enviar $n fotos a la papelera',
        message: 'Podrás restaurarlas durante ${AppConfig.trashRetentionDays} días desde Papelera.',
        ok: 'Enviar',
        danger: true)) {
      return;
    }
    if (!mounted) return;
    await _s.photos.moveToTrash(_editableSelected());
    if (mounted) _endSelection();
  }

  Future<void> _pickTagFilter() async {
    final r = await showModalBottomSheet<String>(
      context: context,
      builder: (c) => SafeArea(
        child: ListView(shrinkWrap: true, children: [
          ListTile(title: const Text('Todas las etiquetas'), onTap: () => Navigator.pop(c, '*')),
          for (final t in kDefaultTags)
            ListTile(title: Text(t), selected: _tag == t, onTap: () => Navigator.pop(c, t)),
        ]),
      ),
    );
    if (r == null) return;
    _tag = r == '*' ? null : r;
    _load();
  }

  void _showInfo(Project p) {
    showDialog<void>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text(p.displayName),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (p.client.isNotEmpty) Text('Cliente: ${p.client}'),
            if (p.location.isNotEmpty) Text('Ubicación: ${p.location}'),
            Text('Estado: ${p.status.label}'),
            Text('Creado: ${fmtDate(p.createdAt)}'),
            Text('Carpetas: ${_tree.byId.length}'),
            const Divider(),
            Text('Fotos en este equipo: ${_stats.localCount} (${fmtBytes(_stats.localBytes)})'),
            Text('Solo en la nube: ${_stats.cloudOnlyCount}'),
            if (_stats.toUploadCount > 0) Text('Por subir a la nube: ${_stats.toUploadCount}'),
            if (_stats.remoteOnlyCount > 0) Text('Aún en otros celulares: ${_stats.remoteOnlyCount}'),
            Text('Sin exportar: ${_stats.unexportedCount}'),
            if (p.lastExportedAt != null) Text('Última exportación: ${fmtDateTime(p.lastExportedAt!)}'),
            if (p.description.isNotEmpty) ...[const Divider(), Text(p.description)],
          ],
        ),
        actions: [TextButton(onPressed: () => Navigator.pop(c), child: const Text('Cerrar'))],
      ),
    );
  }

  Future<void> _deleteProject(Project p) async {
    final total = _stats.localCount + _stats.cloudOnlyCount + _stats.remoteOnlyCount;
    final unexported = _stats.unexportedCount;
    if (!await confirm(context,
        title: 'Eliminar ${p.code}',
        message: [
          'El proyecto desaparecerá para todos los usuarios.',
          if (total > 0)
            'Sus $total fotos irán a la Papelera y se borrarán definitivamente del teléfono '
                'y de la nube en ${AppConfig.trashRetentionDays} días (hasta entonces se pueden recuperar).',
          if (unexported > 0) '\n⚠️ Hay $unexported fotos que nunca se exportaron desde este equipo.',
        ].join(' '),
        ok: 'Eliminar',
        danger: true)) {
      return;
    }
    final n = await _s.photos.deleteProject(p);
    if (mounted) showSnack(context, 'Proyecto eliminado · $n fotos a la Papelera');
  }

  void _permissionError(String what, Object e) {
    showDialog<void>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text('Sin acceso a la $what'),
        content: Text('Revisa que la app tenga permiso de $what en Ajustes del teléfono.\n\nDetalle: $e'),
        actions: [TextButton(onPressed: () => Navigator.pop(c), child: const Text('Entendido'))],
      ),
    );
  }

  void _deleteQuietly(String path) {
    try {
      File(path).deleteSync();
    } catch (_) {}
  }
}

class _FolderRow extends StatelessWidget {
  const _FolderRow({
    required this.folder,
    required this.photoCount,
    required this.subfolderCount,
    required this.onTap,
    this.onMore,
  });

  final Folder folder;
  final int photoCount;
  final int subfolderCount;
  final VoidCallback onTap;
  final VoidCallback? onMore;

  @override
  Widget build(BuildContext context) {
    final info = [
      '$photoCount ${photoCount == 1 ? 'foto' : 'fotos'}',
      if (subfolderCount > 0) '$subfolderCount ${subfolderCount == 1 ? 'carpeta' : 'carpetas'}',
    ].join(' · ');
    return Card(
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        onLongPress: onMore,
        child: SizedBox(
          height: 66,
          child: Row(children: [
            const SizedBox(width: 14),
            const Icon(Icons.folder, size: 36, color: kFolderYellow),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(folder.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w700)),
                  Text(info, style: const TextStyle(fontSize: 13, color: NcColors.muted)),
                ],
              ),
            ),
            if (onMore != null)
              IconButton(
                tooltip: 'Opciones de la carpeta',
                icon: const Icon(Icons.more_vert, color: NcColors.muted),
                onPressed: onMore,
              ),
            const Icon(Icons.chevron_right, color: NcColors.muted),
            const SizedBox(width: 8),
          ]),
        ),
      ),
    );
  }
}

class _DashedButton extends StatelessWidget {
  const _DashedButton({required this.label, required this.onTap});
  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return OutlinedButton(
      onPressed: onTap,
      style: OutlinedButton.styleFrom(
        minimumSize: const Size.fromHeight(52),
        foregroundColor: NcColors.goldSoft,
        side: const BorderSide(color: NcColors.line, width: 1.5),
        textStyle: const TextStyle(fontSize: 15, fontWeight: FontWeight.w700),
      ),
      child: Text(label),
    );
  }
}
