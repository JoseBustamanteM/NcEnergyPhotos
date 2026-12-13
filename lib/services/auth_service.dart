import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../models/profile.dart';
import 'settings_service.dart';

class AuthException2 implements Exception {
  AuthException2(this.message);
  final String message;
  @override
  String toString() => message;
}

/// Inicio de sesión con usuarios de Supabase Auth.
///
/// - Los usuarios los crea el administrador (registro público desactivado).
/// - La sesión queda guardada cifrada, por lo que se puede seguir trabajando
///   sin conexión después del primer ingreso.
/// - El rol (admin / técnico / visor) viene de la tabla `profiles`.
class AuthService extends ChangeNotifier {
  AuthService(this._client, this._settings) {
    final cached = _settings.cachedProfile;
    if (cached != null && _client.auth.currentSession != null) {
      _profile = Profile.fromJson(jsonDecode(cached) as Map<String, dynamic>);
    }
    _sub = _client.auth.onAuthStateChange.listen((s) {
      if (s.event == AuthChangeEvent.signedOut) {
        _profile = null;
        _settings.setCachedProfile(null);
        notifyListeners();
      }
    });
  }

  /// Solo para pruebas de pantallas.
  @visibleForTesting
  void debugSetProfile(Profile p) {
    _profile = p;
    notifyListeners();
  }

  final SupabaseClient _client;
  final SettingsService _settings;
  late final StreamSubscription<AuthState> _sub;
  Profile? _profile;

  Profile? get profile => _profile;
  bool get isLoggedIn => _profile != null && _client.auth.currentSession != null;
  String? get userId => _profile?.id;

  Future<void> signIn(String email, String password) async {
    try {
      await _client.auth.signInWithPassword(email: email.trim(), password: password);
    } on AuthException catch (e) {
      final msg = e.message.toLowerCase();
      if (msg.contains('invalid login')) {
        throw AuthException2('Correo o contraseña incorrectos.');
      }
      if (msg.contains('email not confirmed')) {
        throw AuthException2('El correo aún no está confirmado.');
      }
      throw AuthException2('No se pudo iniciar sesión: ${e.message}');
    } catch (e) {
      throw AuthException2('Sin conexión con el servidor. El primer ingreso requiere internet.');
    }
    final p = await _fetchProfile();
    if (p == null) {
      await _client.auth.signOut();
      throw AuthException2('Tu usuario no tiene perfil asignado. Contacta al administrador.');
    }
    if (!p.active) {
      await _client.auth.signOut();
      throw AuthException2('Tu usuario está desactivado. Contacta al administrador.');
    }
    await _setProfile(p);
  }

  /// Refresca rol/estado desde el servidor (si hay red). Si el admin
  /// desactivó al usuario, se cierra la sesión.
  Future<void> refreshProfile() async {
    if (_client.auth.currentSession == null) return;
    try {
      final p = await _fetchProfile();
      if (p == null) return;
      if (!p.active) {
        await signOut();
        return;
      }
      await _setProfile(p);
    } catch (_) {
      // sin red: seguimos con el perfil en caché
    }
  }

  Future<Profile?> _fetchProfile() async {
    final uid = _client.auth.currentUser?.id;
    if (uid == null) return null;
    final row = await _client
        .from('profiles')
        .select()
        .eq('id', uid)
        .maybeSingle()
        .timeout(const Duration(seconds: 20));
    return row == null ? null : Profile.fromJson(row);
  }

  Future<void> _setProfile(Profile p) async {
    final json = jsonEncode(p.toJson());
    final changed = _profile == null || jsonEncode(_profile!.toJson()) != json;
    _profile = p;
    if (!changed) return; // evita redibujar (y re-sincronizar) sin motivo
    await _settings.setCachedProfile(json);
    notifyListeners();
  }

  /// Usuarios de la empresa (solo admin), para dar permisos.
  Future<List<Profile>> listProfiles() async {
    final rows = await _client.from('profiles').select().order('full_name').timeout(const Duration(seconds: 20));
    return rows.map(Profile.fromJson).toList();
  }

  /// Da o quita permiso para exportar a Google Drive (solo admin).
  Future<void> setCanDrive(String userId, bool value) async {
    await _client.from('profiles').update({'can_drive': value}).eq('id', userId).timeout(const Duration(seconds: 20));
  }

  Future<void> changePassword(String newPassword) async {
    await _client.auth.updateUser(UserAttributes(password: newPassword));
  }

  Future<void> signOut() async {
    try {
      await _client.auth.signOut();
    } catch (_) {
      // sin red: igual limpiamos localmente
    }
    _profile = null;
    await _settings.setCachedProfile(null);
    notifyListeners();
  }

  @override
  void dispose() {
    _sub.cancel();
    super.dispose();
  }
}
