// Golden images of the F1.3 label camera flow (ADDENDUM F2), light + dark,
// real fonts. The "photo" is drawn from RECORDED OCR boxes of an F1.0 label
// (each text at the place it was read), so the highlight sits on real
// positions. Regenerate:
//   flutter test --update-goldens test/label_ui_golden_test.dart
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gymbuddy/food_model.dart';
import 'package:gymbuddy/guided_capture.dart';
import 'package:gymbuddy/label_read/label_read.dart';
import 'package:gymbuddy/label_ui/barcode_check.dart';
import 'package:gymbuddy/label_ui/label_review.dart';
import 'package:gymbuddy/label_ui/label_values.dart';
import 'package:gymbuddy/product_store.dart';

import 'label_ui_logic_test.dart' show recordedOcr;
import 'label_ui_widget_test.dart' show openReview, phone, precacheImages, renderCutout, renderLabelPhoto;
import 'today_fakes.dart' show goldenTheme;
import 'today_golden_test.dart' show loadRealFonts;

late Directory tmp;

void main() {
  setUpAll(loadRealFonts);
  setUp(() {
    tmp = Directory.systemTemp.createTempSync('gb_label_g_');
    ProductStore.dirOverride = tmp.path;
  });
  tearDown(() {
    ProductStore.dirOverride = null;
    try {
      tmp.deleteSync(recursive: true);
    } catch (_) {}
  });

  for (final b in Brightness.values) {
    final suffix = b == Brightness.dark ? '_dark' : '';

    testWidgets('review: recorded label, barcode question, energy highlighted (${b.name})', (tester) async {
      phone(tester);
      // F1.0 Coolberg label: the scanner read 034340570480, the label prints 8906144570480
      final ocr = recordedOcr('034340570480_ingredients');
      final file = File('${tmp.path}/label.png');
      file.writeAsBytesSync((await tester.runAsync(() => renderLabelPhoto(ocr)))!);
      final reading = readLabel(ocr.boxes);
      final draft = draftFrom(
        reading,
        mismatch: barcodeMismatch('034340570480', [...reading.lines, ...ocr.boxes.map((x) => x.text)]),
      );
      expect(draft.printedMismatch, '8906144570480');
      await openReview(
        tester,
        draft: draft,
        photos: [ReviewPhoto(file: file, ocr: ocr)],
        scanned: '034340570480',
        theme: goldenTheme(b),
      );
      await precacheImages(tester);
      // scroll past the barcode question to the values and select Energy
      await tester.drag(find.byKey(const ValueKey('label-fields')), const Offset(0, -150));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Energy'));
      await tester.pumpAndSettle();
      await expectLater(find.byType(LabelReviewScreen), matchesGoldenFile('goldens/label_review$suffix.png'));
    }, timeout: const Timeout(Duration(minutes: 2)));

    testWidgets('re-scan: clean product picture on the lookup step (${b.name})', (tester) async {
      phone(tester, h: 760);
      File('${tmp.path}/p.jpg').writeAsBytesSync([0]);
      File('${tmp.path}/p_clean.webp').writeAsBytesSync((await tester.runAsync(renderCutout))!);
      final prod = OffProduct(
        barcode: '8906144570510',
        name: 'Coolberg Cranberry',
        brands: 'Ghodawat',
        kcal100: 36.8,
        carbs100: 9.2,
        protein100: 0,
        fat100: 0,
        more: {'sugars': 9, 'salt': 0.01},
        photos: {'product': 'p.jpg'},
      );
      await tester.pumpWidget(
        MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: goldenTheme(b),
          home: Scaffold(
            body: GuidedCaptureSheet(
              barcode: prod.barcode,
              date: '2026-11-04',
              lookup: (_) async => (status: OffStatus.found, product: prod, origin: LookupOrigin.cache),
            ),
          ),
        ),
      );
      for (var i = 0; i < 40 && find.byKey(const ValueKey('guided-picture')).evaluate().isEmpty; i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
        await tester.pump();
      }
      await precacheImages(tester);
      await tester.pumpAndSettle();
      await expectLater(find.byType(GuidedCaptureSheet), matchesGoldenFile('goldens/label_picture$suffix.png'));
    }, timeout: const Timeout(Duration(minutes: 2)));
  }
}
