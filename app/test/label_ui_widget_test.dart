// F1.3 label camera flow (ADDENDUM F2): the review screen (photo with the
// recognised regions highlighted + editable fields beside it, amber flags,
// barcode question, Skip) and its wiring into the guided capture (read after
// a label photo, one photo for both table and ingredients, nothing-read
// message, clean product picture with a quiet retry). The native side is the
// FakeNativeLabel; files live in a temp products dir.

import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gymbuddy/food_model.dart';
import 'package:gymbuddy/guided_capture.dart';
import 'package:gymbuddy/label_read/label_read.dart';
import 'package:gymbuddy/label_ui/label_review.dart';
import 'package:gymbuddy/label_ui/label_store.dart';
import 'package:gymbuddy/label_ui/label_values.dart';
import 'package:gymbuddy/native/native_label.dart';
import 'package:gymbuddy/product_store.dart';

import 'label_ui_logic_test.dart' show table;
import 'test_support.dart';

/// Phone portrait.
void phone(WidgetTester t, {double h = 780}) {
  t.view.physicalSize = Size(360, h) * 2;
  t.view.devicePixelRatio = 2;
  addTearDown(t.view.reset);
}

/// A "photo" of a label: every OCR box's text drawn where it was read, on a
/// paper-coloured background, at [scale] of the OCR frame (PNG bytes).
Future<List<int>> renderLabelPhoto(OcrResult ocr, {double scale = 0.5}) async {
  final w = (ocr.width * scale).round(), h = (ocr.height * scale).round();
  final rec = ui.PictureRecorder();
  final c = Canvas(rec);
  c.drawRect(Rect.fromLTWH(0, 0, w.toDouble(), h.toDouble()), Paint()..color = const Color(0xFFD8CFB8));
  c.drawRRect(
    RRect.fromRectAndRadius(Rect.fromLTWH(w * 0.04, h * 0.03, w * 0.92, h * 0.94), const Radius.circular(18)),
    Paint()..color = const Color(0xFFF7F3EA),
  );
  for (final b in ocr.boxes) {
    final r = b.bounds;
    final bw = (r[2] - r[0]) * scale, bh = (r[3] - r[1]) * scale;
    if (bw <= 1 || bh <= 1) continue;
    final tp = TextPainter(
      text: TextSpan(
        text: b.text,
        style: TextStyle(fontFamily: 'Roboto', fontSize: bh * 0.78, color: const Color(0xFF2A2622)),
      ),
      textDirection: TextDirection.ltr,
      maxLines: 1,
    )..layout();
    c.save();
    c.translate(r[0] * scale, r[1] * scale);
    c.scale(tp.width > 0 ? bw / tp.width : 1, 1);
    tp.paint(c, Offset.zero);
    c.restore();
  }
  final img = await rec.endRecording().toImage(w, h);
  final data = await img.toByteData(format: ui.ImageByteFormat.png);
  return data!.buffer.asUint8List();
}

/// A transparent PNG standing in for the native cut-out (a bottle with a glow).
Future<List<int>> renderCutout() async {
  const s = 256.0;
  final rec = ui.PictureRecorder();
  final c = Canvas(rec);
  c.drawCircle(
    const Offset(s / 2, s / 2),
    s * 0.36,
    Paint()
      ..color = const Color(0x55FFFFFF)
      ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 18),
  );
  c.drawOval(
    Rect.fromCenter(center: const Offset(s / 2, s * 0.86), width: s * 0.32, height: s * 0.05),
    Paint()
      ..color = const Color(0x66000000)
      ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 6),
  );
  final body = RRect.fromRectAndRadius(Rect.fromLTWH(s * 0.36, s * 0.22, s * 0.28, s * 0.64), const Radius.circular(22));
  c.drawRRect(body, Paint()..color = const Color(0xFF1F7A4D));
  c.drawRect(Rect.fromLTWH(s * 0.44, s * 0.1, s * 0.12, s * 0.14), Paint()..color = const Color(0xFF145233));
  c.drawRect(Rect.fromLTWH(s * 0.36, s * 0.46, s * 0.28, s * 0.16), Paint()..color = const Color(0xFFF2E9D0));
  final img = await rec.endRecording().toImage(s.toInt(), s.toInt());
  final data = await img.toByteData(format: ui.ImageByteFormat.png);
  return data!.buffer.asUint8List();
}

/// Lets the Image.file widgets on screen load for real (goldens). The image
/// cache entries were created in the fake-async zone while building, so
/// awaiting precacheImage inside runAsync would wait forever: alternate real
/// time (file reads, decoding) with frames instead.
Future<void> precacheImages(WidgetTester tester) async {
  for (var i = 0; i < 20; i++) {
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 40)));
    await tester.pump();
  }
}

/// Hosts the review page behind a button; returns a getter for the answer.
Future<({LabelConfirmation? Function() result, bool Function() closed})> openReview(
  WidgetTester tester, {
  required LabelDraft draft,
  required List<ReviewPhoto> photos,
  String scanned = '8906144570510',
  ThemeData? theme,
}) async {
  LabelConfirmation? result;
  var closed = false;
  await tester.pumpWidget(
    MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: theme,
      home: Builder(
        builder: (ctx) => Scaffold(
          body: Center(
            child: TextButton(
              onPressed: () async {
                result = await showLabelReview(ctx, draft: draft, photos: photos, scannedBarcode: scanned);
                closed = true;
              },
              child: const Text('open'),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.text('open'));
  await tester.pumpAndSettle();
  return (result: () => result, closed: () => closed);
}

/// Scrolls the review fields until [key] is built and visible.
Future<void> reveal(WidgetTester tester, String key) async {
  await tester.scrollUntilVisible(
    find.byKey(ValueKey(key)),
    120,
    scrollable: find.descendant(of: find.byKey(const ValueKey('label-fields')), matching: find.byType(Scrollable)).first,
  );
  await tester.pump();
}

late Directory tmp;

OcrResult ocrOf(List<OcrBox> boxes) => OcrResult(width: 600, height: 800, boxes: boxes);

void main() {
  setUp(() {
    tmp = Directory.systemTemp.createTempSync('gb_label_w_');
    ProductStore.dirOverride = tmp.path;
  });
  tearDown(() {
    ProductStore.dirOverride = null;
    try {
      tmp.deleteSync(recursive: true);
    } catch (_) {}
  });

  group('review screen', () {
    final boxes = table(
      [('Energy', '452 kcal'), ('Protein', '6.2 g'), ('Carbohydrate', '60 g'), ('Fat', '20 g')],
      after: ['Ingredients: Wheat flour, sugar, palm oil, INS 330.', 'Contains: wheat'],
    );

    testWidgets('values prefilled, empty stays empty, tap highlights the region', (tester) async {
      phone(tester);
      final draft = draftFrom(readLabel(boxes));
      final photo = ReviewPhoto(file: File('${tmp.path}/none.jpg'), ocr: ocrOf(boxes));
      await openReview(tester, draft: draft, photos: [photo]);
      expect(find.text('Check what was read'), findsOneWidget);
      TextField input(String k) => tester.widget<TextField>(find.byKey(ValueKey('label-input-$k')));
      expect(input('energy_kcal').controller!.text, '452');
      expect(input('protein_g').controller!.text, '6.2');
      // "sugar, ... INS 330" in the ingredients is not 330 g of sugars
      await reveal(tester, 'label-input-total_sugars_g');
      expect(input('total_sugars_g').controller!.text, '');
      await reveal(tester, 'label-input-cholesterol_mg');
      expect(input('cholesterol_mg').controller!.text, '', reason: 'not on the label: empty, not guessed');
      await tester.drag(find.byKey(const ValueKey('label-fields')), const Offset(0, 2000));
      await tester.pumpAndSettle();
      OcrHighlightPainter painter() =>
          tester.widget<CustomPaint>(find.byKey(const ValueKey('label-highlight'))).painter! as OcrHighlightPainter;
      expect(painter().all.length, boxes.length);
      expect(painter().selected, isEmpty);
      await tester.tap(find.byKey(const ValueKey('label-input-protein_g')));
      await tester.pump();
      final sel = painter().selected.map((b) => b.text).toList();
      expect(sel, containsAll(['Protein', '6.2 g']));
      // and the photo zooms onto it
      final zoom = tester.widget<InteractiveViewer>(find.byType(InteractiveViewer)).transformationController!;
      expect(zoom.value.getMaxScaleOnAxis(), greaterThan(1.5));
      // thumb zone: the main action is the big button at the bottom
      final confirm = tester.getRect(find.byKey(const ValueKey('label-confirm')));
      expect(confirm.bottom, greaterThan(700));
      expect(confirm.height, greaterThanOrEqualTo(52));
    });

    testWidgets('the user edits a value: confirmed values + the correction come back', (tester) async {
      phone(tester);
      final draft = draftFrom(readLabel(boxes));
      final r = await openReview(tester, draft: draft, photos: const []);
      await tester.enterText(find.byKey(const ValueKey('label-input-protein_g')), '6.9');
      await reveal(tester, 'label-input-cholesterol_mg');
      await tester.enterText(find.byKey(const ValueKey('label-input-cholesterol_mg')), '5,4');
      await tester.tap(find.byKey(const ValueKey('label-confirm')));
      await tester.pumpAndSettle();
      final c = r.result()!;
      expect(c.values[Nutrient.protein], 6.9);
      expect(c.values[Nutrient.cholesterol], 5.4, reason: 'decimal comma accepted');
      expect(c.values[Nutrient.energyKcal], 452);
      expect(c.ingredientsText, contains('Wheat flour'));
      expect({for (final x in c.corrections) x.key}, {'protein_g', 'cholesterol_mg'});
    });

    testWidgets('values that do not add up are amber, also while typing', (tester) async {
      phone(tester);
      final ok = draftFrom(readLabel(boxes));
      await openReview(tester, draft: ok, photos: const []);
      expect(find.byIcon(Icons.warning_amber_rounded), findsNothing);
      await tester.enterText(find.byKey(const ValueKey('label-input-protein_g')), '62');
      await tester.pump();
      expect(find.byIcon(Icons.warning_amber_rounded), findsWidgets);
      expect(find.text('Does not add up with the other values'), findsWidgets);
    });

    testWidgets('a 6/9 suggestion is offered, not applied', (tester) async {
      phone(tester);
      final base = draftFrom(readLabel(boxes));
      final fields = [
        for (final f in base.fields)
          f.spec.nutrient == Nutrient.protein
              ? DraftField(
                  f.spec,
                  read: const ReadField(value: 6, suggestion: 9, flags: {FieldFlag.possibleDigitConfusion}),
                  value: 6,
                )
              : f,
      ];
      final d = LabelDraft(reading: base.reading, fields: fields, ingredientsText: base.ingredientsText);
      await openReview(tester, draft: d, photos: const []);
      expect(find.text('Could be 9 (6 and 9 look alike)'), findsOneWidget);
      expect(tester.widget<TextField>(find.byKey(const ValueKey('label-input-protein_g'))).controller!.text, '6');
      await tester.tap(find.byKey(const ValueKey('label-suggest-protein_g')));
      await tester.pump();
      expect(tester.widget<TextField>(find.byKey(const ValueKey('label-input-protein_g'))).controller!.text, '9');
    });

    testWidgets('the label shows another barcode: the user picks', (tester) async {
      phone(tester);
      final d = draftFrom(readLabel(boxes), mismatch: '8906144570480');
      final r = await openReview(tester, draft: d, photos: const [], scanned: '034340570480');
      expect(find.byKey(const ValueKey('label-barcode-banner')), findsOneWidget);
      expect(find.textContaining('The label shows 8906144570480'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('barcode-label')));
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('label-confirm')));
      await tester.pumpAndSettle();
      expect(r.result()!.barcodeChoice, '8906144570480');
    });

    testWidgets('Skip changes nothing', (tester) async {
      phone(tester);
      final r = await openReview(tester, draft: draftFrom(readLabel(boxes)), photos: const []);
      await tester.tap(find.byKey(const ValueKey('label-skip')));
      await tester.pumpAndSettle();
      expect(r.closed(), isTrue);
      expect(r.result(), isNull);
    });

    testWidgets('ingredients-only photo: nutrition rows folded until asked', (tester) async {
      phone(tester);
      final only = table(const [], after: ['Ingredients: Water, sugar, barley malt.']);
      final d = draftFrom(readLabel(only));
      expect(d.hasNutrition, isFalse);
      await openReview(tester, draft: d, photos: const []);
      expect(find.byKey(const ValueKey('label-input-protein_g')), findsNothing);
      await tester.tap(find.byKey(const ValueKey('label-show-nutrition')));
      await tester.pump();
      expect(find.byKey(const ValueKey('label-input-protein_g')), findsOneWidget);
    });

    testWidgets('wide screens: photo left, fields right', (tester) async {
      tester.view.physicalSize = const Size(1000, 700) * 2;
      tester.view.devicePixelRatio = 2;
      addTearDown(tester.view.reset);
      final photo = ReviewPhoto(file: File('${tmp.path}/none.jpg'), ocr: ocrOf(boxes));
      await openReview(tester, draft: draftFrom(readLabel(boxes)), photos: [photo]);
      final pic = tester.getRect(find.byKey(const ValueKey('label-highlight')));
      final fields = tester.getRect(find.byKey(const ValueKey('label-fields')));
      expect(pic.right, lessThanOrEqualTo(fields.left + 1));
    });

    testWidgets('Telugu text in the fields does not break the screen', (tester) async {
      phone(tester);
      final te = table([('శక్తి', '452 kcal'), ('Protein', '6.2 g')], after: ['పదార్థాలు: గోధుమ పిండి, చక్కెర']);
      final d = draftFrom(readLabel(te));
      await openReview(tester, draft: d, photos: [ReviewPhoto(file: File('x'), ocr: ocrOf(te))]);
      await reveal(tester, 'label-input-ingredients');
      await tester.enterText(find.byKey(const ValueKey('label-input-ingredients')), 'గోధుమ పిండి, చక్కెర');
      await tester.pump();
      expect(tester.takeException(), isNull);
    });
  });

  group('guided capture wiring', () {
    late FakeNativeLabel native;
    setUp(() {
      native = FakeNativeLabel();
      NativeLabel.current = native;
    });

    Future<void> openSheet(WidgetTester tester, OffProduct p) async {
      phone(tester, h: 800);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: GuidedCaptureSheet(
              barcode: p.barcode,
              date: '2026-11-04',
              lookup: (_) async => (status: OffStatus.found, product: p, origin: LookupOrigin.cache),
            ),
          ),
        ),
      );
      await settleReal(tester, done: () => find.byKey(const ValueKey('guided-status')).evaluate().isNotEmpty);
    }

    Future<void> tapAndWait(WidgetTester tester, Key key, bool Function() done) async {
      await tester.ensureVisible(find.byKey(key));
      await tester.tap(find.byKey(key));
      await settleReal(tester, done: done);
    }

    testWidgets('Read the label on a saved photo: confirmed values fill the product; '
        'ingredients from the same photo skip the ingredients photo', (tester) async {
      File('${tmp.path}/n.jpg').writeAsBytesSync([1, 2, 3]);
      native.ocr = ocrOf(
        table(
          [('Energy', '452 kcal'), ('Protein', '6.2 g'), ('Carbohydrate', '60 g'), ('Fat', '20 g')],
          after: ['Ingredients: Wheat flour, sugar, palm oil.'],
        ),
      );
      final p = OffProduct(barcode: '8906144570510', name: 'Biscuits', kcal100: 400, photos: {'nutrition': 'n.jpg'});
      await openSheet(tester, p);
      await tester.tap(find.byKey(const ValueKey('guided-primary'))); // -> nutrition step
      await tester.pumpAndSettle();
      expect(find.text('Use saved photo'), findsOneWidget);
      await tapAndWait(
        tester,
        const ValueKey('guided-read'),
        () => find.byType(LabelReviewScreen).evaluate().isNotEmpty,
      );
      expect(native.recognized.single, endsWith('n.jpg'));
      await tester.enterText(find.byKey(const ValueKey('label-input-protein_g')), '6.5');
      await tapAndWait(
        tester,
        const ValueKey('label-confirm'),
        // the sheet stops "Reading the label..." once the confirmation is stored
        () =>
            find.byType(LabelReviewScreen).evaluate().isEmpty &&
            find.byKey(const ValueKey('guided-reading')).evaluate().isEmpty,
      );
      // stored on the phone: the user's values are the truth
      final rec = await tester.runAsync(() => LabelStore.load('8906144570510'));
      expect(rec!.confirmedValues['protein_g'], 6.5);
      expect(rec.corrections.single['field'], 'protein_g');
      // next: the ingredients step needs no photo of its own
      await tester.tap(find.byKey(const ValueKey('guided-primary')));
      await tester.pumpAndSettle();
      expect(find.text('Photo of the INGREDIENTS'), findsOneWidget);
      expect(find.byKey(const ValueKey('guided-ingredients-from-label')), findsOneWidget);
      expect(find.text('Next'), findsOneWidget);
      final ing = tester.widget<TextField>(find.byKey(const ValueKey('guided-ingredients')));
      expect(ing.controller!.text, contains('Wheat flour'));
      // back to the lookup values: the confirmed numbers replaced the typed ones
      await tester.tap(find.byKey(const ValueKey('guided-back')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('guided-back')));
      await tester.pumpAndSettle();
      expect(tester.widget<TextField>(find.byKey(const ValueKey('nutrient-kcal'))).controller!.text, '452');
      expect(tester.widget<TextField>(find.byKey(const ValueKey('nutrient-protein'))).controller!.text, '6.5');
    });

    testWidgets('nothing readable: a plain message, no review page', (tester) async {
      File('${tmp.path}/n.jpg').writeAsBytesSync([1]);
      native.ocr = OcrResult.empty;
      await openSheet(tester, OffProduct(barcode: '8906144570510', photos: {'nutrition': 'n.jpg'}));
      await tester.tap(find.byKey(const ValueKey('guided-primary')));
      await tester.pumpAndSettle();
      await tapAndWait(
        tester,
        const ValueKey('guided-read'),
        () => find.byKey(const ValueKey('guided-read-info')).evaluate().isNotEmpty,
      );
      expect(find.byType(LabelReviewScreen), findsNothing);
      expect(find.textContaining('No label text was found'), findsOneWidget);
    });

    testWidgets('the recogniser failing is the same as nothing read (never a crash)', (tester) async {
      File('${tmp.path}/n.jpg').writeAsBytesSync([1]);
      native.recognizeError = StateError('ML Kit missing');
      await openSheet(tester, OffProduct(barcode: '8906144570510', photos: {'nutrition': 'n.jpg'}));
      await tester.tap(find.byKey(const ValueKey('guided-primary')));
      await tester.pumpAndSettle();
      await tapAndWait(
        tester,
        const ValueKey('guided-read'),
        () => find.byKey(const ValueKey('guided-read-info')).evaluate().isNotEmpty,
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('re-scan shows the clean picture; without one, the original + a quiet retry', (tester) async {
      File('${tmp.path}/p.jpg').writeAsBytesSync(await tester.runAsync(renderCutout) ?? const []);
      native
        ..cutoutResult = CutoutStatus.ok
        ..writeCutout = (src, dst) async => File(dst).writeAsBytesSync(File(src).readAsBytesSync());
      await openSheet(tester, OffProduct(barcode: '8906144570510', name: 'Soda', photos: {'product': 'p.jpg'}));
      await settleReal(tester, done: () => find.byKey(const ValueKey('guided-picture')).evaluate().isNotEmpty);
      expect(find.text('Make a clean photo'), findsOneWidget);
      expect(native.cutouts, isEmpty, reason: 'no automatic work on a re-scan');
      await tapAndWait(
        tester,
        const ValueKey('guided-cutout-retry'),
        () => find.byKey(const ValueKey('guided-cutout-retry')).evaluate().isEmpty,
      );
      expect(native.requests, [true], reason: 'Retry asks Play services for the model now');
      expect(File('${tmp.path}/p_clean.webp').existsSync(), isTrue);
      expect(File('${tmp.path}/p.jpg').existsSync(), isTrue, reason: 'original kept');
    });

    testWidgets('model unavailable: the original stays, a plain note, retry offered', (tester) async {
      File('${tmp.path}/p.jpg').writeAsBytesSync(await tester.runAsync(renderCutout) ?? const []);
      native.cutoutResult = CutoutStatus.unavailable;
      await openSheet(tester, OffProduct(barcode: '8906144570510', photos: {'product': 'p.jpg'}));
      await settleReal(tester, done: () => find.byKey(const ValueKey('guided-picture')).evaluate().isNotEmpty);
      await tapAndWait(
        tester,
        const ValueKey('guided-cutout-retry'),
        () => find.byKey(const ValueKey('guided-cutout-note')).evaluate().isNotEmpty,
      );
      expect(find.textContaining('cannot be made on this phone yet'), findsOneWidget);
      expect(find.text('Try the clean photo again'), findsOneWidget);
      expect(File('${tmp.path}/p_clean.webp').existsSync(), isFalse);
    });
  });
}
