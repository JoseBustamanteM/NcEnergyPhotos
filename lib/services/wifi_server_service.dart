import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:network_info_plus/network_info_plus.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

import '../config.dart';
import '../data/local_db.dart';
import '../models/folder.dart';
import '../models/photo.dart';
import '../utils/format.dart';
import 'export_service.dart';
import 'storage_service.dart';

class ServerLogEntry {
  ServerLogEntry(this.message) : at = DateTime.now();
  final DateTime at;
  final String message;
}

/// Servidor web que corre DENTRO del celular, solo mientras la pantalla
/// "Servidor Wi-Fi" está abierta.
///
/// El PC (en la misma red Wi-Fi, o conectado al hotspot del celular) abre
/// http://IP-del-celular:8080 en el navegador, ingresa el PIN de 6 dígitos
/// que muestra la app y descarga los ZIP de los proyectos o fotos sueltas.
///
/// Seguridad:
///  * PIN aleatorio nuevo cada vez que se enciende.
///  * Bloqueo de 5 minutos tras 5 PIN incorrectos.
///  * Cookie de sesión aleatoria (HttpOnly, SameSite=Strict).
///  * Se apaga solo tras 15 minutos sin actividad o al salir de la pantalla.
///  * Solo responde a IPs de redes privadas (LAN).
class WifiServerService extends ChangeNotifier {
  WifiServerService({
    required this.db,
    required this.storage,
    required this.exporter,
    Future<String?> Function()? ipResolver,
  }) : _ipResolver = ipResolver; // ignore: prefer_initializing_formals

  final LocalDb db;
  final StorageService storage;
  final ExportService Function() exporter;
  final Future<String?> Function()? _ipResolver;

  HttpServer? _server;
  String? url;
  String? pin;
  String? error;
  final logs = <ServerLogEntry>[];
  final _tokens = <String>{};
  int _failed = 0;
  DateTime? _lockedUntil;
  DateTime _lastActivity = DateTime.now();
  Timer? _idleTimer;

  static const idleTimeout = Duration(minutes: 15);

  bool get running => _server != null;

  Future<void> start() async {
    if (running) return;
    error = null;
    final ip = await (_ipResolver ?? _localIp)();
    if (ip == null) {
      error = 'No se encontró una red Wi-Fi. Conecta el celular y el PC a la misma red '
          '(o activa el hotspot del celular y conecta el PC a él).';
      notifyListeners();
      return;
    }
    HttpServer? server;
    for (var port = AppConfig.wifiServerPort; port < AppConfig.wifiServerPort + 10; port++) {
      try {
        server = await HttpServer.bind(InternetAddress.anyIPv4, port);
        break;
      } on SocketException {
        continue;
      }
    }
    if (server == null) {
      error = 'No se pudo abrir el puerto del servidor.';
      notifyListeners();
      return;
    }
    _server = server;
    server.autoCompress = false;
    server.listen(_handle, onError: (_) {});
    pin = _randomPin();
    url = 'http://$ip:${server.port}';
    _tokens.clear();
    _failed = 0;
    _lockedUntil = null;
    _lastActivity = DateTime.now();
    logs.clear();
    _log('Servidor iniciado en $url');
    _idleTimer = Timer.periodic(const Duration(seconds: 30), (_) {
      if (DateTime.now().difference(_lastActivity) > idleTimeout) {
        _log('Apagado por inactividad');
        stop();
      }
    });
    await _wakelock(true);
    notifyListeners();
  }

  Future<void> stop() async {
    _idleTimer?.cancel();
    _idleTimer = null;
    await _server?.close(force: true);
    _server = null;
    url = null;
    pin = null;
    _tokens.clear();
    await _wakelock(false);
    notifyListeners();
  }

  // --------------------------------------------------------------- HTTP
  Future<void> _handle(HttpRequest req) async {
    final res = req.response;
    final remote = req.connectionInfo?.remoteAddress;
    try {
      if (remote == null || !_isPrivate(remote)) {
        res.statusCode = HttpStatus.forbidden;
        await res.close();
        return;
      }
      _lastActivity = DateTime.now();
      res.headers
        ..set('X-Frame-Options', 'DENY')
        ..set('X-Content-Type-Options', 'nosniff')
        ..set('Referrer-Policy', 'no-referrer')
        ..set('Cache-Control', 'no-store')
        ..set('Content-Security-Policy',
            "default-src 'self'; img-src 'self'; style-src 'unsafe-inline'; form-action 'self'");

      final path = req.uri.path;
      if (req.method == 'POST' && path == '/login') return await _login(req, remote.address);
      if (!_authenticated(req)) return await _html(res, _loginPage(), status: HttpStatus.ok);

      if (path == '/' && req.method == 'GET') return await _html(res, await _indexPage());
      if (path == '/logout') {
        _tokens.remove(_cookieToken(req));
        return await _redirect(res, '/');
      }
      final seg = req.uri.pathSegments;
      if (seg.length == 2 && seg[0] == 'proyecto') return await _html(res, await _projectPage(seg[1]));
      if (seg.length == 2 && seg[0] == 'zip') return await _downloadZip(req, seg[1], remote.address);
      if (seg.length == 2 && seg[0] == 'foto') return await _downloadPhoto(req, seg[1], inline: true);
      if (seg.length == 2 && seg[0] == 'descargar') return await _downloadPhoto(req, seg[1], inline: false);

      res.statusCode = HttpStatus.notFound;
      res.write('No encontrado');
      await res.close();
    } catch (e) {
      try {
        res.statusCode = HttpStatus.internalServerError;
        res.write('Error: $e');
        await res.close();
      } catch (_) {}
    }
  }

  Future<void> _login(HttpRequest req, String ip) async {
    final res = req.response;
    final now = DateTime.now();
    if (_lockedUntil != null && now.isBefore(_lockedUntil!)) {
      return _html(res, _loginPage(error: 'Demasiados intentos. Espera unos minutos.'),
          status: HttpStatus.tooManyRequests);
    }
    final body = await utf8.decoder.bind(req).join().timeout(const Duration(seconds: 10));
    final form = Uri.splitQueryString(body.length > 1000 ? '' : body);
    if (_constantTimeEquals(form['pin'] ?? '', pin ?? '')) {
      _failed = 0;
      final token = _randomToken();
      _tokens.add(token);
      res.headers.add('Set-Cookie', 'ncsid=$token; HttpOnly; SameSite=Strict; Path=/');
      _log('Acceso concedido a $ip');
      return _redirect(res, '/');
    }
    _failed++;
    _log('PIN incorrecto desde $ip');
    if (_failed >= 5) {
      _lockedUntil = now.add(const Duration(minutes: 5));
      _failed = 0;
      _log('Acceso bloqueado 5 minutos');
    }
    return _html(res, _loginPage(error: 'PIN incorrecto.'), status: HttpStatus.unauthorized);
  }

  Future<void> _downloadZip(HttpRequest req, String projectId, String ip) async {
    final res = req.response;
    final project = await db.project(projectId);
    if (project == null) {
      res.statusCode = HttpStatus.notFound;
      await res.close();
      return;
    }
    _log('$ip está descargando ${project.code} (generando ZIP…)');
    final tmp = await storage.newTempDir('wifi');
    try {
      final result = await exporter().exportProject(projectId, outputDir: tmp);
      final name = result.file.uri.pathSegments.last;
      res.headers
        ..contentType = ContentType('application', 'zip')
        ..contentLength = await result.file.length()
        ..set('Content-Disposition', 'attachment; filename="$name"');
      await res.addStream(result.file.openRead());
      await res.close();
      _log('$ip descargó $name (${result.photoCount} fotos)');
    } finally {
      await tmp.delete(recursive: true);
    }
  }

  Future<void> _downloadPhoto(HttpRequest req, String photoId, {required bool inline}) async {
    final res = req.response;
    final ph = await db.photo(photoId);
    final file = (ph?.localPath == null) ? null : storage.file(ph!.localPath!);
    if (ph == null || file == null || !file.existsSync()) {
      res.statusCode = HttpStatus.notFound;
      await res.close();
      return;
    }
    final ext = ph.fileName.toLowerCase();
    res.headers
      ..contentType = ext.endsWith('.png') ? ContentType('image', 'png') : ContentType('image', 'jpeg')
      ..contentLength = await file.length()
      ..set('Content-Disposition', '${inline ? 'inline' : 'attachment'}; filename="${ph.fileName}"');
    await res.addStream(file.openRead());
    await res.close();
  }

  // ---------------------------------------------------------------- HTML
  Future<String> _indexPage() async {
    final projects = await db.projects();
    final stats = await db.projectStats();
    final rows = projects.map((p) {
      final s = stats[p.id] ?? const ProjectStats();
      return '''
<tr>
  <td><a href="/proyecto/${p.id}"><b>${_e(p.code)}</b> · ${_e(p.name)}</a><br><small>${_e(p.status.label)}${p.client.isNotEmpty ? ' · ${_e(p.client)}' : ''}</small></td>
  <td>${s.localCount}</td>
  <td>${fmtBytes(s.localBytes)}</td>
  <td>${s.localCount > 0 ? '<a class="btn" href="/zip/${p.id}">Descargar ZIP</a>' : '-'}</td>
</tr>''';
    }).join();
    return _layout('Proyectos', '''
<table>
<thead><tr><th>Proyecto</th><th>Fotos</th><th>Tamaño</th><th></th></tr></thead>
<tbody>${rows.isEmpty ? '<tr><td colspan="4">Sin proyectos</td></tr>' : rows}</tbody>
</table>
<p><small>El ZIP contiene una carpeta por proyecto, subcarpetas, un reporte CSV para Excel y un archivo para re-importar en otro celular.</small></p>''');
  }

  Future<String> _projectPage(String id) async {
    final project = await db.project(id);
    if (project == null) return _layout('No encontrado', '<p>Proyecto no encontrado.</p>');
    final tree = FolderTree(await db.folders(id));
    final photos = await db.photos(id);
    final cards = photos.map((Photo ph) => '''
<figure>
  <a href="/foto/${ph.id}" target="_blank"><img loading="lazy" src="/foto/${ph.id}" alt=""></a>
  <figcaption>
    ${_e(ph.folderId != null ? tree.pathName(ph.folderId) : '(raíz)')} · ${fmtDateTime(ph.takenAt)}<br>
    ${_e(ph.authorName)}${ph.note.isNotEmpty ? ' · ${_e(ph.note)}' : ''}<br>
    <a href="/descargar/${ph.id}">Descargar</a>
  </figcaption>
</figure>''').join();
    return _layout('${project.code} · ${project.name}', '''
<p><a href="/">← Proyectos</a> &nbsp; <a class="btn" href="/zip/${project.id}">Descargar todo (ZIP)</a></p>
<div class="grid">${cards.isEmpty ? '<p>Sin fotos en este dispositivo.</p>' : cards}</div>''');
  }

  String _loginPage({String? error}) => _layout('Ingresar', '''
<form method="post" action="/login" class="login">
  <p>Ingresa el PIN que aparece en la pantalla del celular.</p>
  <input name="pin" inputmode="numeric" pattern="[0-9]*" maxlength="6" autofocus autocomplete="off" placeholder="PIN de 6 dígitos">
  <button type="submit">Entrar</button>
  ${error != null ? '<p class="err">${_e(error)}</p>' : ''}
</form>''', showLogout: false);

  String _layout(String title, String body, {bool showLogout = true}) => '''
<!doctype html><html lang="es"><head><meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1">
<title>${_e(title)} · ${AppConfig.appName}</title>
<style>
body{font-family:system-ui,Segoe UI,Arial,sans-serif;margin:0;background:#f4f6f8;color:#1b1f24}
header{background:#0b3d91;color:#fff;padding:14px 20px;display:flex;justify-content:space-between;align-items:center}
header a{color:#fff}
main{max-width:1100px;margin:20px auto;padding:0 16px}
table{width:100%;border-collapse:collapse;background:#fff;border-radius:8px;overflow:hidden}
th,td{padding:10px 12px;border-bottom:1px solid #e3e6ea;text-align:left;vertical-align:middle}
a{color:#0b3d91}
.btn,button{background:#f5a300;color:#111;border:0;padding:8px 14px;border-radius:6px;text-decoration:none;font-weight:600;cursor:pointer}
.grid{display:grid;grid-template-columns:repeat(auto-fill,minmax(220px,1fr));gap:12px}
figure{margin:0;background:#fff;border-radius:8px;overflow:hidden}
figure img{width:100%;height:170px;object-fit:cover;display:block}
figcaption{padding:8px;font-size:13px}
.login{background:#fff;max-width:340px;margin:60px auto;padding:24px;border-radius:10px;display:flex;flex-direction:column;gap:12px}
.login input{font-size:24px;letter-spacing:6px;text-align:center;padding:10px}
.err{color:#b00020}
</style></head><body>
<header><b>⚡ ${AppConfig.appName}</b>${showLogout ? '<a href="/logout">Salir</a>' : ''}</header>
<main><h2>${_e(title)}</h2>$body</main></body></html>''';

  // --------------------------------------------------------------- utils
  Future<void> _html(HttpResponse res, String html, {int status = HttpStatus.ok}) async {
    res.statusCode = status;
    res.headers.contentType = ContentType.html;
    res.write(html);
    await res.close();
  }

  Future<void> _redirect(HttpResponse res, String to) async {
    res.statusCode = HttpStatus.seeOther;
    res.headers.set('Location', to);
    await res.close();
  }

  bool _authenticated(HttpRequest req) {
    final t = _cookieToken(req);
    return t != null && _tokens.contains(t);
  }

  String? _cookieToken(HttpRequest req) {
    for (final c in req.cookies) {
      if (c.name == 'ncsid') return c.value;
    }
    return null;
  }

  void _log(String m) {
    logs.insert(0, ServerLogEntry(m));
    if (logs.length > 100) logs.removeLast();
    notifyListeners();
  }

  static String _e(String s) => const HtmlEscape().convert(s);

  static String _randomPin() {
    final r = Random.secure();
    return List.generate(6, (_) => r.nextInt(10)).join();
  }

  static String _randomToken() {
    final r = Random.secure();
    return List.generate(32, (_) => r.nextInt(256).toRadixString(16).padLeft(2, '0')).join();
  }

  static bool _constantTimeEquals(String a, String b) {
    if (a.length != b.length) return false;
    var diff = 0;
    for (var i = 0; i < a.length; i++) {
      diff |= a.codeUnitAt(i) ^ b.codeUnitAt(i);
    }
    return diff == 0;
  }

  static bool _isPrivate(InternetAddress a) {
    if (a.isLoopback || a.isLinkLocal) return true;
    if (a.type != InternetAddressType.IPv4) return false;
    final b = a.rawAddress;
    return b[0] == 10 ||
        (b[0] == 172 && b[1] >= 16 && b[1] <= 31) ||
        (b[0] == 192 && b[1] == 168);
  }

  Future<void> _wakelock(bool on) async {
    try {
      on ? await WakelockPlus.enable() : await WakelockPlus.disable();
    } catch (_) {}
  }

  Future<String?> _localIp() async {
    try {
      final ip = await NetworkInfo().getWifiIP();
      if (ip != null && ip.isNotEmpty && ip != '0.0.0.0') return ip;
    } catch (_) {}
    // Hotspot u otras interfaces: busca una IPv4 privada.
    try {
      final ifaces = await NetworkInterface.list(type: InternetAddressType.IPv4);
      for (final i in ifaces) {
        for (final a in i.addresses) {
          if (!a.isLoopback && _isPrivate(a)) return a.address;
        }
      }
    } catch (_) {}
    return null;
  }

  @override
  void dispose() {
    stop();
    super.dispose();
  }
}
