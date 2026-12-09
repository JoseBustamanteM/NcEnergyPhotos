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
  static const appVersion = '1.0.0';

  /// Días que una foto permanece en la papelera antes de borrarse del disco.
  static const trashRetentionDays = 30;

  /// Puerto preferido del servidor Wi-Fi local.
  static const wifiServerPort = 8080;
}
