import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'config.dart';
import 'services/app_services.dart';
import 'services/secure_session_storage.dart';
import 'ui/app.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();

  if (!AppConfig.isConfigured) {
    runApp(const MissingConfigApp());
    return;
  }

  await Supabase.initialize(
    url: AppConfig.supabaseUrl,
    publishableKey: AppConfig.supabaseKey,
    authOptions: const FlutterAuthClientOptions(localStorage: SecureSessionStorage()),
  );

  final services = await AppServices.create(Supabase.instance.client);

  runApp(
    MultiProvider(
      providers: [
        Provider<AppServices>.value(value: services),
        ChangeNotifierProvider.value(value: services.settings),
        ChangeNotifierProvider.value(value: services.auth),
        ChangeNotifierProvider.value(value: services.sync),
        ChangeNotifierProvider.value(value: services.cloud),
        ChangeNotifierProvider.value(value: services.drive),
        ChangeNotifierProvider.value(value: services.changes),
        ChangeNotifierProvider.value(value: services.wifi),
        ChangeNotifierProvider.value(value: services.updates),
      ],
      child: const NcEnergyApp(),
    ),
  );
}
