import 'package:sqflite/sqflite.dart';

import '../models/folder.dart';
import '../models/photo.dart';
import '../models/project.dart';

/// Base de datos local (SQLite). Es la "fuente de verdad" en el dispositivo:
/// la app funciona 100 % offline y Supabase se sincroniza cuando hay red.
class LocalDb {
  LocalDb._(this.db);
  final Database db;

  static const _version = 3;

  static Future<LocalDb> open(String path, {DatabaseFactory? factory}) async {
    final f = factory ?? databaseFactory;
    final db = await f.openDatabase(
      path,
      options: OpenDatabaseOptions(
        version: _version,
        onConfigure: (db) => db.execute('PRAGMA foreign_keys = ON'),
        onCreate: (db, v) => _create(db),
        onUpgrade: (db, from, to) async {
          // v2: carpetas anidadas.
          if (from < 2) await db.execute('ALTER TABLE folders ADD COLUMN parent_id TEXT');
          // v3: fotos en la nube.
          if (from < 3) {
            await db.execute('ALTER TABLE photos ADD COLUMN in_cloud INTEGER NOT NULL DEFAULT 0');
            await db.execute('ALTER TABLE photos ADD COLUMN thumb_path TEXT');
          }
        },
      ),
    );
    return LocalDb._(db);
  }

  static Future<void> _create(Database db) async {
    final b = db.batch();
    b.execute('''
      CREATE TABLE projects(
        id TEXT PRIMARY KEY,
        code TEXT NOT NULL,
        name TEXT NOT NULL,
        description TEXT NOT NULL DEFAULT '',
        client TEXT NOT NULL DEFAULT '',
        location TEXT NOT NULL DEFAULT '',
        status TEXT NOT NULL DEFAULT 'activo',
        created_by TEXT,
        created_at TEXT NOT NULL,
        updated_at TEXT NOT NULL,
        deleted_at TEXT,
        dirty INTEGER NOT NULL DEFAULT 0,
        last_exported_at TEXT
      )''');
    b.execute('''
      CREATE TABLE folders(
        id TEXT PRIMARY KEY,
        project_id TEXT NOT NULL REFERENCES projects(id) ON DELETE CASCADE,
        parent_id TEXT,
        name TEXT NOT NULL,
        created_by TEXT,
        created_at TEXT NOT NULL,
        updated_at TEXT NOT NULL,
        deleted_at TEXT,
        dirty INTEGER NOT NULL DEFAULT 0
      )''');
    b.execute('''
      CREATE TABLE photos(
        id TEXT PRIMARY KEY,
        project_id TEXT NOT NULL REFERENCES projects(id) ON DELETE CASCADE,
        folder_id TEXT,
        file_name TEXT NOT NULL,
        local_path TEXT,
        taken_at TEXT NOT NULL,
        latitude REAL,
        longitude REAL,
        accuracy REAL,
        note TEXT NOT NULL DEFAULT '',
        tags TEXT NOT NULL DEFAULT '[]',
        sha256 TEXT NOT NULL,
        size_bytes INTEGER NOT NULL,
        width INTEGER,
        height INTEGER,
        author_id TEXT,
        author_name TEXT NOT NULL DEFAULT '',
        device_id TEXT NOT NULL DEFAULT '',
        source TEXT NOT NULL DEFAULT 'camara',
        created_at TEXT NOT NULL,
        updated_at TEXT NOT NULL,
        deleted_at TEXT,
        dirty INTEGER NOT NULL DEFAULT 0,
        in_cloud INTEGER NOT NULL DEFAULT 0,
        thumb_path TEXT
      )''');
    b.execute('CREATE INDEX idx_photos_project ON photos(project_id, deleted_at, taken_at)');
    b.execute('CREATE INDEX idx_photos_sha ON photos(project_id, sha256)');
    b.execute('CREATE INDEX idx_folders_project ON folders(project_id)');
    b.execute('''
      CREATE TABLE audit_log(
        id TEXT PRIMARY KEY,
        user_id TEXT,
        user_name TEXT NOT NULL DEFAULT '',
        action TEXT NOT NULL,
        entity TEXT NOT NULL,
        entity_id TEXT,
        project_id TEXT,
        details TEXT NOT NULL DEFAULT '',
        device_id TEXT NOT NULL DEFAULT '',
        created_at TEXT NOT NULL,
        dirty INTEGER NOT NULL DEFAULT 1
      )''');
    b.execute('CREATE TABLE kv(key TEXT PRIMARY KEY, value TEXT)');
    await b.commit(noResult: true);
  }

  Future<void> close() => db.close();

  // ---------------------------------------------------------------- KV
  Future<String?> getKv(String key) async {
    final r = await db.query('kv', where: 'key = ?', whereArgs: [key]);
    return r.isEmpty ? null : r.first['value'] as String?;
  }

  Future<void> setKv(String key, String? value) => db.insert(
      'kv', {'key': key, 'value': value},
      conflictAlgorithm: ConflictAlgorithm.replace);

  // ---------------------------------------------------------- Projects
  Future<List<Project>> projects({bool includeDeleted = false}) async {
    final r = await db.query('projects',
        where: includeDeleted ? null : 'deleted_at IS NULL',
        orderBy: 'updated_at DESC');
    return r.map(Project.fromLocal).toList();
  }

  Future<Project?> project(String id) async {
    final r = await db.query('projects', where: 'id = ?', whereArgs: [id]);
    return r.isEmpty ? null : Project.fromLocal(r.first);
  }

  Future<Project?> projectByCode(String code) async {
    final r = await db.query('projects',
        where: 'lower(code) = lower(?) AND deleted_at IS NULL', whereArgs: [code]);
    return r.isEmpty ? null : Project.fromLocal(r.first);
  }

  Future<void> upsertProject(Project p) => db.insert('projects', p.toLocal(),
      conflictAlgorithm: ConflictAlgorithm.replace);

  /// Inserta/actualiza respetando columnas solo-locales (last_exported_at).
  Future<void> mergeRemoteProject(Project p) async {
    final existing = await project(p.id);
    if (existing != null && existing.dirty) return; // gana el cambio local pendiente
    if (existing == null) {
      await db.insert('projects', p.toLocal());
    } else {
      await db.update('projects', p.toLocal(), where: 'id = ?', whereArgs: [p.id]);
    }
  }

  Future<void> markProjectExported(String id, DateTime at) => db.update(
      'projects', {'last_exported_at': at.toUtc().toIso8601String()},
      where: 'id = ?', whereArgs: [id]);

  /// Estadísticas por proyecto: locales, solo en la nube, solo en otros
  /// equipos (aún sin subir), por subir desde aquí y sin exportar.
  Future<Map<String, ProjectStats>> projectStats() async {
    final r = await db.rawQuery('''
      SELECT p.id AS id,
        SUM(CASE WHEN ph.id IS NOT NULL AND ph.local_path IS NOT NULL THEN 1 ELSE 0 END) AS local_count,
        SUM(CASE WHEN ph.id IS NOT NULL AND ph.local_path IS NULL AND ph.in_cloud = 0 THEN 1 ELSE 0 END) AS remote_count,
        SUM(CASE WHEN ph.id IS NOT NULL AND ph.local_path IS NULL AND ph.in_cloud = 1 THEN 1 ELSE 0 END) AS cloud_count,
        SUM(CASE WHEN ph.local_path IS NOT NULL AND ph.in_cloud = 0 THEN 1 ELSE 0 END) AS to_upload,
        SUM(CASE WHEN ph.local_path IS NOT NULL AND (p.last_exported_at IS NULL OR ph.created_at > p.last_exported_at) THEN 1 ELSE 0 END) AS unexported,
        SUM(CASE WHEN ph.local_path IS NOT NULL THEN ph.size_bytes ELSE 0 END) AS bytes
      FROM projects p
      LEFT JOIN photos ph ON ph.project_id = p.id AND ph.deleted_at IS NULL
      WHERE p.deleted_at IS NULL
      GROUP BY p.id''');
    return {
      for (final m in r)
        m['id'] as String: ProjectStats(
          localCount: (m['local_count'] as int?) ?? 0,
          remoteOnlyCount: (m['remote_count'] as int?) ?? 0,
          cloudOnlyCount: (m['cloud_count'] as int?) ?? 0,
          toUploadCount: (m['to_upload'] as int?) ?? 0,
          unexportedCount: (m['unexported'] as int?) ?? 0,
          localBytes: (m['bytes'] as int?) ?? 0,
        )
    };
  }

  // ----------------------------------------------------------- Folders
  Future<List<Folder>> folders(String projectId) async {
    final r = await db.query('folders',
        where: 'project_id = ? AND deleted_at IS NULL',
        whereArgs: [projectId],
        orderBy: 'name COLLATE NOCASE');
    return r.map(Folder.fromLocal).toList();
  }

  Future<Folder?> folder(String id) async {
    final r = await db.query('folders', where: 'id = ?', whereArgs: [id]);
    return r.isEmpty ? null : Folder.fromLocal(r.first);
  }

  /// Carpeta con ese nombre dentro de [parentId] (null = raíz del proyecto).
  Future<Folder?> folderByName(String projectId, String name, {String? parentId}) async {
    final r = await db.query('folders',
        where: 'project_id = ? AND lower(name) = lower(?) AND deleted_at IS NULL AND '
            '${parentId == null ? 'parent_id IS NULL' : 'parent_id = ?'}',
        whereArgs: [projectId, name.trim(), ?parentId]);
    return r.isEmpty ? null : Folder.fromLocal(r.first);
  }

  /// Fotos visibles (locales o en la nube) por carpeta (clave null = raíz).
  Future<Map<String?, int>> photoCountsByFolder(String projectId) async {
    final r = await db.rawQuery('''
      SELECT folder_id, COUNT(*) AS n FROM photos
      WHERE project_id = ? AND deleted_at IS NULL AND (local_path IS NOT NULL OR in_cloud = 1)
      GROUP BY folder_id''', [projectId]);
    return {for (final m in r) m['folder_id'] as String?: (m['n'] as int?) ?? 0};
  }

  Future<void> upsertFolder(Folder f) => db.insert('folders', f.toLocal(),
      conflictAlgorithm: ConflictAlgorithm.replace);

  Future<void> mergeRemoteFolder(Folder f) async {
    final existing = await folder(f.id);
    if (existing != null && existing.dirty) return;
    await upsertFolder(f);
  }

  // ------------------------------------------------------------ Photos
  Future<List<Photo>> photos(
    String projectId, {
    String? folderId,
    bool onlyRoot = false,
    String? tag,
    String? search,
    bool includeRemote = false,
    bool withCloud = false,
  }) async {
    final where = <String>['project_id = ?', 'deleted_at IS NULL'];
    final args = <Object?>[projectId];
    if (!includeRemote) {
      where.add(withCloud ? '(local_path IS NOT NULL OR in_cloud = 1)' : 'local_path IS NOT NULL');
    }
    if (onlyRoot) {
      where.add('folder_id IS NULL');
    } else if (folderId != null) {
      where.add('folder_id = ?');
      args.add(folderId);
    }
    if (tag != null) {
      where.add('tags LIKE ?');
      args.add('%"$tag"%');
    }
    if (search != null && search.trim().isNotEmpty) {
      where.add('(note LIKE ? OR file_name LIKE ? OR author_name LIKE ?)');
      final s = '%${search.trim()}%';
      args.addAll([s, s, s]);
    }
    final r = await db.query('photos',
        where: where.join(' AND '), whereArgs: args, orderBy: 'taken_at DESC');
    return r.map(Photo.fromLocal).toList();
  }

  Future<Photo?> photo(String id) async {
    final r = await db.query('photos', where: 'id = ?', whereArgs: [id]);
    return r.isEmpty ? null : Photo.fromLocal(r.first);
  }

  Future<Photo?> photoBySha(String projectId, String sha) async {
    final r = await db.query('photos',
        where: 'project_id = ? AND sha256 = ? AND local_path IS NOT NULL AND deleted_at IS NULL',
        whereArgs: [projectId, sha],
        limit: 1);
    return r.isEmpty ? null : Photo.fromLocal(r.first);
  }

  Future<void> upsertPhoto(Photo p) => db.insert('photos', p.toLocal(),
      conflictAlgorithm: ConflictAlgorithm.replace);

  /// Cabecera llegada desde Supabase: no pisa rutas locales ni cambios pendientes.
  Future<void> mergeRemotePhoto(Photo p) async {
    final existing = await photo(p.id);
    if (existing == null) {
      await db.insert('photos', p.toLocal());
      return;
    }
    if (existing.dirty) return;
    final merged = p.toLocal()
      ..['local_path'] = existing.localPath
      ..['thumb_path'] = existing.thumbPath;
    await db.update('photos', merged, where: 'id = ?', whereArgs: [p.id]);
  }

  /// Todas las fotos de un proyecto (locales y remotas, sin borrar).
  Future<List<Photo>> allProjectPhotos(String projectId) async {
    final r = await db.query('photos',
        where: 'project_id = ? AND deleted_at IS NULL', whereArgs: [projectId]);
    return r.map(Photo.fromLocal).toList();
  }

  /// Papelera: fotos eliminadas que aún ocupan espacio (aquí o en la nube).
  Future<List<Photo>> trash() async {
    final r = await db.query('photos',
        where: 'deleted_at IS NOT NULL AND (local_path IS NOT NULL OR in_cloud = 1)',
        orderBy: 'deleted_at DESC');
    return r.map(Photo.fromLocal).toList();
  }

  Future<void> deletePhotoRow(String id) =>
      db.delete('photos', where: 'id = ?', whereArgs: [id]);

  Future<void> clearLocalPath(String id) =>
      db.update('photos', {'local_path': null}, where: 'id = ?', whereArgs: [id]);

  // ------------------------------------------------------------- Nube
  /// Fotos de este equipo que aún no se suben (las más antiguas primero).
  Future<List<Photo>> photosToUpload({int limit = 50}) async {
    final r = await db.query('photos',
        where: 'local_path IS NOT NULL AND deleted_at IS NULL AND in_cloud = 0',
        orderBy: 'created_at', limit: limit);
    return r.map(Photo.fromLocal).toList();
  }

  Future<int> toUploadCount() async {
    final r = await db.rawQuery(
        'SELECT COUNT(*) AS n FROM photos WHERE local_path IS NOT NULL AND deleted_at IS NULL AND in_cloud = 0');
    return (r.first['n'] as int?) ?? 0;
  }

  /// Fotos en la nube sin miniatura local (para mostrarlas en la grilla).
  Future<List<Photo>> photosMissingThumb({int limit = 200}) async {
    final r = await db.query('photos',
        where: 'local_path IS NULL AND thumb_path IS NULL AND in_cloud = 1 AND deleted_at IS NULL',
        orderBy: 'taken_at DESC', limit: limit);
    return r.map(Photo.fromLocal).toList();
  }

  /// Fotos eliminadas hace más de [olderThan] que siguen en la nube.
  Future<List<Photo>> expiredInCloud(DateTime olderThan) async {
    final r = await db.query('photos',
        where: 'deleted_at IS NOT NULL AND deleted_at < ? AND in_cloud = 1',
        whereArgs: [olderThan.toUtc().toIso8601String()]);
    return r.map(Photo.fromLocal).toList();
  }

  /// Marca la foto como subida (y pendiente de avisar al servidor).
  Future<void> markUploaded(String id, String updatedAt) => db.update(
      'photos', {'in_cloud': 1, 'dirty': 1, 'updated_at': updatedAt},
      where: 'id = ?', whereArgs: [id]);

  /// Datos solo-locales: no cambian `dirty` ni `updated_at`.
  Future<void> setLocalFiles(String id, {String? localPath, String? thumbPath}) => db.update(
      'photos', {'local_path': ?localPath, 'thumb_path': ?thumbPath},
      where: 'id = ?', whereArgs: [id]);

  /// La imagen ya no está en la nube (se borró de allá).
  Future<void> clearCloud(String id) => db.update(
      'photos', {'in_cloud': 0, 'thumb_path': null}, where: 'id = ?', whereArgs: [id]);

  // -------------------------------------------------------------- Sync
  Future<List<Map<String, Object?>>> dirtyRows(String table) =>
      db.query(table, where: 'dirty = 1');

  Future<void> markClean(String table, String id, String updatedAt) => db.update(
      table, {'dirty': 0},
      where: 'id = ? AND updated_at = ?', whereArgs: [id, updatedAt]);

  Future<void> markAuditClean(String id) =>
      db.update('audit_log', {'dirty': 0}, where: 'id = ?', whereArgs: [id]);

  Future<int> pendingCount() async {
    final r = await db.rawQuery('''
      SELECT (SELECT COUNT(*) FROM projects WHERE dirty = 1)
           + (SELECT COUNT(*) FROM folders WHERE dirty = 1)
           + (SELECT COUNT(*) FROM photos WHERE dirty = 1) AS n''');
    return (r.first['n'] as int?) ?? 0;
  }

  // ------------------------------------------------------------- Audit
  Future<void> insertAudit(Map<String, Object?> row) => db.insert('audit_log', row);

  Future<List<Map<String, Object?>>> recentAudit({int limit = 200}) =>
      db.query('audit_log', orderBy: 'created_at DESC', limit: limit);

}

class ProjectStats {
  const ProjectStats({
    this.localCount = 0,
    this.remoteOnlyCount = 0,
    this.unexportedCount = 0,
    this.localBytes = 0,
    this.cloudOnlyCount = 0,
    this.toUploadCount = 0,
  });
  final int localCount;

  /// Fotos que están solo en otro equipo (todavía no se suben a la nube).
  final int remoteOnlyCount;

  /// Fotos de otros equipos que se pueden ver desde la nube.
  final int cloudOnlyCount;

  /// Fotos de este equipo que faltan por subir a la nube.
  final int toUploadCount;

  /// Todas las fotos que se pueden ver en este equipo.
  int get visibleCount => localCount + cloudOnlyCount;
  final int unexportedCount;
  final int localBytes;
}
