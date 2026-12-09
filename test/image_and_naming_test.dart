import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:nc_energy_photos/services/image_processing.dart';
import 'package:nc_energy_photos/utils/csv.dart';
import 'package:nc_energy_photos/utils/naming.dart';

import 'helpers.dart';

void main() {
  test('safeName limpia caracteres inválidos en Windows y tildes', () {
    expect(safeName('Subestación: Ñuñoa / Norte?'), 'Subestacion_Nunoa_Norte');
    expect(safeName('  '), 'sin_nombre');
    expect(safeName('a<b>c|d*e'), 'abcde');
  });

  test('nombre de foto estándar', () {
    final n = photoFileName(
      projectCode: 'OT-1',
      takenAt: DateTime(2026, 12, 9, 14, 32, 10),
      userName: 'José Muñoz',
      photoId: 'a1b2c3d4-0000-0000-0000-000000000000',
    );
    expect(n, 'OT-1_20261209-143210_jose_munoz_a1b2c3d4.jpg');
  });

  test('CSV escapa ; y comillas', () {
    expect(toCsv([
      ['a;b', 'c"d', 'e']
    ]), '﻿"a;b";"c""d";e\n');
  });

  test('procesar imagen: reduce tamaño, marca de agua y SHA-256', () async {
    final dir = await Directory.systemTemp.createTemp('ncimg_');
    final src = await makeJpeg(dir, 'big.jpg', 7, w: 3000, h: 2000);
    final dst = '${dir.path}/out/final.jpg';
    final r = processImageSync(ProcessRequest(
      srcPath: src,
      dstPath: dst,
      maxDimension: 1280,
      quality: 80,
      watermarkLines: ['OT-1 - Subestación', '09-12-2026 14:32  José'],
    ));
    expect(r.width, 1280);
    expect(r.height, 853);
    expect(r.sha256, hasLength(64));
    expect(await sha256OfFile(dst), r.sha256);
    expect(File('$dst.part').existsSync(), isFalse);
    final out = img.decodeJpg(File(dst).readAsBytesSync())!;
    // La franja inferior de la marca de agua es oscura.
    final px = out.getPixel(out.width - 5, out.height - 5);
    expect(px.r < 120, isTrue);
    await dir.delete(recursive: true);
  });
}
