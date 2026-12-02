// D2-C number safeguards (pure Dart, app/lib/label_read): unit sanity,
// physics checks, ranked look-alike-digit suggestions, multi-frame voting,
// spelling repair, ingredient-list numbers. No language model anywhere:
// every value shown was printed; corrections are only OFFERED.

import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:gymbuddy/label_read/label_read.dart';

var _id = 0;

OcrBox _b(String text, double x, double y, {double? conf, List<double>? cc}) =>
    OcrBox(
      id: _id++,
      text: text,
      corners: [
        math.Point(x, y),
        math.Point(x + text.length * 10.0, y),
        math.Point(x + text.length * 10.0, y + 20),
        math.Point(x, y + 20),
      ],
      confidence: conf ?? 0.97,
      charConfidences: cc,
    );

List<OcrBox> _lines(List<String> lines) => [
  for (var i = 0; i < lines.length; i++) _b(lines[i], 20, 20 + 30.0 * i),
];

LabelReading _read(List<String> lines, {LabelReadOptions? o}) =>
    readLabel(_lines(lines), options: o ?? const LabelReadOptions());

ReadField<double> _f(LabelReading r, Nutrient n) => r.nutrition.field(n)!;

const _fixtures = 'test/fixtures/label_ocr';
List<OcrBox> _recorded(String name) => OcrBox.fromRapidOcrJson(
  jsonDecode(File('$_fixtures/$name.json').readAsStringSync()),
);

void main() {
  group('7. numbers in the ingredient list are never nutrient values', () {
    const table = [
      'Nutrition Information per 100 g',
      'Energy 452 kcal',
      'Protein 6.2 g',
      'Carbohydrate 60 g',
      'Fat 20 g',
    ];

    test('"sugar, palm oil, INS 330" under an Ingredients heading', () {
      final r = _read([
        ...table,
        'Ingredients: Wheat flour, sugar, palm oil, INS 330.',
      ]);
      expect(r.nutrition.value(Nutrient.totalSugars), isNull);
      expect(r.failedChecks, isEmpty, reason: '${r.failedChecks}');
      expect(r.additives, ['INS 330']);
      // F1.1 took it (kept for measuring only)
      final old = _read([
        ...table,
        'Ingredients: Wheat flour, sugar, palm oil, INS 330.',
      ], o: LabelReadOptions.legacy);
      expect(old.nutrition.value(Nutrient.totalSugars), 330);
    });

    test('a list without a heading, and additive codes after a word', () {
      final r = _read([...table, 'sugar, palm oil, INS 330', 'Salt E 500']);
      expect(r.nutrition.value(Nutrient.totalSugars), isNull);
      expect(r.nutrition.value(Nutrient.salt), isNull);
      // a real row keeps its value
      final ok = _read([...table, 'Total Sugars 12 g', 'Salt 1.2 g']);
      expect(ok.nutrition.value(Nutrient.totalSugars), 12);
      expect(ok.nutrition.value(Nutrient.salt), 1.2);
    });

    test('"per 100 ml" in a row is the basis, not the value', () {
      final r = _read(['Energy per 100 ml 42 kcal', 'Protein 0 g']);
      expect(r.nutrition.value(Nutrient.energyKcal), 42);
    });
  });

  group('1. unit sanity', () {
    test("'l' / 'ml' is never a nutrient unit: kept, flagged unitDoubt", () {
      final r = _read(['Per 100 g', 'Protein 3.6 l', 'Total Fat 1.8 ml']);
      final p = _f(r, Nutrient.protein);
      expect(p.value, 3.6);
      expect(p.printedUnit, 'l');
      expect(p.flags, contains(FieldFlag.unitDoubt));
      expect(p.isSuspect, isTrue);
      expect(_f(r, Nutrient.fat).flags, contains(FieldFlag.unitDoubt));
      expect(flagReason(FieldFlag.unitDoubt), contains('unit'));
    });

    test('serving "330 l" is read as 330 ml (flagged); "0.25 l" = 250 ml', () {
      final r = _read(['Serving Size 330l', 'Per 100ml', 'Energy (kcal) 40']);
      expect(r.serving.size.value, 330);
      expect(r.serving.sizeUnit, 'ml');
      expect(r.serving.size.flags, contains(FieldFlag.unitRepaired));
      expect(r.serving.size.isSuspect, isTrue);
      expect(r.notes.join(' '), contains('330 ml'));
      final small = _read(['Serving size 0.25 L']);
      expect(small.serving.size.value, 250);
      expect(small.serving.sizeUnit, 'ml');
      expect(small.serving.size.flags, contains(FieldFlag.unitConverted));
      // F1.1 could not read it at all
      final old = _read(['Serving Size 330l'], o: LabelReadOptions.legacy);
      expect(old.serving.size.value, isNull);
    });

    test('"per 100 l" header is per 100 ml', () {
      final r = _read(['Per 100l', 'Energy (kcal) 40.8']);
      expect(r.nutrition.per100Unit, 'ml');
      expect(r.notes.join(' '), contains('per 100 l'));
    });

    test('sodium "50 g" per 100 g: implausible, 50 mg suggested', () {
      final r = _read(['Per 100 g', 'Sodium 50 g', 'Protein 3 g']);
      final na = _f(r, Nutrient.sodium);
      expect(na.value, 50000, reason: 'the read value is kept');
      expect(na.flags, contains(FieldFlag.outOfRange));
      expect(na.suggestion, 50);
      expect(na.suggestionReason, contains('mg'));
      expect(na.flags, contains(FieldFlag.possibleMisread));
    });

    test('protein "3.6 mg" when the energy needs 3.6 g: g suggested', () {
      final r = _read([
        'Per 100 g',
        'Energy 53.8 kcal',
        'Protein 3.6 mg',
        'Carbohydrate 5.8 g',
        'Total Fat 1.8 g',
      ]);
      final p = _f(r, Nutrient.protein);
      expect(p.value, closeTo(0.0036, 1e-9));
      expect(p.suggestion, 3.6);
      expect(p.candidates.first.kind, 'unit');
    });

    test('kJ printed as kcal: the kcal value is suggested', () {
      final r = _read([
        'Per 100 g',
        'Energy 1046 kcal',
        'Protein 8 g',
        'Carbohydrate 40 g',
        'Total Fat 9.3 g',
      ]);
      final e = _f(r, Nutrient.energyKcal);
      expect(e.value, 1046);
      expect(e.suggestion, 250);
      expect(e.candidates.first.fixes, 2, reason: 'range and energy check');
      expect(e.flags, isNot(contains(FieldFlag.decimalRepaired)));
    });
  });

  group('2. physics checks, with plain reasons', () {
    test('fibre > carbohydrate is flagged', () {
      final r = _read([
        'Per 100 g',
        'Carbohydrate 5.2 g',
        'Dietary Fibre 9.5 g',
      ]);
      final c = r.failedChecks.singleWhere((c) => c.id == 'fibre<=carb');
      expect(c.reason, 'Fibre cannot be more than carbohydrate');
      expect(_f(r, Nutrient.fibre).flags, contains(FieldFlag.failsCheck));
    });

    test('salt vs sodium x 2.5', () {
      final ok = _read(['Per 100 g', 'Sodium 400 mg', 'Salt 1.0 g']);
      expect(
        ok.checks.singleWhere((c) => c.id == 'salt_vs_sodium').passed,
        isTrue,
      );
      final bad = _read(['Per 100 g', 'Sodium 100 mg', 'Salt 1.2 g']);
      final c = bad.failedChecks.singleWhere((c) => c.id == 'salt_vs_sodium');
      expect(c.reason, 'Salt must be sodium x 2.5');
      expect(_f(bad, Nutrient.salt).flags, contains(FieldFlag.failsCheck));
      // salt only: sodium worked out, flagged
      final only = _read(['Per 100 g', 'Salt 1.2 g']);
      final na = _f(only, Nutrient.sodium);
      expect(na.value, 480);
      expect(na.flags, containsAll([FieldFlag.derivedFromSalt]));
    });

    test('macros per 100 g cannot pass 100 g; serving macros <= serving', () {
      final r = _read([
        'Per 100 g',
        'Total Fat 55.5 g',
        'Carbohydrate 40.5 g',
        'Protein 9.5 g',
      ]);
      expect(r.failedChecks.map((c) => c.id), contains('macros_sum<=100'));
      final s = _read([
        'Per serving (30 g)',
        'Total Fat (g) 15',
        'Carbohydrate (g) 20',
        'Protein (g) 3',
      ]);
      expect(s.failedChecks.map((c) => c.id), contains('serving_macros<=size'));
      for (final c in [...r.checks, ...s.checks]) {
        expect(c.reason, isNot(c.id), reason: 'every check has plain words');
      }
    });
  });

  group('2b. the printed %RDA column is a second reading of each value', () {
    List<String> coolberg({
      String energy = '40.8',
      String sodium = '2.34',
      String added = '9.8',
      String fat = '0.00',
      String serving = '330ml',
    }) => [
      'Serving Size $serving',
      'Per 100ml *% RDA per serve',
      'Energy (Kcal) $energy 6.73%',
      'Total Fat (g) $fat 0.00%',
      'Sodium (mg) $sodium 0.39%',
      'Carbohydrate (g) 10.2',
      'Total Sugars (g) 10',
      'Added Sugars (g) $added 64.68%',
      'Protein (g) 0.00',
    ];

    test('the recorded labels agree with their %RDA column', () {
      for (final p in [
        '034340570480_nutrition',
        '8906144570510_nutrition',
        '8904089996464_ingredients',
      ]) {
        final r = readLabel(_recorded(p));
        final c = r.checks.where((c) => c.id == 'rda_consistency').toList();
        expect(c, isNotEmpty, reason: p);
        expect(c.every((x) => x.passed == true), isTrue, reason: '$p $c');
      }
      expect(_read(coolberg()).failedChecks, isEmpty);
    });

    test(
      'energy 40.0 (8 read as 0) passes every other check, not this one',
      () {
        final r = _read(coolberg(energy: '40.0'));
        final e = _f(r, Nutrient.energyKcal);
        expect(e.value, 40.0);
        expect(e.flags, contains(FieldFlag.failsCheck));
        expect(e.suggestion, 40.8);
        expect(
          r.failedChecks.single.reason,
          'Each value must match the % of daily allowance printed beside it',
        );
      },
    );

    test('sodium 234 for 2.34, added 6.8 for 9.8: offered back', () {
      expect(
        _f(_read(coolberg(sodium: '234')), Nutrient.sodium).suggestion,
        2.34,
      );
      expect(
        _f(_read(coolberg(added: '6.8')), Nutrient.addedSugars).suggestion,
        9.8,
      );
    });

    test('serving 380 ml for 330 ml: flagged, 330 offered', () {
      final r = _read(coolberg(serving: '380ml'));
      expect(r.serving.size.value, 380);
      expect(r.serving.size.flags, contains(FieldFlag.failsCheck));
      expect(r.serving.size.suggestion, 330);
    });

    test('fat 0.08 beside 0.00 %: flagged, 0 offered', () {
      final r = _read(coolberg(fat: '0.08'));
      final f = _f(r, Nutrient.fat);
      expect(f.flags, contains(FieldFlag.failsCheck));
      expect(f.suggestion, 0);
    });
  });

  group('3. digit-level doubt: ranked suggestions, never applied', () {
    test('7 read for 1: sugars 7.5 > carbohydrate 7.2 -> 1.5 offered', () {
      final r = _read([
        'Per 100 g',
        'Carbohydrate 7.2 g',
        'Total Sugars 7.5 g',
      ]);
      final s = _f(r, Nutrient.totalSugars);
      expect(s.value, 7.5, reason: 'never applied silently');
      expect(s.suggestion, 1.5);
      expect(s.suggestionReason, '7 and 1 look alike');
      expect(s.flags, contains(FieldFlag.possibleMisread));
      expect(s.flags, contains(FieldFlag.failsCheck));
      expect(r.nutrition.field(Nutrient.carbohydrate)!.suggestion, isNull);
    });

    test('8 read for 0: added sugars 8.8 > total 1.2 -> 0.8 offered', () {
      // 8 -> 0 on the first digit fixes added <= total; 8 -> 3 (3.8) does
      // not; energy is exact.
      final r = _read([
        'Per 100 ml',
        'Energy (Kcal) 36.8',
        'Total Fat (g) 0.00',
        'Carbohydrate (g) 9.2',
        'Total Sugars (g) 1.2',
        'Added Sugars (g) 8.8',
        'Protein (g) 0.00',
      ]);
      final a = _f(r, Nutrient.addedSugars);
      expect(a.value, 8.8);
      expect(a.suggestion, 0.8);
      expect(a.suggestionReason, '8 and 0 look alike');
    });

    test('the candidate fixing more checks wins over a likelier swap', () {
      // energy 1046 printed in kJ but labelled kcal: /4.184 fixes the range
      // AND the energy check (2); a lost decimal (104.6) fixes only 1
      final r = _read([
        'Per 100 g',
        'Energy 1046 kcal',
        'Protein 8 g',
        'Carbohydrate 40 g',
        'Total Fat 9.3 g',
      ]);
      final e = _f(r, Nutrient.energyKcal);
      final fixes = {for (final c in e.candidates) c.value: c.fixes};
      expect(fixes[250.0], 2);
      expect(fixes[104.6], 1);
      expect(e.candidates.first.value, 250);
    });

    test('an exact tie offers no suggestion; the candidates are listed', () {
      // saturated 0.9 > fat 0.6: 0.9 -> 0.6 (sat) and 0.6 -> 0.9 (fat) are
      // the same 6/9 swap fixing the same check: nobody can tell which
      final r = _read(['Per 100 g', 'Total Fat 0.6 g', 'Saturated Fat 0.9 g']);
      // 0.9 -> 0.6 (sat) or 0.6 -> 0.9 (fat): both 6/9, both fix sat<=fat
      final sat = _f(r, Nutrient.saturatedFat);
      final fat = _f(r, Nutrient.fat);
      expect(sat.suggestion, isNull);
      expect(fat.suggestion, isNull);
      expect(sat.candidates, isNotEmpty);
      expect(fat.candidates, isNotEmpty);
      expect(r.notes.join(' '), contains('no suggestion'));
    });

    test('energy near-miss: 36.8 read as 39.8 passes the wide check, '
        'but 36.8 is offered', () {
      final r = _read([
        'Per 100 ml',
        'Energy (Kcal) 39.8',
        'Total Fat (g) 0.00',
        'Carbohydrate (g) 9.2',
        'Protein (g) 0.00',
      ]);
      expect(r.checksPass, isTrue);
      final e = _f(r, Nutrient.energyKcal);
      expect(e.value, 39.8);
      expect(e.suggestion, 36.8);
      expect(e.flags, contains(FieldFlag.possibleDigitConfusion));
      // a clean label within 5 % gets nothing
      final clean = _read([
        'Per 100 g',
        'Energy (kcal) 250',
        'Protein (g) 8.0',
        'Carbohydrate (g) 30.0',
        'Total Fat (g) 10.0',
      ]);
      expect(
        clean.nutrition.per100.values.any((f) => f.suggestion != null),
        isFalse,
      );
    });

    test('per-character confidence: an unsure digit marks the field', () {
      _id = 0;
      final boxes = [
        _b('Per 100 g', 20, 20),
        _b(
          'Sodium 250 mg',
          20,
          50,
          cc: [for (var i = 0; i < 13; i++) i == 8 ? 0.4 : 0.99],
        ),
      ];
      final r = readLabel(boxes);
      final na = _f(r, Nutrient.sodium);
      expect(na.value, 250);
      expect(na.flags, contains(FieldFlag.lowOcrConfidence));
      expect(boxes[1].charConfidences, isNotNull);
      // a wrong-length list is ignored
      expect(_b('abc', 0, 0, cc: [1, 1]).charConfidences, isNull);
    });

    test('lost decimal point is still the one applied repair (flagged)', () {
      final r = _read([
        'Per 100 g',
        'Energy 53.8 kcal',
        'Protein 3.6 g',
        'Carbohydrate 5.8 g',
        'Total Sugars 58 g',
        'Total Fat 1.8 g',
      ]);
      final s = _f(r, Nutrient.totalSugars);
      expect(s.value, 5.8);
      expect(s.readValue, 58);
      expect(s.flags, contains(FieldFlag.decimalRepaired));
    });
  });

  group('4. multi-frame voting', () {
    List<OcrBox> mutate(List<OcrBox> bs, String from, String to) => [
      for (final b in bs) b.text == from ? b.withText(to) : b,
    ];

    test('noisy frames of the recorded Cranberry label vote to the truth', () {
      final clean = _recorded('8906144570510_nutrition');
      // each frame has a different OCR slip
      final frames = [
        readLabel(clean),
        readLabel(mutate(clean, '36.8', '39.8')), // 6 -> 9
        readLabel(mutate(clean, '2.77', '2.71')), // 7 -> 1
        readLabel(mutate(clean, '9', '6')), // the F1.0 miss
        readLabel(mutate(clean, '8.8', '88')), // decimal lost
      ];
      final v = voteReadings(frames);
      final n = v.reading.nutrition;
      expect(n.value(Nutrient.energyKcal), 36.8);
      expect(n.value(Nutrient.sodium), 2.77);
      expect(n.value(Nutrient.totalSugars), 9);
      expect(n.value(Nutrient.addedSugars), 8.8);
      expect(n.value(Nutrient.carbohydrate), 9.2);
      final e = v.per100[Nutrient.energyKcal]!;
      expect(e.agree, 4);
      expect(e.voters, 5);
      expect(e.split, isTrue);
      expect(e.conflict, isFalse);
      expect(
        n.field(Nutrient.energyKcal)!.flags,
        contains(FieldFlag.voteSplit),
      );
      expect(n.field(Nutrient.energyKcal)!.alternatives, [36.8, 39.8]);
      final c = v.per100[Nutrient.carbohydrate]!;
      expect((c.agree, c.voters, c.split), (5, 5, false));
      expect(n.field(Nutrient.carbohydrate)!.flags, contains(FieldFlag.agreed));
      expect(v.reading.serving.size.value, 330);
      expect(v.reading.serving.sizeUnit, 'ml');
      expect(v.conflicts, isEmpty);
      expect(v.reading.checksPass, isTrue);
    });

    test('no majority: the field is left empty with a conflict', () {
      final clean = _recorded('8906144570510_nutrition');
      final frames = [
        readLabel(clean),
        readLabel(clean),
        readLabel(mutate(clean, '2.77', '2.71')),
        readLabel(mutate(clean, '2.77', '2.71')),
        readLabel(mutate(clean, '2.77', '2.17')),
      ];
      final v = voteReadings(frames);
      final na = v.reading.nutrition.field(Nutrient.sodium)!;
      expect(na.value, isNull);
      expect(na.flags, contains(FieldFlag.conflict));
      expect(na.alternatives.toSet(), {2.77, 2.71, 2.17});
      expect(v.per100[Nutrient.sodium]!.conflict, isTrue);
      expect(v.conflicts, [(NutrientColumn.per100, Nutrient.sodium)]);
      expect(v.reading.notes.join(' '), contains('no majority'));
    });

    test('one frame / no frames', () {
      final one = voteReadings([
        readLabel(_recorded('8906144570510_nutrition')),
      ]);
      expect(one.reading.nutrition.value(Nutrient.energyKcal), 36.8);
      expect(
        one.reading.nutrition.field(Nutrient.energyKcal)!.flags,
        contains(FieldFlag.fromOnePhoto),
      );
      final none = voteReadings(const []);
      expect(none.reading.nutrition.isEmpty, isTrue);
      expect(none.frames, 0);
    });

    test('random noisy frames: majority always right when noise is rare', () {
      final clean = _recorded('034340570480_nutrition');
      final rnd = math.Random(11);
      const swap = {'6': '9', '9': '6', '1': '7', '7': '1', '8': '3', '3': '8'};
      String noisy(String t) {
        if (rnd.nextDouble() > 0.25) return t;
        final i = rnd.nextInt(t.length);
        final to = swap[t[i]];
        return to == null ? t : t.substring(0, i) + to + t.substring(i + 1);
      }

      for (var trial = 0; trial < 6; trial++) {
        final frames = [
          for (var f = 0; f < 7; f++)
            readLabel([
              for (final b in clean)
                RegExp(r'^\d+\.?\d*$').hasMatch(b.text)
                    ? b.withText(noisy(b.text))
                    : b,
            ]),
        ];
        final v = voteReadings(frames).reading.nutrition;
        // every field either right or empty+conflict, never silently wrong
        const truth = {
          Nutrient.energyKcal: 40.8,
          Nutrient.sodium: 2.34,
          Nutrient.carbohydrate: 10.2,
          Nutrient.totalSugars: 10.0,
          Nutrient.addedSugars: 9.8,
        };
        for (final e in truth.entries) {
          final f = v.field(e.key)!;
          expect(
            f.value == e.value || f.flags.contains(FieldFlag.conflict),
            isTrue,
            reason: 'trial $trial ${e.key.key}: ${f.value} ${f.flags}',
          );
        }
      }
    });
  });

  group('5. spelling repair (vocabulary + edit distance, no model)', () {
    final v = builtInVocabulary;

    test('repairWord: near words repaired, far / known / numbers never', () {
      expect(repairWord('Cho1estero1', v.nutrient, v)?.$1, 'cholesterol');
      expect(repairWord('Tota1', v.nutrient, v, nextChar: ' ')?.$1, 'total');
      expect(repairWord('Sturated', v.nutrient, v)?.$1, 'saturated');
      expect(repairWord('Sodum', v.nutrient, v)?.$1, 'sodium');
      expect(repairWord('Protien', v.nutrient, v)?.$1, 'protein');
      // a digit that may be a value stays: "Sugar5.8", "Sugar5", "Fat1.8"
      expect(repairWord('Sugar5', v.nutrient, v, nextChar: '.'), isNull);
      expect(repairWord('Sugar5', v.nutrient, v, nextChar: ' '), isNull);
      expect(repairWord('Tota1', v.nutrient, v, nextChar: '.'), isNull);
      // far away: never
      expect(repairWord('Calories', v.nutrient, v)?.$1, isNot('cholesterol'));
      expect(repairWord('Sdm', v.nutrient, v), isNull);
      expect(
        repairWord('Xodium', v.nutrient, v),
        isNull,
        reason: 'first letter',
      );
      expect(
        repairWord('Carbonated', v.nutrient, v),
        isNull,
        reason: 'known word',
      );
      expect(repairWord('store', v.nutrient, v), isNull);
      expect(maxRepairDistance(3), 0);
      expect(maxRepairDistance(5), 1);
      expect(maxRepairDistance(9), 2);
      expect(editDistance('protien', 'protein'), 1);
    });

    test('two equally close words: the neighbour decides, else no repair', () {
      final cv = LabelVocabulary(
        nutrientWords: const ['carbon', 'carbol'],
        phrases: const ['carbon dioxide'],
        generalWords: const [],
      );
      expect(
        repairWord('carbom', cv.nutrient, cv, right: 'dioxide')?.$1,
        'carbon',
      );
      expect(repairWord('carbom', cv.nutrient, cv, right: 'monoxide'), isNull);
    });

    test('a misspelt nutrient label still gives its value, flagged', () {
      final r = _read([
        'Per 100 g',
        'Cho1estero1 (mg) 5.4',
        'Tota1 Fat (g) 1.8',
      ]);
      final c = _f(r, Nutrient.cholesterol);
      expect(c.value, 5.4);
      expect(c.flags, contains(FieldFlag.spellingRepaired));
      expect(
        c.sources.first.text,
        'Cho1estero1 (mg) 5.4',
        reason: 'original box',
      );
      expect(r.repairs.map((x) => x.to), containsAll(['Cholesterol', 'Total']));
      expect(r.repairs.every((x) => x.where == 'nutrient'), isTrue);
      final old = _read([
        'Per 100 g',
        'Cho1estero1 (mg) 5.4',
      ], o: LabelReadOptions.legacy);
      expect(old.nutrition.value(Nutrient.cholesterol), isNull);
    });

    test('ingredient words repaired from the vocabulary, flagged', () {
      final r = _read([
        'INGREDIENTS: Carbonated Watr, Sugr, Barley Malt, Quilaia Extract.',
      ]);
      expect(
        r.ingredientsText.value,
        'Carbonated Water, Sugar, Barley Malt, Quillaia Extract.',
      );
      expect(r.ingredientsText.flags, contains(FieldFlag.spellingRepaired));
      expect(r.ingredients.map((i) => i.text), contains('Sugar'));
      expect(
        r.repairs.where((x) => x.where == 'ingredient').map((x) => x.from),
        ['Watr', 'Sugr', 'Quilaia'],
      );
    });

    test('vocabulary from app/assets/food/ingredients.json', () {
      final json = jsonDecode(
        File('assets/food/ingredients.json').readAsStringSync(),
      );
      final v2 = LabelVocabulary.withIngredientsJson(json);
      expect(v2.ingredient, containsAll(['rice', 'wheat', 'paddy']));
      expect(
        v2.ingredient.length,
        greaterThan(builtInVocabulary.ingredient.length),
      );
      expect(
        LabelVocabulary.withIngredientsJson('junk').ingredient,
        isNotEmpty,
      );
      final r = readLabel(
        _lines(['INGREDIENTS: Parboiled Rics, Jowar Flour']),
        options: LabelReadOptions(vocabulary: v2),
      );
      expect(r.ingredientsText.value, 'Parboiled Rice, Jowar Flour');
    });
  });
}
