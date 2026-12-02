// F1.1: hand-built synthetic labels for what the 3 recorded products do not
// cover: per-serving columns, kJ, decimal commas, 2-column tables, %RDA,
// Telugu, empty and garbage input, self-checks, merge.

import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:gymbuddy/label_read/label_read.dart';

var _id = 0;

/// One box, 10 px per character, 20 px high.
OcrBox _b(String text, double x, double y, {double? w, double? conf}) =>
    OcrBox.fromRect(
      id: _id++,
      text: text,
      left: x,
      top: y,
      right: x + (w ?? text.length * 10.0),
      bottom: y + 20,
      confidence: conf ?? 0.97,
    );

/// One box per line, stacked 30 px apart.
List<OcrBox> _lines(List<String> lines, {double x = 20, double y0 = 20}) => [
  for (var i = 0; i < lines.length; i++) _b(lines[i], x, y0 + 30.0 * i),
];

/// A table: one box per non-empty cell, columns at [xs].
List<OcrBox> _grid(
  List<List<String>> rows,
  List<double> xs, {
  double y0 = 20,
}) => [
  for (var r = 0; r < rows.length; r++)
    for (var c = 0; c < rows[r].length; c++)
      if (rows[r][c].isNotEmpty) _b(rows[r][c], xs[c], y0 + 30.0 * r),
];

/// Rotates every box around (0,0) by [deg] (a tilted photo).
List<OcrBox> _rotate(List<OcrBox> boxes, double deg) {
  final a = deg * math.pi / 180;
  final c = math.cos(a), s = math.sin(a);
  return [
    for (final b in boxes)
      OcrBox(
        id: b.id,
        text: b.text,
        corners: [
          for (final p in b.corners)
            math.Point(p.x * c - p.y * s + 100, p.x * s + p.y * c + 50),
        ],
        confidence: b.confidence,
      ),
  ];
}

double? _v(
  LabelReading r,
  Nutrient n, [
  NutrientColumn c = NutrientColumn.per100,
]) => r.nutrition.value(n, c);

const _twoColRows = [
  ['Nutrient', 'Per 100 g', 'Per serving (30 g)', '% RDA*'],
  ['Energy (kcal)', '450', '135', '7%'],
  ['Protein (g)', '8.0', '2.4', '4%'],
  ['Carbohydrate (g)', '60.0', '18.0', ''],
  ['Total Sugars (g)', '20.0', '6.0', ''],
  ['Added Sugars (g)', '15.0', '4.5', '9%'],
  ['Total Fat (g)', '20.0', '6.0', '9%'],
  ['Saturated Fat (g)', '9.0', '2.7', '12%'],
  ['Trans Fat (g)', '0.1', '0.0', ''],
  ['Cholesterol (mg)', '5', '1.5', ''],
  ['Sodium (mg)', '400', '120', '6%'],
  ['Dietary Fibre (g)', '3.0', '0.9', ''],
];

void _expectTwoCol(LabelReading r) {
  const per100 = {
    Nutrient.energyKcal: 450.0,
    Nutrient.protein: 8.0,
    Nutrient.carbohydrate: 60.0,
    Nutrient.totalSugars: 20.0,
    Nutrient.addedSugars: 15.0,
    Nutrient.fat: 20.0,
    Nutrient.saturatedFat: 9.0,
    Nutrient.transFat: 0.1,
    Nutrient.cholesterol: 5.0,
    Nutrient.sodium: 400.0,
    Nutrient.fibre: 3.0,
  };
  const perServing = {
    Nutrient.energyKcal: 135.0,
    Nutrient.protein: 2.4,
    Nutrient.carbohydrate: 18.0,
    Nutrient.totalSugars: 6.0,
    Nutrient.addedSugars: 4.5,
    Nutrient.fat: 6.0,
    Nutrient.saturatedFat: 2.7,
    Nutrient.transFat: 0.0,
    Nutrient.cholesterol: 1.5,
    Nutrient.sodium: 120.0,
    Nutrient.fibre: 0.9,
  };
  for (final e in per100.entries) {
    expect(_v(r, e.key), e.value, reason: 'per100 ${e.key.key}');
  }
  for (final e in perServing.entries) {
    expect(
      _v(r, e.key, NutrientColumn.perServing),
      e.value,
      reason: 'perServing ${e.key.key}',
    );
  }
  expect(r.serving.size.value, 30);
  expect(r.serving.sizeUnit, 'g');
  expect(r.failedChecks, isEmpty, reason: '${r.failedChecks}');
  // the serving column was checked against per 100 x 30/100
  expect(r.checks.where((c) => c.id.startsWith('serving_scale_')), isNotEmpty);
}

void main() {
  group('columns and units', () {
    test('per-serving column only', () {
      final r = readLabel(
        _lines([
          'Nutrition Information',
          'Per serving (30 g)',
          'Energy (kcal) 120',
          'Protein (g) 3.0',
          'Carbohydrate (g) 20.0',
          'Total Sugars (g) 8.0',
          'Total Fat (g) 3.0',
        ]),
      );
      expect(r.nutrition.per100, isEmpty);
      expect(_v(r, Nutrient.energyKcal, NutrientColumn.perServing), 120);
      expect(_v(r, Nutrient.protein, NutrientColumn.perServing), 3.0);
      expect(_v(r, Nutrient.fat, NutrientColumn.perServing), 3.0);
      expect(r.serving.size.value, 30);
      expect(r.nutrition.columnsFound, {NutrientColumn.perServing});
      expect(r.checksPass, isTrue);
    });

    test('kJ-only energy: kJ kept, kcal derived and flagged', () {
      final r = readLabel(
        _lines([
          'Typical values per 100 g',
          'Energy (kJ) 1046',
          'Protein (g) 8.0',
          'Carbohydrate (g) 40.0',
          'Fat (g) 9.4',
        ]),
      );
      expect(_v(r, Nutrient.energyKj), 1046);
      final kcal = r.nutrition.field(Nutrient.energyKcal)!;
      expect(kcal.value, 250.0);
      expect(kcal.flags, contains(FieldFlag.derivedFromKj));
      expect(r.nutrition.per100Unit, 'g');
      expect(
        r.checks.firstWhere((c) => c.id == 'energy_vs_macros').passed,
        isTrue,
      );
    });

    test('kJ and kcal on one line, both styles', () {
      final a = readLabel(
        _lines(['Per 100 g', 'Energy 1046 kJ / 250 kcal', 'Fat 9.4 g']),
      );
      expect(_v(a, Nutrient.energyKj), 1046);
      expect(_v(a, Nutrient.energyKcal), 250);
      expect(
        a.nutrition.field(Nutrient.energyKcal)!.flags,
        isNot(contains(FieldFlag.derivedFromKj)),
      );
      final b = readLabel(_lines(['Per 100 g', 'Energy (kJ) 1046 (kcal) 250']));
      expect(_v(b, Nutrient.energyKj), 1046);
      expect(_v(b, Nutrient.energyKcal), 250);
      expect(b.checks.firstWhere((c) => c.id == 'kj_vs_kcal').passed, isTrue);
    });

    test('decimal commas, thousands separator, g -> mg conversion', () {
      final r = readLabel(
        _lines([
          'Nährwerte / Nutrition per 100 g',
          'Energy 1,046 kJ',
          'Fat 10,5 g',
          'of which saturates 4,2 g',
          'Carbohydrate 30,0 g',
          'of which sugars 12,5 g',
          'Protein 7,2 g',
          'Sodium 0,42 g',
        ]),
      );
      expect(_v(r, Nutrient.energyKj), 1046);
      expect(_v(r, Nutrient.fat), 10.5);
      expect(_v(r, Nutrient.saturatedFat), 4.2);
      expect(_v(r, Nutrient.carbohydrate), 30.0);
      expect(_v(r, Nutrient.totalSugars), 12.5);
      expect(_v(r, Nutrient.protein), 7.2);
      final na = r.nutrition.field(Nutrient.sodium)!;
      expect(na.value, 420);
      expect(na.flags, contains(FieldFlag.unitConverted));
      expect(r.failedChecks, isEmpty, reason: '${r.failedChecks}');
    });

    test('2-column per-100 / per-serving table, one box per cell', () {
      _expectTwoCol(readLabel(_grid(_twoColRows, [20, 260, 400, 600])));
    });

    test('2-column table, one box per row (column order from the header)', () {
      final rows = [
        for (final r in _twoColRows) r.where((c) => c.isNotEmpty).join(' '),
      ];
      _expectTwoCol(readLabel(_lines(rows)));
    });

    test('2-column table on a tilted photo (7 degrees)', () {
      final boxes = _rotate(_grid(_twoColRows, [20, 260, 400, 600]), 7)
        ..shuffle(math.Random(3));
      _expectTwoCol(readLabel(boxes));
    });

    test('2-column geometry: blank cell, reversed columns, stray number', () {
      final boxes = _grid(
        [
          ['', 'Per serving (25 g)', 'Per 100 g'],
          ['Energy (kcal)', '100', '400'],
          ['Protein (g)', '2.5', '10.0'],
          ['Dietary Fibre (g)', '1.0', ''], // per-100 cell blank
          ['Total Fat (g)', '', '4.0'], // per-serving cell blank
          [
            'Carbohydrate (g)',
            '17.5',
            '70.0',
            '8906144',
          ], // lot number far right
        ],
        [20, 260, 450, 900],
      )..shuffle(math.Random(7)); // input order must not matter
      final r = readLabel(boxes);
      const s = NutrientColumn.perServing;
      expect(_v(r, Nutrient.energyKcal, s), 100);
      expect(_v(r, Nutrient.energyKcal), 400);
      expect(_v(r, Nutrient.protein, s), 2.5);
      expect(_v(r, Nutrient.protein), 10.0);
      expect(_v(r, Nutrient.fibre, s), 1.0);
      expect(_v(r, Nutrient.fibre), isNull);
      expect(_v(r, Nutrient.fat), 4.0);
      expect(_v(r, Nutrient.fat, s), isNull);
      expect(_v(r, Nutrient.carbohydrate), 70.0);
      expect(_v(r, Nutrient.carbohydrate, s), 17.5);
      expect(r.serving.size.value, 25);
    });

    test('%RDA values are ignored', () {
      final r = readLabel(
        _lines([
          'Per 100 g %RDA*',
          'Energy (kcal) 250 12%',
          'Protein 8 g (16%)',
          'Total Fat 10 g 15 %',
          'Carbohydrate 30 g 9%',
        ]),
      );
      expect(_v(r, Nutrient.energyKcal), 250);
      expect(_v(r, Nutrient.protein), 8);
      expect(_v(r, Nutrient.fat), 10);
      expect(_v(r, Nutrient.carbohydrate), 30);
      expect(r.nutrition.perServing, isEmpty);
    });

    test('ML Kit style: each table cell its own line, far apart', () {
      final r = readLabel(
        _grid(
          [
            ['Per 100 g', '', ''],
            ['Energy (kcal)', '', '250'],
            ['Protein (g)', '', '8.0'],
            ['Carbohydrate (g)', '', '30.0'],
            ['Total Fat (g)', '', '10.0'],
          ],
          [20, 300, 600],
        ),
      );
      expect(_v(r, Nutrient.energyKcal), 250);
      expect(_v(r, Nutrient.protein), 8.0);
      expect(_v(r, Nutrient.fat), 10.0);
      expect(r.checksPass, isTrue);
    });

    test('no header: per 100 assumed and flagged', () {
      final r = readLabel(_lines(['Protein 8 g', 'Fat 2 g']));
      expect(_v(r, Nutrient.protein), 8);
      expect(
        r.nutrition.field(Nutrient.protein)!.flags,
        contains(FieldFlag.basisAssumed),
      );
    });
  });

  group('robustness', () {
    test('a Telugu line is ignored without crashing', () {
      final r = readLabel(
        _lines([
          'పోషక సమాచారం 100 గ్రా',
          'Per 100 g',
          'శక్తి 250 కిలో కేలరీలు',
          'Energy (kcal) 120',
          'ప్రోటీన్ 3 గ్రా',
          'Protein (g) 3.0',
          'కావలసినవి: పాలు, చక్కెర',
        ]),
      );
      final got = {
        for (final e in r.nutrition.per100.entries) e.key: e.value.value,
      };
      expect(got, {Nutrient.energyKcal: 120.0, Nutrient.protein: 3.0});
      expect(r.nutrition.perServing, isEmpty);
      expect(r.ingredients, isEmpty);
    });

    test('empty input', () {
      final r = readLabel(const []);
      expect(r.nutrition.isEmpty, isTrue);
      expect(r.ingredients, isEmpty);
      expect(r.ingredientsText.value, isNull);
      expect(r.serving.size.value, isNull);
      expect(r.allergens, isEmpty);
      expect(r.failedChecks, isEmpty);
      expect(r.lines, isEmpty);
      final m = mergeReadings(r, readLabel(const []));
      expect(m.nutrition.isEmpty, isTrue);
    });

    test('garbage input never throws and never invents values', () {
      final rnd = math.Random(42);
      const alphabet =
          'abcdefghijklmnopqrstuvwxyz ABCXYZ0123456789.,:;()%<>/-|@#&*';
      final boxes = <OcrBox>[
        _b('', 0, 0),
        _b('   ', 10, 10),
        _b('@@@###', 50, 50),
        _b('99999999999', 60, 60),
        _b('%%%', 70, 70),
        _b('kcal kcal kcal', 80, 80),
        _b('1,2,3,4,5', 90, 90),
        OcrBox(id: 900, text: 'Fat 1.0', corners: const []),
        OcrBox(
          id: 901,
          text: 'Protein 2',
          corners: const [math.Point(5, 5), math.Point(5, 5)],
        ),
        OcrBox(
          id: 902,
          text: 'Energy 10',
          corners: const [
            math.Point(1, 1),
            math.Point(1, 1),
            math.Point(1, 1),
            math.Point(1, 1),
          ],
        ),
        OcrBox.fromRect(
          id: 903,
          text: 'Sugars 3',
          left: double.nan,
          top: 0,
          right: 10,
          bottom: 10,
        ),
        for (var i = 0; i < 300; i++)
          OcrBox.fromRect(
            id: 1000 + i,
            text: String.fromCharCodes([
              for (var k = 0; k < rnd.nextInt(40); k++)
                alphabet.codeUnitAt(rnd.nextInt(alphabet.length)),
            ]),
            left: rnd.nextDouble() * 2000,
            top: rnd.nextDouble() * 3000,
            right: rnd.nextDouble() * 2000 + 2000,
            bottom: rnd.nextDouble() * 50 + 3000,
            angleDegrees: rnd.nextDouble() * 90 - 45,
            confidence: rnd.nextDouble(),
          ),
      ];
      final r = readLabel(boxes);
      for (final col in NutrientColumn.values) {
        for (final f in r.nutrition.column(col).values) {
          expect(f.value!.isFinite, isTrue);
          expect(f.value, greaterThanOrEqualTo(0));
          expect(f.sources, isNotEmpty);
        }
      }
      mergeReadings(r, readLabel(boxes.reversed.toList()));
    });

    test('OcrBox builders: RapidOCR JSON, ML Kit rect + angle', () {
      final boxes = OcrBox.fromRapidOcrJson({
        'items': [
          {
            'box': [
              [0, 0],
              [100, 0],
              [100, 20],
              [0, 20],
            ],
            'text': 'Protein 3 g',
            'score': 0.9,
          },
          {'text': 'no box'},
          'junk',
          {
            'box': [
              [0, 30],
              [100, 30],
            ],
            'text': 'Fat 1 g',
          },
        ],
      });
      expect(boxes.map((b) => b.text), ['Protein 3 g', 'Fat 1 g']);
      expect(boxes[1].corners.length, 4);
      expect(boxes[1].confidence, isNull);
      expect(boxes[1].effectiveConfidence, unknownOcrConfidence);
      final r = OcrBox.fromRect(
        id: 1,
        text: 'x',
        left: 0,
        top: 0,
        right: 100,
        bottom: 20,
        angleDegrees: 90,
      );
      // rotated 90 degrees around the centre (50,10): top-left -> (60,-40)
      expect(r.corners.first.x, closeTo(60, 1e-9));
      expect(r.corners.first.y, closeTo(-40, 1e-9));
      final ml = OcrBox.fromPoints(
        id: 2,
        text: 'Protein 3 g',
        points: const [
          math.Point(0, 0),
          math.Point(110, 0),
          math.Point(110, 20),
          math.Point(0, 20),
        ],
      );
      expect(ml.bounds, [0, 0, 110, 20]);
      expect(readLabel([ml]).nutrition.value(Nutrient.protein), 3);
      expect(OcrBox.fromRapidOcrJson(null), isEmpty);
      expect(OcrBox.fromRapidOcrJson({'items': 5}), isEmpty);
    });
  });

  group('self-checks flag, never silently fix', () {
    test('sugars > carbohydrate with decimals: both flagged, kept', () {
      final r = readLabel(
        _lines(['Per 100 g', 'Carbohydrate 5.2 g', 'Total Sugars 7.5 g']),
      );
      final s = r.nutrition.field(Nutrient.totalSugars)!;
      final c = r.nutrition.field(Nutrient.carbohydrate)!;
      expect(s.value, 7.5);
      expect(c.value, 5.2);
      expect(s.flags, contains(FieldFlag.failsCheck));
      expect(c.flags, contains(FieldFlag.failsCheck));
      expect(s.confidence, lessThanOrEqualTo(0.3));
      expect(r.checksPass, isFalse);
    });

    test('"58" beside sugars when carbohydrate is 5.8: flagged repair', () {
      final r = readLabel(
        _lines([
          'Per 100 g',
          'Energy 53.8 kcal',
          'Protein 3.6 g',
          'Carbohydrate 5.8 g',
          'Total Sugars 58 g',
          'Total Fat 1.8 g',
        ]),
      );
      final s = r.nutrition.field(Nutrient.totalSugars)!;
      expect(s.value, 5.8);
      expect(s.readValue, 58);
      expect(s.flags, contains(FieldFlag.decimalRepaired));
      expect(r.readPassedChecks, isFalse);
      expect(r.checksPass, isTrue);
      expect(r.notes.single, contains('total_sugars_g'));
    });

    test('energy 408 for 40.8: the prototype repair, flagged', () {
      final r = readLabel(
        _lines([
          'Per 100 ml',
          'Energy (Kcal) 408',
          'Total Fat (g) 0.00',
          'Carbohydrate (g) 10.2',
          'Protein (g) 0.00',
        ]),
      );
      final e = r.nutrition.field(Nutrient.energyKcal)!;
      expect(e.value, 40.8);
      expect(e.readValue, 408);
      expect(e.flags, contains(FieldFlag.decimalRepaired));
    });

    test('lone 6 for 9: suggestion only, value kept and flagged', () {
      final r = readLabel(
        _lines([
          'Per 100 ml',
          'Energy (Kcal) 36.8',
          'Total Fat (g) 0.00',
          'Carbohydrate (g) 9.2',
          'Total Sugars (g) 6',
          'Added Sugars (g) 8.8',
          'Protein (g) 0.00',
        ]),
      );
      final s = r.nutrition.field(Nutrient.totalSugars)!;
      expect(s.value, 6);
      expect(s.suggestion, 9);
      expect(s.flags, contains(FieldFlag.possibleDigitConfusion));
      expect(s.flags, contains(FieldFlag.failsCheck));
      expect(r.nutrition.field(Nutrient.addedSugars)!.suggestion, isNull);
    });

    test('saturated > fat flagged; implausible per-100 value flagged', () {
      final r = readLabel(
        _lines([
          'Per 100 g',
          'Total Fat 1.2 g',
          'Saturated Fat 1.5 g',
          'Protein (g) 150.5',
        ]),
      );
      expect(
        r.nutrition.field(Nutrient.saturatedFat)!.flags,
        contains(FieldFlag.failsCheck),
      );
      expect(r.nutrition.value(Nutrient.saturatedFat), 1.5);
      final p = r.nutrition.field(Nutrient.protein)!;
      expect(p.value, 150.5);
      expect(p.flags, contains(FieldFlag.outOfRange));
      expect(r.failedChecks.map((c) => c.id), contains('range_protein_g'));
    });

    test('energy vs 4P+4C+9F mismatch is flagged', () {
      final r = readLabel(
        _lines([
          'Per 100 g',
          'Energy (kcal) 95.3',
          'Protein (g) 10.1',
          'Carbohydrate (g) 50.3',
          'Total Fat (g) 20.7',
        ]),
      );
      final c = r.checks.firstWhere((c) => c.id == 'energy_vs_macros');
      expect(c.passed, isFalse);
      expect(
        r.nutrition.field(Nutrient.energyKcal)!.flags,
        contains(FieldFlag.failsCheck),
      );
    });
  });

  group('serving and ingredients', () {
    test('serving size phrases', () {
      final a = readLabel(
        _lines([
          'Serving size: 1 cup (240 ml)',
          'Servings per container: about 8',
        ]),
      );
      expect(a.serving.size.value, 240);
      expect(a.serving.sizeUnit, 'ml');
      expect(a.serving.perPack.value, 8);
      expect(a.serving.size.sources, isNotEmpty);
      final b = readLabel(
        _lines(['Approx. 5 servings per pack', 'Serve size 25g']),
      );
      expect(b.serving.perPack.value, 5);
      expect(b.serving.size.value, 25);
      expect(b.serving.sizeUnit, 'g');
    });

    test('ingredient list: brackets, additives, Contains, May contain', () {
      final r = readLabel(
        _lines([
          'INGREDIENTS: Wheat Flour (Atta) (62%), Sugar, Edible',
          'Vegetable Oil (Palm), Emulsifiers (INS 322, INS 471),',
          'Raising Agents [INS 500(ii), INS 503(ii)], Salt, Colour (E150d).',
          'Contains Wheat, Milk and Soya. May contain traces of nuts.',
        ]),
      );
      expect(r.ingredients.map((i) => i.text).toList(), [
        'Wheat Flour (Atta) (62%)',
        'Sugar',
        'Edible Vegetable Oil (Palm)',
        'Emulsifiers (INS 322, INS 471)',
        'Raising Agents [INS 500(ii), INS 503(ii)]',
        'Salt',
        'Colour (E150d)',
      ]);
      expect(r.ingredients[3].isAdditive, isTrue);
      expect(r.ingredients[3].additives, ['INS 322', 'INS 471']);
      expect(r.ingredients[1].isAdditive, isFalse);
      expect(r.additives, [
        'INS 322',
        'INS 471',
        'INS 500(ii)',
        'INS 503(ii)',
        'E150d',
      ]);
      expect(r.allergens, ['milk', 'soy', 'wheat']);
      expect(r.mayContain, ['nut']);
      expect(r.ingredientsText.sources.length, 3);
    });

    test('OCR clean-ups in ingredients: FO0D, INS 999(1)', () {
      expect(
        cleanIngredientText('NATURAL FO0D COLOUR (INS 150d), INS 999(1)'),
        'NATURAL FOOD COLOUR (INS 150d), INS 999(i)',
      );
      expect(splitTopLevel('Milk & Active Lactic Cultures.'), [
        'Milk',
        'Active Lactic Cultures',
      ]);
      expect(additivesIn('e 330, INS9990, E-free'), ['E330', 'INS 9990']);
    });

    test('"sulphite content less than 10 ppm" is not an allergen; '
        '"Contains no alcohol" adds nothing', () {
      final r = readLabel(
        _lines([
          'ALLERGEN DECLARATION: CONTAINS BARLEY SULPHITE CONTENT LESS THAN 10 PPM',
          'CONTAINS NO ALCOHOL',
        ]),
      );
      expect(r.allergens, ['barley']);
    });
  });

  group('merge two photos', () {
    LabelReading read(List<String> rows) =>
        readLabel(_lines(['Per 100 ml', ...rows]));
    const base = [
      'Energy (Kcal) 36.8',
      'Total Fat (g) 0.00',
      'Carbohydrate (g) 9.2',
      'Added Sugars (g) 8.8',
      'Protein (g) 0.00',
    ];

    test('agree = keep (higher confidence); one missing = take the other', () {
      final a = read([...base, 'Total Sugars (g) 9']);
      final b = read([...base.take(4), 'Total Sugars (g) 9']);
      final m = mergeReadings(a, b);
      final s = m.nutrition.field(Nutrient.totalSugars)!;
      expect(s.value, 9);
      expect(s.flags, contains(FieldFlag.agreed));
      expect(
        s.confidence,
        greaterThan(a.nutrition.field(Nutrient.totalSugars)!.confidence),
      );
      final p = m.nutrition.field(Nutrient.protein)!;
      expect(p.value, 0);
      expect(p.flags, contains(FieldFlag.fromOnePhoto));
      expect(p.photo, 0);
    });

    test('disagree: the photo whose checks pass wins', () {
      final good = read([...base, 'Total Sugars (g) 9']);
      final bad = read([...base, 'Total Sugars (g) 6']);
      for (final m in [mergeReadings(good, bad), mergeReadings(bad, good)]) {
        final s = m.nutrition.field(Nutrient.totalSugars)!;
        expect(s.value, 9);
        expect(s.flags, contains(FieldFlag.conflictResolved));
        expect(s.alternatives.toSet(), {9.0, 6.0});
        expect(m.checksPass, isTrue);
      }
    });

    test('disagree and both pass: left empty, conflict marked', () {
      final a = read([...base, 'Total Sugars (g) 9', 'Cholesterol (mg) 5.4']);
      final b = read([...base, 'Total Sugars (g) 9', 'Cholesterol (mg) 1.4']);
      final m = mergeReadings(a, b);
      final c = m.nutrition.field(Nutrient.cholesterol)!;
      expect(c.value, isNull);
      expect(c.flags, contains(FieldFlag.conflict));
      expect(c.alternatives, [5.4, 1.4]);
      expect(m.notes.join(' '), contains('cholesterol_mg'));
    });
  });
}
