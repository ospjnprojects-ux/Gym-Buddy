// F1.3 (ADDENDUM F2): what stays on the phone. The label store (reading +
// the user's confirmed values + corrections; a JSON file per barcode next to
// the photos, no DB migration), the clean product photo next to the original
// (made through the fake native side), and the clean-up rules.

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:gymbuddy/label_read/label_read.dart';
import 'package:gymbuddy/label_ui/label_store.dart';
import 'package:gymbuddy/label_ui/label_values.dart';
import 'package:gymbuddy/label_ui/product_image.dart';
import 'package:gymbuddy/native/native_label.dart';
import 'package:gymbuddy/product_store.dart';

import 'label_ui_logic_test.dart' show table;

late Directory tmp;

void main() {
  setUp(() {
    tmp = Directory.systemTemp.createTempSync('gb_label_ui_');
    ProductStore.dirOverride = tmp.path;
  });
  tearDown(() {
    ProductStore.dirOverride = null;
    try {
      tmp.deleteSync(recursive: true);
    } catch (_) {}
  });

  group('label store', () {
    test('reading and confirmation round-trip; corrections are recorded', () async {
      final d = draftFrom(readLabel(table([('Energy', '452 kcal'), ('Protein', '6.2 g'), ('Fat', '20 g')])));
      await LabelStore.saveReading('8906144570510', d, photos: ['n.jpg']);
      final values = {for (final f in d.fields) f.spec.nutrient: f.value}..[Nutrient.protein] = 6.9;
      await LabelStore.saveConfirmation(
        '8906144570510',
        LabelConfirmation(values: values, servingG: 30, corrections: correctionsOf(d, values)),
      );
      final r = (await LabelStore.load('8906144570510'))!;
      expect(r.read['photos'], ['n.jpg']);
      expect(r.read['engine'], labelEngine);
      expect((r.read['values'] as Map)['protein_g'], 6.2);
      expect(r.confirmedValues['protein_g'], 6.9);
      expect(r.confirmedValues['cholesterol_mg'], isNull);
      expect(r.confirmed['serving_g'], 30);
      expect(r.corrections.single['field'], 'protein_g');
      expect(r.corrections.single['read'], 6.2);
      expect(r.corrections.single['confirmed'], 6.9);
      // it is a plain file next to the photos
      expect(File('${tmp.path}/8906144570510.label.json').existsSync(), isTrue);
    });

    test('found under the other spelling (UPC-A = EAN-13 with 0)', () async {
      await LabelStore.saveCutoutState('034340570480', 'p.jpg', 'ok');
      expect((await LabelStore.load('0034340570480'))?.cutout['state'], 'ok');
    });

    test('unknown keys from a newer app survive a write; corrupt files read as none', () async {
      File('${tmp.path}/1.label.json').writeAsStringSync(
        jsonEncode({'v': 2, 'barcode': '1', 'future': {'x': 1}, 'cutout': {'state': 'poor'}}),
      );
      await LabelStore.saveCutoutState('1', 'p.jpg', 'ok');
      final j = jsonDecode(File('${tmp.path}/1.label.json').readAsStringSync()) as Map;
      expect(j['future'], {'x': 1});
      expect(j['cutout']['state'], 'ok');
      File('${tmp.path}/2.label.json').writeAsStringSync('{not json');
      expect(await LabelStore.load('2'), isNull);
      // and a new save over a corrupt file works
      await LabelStore.saveCutoutState('2', 'p.jpg', 'poor');
      expect((await LabelStore.load('2'))!.cutout['state'], 'poor');
    });

    test('corrections are capped (oldest dropped)', () async {
      for (var i = 0; i < 70; i++) {
        await LabelStore.saveConfirmation(
          '3',
          LabelConfirmation(
            values: const {},
            corrections: [(key: 'fat_g', read: i.toDouble(), confirmed: i + 1.0)],
          ),
        );
      }
      final r = (await LabelStore.load('3'))!;
      expect(r.corrections.length, 60);
      expect(r.corrections.first['read'], 10.0);
    });

    test('barcode choice is recorded with both numbers', () async {
      await LabelStore.saveConfirmation(
        '8906144570480',
        LabelConfirmation(values: const {}, barcodeChoice: '8906144570480'),
        scanned: '034340570480',
        printed: '8906144570480',
      );
      final r = (await LabelStore.load('8906144570480'))!;
      expect(r.barcodeCheck['choice'], 'label');
      expect(r.barcodeCheck['scanned'], '034340570480');
      expect(r.barcodeCheck['printed'], '8906144570480');
    });
  });

  group('clean product photo', () {
    late FakeNativeLabel native;
    setUp(() {
      native = FakeNativeLabel();
      NativeLabel.current = native;
      ProductImages.resetForTests();
    });

    File photo(String name) => File('${tmp.path}/$name')..writeAsBytesSync([1, 2, 3]);

    test('made next to the original as WebP; the original is kept', () async {
      photo('b_product_1.jpg');
      native
        ..cutoutResult = CutoutStatus.ok
        ..writeCutout = (src, dst) async => File(dst).writeAsBytesSync([9]);
      var bumps = 0;
      void l() => bumps++;
      ProductImages.changes.addListener(l);
      addTearDown(() => ProductImages.changes.removeListener(l));
      expect(await ProductImages.cutout('b', 'b_product_1.jpg'), CutoutStatus.ok);
      expect(native.cutouts.single.$1, endsWith('b_product_1.jpg'));
      expect(native.cutouts.single.$2, endsWith('b_product_1_clean.webp'));
      expect(File('${tmp.path}/b_product_1.jpg').existsSync(), isTrue);
      final pic = await ProductImages.pictureForPhoto('b_product_1.jpg');
      expect(pic!.clean, isTrue);
      expect(pic.file.path, endsWith('_clean.webp'));
      expect((await LabelStore.load('b'))!.cutout['state'], 'ok');
      expect(bumps, 1);
    });

    test('model missing: original kept, Play services asked quietly (idle), retry asks now', () async {
      photo('b_product_2.jpg');
      native.cutoutResult = CutoutStatus.unavailable;
      expect(await ProductImages.cutout('b', 'b_product_2.jpg'), CutoutStatus.unavailable);
      expect(native.requests, [false], reason: 'deferred download, no prompt');
      final pic = await ProductImages.pictureForPhoto('b_product_2.jpg');
      expect(pic!.clean, isFalse);
      expect((await LabelStore.load('b'))!.cutout['state'], 'unavailable');
      // the user's Retry
      await ProductImages.cutout('b', 'b_product_2.jpg', urgent: true);
      expect(native.requests, [false, true]);
    });

    test('poor mask and native errors fall back to the original', () async {
      photo('b_product_3.jpg');
      native.cutoutResult = CutoutStatus.poor;
      expect(await ProductImages.cutout('b', 'b_product_3.jpg'), CutoutStatus.poor);
      expect((await ProductImages.pictureForPhoto('b_product_3.jpg'))!.clean, isFalse);
      expect(await ProductImages.cutout('b', 'missing.jpg'), CutoutStatus.failed);
      expect(native.cutouts.length, 1, reason: 'no source photo: native side not called');
    });

    test('photo discarded while the cut-out ran: the cut-out is deleted too', () async {
      final src = photo('b_product_4.jpg');
      native
        ..cutoutResult = CutoutStatus.ok
        ..writeCutout = (s, dst) async {
          File(dst).writeAsBytesSync([9]);
          src.deleteSync(); // Cancel / Retake meanwhile
        };
      expect(await ProductImages.cutout('b', 'b_product_4.jpg'), CutoutStatus.failed);
      expect(File('${tmp.path}/b_product_4_clean.webp').existsSync(), isFalse);
    });

    test('deleting a photo deletes its clean cut-out', () async {
      photo('b_product_5.jpg');
      photo('b_product_5_clean.webp');
      await ProductStore.deletePhotos(['b_product_5.jpg']);
      expect(File('${tmp.path}/b_product_5.jpg').existsSync(), isFalse);
      expect(File('${tmp.path}/b_product_5_clean.webp').existsSync(), isFalse);
    });

    test('one cut-out per photo at a time', () async {
      photo('b_product_6.jpg');
      native.cutoutResult = CutoutStatus.poor;
      final a = ProductImages.cutout('b', 'b_product_6.jpg');
      final b = ProductImages.cutout('b', 'b_product_6.jpg');
      expect(identical(a, b), isTrue);
      await a;
      expect(native.cutouts.length, 1);
    });

    test('no product photo: no picture', () async {
      expect(await ProductImages.pictureForPhoto(null), isNull);
      expect(await ProductImages.pictureForPhoto('gone.jpg'), isNull);
      expect(ProductImages.cached('x'), isNull);
    });
  });
}
