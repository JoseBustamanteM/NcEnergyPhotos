import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:supabase_flutter/supabase_flutter.dart';

import '../models/profile.dart';

/// Usuario visto por el administrador.
class ManagedUser {
  ManagedUser({
    required this.id,
    required this.email,
    required this.fullName,
    required this.role,
    required this.active,
    required this.canDrive,
    this.lastSignInAt,
  });

  final String id;
  final String email;
  final String fullName;
  final UserRole role;
  final bool active;
  final bool canDrive;
  final DateTime? lastSignInAt;

  String get displayName => fullName.isNotEmpty ? fullName : email.split('@').first;

  factory ManagedUser.fromJson(Map<String, dynamic> m) => ManagedUser(
        id: m['id'] as String,
        email: (m['email'] as String?) ?? '',
        fullName: (m['full_name'] as String?) ?? '',
        role: UserRole.parse(m['role'] as String?),
        active: (m['active'] as bool?) ?? true,
        canDrive: (m['can_drive'] as bool?) ?? false,
        lastSignInAt: m['last_sign_in_at'] == null ? null : DateTime.tryParse(m['last_sign_in_at'] as String),
      );
}

class UsersException implements Exception {
  UsersException(this.message);
  final String message;
  @override
  String toString() => message;
}

/// Llamadas a la Edge Function "users" (solo administrador).
abstract class UsersBackend {
  Future<Map<String, dynamic>> call(Map<String, Object?> body);
}

class SupabaseUsersBackend implements UsersBackend {
  SupabaseUsersBackend(this._client);
  final SupabaseClient _client;

  @override
  Future<Map<String, dynamic>> call(Map<String, Object?> body) async {
    try {
      final r = await _client.functions.invoke('users', body: body).timeout(const Duration(seconds: 40));
      final d = r.data;
      return d is Map ? d.cast<String, dynamic>() : jsonDecode(d as String) as Map<String, dynamic>;
    } on FunctionException catch (e) {
      final d = e.details;
      final msg = d is Map ? d['error'] : (d is String ? d : null);
      throw UsersException(msg?.toString() ?? 'Error del servidor (${e.status})');
    } on TimeoutException {
      throw UsersException('El servidor no respondió. Revisa la conexión.');
    } on SocketException {
      throw UsersException('Sin conexión a internet');
    }
  }
}

class UsersService {
  UsersService(this.backend);
  final UsersBackend backend;

  Future<List<ManagedUser>> list() async {
    final r = await backend.call({'action': 'list'});
    return (r['users'] as List).map((e) => ManagedUser.fromJson((e as Map).cast<String, dynamic>())).toList();
  }

  Future<void> create({
    required String email,
    required String fullName,
    required String password,
    required UserRole role,
    bool canDrive = false,
  }) =>
      backend.call({
        'action': 'create',
        'email': email.trim(),
        'full_name': fullName.trim(),
        'password': password,
        'role': role.name,
        'can_drive': canDrive,
      });

  Future<void> update(String id, {String? fullName, UserRole? role, bool? active, bool? canDrive}) => backend.call({
        'action': 'update',
        'id': id,
        'full_name': ?fullName,
        'role': ?role?.name,
        'active': ?active,
        'can_drive': ?canDrive,
      });

  Future<void> setPassword(String id, String password) =>
      backend.call({'action': 'set_password', 'id': id, 'password': password});

  /// Devuelve true si se borró por completo; false si se bloqueó y ocultó
  /// (porque tiene fotos o actividad que conservan su nombre).
  Future<bool> delete(String id) async {
    final r = await backend.call({'action': 'delete', 'id': id});
    return r['mode'] == 'deleted';
  }
}

/// Contraseña inicial fácil de dictar (sin letras confundibles).
String suggestPassword() {
  const letters = 'abcdefghjkmnpqrstuvwxyz';
  const digits = '23456789';
  final r = Random.secure();
  final word = List.generate(5, (_) => letters[r.nextInt(letters.length)]).join();
  final num = List.generate(4, (_) => digits[r.nextInt(digits.length)]).join();
  return '${word[0].toUpperCase()}${word.substring(1)}-$num';
}
