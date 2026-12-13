import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:archive/archive_io.dart';
import 'package:intl/intl.dart';
import 'package:path/path.dart' as p;

import '../config.dart';
import '../data/local_db.dart';
import '../models/folder.dart';
import '../models/photo.dart';
import '../models/project.dart';
import '../utils/csv.dart';
import '../utils/format.dart';
import '../utils/naming.dart';
import 'audit_service.dart';
import 'data_changes.dart';
import 'storage_service.dart';

const kManifestFileName = '_ncenergy_manifest.json';
const kManifestFormat = 'ncenergy-photos';
const kManifestVersion = 1;
const kCsvFileName = 'reporte_fotos.csv';

/// Columnas del reporte (ZIP y Google Drive).
const kCsvHeader = <Object?>[
  'Archivo', 'Carpeta', 'Fecha', 'Autor', 'Latitud', 'Longitud', 'Precisión (m)',
  'Etiquetas', 'Nota', 'Ancho', 'Alto', 'Tamaño (bytes)', 'SHA-256', 'ID',
];

List<Object?> csvRow(Photo ph, String fileName, FolderTree tree) => [
      fileName,
      ph.folderId != null ? tree.pathName(ph.folderId) : '(raíz)',
      fmtDateTime(ph.takenAt),
      ph.authorName,
      ph.latitude?.toStringAsFixed(7),
      ph.longitude?.toStringAsFixed(7),
      ph.accuracy?.round(),
      ph.tags.join(', '),
      ph.note,
      ph.width,
      ph.height,
      ph.sizeBytes,
      ph.sha256,
      ph.id,
    ];

class ExportResult {
  ExportResult(this.file, this.photoCount, this.missingCount);
  final File file;
  final int photoCount;

  /// Fotos cuyo archivo no se encontró en disco (no se incluyeron).
  final int missingCount;
}

/// Genera el ZIP de un proyecto:
///
/// PRJ-001_Subestacion_Norte_20261209-1530.zip
///  └── PRJ-001_Subestacion_Norte/
///       ├── *.jpg               (fotos de la raíz del proyecto)
///       ├── Tramo_1/
///       │    └── Poste_15/ ...  (carpetas anidadas)
///       ├── reporte_fotos.csv   (Excel: fecha, GPS, autor, nota, SHA-256…)
///       └── _ncenergy_manifest.json  (para re-importar en otro celular)
class ExportService {
  ExportService({
    required this.db,
    required this.storage,
    required this.audit,
    required this.changes,
    required this.exportedBy,
    required this.deviceId,
  });

  final LocalDb db;
  final StorageService storage;
  final AuditService audit;
  final DataChanges changes;
  final ({String? id, String name}) Function() exportedBy;
  final String deviceId;

  Future<ExportResult> exportProject(
    String projectId, {
    Set<String>? onlyPhotoIds,
    Directory? outputDir,
  }) async {
    final project = await db.project(projectId);
    if (project == null) throw StateError('Proyecto no encontrado');
    final folders = await db.folders(projectId);
    var photos = await db.photos(projectId);
    if (onlyPhotoIds != null) {
      photos = photos.where((ph) => onlyPhotoIds.contains(ph.id)).toList();
    }

    final root = projectFolderName(project.code, project.name);
    final tree = FolderTree(folders);
    final folderDirs = _folderDirPaths(tree);

    final entries = <_ZipEntry>[];
    final manifestPhotos = <Map<String, Object?>>[];
    final csvRows = <List<Object?>>[kCsvHeader];
    var missing = 0;
    final usedNames = <String>{};

    for (final ph in photos.reversed) {
      final file = storage.file(ph.localPath!);
      if (!file.existsSync()) {
        missing++;
        continue;
      }
      final dirPath = ph.folderId != null ? folderDirs[ph.folderId] : null;
      final dir = dirPath == null ? root : '$root/$dirPath';
      var zipPath = '$dir/${ph.fileName}';
      // Evita nombres repetidos dentro del ZIP (y choques con CSV/manifest).
      var i = 2;
      while (!usedNames.add(zipPath.toLowerCase()) ||
          zipPath == '$root/$kCsvFileName' ||
          zipPath == '$root/$kManifestFileName') {
        zipPath = '$dir/${p.basenameWithoutExtension(ph.fileName)}_$i${p.extension(ph.fileName)}';
        i++;
      }
      entries.add(_ZipEntry(file.path, zipPath));
      manifestPhotos.add(ph.toManifest(zipPath));
      csvRows.add(csvRow(ph, p.posix.basename(zipPath), tree));
    }

    final now = DateTime.now();
    final user = exportedBy();
    final manifest = {
      'format': kManifestFormat,
      'version': kManifestVersion,
      'app_version': AppConfig.appVersion,
      'exported_at': now.toUtc().toIso8601String(),
      'exported_by': {'id': user.id, 'name': user.name},
      'device_id': deviceId,
      'project': project.toManifest(),
      'folders': folders.map((f) => f.toRemote()).toList(),
      'photos': manifestPhotos,
    };

    final outDir = outputDir ?? await storage.newTempDir('export');
    final zipName = '${root}_${DateFormat('yyyyMMdd-HHmm').format(now)}.zip';
    final zipPath = p.join(outDir.path, zipName);

    final job = _ZipJob(
      zipPath: zipPath,
      entries: entries,
      extraFiles: {
        '$root/$kCsvFileName': toCsv(csvRows),
        '$root/$kManifestFileName': const JsonEncoder.withIndent('  ').convert(manifest),
      },
    );
    await Isolate.run(() => _writeZip(job));

    if (onlyPhotoIds == null) await db.markProjectExported(project.id, now);
    await audit.log('exportar', entity: 'proyecto', entityId: project.id, projectId: project.id,
        details: '$zipName · ${entries.length} fotos');
    changes.bump();
    return ExportResult(File(zipPath), entries.length, missing);
  }

  /// Ruta relativa segura de cada carpeta ("Tramo_1/Poste_15"). Los nombres
  /// se hacen únicos entre hermanas (dos carpetas podrían quedar iguales al
  /// quitar caracteres especiales).
  Map<String, String> _folderDirPaths(FolderTree tree) {
    final out = <String, String>{};
    void walk(String? parentId, String prefix) {
      final used = <String>{};
      for (final f in tree.children(parentId)) {
        final base = safeName(f.name);
        var candidate = base;
        var i = 2;
        while (!used.add(candidate.toLowerCase())) {
          candidate = '${base}_$i';
          i++;
        }
        final path = prefix.isEmpty ? candidate : '$prefix/$candidate';
        out[f.id] = path;
        walk(f.id, path);
      }
    }

    walk(null, '');
    return out;
  }
}

class _ZipEntry {
  _ZipEntry(this.absPath, this.zipPath);
  final String absPath;
  final String zipPath;
}

class _ZipJob {
  _ZipJob({required this.zipPath, required this.entries, required this.extraFiles});
  final String zipPath;
  final List<_ZipEntry> entries;
  final Map<String, String> extraFiles;
}

Future<void> _writeZip(_ZipJob job) async {
  final tmpPath = '${job.zipPath}.part';
  final enc = ZipFileEncoder();
  enc.create(tmpPath);
  try {
    for (final e in job.entries) {
      // Los JPG ya vienen comprimidos: "store" es mucho más rápido y pesa igual.
      await enc.addFile(File(e.absPath), e.zipPath, ZipFileEncoder.store);
    }
    for (final kv in job.extraFiles.entries) {
      enc.addArchiveFile(ArchiveFile.string(kv.key, kv.value));
    }
  } finally {
    await enc.close();
  }
  await File(tmpPath).rename(job.zipPath);
}

/// Utilidad usada también por la importación.
Photo? photoFromManifest(Map<String, dynamic> m) {
  try {
    return Photo.fromLocal({...m, 'local_path': null, 'dirty': 0});
  } catch (_) {
    return null;
  }
}

Project? projectFromManifest(Map<String, dynamic> m) {
  try {
    return Project.fromLocal({...m, 'updated_at': m['updated_at'] ?? m['created_at'], 'dirty': 0});
  } catch (_) {
    return null;
  }
}

Folder? folderFromManifest(Map<String, dynamic> m) {
  try {
    return Folder.fromLocal({...m, 'updated_at': m['updated_at'] ?? m['created_at'], 'dirty': 0});
  } catch (_) {
    return null;
  }
}
