/// Generador CSV mínimo compatible con Excel (separador ';' y BOM UTF-8,
/// que es lo que Excel en español espera por defecto).
String toCsv(List<List<Object?>> rows) {
  final sb = StringBuffer('﻿');
  for (final row in rows) {
    sb.writeln(row.map(_cell).join(';'));
  }
  return sb.toString();
}

String _cell(Object? v) {
  final s = v?.toString() ?? '';
  if (s.contains(RegExp(r'[;"\n\r]'))) {
    return '"${s.replaceAll('"', '""')}"';
  }
  return s;
}
