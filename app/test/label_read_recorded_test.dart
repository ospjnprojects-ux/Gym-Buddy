// F1.1: the pure-Dart label parser on RECORDED OCR output of the 6 label
// photos of F1.0 (RapidOCR PP-OCRv6 small, raw photo; fixtures hold text and
// boxes only). Scored against the hand-typed truth exactly like
// tools/label_bench/score.py and combine.py, and compared with the Python
// prototype's numbers on the same input.
// ignore_for_file: avoid_print

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:gymbuddy/label_read/label_read.dart';

const _dir = 'test/fixtures/label_ocr';
const _photos = [
  '034340570480_ingredients',
  '034340570480_nutrition',
  '8904089996464_ingredients',
  '8904089996464_nutrition',
  '8906144570510_ingredients',
  '8906144570510_nutrition',
];

// Python prototype (tools/label_bench/parse_label.py) on the same 6 inputs,
// from tools/label_bench/results.json (rapid_v6s raw) + combine.py.
const _protoOk = 48, _protoFields = 54, _protoWrong = 3;
const _protoMergedOk = 26, _protoMergedWrong = 1;
const _protoItemsExact = 13, _protoWordsLcs = 68;
const _protoAdditivesOk = 5, _protoAdditivesExtra = 2;
const _protoAllergensOk = 4, _protoAllergensExtra = 1;

Map<String, dynamic> _json(String name) =>
    jsonDecode(File('$_dir/$name.json').readAsStringSync())
        as Map<String, dynamic>;

final Map<String, dynamic> _truth =
    _json('truth')['products'] as Map<String, dynamic>;

List<String> _words(String s) =>
    RegExp(r'[a-z]+|\d+[a-z]?')
        .allMatches(s.toLowerCase())
        .map((m) => m.group(0)!)
        .toList();

int _lcs(List<String> a, List<String> b) {
  var prev = List<int>.filled(b.length + 1, 0);
  for (var i = 0; i < a.length; i++) {
    final cur = List<int>.filled(b.length + 1, 0);
    for (var j = 0; j < b.length; j++) {
      cur[j + 1] = a[i] == b[j]
          ? prev[j] + 1
          : (prev[j + 1] > cur[j] ? prev[j + 1] : cur[j]);
    }
    prev = cur;
  }
  return prev[b.length];
}

class _Score {
  int ok = 0, wrong = 0, fields = 0, wrongFlagged = 0;
  final perField = <String, String>{};
}

_Score _scoreNutrition(LabelReading r, Map<String, dynamic> tr) {
  final s = _Score();
  final truthN = tr['nutrition'] as Map<String, dynamic>;
  for (final e in truthN.entries) {
    s.fields++;
    final n = Nutrient.byKey(e.key)!;
    final got = r.nutrition.field(n);
    final want = (e.value as num).toDouble();
    if (got?.value == null) {
      s.perField[e.key] = 'missing';
    } else if ((got!.value! - want).abs() < 1e-6) {
      s.ok++;
      s.perField[e.key] = 'ok';
    } else {
      s.wrong++;
      if (got.isSuspect) s.wrongFlagged++;
      s.perField[e.key] = 'WRONG ${got.value}';
    }
  }
  return s;
}

void main() {
  final readings = <String, LabelReading>{};
  setUpAll(() {
    for (final p in _photos) {
      readings[p] = readLabel(OcrBox.fromRapidOcrJson(_json(p)));
    }
  });

  test('per photo: nutrition fields >= the prototype (48/54)', () {
    var ok = 0, fields = 0, wrong = 0, flagged = 0;
    for (final p in _photos) {
      final tr = _truth[p.split('_').first] as Map<String, dynamic>;
      final s = _scoreNutrition(readings[p]!, tr);
      ok += s.ok;
      fields += s.fields;
      wrong += s.wrong;
      flagged += s.wrongFlagged;
      print('$p: ${s.ok}/${s.fields} ok, ${s.wrong} wrong  ${s.perField}');
    }
    print(
      'PER PHOTO: $ok/$fields correct (${(100 * ok / fields).round()}%), '
      '$wrong wrong ($flagged flagged) | prototype $_protoOk/$_protoFields, '
      '$_protoWrong wrong',
    );
    expect(fields, _protoFields);
    expect(ok, greaterThanOrEqualTo(_protoOk));
    expect(wrong, lessThanOrEqualTo(_protoWrong));
  });

  test('two photos merged: >= the prototype (26/27)', () {
    var ok = 0, fields = 0, wrong = 0;
    for (final bc in _truth.keys) {
      final m = mergeReadings(
        readings['${bc}_ingredients']!,
        readings['${bc}_nutrition']!,
      );
      final s = _scoreNutrition(m, _truth[bc] as Map<String, dynamic>);
      ok += s.ok;
      fields += s.fields;
      wrong += s.wrong;
      print(
        'MERGED $bc: ${s.ok}/${s.fields}, ${s.wrong} wrong, '
        'checks ${m.checks.where((c) => c.passed != null).toList()}  ${s.perField}',
      );
    }
    print(
      'MERGED: $ok/$fields (${(100 * ok / fields).round()}%), $wrong wrong '
      '| prototype $_protoMergedOk/27, $_protoMergedWrong wrong',
    );
    expect(ok, greaterThanOrEqualTo(_protoMergedOk));
    expect(wrong, lessThanOrEqualTo(_protoMergedWrong));
  });

  test('ingredients, additives, allergens >= the prototype', () {
    var items = 0, itemsTot = 0, w = 0, wTot = 0;
    var addOk = 0, addTot = 0, addExtra = 0;
    var alOk = 0, alTot = 0, alExtra = 0;
    for (final p in _photos) {
      final r = readings[p]!;
      final tr = _truth[p.split('_').first] as Map<String, dynamic>;
      final truthItems = (tr['ingredients'] as List).cast<String>();
      final it = r.ingredients
          .where((x) => truthItems.contains(x.text.toLowerCase().trim()))
          .length;
      final tw = _words(tr['ingredients_text'] as String);
      final gw = _words(r.ingredients.map((i) => i.text).join(' '));
      final l = _lcs(tw, gw);
      final ta = (tr['additives'] as List).cast<String>().toSet();
      final ga = r.additives.toSet();
      final tal = (tr['allergens'] as List).cast<String>().toSet();
      final gal = r.allergens.toSet();
      items += it;
      itemsTot += truthItems.length;
      w += l;
      wTot += tw.length;
      addOk += ta.intersection(ga).length;
      addTot += ta.length;
      addExtra += ga.difference(ta).length;
      alOk += tal.intersection(gal).length;
      alTot += tal.length;
      alExtra += gal.difference(tal).length;
      print(
        '$p: items $it/${truthItems.length}, words $l/${tw.length}, '
        'additives ${r.additives}, allergens ${r.allergens}',
      );
    }
    print(
      'INGREDIENTS: items exact $items/$itemsTot (proto $_protoItemsExact), '
      'words $w/$wTot (proto $_protoWordsLcs), additives $addOk/$addTot '
      '+$addExtra extra (proto $_protoAdditivesOk +$_protoAdditivesExtra), '
      'allergens $alOk/$alTot +$alExtra extra (proto $_protoAllergensOk '
      '+$_protoAllergensExtra)',
    );
    expect(items, greaterThanOrEqualTo(_protoItemsExact));
    expect(w, greaterThanOrEqualTo(_protoWordsLcs));
    expect(addOk, greaterThanOrEqualTo(_protoAdditivesOk));
    expect(addExtra, lessThanOrEqualTo(_protoAdditivesExtra));
    expect(alOk, greaterThanOrEqualTo(_protoAllergensOk));
    expect(alExtra, lessThanOrEqualTo(_protoAllergensExtra));
  });

  test('serving size / servings per pack: never wrong, never invented', () {
    var ok = 0, total = 0;
    for (final p in _photos) {
      final r = readings[p]!;
      final tr = _truth[p.split('_').first] as Map<String, dynamic>;
      final size = tr['serving_size'] as String?;
      final wantSize = size == null
          ? null
          : double.parse(RegExp(r'[\d.]+').firstMatch(size)!.group(0)!);
      final wantPack = (tr['servings_per_pack'] as num?)?.toDouble();
      for (final (got, want) in [
        (r.serving.size.value, wantSize),
        (r.serving.perPack.value, wantPack),
      ]) {
        total++;
        if (want == null) {
          expect(got, isNull, reason: '$p invented a serving value');
          ok++;
        } else if (got != null) {
          expect(got, want, reason: p);
          ok++;
        }
      }
    }
    print('SERVING: $ok/$total correct (rest missing, none wrong)');
  });

  test('Coolberg: serving 330 ml, 1 per pack, per 100 ml, RDA ignored', () {
    for (final p in ['034340570480_nutrition', '8906144570510_nutrition']) {
      final r = readings[p]!;
      expect(r.serving.size.value, 330, reason: p);
      expect(r.serving.sizeUnit, 'ml', reason: p);
      expect(r.serving.perPack.value, 1, reason: p);
      expect(r.nutrition.per100Unit, 'ml', reason: p);
      expect(r.nutrition.perServing, isEmpty, reason: p);
    }
    final r = readings['034340570480_nutrition']!;
    // the 6.73% next to energy and 64.68% next to added sugars are ignored
    expect(r.nutrition.value(Nutrient.energyKcal), 40.8);
    expect(r.nutrition.value(Nutrient.addedSugars), 9.8);
    expect(r.checksPass, isTrue);
  });

  test('Heritage curd: no serving invented; "12g" saturated is a flagged '
      'repair, never silent', () {
    final r = readings['8904089996464_nutrition']!;
    expect(r.serving.size.value, isNull);
    expect(r.serving.perPack.value, isNull);
    // the detector missed the Energy..Total Sugars line: stays empty
    expect(r.nutrition.value(Nutrient.energyKcal), isNull);
    expect(r.nutrition.value(Nutrient.protein), isNull);
    final sat = r.nutrition.field(Nutrient.saturatedFat)!;
    expect(sat.value, 1.2);
    expect(sat.readValue, 12);
    expect(sat.flags, contains(FieldFlag.decimalRepaired));
    expect(sat.confidence, lessThanOrEqualTo(0.4));
    expect(r.readPassedChecks, isFalse);
    expect(r.notes.join(' '), contains('saturated_fat_g'));
  });

  test('source boxes point at the label and the value', () {
    final r = readings['034340570480_nutrition']!;
    final f = r.nutrition.field(Nutrient.sodium)!;
    expect(f.sources, isNotEmpty);
    final text = f.sources.map((b) => b.text).join(' ');
    expect(text, contains('2.34'));
    expect(text.toLowerCase(), contains('sodium'));
    // the geometric fallback (energy label one row below its value)
    final ing = readings['034340570480_ingredients']!;
    final e = ing.nutrition.field(Nutrient.energyKcal)!;
    expect(e.value, 40.8);
    expect(e.flags, contains(FieldFlag.geometricMatch));
    expect(e.sources.map((b) => b.text).join(' '), contains('40.8'));
    expect(ing.ingredientsText.sources, isNotEmpty);
  });
}
