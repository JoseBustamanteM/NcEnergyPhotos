// Prueba de integración contra un Supabase REAL (dos "celulares" A y B).
//
// No corre por defecto. Para ejecutarla:
//   NC_IT_URL=https://xxx.supabase.co NC_IT_KEY=sb_publishable_... \
//   NC_IT_EMAIL=admin@... NC_IT_PASSWORD=... \
//   flutter test test/integration/supabase_sync_test.dart
//
// Crea datos con código "IT-…"; bórralos después desde el SQL Editor:
//   delete from public.projects where code like 'IT-%';
//   delete from public.audit_log where details like '%IT-%';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:nc_energy_photos/models/photo.dart';
import 'package:nc_energy_photos/services/auth_service.dart';
import 'package:nc_energy_photos/services/data_changes.dart';
import 'package:nc_energy_photos/services/sync_service.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../helpers.dart';

final _env = Platform.environment;
final _enabled = ['NC_IT_URL', 'NC_IT_KEY', 'NC_IT_EMAIL', 'NC_IT_PASSWORD'].every(_env.containsKey);

/// Respeta HTTPS_PROXY y un CA extra (entornos corporativos / sandbox).
class _ProxyOverrides extends HttpOverrides {
  @override
  HttpClient createHttpClient(SecurityContext? context) {
    final ca = _env['NC_IT_CA_BUNDLE'];
    final ctx = SecurityContext(withTrustedRoots: true);
    if (ca != null) ctx.setTrustedCertificates(ca);
    final c = super.createHttpClient(ctx);
    c.findProxy = (uri) => HttpClient.findProxyFromEnvironment(uri, environment: _env);
    return c;
  }
}

class _Phone {
  _Phone(this.dev, this.client, this.auth, this.sync);
  final FakeDevice dev;
  final SupabaseClient client;
  final AuthService auth;
  final SyncService sync;

  static Future<_Phone> create(String name) async {
    final client = SupabaseClient(_env['NC_IT_URL']!, _env['NC_IT_KEY']!);
    final dev = await FakeDevice.create(name);
    final auth = AuthService(client, dev.settings);
    await auth.signIn(_env['NC_IT_EMAIL']!, _env['NC_IT_PASSWORD']!);
    final sync = SyncService(client, dev.db, auth, DataChanges(), isOnline: () async => true);
    return _Phone(dev, client, auth, sync);
  }

  Future<void> syncOk() async {
    await sync.syncNow();
    expect(sync.state, SyncState.idle, reason: 'estado ${sync.state}: ${sync.lastError}');
    expect(sync.lastError, isNull);
  }
}

void main() {
  if (_enabled) HttpOverrides.global = _ProxyOverrides();

  test('sincronización real entre dos celulares', () async {
    final a = await _Phone.create('Cel A');
    final b = await _Phone.create('Cel B');
    final scratch = await Directory.systemTemp.createTemp('ncit_');
    // FakeDevice usa un userId ficticio: usar el real del login.
    final uid = a.auth.userId!;
    final aPhotos = a.dev.photos;

    // El bucle infinito venía de notificar cambios de perfil sin cambios.
    var notifications = 0;
    a.auth.addListener(() => notifications++);
    await a.auth.refreshProfile();
    await a.auth.refreshProfile();
    expect(notifications, 0, reason: 'refreshProfile no debe redibujar si nada cambió');

    final code = 'IT-${DateTime.now().millisecondsSinceEpoch % 100000000}';
    final project = await aPhotos.createProject(code: code, name: 'Prueba integración');
    // Ajusta created_by/author al usuario real (FakeDevice usa uno ficticio).
    await a.dev.db.db.update('projects', {'created_by': uid}, where: 'id = ?', whereArgs: [project.id]);
    final folder = await aPhotos.createFolder(project.id, 'Tramo 1');
    final sub = await aPhotos.createFolder(project.id, 'Poste 15', parentId: folder.id);
    await a.dev.db.db.update('folders', {'created_by': uid}, where: 'id IN (?, ?)', whereArgs: [folder.id, sub.id]);
    final photo = await aPhotos.addPhoto(
      project: project,
      folder: folder,
      sourcePath: await makeJpeg(scratch, '1.jpg', 77),
      source: PhotoSource.camara,
      note: 'nota inicial',
    );
    await a.dev.db.db.update('photos', {'author_id': uid}, where: 'id = ?', whereArgs: [photo.id]);

    // A sube.
    await a.syncOk();
    expect(await a.dev.db.pendingCount(), 0);
    final runs = a.sync.completedRuns;

    // B baja proyecto, subcarpeta y cabecera (sin imagen).
    await b.syncOk();
    expect((await b.dev.db.project(project.id))?.code, code);
    expect((await b.dev.db.folder(folder.id))?.name, 'Tramo 1');
    expect((await b.dev.db.folder(sub.id))?.parentId, folder.id);
    final header = (await b.dev.db.photo(photo.id))!;
    expect(header.localPath, isNull);
    expect((await b.dev.db.projectStats())[project.id]!.remoteOnlyCount, 1);

    // B importa el ZIP de A: la foto pasa a estar local, sin duplicar.
    final zip = (await a.dev.exporter.exportProject(project.id)).file;
    final preview = await b.dev.importer.analyze(zip.path);
    final r = await b.dev.importer.commit(preview, project.id);
    expect(r.imported, 1);
    await b.dev.importer.discard(preview);
    expect((await b.dev.db.photo(photo.id))!.isLocal, isTrue);
    expect((await b.dev.db.projectStats())[project.id]!.remoteOnlyCount, 0);
    await b.syncOk();
    expect(await b.dev.db.pendingCount(), 0);

    // A edita la nota; B la recibe y conserva su archivo local.
    await aPhotos.updatePhoto((await a.dev.db.photo(photo.id))!, note: 'nota editada');
    await a.syncOk();
    await b.syncOk();
    final edited = (await b.dev.db.photo(photo.id))!;
    expect(edited.note, 'nota editada');
    expect(edited.isLocal, isTrue);

    // A la envía a la papelera; en B también queda en papelera.
    await aPhotos.moveToTrash([(await a.dev.db.photo(photo.id))!]);
    await a.syncOk();
    await b.syncOk();
    expect((await b.dev.db.photo(photo.id))!.isDeleted, isTrue);

    // A elimina el proyecto; en B el proyecto desaparece y las fotos quedan en papelera.
    await aPhotos.restore((await a.dev.db.photo(photo.id))!);
    await aPhotos.deleteProject((await a.dev.db.project(project.id))!);
    await a.syncOk();
    await b.syncOk();
    final bProject = await b.dev.db.project(project.id);
    expect(bProject == null || bProject.deletedAt != null, isTrue);
    expect((await b.dev.db.trash()).map((p) => p.id), contains(photo.id));

    // Sin cambios nuevos, sincronizar no vuelve a disparar nada solo.
    await Future<void>.delayed(const Duration(seconds: 4));
    expect(a.sync.completedRuns, runs + 3, reason: 'no debe haber sincronizaciones fantasma');

    for (final p in [a, b]) {
      p.sync.dispose();
      await p.client.dispose();
      await p.dev.dispose();
    }
    await scratch.delete(recursive: true);
  }, skip: _enabled ? false : 'Define NC_IT_URL, NC_IT_KEY, NC_IT_EMAIL y NC_IT_PASSWORD',
      timeout: const Timeout(Duration(minutes: 3)));
}
