import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../data/local_db.dart';
import 'audit_service.dart';
import 'auth_service.dart';
import 'cloud_service.dart';
import 'data_changes.dart';
import 'drive_service.dart';
import 'users_service.dart';
import 'export_service.dart';
import 'import_service.dart';
import 'photo_service.dart';
import 'settings_service.dart';
import 'storage_service.dart';
import 'sync_service.dart';
import 'update_service.dart';
import 'wifi_server_service.dart';

/// Contenedor de todos los servicios de la app (inyección de dependencias simple).
class AppServices {
  AppServices._({
    required this.db,
    required this.settings,
    required this.storage,
    required this.changes,
    required this.auth,
    required this.sync,
    required this.audit,
    required this.photos,
    required this.exporter,
    required this.importer,
    required this.wifi,
    required this.updates,
    required this.cloud,
    required this.drive,
    required this.users,
  });

  /// Solo para pruebas: arma los servicios con piezas ya creadas.
  @visibleForTesting
  factory AppServices.forTest({
    required LocalDb db,
    required SettingsService settings,
    required StorageService storage,
    required DataChanges changes,
    required AuthService auth,
    required SyncService sync,
    required AuditService audit,
    required PhotoService photos,
    required ExportService exporter,
    required ImportService importer,
    CloudService? cloud,
    DriveBackend? driveBackend,
    UsersBackend? usersBackend,
  }) {
    final c = cloud ??
        CloudService(
          db: db,
          storage: storage,
          store: _NoCloud(),
          auth: auth,
          settings: settings,
          changes: changes,
        );
    return AppServices._(
        db: db,
        settings: settings,
        storage: storage,
        changes: changes,
        auth: auth,
        sync: sync,
        audit: audit,
        photos: photos,
        exporter: exporter,
        importer: importer,
        wifi: WifiServerService(db: db, storage: storage, exporter: () => exporter),
        updates: UpdateService(),
        cloud: c,
        drive: DriveService(
          backend: driveBackend ?? _NoDrive(),
          db: db,
          storage: storage,
          cloud: c,
          auth: auth,
          audit: audit,
          changes: changes,
        ),
        users: UsersService(usersBackend ?? _NoUsers()),
      );
  }

  final LocalDb db;
  final SettingsService settings;
  final StorageService storage;
  final DataChanges changes;
  final AuthService auth;
  final SyncService sync;
  final AuditService audit;
  final PhotoService photos;
  final ExportService exporter;
  final ImportService importer;
  final WifiServerService wifi;
  final UpdateService updates;
  final CloudService cloud;
  final DriveService drive;
  final UsersService users;

  static Future<AppServices> create(SupabaseClient client) async {
    final settings = await SettingsService.load();
    final docs = await getApplicationDocumentsDirectory();
    final storage = StorageService(docs);
    final db = await LocalDb.open(p.join(docs.path, 'nc_energy_photos.db'));
    final changes = DataChanges();
    final auth = AuthService(client, settings);
    final sync = SyncService(client, db, auth, changes);

    ({String? id, String name}) user() =>
        (id: auth.profile?.id, name: auth.profile?.displayName ?? 'desconocido');

    final audit = AuditService(db, settings.deviceId, user);
    final photos = PhotoService(
      db: db,
      storage: storage,
      settings: settings,
      audit: audit,
      changes: changes,
      currentUser: user,
      onLocalChange: sync.requestSync,
    );
    final cloud = CloudService(
      db: db,
      storage: storage,
      store: SupabaseCloudStore(client),
      auth: auth,
      settings: settings,
      changes: changes,
      onUploaded: sync.requestSync,
    );
    photos.onPurge = cloud.forget;
    sync.onSynced = () => unawaited(() async {
          await photos.purgeExpired();
          await cloud.run();
        }());
    final drive = DriveService(
      backend: SupabaseDriveBackend(client),
      db: db,
      storage: storage,
      cloud: cloud,
      auth: auth,
      audit: audit,
      changes: changes,
    );
    final exporter = ExportService(
      db: db,
      storage: storage,
      audit: audit,
      changes: changes,
      exportedBy: user,
      deviceId: settings.deviceId,
    );
    final importer = ImportService(
      db: db,
      storage: storage,
      audit: audit,
      changes: changes,
      currentUser: user,
      onLocalChange: sync.requestSync,
    );
    final wifi = WifiServerService(db: db, storage: storage, exporter: () => exporter);

    final updates = UpdateService();
    await updates.loadCurrentVersion();
    unawaited(updates.check());

    // Mantenimiento al iniciar.
    await storage.cleanTemp();
    await photos.purgeExpired();

    return AppServices._(
      db: db,
      settings: settings,
      storage: storage,
      changes: changes,
      auth: auth,
      sync: sync,
      audit: audit,
      photos: photos,
      exporter: exporter,
      importer: importer,
      wifi: wifi,
      updates: updates,
      cloud: cloud,
      drive: drive,
      users: UsersService(SupabaseUsersBackend(client)),
    );
  }
}

/// Nube vacía para pruebas que no la usan.
class _NoCloud implements CloudStore {
  @override
  Future<void> upload(String path, File file) async {}
  @override
  Future<Uint8List> download(String path) async => throw StateError('sin nube');
  @override
  Future<void> remove(List<String> paths) async {}
  @override
  Future<int> usage() async => 0;
}

/// Drive desconectado para pruebas que no lo usan.
class _NoDrive implements DriveBackend {
  @override
  Future<Map<String, dynamic>> call(Map<String, Object?> body) async => {'connected': false};
  @override
  Future<Map<String, String?>> projectItems(String projectId) async => {};
  @override
  Future<String> put(String uploadUrl, List<int> bytes, String mime) async => throw StateError('sin Drive');
}

/// Sin gestión de usuarios para pruebas que no la usan.
class _NoUsers implements UsersBackend {
  @override
  Future<Map<String, dynamic>> call(Map<String, Object?> body) async => throw UsersException('sin servidor');
}
