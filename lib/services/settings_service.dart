import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:uuid/uuid.dart';

enum QualityPreset {
  alta('Alta', 'Hasta 3000 px · ~1,5–3 MB', 3000, 90),
  normal('Normal (recomendada)', 'Hasta 2048 px · ~0,6–1,2 MB', 2048, 85),
  economica('Económica', 'Hasta 1280 px · ~0,2–0,4 MB', 1280, 75);

  const QualityPreset(this.label, this.description, this.maxDimension, this.quality);
  final String label;
  final String description;
  final int maxDimension;
  final int quality;
}

class SettingsService extends ChangeNotifier {
  SettingsService(this._prefs);
  final SharedPreferences _prefs;

  static Future<SettingsService> load() async =>
      SettingsService(await SharedPreferences.getInstance());

  /// Identificador anónimo de este dispositivo (para saber de qué equipo vino cada foto).
  String get deviceId {
    var id = _prefs.getString('device_id');
    if (id == null) {
      id = const Uuid().v4();
      _prefs.setString('device_id', id);
    }
    return id;
  }

  QualityPreset get quality => QualityPreset.values.firstWhere(
      (q) => q.name == _prefs.getString('quality'),
      orElse: () => QualityPreset.normal);
  set quality(QualityPreset v) => _set(() => _prefs.setString('quality', v.name));

  bool get watermark => _prefs.getBool('watermark') ?? true;
  set watermark(bool v) => _set(() => _prefs.setBool('watermark', v));

  bool get gps => _prefs.getBool('gps') ?? true;
  set gps(bool v) => _set(() => _prefs.setBool('gps', v));

  /// Usar la app de cámara del sistema (una foto a la vez) en vez de la
  /// cámara integrada con ráfaga. Alternativa por si algún celular falla.
  bool get useSystemCamera => _prefs.getBool('system_camera') ?? false;
  set useSystemCamera(bool v) => _set(() => _prefs.setBool('system_camera', v));

  /// Solo con la cámara del sistema: pedir etiquetas/nota tras cada foto.
  bool get askDetailsAfterCapture => _prefs.getBool('ask_details') ?? true;
  set askDetailsAfterCapture(bool v) => _set(() => _prefs.setBool('ask_details', v));

  /// Subir fotos a la nube solo con Wi-Fi (para cuidar los datos móviles).
  bool get cloudWifiOnly => _prefs.getBool('cloud_wifi_only') ?? false;
  set cloudWifiOnly(bool v) => _set(() => _prefs.setBool('cloud_wifi_only', v));

  bool get biometricLock => _prefs.getBool('biometric') ?? false;
  set biometricLock(bool v) => _set(() => _prefs.setBool('biometric', v));

  /// Minutos en segundo plano antes de pedir huella/Face ID de nuevo.
  int get autoLockMinutes => _prefs.getInt('autolock_min') ?? 5;
  set autoLockMinutes(int v) => _set(() => _prefs.setInt('autolock_min', v));

  bool get showArchived => _prefs.getBool('show_archived') ?? false;
  set showArchived(bool v) => _set(() => _prefs.setBool('show_archived', v));

  /// Perfil del usuario guardado para poder trabajar sin conexión.
  String? get cachedProfile => _prefs.getString('cached_profile');
  Future<void> setCachedProfile(String? json) async {
    if (json == null) {
      await _prefs.remove('cached_profile');
    } else {
      await _prefs.setString('cached_profile', json);
    }
  }

  /// Proyecto/subcarpeta abiertos al lanzar la cámara. Si Android cierra la
  /// app mientras la cámara está abierta (poca memoria), al volver se usa
  /// esto para no perder la foto.
  ({String projectId, String? folderId})? get pendingCapture {
    final p = _prefs.getString('pending_capture_project');
    if (p == null) return null;
    return (projectId: p, folderId: _prefs.getString('pending_capture_folder'));
  }

  Future<void> setPendingCapture(String? projectId, String? folderId) async {
    if (projectId == null) {
      await _prefs.remove('pending_capture_project');
      await _prefs.remove('pending_capture_folder');
      return;
    }
    await _prefs.setString('pending_capture_project', projectId);
    if (folderId == null) {
      await _prefs.remove('pending_capture_folder');
    } else {
      await _prefs.setString('pending_capture_folder', folderId);
    }
  }

  /// Último lugar donde se tomaron fotos (para "Seguir donde quedaste").
  ({String projectId, String? folderId})? get lastPlace {
    final p = _prefs.getString('last_place_project');
    if (p == null) return null;
    return (projectId: p, folderId: _prefs.getString('last_place_folder'));
  }

  Future<void> setLastPlace(String projectId, String? folderId) async {
    await _prefs.setString('last_place_project', projectId);
    if (folderId == null) {
      await _prefs.remove('last_place_folder');
    } else {
      await _prefs.setString('last_place_folder', folderId);
    }
    notifyListeners();
  }

  void _set(Future<bool> Function() f) {
    f();
    notifyListeners();
  }
}
