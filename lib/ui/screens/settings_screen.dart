import 'package:local_auth/local_auth.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../config.dart';
import '../../services/app_services.dart';
import '../../services/auth_service.dart';
import '../../services/drive_service.dart';
import '../../services/settings_service.dart';
import '../../services/sync_service.dart';
import '../../services/update_service.dart';
import '../../utils/format.dart';
import '../theme.dart';
import '../widgets/cloud_widgets.dart';
import '../widgets/common.dart';
import 'activity_screen.dart';
import 'users_screen.dart';

class SettingsScreen extends StatefulWidget {
  const SettingsScreen({super.key});

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  int? _usage;

  @override
  void initState() {
    super.initState();
    context.read<DriveService>().refresh();
    context.read<AppServices>().storage.usageBytes().then((v) {
      if (mounted) setState(() => _usage = v);
    });
  }

  @override
  Widget build(BuildContext context) {
    final settings = context.watch<SettingsService>();
    final auth = context.watch<AuthService>();
    final sync = context.watch<SyncService>();
    final profile = auth.profile!;

    return Scaffold(
      appBar: AppBar(title: const Text('Ajustes')),
      body: ListView(
        children: [
          ListTile(
            leading: const CircleAvatar(child: Icon(Icons.person)),
            title: Text(profile.displayName),
            subtitle: Text('${profile.email}\n${profile.role.label}'),
            isThreeLine: true,
          ),
          const Divider(),
          const _Header('Fotos'),
          ListTile(
            leading: const Icon(Icons.high_quality_outlined),
            title: const Text('Calidad'),
            subtitle: Text('${settings.quality.label} · ${settings.quality.description}'),
            onTap: () async {
              final q = await showDialog<QualityPreset>(
                context: context,
                builder: (c) => SimpleDialog(
                  title: const Text('Calidad de las fotos'),
                  children: [
                    for (final q in QualityPreset.values)
                      ListTile(
                        title: Text(q.label),
                        subtitle: Text(q.description),
                        selected: q == settings.quality,
                        onTap: () => Navigator.pop(c, q),
                      ),
                  ],
                ),
              );
              if (q != null) settings.quality = q;
            },
          ),
          SwitchListTile(
            secondary: const Icon(Icons.branding_watermark_outlined),
            title: const Text('Marca de agua'),
            subtitle: const Text('Proyecto, fecha, usuario y GPS impresos en la foto'),
            value: settings.watermark,
            onChanged: (v) => settings.watermark = v,
          ),
          SwitchListTile(
            secondary: const Icon(Icons.location_on_outlined),
            title: const Text('Guardar ubicación GPS'),
            value: settings.gps,
            onChanged: (v) => settings.gps = v,
          ),
          SwitchListTile(
            secondary: const Icon(Icons.camera_alt_outlined),
            title: const Text('Usar la cámara del sistema'),
            subtitle: const Text('Una foto a la vez. Úsalo solo si la cámara de la app no funciona bien en tu celular.'),
            value: settings.useSystemCamera,
            onChanged: (v) => settings.useSystemCamera = v,
          ),
          if (settings.useSystemCamera)
            SwitchListTile(
              secondary: const Icon(Icons.edit_note),
              title: const Text('Pedir etiquetas/nota tras cada foto'),
              subtitle: const Text('Desactivado = vuelve a abrir la cámara al tiro'),
              value: settings.askDetailsAfterCapture,
              onChanged: (v) => settings.askDetailsAfterCapture = v,
            ),
          const Divider(),
          const _Header('Seguridad'),
          SwitchListTile(
            secondary: const Icon(Icons.fingerprint),
            title: const Text('Bloqueo con huella / Face ID'),
            value: settings.biometricLock,
            onChanged: (v) async {
              if (v) {
                final la = LocalAuthentication();
                final ok = await la.isDeviceSupported() &&
                    await la.authenticate(localizedReason: 'Confirma para activar el bloqueo');
                if (!ok) return;
              }
              settings.biometricLock = v;
            },
          ),
          if (settings.biometricLock)
            ListTile(
              leading: const Icon(Icons.timer_outlined),
              title: const Text('Bloquear después de'),
              trailing: DropdownButton<int>(
                value: settings.autoLockMinutes,
                items: const [
                  DropdownMenuItem(value: 0, child: Text('Inmediato')),
                  DropdownMenuItem(value: 1, child: Text('1 min')),
                  DropdownMenuItem(value: 5, child: Text('5 min')),
                  DropdownMenuItem(value: 15, child: Text('15 min')),
                  DropdownMenuItem(value: 60, child: Text('1 hora')),
                ],
                onChanged: (v) => settings.autoLockMinutes = v ?? 5,
              ),
            ),
          ListTile(
            leading: const Icon(Icons.password),
            title: const Text('Cambiar contraseña'),
            onTap: () async {
              final pass = await promptText(context, title: 'Nueva contraseña', label: 'Mínimo 8 caracteres');
              if (pass == null || !context.mounted) return;
              if (pass.length < 8) {
                showSnack(context, 'Debe tener al menos 8 caracteres', error: true);
                return;
              }
              try {
                await auth.changePassword(pass);
                if (context.mounted) showSnack(context, 'Contraseña actualizada');
              } catch (e) {
                if (context.mounted) showSnack(context, 'Requiere conexión: $e', error: true);
              }
            },
          ),
          const Divider(),
          const _Header('Datos'),
          const Padding(padding: EdgeInsets.fromLTRB(16, 4, 16, 8), child: CloudMeter()),
          SwitchListTile(
            secondary: const Icon(Icons.wifi),
            title: const Text('Subir fotos solo con Wi-Fi'),
            subtitle: const Text('Cuida los datos móviles. Las fotos esperan en el teléfono.'),
            value: settings.cloudWifiOnly,
            onChanged: (v) => settings.cloudWifiOnly = v,
          ),
          ListTile(
            leading: const Icon(Icons.sd_storage_outlined),
            title: const Text('Espacio usado en este teléfono'),
            subtitle: Text(_usage == null ? 'Calculando…' : fmtBytes(_usage!)),
          ),
          ListTile(
            leading: const Icon(Icons.sync),
            title: const Text('Sincronizar ahora'),
            subtitle: Text([
              if (sync.lastSyncAt != null) 'Última: ${fmtDateTime(sync.lastSyncAt!)}',
              '${sync.pending} cambios pendientes',
              if (sync.lastError != null) 'Error: ${sync.lastError}',
            ].join('\n')),
            onTap: sync.syncNow,
          ),
          if (profile.isAdmin || profile.canUseDrive) ...[
            const Divider(),
            const _Header('Google Drive'),
            _DriveTile(isAdmin: profile.isAdmin),
            const Divider(),
          ],
          if (profile.isAdmin) ...[
            ListTile(
              leading: const Icon(Icons.manage_accounts_outlined, color: NcColors.gold),
              title: const Text('Usuarios y permisos'),
              subtitle: const Text('Crear técnicos y visualizadores, permisos y Drive'),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => Navigator.push(context, MaterialPageRoute(builder: (_) => const UsersScreen())),
            ),
            const Divider(),
          ],
          ListTile(
            leading: const Icon(Icons.history),
            title: const Text('Actividad en este equipo'),
            onTap: () => Navigator.push(context, MaterialPageRoute(builder: (_) => const ActivityScreen())),
          ),
          const Divider(),
          const _UpdateTile(),
          const Divider(),
          ListTile(
            leading: const Icon(Icons.logout),
            title: const Text('Cerrar sesión'),
            subtitle: const Text('Las fotos permanecen en el teléfono'),
            onTap: () async {
              if (sync.pending > 0 &&
                  !await confirm(context,
                      title: 'Hay cambios sin sincronizar',
                      message: 'Tienes ${sync.pending} cambios sin subir. Se subirán cuando TÚ vuelvas a ingresar con conexión en este equipo. ¿Cerrar sesión igual?',
                      ok: 'Cerrar sesión')) {
                return;
              }
              await auth.signOut();
              if (context.mounted) Navigator.of(context).popUntil((r) => r.isFirst);
            },
          ),
          const SizedBox(height: 16),
          Center(
              child: Text('${AppConfig.appName} v${context.watch<UpdateService>().currentVersion}',
                  style: Theme.of(context).textTheme.bodySmall)),
          const SizedBox(height: 24),
        ],
      ),
    );
  }
}

/// Estado de Google Drive con botón Conectar/Desconectar (admin).
class _DriveTile extends StatefulWidget {
  const _DriveTile({required this.isAdmin});
  final bool isAdmin;

  @override
  State<_DriveTile> createState() => _DriveTileState();
}

class _DriveTileState extends State<_DriveTile> {
  /// Se abrió Google y esperamos que el admin vuelva a la app.
  bool _waiting = false;
  bool _opening = false;

  late final AppLifecycleListener _life = AppLifecycleListener(onResume: _onResume);

  @override
  void initState() {
    super.initState();
    _life;
  }

  @override
  void dispose() {
    _life.dispose();
    super.dispose();
  }

  Future<void> _onResume() async {
    final drive = context.read<DriveService>();
    await drive.refresh();
    if (!_waiting || !mounted) return;
    // Google puede tardar un momento en avisar al servidor.
    for (var i = 0; i < 3 && !drive.connected; i++) {
      await Future<void>.delayed(const Duration(seconds: 2));
      await drive.refresh();
    }
    if (!mounted) return;
    setState(() => _waiting = false);
    if (drive.connected) {
      await showDialog<void>(
        context: context,
        builder: (c) => AlertDialog(
          icon: const Icon(Icons.check_circle, color: NcColors.ok, size: 48),
          title: const Text('Google Drive conectado'),
          content: Text('Las fotos exportadas se guardarán en ${drive.email}, '
              'dentro de la carpeta «NC Energy Fotos».\n\n'
              'Ahora elige qué técnicos pueden exportar a Drive (en Usuarios y permisos).'),
          actions: [
            TextButton(onPressed: () => Navigator.pop(c), child: const Text('Después')),
            FilledButton(
              onPressed: () {
                Navigator.pop(c);
                Navigator.push(context, MaterialPageRoute(builder: (_) => const UsersScreen()));
              },
              child: const Text('Elegir técnicos'),
            ),
          ],
        ),
      );
    } else {
      showSnack(context, 'La conexión con Google no se completó. Toca «Conectar» para intentarlo otra vez.',
          error: true);
    }
  }

  Future<void> _connect() async {
    final go = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        icon: const Icon(Icons.add_to_drive, color: NcColors.gold, size: 44),
        title: const Text('Conectar Google Drive'),
        content: const Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          _Step(1, 'Se abrirá Google en el navegador.'),
          _Step(2, 'Elige el Gmail donde quieres guardar las fotos.'),
          _Step(3, 'Toca «Continuar» o «Permitir». Si aparece una casilla de Google Drive, márcala.'),
          _Step(4, 'Vuelve a esta app: te avisaremos si quedó conectado.'),
        ]),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancelar')),
          FilledButton.icon(
            onPressed: () => Navigator.pop(c, true),
            icon: const Icon(Icons.open_in_new),
            label: const Text('Ir a Google'),
          ),
        ],
      ),
    );
    if (go != true || !mounted) return;
    setState(() => _opening = true);
    try {
      final url = await context.read<DriveService>().connectUrl();
      final ok = await launchUrl(Uri.parse(url), mode: LaunchMode.externalApplication);
      if (!ok) throw Exception('No se pudo abrir el navegador');
      if (mounted) setState(() => _waiting = true);
    } catch (e) {
      if (mounted) showSnack(context, '$e', error: true);
    } finally {
      if (mounted) setState(() => _opening = false);
    }
  }

  Future<void> _disconnect() async {
    if (!await confirm(context,
        title: 'Desconectar Google Drive',
        message: 'Nadie podrá exportar a Drive hasta que lo vuelvas a conectar. '
            'Las fotos que ya están en el Drive no se borran.',
        ok: 'Desconectar',
        danger: true)) {
      return;
    }
    if (!mounted) return;
    try {
      await context.read<DriveService>().disconnect();
      if (mounted) showSnack(context, 'Google Drive desconectado');
    } catch (e) {
      if (mounted) showSnack(context, '$e', error: true);
    }
  }

  @override
  Widget build(BuildContext context) {
    final drive = context.watch<DriveService>();
    final isAdmin = widget.isAdmin;
    final Widget subtitle;
    if (_opening || _waiting) {
      subtitle = Row(children: [
        const SizedBox(width: 14, height: 14, child: CircularProgressIndicator(strokeWidth: 2)),
        const SizedBox(width: 8),
        Expanded(child: Text(_opening ? 'Abriendo Google…' : 'Esperando que termines en Google…')),
      ]);
    } else if (!drive.loaded) {
      subtitle = const Text('Consultando… (requiere internet)');
    } else if (drive.connected) {
      subtitle = Text('Conectado a ${drive.email}',
          style: const TextStyle(color: NcColors.ok, fontWeight: FontWeight.w600));
    } else if (!drive.configured) {
      subtitle = const Text('Falta terminar la configuración de Google en el servidor');
    } else {
      subtitle = Text(isAdmin ? 'No conectado. Conecta tu Drive una sola vez.' : 'El administrador aún no conecta su Drive');
    }

    return ListTile(
      leading: Icon(drive.connected ? Icons.cloud_done : Icons.add_to_drive,
          color: drive.connected ? NcColors.ok : NcColors.gold),
      title: const Text('Google Drive de la empresa'),
      subtitle: subtitle,
      onTap: drive.connected && drive.rootUrl != null
          ? () => launchUrl(Uri.parse(drive.rootUrl!), mode: LaunchMode.externalApplication)
          : (isAdmin && drive.loaded && drive.configured && !drive.connected && !_opening ? _connect : null),
      trailing: !isAdmin || !drive.loaded || !drive.configured || _opening
          ? null
          : drive.connected
              ? TextButton(onPressed: _disconnect, child: const Text('Desconectar'))
              : FilledButton(onPressed: _connect, child: const Text('Conectar')),
    );
  }
}

class _Step extends StatelessWidget {
  const _Step(this.n, this.text);
  final int n;
  final String text;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.only(bottom: 10),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          CircleAvatar(
            radius: 12,
            backgroundColor: NcColors.gold,
            child: Text('$n', style: const TextStyle(color: NcColors.onGold, fontWeight: FontWeight.w800, fontSize: 13)),
          ),
          const SizedBox(width: 10),
          Expanded(child: Text(text)),
        ]),
      );
}

class _Header extends StatelessWidget {
  const _Header(this.text);
  final String text;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
        child: Text(text,
            style: Theme.of(context).textTheme.labelLarge?.copyWith(color: Theme.of(context).colorScheme.primary)),
      );
}

class _UpdateTile extends StatelessWidget {
  const _UpdateTile();

  @override
  Widget build(BuildContext context) {
    final u = context.watch<UpdateService>();
    if (!u.supported) {
      return ListTile(
        leading: const Icon(Icons.info_outline),
        title: Text('Versión ${u.currentVersion}'),
        subtitle: const Text('En iPhone las actualizaciones llegan por TestFlight / App Store'),
      );
    }
    final subtitle = switch (u.state) {
      UpdateState.checking => 'Buscando…',
      UpdateState.available => 'Disponible la versión ${u.release!.version}: toca para actualizar',
      UpdateState.downloading => 'Descargando ${((u.progress ?? 0) * 100).round()}%…',
      UpdateState.readyToInstall => 'Lista para instalar: toca para instalar',
      UpdateState.installing => 'Instalando… la app se reiniciará sola.',
      UpdateState.error => u.error ?? 'Error',
      UpdateState.idle => 'Estás en la última versión. Toca para buscar de nuevo.',
    };
    return ListTile(
      leading: const Icon(Icons.system_update),
      title: Text('Versión ${u.currentVersion}'),
      subtitle: Text(subtitle),
      trailing: u.state == UpdateState.checking || u.state == UpdateState.downloading || u.state == UpdateState.installing
          ? const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2))
          : null,
      onTap: () {
        if (u.state == UpdateState.available || u.state == UpdateState.readyToInstall) {
          u.downloadAndInstall();
        } else {
          u.check(force: true);
        }
      },
    );
  }
}
