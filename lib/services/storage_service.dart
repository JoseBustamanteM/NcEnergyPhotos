import 'dart:io';

import 'package:path/path.dart' as p;

/// Maneja dónde se guardan las fotos en el dispositivo.
///
/// Las fotos se guardan en la carpeta PRIVADA de la app (no aparecen en la
/// galería pública y no requieren permiso de almacenamiento). En la base de
/// datos se guarda la ruta RELATIVA, porque en iOS la ruta absoluta del
/// contenedor cambia entre actualizaciones.
class StorageService {
  StorageService(this.root);
  final Directory root;

  Directory get photosRoot => Directory(p.join(root.path, 'photos'));
  Directory get tempRoot => Directory(p.join(root.path, 'tmp'));
  Directory get thumbsRoot => Directory(p.join(root.path, 'thumbs'));

  /// Miniatura local de una foto (para las que están en la nube).
  String relativeThumbPath(String projectId, String photoId) =>
      p.join('thumbs', projectId, '$photoId.jpg');

  String relativePhotoPath(String projectId, String fileName) =>
      p.join('photos', projectId, fileName);

  File file(String relativePath) => File(p.join(root.path, relativePath));

  String absolute(String relativePath) => p.join(root.path, relativePath);

  /// Devuelve un nombre libre dentro de la carpeta del proyecto.
  String uniqueRelativePath(String projectId, String fileName) {
    var rel = relativePhotoPath(projectId, fileName);
    if (!file(rel).existsSync()) return rel;
    final base = p.basenameWithoutExtension(fileName);
    final ext = p.extension(fileName);
    var i = 2;
    while (file(rel).existsSync()) {
      rel = relativePhotoPath(projectId, '${base}_$i$ext');
      i++;
    }
    return rel;
  }

  Future<Directory> newTempDir(String prefix) async {
    await tempRoot.create(recursive: true);
    return tempRoot.createTemp('${prefix}_');
  }

  /// Borra temporales (exportaciones viejas, extracciones de ZIP).
  Future<void> cleanTemp({Duration olderThan = const Duration(hours: 6)}) async {
    if (!await tempRoot.exists()) return;
    final limit = DateTime.now().subtract(olderThan);
    await for (final e in tempRoot.list()) {
      try {
        final st = await e.stat();
        if (st.modified.isBefore(limit)) await e.delete(recursive: true);
      } catch (_) {}
    }
  }

  Future<int> usageBytes() async {
    if (!await photosRoot.exists()) return 0;
    var total = 0;
    await for (final e in photosRoot.list(recursive: true)) {
      if (e is File) total += await e.length();
    }
    return total;
  }
}
