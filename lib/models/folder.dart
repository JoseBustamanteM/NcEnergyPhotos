/// Carpeta dentro de un proyecto (ej: "Tramo 1", "Poste 15", "Antes").
/// Puede estar dentro de otra carpeta ([parentId]); null = raíz del proyecto.
class Folder {
  Folder({
    required this.id,
    required this.projectId,
    this.parentId,
    required this.name,
    this.createdBy,
    required this.createdAt,
    required this.updatedAt,
    this.deletedAt,
    this.dirty = false,
  });

  final String id;
  final String projectId;
  final String? parentId;
  final String name;
  final String? createdBy;
  final DateTime createdAt;
  final DateTime updatedAt;
  final DateTime? deletedAt;
  final bool dirty;

  Folder copyWith({
    String? name,
    String? parentId,
    bool moveToRoot = false,
    DateTime? updatedAt,
    DateTime? deletedAt,
    bool? dirty,
  }) =>
      Folder(
        id: id,
        projectId: projectId,
        parentId: moveToRoot ? null : (parentId ?? this.parentId),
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
        'parent_id': parentId,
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
        parentId: m['parent_id'] as String?,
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
        'parent_id': parentId,
        'name': name,
        'created_by': createdBy,
        'created_at': createdAt.toUtc().toIso8601String(),
        'deleted_at': deletedAt?.toUtc().toIso8601String(),
      };

  factory Folder.fromRemote(Map<String, dynamic> m) => Folder.fromLocal({...m, 'dirty': 0});
}

/// Árbol de carpetas de un proyecto (para rutas "Tramo 1 / Poste 15").
class FolderTree {
  FolderTree(List<Folder> folders) : byId = {for (final f in folders) f.id: f} {
    for (final f in folders) {
      // Un padre inexistente o borrado se trata como raíz.
      final parent = (f.parentId != null && byId.containsKey(f.parentId)) ? f.parentId : null;
      _children.putIfAbsent(parent, () => []).add(f);
    }
    for (final list in _children.values) {
      list.sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
    }
  }

  final Map<String, Folder> byId;
  final Map<String?, List<Folder>> _children = {};

  List<Folder> children(String? parentId) => _children[parentId] ?? const [];

  /// Carpetas desde la raíz hasta [id] (incluida). Protegido contra ciclos.
  List<Folder> ancestry(String? id) {
    final out = <Folder>[];
    final seen = <String>{};
    var cur = id == null ? null : byId[id];
    while (cur != null && seen.add(cur.id)) {
      out.insert(0, cur);
      cur = cur.parentId == null ? null : byId[cur.parentId];
    }
    return out;
  }

  /// "Tramo 1 / Poste 15" (vacío = raíz).
  String pathName(String? id, {String sep = ' / '}) => ancestry(id).map((f) => f.name).join(sep);

  /// [id] y todas sus subcarpetas.
  Set<String> descendantsOf(String id) {
    final out = <String>{id};
    final stack = [id];
    while (stack.isNotEmpty) {
      for (final c in children(stack.removeLast())) {
        if (out.add(c.id)) stack.add(c.id);
      }
    }
    return out;
  }

  /// Lista plana en orden de árbol, con su profundidad (para selectores).
  List<({Folder folder, int depth})> flatten() {
    final out = <({Folder folder, int depth})>[];
    void walk(String? parent, int depth) {
      for (final f in children(parent)) {
        out.add((folder: f, depth: depth));
        walk(f.id, depth + 1);
      }
    }

    walk(null, 0);
    return out;
  }
}
