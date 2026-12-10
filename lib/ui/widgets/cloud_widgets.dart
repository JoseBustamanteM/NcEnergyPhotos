import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../config.dart';
import '../../models/photo.dart';
import '../../services/app_services.dart';
import '../../services/cloud_service.dart';
import '../theme.dart';

/// "120 MB" / "1,0 GB" en unidades decimales (como las cuenta Supabase).
String fmtCloud(int bytes) {
  if (bytes >= 1000000000) return '${(bytes / 1e9).toStringAsFixed(2).replaceAll('.', ',')} GB';
  if (bytes >= 10000000) return '${(bytes / 1e6).round()} MB';
  return '${(bytes / 1e6).toStringAsFixed(1).replaceAll('.', ',')} MB';
}

/// Medidor de espacio en la nube (plan gratuito: 1 GB).
class CloudMeter extends StatelessWidget {
  const CloudMeter({super.key, this.compact = false});

  /// Versión de una línea para la pantalla de inicio.
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final cloud = context.watch<CloudService>();
    final used = cloud.usedBytes;
    final frac = cloud.usedFraction.clamp(0.0, 1.0);
    final color = cloud.isFull
        ? NcColors.error
        : cloud.isWarning
            ? const Color(0xFFF0A24A)
            : NcColors.gold;
    final title = used == null
        ? 'Nube: calculando…'
        : 'Nube: ${fmtCloud(used)} de 1 GB · ${(frac * 100).round()} %';
    final String? note = cloud.isFull
        ? 'Nube llena. Elimina proyectos ya exportados para seguir subiendo. '
            'Las fotos nuevas quedan guardadas en el teléfono.'
        : cloud.isWarning
            ? 'Queda poco espacio. Exporta y elimina proyectos terminados.'
            : null;

    final bar = ClipRRect(
      borderRadius: BorderRadius.circular(4),
      child: LinearProgressIndicator(
        value: used == null ? null : frac,
        minHeight: compact ? 5 : 8,
        backgroundColor: NcColors.line,
        color: color,
      ),
    );

    final body = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Row(children: [
          Icon(cloud.isFull ? Icons.cloud_off : Icons.cloud_outlined, size: compact ? 18 : 22, color: color),
          const SizedBox(width: 8),
          Expanded(
            child: Text(title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                    fontSize: compact ? 13 : 15,
                    fontWeight: FontWeight.w700,
                    color: compact ? NcColors.muted : NcColors.text)),
          ),
          if (cloud.running)
            const SizedBox(
                width: 14, height: 14, child: CircularProgressIndicator(strokeWidth: 2, color: NcColors.muted))
          else if (cloud.toUpload > 0)
            Text('${cloud.toUpload} por subir',
                style: TextStyle(fontSize: compact ? 12 : 13, color: NcColors.goldSoft)),
        ]),
        SizedBox(height: compact ? 6 : 10),
        bar,
        if (note != null) ...[
          const SizedBox(height: 8),
          Text(note, style: TextStyle(fontSize: 13, color: color, fontWeight: FontWeight.w600)),
        ],
      ],
    );

    return InkWell(
      borderRadius: BorderRadius.circular(12),
      onTap: () => showCloudInfo(context),
      child: Padding(padding: EdgeInsets.symmetric(vertical: compact ? 4 : 0), child: body),
    );
  }
}

void showCloudInfo(BuildContext context) {
  final cloud = context.read<CloudService>();
  showDialog<void>(
    context: context,
    builder: (c) => AlertDialog(
      title: const Text('Fotos en la nube'),
      content: Text(
        'Cada foto se guarda en el teléfono y también se sube a la nube, '
        'así todo el equipo ve las mismas fotos.\n\n'
        'Espacio gratuito: 1 GB (unas 2.400 fotos). Usado: '
        '${cloud.usedBytes == null ? '—' : fmtCloud(cloud.usedBytes!)}.\n\n'
        'Para liberar espacio, exporta el proyecto a ZIP y luego elimínalo: '
        'sus fotos se borran del teléfono y de la nube a los '
        '${AppConfig.trashRetentionDays} días (o al vaciar la Papelera).'
        '${cloud.lastError != null ? '\n\nÚltimo aviso: ${cloud.lastError}' : ''}',
      ),
      actions: [
        TextButton(
            onPressed: () {
              cloud.run();
              Navigator.pop(c);
            },
            child: const Text('Subir ahora')),
        FilledButton(onPressed: () => Navigator.pop(c), child: const Text('Entendido')),
      ],
    ),
  );
}

/// Miniatura de una foto: el archivo local, o la miniatura bajada de la
/// nube (con un iconito de nube).
class PhotoThumb extends StatelessWidget {
  const PhotoThumb({super.key, required this.photo, this.cacheWidth, this.showCloudBadge = true});
  final Photo photo;
  final int? cacheWidth;
  final bool showCloudBadge;

  @override
  Widget build(BuildContext context) {
    final storage = context.read<AppServices>().storage;
    final rel = photo.localPath ?? photo.thumbPath;
    final placeholder = ColoredBox(
      color: NcColors.surface,
      child: Center(
        child: Icon(photo.inCloud ? Icons.cloud_download_outlined : Icons.broken_image_outlined,
            color: NcColors.muted),
      ),
    );
    final image = rel == null
        ? placeholder
        : Image.file(
            File(storage.absolute(rel)),
            fit: BoxFit.cover,
            cacheWidth: cacheWidth,
            gaplessPlayback: true,
            errorBuilder: (_, _, _) => placeholder,
          );
    if (!showCloudBadge || photo.isLocal) return image;
    return Stack(fit: StackFit.expand, children: [
      image,
      const Positioned(
        right: 4,
        top: 4,
        child: Icon(Icons.cloud, size: 14, color: Colors.white70, shadows: [Shadow(blurRadius: 4)]),
      ),
    ]);
  }
}
