import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:nc_energy_photos/models/photo.dart';
import 'package:nc_energy_photos/services/wifi_server_service.dart';

import 'helpers.dart';

void main() {

  test('servidor Wi-Fi: exige PIN, bloquea fuerza bruta y entrega el ZIP', () async {
    final dev = await FakeDevice.create('Juan');
    final scratch = await Directory.systemTemp.createTemp('ncwifi_');
    final project = await dev.photos.createProject(code: 'OT-10', name: 'Wifi');
    await dev.photos.addPhoto(
        project: project, sourcePath: await makeJpeg(scratch, '1.jpg', 3), source: PhotoSource.camara);

    final server = WifiServerService(db: dev.db, storage: dev.storage, exporter: () => dev.exporter, ipResolver: () async => '127.0.0.1');
    await server.start();
    expect(server.running, isTrue, reason: server.error);
    final port = Uri.parse(server.url!).port;
    final base = 'http://127.0.0.1:$port';
    final client = HttpClient();

    Future<(int, String, HttpClientResponse)> get(String path, {String? cookie}) async {
      final req = await client.getUrl(Uri.parse('$base$path'));
      if (cookie != null) req.headers.add('Cookie', cookie);
      req.followRedirects = false;
      final res = await req.close();
      final body = await res.transform(const Utf8Decoder(allowMalformed: true)).join();
      return (res.statusCode, body, res);
    }

    Future<HttpClientResponse> login(String pin) async {
      final req = await client.postUrl(Uri.parse('$base/login'));
      req.followRedirects = false;
      req.headers.contentType = ContentType('application', 'x-www-form-urlencoded');
      req.write('pin=$pin');
      final res = await req.close();
      await res.drain<void>();
      return res;
    }

    // Sin sesión: muestra login, no la lista ni el ZIP.
    final (_, body, _) = await get('/');
    expect(body, contains('PIN'));
    expect(body, isNot(contains('OT-10')));
    final (_, zipNoAuth, _) = await get('/zip/${project.id}');
    expect(zipNoAuth, contains('PIN'));

    // PIN incorrecto.
    final wrong = await login('000000' == server.pin ? '111111' : '000000');
    expect(wrong.statusCode, HttpStatus.unauthorized);

    // PIN correcto → cookie.
    final ok = await login(server.pin!);
    expect(ok.statusCode, HttpStatus.seeOther);
    final cookie = ok.cookies.firstWhere((c) => c.name == 'ncsid');
    final cookieHeader = 'ncsid=${cookie.value}';

    final (_, index, _) = await get('/', cookie: cookieHeader);
    expect(index, contains('OT-10'));

    final req = await client.getUrl(Uri.parse('$base/zip/${project.id}'));
    req.headers.add('Cookie', cookieHeader);
    final res = await req.close();
    expect(res.statusCode, 200);
    expect(res.headers.value('content-disposition'), contains('.zip'));
    final bytes = await res.fold<List<int>>([], (a, b) => a..addAll(b));
    expect(bytes.sublist(0, 2), [0x50, 0x4B]); // "PK" = ZIP

    // Fuerza bruta: tras 5 intentos fallidos se bloquea incluso el PIN correcto.
    for (var i = 0; i < 5; i++) {
      await login('999999' == server.pin ? '888888' : '999999');
    }
    final blocked = await login(server.pin!);
    expect(blocked.statusCode, HttpStatus.tooManyRequests);

    client.close(force: true);
    await server.stop();
    expect(server.running, isFalse);
    await scratch.delete(recursive: true);
    await dev.dispose();
  });
}
