import 'package:material_ui/material_ui.dart';

import '../../models/folder.dart';
import '../theme.dart';

const _folderYellow = kFolderYellow;

/// Muestra el árbol de carpetas y devuelve la elegida
/// (`folderId == null` = raíz del proyecto). Null si se cancela.
Future<({String? folderId})?> pickFolder(
  BuildContext context, {
  required FolderTree tree,
  required String projectLabel,
  String? current,
  String title = 'Mover a…',
}) {
  final items = tree.flatten();
  return showModalBottomSheet<({String? folderId})>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    builder: (c) => DraggableScrollableSheet(
      expand: false,
      initialChildSize: 0.6,
      maxChildSize: 0.9,
      builder: (_, scroll) => ListView(
        controller: scroll,
        children: [
          ListTile(title: Text(title, style: const TextStyle(fontWeight: FontWeight.bold))),
          ListTile(
            leading: const Icon(Icons.home_work_outlined),
            title: Text('$projectLabel (raíz del proyecto)'),
            selected: current == null,
            onTap: () => Navigator.pop(c, (folderId: null)),
          ),
          for (final it in items)
            ListTile(
              contentPadding: EdgeInsets.only(left: 16.0 + 24.0 * (it.depth + 1), right: 16),
              leading: const Icon(Icons.folder, color: _folderYellow),
              title: Text(it.folder.name),
              selected: it.folder.id == current,
              onTap: () => Navigator.pop(c, (folderId: it.folder.id)),
            ),
        ],
      ),
    ),
  );
}
