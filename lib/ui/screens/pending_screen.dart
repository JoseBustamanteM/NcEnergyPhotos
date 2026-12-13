import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';
import 'package:share_plus/share_plus.dart';

import '../../data/local_db.dart';
import '../../models/project.dart';
import '../../services/app_services.dart';
import '../../services/cloud_service.dart';
import '../../services/data_changes.dart';
import '../../services/sync_service.dart';
import '../../utils/format.dart';
import '../theme.dart';
import '../widgets/cloud_widgets.dart';
import '../widgets/common.dart';
import '../widgets/export_actions.dart';
import 'wifi_server_screen.dart';

/// Lo que falta: espacio y subidas a la nube, y fotos que aún no se han
/// exportado (respaldo fuera del teléfono y de la nube).
class PendingScreen extends StatefulWidget {
  const PendingScreen({super.key});

  @override
  State<PendingScreen> createState() => _PendingScreenState();
}

class _PendingScreenState extends State<PendingScreen> {
  List<(Project, ProjectStats)> _items = [];
  bool _loading = true;
  int _lastRev = -1;

  AppServices get _s => context.read<AppServices>();

  Future<void> _load() async {
    unawaited(_s.cloud.refreshCounts());
    final projects = await _s.db.projects();
    final stats = await _s.db.projectStats();
    final items = [
      for (final p in projects)
        if ((stats[p.id]?.unexportedCount ?? 0) > 0 || (stats[p.id]?.remoteOnlyCount ?? 0) > 0)
          (p, stats[p.id]!),
    ]..sort((a, b) => b.$2.unexportedCount.compareTo(a.$2.unexportedCount));
    if (mounted) {
      setState(() {
        _items = items;
        _loading = false;
      });
    }
  }

  Future<void> _export(Project p) async {
    final box = context.findRenderObject() as RenderBox?;
    try {
      if (await _s.cloud.cloudOnlyCount(p.id) > 0 && mounted) {
        await runWithProgress(context, 'Bajando fotos de la nube…', () => _s.cloud.downloadProject(p.id));
      }
      if (!mounted) return;
      final r = await runWithProgress(context, 'Generando ZIP…', () => _s.exporter.exportProject(p.id));
      if (!mounted) return;
      await SharePlus.instance.share(ShareParams(
        files: [XFile(r.file.path, mimeType: 'application/zip')],
        subject: '${p.code} - ${p.name} (${r.photoCount} fotos)',
        sharePositionOrigin: box == null ? null : box.localToGlobal(Offset.zero) & box.size,
      ));
    } catch (e) {
      if (mounted) showSnack(context, 'Error al exportar: $e', error: true);
    }
  }

  @override
  Widget build(BuildContext context) {
    final rev = context.watch<DataChanges>().revision;
    if (rev != _lastRev) {
      _lastRev = rev;
      _load();
    }
    final sync = context.watch<SyncService>();
    final cloud = context.watch<CloudService>();
    final unexported = _items.fold(0, (sum, it) => sum + it.$2.unexportedCount);

    return Scaffold(
      appBar: AppBar(title: const Text('Pendientes')),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : ListView(
              padding: const EdgeInsets.fromLTRB(16, 16, 16, 32),
              children: [
                _section('Nube'),
                const Card(child: Padding(padding: EdgeInsets.all(16), child: CloudMeter())),
                Card(
                  child: Padding(
                    padding: const EdgeInsets.all(16),
                    child: Row(children: [
                      Icon(
                        sync.pending + cloud.toUpload == 0 ? Icons.cloud_done_outlined : Icons.cloud_upload_outlined,
                        color: sync.pending + cloud.toUpload == 0 ? NcColors.ok : NcColors.gold,
                        size: 32,
                      ),
                      const SizedBox(width: 14),
                      Expanded(
                        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                          Text(
                            cloud.toUpload > 0
                                ? '${cloud.toUpload} ${cloud.toUpload == 1 ? 'foto' : 'fotos'} por subir'
                                : sync.pending == 0
                                    ? 'Todo subido'
                                    : '${sync.pending} cambios por subir',
                            style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w700),
                          ),
                          Text(
                            switch (sync.state) {
                              SyncState.syncing => 'Sincronizando…',
                              SyncState.offline => 'Sin conexión: se subirá al volver la señal',
                              SyncState.error => 'Error: ${sync.lastError ?? ''}',
                              SyncState.idle when cloud.running => 'Subiendo fotos…',
                              SyncState.idle when cloud.isFull && cloud.toUpload > 0 =>
                                'Nube llena: quedan guardadas en el teléfono',
                              SyncState.idle => sync.lastSyncAt == null
                                  ? 'Fotos y datos de los proyectos'
                                  : 'Última vez: ${fmtDateTime(sync.lastSyncAt!)}',
                            },
                            style: const TextStyle(color: NcColors.muted),
                          ),
                        ]),
                      ),
                      if (sync.state != SyncState.syncing && !cloud.running)
                        TextButton(onPressed: sync.syncNow, child: const Text('Subir ahora')),
                    ]),
                  ),
                ),
                const SizedBox(height: 24),
                _section('Sin exportar a ZIP ($unexported)'),
                const Padding(
                  padding: EdgeInsets.only(bottom: 10),
                  child: Text(
                    'La nube gratuita tiene 1 GB. Exporta el ZIP (o pásalo al PC) y luego elimina los '
                    'proyectos terminados para liberar espacio.',
                    style: TextStyle(color: NcColors.muted),
                  ),
                ),
                if (_items.isEmpty)
                  const Card(
                    child: ListTile(
                      leading: Icon(Icons.verified_outlined, color: NcColors.ok),
                      title: Text('Todo exportado'),
                      subtitle: Text('No hay fotos pendientes de respaldo.'),
                    ),
                  ),
                for (final (p, st) in _items) ...[
                  Card(
                    child: Padding(
                      padding: const EdgeInsets.all(16),
                      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                        Text(p.code, style: const TextStyle(fontSize: 19, fontWeight: FontWeight.w800)),
                        Text(p.name, style: const TextStyle(color: NcColors.muted)),
                        const SizedBox(height: 8),
                        if (st.unexportedCount > 0)
                          Text('${st.unexportedCount} fotos sin exportar',
                              style: const TextStyle(fontWeight: FontWeight.w700, color: NcColors.goldSoft)),
                        if (st.remoteOnlyCount > 0)
                          Text('${st.remoteOnlyCount} fotos aún no se suben desde otro celular',
                              style: const TextStyle(color: NcColors.muted)),
                        if (st.unexportedCount > 0) ...[
                          const SizedBox(height: 12),
                          Row(children: [
                            Expanded(
                              child: FilledButton.icon(
                                onPressed: () async {
                                  final t = await chooseExportTarget(context, p);
                                  if (!context.mounted || t == null) return;
                                  t == 'drive' ? await exportToDrive(context, p) : await _export(p);
                                },
                                icon: const Icon(Icons.ios_share),
                                label: const Text('Exportar'),
                              ),
                            ),
                            const SizedBox(width: 10),
                            Expanded(
                              child: OutlinedButton.icon(
                                onPressed: () => Navigator.push(
                                    context, MaterialPageRoute(builder: (_) => const WifiServerScreen())),
                                icon: const Icon(Icons.wifi_tethering),
                                label: const Text('Pasar al PC'),
                              ),
                            ),
                          ]),
                        ],
                      ]),
                    ),
                  ),
                  const SizedBox(height: 10),
                ],
              ],
            ),
    );
  }

  Widget _section(String t) => Padding(
        padding: const EdgeInsets.only(bottom: 8),
        child: Text(t, style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w800)),
      );
}
