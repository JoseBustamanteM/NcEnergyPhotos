// Renderiza las pantallas principales con datos de ejemplo: detecta
// desbordes de diseño. Con NC_SHOTS=<carpeta> además guarda capturas PNG.
import 'dart:io';
import 'dart:ui' as ui;

import 'package:camera_platform_interface/camera_platform_interface.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nc_energy_photos/models/photo.dart';
import 'package:nc_energy_photos/models/profile.dart';
import 'package:nc_energy_photos/models/project.dart';
import 'package:nc_energy_photos/services/app_services.dart';
import 'package:nc_energy_photos/services/audit_service.dart';
import 'package:nc_energy_photos/services/auth_service.dart';
import 'package:nc_energy_photos/services/data_changes.dart';
import 'package:nc_energy_photos/services/sync_service.dart';
import 'package:nc_energy_photos/services/update_service.dart';
import 'package:nc_energy_photos/ui/screens/camera_capture_screen.dart';
import 'package:nc_energy_photos/ui/screens/pending_screen.dart';
import 'package:nc_energy_photos/ui/screens/project_detail_screen.dart';
import 'package:nc_energy_photos/ui/screens/projects_screen.dart';
import 'package:nc_energy_photos/ui/screens/settings_screen.dart';
import 'package:nc_energy_photos/ui/screens/users_screen.dart';
import 'package:nc_energy_photos/services/users_service.dart';
import 'package:nc_energy_photos/services/drive_service.dart';
import 'package:nc_energy_photos/ui/theme.dart';
import 'package:provider/provider.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'helpers.dart';

final _shots = Platform.environment['NC_SHOTS'];

class _NoCamera extends CameraPlatform {
  @override
  Future<List<CameraDescription>> availableCameras() async => throw CameraException('CameraAccessDenied', 'denied');
}

Future<void> _loadFonts() async {
  final base = '${Platform.environment['FLUTTER_ROOT'] ?? '/opt/flutter'}/bin/cache/artifacts/material_fonts';
  if (!Directory(base).existsSync()) return;
  final roboto = FontLoader('Roboto');
  for (final w in ['Regular', 'Medium', 'Bold', 'Black']) {
    final f = File('$base/Roboto-$w.ttf');
    if (f.existsSync()) roboto.addFont(Future.value(ByteData.sublistView(f.readAsBytesSync())));
  }
  await roboto.load();
  final icons = FontLoader('MaterialIcons')
    ..addFont(Future.value(ByteData.sublistView(File('$base/MaterialIcons-Regular.otf').readAsBytesSync())));
  await icons.load();
}

void main() {
  late FakeDevice dev;
  late AppServices services;
  late _FakeUsers users;
  late Directory scratch;
  final shotKey = GlobalKey();

  setUpAll(_loadFonts);

  setUp(() async {
    CameraPlatform.instance = _NoCamera();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockStreamHandler(
      const EventChannel('dev.fluttercommunity.plus/connectivity_status'),
      MockStreamHandler.inline(onListen: (_, _) {}),
    );
    dev = await FakeDevice.create('Nicolás Castillo', userId: 'u1');
    scratch = await Directory.systemTemp.createTemp('ncshots_');
    final client = SupabaseClient(
      'http://localhost:9',
      'test',
      authOptions: const AuthClientOptions(autoRefreshToken: false),
    );
    final auth = AuthService(client, dev.settings)
      ..debugSetProfile(Profile(id: 'u1', email: 'a@b.c', fullName: 'Nicolás Castillo', role: UserRole.admin));
    final changes = DataChanges();
    services = AppServices.forTest(
      db: dev.db,
      settings: dev.settings,
      storage: dev.storage,
      changes: changes,
      auth: auth,
      sync: SyncService(client, dev.db, auth, changes, isOnline: () async => false),
      audit: AuditService(dev.db, 'dev', () => (id: 'u1', name: 'Nicolás')),
      photos: dev.photos,
      exporter: dev.exporter,
      importer: dev.importer,
      driveBackend: _DriveNotConnected(),
      usersBackend: users = _FakeUsers(),
    );
  });

  tearDown(() async {
    await dev.dispose();
    await scratch.delete(recursive: true);
  });

  Widget app(Widget home) => MultiProvider(
    providers: [
      Provider<AppServices>.value(value: services),
      ChangeNotifierProvider.value(value: services.settings),
      ChangeNotifierProvider.value(value: services.auth),
      ChangeNotifierProvider.value(value: services.sync),
      ChangeNotifierProvider.value(value: services.cloud),
      ChangeNotifierProvider.value(value: services.drive),
      ChangeNotifierProvider.value(value: services.changes),
      ChangeNotifierProvider<UpdateService>.value(value: services.updates),
    ],
    child: RepaintBoundary(
      key: shotKey,
      child: MaterialApp(debugShowCheckedModeBanner: false, theme: buildTheme(), home: home),
    ),
  );

  Future<void> shot(WidgetTester t, String name) async {
    if (_shots == null) return;
    await t.runAsync(() async {
      final boundary = shotKey.currentContext!.findRenderObject()! as RenderRepaintBoundary;
      final image = await boundary.toImage(pixelRatio: 1);
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      await File('$_shots/$name.png').writeAsBytes(bytes!.buffer.asUint8List());
    });
  }

  Future<Project> seed() async {
    return (await (() async {
      final hhh = await dev.photos.createProject(code: 'HHH', name: 'Edificio Los Héroes');
      final cielo = await dev.photos.createFolder(hhh.id, 'Cielo');
      await dev.photos.createFolder(hhh.id, 'Tableros');
      await dev.photos.createFolder(hhh.id, 'Losa', parentId: cielo.id);
      await dev.photos.createFolder(hhh.id, 'Ductos', parentId: cielo.id);
      for (var i = 0; i < 6; i++) {
        final ph = await dev.photos.addPhoto(
          project: hhh,
          folder: cielo,
          sourcePath: await makeJpeg(scratch, '$i.jpg', i + 3, w: 200, h: 200),
          source: PhotoSource.camara,
          tags: [i < 2 ? 'Antes' : 'Durante'],
        );
        if (i < 4) await dev.db.markUploaded(ph.id, ph.updatedAt.toIso8601String());
      }
      // Una foto de otro celular que está solo en la nube (con miniatura).
      final other = await dev.photos.addPhoto(
        project: hhh,
        folder: cielo,
        sourcePath: await makeJpeg(scratch, 'x.jpg', 60, w: 200, h: 200),
        source: PhotoSource.camara,
      );
      final thumb = dev.storage.relativeThumbPath(hhh.id, other.id);
      File(dev.storage.absolute(thumb)).parent.createSync(recursive: true);
      await dev.photos.fileOf(other).copy(dev.storage.absolute(thumb));
      await dev.db.db.update(
        'photos',
        {'local_path': null, 'in_cloud': 1, 'thumb_path': thumb, 'dirty': 0},
        where: 'id = ?',
        whereArgs: [other.id],
      );
      final mall = await dev.photos.createProject(code: 'MALL-01', name: 'Mall Plaza Oeste');
      await dev.photos.addPhoto(
        project: mall,
        sourcePath: await makeJpeg(scratch, 'm.jpg', 40, w: 200, h: 200),
        source: PhotoSource.camara,
      );
      await dev.exporter.exportProject(mall.id);
      await dev.photos.createProject(code: 'OT-2026-015', name: 'Subestación Norte');
      await dev.photos.createProject(code: 'OT-2026-022', name: 'Empalme Av. Pajaritos');
      final old = await dev.photos.createProject(code: 'OT-2025-090', name: 'Alumbrado Plaza');
      await dev.photos.updateProject(old.copyWith(status: ProjectStatus.archivado));
      dev.settings.showArchived = true;
      services.cloud.usedBytes = 412000000;
      await dev.settings.setLastPlace(hhh.id, cielo.id);
      return hhh;
    })());
  }

  void phone(WidgetTester t, {double w = 390, double h = 844}) {
    t.view.physicalSize = Size(w, h);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
  }

  Future<void> settle(WidgetTester t) async {
    for (var i = 0; i < 6; i++) {
      await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 60)));
      await t.pump(const Duration(milliseconds: 50));
    }
  }

  for (final width in [390.0, 330.0]) {
    testWidgets('Inicio, Carpeta, Pendientes y Cámara sin desbordes (ancho $width)', (t) async {
      phone(t, w: width);
      final hhh = await t.runAsync(seed);

      await t.pumpWidget(app(const ProjectsScreen()));
      await settle(t);
      await shot(t, 'inicio_${width.round()}');
      expect(find.textContaining('Seguir en HHH › Cielo'), findsOneWidget);
      expect(find.text('MALL-01'), findsOneWidget);
      expect(find.textContaining('Nube: 412 MB de 1 GB'), findsOneWidget);
      expect(find.text('OT-2025-090'), findsOneWidget, reason: 'archivado visible con "Mostrar archivados"');
      expect(find.text('Archivado'), findsOneWidget);

      await t.pumpWidget(app(ProjectDetailScreen(projectId: hhh!.id)));
      await settle(t);
      expect(find.text('Cielo'), findsWidgets);
      expect(find.text('Tomar fotos aquí'), findsOneWidget);
      await t.tap(find.text('Cielo').first);
      await settle(t);
      expect(find.text('Losa'), findsOneWidget);
      expect(find.byIcon(Icons.cloud), findsOneWidget, reason: 'la foto de la nube se ve con su ícono');
      expect(find.textContaining('7 fotos'), findsWidgets);
      await shot(t, 'carpeta_${width.round()}');

      await t.pumpWidget(app(const PendingScreen()));
      await settle(t);
      expect(find.text('Exportar'), findsOneWidget);
      await shot(t, 'pendientes_${width.round()}');

      await t.pumpWidget(
        app(
          CameraCaptureScreen(
            project: hhh,
            folder: null,
            destinationLabel: 'HHH / Cielo',
            initialTags: const {'Durante', 'Tablero'},
          ),
        ),
      );
      await settle(t);
      expect(find.text('Salir'), findsOneWidget);
      await shot(t, 'camara_${width.round()}');
      await t.pumpWidget(const SizedBox());
      services.sync.dispose();
      await t.pump(const Duration(minutes: 1));
    });
  }

  testWidgets('Ajustes: admin ve "Conectar" y los pasos antes de ir a Google', (t) async {
    phone(t);
    await t.pumpWidget(app(const SettingsScreen()));
    await settle(t);
    await t.scrollUntilVisible(find.text('Google Drive de la empresa'), 300);
    await settle(t);
    expect(find.textContaining('No conectado'), findsOneWidget);
    await t.tap(find.text('Conectar'));
    await settle(t);
    expect(find.text('Conectar Google Drive'), findsOneWidget);
    expect(find.text('Ir a Google'), findsOneWidget);
    await shot(t, 'drive_conectar');
    await t.tap(find.text('Cancelar'));
    await settle(t);
    await t.pumpWidget(const SizedBox());
    services.sync.dispose();
    await t.pump(const Duration(minutes: 1));
  });

  testWidgets('Usuarios: lista por rol y crea un técnico con Drive', (t) async {
    phone(t);
    await t.pumpWidget(app(const UsersScreen()));
    await settle(t);
    expect(find.text('Administradores'), findsOneWidget);
    expect(find.text('Técnicos'), findsOneWidget);
    expect(find.text('Visualizadores'), findsOneWidget);
    expect(find.text('Nicolás Castillo (tú)'), findsOneWidget);
    await shot(t, 'usuarios');
    await t.tap(find.text('Nuevo usuario'));
    await settle(t);
    await t.enterText(find.widgetWithText(TextField, 'Nombre y apellido'), 'Pedro Soto');
    await t.enterText(find.widgetWithText(TextField, 'Correo (con este entra a la app)'), 'pedro@nc.cl');
    await t.tap(find.text('Puede exportar a Google Drive'));
    await settle(t);
    await shot(t, 'usuario_nuevo');
    await t.tap(find.text('Crear usuario'));
    await settle(t);
    expect(find.text('Pedro Soto ya puede entrar'), findsOneWidget);
    final sent = users.calls.last;
    expect(sent['action'], 'create');
    expect(sent['role'], 'tecnico');
    expect(sent['can_drive'], true);
    expect((sent['password'] as String).length, greaterThanOrEqualTo(8));
    await t.tap(find.text('Listo'));
    await settle(t);
    await t.pump(const Duration(seconds: 1));
    expect(find.widgetWithText(ListTile, 'Pedro Soto'), findsOneWidget);
    await t.pumpWidget(const SizedBox());
    services.sync.dispose();
    await t.pump(const Duration(minutes: 1));
  });
}

class _FakeUsers implements UsersBackend {
  final calls = <Map<String, Object?>>[];
  final list = <Map<String, Object?>>[
    {'id': 'u1', 'email': 'a@b.c', 'full_name': 'Nicolás Castillo', 'role': 'admin', 'active': true, 'can_drive': false, 'last_sign_in_at': '2026-12-14T12:00:00Z'},
    {'id': 'u2', 'email': 'juan@nc.cl', 'full_name': 'Juan Pérez', 'role': 'tecnico', 'active': true, 'can_drive': true, 'last_sign_in_at': null},
    {'id': 'u3', 'email': 'cliente@x.cl', 'full_name': 'Cliente Mall', 'role': 'visor', 'active': false, 'can_drive': false, 'last_sign_in_at': null},
  ];
  @override
  Future<Map<String, dynamic>> call(Map<String, Object?> body) async {
    calls.add(body);
    switch (body['action']) {
      case 'list':
        return {'users': list};
      case 'create':
        list.add({'id': 'u${list.length + 1}', 'email': body['email'], 'full_name': body['full_name'], 'role': body['role'], 'active': true, 'can_drive': body['can_drive'], 'last_sign_in_at': null});
        return {'ok': true};
      default:
        return {'ok': true};
    }
  }
}

class _DriveNotConnected implements DriveBackend {
  @override
  Future<Map<String, dynamic>> call(Map<String, Object?> body) async => {
    'configured': true,
    'connected': false,
    'can_use': true,
  };
  @override
  Future<Map<String, String?>> projectItems(String projectId) async => {};
  @override
  Future<String> put(String uploadUrl, List<int> bytes, String mime) async => throw StateError('no');
}
