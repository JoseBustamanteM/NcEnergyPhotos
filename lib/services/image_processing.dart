import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as crypto;
import 'package:image/image.dart' as img;

import '../utils/naming.dart';

/// Parámetros para procesar una foto recién tomada/seleccionada.
class ProcessRequest {
  ProcessRequest({
    required this.srcPath,
    required this.dstPath,
    this.watermarkLines,
    this.maxDimension,
    this.quality = 85,
  });

  final String srcPath;
  final String dstPath;

  /// Si no es null se dibuja una franja inferior con estas líneas.
  final List<String>? watermarkLines;

  /// Si la imagen es mayor que esto (lado más largo) se reduce.
  final int? maxDimension;
  final int quality;
}

class ProcessResult {
  ProcessResult(this.sha256, this.sizeBytes, this.width, this.height, [this.exifDate]);
  final String sha256;
  final int sizeBytes;
  final int? width;
  final int? height;

  /// Fecha original de la foto según EXIF (útil al importar desde galería).
  final DateTime? exifDate;
}

/// Ejecuta el procesamiento en un isolate (hilo aparte) para no trabar la UI.
Future<ProcessResult> processImageInBackground(ProcessRequest r) =>
    Isolate.run(() => processImageSync(r));

/// Procesa (rota según EXIF, reduce, pone marca de agua), escribe de forma
/// atómica (archivo temporal + rename) y calcula SHA-256.
ProcessResult processImageSync(ProcessRequest r) {
  final src = File(r.srcPath).readAsBytesSync();
  final exifDate = _exifDate(src);
  Uint8List out;
  int? width;
  int? height;

  final decoder = img.findDecoderForData(src);
  final info = decoder?.startDecode(src);
  final longest = info == null ? 0 : (info.width > info.height ? info.width : info.height);
  final needsResize = r.maxDimension != null && longest > r.maxDimension!;
  final needsWatermark = r.watermarkLines != null && r.watermarkLines!.isNotEmpty;
  final isJpeg = decoder is img.JpegDecoder;

  if (decoder != null && (needsResize || needsWatermark || !isJpeg)) {
    var image = img.decodeImage(src);
    if (image == null) {
      out = src;
    } else {
      image = img.bakeOrientation(image);
      if (needsResize) {
        image = image.width >= image.height
            ? img.copyResize(image, width: r.maxDimension, interpolation: img.Interpolation.average)
            : img.copyResize(image, height: r.maxDimension, interpolation: img.Interpolation.average);
      }
      if (needsWatermark) _drawWatermark(image, r.watermarkLines!);
      out = img.encodeJpg(image, quality: r.quality);
      width = image.width;
      height = image.height;
    }
  } else {
    out = src;
    if (info != null) {
      width = info.width;
      height = info.height;
    }
  }

  final dst = File(r.dstPath);
  dst.parent.createSync(recursive: true);
  final tmp = File('${r.dstPath}.part');
  tmp.writeAsBytesSync(out, flush: true);
  tmp.renameSync(dst.path);

  return ProcessResult(crypto.sha256.convert(out).toString(), out.length, width, height, exifDate);
}

DateTime? _exifDate(Uint8List bytes) {
  try {
    final exif = img.decodeJpgExif(bytes);
    final raw = exif?.exifIfd.data[0x9003]?.toString() ?? exif?.imageIfd.data[0x0132]?.toString();
    if (raw == null) return null;
    // Formato EXIF: "2026:12:09 14:32:10"
    final m = RegExp(r'(\d{4}):(\d{2}):(\d{2}) (\d{2}):(\d{2}):(\d{2})').firstMatch(raw);
    if (m == null) return null;
    final v = List.generate(6, (i) => int.parse(m.group(i + 1)!));
    return DateTime(v[0], v[1], v[2], v[3], v[4], v[5]);
  } catch (_) {
    return null;
  }
}

void _drawWatermark(img.Image image, List<String> lines) {
  // Fuente bitmap: solo ASCII, por eso se quitan tildes.
  final font = image.width >= 1600 ? img.arial48 : img.arial24;
  final lineH = font.lineHeight + 6;
  final pad = (font.lineHeight * 0.6).round();
  final boxH = lines.length * lineH + pad * 2;
  img.fillRect(image,
      x1: 0,
      y1: image.height - boxH,
      x2: image.width,
      y2: image.height,
      color: img.ColorRgba8(0, 0, 0, 150));
  var y = image.height - boxH + pad;
  for (final line in lines) {
    img.drawString(image, stripDiacritics(line),
        font: font, x: pad, y: y, color: img.ColorRgb8(255, 255, 255));
    y += lineH;
  }
}

/// SHA-256 de un archivo, en streaming (no carga todo en memoria).
Future<String> sha256OfFile(String path) async {
  final digest = await crypto.sha256.bind(File(path).openRead()).first;
  return digest.toString();
}

/// Crea una miniatura JPEG (lado mayor [size] px) en un isolate.
/// Devuelve false si la imagen no se pudo leer.
Future<bool> makeThumbnailInBackground(String srcPath, String dstPath, {int size = 360}) =>
    Isolate.run(() => makeThumbnailSync(srcPath, dstPath, size: size));

bool makeThumbnailSync(String srcPath, String dstPath, {int size = 360}) {
  final image = img.decodeImage(File(srcPath).readAsBytesSync());
  if (image == null) return false;
  final oriented = img.bakeOrientation(image);
  final small = oriented.width >= oriented.height
      ? img.copyResize(oriented, width: size, interpolation: img.Interpolation.average)
      : img.copyResize(oriented, height: size, interpolation: img.Interpolation.average);
  final dst = File(dstPath);
  dst.parent.createSync(recursive: true);
  final tmp = File('$dstPath.part');
  tmp.writeAsBytesSync(img.encodeJpg(small, quality: 72), flush: true);
  tmp.renameSync(dst.path);
  return true;
}
