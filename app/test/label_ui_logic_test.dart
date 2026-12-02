// F1.3 label camera flow (ADDENDUM F2): pure logic. Barcode check digits and
// UPC-A = EAN-13 with a leading 0, the printed number under the bars, the
// two-read scanner vote, OCR channel parsing, reading -> editable draft ->
// confirmed product facts, live self-checks, the guided-flow additions, and
// Telugu text that must not crash anything.

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:gymbuddy/food_model.dart';
import 'package:gymbuddy/guided_flow.dart';
import 'package:gymbuddy/label_read/label_read.dart';
import 'package:gymbuddy/label_ui/barcode_check.dart';
import 'package:gymbuddy/label_ui/label_values.dart';
import 'package:gymbuddy/native/native_label.dart';
import 'package:gymbuddy/product_store.dart' show barcodeAlias, cleanPhotoName;

const fixtureDir = 'test/fixtures/label_ocr';

/// Recorded OCR of one F1.0 label photo (RapidOCR boxes; same shape as ML Kit lines).
OcrResult recordedOcr(String photo) {
  final j = jsonDecode(File('$fixtureDir/$photo.json').readAsStringSync()) as Map<String, dynamic>;
  final size = (j['size'] as List).cast<num>();
  return OcrResult(width: size[0].toInt(), height: size[1].toInt(), boxes: OcrBox.fromRapidOcrJson(j));
}

var _id = 0;
OcrBox box(String text, double x, double y, {double? w, double conf = 0.97}) => OcrBox.fromRect(
  id: _id++,
  text: text,
  left: x,
  top: y,
  right: x + (w ?? text.length * 10.0),
  bottom: y + 20,
  confidence: conf,
);

/// A simple two-column table (label at x=20, value at x=300) plus extra lines.
List<OcrBox> table(List<(String, String)> rows, {List<String> after = const []}) {
  _id = 0;
  return [
    box('Nutrition Information per 100 g', 20, 0),
    for (var i = 0; i < rows.length; i++) ...[
      box(rows[i].$1, 20, 30.0 + 30 * i),
      box(rows[i].$2, 300, 30.0 + 30 * i),
    ],
    for (var i = 0; i < after.length; i++) box(after[i], 20, 40.0 + 30 * (rows.length + i)),
  ];
}

void main() {
  group('barcode check digits', () {
    test('valid GS1 numbers, including the F1.0 pair', () {
      expect(gs1Valid('8906144570480'), isTrue); // printed EAN-13
      expect(gs1Valid('034340570480'), isTrue); // the mis-scan: also a valid UPC-A
      expect(gs1Valid('8906144570510'), isTrue);
      expect(gs1Valid('8904089996464'), isTrue);
      expect(gs1Valid('96385074'), isTrue); // EAN-8
      expect(gs1Valid('8906144570481'), isFalse); // wrong check digit
      expect(gs1Valid('89061445704a0'), isFalse);
      expect(gs1Valid('12345'), isFalse);
    });

    test('UPC-E expands to UPC-A and validates through it', () {
      expect(upcEToA('04252614'), '042100005264');
      expect(validProductBarcode('04252614'), isTrue);
      expect(validProductBarcode('04252615'), isFalse);
      expect(upcEToA('24252614'), isNull); // number system must be 0 or 1
    });

    test('UPC-A (12) = EAN-13 with a leading 0', () {
      expect(barcodeAliases('034340570480'), ['0034340570480']);
      expect(barcodeAliases('0034340570480'), ['034340570480']);
      expect(barcodeAliases('8906144570480'), isEmpty);
      expect(sameBarcode('034340570480', '0034340570480'), isTrue);
      expect(sameBarcode('034340570480', '8906144570480'), isFalse);
      // product_store's copy of the rule agrees
      expect(barcodeAlias('034340570480'), '0034340570480');
      expect(barcodeAlias('0034340570480'), '034340570480');
      expect(barcodeAlias('8906144570480'), isNull);
    });

    test('printed number under the bars, also as split OCR groups', () {
      expect(printedBarcodes(['8906144|5704807']), ['8906144570480']);
      expect(printedBarcodes(['8 906144 570480']), ['8906144570480']);
      expect(printedBarcodes(['Protein 5.4 g', 'Energy 452 kcal']), isEmpty);
      // licence / batch / phone lines are never taken for the product number
      expect(printedBarcodes(['FSSAI Lic. No. 8906144570480']), isEmpty);
      expect(printedBarcodes(['Customer care 8906144570480']), isEmpty);
      // longest first
      expect(printedBarcodes(['96385074', '8906144570480']).first, '8906144570480');
    });

    test('mismatch: the label shows another number than the scanner read', () {
      final lines = recordedOcr('034340570480_ingredients').boxes.map((b) => b.text);
      expect(barcodeMismatch('034340570480', lines), '8906144570480');
      expect(barcodeMismatch('8906144570480', lines), isNull);
      expect(barcodeMismatch('8906144570480', const ['no numbers here']), isNull);
    });

    test('scanner vote: a number counts after two reads; bad check digits never', () {
      final v = ScanVote();
      expect(v.add('034340570480'), isNull);
      expect(v.add('8906144570480'), isNull);
      expect(v.add('8906144570481'), isNull); // invalid, ignored
      expect(v.add('8906144570480'), '8906144570480');
      final w = ScanVote();
      expect(w.add('034340570480'), isNull);
      // the same product in its other spelling counts as the same number
      expect(w.add('0034340570480'), '034340570480');
      expect(ScanVote(needed: 1).add(' 96385074 '), '96385074');
    });
  });

  group('OCR channel answer', () {
    test('lines with 4 points become boxes; junk is skipped', () {
      final r = OcrResult.fromChannel({
        'width': 1200,
        'height': 1600,
        'lines': [
          {'text': 'Protein 5.4 g', 'points': [10, 20, 200, 20, 200, 50, 10, 50], 'confidence': 0.9, 'angle': 0.0},
          {'text': 'Energy', 'points': [10, 60, 100, 60, 100, 90, 10, 90], 'confidence': 0.0},
          {'text': '', 'points': [0, 0, 1, 0, 1, 1, 0, 1]},
          {'text': 'short', 'points': [1, 2, 3]},
          {'text': 'bad', 'points': [1, 2, 3, 4, 5, 6, 7, 'x']},
          'nonsense',
        ],
      });
      expect(r.width, 1200);
      expect(r.height, 1600);
      expect(r.boxes.map((b) => b.text), ['Protein 5.4 g', 'Energy']);
      expect(r.boxes[0].confidence, closeTo(0.9, 1e-9));
      expect(r.boxes[1].confidence, isNull); // 0 = the engine gave none
      expect(r.boxes[0].bounds, [10, 20, 200, 50]);
      expect(OcrResult.fromChannel(null).isEmpty, isTrue);
      expect(OcrResult.fromChannel({'lines': 'x'}).isEmpty, isTrue);
    });

    test('status strings', () {
      expect(SegmenterStatus.parse('ready'), SegmenterStatus.ready);
      expect(SegmenterStatus.parse('requested'), SegmenterStatus.missing);
      expect(SegmenterStatus.parse(null), SegmenterStatus.unavailable);
      expect(CutoutStatus.parse('ok'), CutoutStatus.ok);
      expect(CutoutStatus.parse('poor'), CutoutStatus.poor);
      expect(CutoutStatus.parse('weird'), CutoutStatus.failed);
    });
  });

  group('reading -> draft -> confirmed product', () {
    test('recorded label: values prefilled with their source boxes, ingredients read', () {
      final r = readLabel(recordedOcr('8904089996464_nutrition').boxes);
      final d = draftFrom(r);
      expect(d.hasNutrition, isTrue);
      expect(d.hasIngredients, isTrue, reason: 'one photo holds both the table and the ingredients');
      // curd pouch: the energy line is never detected (F1.0); fat is read
      expect(d.field(Nutrient.energyKcal).value, isNull, reason: 'unreadable stays empty');
      final fat = d.field(Nutrient.fat);
      expect(fat.value, 1.8);
      expect(fat.read!.sources, isNotEmpty, reason: 'the screen highlights where it was read');
      expect(d.reading.allergens, contains('milk'));
      expect(d.fields.length, labelFields.length);
    });

    test('unreadable stays empty; per-serving column fills per 100 g with a note', () {
      _id = 0;
      final boxes = [
        box('Nutrition Information', 20, 0),
        box('Serving size 40 g', 20, 30),
        box('Per serving', 300, 60),
        box('Energy', 20, 90),
        box('180 kcal', 300, 90),
        box('Protein', 20, 120),
        box('8 g', 300, 120),
        box('Carbohydrate', 20, 150),
        box('24 g', 300, 150),
        box('Fat', 20, 180),
        box('5.6 g', 300, 180),
      ];
      final r = readLabel(boxes);
      final d = draftFrom(r);
      expect(d.servingG, 40);
      final p = d.field(Nutrient.protein);
      expect(p.value, 20, reason: '8 g per 40 g serving = 20 g per 100 g');
      expect(p.notes, contains(DraftNote.fromServing));
      expect(fieldReasons(p), contains('Worked out from the per-serving column'));
      expect(d.field(Nutrient.cholesterol).value, isNull);
      expect(d.field(Nutrient.calcium).read, isNull);
    });

    test('a number inside the ingredient list is not a nutrient; checks redone on what is shown', () {
      final r = readLabel(
        table(
          [('Energy', '452 kcal'), ('Protein', '6.2 g'), ('Carbohydrate', '60 g'), ('Fat', '20 g')],
          after: ['Ingredients: Wheat flour, sugar, palm oil, INS 330.'],
        ),
      );
      // D2-C 7: readLabel itself no longer takes "sugar ... INS 330" for total
      // sugars (F1.1 did); the draft filter below stays as a second guard
      expect(r.nutrition.value(Nutrient.totalSugars), isNull);
      final d = draftFrom(r);
      expect(d.field(Nutrient.totalSugars).value, isNull);
      expect(d.field(Nutrient.totalSugars).read, isNull);
      expect(fieldSuspect(d.field(Nutrient.carbohydrate)), isFalse, reason: 'no longer compared with 330');
      expect(d.ingredientsText, contains('INS 330'));
    });

    test('suspicious values get plain reasons', () {
      final f = DraftField(
        labelFields.firstWhere((s) => s.nutrient == Nutrient.protein),
        read: const ReadField(
          value: 5.8,
          readValue: 58,
          suggestion: 9,
          flags: {FieldFlag.decimalRepaired, FieldFlag.possibleDigitConfusion, FieldFlag.failsCheck},
        ),
        value: 5.8,
      );
      expect(fieldSuspect(f), isTrue);
      final why = fieldReasons(f);
      expect(why, contains('Does not add up with the other values'));
      expect(why, contains('Read as 58; a lost decimal point was put back'));
      expect(why, contains('Could be 9 (6 and 9 look alike)'));
      final conflict = DraftField(
        labelFields.first,
        read: const ReadField<double>.empty(flags: {FieldFlag.conflict}, alternatives: [452, 425]),
      );
      expect(fieldSuspect(conflict), isTrue);
      expect(fieldReasons(conflict).single, 'The photos disagree (452 or 425); left empty');
      final clean = DraftField(labelFields.first, read: const ReadField(value: 452, confidence: 0.95), value: 452);
      expect(fieldSuspect(clean), isFalse);
      expect(fieldReasons(clean), isEmpty);
    });

    test('live checks flag the values the user types that do not add up', () {
      expect(
        liveCheckFailures({
          Nutrient.energyKcal: 452,
          Nutrient.protein: 6,
          Nutrient.carbohydrate: 60,
          Nutrient.fat: 20,
        }),
        isEmpty,
      );
      final bad = liveCheckFailures({
        Nutrient.energyKcal: 452,
        Nutrient.protein: 60, // typo
        Nutrient.carbohydrate: 60,
        Nutrient.fat: 20,
        Nutrient.totalSugars: 70, // more sugar than carbohydrate
      });
      expect(bad, containsAll([Nutrient.protein, Nutrient.totalSugars, Nutrient.carbohydrate]));
    });

    test('confirmed values replace the product, empties keep it, sodium becomes salt', () {
      final p = OffProduct(barcode: '8906144570510', kcal100: 400, protein100: 5, more: {'fiber': 2});
      final c = LabelConfirmation(
        values: {
          Nutrient.energyKcal: 452,
          Nutrient.protein: null, // left empty: keep 5
          Nutrient.sodium: 400, // mg -> salt 1 g
          Nutrient.cholesterol: 5.4, // not a product column: stays in the label store only
        },
        servingG: 30,
        ingredientsText: 'Wheat flour, sugar, INS 330',
      );
      expect(applyConfirmation(p, c), isTrue);
      expect(p.kcal100, 452);
      expect(p.protein100, 5);
      expect(p.nutrient('salt'), 1.0);
      expect(p.nutrient('fiber'), 2);
      expect(p.servingG, 30);
      expect(p.servingSize, '30 g');
      expect(p.ingredientsText, 'Wheat flour, sugar, INS 330');
      expect(applyConfirmation(p, c), isFalse, reason: 'same values again: nothing changes');
      expect(saltFromSodiumMg(400), 1.0);
      expect(sodiumMgFromSalt(1.0), 400);
    });

    test('corrections list what the user changed', () {
      final r = readLabel(table([('Energy', '452 kcal'), ('Protein', '6.2 g'), ('Fat', '20 g')]));
      final d = draftFrom(r);
      expect(d.field(Nutrient.protein).value, 6.2);
      final confirmed = {for (final f in d.fields) f.spec.nutrient: f.value}..[Nutrient.protein] = 6.9;
      final c = correctionsOf(d, confirmed);
      expect(c.single.key, 'protein_g');
      expect(c.single.read, 6.2);
      expect(c.single.confirmed, 6.9);
    });

    test('saved product values are hints in the field unit', () {
      final p = OffProduct(barcode: '1', protein100: 7, more: {'salt': 1.0});
      final d = draftFrom(readLabel(const []), product: p);
      expect(d.isEmpty, isTrue);
      expect(d.field(Nutrient.protein).saved, 7);
      expect(d.field(Nutrient.sodium).saved, 400);
      expect(d.field(Nutrient.addedSugars).saved, isNull);
    });
  });

  group('Telugu and garbage never crash', () {
    test('Telugu label text, mixed scripts and junk', () {
      final boxes = table(
        [('శక్తి', '452 kcal'), ('ప్రోటీన్', '6.2 g'), ('Protein', '6.2 g')],
        after: ['పదార్థాలు: గోధుమ పిండి, చక్కెర', 'Ingredients: Wheat flour, sugar', '§§§ ¤¤ 8906144570480 ✓'],
      );
      final r = readLabel(boxes);
      final d = draftFrom(r, mismatch: barcodeMismatch('034340570480', r.lines));
      expect(d.field(Nutrient.protein).value, 6.2);
      expect(d.printedMismatch, '8906144570480');
      expect(fieldReasons(d.field(Nutrient.protein)), isA<List<String>>());
      expect(printedBarcodes(['గోధుమ ౧౨౩౪౫౬౭౮']), isEmpty, reason: 'Telugu digits are not GS1 digits');
      final weird = readLabel(table([('😀', '∞'), ('', '')]));
      expect(() => draftFrom(weird), returnsNormally);
    });
  });

  group('guided flow additions', () {
    test('ingredients read from the nutrition photo: no photo needed on that step', () {
      final f = GuidedFlow(product: OffProduct(barcode: '8906144570510'));
      f.next(); // lookup -> nutrition
      expect(f.needsPhoto, isTrue);
      f.takePhoto('n.jpg'); // -> ingredients
      expect(f.step, CaptureStep.ingredients);
      expect(f.needsPhoto, isTrue);
      f.ingredientsFromLabel = true;
      expect(f.needsPhoto, isFalse);
      expect(f.labelPhotos, ['n.jpg']);
      f.takePhoto('i.jpg');
      expect(f.labelPhotos, ['n.jpg', 'i.jpg']);
      f.next(); // -> product
      expect(f.needsPhoto, isTrue);
    });

    test('saved photos: offered, not needed; distinct label photos', () {
      final f = GuidedFlow(
        product: OffProduct(barcode: '1', photos: {'nutrition': 'a.jpg', 'ingredients': 'a.jpg'}),
        labelsOnly: true,
      );
      expect(f.offerSaved, isTrue);
      expect(f.needsPhoto, isFalse);
      expect(f.labelPhotos, ['a.jpg']);
    });

    test('rebarcode keeps photos and edits and marks the flow edited', () {
      final f = GuidedFlow(product: OffProduct(barcode: '034340570480', name: 'Mint', kcal100: 40));
      f.next();
      f.takePhoto('n.jpg');
      f.rebarcode('8906144570480');
      expect(f.product.barcode, '8906144570480');
      expect(f.product.name, 'Mint');
      expect(f.product.kcal100, 40);
      expect(f.edited, isTrue);
      expect(f.result().photos['nutrition'], 'n.jpg');
      expect(f.result().photosShared, isEmpty, reason: 'nothing was sent for the new number');
    });

    test('clean photo name sits next to the original', () {
      expect(cleanPhotoName('8906144570510_product_123.jpg'), '8906144570510_product_123_clean.webp');
    });
  });
}
