import 'dart:convert';

enum PhotoSource { camara, galeria, importado }

/// Etiquetas sugeridas para trabajos eléctricos.
const kDefaultTags = <String>[
  'Antes',
  'Durante',
  'Después',
  'Poste',
  'Transformador',
  'Medidor',
  'Tablero',
  'Empalme',
  'Línea',
  'Seguridad',
  'Daño',
  'Otro',
];

/// Cabecera (metadatos) de una foto. La imagen vive en el dispositivo que la
/// tomó y, desde la v1.4, también en la nube (Supabase Storage) para que
/// todos los equipos la vean.
class Photo {
  Photo({
    required this.id,
    required this.projectId,
    this.folderId,
    required this.fileName,
    this.localPath,
    required this.takenAt,
    this.latitude,
    this.longitude,
    this.accuracy,
    this.note = '',
    this.tags = const [],
    required this.sha256,
    required this.sizeBytes,
    this.width,
    this.height,
    this.authorId,
    this.authorName = '',
    this.deviceId = '',
    this.source = PhotoSource.camara,
    required this.createdAt,
    required this.updatedAt,
    this.deletedAt,
    this.dirty = false,
    this.inCloud = false,
    this.thumbPath,
  });

  final String id;
  final String projectId;
  final String? folderId;
  final String fileName;

  /// Ruta RELATIVA a la carpeta de datos de la app. Null = la foto existe en
  /// otro dispositivo (solo tenemos la cabecera sincronizada).
  final String? localPath;
  final DateTime takenAt;
  final double? latitude;
  final double? longitude;
  final double? accuracy;
  final String note;
  final List<String> tags;
  final String sha256;
  final int sizeBytes;
  final int? width;
  final int? height;
  final String? authorId;
  final String authorName;
  final String deviceId;
  final PhotoSource source;
  final DateTime createdAt;
  final DateTime updatedAt;
  final DateTime? deletedAt;
  final bool dirty;

  /// La imagen ya está subida a la nube.
  final bool inCloud;

  /// Miniatura local (ruta relativa) de una foto que solo está en la nube.
  final String? thumbPath;

  bool get isLocal => localPath != null;
  bool get isDeleted => deletedAt != null;
  /// Está solo en la nube (se puede ver/descargar en este equipo).
  bool get isCloudOnly => !isLocal && inCloud;

  bool get hasLocation => latitude != null && longitude != null;

  Photo copyWith({
    String? folderId,
    bool clearFolder = false,
    String? localPath,
    String? note,
    List<String>? tags,
    DateTime? updatedAt,
    DateTime? deletedAt,
    bool clearDeleted = false,
    bool? dirty,
    bool? inCloud,
  }) =>
      Photo(
        id: id,
        projectId: projectId,
        folderId: clearFolder ? null : (folderId ?? this.folderId),
        fileName: fileName,
        localPath: localPath ?? this.localPath,
        takenAt: takenAt,
        latitude: latitude,
        longitude: longitude,
        accuracy: accuracy,
        note: note ?? this.note,
        tags: tags ?? this.tags,
        sha256: sha256,
        sizeBytes: sizeBytes,
        width: width,
        height: height,
        authorId: authorId,
        authorName: authorName,
        deviceId: deviceId,
        source: source,
        createdAt: createdAt,
        updatedAt: updatedAt ?? this.updatedAt,
        deletedAt: clearDeleted ? null : (deletedAt ?? this.deletedAt),
        dirty: dirty ?? this.dirty,
        inCloud: inCloud ?? this.inCloud,
        thumbPath: thumbPath,
      );

  Map<String, Object?> _base() => {
        'id': id,
        'project_id': projectId,
        'folder_id': folderId,
        'file_name': fileName,
        'taken_at': takenAt.toUtc().toIso8601String(),
        'latitude': latitude,
        'longitude': longitude,
        'accuracy': accuracy,
        'note': note,
        'sha256': sha256,
        'size_bytes': sizeBytes,
        'width': width,
        'height': height,
        'author_id': authorId,
        'author_name': authorName,
        'device_id': deviceId,
        'source': source.name,
        'created_at': createdAt.toUtc().toIso8601String(),
        'deleted_at': deletedAt?.toUtc().toIso8601String(),
      };

  Map<String, Object?> toLocal() => {
        ..._base(),
        'tags': jsonEncode(tags),
        'local_path': localPath,
        'in_cloud': inCloud ? 1 : 0,
        'thumb_path': thumbPath,
        'updated_at': updatedAt.toUtc().toIso8601String(),
        'dirty': dirty ? 1 : 0,
      };

  factory Photo.fromLocal(Map<String, Object?> m) {
    final rawTags = m['tags'];
    List<String> tags;
    if (rawTags is String) {
      tags = (jsonDecode(rawTags) as List).cast<String>();
    } else if (rawTags is List) {
      tags = rawTags.cast<String>();
    } else {
      tags = const [];
    }
    return Photo(
      id: m['id'] as String,
      projectId: m['project_id'] as String,
      folderId: m['folder_id'] as String?,
      fileName: m['file_name'] as String,
      localPath: m['local_path'] as String?,
      takenAt: DateTime.parse(m['taken_at'] as String),
      latitude: (m['latitude'] as num?)?.toDouble(),
      longitude: (m['longitude'] as num?)?.toDouble(),
      accuracy: (m['accuracy'] as num?)?.toDouble(),
      note: (m['note'] as String?) ?? '',
      tags: tags,
      sha256: m['sha256'] as String,
      sizeBytes: (m['size_bytes'] as num).toInt(),
      width: (m['width'] as num?)?.toInt(),
      height: (m['height'] as num?)?.toInt(),
      authorId: m['author_id'] as String?,
      authorName: (m['author_name'] as String?) ?? '',
      deviceId: (m['device_id'] as String?) ?? '',
      source: PhotoSource.values.firstWhere((e) => e.name == m['source'],
          orElse: () => PhotoSource.camara),
      createdAt: DateTime.parse(m['created_at'] as String),
      updatedAt: DateTime.parse((m['updated_at'] ?? m['created_at']) as String),
      deletedAt: m['deleted_at'] == null ? null : DateTime.parse(m['deleted_at'] as String),
      dirty: (m['dirty'] as int? ?? 0) == 1,
      inCloud: m['in_cloud'] == true || m['in_cloud'] == 1,
      thumbPath: m['thumb_path'] as String?,
    );
  }

  /// `in_cloud` solo se envía cuando es verdadero: así un equipo que aún no
  /// se entera de la subida nunca lo vuelve a poner en falso.
  Map<String, Object?> toRemote() => {..._base(), 'tags': tags, if (inCloud) 'in_cloud': true};

  /// Desde Supabase: nunca trae rutas locales.
  factory Photo.fromRemote(Map<String, dynamic> m) =>
      Photo.fromLocal({...m, 'local_path': null, 'thumb_path': null, 'dirty': 0});

  /// Entrada del manifest dentro del ZIP (incluye la ruta dentro del ZIP).
  Map<String, Object?> toManifest(String zipPath) =>
      {..._base(), 'tags': tags, 'updated_at': updatedAt.toUtc().toIso8601String(), 'zip_path': zipPath};
}
