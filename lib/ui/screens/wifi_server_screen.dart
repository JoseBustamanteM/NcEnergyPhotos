import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../services/wifi_server_service.dart';
import '../../utils/format.dart';
import '../widgets/common.dart';

/// "Pasar al PC": enciende un servidor web en el celular mientras esta
/// pantalla está abierta.
class WifiServerScreen extends StatefulWidget {
  const WifiServerScreen({super.key});

  @override
  State<WifiServerScreen> createState() => _WifiServerScreenState();
}

class _WifiServerScreenState extends State<WifiServerScreen> {
  late final WifiServerService _wifi = context.read<WifiServerService>();

  @override
  void dispose() {
    // Por seguridad, el servidor se apaga al salir de la pantalla.
    _wifi.stop();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final wifi = context.watch<WifiServerService>();
    final t = Theme.of(context).textTheme;
    return Scaffold(
      appBar: AppBar(title: const Text('Pasar al PC por Wi-Fi')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          if (!wifi.running) ...[
            const _Steps(),
            const SizedBox(height: 16),
            if (wifi.error != null)
              Padding(
                padding: const EdgeInsets.only(bottom: 12),
                child: Text(wifi.error!, style: TextStyle(color: Theme.of(context).colorScheme.error)),
              ),
            FilledButton.icon(
              onPressed: wifi.start,
              icon: const Icon(Icons.wifi_tethering),
              label: const Text('Encender servidor'),
              style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(52)),
            ),
          ] else ...[
            Card(
              color: Theme.of(context).colorScheme.primaryContainer,
              child: Padding(
                padding: const EdgeInsets.all(20),
                child: Column(children: [
                  const Text('En el navegador del PC escribe:'),
                  const SizedBox(height: 8),
                  SelectableText(wifi.url!, style: t.headlineSmall?.copyWith(fontWeight: FontWeight.bold)),
                  TextButton.icon(
                    onPressed: () {
                      Clipboard.setData(ClipboardData(text: wifi.url!));
                      showSnack(context, 'Dirección copiada');
                    },
                    icon: const Icon(Icons.copy, size: 18),
                    label: const Text('Copiar'),
                  ),
                  const Divider(),
                  const Text('PIN de acceso'),
                  Text(
                    wifi.pin!.replaceAllMapped(RegExp(r'(\d{3})(\d{3})'), (m) => '${m[1]} ${m[2]}'),
                    style: t.displaySmall?.copyWith(fontWeight: FontWeight.bold, letterSpacing: 4),
                  ),
                ]),
              ),
            ),
            const SizedBox(height: 8),
            const Text(
              'Mantén esta pantalla abierta mientras descargas. El servidor se apaga solo al salir '
              'o tras 15 minutos sin uso. La pantalla no se apagará mientras esté encendido.',
              style: TextStyle(fontSize: 12),
            ),
            const SizedBox(height: 12),
            OutlinedButton.icon(
              onPressed: wifi.stop,
              icon: const Icon(Icons.stop_circle_outlined),
              label: const Text('Apagar servidor'),
            ),
            const SizedBox(height: 16),
            Text('Actividad', style: t.titleSmall),
            for (final l in wifi.logs)
              ListTile(
                dense: true,
                contentPadding: EdgeInsets.zero,
                leading: Text(fmtDateTime(l.at).split(' ').last),
                title: Text(l.message),
              ),
          ],
        ],
      ),
    );
  }
}

class _Steps extends StatelessWidget {
  const _Steps();

  @override
  Widget build(BuildContext context) {
    Widget step(int n, String text) => ListTile(
          contentPadding: EdgeInsets.zero,
          leading: CircleAvatar(radius: 14, child: Text('$n')),
          title: Text(text),
        );
    return Column(children: [
      step(1, 'Conecta el celular y el PC a la MISMA red Wi-Fi (o activa el hotspot del celular y conecta el PC a él).'),
      step(2, 'Toca "Encender servidor".'),
      step(3, 'En el PC abre el navegador (Chrome, Edge…) y escribe la dirección que aparecerá.'),
      step(4, 'Ingresa el PIN de 6 dígitos y descarga el ZIP de cada proyecto.'),
      const SizedBox(height: 8),
      const Text(
        'No necesitas internet, dominio ni servidor pagado: la conexión es directa entre el celular y el PC, '
        'y nadie fuera de tu red puede entrar.',
        style: TextStyle(fontSize: 12),
      ),
    ]);
  }
}
