import 'package:local_auth/local_auth.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../config.dart';
import '../services/app_services.dart';
import '../services/auth_service.dart';
import '../services/settings_service.dart';
import 'screens/login_screen.dart';
import 'screens/projects_screen.dart';

const kBrandBlue = Color(0xFF0B3D91);
const kBrandAmber = Color(0xFFF5A300);

ThemeData buildTheme(Brightness b) {
  final scheme = ColorScheme.fromSeed(
    seedColor: kBrandBlue,
    brightness: b,
    secondary: kBrandAmber,
  );
  return ThemeData(
    colorScheme: scheme,
    useMaterial3: true,
    appBarTheme: AppBarTheme(
      backgroundColor: b == Brightness.light ? kBrandBlue : null,
      foregroundColor: b == Brightness.light ? Colors.white : null,
    ),
    floatingActionButtonTheme: const FloatingActionButtonThemeData(
      backgroundColor: kBrandAmber,
      foregroundColor: Colors.black,
    ),
    inputDecorationTheme: const InputDecorationTheme(border: OutlineInputBorder()),
  );
}

class NcEnergyApp extends StatelessWidget {
  const NcEnergyApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: AppConfig.appName,
      debugShowCheckedModeBanner: false,
      theme: buildTheme(Brightness.light),
      darkTheme: buildTheme(Brightness.dark),
      home: const AuthGate(),
    );
  }
}

/// Muestra el login o la app según haya sesión.
class AuthGate extends StatelessWidget {
  const AuthGate({super.key});

  @override
  Widget build(BuildContext context) {
    final auth = context.watch<AuthService>();
    if (!auth.isLoggedIn) return const LoginScreen();
    // La sincronización se inicia UNA vez desde ProjectsScreen.initState
    // (no aquí: build() se ejecuta muchas veces).
    return const LockGate(child: ProjectsScreen());
  }
}

/// Bloqueo con huella / Face ID al abrir la app y al volver de segundo plano.
class LockGate extends StatefulWidget {
  const LockGate({super.key, required this.child});
  final Widget child;

  @override
  State<LockGate> createState() => _LockGateState();
}

class _LockGateState extends State<LockGate> with WidgetsBindingObserver {
  final _auth = LocalAuthentication();
  late bool _locked;
  DateTime? _pausedAt;
  bool _authenticating = false;

  SettingsService get _settings => context.read<SettingsService>();

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _locked = context.read<SettingsService>().biometricLock;
    if (_locked) WidgetsBinding.instance.addPostFrameCallback((_) => _unlock());
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused) {
      // No contar como "salida" el diálogo de huella ni la cámara del sistema.
      if (!_authenticating) _pausedAt = DateTime.now();
    } else if (state == AppLifecycleState.resumed) {
      final services = context.read<AppServices>();
      services.sync.requestSync();
      services.updates.check();
      final paused = _pausedAt;
      _pausedAt = null;
      if (_settings.biometricLock &&
          paused != null &&
          DateTime.now().difference(paused).inMinutes >= _settings.autoLockMinutes) {
        setState(() => _locked = true);
        _unlock();
      }
    }
  }

  Future<void> _unlock() async {
    if (_authenticating) return;
    _authenticating = true;
    try {
      final supported = await _auth.isDeviceSupported();
      if (!supported) {
        setState(() => _locked = false);
        return;
      }
      final ok = await _auth.authenticate(
        localizedReason: 'Desbloquea ${AppConfig.appName}',
        persistAcrossBackgrounding: true,
      );
      if (ok && mounted) setState(() => _locked = false);
    } catch (_) {
      // el usuario puede reintentar con el botón
    } finally {
      _authenticating = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    if (!_locked) return widget.child;
    return Scaffold(
      body: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(Icons.lock_outline, size: 72),
            const SizedBox(height: 16),
            const Text('Aplicación bloqueada', style: TextStyle(fontSize: 20)),
            const SizedBox(height: 24),
            FilledButton.icon(
              onPressed: _unlock,
              icon: const Icon(Icons.fingerprint),
              label: const Text('Desbloquear'),
            ),
            TextButton(
              onPressed: () => context.read<AuthService>().signOut(),
              child: const Text('Cerrar sesión'),
            ),
          ],
        ),
      ),
    );
  }
}

class MissingConfigApp extends StatelessWidget {
  const MissingConfigApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      theme: buildTheme(Brightness.light),
      home: const Scaffold(
        body: SafeArea(
          child: Padding(
            padding: EdgeInsets.all(24),
            child: Center(
              child: Text(
                'Falta la configuración de Supabase.\n\n'
                'Ejecuta la app con:\n'
                'flutter run --dart-define-from-file=env.json\n\n'
                'Revisa README.md para más detalles.',
                textAlign: TextAlign.center,
              ),
            ),
          ),
        ),
      ),
    );
  }
}
