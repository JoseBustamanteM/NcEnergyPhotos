import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:crypto/crypto.dart' as crypto;
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:supabase_flutter/supabase_flutter.dart';

import '../data/local_db.dart';
import '../models/photo.dart';
import 'auth_service.dart';
import 'data_changes.dart';
import 'image_processing.dart';
import 'settings_service.dart';
import 'storage_service.dart';

/// La nube rechazó la subida porque se llegó al tope del plan gratuito.
class CloudFullException implements Exception {
  const CloudFullException();
  @override
  String toString() => 'La nube está llena';
}

/// Operaciones mínimas sobre el almacenamiento en la nube (permite pruebas
/// sin red).
abstract class CloudStore {
  /// Sube un archivo. Si ya existe se considera subido.
  Future<void> upload(String path, File file);
  Future<Uint8List> download(String path);
  Future<void> remove(List<String> paths);

  /// Bytes usados en la nube.
  Future<int> usage();
}

/// Supabase Storage, bucket privado `photos`.
class SupabaseCloudStore implements CloudStore {
  SupabaseCloudStore(this._client);
  final SupabaseClient _client;
  static const bucket = 'photos';
  static const _timeout = Duration(minutes: 2);

  StorageFileApi get _api => _client.storage.from(bucket);

  @override
  Future<void> upload(String path, File file) async {
    try {
      await _api
          .upload(path, file, fileOptions: const FileOptions(contentType: 'image/jpeg', upsert: false))
          .timeout(_timeout);
    } on StorageException catch (e) {
      final msg = e.message.toLowerCase();
      if (e.statusCode == '409' || msg.contains('already exists') || msg.contains('duplicate')) return;
      if (e.statusCode == '403' || msg.contains('row-level security') || msg.contains('policy')) {
        throw const CloudFullException();
      }
      rethrow;
    }
  }

  @override
  Future<Uint8List> download(String path) => _api.download(path).timeout(_timeout);

  @override
  Future<void> remove(List<String> paths) => _api.remove(paths).timeout(_timeout);

  @override
  Future<int> usage() async {
    final r = await _client.rpc('cloud_usage').timeout(const Duration(seconds: 30));
    return (r as num?)?.toInt() ?? 0;
  }
}

/// Fotos en la nube (Supabase gratis, 1 GB).
///
/// - Sube las fotos de este equipo (original + miniatura) en segundo plano.
/// - Baja miniaturas de las fotos de otros equipos; el original se baja
///   solo al abrir la foto o al exportar.
/// - Al borrar definitivamente una foto (papelera vaciada o pasados los
///   días de retención) se borra también de la nube.
/// - Mide el espacio usado: avisa al 80 % y deja de subir al 97 %. Las
///   fotos nunca se pierden: quedan en el teléfono hasta que haya espacio.
class CloudService extends ChangeNotifier {
  CloudService({
    required this.db,
    required this.storage,
    required this.store,
    required this.auth,
    required this.settings,
    required this.changes,
    this.onUploaded,
    Future<bool> Function()? canUpload,
  }) : _canUploadNow = canUpload;

  final LocalDb db;
  final StorageService storage;
  final CloudStore store;
  final AuthService auth;
  final SettingsService settings;
  final DataChanges changes;

  /// Se llama tras subir fotos (normalmente: pedir una sincronización para
  /// avisar a los demás equipos).
  final void Function()? onUploaded;
  final Future<bool> Function()? _canUploadNow;

  /// Plan gratuito de Supabase: 1 GB.
  static const limitBytes = 1000000000;

  /// Desde aquí se avisa que queda poco.
  static const warnFraction = 0.80;

  /// Desde aquí ya no se sube (el servidor también lo bloquea).
  static const stopFraction = 0.97;

  int? usedBytes;
  int toUpload = 0;
  bool running = false;
  String? lastError;
  DateTime? lastRunAt;

  double get usedFraction => (usedBytes ?? 0) / limitBytes;
  bool get isWarning => usedFraction >= warnFraction;
  bool get isFull => usedFraction >= stopFraction;

  bool _again = false;
  bool _disposed = false;

  static String photoPath(Photo ph) => '${ph.projectId}/${ph.id}.jpg';
  static String thumbPath(Photo ph) => '${ph.projectId}/${ph.id}.thumb.jpg';

  // ---------------------------------------------------------------- ciclo
  /// Ejecuta todo el ciclo (llamado después de cada sincronización).
  Future<void> run() async {
    if (auth.profile == null) return; // sin sesión: las llamadas fallarían igual
    if (running) {
      _again = true;
      return;
    }
    running = true;
    _notify();
    var changed = false;
    try {
      await refreshUsage();
      changed |= await processDeleteQueue() > 0;
      final uploaded = await uploadPending();
      changed |= uploaded > 0;
      changed |= await ensureThumbs() > 0;
      if (uploaded > 0) onUploaded?.call();
      lastError = null;
    } catch (e) {
      lastError = _friendly(e);
    } finally {
      lastRunAt = DateTime.now();
      toUpload = await db.toUploadCount();
      running = false;
      _notify();
      if (changed) changes.bump();
      if (_again) {
        _again = false;
        unawaited(run());
      }
    }
  }

  /// Recalcula cuántas fotos faltan por subir (solo base local, sin red).
  Future<void> refreshCounts() async {
    final n = await db.toUploadCount();
    if (n != toUpload) {
      toUpload = n;
      _notify();
    }
  }

  Future<void> refreshUsage() async {
    try {
      usedBytes = await store.usage();
    } catch (_) {
      // sin red: se mantiene el último valor
    }
    toUpload = await db.toUploadCount();
    _notify();
  }

  Future<bool> _uploadAllowed() async {
    if (!(auth.profile?.canCapture ?? false)) return false;
    if (_canUploadNow != null) return _canUploadNow();
    if (!settings.cloudWifiOnly) return true;
    try {
      final r = await Connectivity().checkConnectivity();
      return r.contains(ConnectivityResult.wifi) || r.contains(ConnectivityResult.ethernet);
    } catch (_) {
      return true;
    }
  }

  // -------------------------------------------------------------- subida
  /// Sube las fotos pendientes de este equipo. Devuelve cuántas subió.
  Future<int> uploadPending() async {
    if (!await _uploadAllowed()) return 0;
    var n = 0;
    while (!_disposed) {
      final batch = await db.photosToUpload(limit: 20);
      if (batch.isEmpty) break;
      var progressed = false;
      for (final ph in batch) {
        if (_disposed) break;
        if (isFull) {
          lastError = 'La nube está llena';
          return n;
        }
        try {
          if (await uploadOne(ph)) {
            n++;
            progressed = true;
            toUpload = (toUpload - 1).clamp(0, 1 << 30);
            _notify();
          }
        } on CloudFullException {
          usedBytes = limitBytes;
          lastError = 'La nube está llena';
          _notify();
          return n;
        }
      }
      if (!progressed) break; // archivos faltantes: no insistir en bucle
    }
    return n;
  }

  /// Sube una foto (original y miniatura). Devuelve false si el archivo ya
  /// no existe en el teléfono.
  Future<bool> uploadOne(Photo ph) async {
    final file = storage.file(ph.localPath!);
    if (!await file.exists()) return false;
    final thumbRel = ph.thumbPath ?? storage.relativeThumbPath(ph.projectId, ph.id);
    final thumbFile = storage.file(thumbRel);
    if (!await thumbFile.exists()) {
      try {
        await makeThumbnailInBackground(file.path, thumbFile.path);
      } catch (_) {}
    }
    await store.upload(photoPath(ph), file);
    var thumbBytes = 0;
    if (await thumbFile.exists()) {
      await store.upload(thumbPath(ph), thumbFile);
      thumbBytes = await thumbFile.length();
    }
    await db.setLocalFiles(ph.id, thumbPath: thumbRel);
    await db.markUploaded(ph.id, DateTime.now().toUtc().toIso8601String());
    usedBytes = (usedBytes ?? 0) + ph.sizeBytes + thumbBytes;
    return true;
  }

  // ------------------------------------------------------------ bajada
  /// Baja las miniaturas de las fotos de otros equipos.
  Future<int> ensureThumbs() async {
    var n = 0;
    for (final ph in await db.photosMissingThumb()) {
      if (_disposed) break;
      final rel = storage.relativeThumbPath(ph.projectId, ph.id);
      try {
        final bytes = await store.download(thumbPath(ph));
        await _writeAtomic(storage.file(rel), bytes);
      } catch (_) {
        // Sin miniatura (p. ej. no se pudo generar): se usa el original.
        try {
          final bytes = await store.download(photoPath(ph));
          final tmp = File(p.join((await storage.newTempDir('thumb')).path, 'o.jpg'));
          await tmp.writeAsBytes(bytes, flush: true);
          await makeThumbnailInBackground(tmp.path, storage.file(rel).path);
          await tmp.parent.delete(recursive: true);
        } catch (_) {
          continue;
        }
      }
      await db.setLocalFiles(ph.id, thumbPath: rel);
      n++;
      if (n % 12 == 0) changes.bump(); // la grilla se va llenando
    }
    return n;
  }

  /// Baja el original de una foto que está en la nube y la deja en el
  /// teléfono. Devuelve la foto actualizada.
  Future<Photo> downloadFull(Photo ph) async {
    if (ph.isLocal && await storage.file(ph.localPath!).exists()) return ph;
    final bytes = await store.download(photoPath(ph));
    final sha = crypto.sha256.convert(bytes).toString();
    if (sha != ph.sha256) {
      throw StateError('La foto descargada no coincide con la original (archivo dañado).');
    }
    final rel = storage.uniqueRelativePath(ph.projectId, ph.fileName);
    await _writeAtomic(storage.file(rel), bytes);
    await db.setLocalFiles(ph.id, localPath: rel);
    return (await db.photo(ph.id)) ?? ph.copyWith(localPath: rel);
  }

  /// Baja todos los originales que faltan de un proyecto (para exportar).
  Future<({int ok, int failed})> downloadProject(String projectId,
      {Set<String>? only, void Function(int done, int total)? onProgress}) async {
    final missing = (await db.allProjectPhotos(projectId))
        .where((ph) => ph.isCloudOnly && (only == null || only.contains(ph.id)))
        .toList();
    var ok = 0, failed = 0;
    for (final ph in missing) {
      try {
        await downloadFull(ph);
        ok++;
      } catch (_) {
        failed++;
      }
      onProgress?.call(ok + failed, missing.length);
    }
    if (ok > 0) changes.bump();
    return (ok: ok, failed: failed);
  }

  Future<int> cloudOnlyCount(String projectId, {Set<String>? only}) async =>
      (await db.allProjectPhotos(projectId))
          .where((ph) => ph.isCloudOnly && (only == null || only.contains(ph.id)))
          .length;

  // ------------------------------------------------------------- borrado
  static const _queueKey = 'cloud_delete_queue';

  /// Borra la foto de la nube (se llama al borrarla definitivamente). Si
  /// no hay red, o el servidor aún no sabe que está en la papelera, queda
  /// en cola y se reintenta después de sincronizar.
  Future<void> forget(Photo ph) async {
    await _deleteLocalThumb(ph);
    await db.clearCloud(ph.id);
    final queue = await _queue();
    queue[ph.id] = ph.projectId;
    await _saveQueue(queue);
    final current = await db.photo(ph.id);
    if (current != null && current.dirty) return; // primero debe subir el borrado
    await processDeleteQueue();
  }

  /// Reintenta los borrados pendientes. Devuelve cuántos se completaron.
  Future<int> processDeleteQueue() async {
    final queue = await _queue();
    if (queue.isEmpty) return 0;
    var n = 0;
    for (final e in queue.entries.toList()) {
      final row = await db.photo(e.key);
      // Si alguien la restauró antes de que se borrara, no se toca.
      if (row != null && row.deletedAt == null) {
        queue.remove(e.key);
        continue;
      }
      if (row != null && row.dirty) continue;
      try {
        await store.remove(['${e.value}/${e.key}.jpg', '${e.value}/${e.key}.thumb.jpg']);
        queue.remove(e.key);
        n++;
      } catch (_) {
        break; // sin red: se reintenta más tarde
      }
    }
    await _saveQueue(queue);
    if (n > 0) unawaited(refreshUsage());
    return n;
  }

  Future<int> pendingDeletes() async => (await _queue()).length;

  Future<Map<String, String>> _queue() async {
    final raw = await db.getKv(_queueKey);
    if (raw == null || raw.isEmpty) return {};
    try {
      return (jsonDecode(raw) as Map).cast<String, String>();
    } catch (_) {
      return {};
    }
  }

  Future<void> _saveQueue(Map<String, String> q) => db.setKv(_queueKey, jsonEncode(q));

  Future<void> _deleteLocalThumb(Photo ph) async {
    for (final rel in {ph.thumbPath, storage.relativeThumbPath(ph.projectId, ph.id)}) {
      if (rel == null) continue;
      try {
        final f = storage.file(rel);
        if (await f.exists()) await f.delete();
      } catch (_) {}
    }
  }

  // --------------------------------------------------------------- utils
  Future<void> _writeAtomic(File dst, Uint8List bytes) async {
    await dst.parent.create(recursive: true);
    final tmp = File('${dst.path}.part');
    await tmp.writeAsBytes(bytes, flush: true);
    await tmp.rename(dst.path);
  }

  String _friendly(Object e) {
    final s = e.toString().toLowerCase();
    if (s.contains('socket') || s.contains('host lookup') || s.contains('connection') || e is TimeoutException) {
      return 'Sin conexión con la nube';
    }
    if (e is StorageException) return e.message;
    return e.toString();
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}
