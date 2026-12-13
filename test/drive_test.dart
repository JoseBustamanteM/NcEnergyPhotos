import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:nc_energy_photos/models/photo.dart';
import 'package:nc_energy_photos/models/profile.dart';
import 'package:nc_energy_photos/services/audit_service.dart';
import 'package:nc_energy_photos/services/auth_service.dart';
import 'package:nc_energy_photos/services/cloud_service.dart';
import 'package:nc_energy_photos/services/data_changes.dart';
import 'package:nc_energy_photos/services/drive_service.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'helpers.dart';

/// Simula la Edge Function + Google Drive.
class FakeDrive implements DriveBackend {
  final items = <String, ({String driveId, String? parent, String name})>{};
  final files = <String, ({String name, List<int> bytes})>{};
  final pendingUploads = <String, ({String key, String name})>{};
  final calls = <String>[];
  int moves = 0;
  var _n = 0;

  @override
  Future<Map<String, dynamic>> call(Map<String, Object?> body) async {
    final action = body['action'] as String;
    calls.add(action);
    final list = ((body['items'] as List?) ?? const []).cast<Map<String, Object?>>();
    switch (action) {
      case 'status':
        return {'configured': true, 'connected': true, 'email': 'admin@gmail.com'};
      case 'folders':
        final ids = <String, String>{};
        for (final it in list) {
          final key = it['key']! as String;
          final parent = it['parent_key'] as String?;
          if (parent != null) expect(items.containsKey(parent), isTrue, reason: 'padre antes que hijo');
          final prev = items[key];
          items[key] = (driveId: prev?.driveId ?? 'd${_n++}', parent: parent, name: it['name']! as String);
          ids[key] = items[key]!.driveId;
        }
        return {'ids': ids};
      case 'upload_urls':
        final out = <String, Object?>{};
        for (final it in list) {
          final key = it['key']! as String;
          final prev = items[key];
          if (prev != null && it['replace'] != true) {
            if (prev.parent != it['parent_key']) {
              moves++;
              items[key] = (driveId: prev.driveId, parent: it['parent_key'] as String?, name: prev.name);
            }
            out[key] = {'exists': true};
          } else {
            final url = 'https://upload/${_n++}';
            pendingUploads[url] = (key: key, name: it['name']! as String);
            out[key] = {'url': url};
          }
        }
        return {'items': out};
      case 'uploaded':
        for (final it in list) {
          items[it['key']! as String] =
              (driveId: it['drive_id']! as String, parent: it['parent_key'] as String?, name: it['name']! as String);
        }
        return {'ok': true};
    }
    throw StateError(action);
  }

  @override
  Future<Map<String, String?>> projectItems(String projectId) async =>
      {for (final e in items.entries) e.key: e.value.parent};

  @override
  Future<String> put(String uploadUrl, List<int> bytes, String mime) async {
    final u = pendingUploads.remove(uploadUrl)!;
    final existing = items[u.key]?.driveId;
    final id = existing ?? 'file${_n++}';
    files[id] = (name: u.name, bytes: bytes);
    return id;
  }
}

void main() {
  late FakeDevice dev;
  late FakeDrive fake;
  late DriveService drive;
  late MemoryCloud store;
  late CloudService cloud;
  late Directory scratch;

  setUp(() async {
    dev = await FakeDevice.create('Juan', userId: 'u1');
    scratch = await Directory.systemTemp.createTemp('ncdrive_');
    fake = FakeDrive();
    store = MemoryCloud();
    final auth = AuthService(SupabaseClient('http://localhost', 'x'), dev.settings)
      ..debugSetProfile(Profile(id: 'u1', email: 'j@x.cl', fullName: 'Juan', role: UserRole.tecnico, canDrive: true));
    final changes = DataChanges();
    cloud = CloudService(
        db: dev.db, storage: dev.storage, store: store, auth: auth, settings: dev.settings, changes: changes,
        canUpload: () async => true);
    drive = DriveService(
      backend: fake,
      db: dev.db,
      storage: dev.storage,
      cloud: cloud,
      auth: auth,
      audit: AuditService(dev.db, 'dev', () => (id: 'u1', name: 'Juan')),
      changes: changes,
    );
  });

  tearDown(() async {
    await dev.dispose();
    await scratch.delete(recursive: true);
  });

  test('exporta carpetas y fotos sueltas; la segunda vez solo sube lo nuevo', () async {
    await drive.refresh();
    expect(drive.available, isTrue, reason: 'técnico con permiso y Drive conectado');

    final project = await dev.photos.createProject(code: 'DR-1', name: 'Subestación');
    final tramo = await dev.photos.createFolder(project.id, 'Tramo 1');
    final poste = await dev.photos.createFolder(project.id, 'Poste 15', parentId: tramo.id);
    final a = await dev.photos.addPhoto(
        project: project, folder: poste, sourcePath: await makeJpeg(scratch, '1.jpg', 1), source: PhotoSource.camara);
    await dev.photos.addPhoto(
        project: project, sourcePath: await makeJpeg(scratch, '2.jpg', 2), source: PhotoSource.camara);

    final r1 = await drive.exportProject(project.id);
    expect(r1.uploaded, 2);
    expect(r1.failed, 0);
    expect(fake.items[DriveService.projectKey(project.id)]!.name, 'DR-1 - Subestación');
    expect(fake.items[DriveService.folderKey(poste.id)]!.parent, DriveService.folderKey(tramo.id));
    expect(fake.items[DriveService.photoKey(a.id)]!.parent, DriveService.folderKey(poste.id));
    final csvId = fake.items[DriveService.csvKey(project.id)]!.driveId;
    expect(utf8.decode(fake.files[csvId]!.bytes), contains('Tramo 1 / Poste 15'));
    expect((await dev.db.projectStats())[project.id]!.unexportedCount, 0);

    // Foto nueva + una movida de carpeta + carpeta renombrada.
    await dev.photos.addPhoto(
        project: project, folder: tramo, sourcePath: await makeJpeg(scratch, '3.jpg', 3), source: PhotoSource.camara);
    await dev.photos.updatePhoto((await dev.db.photo(a.id))!, folder: tramo);
    await dev.photos.renameFolder(tramo, 'Tramo Norte');

    final r2 = await drive.exportProject(project.id);
    expect(r2.already, 1);
    expect(r2.uploaded, 2, reason: '1 nueva + 1 movida');
    expect(fake.moves, 1);
    expect(fake.items[DriveService.folderKey(tramo.id)]!.name, 'Tramo Norte');
    expect(fake.items[DriveService.csvKey(project.id)]!.driveId, csvId, reason: 'el CSV se reemplaza, no se duplica');
    expect(fake.files.length, 3 + 1, reason: '3 fotos + 1 CSV');

    final r3 = await drive.exportProject(project.id);
    expect(r3.uploaded, 0);
    expect(r3.already, 3);
  });

  test('baja primero las fotos que están solo en la nube', () async {
    final project = await dev.photos.createProject(code: 'DR-2', name: 'Nube');
    final ph = await dev.photos.addPhoto(
        project: project, sourcePath: await makeJpeg(scratch, '1.jpg', 4), source: PhotoSource.camara);
    await cloud.run();
    // Simula que en este teléfono la foto está solo en la nube.
    await dev.photos.fileOf(ph).delete();
    await dev.db.db.update('photos', {'local_path': null}, where: 'id = ?', whereArgs: [ph.id]);

    final r = await drive.exportProject(project.id);
    expect(r.uploaded, 1);
    expect((await dev.db.photo(ph.id))!.isLocal, isTrue);
  });

  test('sin permiso no aparece la opción de Drive', () async {
    final auth = AuthService(SupabaseClient('http://localhost', 'x'), dev.settings)
      ..debugSetProfile(Profile(id: 'u2', email: 'v@x.cl', fullName: 'Visor', role: UserRole.tecnico));
    final d = DriveService(
        backend: fake, db: dev.db, storage: dev.storage, cloud: cloud, auth: auth,
        audit: AuditService(dev.db, 'dev', () => (id: 'u2', name: 'V')), changes: DataChanges());
    await d.refresh();
    expect(d.connected, isTrue);
    expect(d.available, isFalse);
  });
}
