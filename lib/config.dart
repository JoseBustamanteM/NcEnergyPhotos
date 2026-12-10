/// Configuración inyectada en tiempo de compilación.
///
/// Uso:
///   flutter run --dart-define-from-file=env.json
///
/// Donde env.json (NO se sube a git) contiene:
///   {"SUPABASE_URL": "https://xxxx.supabase.co", "SUPABASE_KEY": "sb_publishable_..."}
class AppConfig {
  static const supabaseUrl = String.fromEnvironment('SUPABASE_URL');
  static const supabaseKey = String.fromEnvironment('SUPABASE_KEY');

  static bool get isConfigured =>
      supabaseUrl.isNotEmpty && supabaseKey.isNotEmpty;

  static const appName = 'NC Energy Fotos';

  /// Versión mostrada si no se puede leer la del paquete (la real viene de
  /// pubspec.yaml vía package_info_plus).
  static const appVersion = '1.4.0';

  /// Repositorio de GitHub donde se publican las versiones (Releases).
  static const githubRepo = String.fromEnvironment(
    'GITHUB_REPO',
    defaultValue: 'JoseBustamanteM/NcEnergyPhotos',
  );

  /// Nombre fijo del APK en cada Release (permite el link "latest/download").
  static const apkAssetName = 'NcEnergyFotos.apk';

  /// Página de descarga (GitHub Pages).
  static const downloadPage = 'https://josebustamantem.github.io/NcEnergyPhotos/';

  /// Días que una foto (o un proyecto eliminado) permanece en la papelera
  /// antes de borrarse del teléfono y de la nube.
  static const trashRetentionDays = 20;

  /// Puerto preferido del servidor Wi-Fi local.
  static const wifiServerPort = 8080;
}
