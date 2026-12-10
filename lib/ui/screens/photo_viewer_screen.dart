import 'dart:io';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';
import 'package:share_plus/share_plus.dart';

import '../../config.dart';
import '../../models/folder.dart';
import '../../models/photo.dart';
import '../../services/app_services.dart';
import '../../services/auth_service.dart';
import '../../utils/format.dart';
import '../widgets/common.dart';
import '../widgets/photo_details_sheet.dart';

class PhotoViewerScreen extends StatefulWidget {
  const PhotoViewerScreen({super.key, required this.photos, required this.initialIndex, required this.folders});
  final List<Photo> photos;
  final int initialIndex;
  final List<Folder> folders;

  @override
  State<PhotoViewerScreen> createState() => _PhotoViewerScreenState();
}

class _PhotoViewerScreenState extends State<PhotoViewerScreen> {
  late final PageController _page = PageController(initialPage: widget.initialIndex);
  late final List<Photo> _photos = [...widget.photos];
  late int _index = widget.initialIndex;
  late final FolderTree _tree = FolderTree(widget.folders);
  bool _showInfo = true;

  AppServices get _s => context.read<AppServices>();
  Photo get _current => _photos[_index];

  @override
  void dispose() {
    _page.dispose();
    super.dispose();
  }

  /// Fotos que se están bajando de la nube / que fallaron.
  final Set<String> _downloading = {};
  final Set<String> _failed = {};

  /// Baja el original de una foto que está solo en la nube.
  Future<Photo?> _ensureLocal(int i) async {
    final ph = _photos[i];
    if (ph.isLocal) return ph;
    if (_downloading.contains(ph.id)) return null;
    setState(() {
      _downloading.add(ph.id);
      _failed.remove(ph.id);
    });
    try {
      final full = await _s.cloud.downloadFull(ph);
      if (!mounted) return full;
      setState(() {
        final at = _photos.indexWhere((p) => p.id == ph.id);
        if (at >= 0) _photos[at] = full;
      });
      return full;
    } catch (_) {
      if (mounted) setState(() => _failed.add(ph.id));
      return null;
    } finally {
      if (mounted) setState(() => _downloading.remove(ph.id));
    }
  }

  Widget _image(int i) {
    final ph = _photos[i];
    if (ph.isLocal) {
      return Image.file(
        _s.photos.fileOf(ph),
        fit: BoxFit.contain,
        errorBuilder: (_, _, _) => const Icon(Icons.broken_image_outlined, color: Colors.white54, size: 64),
      );
    }
    if (!_downloading.contains(ph.id) && !_failed.contains(ph.id)) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _ensureLocal(i);
      });
    }
    final thumb = ph.thumbPath == null
        ? const SizedBox(width: 200, height: 200)
        : Image.file(File(_s.storage.absolute(ph.thumbPath!)), fit: BoxFit.contain, gaplessPlayback: true);
    return Stack(alignment: Alignment.center, children: [
      thumb,
      if (_failed.contains(ph.id))
        FilledButton.icon(
          onPressed: () => _ensureLocal(i),
          icon: const Icon(Icons.cloud_off),
          label: const Text('Sin internet · Reintentar'),
        )
      else
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
          decoration: BoxDecoration(color: Colors.black87, borderRadius: BorderRadius.circular(24)),
          child: const Row(mainAxisSize: MainAxisSize.min, children: [
            SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2)),
            SizedBox(width: 10),
            Text('Bajando de la nube…', style: TextStyle(color: Colors.white)),
          ]),
        ),
    ]);
  }

  Future<void> _edit() async {
    final r = await showPhotoDetailsSheet(context, photo: _current, folders: widget.folders);
    if (r == null) return;
    final updated = await _s.photos.updatePhoto(_current,
        note: r.note, tags: r.tags, folder: r.folder, moveToRoot: r.moveToRoot);
    setState(() => _photos[_index] = updated);
  }

  Future<void> _share() async {
    final box = context.findRenderObject() as RenderBox?;
    final ph = await _ensureLocal(_index);
    if (ph == null || !mounted) {
      if (mounted) showSnack(context, 'Espera a que la foto termine de bajar', error: true);
      return;
    }
    await SharePlus.instance.share(ShareParams(
      files: [XFile(_s.photos.fileOf(ph).path, mimeType: 'image/jpeg')],
      text: _current.note.isEmpty ? null : _current.note,
      sharePositionOrigin: box == null ? null : box.localToGlobal(Offset.zero) & box.size,
    ));
  }

  Future<void> _trash() async {
    if (!await confirm(context,
        title: 'Enviar a la papelera',
        message: 'Podrás restaurarla durante ${AppConfig.trashRetentionDays} días.',
        ok: 'Enviar',
        danger: true)) {
      return;
    }
    await _s.photos.moveToTrash([_current]);
    if (!mounted) return;
    setState(() {
      _photos.removeAt(_index);
      if (_index >= _photos.length) _index = _photos.length - 1;
    });
    if (_photos.isEmpty) Navigator.pop(context);
  }

  @override
  Widget build(BuildContext context) {
    if (_photos.isEmpty) return const Scaffold();
    final ph = _current;
    final canEdit = context.watch<AuthService>().profile?.canEditPhotoBy(ph.authorId) ?? false;
    final folderName = ph.folderId == null ? 'Raíz del proyecto' : _tree.pathName(ph.folderId);

    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        backgroundColor: Colors.black,
        foregroundColor: Colors.white,
        title: Text('${_index + 1} / ${_photos.length}'),
        actions: [
          IconButton(icon: const Icon(Icons.share), tooltip: 'Compartir', onPressed: _share),
          if (canEdit) ...[
            IconButton(icon: const Icon(Icons.edit_note), tooltip: 'Editar', onPressed: _edit),
            IconButton(icon: const Icon(Icons.delete_outline), tooltip: 'Papelera', onPressed: _trash),
          ],
        ],
      ),
      body: Stack(
        children: [
          PageView.builder(
            controller: _page,
            itemCount: _photos.length,
            onPageChanged: (i) => setState(() => _index = i),
            itemBuilder: (_, i) => GestureDetector(
              onTap: () => setState(() => _showInfo = !_showInfo),
              child: InteractiveViewer(
                maxScale: 6,
                child: Center(
                  child: Hero(
                    tag: _photos[i].id,
                    child: _image(i),
                  ),
                ),
              ),
            ),
          ),
          if (_showInfo)
            Positioned(
              left: 0,
              right: 0,
              bottom: 0,
              child: Container(
                padding: EdgeInsets.fromLTRB(16, 12, 16, 12 + MediaQuery.of(context).padding.bottom),
                color: Colors.black.withValues(alpha: 0.65),
                child: DefaultTextStyle(
                  style: const TextStyle(color: Colors.white, fontSize: 13),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text('${fmtDateTime(ph.takenAt)} · ${ph.authorName}',
                          style: const TextStyle(fontWeight: FontWeight.bold)),
                      Text('Carpeta: $folderName · ${fmtBytes(ph.sizeBytes)}'
                          '${ph.width != null ? ' · ${ph.width}×${ph.height}' : ''}'),
                      if (ph.hasLocation)
                        GestureDetector(
                          onTap: () {
                            Clipboard.setData(ClipboardData(text: fmtCoords(ph.latitude, ph.longitude)));
                            showSnack(context, 'Coordenadas copiadas');
                          },
                          child: Text(
                              'GPS: ${fmtCoords(ph.latitude, ph.longitude)} (±${ph.accuracy?.round() ?? '?'} m) ⧉'),
                        ),
                      if (ph.tags.isNotEmpty) Text('Etiquetas: ${ph.tags.join(', ')}'),
                      if (ph.note.isNotEmpty) Text('Nota: ${ph.note}'),
                      Text('${ph.fileName}${ph.inCloud ? ' · en la nube' : ' · por subir a la nube'}',
                          style: const TextStyle(color: Colors.white54, fontSize: 11)),
                    ],
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}
