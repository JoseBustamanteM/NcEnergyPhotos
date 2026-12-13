import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../models/profile.dart';
import '../../services/auth_service.dart';
import '../theme.dart';
import '../widgets/common.dart';

/// Admin: quién puede exportar al Google Drive de la empresa.
class DriveUsersScreen extends StatefulWidget {
  const DriveUsersScreen({super.key});

  @override
  State<DriveUsersScreen> createState() => _DriveUsersScreenState();
}

class _DriveUsersScreenState extends State<DriveUsersScreen> {
  List<Profile>? _users;
  String? _error;
  final Set<String> _saving = {};

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final users = await context.read<AuthService>().listProfiles();
      if (mounted) setState(() => _users = users);
    } catch (e) {
      if (mounted) setState(() => _error = 'Se necesita internet para ver los usuarios.');
    }
  }

  Future<void> _toggle(Profile u, bool v) async {
    setState(() => _saving.add(u.id));
    try {
      await context.read<AuthService>().setCanDrive(u.id, v);
      await _load();
    } catch (e) {
      if (mounted) showSnack(context, 'No se pudo guardar: $e', error: true);
    } finally {
      if (mounted) setState(() => _saving.remove(u.id));
    }
  }

  @override
  Widget build(BuildContext context) {
    final users = _users;
    return Scaffold(
      appBar: AppBar(title: const Text('Exportar a Google Drive')),
      body: users == null
          ? Center(child: _error == null ? const CircularProgressIndicator() : Text(_error!))
          : ListView(children: [
              const Padding(
                padding: EdgeInsets.fromLTRB(16, 16, 16, 8),
                child: Text(
                  'Las personas activadas pueden subir fotos a tu Drive sin iniciar sesión en Google. '
                  'Solo ven la opción "Exportar → Google Drive"; no pueden ver ni borrar nada de tu Drive.',
                  style: TextStyle(color: NcColors.muted),
                ),
              ),
              for (final u in users)
                SwitchListTile(
                  secondary: CircleAvatar(child: Text(u.displayName.characters.first.toUpperCase())),
                  title: Text(u.displayName),
                  subtitle: Text(u.isAdmin
                      ? 'Administrador (siempre puede)'
                      : '${u.role.label}${u.active ? '' : ' · inactivo'}'),
                  value: u.isAdmin || u.canDrive,
                  onChanged: u.isAdmin || _saving.contains(u.id) ? null : (v) => _toggle(u, v),
                ),
            ]),
    );
  }
}
