enum UserRole {
  admin('Administrador'),
  tecnico('Técnico'),
  visor('Visualizador');

  const UserRole(this.label);
  final String label;

  static UserRole parse(String? v) =>
      UserRole.values.firstWhere((e) => e.name == v, orElse: () => UserRole.visor);
}

class Profile {
  Profile({
    required this.id,
    required this.email,
    required this.fullName,
    required this.role,
    this.active = true,
    this.canDrive = false,
  });

  final String id;
  final String email;
  final String fullName;
  final UserRole role;
  final bool active;

  /// El admin le dio permiso para exportar al Google Drive de la empresa.
  final bool canDrive;

  /// Puede exportar a Google Drive (el admin siempre).
  bool get canUseDrive => active && (isAdmin || canDrive);

  bool get isAdmin => role == UserRole.admin;

  /// Puede tomar/importar fotos y crear subcarpetas.
  bool get canCapture => active && (role == UserRole.admin || role == UserRole.tecnico);

  /// Puede crear/editar proyectos.
  bool get canManageProjects => active && role == UserRole.admin;

  /// Técnicos solo pueden editar/borrar sus propias fotos; admin todas.
  bool canEditPhotoBy(String? authorId) => active && (isAdmin || (canCapture && authorId == id));

  String get displayName => fullName.isNotEmpty ? fullName : email.split('@').first;

  Map<String, dynamic> toJson() => {
        'id': id,
        'email': email,
        'full_name': fullName,
        'role': role.name,
        'active': active,
        'can_drive': canDrive,
      };

  factory Profile.fromJson(Map<String, dynamic> m) => Profile(
        id: m['id'] as String,
        email: (m['email'] as String?) ?? '',
        fullName: (m['full_name'] as String?) ?? '',
        role: UserRole.parse(m['role'] as String?),
        active: (m['active'] as bool?) ?? true,
        canDrive: (m['can_drive'] as bool?) ?? false,
      );
}
