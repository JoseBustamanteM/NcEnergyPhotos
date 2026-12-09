import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../models/project.dart';
import '../../services/app_services.dart';
import '../widgets/common.dart';

class ProjectFormScreen extends StatefulWidget {
  const ProjectFormScreen({super.key, this.project});
  final Project? project;

  @override
  State<ProjectFormScreen> createState() => _ProjectFormScreenState();
}

class _ProjectFormScreenState extends State<ProjectFormScreen> {
  final _form = GlobalKey<FormState>();
  late final _code = TextEditingController(text: widget.project?.code);
  late final _name = TextEditingController(text: widget.project?.name);
  late final _client = TextEditingController(text: widget.project?.client);
  late final _location = TextEditingController(text: widget.project?.location);
  late final _desc = TextEditingController(text: widget.project?.description);
  late ProjectStatus _status = widget.project?.status ?? ProjectStatus.activo;
  bool _saving = false;

  bool get _editing => widget.project != null;

  @override
  void dispose() {
    for (final c in [_code, _name, _client, _location, _desc]) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> _save() async {
    if (!_form.currentState!.validate()) return;
    setState(() => _saving = true);
    final photos = context.read<AppServices>().photos;
    try {
      if (_editing) {
        await photos.updateProject(widget.project!.copyWith(
          code: _code.text.trim().toUpperCase(),
          name: _name.text.trim(),
          client: _client.text.trim(),
          location: _location.text.trim(),
          description: _desc.text.trim(),
          status: _status,
        ));
      } else {
        await photos.createProject(
          code: _code.text,
          name: _name.text,
          client: _client.text,
          location: _location.text,
          description: _desc.text,
        );
      }
      if (mounted) Navigator.pop(context, true);
    } catch (e) {
      if (mounted) showSnack(context, e.toString().replaceFirst('Bad state: ', ''), error: true);
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: Text(_editing ? 'Editar proyecto' : 'Nuevo proyecto')),
      body: Form(
        key: _form,
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            TextFormField(
              controller: _code,
              textCapitalization: TextCapitalization.characters,
              decoration: const InputDecoration(labelText: 'Código *', hintText: 'Ej: OT-2026-0153'),
              validator: (v) => (v == null || v.trim().isEmpty) ? 'Obligatorio' : null,
            ),
            const SizedBox(height: 12),
            TextFormField(
              controller: _name,
              textCapitalization: TextCapitalization.sentences,
              decoration: const InputDecoration(labelText: 'Nombre *', hintText: 'Ej: Subestación Norte'),
              validator: (v) => (v == null || v.trim().isEmpty) ? 'Obligatorio' : null,
            ),
            const SizedBox(height: 12),
            TextFormField(
              controller: _client,
              textCapitalization: TextCapitalization.words,
              decoration: const InputDecoration(labelText: 'Cliente / Mandante'),
            ),
            const SizedBox(height: 12),
            TextFormField(
              controller: _location,
              textCapitalization: TextCapitalization.sentences,
              decoration: const InputDecoration(labelText: 'Ubicación / Comuna'),
            ),
            const SizedBox(height: 12),
            TextFormField(
              controller: _desc,
              maxLines: 3,
              textCapitalization: TextCapitalization.sentences,
              decoration: const InputDecoration(labelText: 'Descripción'),
            ),
            if (_editing) ...[
              const SizedBox(height: 16),
              const Text('Estado'),
              const SizedBox(height: 8),
              SegmentedButton<ProjectStatus>(
                segments: [
                  for (final s in ProjectStatus.values) ButtonSegment(value: s, label: Text(s.label)),
                ],
                selected: {_status},
                onSelectionChanged: (v) => setState(() => _status = v.first),
              ),
            ],
            const SizedBox(height: 24),
            FilledButton(
              onPressed: _saving ? null : _save,
              style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(50)),
              child: Text(_editing ? 'Guardar cambios' : 'Crear proyecto'),
            ),
          ],
        ),
      ),
    );
  }
}
