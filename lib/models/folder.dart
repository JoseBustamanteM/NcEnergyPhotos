/// Subcarpeta dentro de un proyecto (ej: "Tramo 1", "Poste 15", "Antes").
class Folder {
  Folder({
    required this.id,
    required this.projectId,
    required this.name,
    this.createdBy,
    required this.createdAt,
    required this.updatedAt,
    this.deletedAt,
    this.dirty = false,
  });

  final String id;
  final String projectId;
  final String name;
  final String? createdBy;
  final DateTime createdAt;
  final DateTime updatedAt;
  final DateTime? deletedAt;
  final bool dirty;

  Folder copyWith({String? name, DateTime? updatedAt, DateTime? deletedAt, bool? dirty}) =>
      Folder(
        id: id,
        projectId: projectId,
        name: name ?? this.name,
        createdBy: createdBy,
        createdAt: createdAt,
        updatedAt: updatedAt ?? this.updatedAt,
        deletedAt: deletedAt ?? this.deletedAt,
        dirty: dirty ?? this.dirty,
      );

  Map<String, Object?> toLocal() => {
        'id': id,
        'project_id': projectId,
        'name': name,
        'created_by': createdBy,
        'created_at': createdAt.toUtc().toIso8601String(),
        'updated_at': updatedAt.toUtc().toIso8601String(),
        'deleted_at': deletedAt?.toUtc().toIso8601String(),
        'dirty': dirty ? 1 : 0,
      };

  factory Folder.fromLocal(Map<String, Object?> m) => Folder(
        id: m['id'] as String,
        projectId: m['project_id'] as String,
        name: m['name'] as String,
        createdBy: m['created_by'] as String?,
        createdAt: DateTime.parse(m['created_at'] as String),
        updatedAt: DateTime.parse(m['updated_at'] as String),
        deletedAt: m['deleted_at'] == null ? null : DateTime.parse(m['deleted_at'] as String),
        dirty: (m['dirty'] as int? ?? 0) == 1,
      );

  Map<String, Object?> toRemote() => {
        'id': id,
        'project_id': projectId,
        'name': name,
        'created_by': createdBy,
        'created_at': createdAt.toUtc().toIso8601String(),
        'deleted_at': deletedAt?.toUtc().toIso8601String(),
      };

  factory Folder.fromRemote(Map<String, dynamic> m) => Folder.fromLocal({...m, 'dirty': 0});
}
