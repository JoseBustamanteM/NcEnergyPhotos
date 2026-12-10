import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:nc_energy_photos/config.dart';
import 'package:nc_energy_photos/models/photo.dart';
import 'package:nc_energy_photos/models/profile.dart';
import 'package:nc_energy_photos/services/auth_service.dart';
import 'package:nc_energy_photos/services/cloud_service.dart';
import 'package:nc_energy_photos/services/data_changes.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'helpers.dart';

/// Nube en memoria compartida por los "celulares".
class MemoryCloud implements CloudStore {
  final files = <String, Uint8List>{};
  int? fakeUsage;
  bool offline = false;
  int uploads = 0;

  void _check() {
    if (offline) throw const SocketException('sin red');
  }

  @override
  Future<void> upload(String path, File file) async {
    _check();
    if ((fakeUsage ?? 0) >= 970000000) throw const CloudFullException();
    uploads++;
    files.putIfAbsent(path, () => file.readAsBytesSync());
  }

  @override
  Future<Uint8List> download(String path) async {
    _check();
    final f = files[path];
    if (f == null) throw StateError('no existe $path');
    return f;
  }

  @override
  Future<void> remove(List<String> paths) async {
    _check();
    paths.forEach(files.remove);
  }

  @override
  Future<int> usage() async {
    _check();
    return fakeUsage ?? files.values.fold<int>(0, (s, f) => s + f.length);
  }
}

class Phone {
  Phone(this.dev, this.cloud);
  final FakeDevice dev;
  final CloudService cloud;

  static Future<Phone> create(String name, MemoryCloud store, {UserRole role = UserRole.tecnico}) async {
    final dev = await FakeDevice.create(name, userId: 'id-$name');
    final auth = AuthService(SupabaseClient('http://localhost', 'x'), dev.settings)
      ..debugSetProfile(Profile(id: 'id-$name', email: '$name@x.cl', fullName: name, role: role));
    final cloud = CloudService(
      db: dev.db,
      storage: dev.storage,
      store: store,
      auth: auth,
      settings: dev.settings,
      changes: DataChanges(),
      canUpload: () async => true,
    );
    dev.photos.onPurge = cloud.forget;
    return Phone(dev, cloud);
  }

  /// Simula la sincronización de metadatos: copia la cabecera de [from] a este equipo.
  Future<void> receive(Phone from, String photoId) async {
    final row = (await from.dev.db.photo(photoId))!;
    await dev.db.mergeRemotePhoto(Photo.fromRemote({...row.toRemote(), 'in_cloud': row.inCloud,
      'updated_at': row.updatedAt.toIso8601String()}));
  }
}

void main() {
  late MemoryCloud store;
  late Phone a;
  late Phone b;
  late Directory scratch;

  setUp(() async {
    store = MemoryCloud();
    a = await Phone.create('Juan', store);
    b = await Phone.create('Ana', store);
    scratch = await Directory.systemTemp.createTemp('nccloud_');
  });

  tearDown(() async {
    await a.dev.dispose();
    await b.dev.dispose();
    await scratch.delete(recursive: true);
  });

  test('sube la foto y su miniatura; otro celular la ve y la descarga', () async {
    final project = await a.dev.photos.createProject(code: 'NB-1', name: 'Nube');
    await b.dev.db.upsertProject(project);
    final ph = await a.dev.photos.addPhoto(
        project: project, sourcePath: await makeJpeg(scratch, '1.jpg', 3, w: 1600, h: 1200), source: PhotoSource.camara);

    expect((await a.dev.db.projectStats())[project.id]!.toUploadCount, 1);
    await a.cloud.run();
    expect(store.files.keys, containsAll(['${project.id}/${ph.id}.jpg', '${project.id}/${ph.id}.thumb.jpg']));
    final up = (await a.dev.db.photo(ph.id))!;
    expect(up.inCloud, isTrue);
    expect(up.dirty, isTrue, reason: 'debe avisar al servidor que está en la nube');
    expect(up.toRemote()['in_cloud'], isTrue);
    expect(a.cloud.toUpload, 0);
    expect(a.cloud.usedBytes, greaterThan(0));

    // Segunda pasada: no vuelve a subir.
    final before = store.uploads;
    await a.cloud.run();
    expect(store.uploads, before);

    // B recibe la cabecera: aparece en la grilla como "solo en la nube".
    await b.receive(a, ph.id);
    var stats = (await b.dev.db.projectStats())[project.id]!;
    expect(stats.cloudOnlyCount, 1);
    expect(stats.remoteOnlyCount, 0);
    expect(await b.dev.db.photos(project.id, onlyRoot: true), isEmpty);
    expect(await b.dev.db.photos(project.id, onlyRoot: true, withCloud: true), hasLength(1));

    await b.cloud.run(); // baja la miniatura
    final withThumb = (await b.dev.db.photo(ph.id))!;
    expect(withThumb.thumbPath, isNotNull);
    expect(b.dev.storage.file(withThumb.thumbPath!).existsSync(), isTrue);
    expect(withThumb.dirty, isFalse, reason: 'la miniatura es solo local');

    // Abrir la foto la descarga completa y verificada.
    final full = await b.cloud.downloadFull(withThumb);
    expect(full.isLocal, isTrue);
    expect(b.dev.photos.fileOf(full).readAsBytesSync(), a.dev.photos.fileOf(ph).readAsBytesSync());
    stats = (await b.dev.db.projectStats())[project.id]!;
    expect(stats.localCount, 1);
    expect(stats.cloudOnlyCount, 0);

    // Una nueva cabecera desde el servidor no borra la ruta local ni la miniatura.
    await b.receive(a, ph.id);
    final merged = (await b.dev.db.photo(ph.id))!;
    expect(merged.localPath, full.localPath);
    expect(merged.thumbPath, withThumb.thumbPath);
  });

  test('borrar definitivamente elimina del teléfono y de la nube (con cola si no hay red)', () async {
    final project = await a.dev.photos.createProject(code: 'NB-2', name: 'Borrar');
    final ph = await a.dev.photos.addPhoto(
        project: project, sourcePath: await makeJpeg(scratch, '1.jpg', 5), source: PhotoSource.camara);
    await a.cloud.run();
    expect(store.files, hasLength(2));

    await a.dev.photos.moveToTrash([(await a.dev.db.photo(ph.id))!]);
    // Simula que el borrado ya se sincronizó.
    final trashed = (await a.dev.db.photo(ph.id))!;
    await a.dev.db.markClean('photos', ph.id, trashed.updatedAt.toUtc().toIso8601String());
    expect(store.files, hasLength(2), reason: 'en la papelera todavía se puede restaurar');
    expect(await a.dev.db.trash(), hasLength(1));

    store.offline = true;
    await a.dev.photos.purge((await a.dev.db.photo(ph.id))!);
    expect(a.dev.photos.fileOf(trashed).existsSync(), isFalse);
    expect(store.files, hasLength(2));
    expect(await a.cloud.pendingDeletes(), 1);
    expect(await a.dev.db.trash(), isEmpty);

    store.offline = false;
    await a.cloud.run();
    expect(store.files, isEmpty);
    expect(await a.cloud.pendingDeletes(), 0);
  });

  test('no borra de la nube si el borrado aún no llega al servidor, ni si la restauraron', () async {
    final project = await a.dev.photos.createProject(code: 'NB-3', name: 'Cola');
    final ph = await a.dev.photos.addPhoto(
        project: project, sourcePath: await makeJpeg(scratch, '1.jpg', 6), source: PhotoSource.camara);
    await a.cloud.run();
    await a.dev.photos.moveToTrash([(await a.dev.db.photo(ph.id))!]);
    await a.dev.photos.purge((await a.dev.db.photo(ph.id))!); // aún "dirty"
    expect(store.files, hasLength(2));
    expect(await a.cloud.pendingDeletes(), 1);

    // Otro equipo la restauró antes: la cola se descarta sin borrar.
    final row = (await a.dev.db.photo(ph.id))!;
    await a.dev.db.upsertPhoto(row.copyWith(clearDeleted: true, dirty: false));
    await a.cloud.processDeleteQueue();
    expect(store.files, hasLength(2));
    expect(await a.cloud.pendingDeletes(), 0);
  });

  test('pasados los días de retención se borra solo, también la copia de la nube', () async {
    final project = await a.dev.photos.createProject(code: 'NB-4', name: 'Vence');
    final ph = await a.dev.photos.addPhoto(
        project: project, sourcePath: await makeJpeg(scratch, '1.jpg', 7), source: PhotoSource.camara);
    await a.cloud.run();
    await b.dev.db.upsertProject(project);
    await b.receive(a, ph.id);
    await b.cloud.run();

    await a.dev.photos.deleteProject(project);
    final old = DateTime.now().toUtc().subtract(const Duration(days: AppConfig.trashRetentionDays + 1));
    await a.dev.db.db.update('photos', {'deleted_at': old.toIso8601String(), 'dirty': 0}, where: 'id = ?', whereArgs: [ph.id]);
    expect(AppConfig.trashRetentionDays, 20);

    // B (que solo tiene la miniatura) también la ve en su papelera.
    await b.dev.db.db.update('photos', {'deleted_at': old.toIso8601String()}, where: 'id = ?', whereArgs: [ph.id]);
    expect(await b.dev.db.trash(), hasLength(1));

    expect(await a.dev.photos.purgeExpired(), 1);
    expect(store.files, isEmpty);
    expect(await a.dev.db.trash(), isEmpty);

    expect(await b.dev.photos.purgeExpired(), 1); // ya no existe allá: no falla
    expect(await b.dev.db.trash(), isEmpty);
    final bRow = (await b.dev.db.photo(ph.id))!;
    expect(bRow.thumbPath, isNull);
  });

  test('medidor: avisa al 80 % y deja de subir al 97 % (las fotos quedan en el teléfono)', () async {
    final project = await a.dev.photos.createProject(code: 'NB-5', name: 'Lleno');
    await a.dev.photos.addPhoto(
        project: project, sourcePath: await makeJpeg(scratch, '1.jpg', 8), source: PhotoSource.camara);

    store.fakeUsage = 850000000;
    await a.cloud.refreshUsage();
    expect(a.cloud.isWarning, isTrue);
    expect(a.cloud.isFull, isFalse);

    store.fakeUsage = 975000000;
    await a.cloud.run();
    expect(a.cloud.isFull, isTrue);
    expect(store.files, isEmpty);
    expect(a.cloud.toUpload, 1);
    expect((await a.dev.db.photos(project.id)), hasLength(1));

    // Se libera espacio: sube lo pendiente.
    store.fakeUsage = null;
    await a.cloud.run();
    expect(store.files, hasLength(2));
    expect(a.cloud.toUpload, 0);
  });

  test('un visor no sube fotos', () async {
    final v = await Phone.create('Visor', store, role: UserRole.visor);
    final project = await v.dev.photos.createProject(code: 'NB-6', name: 'Visor');
    await v.dev.photos.addPhoto(
        project: project, sourcePath: await makeJpeg(scratch, '1.jpg', 9), source: PhotoSource.camara);
    await v.cloud.run();
    expect(store.files, isEmpty);
    await v.dev.dispose();
  });
}
