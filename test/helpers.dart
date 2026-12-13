import 'dart:io';
import 'dart:typed_data';

import 'package:image/image.dart' as img;
import 'package:nc_energy_photos/data/local_db.dart';
import 'package:nc_energy_photos/services/audit_service.dart';
import 'package:nc_energy_photos/services/cloud_service.dart';
import 'package:nc_energy_photos/services/data_changes.dart';
import 'package:nc_energy_photos/services/export_service.dart';
import 'package:nc_energy_photos/services/import_service.dart';
import 'package:nc_energy_photos/services/photo_service.dart';
import 'package:nc_energy_photos/services/settings_service.dart';
import 'package:nc_energy_photos/services/storage_service.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

/// Simula un celular completo (base de datos + carpeta de fotos propias).
class FakeDevice {
  FakeDevice._(this.root, this.db, this.storage, this.photos, this.exporter, this.importer, this.settings);

  final Directory root;
  final LocalDb db;
  final StorageService storage;
  final PhotoService photos;
  final ExportService exporter;
  final ImportService importer;
  final SettingsService settings;

  static Future<FakeDevice> create(String userName, {String userId = 'u1'}) async {
    sqfliteFfiInit();
    SharedPreferences.setMockInitialValues({'gps': false});
    final settings = await SettingsService.load();
    final root = await Directory.systemTemp.createTemp('ncdev_');
    final db = await LocalDb.open(p.join(root.path, 'db.sqlite'), factory: databaseFactoryFfi);
    final storage = StorageService(root);
    final changes = DataChanges();
    ({String? id, String name}) user() => (id: userId, name: userName);
    final audit = AuditService(db, 'device-$userName', user);
    final photos = PhotoService(
        db: db, storage: storage, settings: settings, audit: audit, changes: changes, currentUser: user);
    final exporter = ExportService(
        db: db, storage: storage, audit: audit, changes: changes, exportedBy: user, deviceId: 'device-$userName');
    final importer = ImportService(db: db, storage: storage, audit: audit, changes: changes, currentUser: user);
    return FakeDevice._(root, db, storage, photos, exporter, importer, settings);
  }

  Future<void> dispose() async {
    await db.close();
    await root.delete(recursive: true);
  }
}

/// Crea un JPG de prueba (color distinto => SHA distinto).
Future<String> makeJpeg(Directory dir, String name, int seed, {int w = 640, int h = 480}) async {
  final image = img.Image(width: w, height: h);
  img.fill(image, color: img.ColorRgb8(seed * 37 % 255, seed * 91 % 255, seed * 53 % 255));
  img.drawString(image, 'foto $seed', font: img.arial24, x: 10, y: 10);
  final path = p.join(dir.path, name);
  await File(path).writeAsBytes(img.encodeJpg(image, quality: 90));
  return path;
}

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

