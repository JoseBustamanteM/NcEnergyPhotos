enum ProjectStatus {
  activo('Activo'),
  terminado('Terminado'),
  archivado('Archivado');

  const ProjectStatus(this.label);
  final String label;

  static ProjectStatus parse(String? v) => ProjectStatus.values
      .firstWhere((e) => e.name == v, orElse: () => ProjectStatus.activo);
}

class Project {
  Project({
    required this.id,
    required this.code,
    required this.name,
    this.description = '',
    this.client = '',
    this.location = '',
    this.status = ProjectStatus.activo,
    this.createdBy,
    required this.createdAt,
    required this.updatedAt,
    this.deletedAt,
    this.dirty = false,
    this.lastExportedAt,
  });

  final String id;
  final String code;
  final String name;
  final String description;
  final String client;
  final String location;
  final ProjectStatus status;
  final String? createdBy;
  final DateTime createdAt;
  final DateTime updatedAt;
  final DateTime? deletedAt;

  /// Cambios locales pendientes de subir a Supabase.
  final bool dirty;

  /// Solo local: última vez que este dispositivo exportó el proyecto.
  final DateTime? lastExportedAt;

  String get displayName => '$code · $name';

  Project copyWith({
    String? code,
    String? name,
    String? description,
    String? client,
    String? location,
    ProjectStatus? status,
    DateTime? updatedAt,
    DateTime? deletedAt,
    bool? dirty,
  }) =>
      Project(
        id: id,
        code: code ?? this.code,
        name: name ?? this.name,
        description: description ?? this.description,
        client: client ?? this.client,
        location: location ?? this.location,
        status: status ?? this.status,
        createdBy: createdBy,
        createdAt: createdAt,
        updatedAt: updatedAt ?? this.updatedAt,
        deletedAt: deletedAt ?? this.deletedAt,
        dirty: dirty ?? this.dirty,
        lastExportedAt: lastExportedAt,
      );

  Map<String, Object?> toLocal() => {
        'id': id,
        'code': code,
        'name': name,
        'description': description,
        'client': client,
        'location': location,
        'status': status.name,
        'created_by': createdBy,
        'created_at': createdAt.toUtc().toIso8601String(),
        'updated_at': updatedAt.toUtc().toIso8601String(),
        'deleted_at': deletedAt?.toUtc().toIso8601String(),
        'dirty': dirty ? 1 : 0,
      };

  factory Project.fromLocal(Map<String, Object?> m) => Project(
        id: m['id'] as String,
        code: m['code'] as String,
        name: m['name'] as String,
        description: (m['description'] as String?) ?? '',
        client: (m['client'] as String?) ?? '',
        location: (m['location'] as String?) ?? '',
        status: ProjectStatus.parse(m['status'] as String?),
        createdBy: m['created_by'] as String?,
        createdAt: DateTime.parse(m['created_at'] as String),
        updatedAt: DateTime.parse(m['updated_at'] as String),
        deletedAt: _date(m['deleted_at']),
        dirty: (m['dirty'] as int? ?? 0) == 1,
        lastExportedAt: _date(m['last_exported_at']),
      );

  Map<String, Object?> toRemote() => {
        'id': id,
        'code': code,
        'name': name,
        'description': description,
        'client': client,
        'location': location,
        'status': status.name,
        'created_by': createdBy,
        'created_at': createdAt.toUtc().toIso8601String(),
        'deleted_at': deletedAt?.toUtc().toIso8601String(),
      };

  factory Project.fromRemote(Map<String, dynamic> m) =>
      Project.fromLocal({...m, 'dirty': 0});

  Map<String, Object?> toManifest() => toRemote();
}

DateTime? _date(Object? v) => v == null ? null : DateTime.parse(v as String);
