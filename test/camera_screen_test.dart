import 'package:camera_platform_interface/camera_platform_interface.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nc_energy_photos/models/project.dart';
import 'package:nc_energy_photos/ui/screens/camera_capture_screen.dart';

class _NoPermissionCamera extends CameraPlatform {
  @override
  Future<List<CameraDescription>> availableCameras() async =>
      throw CameraException('CameraAccessDenied', 'denied');
}

void main() {
  setUp(() => CameraPlatform.instance = _NoPermissionCamera());

  testWidgets('cámara: etapas excluyentes, etiquetas se mantienen y Salir devuelve la selección', (t) async {
    t.view.physicalSize = const Size(360 * 3, 740 * 3);
    t.view.devicePixelRatio = 3;
    addTearDown(t.view.reset);

    final project = Project(
        id: 'p', code: 'HHH', name: 'Prueba', createdAt: DateTime.now(), updatedAt: DateTime.now());
    CameraCaptureResult? result;
    await t.pumpWidget(MaterialApp(
      home: Builder(
        builder: (ctx) => Scaffold(
          body: Center(
            child: ElevatedButton(
              onPressed: () async {
                result = await Navigator.of(ctx).push<CameraCaptureResult>(MaterialPageRoute(
                  builder: (_) => CameraCaptureScreen(
                    project: project,
                    folder: null,
                    destinationLabel: 'HHH / Cielo',
                    initialTags: const {'Antes'},
                  ),
                ));
              },
              child: const Text('abrir'),
            ),
          ),
        ),
      ),
    ));
    await t.tap(find.text('abrir'));
    await t.pumpAndSettle();

    // Sin cámara en el test: muestra el error con alternativa, sin desbordes.
    expect(find.text('Usar la cámara del sistema'), findsOneWidget);
    expect(find.text('HHH / Cielo'), findsOneWidget);
    expect(find.text('Antes'), findsNWidgets(2)); // chip + resumen

    await t.tap(find.text('Después'));
    await t.tap(find.text('Poste'));
    await t.pump(const Duration(milliseconds: 200));
    expect(find.text('Después · Poste'), findsOneWidget);

    await t.tap(find.text('Salir'));
    await t.pumpAndSettle();
    expect(result, isNotNull);
    expect(result!.tags, {'Después', 'Poste'});
    expect(result!.saved, 0);
    expect(result!.fallback, isFalse);
  });
}
