import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';
import 'package:share_plus/share_plus.dart';

import '../../models/profile.dart';
import '../../services/app_services.dart';
import '../../services/auth_service.dart';
import '../../services/users_service.dart';
import '../../utils/format.dart';
import '../theme.dart';
import '../widgets/common.dart';

/// Qué puede hacer cada rol (texto para el admin).
String roleDescription(UserRole r) => switch (r) {
      UserRole.admin => 'Todo: crea proyectos y usuarios, elimina, archiva y conecta Google Drive.',
      UserRole.tecnico => 'Toma fotos, crea carpetas, edita sus fotos y exporta.',
      UserRole.visor => 'Solo mira proyectos y fotos. No toma ni modifica nada.',
    };

IconData roleIcon(UserRole r) => switch (r) {
      UserRole.admin => Icons.admin_panel_settings_outlined,
      UserRole.tecnico => Icons.engineering_outlined,
      UserRole.visor => Icons.visibility_outlined,
    };

/// Admin: lista de usuarios, crear, editar permisos y eliminar.
class UsersScreen extends StatefulWidget {
  const UsersScreen({super.key});

  @override
  State<UsersScreen> createState() => _UsersScreenState();
}

class _UsersScreenState extends State<UsersScreen> {
  List<ManagedUser>? _users;
  String? _error;

  UsersService get _svc => context.read<AppServices>().users;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final u = await _svc.list();
      if (mounted) {
        setState(() {
          _users = u;
          _error = null;
        });
      }
    } catch (e) {
      if (mounted) setState(() => _error = '$e');
    }
  }

  Future<void> _open([ManagedUser? u]) async {
    final changed = await Navigator.push<bool>(
      context,
      MaterialPageRoute(builder: (_) => UserFormScreen(user: u)),
    );
    if (changed == true) await _load();
  }

  @override
  Widget build(BuildContext context) {
    final users = _users;
    final me = context.watch<AuthService>().profile?.id;
    return Scaffold(
      appBar: AppBar(title: const Text('Usuarios')),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: () => _open(),
        icon: const Icon(Icons.person_add_alt_1),
        label: const Text('Nuevo usuario'),
      ),
      body: users == null
          ? Center(
              child: _error == null
                  ? const CircularProgressIndicator()
                  : Padding(
                      padding: const EdgeInsets.all(24),
                      child: Column(mainAxisSize: MainAxisSize.min, children: [
                        Text(_error!, textAlign: TextAlign.center),
                        const SizedBox(height: 12),
                        FilledButton(onPressed: _load, child: const Text('Reintentar')),
                      ]),
                    ),
            )
          : RefreshIndicator(
              onRefresh: _load,
              child: ListView(padding: const EdgeInsets.only(bottom: 96), children: [
                const Padding(
                  padding: EdgeInsets.fromLTRB(16, 14, 16, 4),
                  child: Text('Todos los usuarios ven todos los proyectos de NC Energy.',
                      style: TextStyle(color: NcColors.muted)),
                ),
                for (final role in UserRole.values) ...[
                  if (users.any((u) => u.role == role)) ...[
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 18, 16, 6),
                      child: Text(
                        switch (role) {
                          UserRole.admin => 'Administradores',
                          UserRole.tecnico => 'Técnicos',
                          UserRole.visor => 'Visualizadores',
                        },
                        style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w800, color: NcColors.gold),
                      ),
                    ),
                    for (final u in users.where((u) => u.role == role))
                      _UserTile(user: u, isMe: u.id == me, onTap: () => _open(u)),
                  ],
                ],
              ]),
            ),
    );
  }
}

class _UserTile extends StatelessWidget {
  const _UserTile({required this.user, required this.isMe, required this.onTap});
  final ManagedUser user;
  final bool isMe;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final u = user;
    final chips = <Widget>[
      if (!u.active) const _Chip('Desactivado', color: NcColors.error),
      if (u.role == UserRole.admin || u.canDrive) const _Chip('Drive', icon: Icons.add_to_drive),
    ];
    return Opacity(
      opacity: u.active ? 1 : 0.55,
      child: ListTile(
        minTileHeight: 68,
        leading: CircleAvatar(
          backgroundColor: NcColors.goldDim,
          child: Text(u.displayName.characters.first.toUpperCase(),
              style: const TextStyle(color: NcColors.goldSoft, fontWeight: FontWeight.w800)),
        ),
        title: Text('${u.displayName}${isMe ? ' (tú)' : ''}', style: const TextStyle(fontWeight: FontWeight.w700)),
        subtitle: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(u.email, maxLines: 1, overflow: TextOverflow.ellipsis),
          Text(u.lastSignInAt == null ? 'Nunca ha ingresado' : 'Último ingreso: ${fmtDateTime(u.lastSignInAt!.toLocal())}',
              style: const TextStyle(fontSize: 12, color: NcColors.muted)),
          if (chips.isNotEmpty) Padding(padding: const EdgeInsets.only(top: 4), child: Wrap(spacing: 6, children: chips)),
        ]),
        trailing: const Icon(Icons.chevron_right),
        onTap: onTap,
      ),
    );
  }
}

class _Chip extends StatelessWidget {
  const _Chip(this.text, {this.icon, this.color = NcColors.goldSoft});
  final String text;
  final IconData? icon;
  final Color color;

  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
        decoration: BoxDecoration(borderRadius: BorderRadius.circular(6), border: Border.all(color: color)),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          if (icon != null) ...[Icon(icon, size: 13, color: color), const SizedBox(width: 4)],
          Text(text, style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: color)),
        ]),
      );
}

/// Crear (user == null) o editar un usuario.
class UserFormScreen extends StatefulWidget {
  const UserFormScreen({super.key, this.user});
  final ManagedUser? user;

  @override
  State<UserFormScreen> createState() => _UserFormScreenState();
}

class _UserFormScreenState extends State<UserFormScreen> {
  late final _name = TextEditingController(text: widget.user?.fullName ?? '');
  late final _email = TextEditingController(text: widget.user?.email ?? '');
  late final _password = TextEditingController(text: widget.user == null ? suggestPassword() : '');
  late UserRole _role = widget.user?.role ?? UserRole.tecnico;
  late bool _drive = widget.user?.canDrive ?? false;
  late bool _active = widget.user?.active ?? true;
  bool _saving = false;

  bool get _isNew => widget.user == null;
  UsersService get _svc => context.read<AppServices>().users;
  bool get _isMe => widget.user?.id == context.read<AuthService>().profile?.id;

  @override
  void dispose() {
    _name.dispose();
    _email.dispose();
    _password.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final auth = context.read<AuthService>();
    final isMe = _isMe;
    final name = _name.text.trim();
    final email = _email.text.trim();
    if (name.isEmpty) return showSnack(context, 'Escribe el nombre', error: true);
    if (_isNew && !RegExp(r'^[^\s@]+@[^\s@]+\.[^\s@]+$').hasMatch(email)) {
      return showSnack(context, 'Escribe un correo válido', error: true);
    }
    if (_isNew && _password.text.length < 8) {
      return showSnack(context, 'La contraseña debe tener al menos 8 caracteres', error: true);
    }
    setState(() => _saving = true);
    try {
      if (_isNew) {
        await _svc.create(
            email: email, fullName: name, password: _password.text, role: _role, canDrive: _role == UserRole.tecnico && _drive);
        if (!mounted) return;
        await _showCredentials(name, email, _password.text);
      } else {
        final u = widget.user!;
        await _svc.update(
          u.id,
          fullName: name != u.fullName ? name : null,
          role: _role != u.role ? _role : null,
          active: _active != u.active ? _active : null,
          canDrive: _role == UserRole.tecnico ? (_drive != u.canDrive ? _drive : null) : (u.canDrive ? false : null),
        );
        if (isMe) await auth.refreshProfile();
      }
      if (mounted) Navigator.pop(context, true);
    } catch (e) {
      if (mounted) showSnack(context, '$e', error: true);
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _showCredentials(String name, String email, String password) {
    final text = 'NC Energy Fotos\nUsuario: $email\nContraseña: $password\n\n'
        'Descarga la app aquí: https://josebustamantem.github.io/NcEnergyPhotos/';
    return showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (c) => AlertDialog(
        icon: const Icon(Icons.check_circle, color: NcColors.ok, size: 44),
        title: Text('$name ya puede entrar'),
        content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          const Text('Entrégale estos datos. La contraseña no se vuelve a mostrar; '
              'podrá cambiarla en Ajustes.'),
          const SizedBox(height: 12),
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(color: NcColors.bg, borderRadius: BorderRadius.circular(10)),
            child: SelectableText('Usuario: $email\nContraseña: $password',
                style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700, height: 1.5)),
          ),
        ]),
        actions: [
          TextButton(
            onPressed: () {
              Clipboard.setData(ClipboardData(text: text));
              showSnack(context, 'Copiado');
            },
            child: const Text('Copiar'),
          ),
          TextButton(
            onPressed: () => SharePlus.instance.share(ShareParams(text: text)),
            child: const Text('Enviar'),
          ),
          FilledButton(onPressed: () => Navigator.pop(c), child: const Text('Listo')),
        ],
      ),
    );
  }

  Future<void> _changePassword() async {
    final pass = await promptText(context,
        title: 'Nueva contraseña para ${widget.user!.displayName}', label: 'Mínimo 8 caracteres', initial: suggestPassword());
    if (pass == null || !mounted) return;
    if (pass.length < 8) return showSnack(context, 'Debe tener al menos 8 caracteres', error: true);
    try {
      await runWithProgress(context, 'Guardando…', () => _svc.setPassword(widget.user!.id, pass));
      if (!mounted) return;
      await _showCredentials(widget.user!.displayName, widget.user!.email, pass);
    } catch (e) {
      if (mounted) showSnack(context, '$e', error: true);
    }
  }

  Future<void> _delete() async {
    final u = widget.user!;
    if (!await confirm(context,
        title: 'Eliminar a ${u.displayName}',
        message: 'Ya no podrá entrar a la app. Sus fotos y proyectos se conservan con su nombre.',
        ok: 'Eliminar',
        danger: true)) {
      return;
    }
    if (!mounted) return;
    try {
      await runWithProgress(context, 'Eliminando…', () => _svc.delete(u.id));
      if (!mounted) return;
      showSnack(context, '${u.displayName} eliminado');
      Navigator.pop(context, true);
    } catch (e) {
      if (mounted) showSnack(context, '$e', error: true);
    }
  }

  @override
  Widget build(BuildContext context) {
    final u = widget.user;
    return Scaffold(
      appBar: AppBar(title: Text(_isNew ? 'Nuevo usuario' : u!.displayName)),
      body: ListView(padding: const EdgeInsets.fromLTRB(16, 16, 16, 120), children: [
        TextField(
          controller: _name,
          textCapitalization: TextCapitalization.words,
          decoration: const InputDecoration(labelText: 'Nombre y apellido', prefixIcon: Icon(Icons.badge_outlined)),
        ),
        const SizedBox(height: 12),
        TextField(
          controller: _email,
          enabled: _isNew,
          keyboardType: TextInputType.emailAddress,
          autocorrect: false,
          decoration: InputDecoration(
            labelText: 'Correo (con este entra a la app)',
            prefixIcon: const Icon(Icons.alternate_email),
            helperText: _isNew ? 'No se envía ningún correo; puede ser uno de la empresa.' : null,
          ),
        ),
        if (_isNew) ...[
          const SizedBox(height: 12),
          TextField(
            controller: _password,
            autocorrect: false,
            decoration: InputDecoration(
              labelText: 'Contraseña inicial',
              prefixIcon: const Icon(Icons.key_outlined),
              helperText: 'Al guardar podrás copiarla o enviarla.',
              suffixIcon: IconButton(
                tooltip: 'Generar otra',
                icon: const Icon(Icons.refresh),
                onPressed: () => setState(() => _password.text = suggestPassword()),
              ),
            ),
          ),
        ],
        const SizedBox(height: 22),
        const Text('¿Qué puede hacer?', style: TextStyle(fontSize: 17, fontWeight: FontWeight.w800)),
        const SizedBox(height: 8),
        for (final r in [UserRole.tecnico, UserRole.visor, UserRole.admin])
          _RoleCard(
            role: r,
            selected: _role == r,
            enabled: !(_isMe && r != UserRole.admin),
            onTap: () => setState(() => _role = r),
          ),
        if (_role == UserRole.tecnico)
          SwitchListTile(
            contentPadding: const EdgeInsets.symmetric(horizontal: 4),
            secondary: const Icon(Icons.add_to_drive),
            title: const Text('Puede exportar a Google Drive'),
            subtitle: const Text('Sube fotos al Drive de la empresa sin iniciar sesión en Google'),
            value: _drive,
            onChanged: (v) => setState(() => _drive = v),
          ),
        if (_role == UserRole.admin)
          const Padding(
            padding: EdgeInsets.fromLTRB(4, 4, 4, 0),
            child: Text('Los administradores siempre pueden exportar a Drive.', style: TextStyle(color: NcColors.muted)),
          ),
        if (!_isNew && !_isMe) ...[
          const Divider(height: 32),
          SwitchListTile(
            contentPadding: const EdgeInsets.symmetric(horizontal: 4),
            secondary: Icon(_active ? Icons.check_circle_outline : Icons.block, color: _active ? NcColors.ok : NcColors.error),
            title: const Text('Cuenta activa'),
            subtitle: Text(_active ? 'Puede entrar a la app' : 'Desactivada: no puede entrar (se puede reactivar)'),
            value: _active,
            onChanged: (v) => setState(() => _active = v),
          ),
        ],
        if (!_isNew) ...[
          const Divider(height: 32),
          ListTile(
            contentPadding: const EdgeInsets.symmetric(horizontal: 4),
            leading: const Icon(Icons.password),
            title: const Text('Cambiar contraseña'),
            subtitle: const Text('Si la olvidó, ponle una nueva'),
            onTap: _changePassword,
          ),
          if (!_isMe)
            ListTile(
              contentPadding: const EdgeInsets.symmetric(horizontal: 4),
              leading: const Icon(Icons.person_remove_outlined, color: NcColors.error),
              title: const Text('Eliminar usuario', style: TextStyle(color: NcColors.error)),
              subtitle: const Text('Ya no podrá entrar. Sus fotos se conservan.'),
              onTap: _delete,
            ),
        ],
      ]),
      bottomNavigationBar: SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
          child: SizedBox(
            height: 56,
            child: FilledButton.icon(
              onPressed: _saving ? null : _save,
              icon: _saving
                  ? const SizedBox(
                      width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2.5, color: NcColors.onGold))
                  : Icon(_isNew ? Icons.person_add_alt_1 : Icons.save_outlined),
              label: Text(_isNew ? 'Crear usuario' : 'Guardar cambios'),
            ),
          ),
        ),
      ),
    );
  }
}

class _RoleCard extends StatelessWidget {
  const _RoleCard({required this.role, required this.selected, required this.enabled, required this.onTap});
  final UserRole role;
  final bool selected;
  final bool enabled;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.only(bottom: 8),
        child: Opacity(
          opacity: enabled ? 1 : 0.45,
          child: Material(
            color: selected ? NcColors.goldDim : NcColors.surface,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(14),
              side: BorderSide(color: selected ? NcColors.gold : NcColors.line, width: selected ? 2 : 1),
            ),
            child: InkWell(
              borderRadius: BorderRadius.circular(14),
              onTap: enabled ? onTap : null,
              child: Padding(
                padding: const EdgeInsets.all(14),
                child: Row(children: [
                  Icon(roleIcon(role), size: 30, color: selected ? NcColors.gold : NcColors.muted),
                  const SizedBox(width: 14),
                  Expanded(
                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Text(role.label, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w800)),
                      const SizedBox(height: 2),
                      Text(roleDescription(role), style: const TextStyle(fontSize: 13, color: NcColors.muted)),
                    ]),
                  ),
                  Icon(selected ? Icons.radio_button_checked : Icons.radio_button_off,
                      color: selected ? NcColors.gold : NcColors.muted),
                ]),
              ),
            ),
          ),
        ),
      );
}
