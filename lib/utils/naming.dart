import 'package:intl/intl.dart';

const _accents = {
  'á': 'a', 'é': 'e', 'í': 'i', 'ó': 'o', 'ú': 'u', 'ü': 'u', 'ñ': 'n',
  'Á': 'A', 'É': 'E', 'Í': 'I', 'Ó': 'O', 'Ú': 'U', 'Ü': 'U', 'Ñ': 'N',
};

/// Quita tildes y ñ (para nombres de archivo y la marca de agua).
String stripDiacritics(String s) =>
    s.split('').map((c) => _accents[c] ?? c).join();

/// Convierte un texto en un nombre seguro para carpetas/archivos en
/// Windows, macOS, Android e iOS.
String safeName(String input, {int maxLength = 60}) {
  var s = stripDiacritics(input.trim());
  s = s.replaceAll(RegExp(r'[<>:"/\\|?*\x00-\x1F]'), '');
  s = s.replaceAll(RegExp(r'\s+'), '_');
  s = s.replaceAll(RegExp(r'_+'), '_');
  s = s.replaceAll(RegExp(r'^[._]+|[._]+$'), '');
  if (s.length > maxLength) s = s.substring(0, maxLength);
  return s.isEmpty ? 'sin_nombre' : s;
}

/// Nombre estándar de una foto:
/// PRJ-001_20261209-143210_jperez_a1b2c3d4.jpg
String photoFileName({
  required String projectCode,
  required DateTime takenAt,
  required String userName,
  required String photoId,
  String extension = 'jpg',
}) {
  final ts = DateFormat('yyyyMMdd-HHmmss').format(takenAt.toLocal());
  final user = safeName(userName, maxLength: 20).toLowerCase();
  final short = photoId.replaceAll('-', '').substring(0, 8);
  return '${safeName(projectCode, maxLength: 20)}_${ts}_${user}_$short.$extension';
}

/// Nombre de la carpeta raíz del proyecto dentro del ZIP.
String projectFolderName(String code, String name) =>
    safeName('${code}_$name', maxLength: 80);

/// Nombre de la carpeta para fotos que no están en una subcarpeta.
const kRootFolderName = 'General';
