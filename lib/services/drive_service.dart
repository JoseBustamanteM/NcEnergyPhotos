import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:supabase_flutter/supabase_flutter.dart';

import '../data/local_db.dart';
import '../models/folder.dart';
import '../models/photo.dart';
import '../models/project.dart';
import '../utils/csv.dart';
import 'audit_service.dart';
import 'auth_service.dart';
import 'cloud_service.dart';
import 'data_changes.dart';
import 'export_service.dart';
import 'storage_service.dart';

/// Error que se muestra tal cual al usuario.
class DriveException implements Exception {
  DriveException(this.message);
  final String message;
  @override
  String toString() => message;
}

/// Comunicación con la Edge Function "drive" y con Google (permite pruebas).
abstract class DriveBackend {
  Future<Map<String, dynamic>> call(Map<String, Object?> body);

  /// Lo que ya se subió de un proyecto: key → parent_key.
  Future<Map<String, String?>> projectItems(String projectId);

  /// Envía los bytes a la URL de subida de Google. Devuelve el id del archivo.
  Future<String> put(String uploadUrl, List<int> bytes, String mime);
}

class SupabaseDriveBackend implements DriveBackend {
  SupabaseDriveBackend(this._client);
  final SupabaseClient _client;

  @override
  Future<Map<String, dynamic>> call(Map<String, Object?> body) async {
    try {
      final r = await _client.functions.invoke('drive', body: body).timeout(const Duration(seconds: 90));
      final data = r.data;
      return data is Map<String, dynamic> ? data : jsonDecode(data as String) as Map<String, dynamic>;
    } on FunctionException catch (e) {
      final d = e.details;
      final msg = d is Map ? d['error'] : (d is String ? d : null);
      throw DriveException(msg?.toString() ?? 'Error del servidor (${e.status})');
    } on TimeoutException {
      throw DriveException('El servidor no respondió. Revisa la conexión.');
    } on SocketException {
      throw DriveException('Sin conexión a internet');
    }
  }

  @override
  Future<Map<String, String?>> projectItems(String projectId) async {
    final out = <String, String?>{};
    var from = 0;
    while (true) {
      final rows = await _client
          .from('drive_items')
          .select('key, parent_key')
          .eq('project_id', projectId)
          .range(from, from + 999);
      for (final r in rows) {
        out[r['key'] as String] = r['parent_key'] as String?;
      }
      if (rows.length < 1000) break;
      from += 1000;
    }
    return out;
  }

  @override
  Future<String> put(String uploadUrl, List<int> bytes, String mime) async {
    final res = await http
        .put(Uri.parse(uploadUrl), headers: {'content-type': mime}, body: bytes)
        .timeout(const Duration(minutes: 3));
    if (res.statusCode != 200 && res.statusCode != 201) {
      throw DriveException('Google rechazó el archivo (${res.statusCode})');
    }
    return (jsonDecode(res.body) as Map)['id'] as String;
  }
}

class DriveExportResult {
  DriveExportResult({required this.uploaded, required this.already, required this.failed, this.folderUrl});
  final int uploaded;
  final int already;
  final int failed;
  final String? folderUrl;
}

/// Exportar al Google Drive del administrador, sin que el técnico inicie
/// sesión en Google. Estructura: `NC Energy Fotos / Proyecto / subcarpetas / fotos`.
/// Exportar de nuevo solo sube lo nuevo (y mueve lo que cambió de carpeta).
class DriveService extends ChangeNotifier {
  DriveService({
    required this.backend,
    required this.db,
    required this.storage,
    required this.cloud,
    required this.auth,
    required this.audit,
    required this.changes,
  });

  final DriveBackend backend;
  final LocalDb db;
  final StorageService storage;
  final CloudService cloud;
  final AuthService auth;
  final AuditService audit;
  final DataChanges changes;

  bool loaded = false;
  bool configured = false;
  bool connected = false;
  String? email;
  String? rootUrl;

  /// El usuario actual puede usar "Exportar a Google Drive".
  bool get available => connected && (auth.profile?.canUseDrive ?? false);

  Future<void> refresh() async {
    if (auth.profile == null) return;
    try {
      final r = await backend.call({'action': 'status'});
      configured = r['configured'] == true;
      connected = r['connected'] == true;
      email = r['email'] as String?;
      rootUrl = r['root_url'] as String?;
      loaded = true;
      notifyListeners();
    } catch (_) {
      // sin red o función no disponible: se mantiene lo último conocido
    }
  }

  /// URL de Google para que el admin autorice (se abre en el navegador).
  Future<String> connectUrl() async {
    final r = await backend.call({'action': 'connect_url'});
    return r['url'] as String;
  }

  Future<void> disconnect() async {
    await backend.call({'action': 'disconnect'});
    connected = false;
    email = null;
    notifyListeners();
  }

  static String projectKey(String id) => 'p:$id';
  static String folderKey(String id) => 'f:$id';
  static String photoKey(String id) => 'ph:$id';
  static String csvKey(String projectId) => 'csv:$projectId';

  /// Exporta el proyecto completo a Drive.
  Future<DriveExportResult> exportProject(
    String projectId, {
    void Function(String step, int done, int total)? onProgress,
  }) async {
    final project = await db.project(projectId);
    if (project == null) throw DriveException('Proyecto no encontrado');

    // 1) Originales que están solo en la nube.
    if (await cloud.cloudOnlyCount(projectId) > 0) {
      await cloud.downloadProject(projectId,
          onProgress: (d, t) => onProgress?.call('Bajando fotos de la nube', d, t));
    }

    // 2) Carpetas (padres primero). También aplica renombres.
    onProgress?.call('Preparando carpetas', 0, 1);
    final tree = FolderTree(await db.folders(projectId));
    final pKey = projectKey(projectId);
    final folderReqs = <Map<String, Object?>>[
      {'key': pKey, 'name': _projectFolderName(project), 'parent_key': null, 'project_id': projectId},
    ];
    void walk(String? parentId) {
      for (final f in tree.children(parentId)) {
        folderReqs.add({
          'key': folderKey(f.id),
          'name': f.name,
          'parent_key': parentId == null ? pKey : folderKey(parentId),
          'project_id': projectId,
        });
        walk(f.id);
      }
    }

    walk(null);
    String? folderUrl;
    for (var i = 0; i < folderReqs.length; i += 40) {
      final r = await backend.call({
        'action': 'folders',
        'items': folderReqs.sublist(i, (i + 40).clamp(0, folderReqs.length)),
      });
      final ids = (r['ids'] as Map).cast<String, String>();
      if (ids.containsKey(pKey)) folderUrl = 'https://drive.google.com/drive/folders/${ids[pKey]}';
    }

    // 3) Fotos que faltan (o que cambiaron de carpeta).
    final photos = (await db.photos(projectId)).reversed.toList();
    final known = await backend.projectItems(projectId);
    String parentOf(Photo ph) =>
        ph.folderId != null && tree.byId.containsKey(ph.folderId) ? folderKey(ph.folderId!) : pKey;
    final todo = photos.where((ph) {
      final k = photoKey(ph.id);
      return !known.containsKey(k) || known[k] != parentOf(ph);
    }).toList();
    var uploaded = 0, failed = 0;
    final already = photos.length - todo.length;
    onProgress?.call('Subiendo fotos a Drive', 0, todo.length);

    for (var i = 0; i < todo.length; i += 10) {
      final batch = todo.sublist(i, (i + 10).clamp(0, todo.length));
      final files = <String, File>{};
      final reqs = <Map<String, Object?>>[];
      for (final ph in batch) {
        final f = storage.file(ph.localPath!);
        if (!f.existsSync()) {
          failed++;
          continue;
        }
        files[photoKey(ph.id)] = f;
        reqs.add({
          'key': photoKey(ph.id),
          'name': ph.fileName,
          'parent_key': parentOf(ph),
          'project_id': projectId,
          'mime': 'image/jpeg',
          'size': f.lengthSync(),
        });
      }
      if (reqs.isEmpty) continue;
      final r = await backend.call({'action': 'upload_urls', 'items': reqs});
      final items = (r['items'] as Map).cast<String, dynamic>();
      final done = <Map<String, Object?>>[];
      await Future.wait(reqs.map((req) async {
        final key = req['key']! as String;
        final it = (items[key] as Map?)?.cast<String, dynamic>();
        if (it == null) {
          failed++;
          return;
        }
        if (it['exists'] == true) {
          uploaded++; // se movió de carpeta
          return;
        }
        try {
          final id = await backend.put(it['url'] as String, await files[key]!.readAsBytes(), 'image/jpeg');
          done.add({
            'key': key,
            'drive_id': id,
            'parent_key': req['parent_key'],
            'project_id': projectId,
            'name': req['name'],
          });
          uploaded++;
        } catch (_) {
          failed++;
        }
      }));
      if (done.isNotEmpty) await backend.call({'action': 'uploaded', 'items': done});
      onProgress?.call('Subiendo fotos a Drive', uploaded + failed, todo.length);
    }

    // 4) Reporte CSV (se reemplaza cada vez).
    final rows = <List<Object?>>[kCsvHeader, for (final ph in photos) csvRow(ph, ph.fileName, tree)];
    final csv = utf8.encode(toCsv(rows));
    final cKey = csvKey(projectId);
    final r = await backend.call({
      'action': 'upload_urls',
      'items': [
        {
          'key': cKey,
          'name': kCsvFileName,
          'parent_key': pKey,
          'project_id': projectId,
          'mime': 'text/csv',
          'size': csv.length,
          'replace': true,
        },
      ],
    });
    final csvUrl = ((r['items'] as Map)[cKey] as Map?)?['url'] as String?;
    if (csvUrl != null) {
      final id = await backend.put(csvUrl, csv, 'text/csv');
      await backend.call({
        'action': 'uploaded',
        'items': [
          {'key': cKey, 'drive_id': id, 'parent_key': pKey, 'project_id': projectId, 'name': kCsvFileName},
        ],
      });
    }

    if (failed == 0) await db.markProjectExported(projectId, DateTime.now());
    await audit.log('exportar', entity: 'proyecto', entityId: projectId, projectId: projectId,
        details: 'Google Drive · $uploaded nuevas · $already ya estaban${failed > 0 ? ' · $failed fallaron' : ''}');
    changes.bump();
    return DriveExportResult(uploaded: uploaded, already: already, failed: failed, folderUrl: folderUrl);
  }

  String _projectFolderName(Project p) => '${p.code} - ${p.name}';
}
