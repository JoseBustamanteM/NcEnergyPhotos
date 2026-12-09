import 'package:flutter/foundation.dart';

/// Señal simple: "algo cambió en la base local, recarguen".
class DataChanges extends ChangeNotifier {
  int _rev = 0;
  int get revision => _rev;

  void bump() {
    _rev++;
    notifyListeners();
  }
}
