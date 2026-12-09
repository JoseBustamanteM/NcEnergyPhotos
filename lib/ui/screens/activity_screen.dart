import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../services/app_services.dart';
import '../../utils/format.dart';

/// Registro de auditoría local (lo que se hizo desde este dispositivo).
class ActivityScreen extends StatelessWidget {
  const ActivityScreen({super.key});

  static const _icons = {
    'crear': Icons.add_circle_outline,
    'agregar': Icons.add_a_photo_outlined,
    'editar': Icons.edit_outlined,
    'papelera': Icons.delete_outline,
    'restaurar': Icons.restore,
    'borrar_definitivo': Icons.delete_forever_outlined,
    'exportar': Icons.ios_share,
    'importar': Icons.unarchive_outlined,
    'eliminar': Icons.remove_circle_outline,
    'renombrar': Icons.drive_file_rename_outline,
  };

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Actividad')),
      body: FutureBuilder(
        future: context.read<AppServices>().db.recentAudit(),
        builder: (_, snap) {
          if (!snap.hasData) return const Center(child: CircularProgressIndicator());
          final rows = snap.data!;
          if (rows.isEmpty) return const Center(child: Text('Sin actividad'));
          return ListView.separated(
            itemCount: rows.length,
            separatorBuilder: (_, _) => const Divider(height: 1),
            itemBuilder: (_, i) {
              final r = rows[i];
              final action = r['action'] as String;
              return ListTile(
                dense: true,
                leading: Icon(_icons[action] ?? Icons.info_outline),
                title: Text('${r['user_name']} · $action ${r['entity']}'),
                subtitle: Text([
                  fmtDateTime(DateTime.parse(r['created_at'] as String)),
                  if ((r['details'] as String).isNotEmpty) r['details'] as String,
                ].join('\n')),
                trailing: r['dirty'] == 1 ? const Icon(Icons.cloud_upload_outlined, size: 16) : null,
              );
            },
          );
        },
      ),
    );
  }
}
