import 'dart:io';

import 'package:image_picker/image_picker.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';
import 'package:share_plus/share_plus.dart';

import '../../data/local_db.dart';
import '../../models/folder.dart';
import '../../models/photo.dart';
import '../../models/project.dart';
import '../../services/app_services.dart';
import '../../services/auth_service.dart';
import '../../services/data_changes.dart';
import '../../utils/format.dart';
import '../widgets/common.dart';
import '../widgets/photo_details_sheet.dart';
import 'photo_viewer_screen.dart';
import 'project_form_screen.dart';

/// Filtro de carpeta: null = todas, '' = General (sin subcarpeta), id = subcarpeta.
typedef FolderFilter = String?;

class ProjectDetailScreen extends StatefulWidget {
  const ProjectDetailScreen({super.key, required this.projectId});
  final String projectId;

  @override
  State<ProjectDetailScreen> createState() => _ProjectDetailScreenState();
}

class _ProjectDetailScreenState extends State<ProjectDetailScreen> {
  Project? _project;
  List<Folder> _folders = [];
  List<Photo> _photos = [];
  ProjectStats _stats = const ProjectStats();
  FolderFilter _filter;
  String? _tag;
  bool _loading = true;
  int _lastRev = -1;
  final Set<String> _selected = {};
  final _picker = ImagePicker();
  bool _busy = false;

  AppServices get _s => context.read<AppServices>();
  bool get _selecting => _selected.isNotEmpty;

  Folder? get _currentFolder =>
      (_filter == null || _filter!.isEmpty) ? null : _folders.where((f) => f.id == _filter).firstOrNull;

  Future<void> _load() async {
    final db = _s.db;
    final project = await db.project(widget.projectId);
    if (project == null || project.deletedAt != null) {
      if (mounted) Navigator.pop(context);
      return;
    }
    final folders = await db.folders(widget.projectId);
    if (_filter != null && _filter!.isNotEmpty && !folders.any((f) => f.id == _filter)) _filter = null;
    final photos = await db.photos(
      widget.projectId,
      folderId: (_filter?.isNotEmpty ?? false) ? _filter : null,
      onlyRoot: _filter == '',
      tag: _tag,
    );
    final stats = (await db.projectStats())[widget.projectId] ?? const ProjectStats();
    if (!mounted) return;
    setState(() {
      _project = project;
      _folders = folders;
      _photos = photos;
      _stats = stats;
      _loading = false;
      _selected.removeWhere((id) => !photos.any((p) => p.id == id));
    });
  }

  void _setFilter(FolderFilter f) {
    _filter = f;
    _load();
  }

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
      canPop: !_selecting,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) setState(_selected.clear);
      },
      child: Scaffold(
        appBar: _selecting ? _selectionBar(profile.canCapture) : _normalBar(project, profile.canManageProjects, profile.canCapture),
        body: Column(
          children: [
            _folderBar(profile.canCapture),
            if (_stats.remoteOnlyCount > 0)
              MaterialBanner(
                leading: const Icon(Icons.devices_other),
                content: Text(
                    'Hay ${_stats.remoteOnlyCount} fotos de este proyecto en otros equipos. '
                    'Pídeles el ZIP y usa "Importar ZIP" para juntarlas aquí.'),
                actions: const [SizedBox.shrink()],
              ),
            if (project.status != ProjectStatus.activo)
              Container(
                width: double.infinity,
                color: Colors.blueGrey.withValues(alpha: 0.15),
                padding: const EdgeInsets.all(8),
                child: Text('Proyecto ${project.status.label.toLowerCase()}: no se pueden agregar fotos.',
                    textAlign: TextAlign.center),
              ),
            Expanded(child: _grid(canCapture)),
          ],
        ),
        floatingActionButton: canCapture && !_selecting
            ? Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  FloatingActionButton.small(
                    heroTag: 'gallery',
                    tooltip: 'Agregar desde galería',
                    onPressed: _busy ? null : _fromGallery,
                    child: const Icon(Icons.photo_library_outlined),
                  ),
                  const SizedBox(height: 12),
                  FloatingActionButton.large(
                    heroTag: 'camera',
                    tooltip: 'Tomar foto',
                    onPressed: _busy ? null : _capture,
                    child: _busy ? const CircularProgressIndicator() : const Icon(Icons.photo_camera, size: 36),
                  ),
                ],
              )
            : null,
      ),
    );
  }

  PreferredSizeWidget _normalBar(Project project, bool isAdmin, bool canCapture) => AppBar(
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(project.code),
            Text(project.name, style: const TextStyle(fontSize: 13), overflow: TextOverflow.ellipsis),
          ],
        ),
        actions: [
          IconButton(
            tooltip: 'Exportar ZIP',
            icon: const Icon(Icons.ios_share),
            onPressed: _stats.localCount == 0 ? null : () => _export(),
          ),
          PopupMenuButton<String>(
            onSelected: (v) async {
              switch (v) {
                case 'folder':
                  await _newFolder();
                case 'tag':
                  await _pickTagFilter();
                case 'info':
                  _showInfo(project);
                case 'edit':
                  await Navigator.push(context,
                      MaterialPageRoute(builder: (_) => ProjectFormScreen(project: project)));
                case 'delete':
                  await _deleteProject(project);
              }
            },
            itemBuilder: (_) => [
              if (canCapture)
                const PopupMenuItem(value: 'folder', child: ListTile(leading: Icon(Icons.create_new_folder_outlined), title: Text('Nueva subcarpeta'))),
              PopupMenuItem(value: 'tag', child: ListTile(leading: const Icon(Icons.label_outline), title: Text(_tag == null ? 'Filtrar por etiqueta' : 'Etiqueta: $_tag'))),
              const PopupMenuItem(value: 'info', child: ListTile(leading: Icon(Icons.info_outline), title: Text('Información'))),
              if (isAdmin) ...[
                const PopupMenuItem(value: 'edit', child: ListTile(leading: Icon(Icons.edit_outlined), title: Text('Editar / cambiar estado'))),
                const PopupMenuItem(value: 'delete', child: ListTile(leading: Icon(Icons.delete_forever_outlined), title: Text('Eliminar proyecto'))),
              ],
            ],
          ),
        ],
      );

  PreferredSizeWidget _selectionBar(bool canEdit) => AppBar(
        leading: IconButton(icon: const Icon(Icons.close), onPressed: () => setState(_selected.clear)),
        title: Text('${_selected.length} seleccionadas'),
        actions: [
          IconButton(
            tooltip: 'Seleccionar todo',
            icon: const Icon(Icons.select_all),
            onPressed: () => setState(() => _selected.addAll(_photos.map((p) => p.id))),
          ),
          IconButton(
            tooltip: 'Compartir como ZIP',
            icon: const Icon(Icons.ios_share),
            onPressed: () => _export(only: {..._selected}),
          ),
          if (canEdit) ...[
            IconButton(
              tooltip: 'Mover a subcarpeta',
              icon: const Icon(Icons.drive_file_move_outline),
              onPressed: _moveSelected,
            ),
            IconButton(
              tooltip: 'Enviar a papelera',
              icon: const Icon(Icons.delete_outline),
              onPressed: _trashSelected,
            ),
          ],
        ],
      );

  Widget _folderBar(bool canCreate) {
    Widget chip(String label, FolderFilter value, {Folder? folder}) => Padding(
          padding: const EdgeInsets.only(right: 6),
          child: GestureDetector(
            onLongPress: folder != null && canCreate ? () => _folderActions(folder) : null,
            child: ChoiceChip(
              label: Text(label),
              selected: _filter == value,
              onSelected: (_) => _setFilter(value),
            ),
          ),
        );
    return SizedBox(
      height: 52,
      child: ListView(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        children: [
          chip('Todas', null),
          chip('General', ''),
          for (final f in _folders) chip(f.name, f.id, folder: f),
          if (canCreate)
            ActionChip(
              avatar: const Icon(Icons.add, size: 18),
              label: const Text('Subcarpeta'),
              onPressed: _newFolder,
            ),
        ],
      ),
    );
  }

  Widget _grid(bool canCapture) {
    if (_loading) return const Center(child: CircularProgressIndicator());
    if (_photos.isEmpty) {
      return EmptyState(
        icon: Icons.photo_camera_outlined,
        title: _tag != null ? 'Sin fotos con la etiqueta "$_tag"' : 'Sin fotos aquí',
        subtitle: canCapture ? 'Toca el botón de la cámara para empezar.' : null,
        action: _tag != null
            ? TextButton(onPressed: () { _tag = null; _load(); }, child: const Text('Quitar filtro'))
            : null,
      );
    }
    final width = MediaQuery.of(context).size.width;
    final columns = (width / 130).floor().clamp(3, 8);
    final cache = (width / columns * MediaQuery.of(context).devicePixelRatio).round();
    return GridView.builder(
      padding: const EdgeInsets.fromLTRB(4, 0, 4, 120),
      gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
        crossAxisCount: columns,
        mainAxisSpacing: 4,
        crossAxisSpacing: 4,
      ),
      itemCount: _photos.length,
      itemBuilder: (_, i) {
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
                  builder: (_) => PhotoViewerScreen(photos: _photos, initialIndex: i, folders: _folders),
                ),
              );
            }
          },
          onLongPress: () => setState(() => selected ? _selected.remove(ph.id) : _selected.add(ph.id)),
          child: Stack(
            fit: StackFit.expand,
            children: [
              Hero(
                tag: ph.id,
                child: Image.file(
                  _s.photos.fileOf(ph),
                  fit: BoxFit.cover,
                  cacheWidth: cache,
                  gaplessPlayback: true,
                  errorBuilder: (_, _, _) => const ColoredBox(
                    color: Colors.black12,
                    child: Icon(Icons.broken_image_outlined),
                  ),
                ),
              ),
              if (ph.note.isNotEmpty || ph.tags.isNotEmpty)
                const Positioned(
                  right: 4,
                  bottom: 4,
                  child: Icon(Icons.sticky_note_2, size: 16, color: Colors.white, shadows: [Shadow(blurRadius: 4)]),
                ),
              if (ph.dirty)
                const Positioned(
                  left: 4,
                  bottom: 4,
                  child: Icon(Icons.cloud_upload, size: 14, color: Colors.white70, shadows: [Shadow(blurRadius: 4)]),
                ),
              if (_selecting)
                Container(
                  color: selected ? Colors.blue.withValues(alpha: 0.35) : Colors.transparent,
                  alignment: Alignment.topRight,
                  padding: const EdgeInsets.all(4),
                  child: Icon(selected ? Icons.check_circle : Icons.radio_button_unchecked, color: Colors.white),
                ),
            ],
          ),
        );
      },
    );
  }

  // ------------------------------------------------------------ Acciones
  Future<void> _capture() async {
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
        final r = await showPhotoDetailsSheet(context, photo: photo, folders: _folders, afterCapture: true);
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

  Future<void> _export({Set<String>? only}) async {
    final project = _project!;
    final box = context.findRenderObject() as RenderBox?;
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
      if (only != null && mounted) setState(_selected.clear);
    } catch (e) {
      if (mounted) showSnack(context, 'Error al exportar: $e', error: true);
    }
  }

  Future<void> _newFolder() async {
    final name = await promptText(context, title: 'Nueva subcarpeta', label: 'Nombre (ej: Tramo 1, Poste 15)');
    if (name == null || name.isEmpty) return;
    final f = await _s.photos.createFolder(widget.projectId, name);
    _setFilter(f.id);
  }

  Future<void> _folderActions(Folder f) async {
    final action = await showModalBottomSheet<String>(
      context: context,
      builder: (c) => SafeArea(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          ListTile(title: Text(f.name, style: const TextStyle(fontWeight: FontWeight.bold))),
          ListTile(leading: const Icon(Icons.edit), title: const Text('Renombrar'), onTap: () => Navigator.pop(c, 'rename')),
          ListTile(leading: const Icon(Icons.delete_outline), title: const Text('Eliminar subcarpeta'), subtitle: const Text('Las fotos pasan a "General"'), onTap: () => Navigator.pop(c, 'delete')),
        ]),
      ),
    );
    if (!mounted) return;
    if (action == 'rename') {
      final name = await promptText(context, title: 'Renombrar subcarpeta', initial: f.name);
      if (name != null && name.isNotEmpty) await _s.photos.renameFolder(f, name);
    } else if (action == 'delete') {
      if (await confirm(context, title: 'Eliminar "${f.name}"', message: 'Las fotos no se borran: quedan en "General".', ok: 'Eliminar', danger: true)) {
        await _s.photos.deleteFolder(f);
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
    final target = await showModalBottomSheet<Object>(
      context: context,
      builder: (c) => SafeArea(
        child: ListView(shrinkWrap: true, children: [
          const ListTile(title: Text('Mover a…', style: TextStyle(fontWeight: FontWeight.bold))),
          ListTile(leading: const Icon(Icons.folder_outlined), title: const Text('General'), onTap: () => Navigator.pop(c, '')),
          for (final f in _folders)
            ListTile(leading: const Icon(Icons.folder), title: Text(f.name), onTap: () => Navigator.pop(c, f)),
        ]),
      ),
    );
    if (target == null || !mounted) return;
    for (final ph in _editableSelected()) {
      if (target is Folder) {
        await _s.photos.updatePhoto(ph, folder: target);
      } else {
        await _s.photos.updatePhoto(ph, moveToRoot: true);
      }
    }
    if (mounted) setState(_selected.clear);
  }

  Future<void> _trashSelected() async {
    final n = _selected.length;
    if (!await confirm(context,
        title: 'Enviar $n fotos a la papelera',
        message: 'Podrás restaurarlas durante 30 días desde Papelera.',
        ok: 'Enviar',
        danger: true)) {
      return;
    }
    if (!mounted) return;
    await _s.photos.moveToTrash(_editableSelected());
    if (mounted) setState(_selected.clear);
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
            const Divider(),
            Text('Fotos en este equipo: ${_stats.localCount} (${fmtBytes(_stats.localBytes)})'),
            Text('Fotos en otros equipos: ${_stats.remoteOnlyCount}'),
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
    if (!await confirm(context,
        title: 'Eliminar ${p.code}',
        message: 'El proyecto se ocultará para todos los usuarios. Las fotos en cada celular NO se borran '
            'automáticamente. ¿Continuar?',
        ok: 'Eliminar',
        danger: true)) {
      return;
    }
    await _s.photos.deleteProject(p);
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
