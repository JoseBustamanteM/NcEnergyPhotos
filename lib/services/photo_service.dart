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
  });

  final LocalDb db;
  final StorageService storage;
  final SettingsService settings;
  final AuditService audit;
  final DataChanges changes;
  final CurrentUser Function() currentUser;

  /// Se llama cuando hay cambios que subir (normalmente: SyncService.requestSync).
  final void Function()? onLocalChange;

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

  Future<void> deleteProject(Project p) async {
    await db.db.update('projects', p.copyWith(deletedAt: _now, updatedAt: _now, dirty: true).toLocal()..remove('last_exported_at'),
        where: 'id = ?', whereArgs: [p.id]);
    await audit.log('eliminar', entity: 'proyecto', entityId: p.id, projectId: p.id,
        details: p.displayName);
    _changed();
  }

  // ---------------------------------------------------------- Subcarpetas
  Future<Folder> createFolder(String projectId, String name) async {
    final clean = name.trim();
    if (clean.isEmpty) throw StateError('El nombre no puede estar vacío.');
    final dup = await db.folderByName(projectId, clean);
    if (dup != null) return dup;
    final now = _now;
    final f = Folder(
      id: _uuid.v4(),
      projectId: projectId,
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

  /// Elimina la subcarpeta; sus fotos pasan a "General" (no se borran).
  Future<void> deleteFolder(Folder f) async {
    final now = _now;
    final photos = await db.photos(f.projectId, folderId: f.id, includeRemote: true);
    for (final ph in photos) {
      await db.upsertPhoto(ph.copyWith(clearFolder: true, updatedAt: now, dirty: true));
    }
    await db.upsertFolder(f.copyWith(deletedAt: now, updatedAt: now, dirty: true));
    await audit.log('eliminar', entity: 'carpeta', entityId: f.id, projectId: f.projectId, details: f.name);
    _changed();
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

  Future<void> restore(Photo ph) async {
    await db.upsertPhoto(ph.copyWith(clearDeleted: true, updatedAt: _now, dirty: true));
    await audit.log('restaurar', entity: 'foto', entityId: ph.id, projectId: ph.projectId,
        details: ph.fileName);
    _changed();
  }

  /// Borra definitivamente el archivo del dispositivo. La cabecera queda
  /// marcada como eliminada (para que otros equipos también la oculten).
  Future<void> purge(Photo ph) async {
    if (ph.localPath != null) {
      final f = storage.file(ph.localPath!);
      if (await f.exists()) await f.delete();
    }
    await db.clearLocalPath(ph.id);
    await audit.log('borrar_definitivo', entity: 'foto', entityId: ph.id, projectId: ph.projectId,
        details: ph.fileName);
    _changed();
  }

  /// Vacía de la papelera lo que lleva más de N días.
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
  Future<Position?> _currentPosition() async {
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
