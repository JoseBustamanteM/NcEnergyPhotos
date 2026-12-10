import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../data/local_db.dart';
import 'audit_service.dart';
import 'auth_service.dart';
import 'data_changes.dart';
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
  }) =>
      AppServices._(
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
      );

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
    );
  }
}
