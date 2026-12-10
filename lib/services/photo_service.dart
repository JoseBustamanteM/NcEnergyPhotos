import 'dart:async';
import 'dart:io';

import 'package:geolocator/geolocator.dart';
import 'package:path/path.dart' as p;
import 'package:uuid/uuid.dart';

import '../config.dart';
import '../data/local_db.dart';
import '../models/folder.dart';
import '../models/photo.dart';
import '../models/project.dart';
import '../utils/format.dart';
import '../utils/naming.dart';
import 'audit_service.dart';
import 'data_changes.dart';
import 'image_processing.dart';
import 'settings_service.dart';
import 'storage_service.dart';

typedef CurrentUser = ({String? id, String name});

/// Operaciones de negocio sobre proyectos, subcarpetas y fotos.
class PhotoService {
  PhotoService({
    required this.db,
    required this.storage,
    required this.settings,
    required this.audit,
    required this.changes,
    required this.currentUser,
    this.onLocalChange,
    this.onPurge,
  });

  final LocalDb db;
  final StorageService storage;
  final SettingsService settings;
  final AuditService audit;
  final DataChanges changes;
  final CurrentUser Function() currentUser;

  /// Se llama cuando hay cambios que subir (normalmente: SyncService.requestSync).
  final void Function()? onLocalChange;

  /// Se llama al borrar definitivamente una foto que está en la nube
  /// (normalmente: CloudService.forget, que la borra de allá).
  Future<void> Function(Photo ph)? onPurge;

  static const _uuid = Uuid();

  void _changed() {
    changes.bump();
    onLocalChange?.call();
  }

  DateTime get _now => DateTime.now().toUtc();

  // ------------------------------------------------------------ Proyectos
  Future<Project> createProject({
    required String code,
    required String name,
    String description = '',
    String client = '',
    String location = '',
  }) async {
    final existing = await db.projectByCode(code.trim());
    if (existing != null) {
      throw StateError('Ya existe un proyecto con el código "${code.trim()}".');
    }
    final now = _now;
    final project = Project(
      id: _uuid.v4(),
      code: code.trim().toUpperCase(),
      name: name.trim(),
      description: description.trim(),
      client: client.trim(),
      location: location.trim(),
      createdBy: currentUser().id,
      createdAt: now,
      updatedAt: now,
      dirty: true,
    );
    await db.upsertProject(project);
    await audit.log('crear', entity: 'proyecto', entityId: project.id, projectId: project.id,
        details: project.displayName);
    _changed();
    return project;
  }

  Future<Project> updateProject(Project p) async {
    final updated = p.copyWith(updatedAt: _now, dirty: true);
    await db.db.update('projects', updated.toLocal()..remove('last_exported_at'),
        where: 'id = ?', whereArgs: [p.id]);
    await audit.log('editar', entity: 'proyecto', entityId: p.id, projectId: p.id,
        details: '${p.displayName} · ${p.status.label}');
    _changed();
    return updated;
  }

  /// Elimina el proyecto (solo admin). Todas sus fotos —las de este equipo y
  /// las de otros equipos— pasan a la Papelera, así cada celular las manda a
  /// su papelera al sincronizar. Se borran del teléfono y de la nube a los
  /// [AppConfig.trashRetentionDays] días (o antes, si se vacía la papelera).
  Future<int> deleteProject(Project p) async {
    final now = _now;
    final photos = await db.allProjectPhotos(p.id);
    await db.db.transaction((txn) async {
      for (final ph in photos) {
        await txn.update('photos', ph.copyWith(deletedAt: now, updatedAt: now, dirty: true).toLocal(),
            where: 'id = ?', whereArgs: [ph.id]);
      }
      await txn.update('projects', p.copyWith(deletedAt: now, updatedAt: now, dirty: true).toLocal()..remove('last_exported_at'),
          where: 'id = ?', whereArgs: [p.id]);
    });
    await audit.log('eliminar', entity: 'proyecto', entityId: p.id, projectId: p.id,
        details: '${p.displayName} · ${photos.length} fotos a la papelera');
    _changed();
    return photos.length;
  }

  /// Vuelve a mostrar un proyecto eliminado (solo admin).
  Future<void> restoreProject(Project p) async {
    final restored = Project.fromLocal({...p.toLocal(), 'deleted_at': null})
        .copyWith(updatedAt: _now, dirty: true);
    await db.db.update('projects', restored.toLocal()..remove('last_exported_at'),
        where: 'id = ?', whereArgs: [p.id]);
    await audit.log('restaurar', entity: 'proyecto', entityId: p.id, projectId: p.id, details: p.displayName);
    _changed();
  }

  // ---------------------------------------------------------- Subcarpetas
  Future<Folder> createFolder(String projectId, String name, {String? parentId}) async {
    final clean = name.trim();
    if (clean.isEmpty) throw StateError('El nombre no puede estar vacío.');
    final dup = await db.folderByName(projectId, clean, parentId: parentId);
    if (dup != null) return dup;
    final now = _now;
    final f = Folder(
      id: _uuid.v4(),
      projectId: projectId,
      parentId: parentId,
      name: clean,
      createdBy: currentUser().id,
      createdAt: now,
      updatedAt: now,
      dirty: true,
    );
    await db.upsertFolder(f);
    await audit.log('crear', entity: 'carpeta', entityId: f.id, projectId: projectId, details: clean);
    _changed();
    return f;
  }

  Future<void> renameFolder(Folder f, String name) async {
    await db.upsertFolder(f.copyWith(name: name.trim(), updatedAt: _now, dirty: true));
    await audit.log('renombrar', entity: 'carpeta', entityId: f.id, projectId: f.projectId,
        details: '${f.name} → ${name.trim()}');
    _changed();
  }

  /// Elimina una carpeta.
  ///
  /// - [withContents] = false: sus fotos y subcarpetas suben a la carpeta
  ///   superior (no se pierde nada).
  /// - [withContents] = true: la carpeta, sus subcarpetas y TODAS sus fotos
  ///   van a la Papelera. Devuelve cuántas fotos se enviaron.
  Future<int> deleteFolder(Folder f, {bool withContents = false}) async {
    final now = _now;
    final tree = FolderTree(await db.folders(f.projectId));
    var trashed = 0;
    if (withContents) {
      final ids = tree.descendantsOf(f.id);
      for (final id in ids) {
        for (final ph in await db.photos(f.projectId, folderId: id, includeRemote: true)) {
          await db.upsertPhoto(ph.copyWith(deletedAt: now, updatedAt: now, dirty: true));
          trashed++;
        }
        final folder = tree.byId[id];
        if (folder != null) await db.upsertFolder(folder.copyWith(deletedAt: now, updatedAt: now, dirty: true));
      }
    } else {
      for (final ph in await db.photos(f.projectId, folderId: f.id, includeRemote: true)) {
        await db.upsertPhoto(ph.copyWith(
            folderId: f.parentId, clearFolder: f.parentId == null, updatedAt: now, dirty: true));
      }
      for (final child in tree.children(f.id)) {
        await db.upsertFolder(child.copyWith(
            parentId: f.parentId, moveToRoot: f.parentId == null, updatedAt: now, dirty: true));
      }
      await db.upsertFolder(f.copyWith(deletedAt: now, updatedAt: now, dirty: true));
    }
    await audit.log('eliminar', entity: 'carpeta', entityId: f.id, projectId: f.projectId,
        details: withContents ? '${f.name} con $trashed fotos (a papelera)' : f.name);
    _changed();
    return trashed;
  }

  // ---------------------------------------------------------------- Fotos

  /// Guarda una foto (de cámara o galería) en el proyecto/subcarpeta.
  Future<Photo> addPhoto({
    required Project project,
    Folder? folder,
    required String sourcePath,
    required PhotoSource source,
    DateTime? takenAt,
    String note = '',
    List<String> tags = const [],
  }) async {
    final user = currentUser();
    final id = _uuid.v4();
    final when = (takenAt ?? DateTime.now()).toUtc();

    // GPS (se necesita antes de procesar, para la marca de agua).
    final posFuture = (settings.gps && source == PhotoSource.camara)
        ? _currentPosition()
        : Future<Position?>.value(null);

    final fileName = photoFileName(
      projectCode: project.code,
      takenAt: when,
      userName: user.name,
      photoId: id,
    );
    final rel = storage.uniqueRelativePath(project.id, fileName);

    final pos = await posFuture;
    final q = settings.quality;
    final result = await processImageInBackground(ProcessRequest(
      srcPath: sourcePath,
      dstPath: storage.absolute(rel),
      maxDimension: q.maxDimension,
      quality: q.quality,
      watermarkLines: (settings.watermark && source == PhotoSource.camara)
          ? [
              '${project.code} - ${project.name}${folder != null ? ' / ${folder.name}' : ''}',
              '${fmtDateTime(when)}  ${user.name}',
              if (pos != null) 'GPS ${fmtCoords(pos.latitude, pos.longitude)} (±${pos.accuracy.round()} m)',
            ]
          : null,
    ));

    final now = _now;
    final effectiveTakenAt = (takenAt == null && source != PhotoSource.camara && result.exifDate != null)
        ? result.exifDate!.toUtc()
        : when;
    final photo = Photo(
      id: id,
      projectId: project.id,
      folderId: folder?.id,
      fileName: p.basename(rel),
      localPath: rel,
      takenAt: effectiveTakenAt,
      latitude: pos?.latitude,
      longitude: pos?.longitude,
      accuracy: pos?.accuracy,
      note: note,
      tags: tags,
      sha256: result.sha256,
      sizeBytes: result.sizeBytes,
      width: result.width,
      height: result.height,
      authorId: user.id,
      authorName: user.name,
      deviceId: settings.deviceId,
      source: source,
      createdAt: now,
      updatedAt: now,
      dirty: true,
    );
    await db.upsertPhoto(photo);
    await audit.log('agregar', entity: 'foto', entityId: id, projectId: project.id,
        details: '${photo.fileName} (${source.name})');
    _changed();
    return photo;
  }

  Future<Photo> updatePhoto(Photo ph, {String? note, List<String>? tags, Folder? folder, bool moveToRoot = false}) async {
    final updated = ph.copyWith(
      note: note,
      tags: tags,
      folderId: folder?.id,
      clearFolder: moveToRoot,
      updatedAt: _now,
      dirty: true,
    );
    await db.upsertPhoto(updated);
    await audit.log('editar', entity: 'foto', entityId: ph.id, projectId: ph.projectId);
    _changed();
    return updated;
  }

  /// Envía a la papelera (borrado lógico; se puede restaurar).
  Future<void> moveToTrash(List<Photo> photos) async {
    final now = _now;
    for (final ph in photos) {
      await db.upsertPhoto(ph.copyWith(deletedAt: now, updatedAt: now, dirty: true));
      await audit.log('papelera', entity: 'foto', entityId: ph.id, projectId: ph.projectId,
          details: ph.fileName);
    }
    _changed();
  }

  /// Restaura una foto de la papelera. Si su carpeta ya no existe, vuelve a
  /// la raíz del proyecto. Si el proyecto fue eliminado, solo un admin
  /// puede restaurar (y se restaura también el proyecto).
  Future<void> restore(Photo ph, {bool isAdmin = false}) async {
    final project = await db.project(ph.projectId);
    if (project != null && project.deletedAt != null) {
      if (!isAdmin) {
        throw StateError('El proyecto ${project.code} fue eliminado. Solo un administrador puede restaurarlo.');
      }
      await restoreProject(project);
    }
    final folder = ph.folderId == null ? null : await db.folder(ph.folderId!);
    final folderGone = ph.folderId != null && (folder == null || folder.deletedAt != null);
    await db.upsertPhoto(ph.copyWith(clearDeleted: true, clearFolder: folderGone, updatedAt: _now, dirty: true));
    await audit.log('restaurar', entity: 'foto', entityId: ph.id, projectId: ph.projectId,
        details: ph.fileName);
    _changed();
  }

  /// Borra definitivamente la foto: del teléfono y de la nube. La cabecera
  /// queda marcada como eliminada (para que otros equipos también la oculten).
  Future<void> purge(Photo ph) async {
    for (final rel in [ph.localPath, ph.thumbPath]) {
      if (rel == null) continue;
      try {
        final f = storage.file(rel);
        if (await f.exists()) await f.delete();
      } catch (_) {}
    }
    await db.clearLocalPath(ph.id);
    if (ph.inCloud) {
      try {
        await onPurge?.call(ph);
      } catch (_) {
        // queda en la cola de borrado de la nube
      }
    }
    await audit.log('borrar_definitivo', entity: 'foto', entityId: ph.id, projectId: ph.projectId,
        details: ph.fileName);
    _changed();
  }

  /// Vacía de la papelera (teléfono y nube) lo que lleva más de N días.
  Future<int> purgeExpired() async {
    final limit = DateTime.now().subtract(const Duration(days: AppConfig.trashRetentionDays));
    var n = 0;
    for (final ph in await db.trash()) {
      if (ph.deletedAt != null && ph.deletedAt!.isBefore(limit)) {
        await purge(ph);
        n++;
      }
    }
    return n;
  }

  File fileOf(Photo ph) => storage.file(ph.localPath!);

  // ------------------------------------------------------------------ GPS
  Position? _lastPos;
  DateTime? _lastPosAt;

  /// Posición actual. En ráfaga reutiliza una lectura de menos de 30 s para
  /// no esperar al GPS en cada foto.
  Future<Position?> _currentPosition() async {
    final at = _lastPosAt;
    if (_lastPos != null && at != null && DateTime.now().difference(at) < const Duration(seconds: 30)) {
      return _lastPos;
    }
    final p = await _readPosition();
    if (p != null) {
      _lastPos = p;
      _lastPosAt = DateTime.now();
    }
    return p;
  }

  Future<Position?> _readPosition() async {
    try {
      if (!await Geolocator.isLocationServiceEnabled()) return null;
      var perm = await Geolocator.checkPermission();
      if (perm == LocationPermission.denied) {
        perm = await Geolocator.requestPermission();
      }
      if (perm == LocationPermission.denied || perm == LocationPermission.deniedForever) {
        return null;
      }
      try {
        return await Geolocator.getCurrentPosition(
          locationSettings: const LocationSettings(
            accuracy: LocationAccuracy.high,
            timeLimit: Duration(seconds: 8),
          ),
        );
      } on TimeoutException {
        return await Geolocator.getLastKnownPosition();
      }
    } catch (_) {
      return null;
    }
  }
}
