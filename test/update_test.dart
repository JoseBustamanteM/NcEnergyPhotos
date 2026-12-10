import 'package:flutter_test/flutter_test.dart';
import 'package:nc_energy_photos/services/update_service.dart';

void main() {
  test('comparación de versiones', () {
    expect(isNewer('1.0.1', '1.0.0'), isTrue);
    expect(isNewer('1.1.0', '1.0.9'), isTrue);
    expect(isNewer('2.0.0', '1.9.9'), isTrue);
    expect(isNewer('1.10.0', '1.9.0'), isTrue); // numérico, no alfabético
    expect(isNewer('1.0.0', '1.0.0'), isFalse);
    expect(isNewer('1.0.0', '1.0.1'), isFalse);
    expect(isNewer('1.0.0', '1.0.0+5'), isFalse); // el número de build no cuenta
    expect(isNewer('1.2', '1.1.9'), isTrue);
  });
}
