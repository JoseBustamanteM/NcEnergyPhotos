import 'package:uuid/uuid.dart';

import '../data/local_db.dart';

/// Registro de auditoría: quién hizo qué y cuándo. Se guarda local y se
/// sube a Supabase en la siguiente sincronización.
class AuditService {
  AuditService(this._db, this._deviceId, this._user);

  final LocalDb _db;
  final String _deviceId;
  final ({String? id, String name}) Function() _user;

  Future<void> log(
    String action, {
    required String entity,
    String? entityId,
    String? projectId,
    String details = '',
  }) async {
    final u = _user();
    await _db.insertAudit({
      'id': const Uuid().v4(),
      'user_id': u.id,
      'user_name': u.name,
      'action': action,
      'entity': entity,
      'entity_id': entityId,
      'project_id': projectId,
      'details': details,
      'device_id': _deviceId,
      'created_at': DateTime.now().toUtc().toIso8601String(),
      'dirty': 1,
    });
  }
}
