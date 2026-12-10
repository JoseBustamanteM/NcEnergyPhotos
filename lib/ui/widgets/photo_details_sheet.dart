import 'package:material_ui/material_ui.dart';

import '../../models/folder.dart';
import '../theme.dart';
import '../../models/photo.dart';

class PhotoDetailsResult {
  PhotoDetailsResult({required this.note, required this.tags, this.folder, this.moveToRoot = false, this.another = false});
  final String note;
  final List<String> tags;
  final Folder? folder;
  final bool moveToRoot;

  /// El usuario quiere tomar otra foto inmediatamente.
  final bool another;
}

/// Hoja inferior para agregar nota, etiquetas y subcarpeta a una foto.
Future<PhotoDetailsResult?> showPhotoDetailsSheet(
  BuildContext context, {
  required Photo photo,
  required List<Folder> folders,
  bool afterCapture = false,
}) {
  return showModalBottomSheet<PhotoDetailsResult>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    builder: (_) => _PhotoDetailsSheet(photo: photo, folders: folders, afterCapture: afterCapture),
  );
}

class _PhotoDetailsSheet extends StatefulWidget {
  const _PhotoDetailsSheet({required this.photo, required this.folders, required this.afterCapture});
  final Photo photo;
  final List<Folder> folders;
  final bool afterCapture;

  @override
  State<_PhotoDetailsSheet> createState() => _PhotoDetailsSheetState();
}

class _PhotoDetailsSheetState extends State<_PhotoDetailsSheet> {
  late final _note = TextEditingController(text: widget.photo.note);
  late final Set<String> _tags = {...widget.photo.tags};
  late String? _folderId = widget.photo.folderId;
  late final FolderTree _tree = FolderTree(widget.folders);

  @override
  void dispose() {
    _note.dispose();
    super.dispose();
  }

  void _close({bool another = false}) {
    final folder = widget.folders.where((f) => f.id == _folderId).firstOrNull;
    Navigator.pop(
      context,
      PhotoDetailsResult(
        note: _note.text.trim(),
        tags: kDefaultTags.where(_tags.contains).toList()
          ..addAll(_tags.where((t) => !kDefaultTags.contains(t))),
        folder: folder,
        moveToRoot: _folderId == null && widget.photo.folderId != null,
        another: another,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: EdgeInsets.only(
        left: 16,
        right: 16,
        bottom: MediaQuery.of(context).viewInsets.bottom + 16,
      ),
      child: SingleChildScrollView(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(widget.afterCapture ? 'Foto guardada ✔' : 'Detalles de la foto',
                style: Theme.of(context).textTheme.titleMedium),
            const SizedBox(height: 12),
            if (widget.folders.isNotEmpty) ...[
              DropdownButtonFormField<String?>(
                initialValue: _folderId,
                isExpanded: true,
                decoration: const InputDecoration(labelText: 'Carpeta', isDense: true),
                selectedItemBuilder: (_) => [
                  const Text('Raíz del proyecto'),
                  for (final it in _tree.flatten())
                    Text(_tree.pathName(it.folder.id), overflow: TextOverflow.ellipsis),
                ],
                items: [
                  const DropdownMenuItem(value: null, child: Text('Raíz del proyecto')),
                  for (final it in _tree.flatten())
                    DropdownMenuItem(
                      value: it.folder.id,
                      child: Padding(
                        padding: EdgeInsets.only(left: 16.0 * it.depth),
                        child: Row(children: [
                          const Icon(Icons.folder, size: 18, color: kFolderYellow),
                          const SizedBox(width: 8),
                          Flexible(child: Text(it.folder.name, overflow: TextOverflow.ellipsis)),
                        ]),
                      ),
                    ),
                ],
                onChanged: (v) => setState(() => _folderId = v),
              ),
              const SizedBox(height: 12),
            ],
            Wrap(
              spacing: 6,
              runSpacing: 0,
              children: [
                for (final t in {...kDefaultTags, ..._tags})
                  FilterChip(
                    label: Text(t),
                    selected: _tags.contains(t),
                    onSelected: (v) => setState(() => v ? _tags.add(t) : _tags.remove(t)),
                  ),
              ],
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _note,
              maxLines: 2,
              textCapitalization: TextCapitalization.sentences,
              decoration: const InputDecoration(labelText: 'Nota / observación', isDense: true),
            ),
            const SizedBox(height: 16),
            if (widget.afterCapture)
              Row(children: [
                Expanded(
                  child: OutlinedButton(onPressed: () => _close(), child: const Text('Terminar')),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: FilledButton.icon(
                    onPressed: () => _close(another: true),
                    icon: const Icon(Icons.photo_camera),
                    label: const Text('Otra foto'),
                  ),
                ),
              ])
            else
              FilledButton(onPressed: () => _close(), child: const Text('Guardar')),
          ],
        ),
      ),
    );
  }
}
