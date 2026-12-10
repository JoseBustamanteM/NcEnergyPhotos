import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../models/project.dart';
import '../../services/app_services.dart';
import '../../services/import_service.dart';
import '../../utils/format.dart';
import '../theme.dart';
import '../widgets/common.dart';

/// Importa un ZIP (de otro técnico o cualquier ZIP de fotos) a un proyecto.
class ImportScreen extends StatefulWidget {
  const ImportScreen({super.key, required this.zipPath});
  final String zipPath;

  @override
  State<ImportScreen> createState() => _ImportScreenState();
}

class _ImportScreenState extends State<ImportScreen> {
  ImportPreview? _preview;
  List<Project> _projects = [];
  String? _destId;
  String? _error;
  bool _importing = false;
  int _done = 0;
  ImportResult? _result;

  AppServices get _s => context.read<AppServices>();

  @override
  void initState() {
    super.initState();
    _analyze();
  }

  @override
  void dispose() {
    final p = _preview;
    if (p != null) _s.importer.discard(p);
    super.dispose();
  }

  Future<void> _analyze() async {
    try {
      final preview = await _s.importer.analyze(widget.zipPath);
      final projects = (await _s.db.projects()).where((p) => p.status != ProjectStatus.archivado).toList();
      if (!mounted) {
        _s.importer.discard(preview);
        return;
      }
      setState(() {
        _preview = preview;
        _projects = projects;
        _destId = preview.suggestedProjectId ?? preview.manifestProject?.id;
      });
    } catch (e) {
      if (mounted) setState(() => _error = e.toString().replaceFirst('Bad state: ', ''));
    }
  }

  Future<void> _import() async {
    final preview = _preview!;
    setState(() {
      _importing = true;
      _done = 0;
    });
    try {
      final r = await _s.importer.commit(preview, _destId!, onProgress: (d, _) {
        if (mounted) setState(() => _done = d);
      });
      if (mounted) setState(() => _result = r);
    } catch (e) {
      if (mounted) showSnack(context, 'Error al importar: $e', error: true);
    } finally {
      if (mounted) setState(() => _importing = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Importar ZIP')),
      body: _body(),
    );
  }

  Widget _body() {
    if (_error != null) {
      return EmptyState(icon: Icons.error_outline, title: 'No se pudo leer el ZIP', subtitle: _error);
    }
    final preview = _preview;
    if (preview == null) {
      return const Center(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          CircularProgressIndicator(),
          SizedBox(height: 16),
          Text('Descomprimiendo y analizando…'),
        ]),
      );
    }
    if (_result != null) return _resultView(_result!);
    if (preview.candidates.isEmpty) {
      return const EmptyState(icon: Icons.image_not_supported_outlined, title: 'El ZIP no contiene fotos');
    }

    final mp = preview.manifestProject;
    final manifestProjectMissing = mp != null && !_projects.any((p) => p.id == mp.id);
    final options = <DropdownMenuItem<String>>[
      if (manifestProjectMissing)
        DropdownMenuItem(value: mp.id, child: Text('${mp.displayName} (del ZIP)')),
      for (final p in _projects) DropdownMenuItem(value: p.id, child: Text(p.displayName, overflow: TextOverflow.ellipsis)),
    ];
    final differentProject = mp != null && _destId != null && _destId != mp.id;

    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        Card(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(preview.zipName, style: Theme.of(context).textTheme.titleMedium),
                const SizedBox(height: 8),
                Text('${preview.candidates.length} fotos'),
                if (preview.folderNames.isNotEmpty)
                  Text('Subcarpetas: ${preview.folderNames.join(', ')}'),
                if (mp != null) ...[
                  Text('Proyecto de origen: ${mp.displayName}'),
                  if (preview.exportedByName != null) Text('Exportado por: ${preview.exportedByName}'),
                  if (preview.exportedAt != null) Text('Fecha: ${fmtDateTime(preview.exportedAt!)}'),
                ] else
                  const Text('ZIP genérico (no generado por la app): se importarán las imágenes y sus carpetas.'),
              ],
            ),
          ),
        ),
        const SizedBox(height: 16),
        DropdownButtonFormField<String>(
          initialValue: _destId,
          isExpanded: true,
          decoration: const InputDecoration(labelText: 'Importar en el proyecto'),
          items: options,
          onChanged: _importing ? null : (v) => setState(() => _destId = v),
        ),
        if (differentProject)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Text(
              'Atención: el ZIP es de otro proyecto. Las subcarpetas se crearán/emparejarán por nombre.',
              style: TextStyle(color: NcColors.goldSoft),
            ),
          ),
        const SizedBox(height: 8),
        const Text(
          'Las fotos repetidas (misma imagen) se omiten automáticamente. '
          'Si una foto fue modificada después de exportarse, no se importa.',
          style: TextStyle(fontSize: 12),
        ),
        const SizedBox(height: 24),
        if (_importing) ...[
          LinearProgressIndicator(value: _done / preview.candidates.length),
          const SizedBox(height: 8),
          Text('$_done / ${preview.candidates.length}', textAlign: TextAlign.center),
        ] else
          FilledButton.icon(
            onPressed: _destId == null ? null : _import,
            icon: const Icon(Icons.download_done),
            label: const Text('Importar'),
            style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(50)),
          ),
      ],
    );
  }

  Widget _resultView(ImportResult r) {
    return ListView(
      padding: const EdgeInsets.all(24),
      children: [
        Icon(r.errors.isEmpty && r.corrupted == 0 ? Icons.check_circle : Icons.warning_amber,
            size: 72, color: r.errors.isEmpty && r.corrupted == 0 ? NcColors.ok : NcColors.gold),
        const SizedBox(height: 16),
        Text('Importación terminada', textAlign: TextAlign.center, style: Theme.of(context).textTheme.titleLarge),
        const SizedBox(height: 16),
        ListTile(leading: const Icon(Icons.add_photo_alternate), title: Text('${r.imported} fotos importadas')),
        ListTile(leading: const Icon(Icons.content_copy), title: Text('${r.duplicates} duplicadas (omitidas)')),
        if (r.foldersCreated > 0)
          ListTile(leading: const Icon(Icons.create_new_folder), title: Text('${r.foldersCreated} subcarpetas creadas')),
        if (r.corrupted > 0)
          ListTile(
            leading: const Icon(Icons.gpp_bad, color: NcColors.error),
            title: Text('${r.corrupted} alteradas o dañadas (no importadas)'),
          ),
        if (r.errors.isNotEmpty)
          ExpansionTile(
            leading: const Icon(Icons.error_outline, color: NcColors.error),
            title: Text('${r.errors.length} errores'),
            children: [for (final e in r.errors.take(50)) ListTile(dense: true, title: Text(e))],
          ),
        const SizedBox(height: 24),
        FilledButton(onPressed: () => Navigator.pop(context), child: const Text('Listo')),
      ],
    );
  }
}
