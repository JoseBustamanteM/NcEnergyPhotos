import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart' as crypto;
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart' show AppLifecycleListener;
import 'package:open_filex/open_filex.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../config.dart';

class AppRelease {
  AppRelease({
    required this.version,
    required this.notes,
    required this.apkUrl,
    required this.apkSize,
    this.sha256Url,
    this.publishedAt,
  });

  final String version;
  final String notes;
  final String apkUrl;
  final int apkSize;
  final String? sha256Url;
  final DateTime? publishedAt;
}

enum UpdateState { idle, checking, available, downloading, readyToInstall, installing, error }

/// Actualizaciones automáticas (solo Android) desde GitHub Releases.
///
/// 1. Consulta la última Release del repositorio.
/// 2. Si su versión es mayor que la instalada, la ofrece.
/// 3. Descarga el APK, verifica su SHA-256 y abre el instalador de Android.
///    Android además exige que el APK esté firmado con la MISMA llave que la
///    app instalada, así que nadie puede colar una versión falsa.
class UpdateService extends ChangeNotifier {
  UpdateService({String? repo}) : repo = repo ?? AppConfig.githubRepo;

  final String repo;

  UpdateState state = UpdateState.idle;
  String currentVersion = AppConfig.appVersion;
  AppRelease? release;
  double? progress;
  String? error;
  String? _apkPath;
  DateTime? _lastCheck;

  bool get supported => Platform.isAndroid;

  Future<void> loadCurrentVersion() async {
    try {
      currentVersion = (await PackageInfo.fromPlatform()).version;
    } catch (_) {}
  }

  /// [force] = el usuario tocó "Buscar actualizaciones".
  Future<void> check({bool force = false}) async {
    if (!supported) return;
    if (state == UpdateState.downloading || state == UpdateState.checking) return;
    if (!force && _lastCheck != null && DateTime.now().difference(_lastCheck!) < const Duration(hours: 6)) {
      return;
    }
    _set(UpdateState.checking);
    try {
      await loadCurrentVersion();
      final r = await fetchLatest();
      _lastCheck = DateTime.now();
      if (r != null && isNewer(r.version, currentVersion)) {
        release = r;
        _set(UpdateState.available);
      } else {
        release = null;
        _set(UpdateState.idle);
      }
    } catch (e) {
      error = force ? 'No se pudo consultar actualizaciones (¿sin internet?)' : null;
      _set(force ? UpdateState.error : UpdateState.idle);
    }
  }

  Future<AppRelease?> fetchLatest() async {
    final json = await _getJson(Uri.parse('https://api.github.com/repos/$repo/releases/latest'));
    if (json == null) return null;
    final assets = (json['assets'] as List? ?? []).cast<Map<String, dynamic>>();
    Map<String, dynamic>? asset(String name) => assets.where((a) => a['name'] == name).firstOrNull;
    final apk = asset(AppConfig.apkAssetName);
    if (apk == null) return null;
    final sha = asset('${AppConfig.apkAssetName}.sha256');
    return AppRelease(
      version: (json['tag_name'] as String).replaceFirst(RegExp('^v'), ''),
      notes: (json['body'] as String?) ?? '',
      apkUrl: apk['browser_download_url'] as String,
      apkSize: (apk['size'] as num?)?.toInt() ?? 0,
      sha256Url: sha?['browser_download_url'] as String?,
      publishedAt: DateTime.tryParse(json['published_at'] as String? ?? ''),
    );
  }

  Future<void> downloadAndInstall() async {
    final r = release;
    if (r == null) return;
    if (_apkPath != null && File(_apkPath!).existsSync()) {
      await _install();
      return;
    }
    progress = 0;
    error = null;
    _set(UpdateState.downloading);
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 20);
    try {
      final dir = Directory(p.join((await getTemporaryDirectory()).path, 'update'));
      if (dir.existsSync()) dir.deleteSync(recursive: true);
      dir.createSync(recursive: true);
      final file = File(p.join(dir.path, 'NcEnergyFotos-${r.version}.apk'));

      final req = await client.getUrl(Uri.parse(r.apkUrl));
      req.headers.set(HttpHeaders.userAgentHeader, 'NcEnergyFotos-updater');
      final res = await req.close();
      if (res.statusCode != 200) throw HttpException('HTTP ${res.statusCode}');
      final total = res.contentLength > 0 ? res.contentLength : r.apkSize;
      final sink = file.openWrite();
      var received = 0;
      var lastNotify = DateTime.now();
      await for (final chunk in res) {
        sink.add(chunk);
        received += chunk.length;
        if (total > 0 && DateTime.now().difference(lastNotify).inMilliseconds > 150) {
          progress = received / total;
          lastNotify = DateTime.now();
          notifyListeners();
        }
      }
      await sink.close();

      if (r.sha256Url != null) {
        final expected = (await _getText(Uri.parse(r.sha256Url!)))?.trim().split(RegExp(r'\s+')).first;
        final actual = (await crypto.sha256.bind(file.openRead()).first).toString();
        if (expected == null || expected.toLowerCase() != actual) {
          await file.delete();
          throw const FormatException('La descarga no coincide con la firma publicada (SHA-256).');
        }
      }
      _apkPath = file.path;
      progress = 1;
      _set(UpdateState.readyToInstall);
      await _install();
    } catch (e) {
      error = e is FormatException ? e.message : 'Error al descargar: $e';
      _set(UpdateState.error);
    } finally {
      client.close();
    }
  }

  static const _channel = MethodChannel('nc/installer');
  AppLifecycleListener? _resumeListener;

  /// Instala con el instalador nativo (Android 12+: sin confirmar desde la
  /// segunda actualización hecha por la app). Si falla, abre el APK como antes.
  Future<void> _install() async {
    if (Platform.isAndroid) {
      try {
        if (await _channel.invokeMethod<bool>('canInstall') == false) {
          // Falta "Instalar apps desconocidas": se abre el ajuste y, al volver,
          // se reintenta solo.
          error = 'Activa "Permitir desde esta fuente" y vuelve a la app.';
          _set(UpdateState.error);
          _resumeListener?.dispose();
          _resumeListener = AppLifecycleListener(onResume: () {
            _resumeListener?.dispose();
            _resumeListener = null;
            error = null;
            _set(UpdateState.readyToInstall);
            unawaited(_install());
          });
          await _channel.invokeMethod<void>('openInstallSettings');
          return;
        }
        _set(UpdateState.installing);
        final r = await _channel
            .invokeMethod<String>('install', {'path': _apkPath})
            .timeout(const Duration(minutes: 3), onTimeout: () => 'aborted');
        // "ok" casi nunca llega: Android cierra la app al reemplazarla.
        _set(r == 'ok' ? UpdateState.idle : UpdateState.readyToInstall);
        return;
      } on PlatformException catch (e) {
        debugPrint('Instalador nativo falló (${e.message}); se usa el método anterior');
      } on MissingPluginException {
        // sin canal nativo: método anterior
      }
      _set(UpdateState.readyToInstall);
    }
    final res = await OpenFilex.open(_apkPath!, type: 'application/vnd.android.package-archive');
    if (res.type != ResultType.done) {
      error = res.type == ResultType.permissionDenied
          ? 'Permite "Instalar apps desconocidas" para NC Energy Fotos en Ajustes y vuelve a intentar.'
          : 'No se pudo abrir el instalador: ${res.message}';
      _set(UpdateState.error);
    }
  }

  /// "Más tarde": oculta el aviso hasta el próximo inicio de la app.
  bool snoozed = false;
  void snooze() {
    snoozed = true;
    notifyListeners();
  }

  Future<Map<String, dynamic>?> _getJson(Uri uri) async {
    final text = await _getText(uri, accept: 'application/vnd.github+json');
    return text == null ? null : jsonDecode(text) as Map<String, dynamic>;
  }

  Future<String?> _getText(Uri uri, {String? accept}) async {
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 15);
    try {
      final req = await client.getUrl(uri);
      req.headers.set(HttpHeaders.userAgentHeader, 'NcEnergyFotos-updater');
      if (accept != null) req.headers.set(HttpHeaders.acceptHeader, accept);
      final res = await req.close().timeout(const Duration(seconds: 20));
      if (res.statusCode == 404) return null;
      if (res.statusCode != 200) throw HttpException('HTTP ${res.statusCode}');
      return await utf8.decoder.bind(res).join();
    } finally {
      client.close();
    }
  }

  void _set(UpdateState s) {
    state = s;
    notifyListeners();
  }
}

/// true si [candidate] (ej "1.2.0") es mayor que [current] (ej "1.1.9").
bool isNewer(String candidate, String current) {
  List<int> parse(String v) => v
      .split('+')
      .first
      .split('.')
      .map((x) => int.tryParse(RegExp(r'\d+').stringMatch(x) ?? '') ?? 0)
      .toList();
  final a = parse(candidate);
  final b = parse(current);
  for (var i = 0; i < 3; i++) {
    final x = i < a.length ? a[i] : 0;
    final y = i < b.length ? b[i] : 0;
    if (x != y) return x > y;
  }
  return false;
}
