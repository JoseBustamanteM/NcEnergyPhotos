import 'dart:async';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/foundation.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../data/local_db.dart';
import '../models/folder.dart';
import '../models/photo.dart';
import '../models/project.dart';
import 'auth_service.dart';
import 'data_changes.dart';

enum SyncState { idle, syncing, offline, error }

/// Sincroniza los metadatos con Supabase (proyectos, subcarpetas, cabeceras
/// de fotos y auditoría). Las imágenes las sube CloudService, que corre
/// después de cada sincronización ([onSynced]).
///
/// Estrategia "offline-first":
///  1. PUSH: sube las filas marcadas `dirty` (upsert por id).
///  2. PULL: baja lo que cambió desde el último cursor (`updated_at`,
///     asignado por el servidor) con un margen de seguridad.
class SyncService extends ChangeNotifier {
  SyncService(this._client, this._db, this._auth, this._changes, {Future<bool> Function()? isOnline})
      : _isOnline = isOnline ?? _defaultIsOnline;

  final Future<bool> Function() _isOnline;

  static Future<bool> _defaultIsOnline() async {
    try {
      final r = await Connectivity().checkConnectivity();
      return !r.contains(ConnectivityResult.none);
    } catch (_) {
      return true; // si no se puede saber, se intenta igual
    }
  }

  /// Límite por llamada a Supabase: una red lenta nunca deja la
  /// sincronización "colgada".
  static const _callTimeout = Duration(seconds: 30);

  /// Cuántas sincronizaciones completas se han hecho (diagnóstico/pruebas).
  int completedRuns = 0;

  final SupabaseClient _client;
  final LocalDb _db;
  final AuthService _auth;
  final DataChanges _changes;

  SyncState state = SyncState.idle;
  DateTime? lastSyncAt;
  String? lastError;
  int pending = 0;

  /// Se llama después de cada sincronización correcta.
  void Function()? onSynced;

  Timer? _debounce;
  Timer? _periodic;
  StreamSubscription<List<ConnectivityResult>>? _connSub;
  bool _running = false;
  bool _again = false;

  static const _pageSize = 500;
  static const _overlap = Duration(minutes: 2);

  bool _started = false;

  /// Idempotente: se llama al iniciar sesión.
  void start() {
    if (_started) {
      requestSync();
      return;
    }
    _started = true;
    _connSub = Connectivity().onConnectivityChanged.listen((r) {
      if (!r.contains(ConnectivityResult.none)) requestSync();
    });
    _periodic = Timer.periodic(const Duration(minutes: 5), (_) => syncNow());
    refreshPending();
    syncNow();
  }

  /// Programa una sincronización en unos segundos (agrupa varios cambios).
  void requestSync() {
    refreshPending();
    _debounce?.cancel();
    _debounce = Timer(const Duration(seconds: 3), syncNow);
  }

  Future<void> refreshPending() async {
    pending = await _db.pendingCount();
    notifyListeners();
  }

  Future<void> syncNow() async {
    if (!_auth.isLoggedIn) return;
    if (_running) {
      _again = true;
      return;
    }
    _running = true;
    try {
      if (!await _isOnline()) {
        _setState(SyncState.offline);
        return;
      }
      _setState(SyncState.syncing);
      await _auth.refreshProfile();
      if (!_auth.isLoggedIn) {
        _setState(SyncState.idle);
        return;
      }

      final pushed = await _push();
      final pulled = await _pull();
      lastSyncAt = DateTime.now();
      completedRuns++;
      if (state == SyncState.syncing) lastError = _pushError;
      pending = await _db.pendingCount();
      _setState(SyncState.idle);
      if (pushed + pulled > 0) _changes.bump();
      onSynced?.call();
    } catch (e) {
      lastError = _friendly(e);
      pending = await _db.pendingCount();
      _setState(_looksOffline(e) ? SyncState.offline : SyncState.error);
    } finally {
      _running = false;
      if (_again) {
        _again = false;
        unawaited(syncNow());
      }
    }
  }

  // ------------------------------------------------------------------ PUSH
  String? _pushError;

  Future<int> _push() async {
    _pushError = null;
    var n = 0;
    // Orden importante por las llaves foráneas: proyectos → carpetas → fotos.
    n += await _pushTable('projects', (m) => Project.fromLocal(m).toRemote());
    n += await _pushTable('folders', (m) => Folder.fromLocal(m).toRemote());
    n += await _pushTable('photos', (m) => Photo.fromLocal(m).toRemote());
    n += await _pushAudit();
    return n;
  }

  Future<int> _pushTable(
      String table, Map<String, Object?> Function(Map<String, Object?>) toRemote) async {
    final rows = await _db.dirtyRows(table);
    if (rows.isEmpty) return 0;
    var ok = 0;
    String? firstError;
    for (var i = 0; i < rows.length; i += 100) {
      final chunk = rows.sublist(i, (i + 100).clamp(0, rows.length));
      try {
        await _client.from(table).upsert(chunk.map(toRemote).toList()).timeout(_callTimeout);
        for (final r in chunk) {
          await _db.markClean(table, r['id'] as String, r['updated_at'] as String);
        }
        ok += chunk.length;
      } on PostgrestException {
        // Algún registro fue rechazado (p. ej. permisos): reintenta de a uno
        // para no bloquear a los demás.
        for (final r in chunk) {
          try {
            await _client.from(table).upsert(toRemote(r)).timeout(_callTimeout);
            await _db.markClean(table, r['id'] as String, r['updated_at'] as String);
            ok++;
          } on PostgrestException catch (e) {
            firstError ??= '$table: ${e.message}';
          }
        }
      }
    }
    if (firstError != null) _pushError = firstError;
    return ok;
  }

  Future<int> _pushAudit() async {
    // Solo se puede subir la auditoría del usuario con sesión activa (RLS).
    final uid = _auth.userId;
    if (uid == null) return 0;
    final rows = await _db.db.query('audit_log',
        where: 'dirty = 1 AND user_id = ?', whereArgs: [uid], limit: 500);
    if (rows.isEmpty) return 0;
    final payload = rows.map((r) {
      final m = Map<String, Object?>.from(r)..remove('dirty');
      return m;
    }).toList();
    await _client.from('audit_log').upsert(payload, ignoreDuplicates: true).timeout(_callTimeout);
    for (final r in rows) {
      await _db.markAuditClean(r['id'] as String);
    }
    return 0; // no afecta lo que se muestra
  }

  // ------------------------------------------------------------------ PULL
  Future<int> _pull() async {
    var n = 0;
    n += await _pullTable('projects', (m) => _db.mergeRemoteProject(Project.fromRemote(m)));
    n += await _pullTable('folders', (m) => _db.mergeRemoteFolder(Folder.fromRemote(m)));
    n += await _pullTable('photos', (m) => _db.mergeRemotePhoto(Photo.fromRemote(m)));
    return n;
  }

  Future<int> _pullTable(String table, Future<void> Function(Map<String, dynamic>) merge) async {
    final key = 'cursor_$table';
    final cursorStr = await _db.getKv(key);
    final since = cursorStr == null
        ? DateTime.utc(2000)
        : DateTime.parse(cursorStr).subtract(_overlap);
    var maxSeen = cursorStr == null ? null : DateTime.parse(cursorStr);
    var count = 0;
    var from = 0;
    while (true) {
      final rows = await _client
          .from(table)
          .select()
          .gt('updated_at', since.toUtc().toIso8601String())
          .order('updated_at')
          .order('id')
          .range(from, from + _pageSize - 1)
          .timeout(_callTimeout);
      if (rows.isEmpty) break;
      for (final r in rows) {
        await merge(r);
        final u = DateTime.parse(r['updated_at'] as String);
        if (maxSeen == null || u.isAfter(maxSeen)) maxSeen = u;
      }
      count += rows.length;
      if (rows.length < _pageSize) break;
      from += _pageSize;
    }
    if (maxSeen != null) await _db.setKv(key, maxSeen.toUtc().toIso8601String());
    return count;
  }

  // ----------------------------------------------------------------- utils
  void _setState(SyncState s) {
    state = s;
    notifyListeners();
  }

  bool _looksOffline(Object e) {
    final s = e.toString().toLowerCase();
    return s.contains('socket') ||
        s.contains('failed host lookup') ||
        s.contains('connection') ||
        s.contains('timed out') ||
        e is TimeoutException;
  }

  String _friendly(Object e) {
    if (_looksOffline(e)) return 'Sin conexión con el servidor';
    if (e is PostgrestException) return e.message;
    if (e is AuthException) return 'Sesión expirada, vuelve a ingresar';
    return e.toString();
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _periodic?.cancel();
    _connSub?.cancel();
    super.dispose();
  }
}
