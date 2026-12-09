import 'package:intl/intl.dart';

final _dateTime = DateFormat('dd-MM-yyyy HH:mm');
final _date = DateFormat('dd-MM-yyyy');

String fmtDateTime(DateTime d) => _dateTime.format(d.toLocal());
String fmtDate(DateTime d) => _date.format(d.toLocal());

String fmtBytes(int bytes) {
  if (bytes < 1024) return '$bytes B';
  const units = ['KB', 'MB', 'GB', 'TB'];
  double v = bytes / 1024;
  var i = 0;
  while (v >= 1024 && i < units.length - 1) {
    v /= 1024;
    i++;
  }
  return '${v.toStringAsFixed(v < 10 ? 1 : 0)} ${units[i]}';
}

String fmtCoords(double? lat, double? lng) =>
    (lat == null || lng == null) ? '' : '${lat.toStringAsFixed(6)}, ${lng.toStringAsFixed(6)}';
