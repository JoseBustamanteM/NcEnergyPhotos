import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:archive/archive_io.dart';
import 'package:path/path.dart' as p;
import 'package:uuid/uuid.dart';

import '../data/local_db.dart';
import '../models/folder.dart';
import '../models/photo.dart';
import '../models/project.dart';
import 'audit_service.dart';
import 'data_changes.dart';
import 'export_service.dart';
import 'image_processing.dart';
import 'storage_service.dart';

const _imageExtensions = {'.jpg', '.jpeg', '.png', '.heic', '.heif', '.webp'};

/// Límite de seguridad al descomprimir (protege contra "ZIP bombs").
const _maxExtractBytes = 8 * 1024 * 1024 * 1024; // 8 GB

/// Una foto encontrada dentro del ZIP, lista para importar.
class ImportCandidate {
  ImportCandidate({
    required this.absPath,
    required this.folderName,
    this.manifestPhoto,
    this.folderId,
  });

  final String absPath;

  /// Nombre de la subcarpeta de origen (null = raíz / "General").
  final String? folderName;

  /// Id de la subcarpeta en el proyecto de origen (solo con manifest).
  final String? folderId;

  /// Metadatos originales (solo si el ZIP fue generado por la app).
  final Photo? manifestPhoto;
}

/// Resultado del análisis de un ZIP antes de importarlo.
class ImportPreview {
  ImportPreview({
    required this.zipName,
    required this.workDir,
    required this.candidates,
    this.manifestProject,
    this.manifestFolders = const [],
    this.exportedByName,
    this.exportedAt,
    this.suggestedProjectId,
  });

  final String zipName;
  final Directory workDir;
  final List<ImportCandidate> candidates;

  /// Proyecto de origen según el manifest (null = ZIP genérico).
  final Project? manifestProject;
  final List<Folder> manifestFolders;
  final String? exportedByName;
  final DateTime? exportedAt;

  /// Proyecto local que coincide (por id o por código).
  final String? suggestedProjectId;

  bool get hasManifest => manifestProject != null;
  Set<String> get folderNames =>
      candidates.map((c) => c.folderName).whereType<String>().toSet();
}

class ImportResult {
  int imported = 0;
  int duplicates = 0;
  int corrupted = 0;
  int foldersCreated = 0;
  final errors = <String>[];

  int get total => imported + duplicates + corrupted + errors.length;
}

/// Importa un ZIP (de otro técnico, o cualquier ZIP con fotos) dentro de un
/// proyecto, respetando sus subcarpetas.
///
/// Reglas:
///  * Si el ZIP trae manifest y el destino es el MISMO proyecto, se
///    conservan los ids de fotos y subcarpetas (no se duplican cabeceras en
///    Supabase y la foto "remota" pasa a estar disponible localmente).
///  * Si el destino es OTRO proyecto, las subcarpetas se emparejan por
///    nombre (se crean si no existen) y las fotos reciben ids nuevos.
///  * Duplicados se detectan por id y por SHA-256 (misma imagen).
///  * Si el SHA-256 del archivo no coincide con el manifest, la foto se
///    considera alterada/corrupta y NO se importa.
class ImportService {
  ImportService({
    required this.db,
    required this.storage,
    required this.audit,
    required this.changes,
    required this.currentUser,
    this.onLocalChange,
  });

  final LocalDb db;
  final StorageService storage;
  final AuditService audit;
  final DataChanges changes;
  final ({String? id, String name}) Function() currentUser;
  final void Function()? onLocalChange;

  static const _uuid = Uuid();

  Future<ImportPreview> analyze(String zipPath) async {
    final work = await storage.newTempDir('import');
    try {
      await Isolate.run(() => extractFileToDisk(zipPath, work.path, maxSize: _maxExtractBytes));
    } catch (e) {
      await work.delete(recursive: true);
      throw StateError('No se pudo abrir el ZIP (¿está dañado o protegido?): $e');
    }

    final manifestFile = await _findManifest(work);
    if (manifestFile != null) {
      return _analyzeWithManifest(zipPath, work, manifestFile);
    }
    return _analyzeGeneric(zipPath, work);
  }

  Future<File?> _findManifest(Directory dir) async {
    await for (final e in dir.list(recursive: true)) {
      if (e is File && p.basename(e.path) == kManifestFileName) return e;
    }
    return null;
  }

  Future<ImportPreview> _analyzeWithManifest(String zipPath, Directory work, File manifestFile) async {
    final Map<String, dynamic> m;
    try {
      m = jsonDecode(await manifestFile.readAsString()) as Map<String, dynamic>;
    } catch (_) {
      return _analyzeGeneric(zipPath, work);
    }
    if (m['format'] != kManifestFormat || (m['version'] as int? ?? 0) > kManifestVersion) {
      throw StateError('Este ZIP fue creado por una versión más nueva de la app. Actualiza la aplicación.');
    }
    final project = projectFromManifest((m['project'] as Map).cast<String, dynamic>());
    final folders = ((m['folders'] as List?) ?? [])
        .map((f) => folderFromManifest((f as Map).cast<String, dynamic>()))
        .whereType<Folder>()
        .toList();
    final folderNameById = {for (final f in folders) f.id: f.name};

    // La raíz del ZIP es la carpeta que contiene el manifest.
    final base = manifestFile.parent.parent.path;
    final candidates = <ImportCandidate>[];
    for (final raw in (m['photos'] as List? ?? [])) {
      final pm = (raw as Map).cast<String, dynamic>();
      final photo = photoFromManifest(pm);
      final zp = pm['zip_path'] as String?;
      if (photo == null || zp == null) continue;
      final abs = p.normalize(p.join(base, zp));
      if (!p.isWithin(work.path, abs) || !File(abs).existsSync()) continue;
      candidates.add(ImportCandidate(
        absPath: abs,
        folderId: photo.folderId,
        folderName: photo.folderId == null ? null : folderNameById[photo.folderId],
        manifestPhoto: photo,
      ));
    }

    String? suggested;
    if (project != null) {
      suggested = (await db.project(project.id))?.id ?? (await db.projectByCode(project.code))?.id;
    }
    final by = m['exported_by'];
    return ImportPreview(
      zipName: p.basename(zipPath),
      workDir: work,
      candidates: candidates,
      manifestProject: project,
      manifestFolders: folders,
      exportedByName: by is Map ? by['name'] as String? : null,
      exportedAt: m['exported_at'] == null ? null : DateTime.tryParse(m['exported_at'] as String),
      suggestedProjectId: suggested,
    );
  }

  /// ZIP sin manifest: cualquier carpeta con imágenes. Si todo está dentro
  /// de una sola carpeta raíz (lo típico), esa carpeta se ignora y sus
  /// subcarpetas pasan a ser subcarpetas del proyecto.
  Future<ImportPreview> _analyzeGeneric(String zipPath, Directory work) async {
    final files = <File>[];
    await for (final e in work.list(recursive: true)) {
      if (e is! File) continue;
      final rel = p.relative(e.path, from: work.path);
      if (rel.split(p.separator).any((s) => s.startsWith('.') || s == '__MACOSX')) continue;
      if (_imageExtensions.contains(p.extension(e.path).toLowerCase())) files.add(e);
    }
    var base = work.path;
    final topLevel = files.map((f) => p.split(p.relative(f.path, from: work.path)).first).toSet();
    if (topLevel.length == 1 && files.every((f) => p.split(p.relative(f.path, from: work.path)).length > 1)) {
      base = p.join(work.path, topLevel.first);
    }
    final candidates = files.map((f) {
      final parts = p.split(p.relative(f.path, from: base));
      final folder = parts.length > 1 ? parts.sublist(0, parts.length - 1).join(' - ') : null;
      return ImportCandidate(absPath: f.path, folderName: folder);
    }).toList()
      ..sort((a, b) => a.absPath.compareTo(b.absPath));

    return ImportPreview(zipName: p.basename(zipPath), workDir: work, candidates: candidates);
  }

  Future<ImportResult> commit(
    ImportPreview preview,
    String destinationProjectId, {
    void Function(int done, int total)? onProgress,
  }) async {
    final result = ImportResult();
    final user = currentUser();
    final now = DateTime.now().toUtc();

    // Si el destino es el proyecto del manifest y aún no existe en este
    // equipo (no se ha sincronizado), se crea tal cual viene en el ZIP.
    final mp = preview.manifestProject;
    if (mp != null && mp.id == destinationProjectId && await db.project(mp.id) == null) {
      await db.upsertProject(mp);
    }
    final dest = await db.project(destinationProjectId);
    if (dest == null) throw StateError('Proyecto de destino no encontrado');
    final sameProject = mp != null && mp.id == dest.id;

    final folderCache = <String, Folder?>{};
    Future<Folder?> resolveFolder(ImportCandidate c) async {
      if (c.folderName == null && c.folderId == null) return null;
      final key = '${c.folderId}|${c.folderName}';
      if (folderCache.containsKey(key)) return folderCache[key];
      Folder? f;
      if (sameProject && c.folderId != null) {
        f = await db.folder(c.folderId!);
        if (f == null) {
          final mf = preview.manifestFolders.where((x) => x.id == c.folderId).firstOrNull;
          if (mf != null) {
            await db.upsertFolder(mf);
            f = mf;
            result.foldersCreated++;
          }
        }
      }
      if (f == null && c.folderName != null) {
        f = await db.folderByName(dest.id, c.folderName!);
        if (f == null) {
          f = Folder(
            id: _uuid.v4(),
            projectId: dest.id,
            name: c.folderName!,
            createdBy: user.id,
            createdAt: now,
            updatedAt: now,
            dirty: true,
          );
          await db.upsertFolder(f);
          result.foldersCreated++;
        }
      }
      folderCache[key] = f;
      return f;
    }

    final total = preview.candidates.length;
    var done = 0;
    for (final c in preview.candidates) {
      try {
        final mpPhoto = c.manifestPhoto;
        final sha = await sha256OfFile(c.absPath);

        if (mpPhoto != null && mpPhoto.sha256.isNotEmpty && mpPhoto.sha256 != sha) {
          result.corrupted++;
          continue;
        }
        if (sameProject && mpPhoto != null) {
          final existing = await db.photo(mpPhoto.id);
          if (existing != null && existing.isLocal) {
            result.duplicates++;
            continue;
          }
        }
        if (await db.photoBySha(dest.id, sha) != null) {
          result.duplicates++;
          continue;
        }

        final folder = await resolveFolder(c);
        final fileName = mpPhoto?.fileName ?? p.basename(c.absPath);
        final rel = storage.uniqueRelativePath(dest.id, fileName);
        final target = storage.file(rel);
        await target.parent.create(recursive: true);
        final part = File('${target.path}.part');
        await File(c.absPath).copy(part.path);
        await part.rename(target.path);
        final size = await target.length();

        Photo row;
        if (sameProject && mpPhoto != null) {
          final existing = await db.photo(mpPhoto.id);
          // Conserva el id original: el autor original es quien sube la cabecera.
          row = (existing ?? mpPhoto).copyWith(localPath: rel, folderId: folder?.id);
        } else if (mpPhoto != null) {
          row = Photo(
            id: _uuid.v4(),
            projectId: dest.id,
            folderId: folder?.id,
            fileName: p.basename(rel),
            localPath: rel,
            takenAt: mpPhoto.takenAt,
            latitude: mpPhoto.latitude,
            longitude: mpPhoto.longitude,
            accuracy: mpPhoto.accuracy,
            note: mpPhoto.note,
            tags: mpPhoto.tags,
            sha256: sha,
            sizeBytes: size,
            width: mpPhoto.width,
            height: mpPhoto.height,
            authorId: user.id,
            authorName: mpPhoto.authorName.isNotEmpty ? mpPhoto.authorName : user.name,
            deviceId: mpPhoto.deviceId,
            source: PhotoSource.importado,
            createdAt: now,
            updatedAt: now,
            dirty: true,
          );
        } else {
          final modified = await File(c.absPath).lastModified();
          row = Photo(
            id: _uuid.v4(),
            projectId: dest.id,
            folderId: folder?.id,
            fileName: p.basename(rel),
            localPath: rel,
            takenAt: modified.toUtc(),
            sha256: sha,
            sizeBytes: size,
            authorId: user.id,
            authorName: user.name,
            source: PhotoSource.importado,
            note: 'Importada desde ${preview.zipName}',
            createdAt: now,
            updatedAt: now,
            dirty: true,
          );
        }
        await db.upsertPhoto(row);
        result.imported++;
      } catch (e) {
        result.errors.add('${p.basename(c.absPath)}: $e');
      } finally {
        done++;
        onProgress?.call(done, total);
      }
    }

    await audit.log('importar', entity: 'proyecto', entityId: dest.id, projectId: dest.id,
        details: '${preview.zipName}: ${result.imported} importadas, ${result.duplicates} duplicadas, '
            '${result.corrupted} alteradas${preview.exportedByName != null ? ' (de ${preview.exportedByName})' : ''}');
    changes.bump();
    onLocalChange?.call();
    return result;
  }

  Future<void> discard(ImportPreview preview) async {
    if (await preview.workDir.exists()) await preview.workDir.delete(recursive: true);
  }
}
