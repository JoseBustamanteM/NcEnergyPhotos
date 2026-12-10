import 'dart:convert';
import 'dart:io';

import 'package:archive/archive_io.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nc_energy_photos/models/folder.dart';
import 'package:nc_energy_photos/models/photo.dart';
import 'package:nc_energy_photos/services/export_service.dart';

import 'helpers.dart';

void main() {
  late FakeDevice a; // técnico que saca las fotos
  late FakeDevice b; // otro celular que recibe el ZIP
  late Directory scratch;

  setUp(() async {
    a = await FakeDevice.create('Juan Pérez', userId: 'user-a');
    b = await FakeDevice.create('Ana Soto', userId: 'user-b');
    scratch = await Directory.systemTemp.createTemp('ncsrc_');
  });

  tearDown(() async {
    await a.dispose();
    await b.dispose();
    await scratch.delete(recursive: true);
  });

  test('exporta ZIP con carpeta del proyecto, subcarpetas, CSV y manifest', () async {
    final project = await a.photos.createProject(code: 'ot-001', name: 'Subestación Ñuñoa');
    final tramo = await a.photos.createFolder(project.id, 'Tramo 1');
    await a.photos.addPhoto(
        project: project, sourcePath: await makeJpeg(scratch, '1.jpg', 1), source: PhotoSource.camara);
    await a.photos.addPhoto(
        project: project,
        folder: tramo,
        sourcePath: await makeJpeg(scratch, '2.jpg', 2),
        source: PhotoSource.camara,
        note: 'Poste; con "daño"',
        tags: ['Poste', 'Daño']);

    final result = await a.exporter.exportProject(project.id);
    expect(result.photoCount, 2);
    expect(result.file.path, endsWith('.zip'));

    final archive = ZipDecoder().decodeStream(InputFileStream(result.file.path));
    final names = archive.files.map((f) => f.name).toList();
    // Las fotos de la raíz van directo en la carpeta del proyecto.
    expect(names.any((n) => RegExp(r'^OT-001_Subestacion_Nunoa/[^/]+\.jpg$').hasMatch(n)), isTrue,
        reason: '$names');
    expect(names.any((n) => n.startsWith('OT-001_Subestacion_Nunoa/Tramo_1/')), isTrue);
    expect(names, contains('OT-001_Subestacion_Nunoa/$kCsvFileName'));
    expect(names, contains('OT-001_Subestacion_Nunoa/$kManifestFileName'));

    final csv = utf8.decode(archive.findFile('OT-001_Subestacion_Nunoa/$kCsvFileName')!.readBytes()!);
    expect(csv, contains('"Poste; con ""daño"""'));

    // El proyecto queda marcado como exportado: 0 pendientes.
    final stats = (await a.db.projectStats())[project.id]!;
    expect(stats.unexportedCount, 0);
  });

  test('importar en OTRO celular el mismo proyecto conserva ids y subcarpetas, y no duplica', () async {
    final project = await a.photos.createProject(code: 'OT-002', name: 'Línea Sur');
    final f1 = await a.photos.createFolder(project.id, 'Poste 15');
    final p1 = await a.photos.addPhoto(
        project: project, folder: f1, sourcePath: await makeJpeg(scratch, '1.jpg', 11), source: PhotoSource.camara);
    final p2 = await a.photos.addPhoto(
        project: project, sourcePath: await makeJpeg(scratch, '2.jpg', 12), source: PhotoSource.camara);
    final zip = (await a.exporter.exportProject(project.id)).file;

    final preview = await b.importer.analyze(zip.path);
    expect(preview.hasManifest, isTrue);
    expect(preview.candidates, hasLength(2));
    expect(preview.manifestProject!.id, project.id);
    expect(preview.exportedByName, 'Juan Pérez');

    final r = await b.importer.commit(preview, project.id);
    expect(r.imported, 2);
    expect(r.duplicates, 0);
    await b.importer.discard(preview);

    // Mismo proyecto, mismos ids de fotos y subcarpeta, archivo presente.
    expect((await b.db.project(project.id))!.code, 'OT-002');
    final bp1 = (await b.db.photo(p1.id))!;
    expect(bp1.folderId, f1.id);
    expect(bp1.authorName, 'Juan Pérez');
    expect(b.photos.fileOf(bp1).existsSync(), isTrue);
    expect((await b.db.photo(p2.id))!.folderId, isNull);
    expect((await b.db.folder(f1.id))!.name, 'Poste 15');

    // Importar el mismo ZIP de nuevo: todo duplicado.
    final again = await b.importer.analyze(zip.path);
    final r2 = await b.importer.commit(again, project.id);
    expect(r2.imported, 0);
    expect(r2.duplicates, 2);
    await b.importer.discard(again);
  });

  test('importar en un proyecto DISTINTO empareja subcarpetas por nombre', () async {
    final src = await a.photos.createProject(code: 'OT-003', name: 'Origen');
    final f = await a.photos.createFolder(src.id, 'Medidores');
    await a.photos.addPhoto(
        project: src, folder: f, sourcePath: await makeJpeg(scratch, '1.jpg', 21), source: PhotoSource.camara);
    final zip = (await a.exporter.exportProject(src.id)).file;

    final dest = await b.photos.createProject(code: 'OT-900', name: 'Destino');
    final existing = await b.photos.createFolder(dest.id, 'medidores'); // distinto uso de mayúsculas
    final preview = await b.importer.analyze(zip.path);
    final r = await b.importer.commit(preview, dest.id);
    expect(r.imported, 1);
    expect(r.foldersCreated, 0);
    final photos = await b.db.photos(dest.id);
    expect(photos.single.folderId, existing.id);
    expect(photos.single.source, PhotoSource.importado);
    expect(photos.single.dirty, isTrue); // se sube como foto nueva
  });

  test('una foto alterada después de exportar no se importa', () async {
    final project = await a.photos.createProject(code: 'OT-004', name: 'Integridad');
    await a.photos.addPhoto(
        project: project, sourcePath: await makeJpeg(scratch, '1.jpg', 31), source: PhotoSource.camara);
    await a.photos.addPhoto(
        project: project, sourcePath: await makeJpeg(scratch, '2.jpg', 32), source: PhotoSource.camara);
    final zip = (await a.exporter.exportProject(project.id)).file;

    final preview = await b.importer.analyze(zip.path);
    await File(preview.candidates.first.absPath).writeAsBytes([1, 2, 3], mode: FileMode.append);
    final r = await b.importer.commit(preview, project.id);
    expect(r.corrupted, 1);
    expect(r.imported, 1);
  });

  test('ZIP genérico (sin manifest) usa las carpetas como subcarpetas', () async {
    final dir = await Directory('${scratch.path}/Fotos_obra/Tablero').create(recursive: true);
    await makeJpeg(dir, 'a.jpg', 41);
    await makeJpeg(Directory('${scratch.path}/Fotos_obra'), 'b.jpg', 42);
    final enc = ZipFileEncoder();
    final zipPath = '${scratch.parent.path}/generico_${DateTime.now().microsecondsSinceEpoch}.zip';
    enc.create(zipPath);
    await enc.addDirectory(Directory('${scratch.path}/Fotos_obra'));
    await enc.close();

    final dest = await b.photos.createProject(code: 'OT-005', name: 'Genérico');
    final preview = await b.importer.analyze(zipPath);
    expect(preview.hasManifest, isFalse);
    expect(preview.folderNames, {'Tablero'});
    final r = await b.importer.commit(preview, dest.id);
    expect(r.imported, 2);
    expect((await b.db.folders(dest.id)).single.name, 'Tablero');
    await File(zipPath).delete();
  });

  test('papelera: restaurar y borrar definitivo', () async {
    final project = await a.photos.createProject(code: 'OT-006', name: 'Papelera');
    final ph = await a.photos.addPhoto(
        project: project, sourcePath: await makeJpeg(scratch, '1.jpg', 51), source: PhotoSource.camara);
    await a.photos.moveToTrash([ph]);
    expect(await a.db.photos(project.id), isEmpty);
    expect(await a.db.trash(), hasLength(1));
    await a.photos.restore((await a.db.trash()).single);
    expect(await a.db.photos(project.id), hasLength(1));

    final again = (await a.db.photos(project.id)).single;
    await a.photos.moveToTrash([again]);
    await a.photos.purge((await a.db.trash()).single);
    expect(await a.db.trash(), isEmpty);
    expect(a.photos.fileOf(ph).existsSync(), isFalse);
  });

  test('subcarpetas anidadas: exportar e importar conserva la jerarquía', () async {
    final src = await a.photos.createProject(code: 'OT-010', name: 'Anidado');
    final tramo = await a.photos.createFolder(src.id, 'Tramo 1');
    final poste = await a.photos.createFolder(src.id, 'Poste 15', parentId: tramo.id);
    await a.photos.addPhoto(
        project: src, folder: poste, sourcePath: await makeJpeg(scratch, '1.jpg', 61), source: PhotoSource.camara);
    final zip = (await a.exporter.exportProject(src.id)).file;

    final names = ZipDecoder().decodeStream(InputFileStream(zip.path)).files.map((f) => f.name);
    expect(names.any((n) => n.startsWith('OT-010_Anidado/Tramo_1/Poste_15/')), isTrue, reason: '$names');

    // Mismo proyecto en otro celular: mismos ids y misma jerarquía.
    final same = await b.importer.analyze(zip.path);
    expect(same.folderNames, {'Tramo 1 / Poste 15'});
    await b.importer.commit(same, src.id);
    expect((await b.db.folder(poste.id))!.parentId, tramo.id);
    await b.importer.discard(same);

    // Proyecto distinto: crea la ruta por nombre.
    final dest = await b.photos.createProject(code: 'OT-910', name: 'Destino');
    final other = await b.importer.analyze(zip.path);
    final r = await b.importer.commit(other, dest.id);
    expect(r.foldersCreated, 2);
    final tree = FolderTree(await b.db.folders(dest.id));
    final photo = (await b.db.photos(dest.id)).single;
    expect(tree.pathName(photo.folderId), 'Tramo 1 / Poste 15');
  });

  test('ZIP genérico con carpetas anidadas crea subcarpetas', () async {
    final base = '${scratch.path}/Obra';
    await Directory('$base/Tablero/Interior').create(recursive: true);
    await makeJpeg(Directory('$base/Tablero/Interior'), 'a.jpg', 71);
    await makeJpeg(Directory(base), 'b.jpg', 72);
    final zipPath = '${scratch.parent.path}/anidado_${DateTime.now().microsecondsSinceEpoch}.zip';
    final enc = ZipFileEncoder()..create(zipPath);
    await enc.addDirectory(Directory(base));
    await enc.close();

    final dest = await b.photos.createProject(code: 'OT-011', name: 'Genérico anidado');
    final preview = await b.importer.analyze(zipPath);
    await b.importer.commit(preview, dest.id);
    final tree = FolderTree(await b.db.folders(dest.id));
    final photos = await b.db.photos(dest.id);
    expect(photos.map((p) => p.folderId == null ? '(raíz)' : tree.pathName(p.folderId)).toSet(),
        {'(raíz)', 'Tablero / Interior'});
    await File(zipPath).delete();
  });

  test('eliminar carpeta conservando fotos las sube a la carpeta padre', () async {
    final project = await a.photos.createProject(code: 'OT-012', name: 'Borrar carpeta');
    final padre = await a.photos.createFolder(project.id, 'Padre');
    final hija = await a.photos.createFolder(project.id, 'Hija', parentId: padre.id);
    final nieta = await a.photos.createFolder(project.id, 'Nieta', parentId: hija.id);
    final ph = await a.photos.addPhoto(
        project: project, folder: hija, sourcePath: await makeJpeg(scratch, '1.jpg', 81), source: PhotoSource.camara);

    final trashed = await a.photos.deleteFolder(hija);
    expect(trashed, 0);
    expect((await a.db.photo(ph.id))!.folderId, padre.id);
    expect((await a.db.folder(nieta.id))!.parentId, padre.id);
    expect(await a.db.trash(), isEmpty);
  });

  test('eliminar carpeta con su contenido manda todo a la papelera', () async {
    final project = await a.photos.createProject(code: 'OT-013', name: 'Borrar todo');
    final padre = await a.photos.createFolder(project.id, 'Padre');
    final hija = await a.photos.createFolder(project.id, 'Hija', parentId: padre.id);
    await a.photos.addPhoto(
        project: project, folder: padre, sourcePath: await makeJpeg(scratch, '1.jpg', 91), source: PhotoSource.camara);
    await a.photos.addPhoto(
        project: project, folder: hija, sourcePath: await makeJpeg(scratch, '2.jpg', 92), source: PhotoSource.camara);
    final raiz = await a.photos.addPhoto(
        project: project, sourcePath: await makeJpeg(scratch, '3.jpg', 93), source: PhotoSource.camara);

    final trashed = await a.photos.deleteFolder(padre, withContents: true);
    expect(trashed, 2);
    expect(await a.db.folders(project.id), isEmpty);
    expect((await a.db.photos(project.id)).single.id, raiz.id);
    expect(await a.db.trash(), hasLength(2));
  });

  test('eliminar proyecto manda sus fotos a la papelera; solo admin restaura', () async {
    final project = await a.photos.createProject(code: 'OT-014', name: 'Proyecto borrado');
    final f = await a.photos.createFolder(project.id, 'Carpeta');
    await a.photos.addPhoto(
        project: project, folder: f, sourcePath: await makeJpeg(scratch, '1.jpg', 95), source: PhotoSource.camara);
    await a.photos.addPhoto(
        project: project, sourcePath: await makeJpeg(scratch, '2.jpg', 96), source: PhotoSource.camara);

    final n = await a.photos.deleteProject(project);
    expect(n, 2);
    final trash = await a.db.trash();
    expect(trash, hasLength(2));
    // Las fotos siguen en el teléfono hasta vaciar la papelera.
    expect(trash.every((p) => a.photos.fileOf(p).existsSync()), isTrue);

    await expectLater(a.photos.restore(trash.first), throwsStateError);
    await a.photos.restore(trash.first, isAdmin: true);
    expect((await a.db.project(project.id))!.deletedAt, isNull);
    expect(await a.db.photos(project.id), hasLength(1));
  });
}
