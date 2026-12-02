// ADDENDUM G1-B: the data contract on FoodEntry (sugars_g, fiber_g, salt_g,
// sat_fat_g, grams, portion), backwards compatibility and unknown keys; pack
// size on the product; net-quantity parsing from label boxes; the portion
// math; last portion per food; recents; allergens; crosscheck storage.
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:gymbuddy/food_flow/portion.dart';
import 'package:gymbuddy/food_flow/portion_memory.dart';
import 'package:gymbuddy/food_flow/scan_tray.dart' show allergensOf;
import 'package:gymbuddy/food_model.dart';
import 'package:gymbuddy/label_read/label_read.dart';
import 'package:gymbuddy/label_ui/label_store.dart';
import 'package:gymbuddy/label_ui/label_values.dart';
import 'package:gymbuddy/label_ui/net_quantity.dart';
import 'package:gymbuddy/product_store.dart';

import 'label_ui_logic_test.dart' show box, table;

OffProduct chips({double? pack = 52, String? unit, double? serving = 26}) => OffProduct(
  barcode: '8901491101837',
  name: 'Masala chips',
  brands: 'Crunchy',
  kcal100: 540,
  protein100: 7,
  carbs100: 52,
  fat100: 33,
  servingG: serving,
  servingSize: serving == null ? null : '${fmtNum(serving)} g',
  packG: pack,
  packUnit: unit,
  more: {'sugars': 3, 'fiber': 4, 'salt': 1.6, 'sat_fat': 14},
);

void main() {
  group('FoodEntry G1-B keys', () {
    test('old entries serialise exactly as before (no new keys)', () {
      final old = {
        'id': 'a1',
        'date': '2026-11-07',
        'time': '08:30',
        'meal': 'breakfast',
        'name': 'Idli',
        'quantity': '3',
        'calories': 180.0,
        'protein_g': 6.0,
        'carbs_g': 36.0,
        'fat_g': 1.0,
        'barcode': null,
        'source': 'manual',
        'updated_at': '2026-11-07T03:00:00Z',
        'deleted': false,
      };
      final e = FoodEntry.fromJson(old);
      expect(e.toJson(), old);
      expect(e.grams, isNull);
      expect(e.portion, isNull);
      expect(jsonDecode(e.toRow()['extra'] as String), isEmpty);
    });

    test('typed fields serialise to exactly the contract keys (wire + local row)', () {
      final e = FoodEntry(date: '2026-11-07', time: '13:00', name: 'Chips', calories: 140)
        ..sugarsG = 0.8
        ..fiberG = 1
        ..saltG = 0.42
        ..satFatG = 3.6
        ..grams = 26
        ..portion = FoodPortion(kind: 'fraction', value: 0.5, packG: 52);
      final j = e.toJson();
      for (final k in ['sugars_g', 'fiber_g', 'salt_g', 'sat_fat_g', 'grams', 'portion']) {
        expect(j.containsKey(k), isTrue, reason: k);
      }
      expect(j['portion'], {'kind': 'fraction', 'value': 0.5, 'pack_g': 52.0, 'basis': 'per100'});
      // wire round trip
      final back = FoodEntry.fromJson(jsonDecode(jsonEncode(j)) as Map<String, dynamic>);
      expect(back.sugarsG, 0.8);
      expect(back.saltG, 0.42);
      expect(back.grams, 26);
      expect(back.portion, e.portion);
      expect(back.extra, isEmpty, reason: 'typed keys never also sit in extra');
      // local DB row: no new columns, the keys live in the extra JSON column
      final row = e.toRow();
      expect(row.keys.toSet().intersection(FoodEntry.g1Keys), isEmpty);
      final fromRow = FoodEntry.fromRow({...row, 'user_id': ''});
      expect(fromRow.toJson()..remove('updated_at'), j..remove('updated_at'));
    });

    test('unknown keys are preserved (top level and inside portion); a bad portion is kept raw', () {
      final j = {
        'id': 'x',
        'date': '2026-11-07',
        'time': '10:00',
        'name': 'Juice',
        'calories': 90,
        'updated_at': '2026-11-07T04:00:00Z',
        'future_key': {'a': 1},
        'portion': {'kind': 'pack', 'value': 1, 'pack_g': 200, 'basis': 'per100', 'unit': 'ml', 'approx': true, 'later': 'x'},
        'grams': 200,
      };
      final e = FoodEntry.fromJson(j);
      expect(e.extra['future_key'], {'a': 1});
      expect(e.portion!.approx, isTrue);
      expect(e.portion!.unit, 'ml');
      expect(e.toJson()['portion']['later'], 'x');
      expect(e.toJson()['future_key'], {'a': 1});
      // eat again keeps everything
      final again = e.copyTo(DateTime(2026, 11, 8, 9));
      expect(again.portion, e.portion);
      expect(again.grams, 200);

      final bad = FoodEntry.fromJson({...j, 'portion': 'half a pack', 'grams': 'lots'});
      expect(bad.portion, isNull);
      expect(bad.grams, isNull);
      expect(bad.toJson()['portion'], 'half a pack', reason: 'not understood = kept as it was');
      expect(bad.toJson()['grams'], 'lots');
    });
  });

  group('pack size on the product', () {
    test('pack_g / pack_unit round trip through the cache json and fill only empty', () {
      final p = chips(pack: 330, unit: 'ml');
      final back = OffProduct.fromCache(jsonDecode(jsonEncode(p.toJson())) as Map<String, dynamic>);
      expect(back.packG, 330);
      expect(back.packUnit, 'ml');
      final empty = OffProduct(barcode: p.barcode)..fillFrom(p);
      expect(empty.packG, 330);
      expect(empty.toServerJson()['quantity'], '330 ml');
      final old = OffProduct.fromCache({'barcode': '1', 'name': 'old'});
      expect(old.packG, isNull);
    });

    test('a confirmed label reading puts the net quantity on the product', () {
      final p = OffProduct(barcode: '1');
      final changed = applyConfirmation(p, LabelConfirmation(values: const {}, packG: 200, packUnit: 'g'));
      expect(changed, isTrue);
      expect(p.packG, 200);
      expect(p.packUnit, 'g');
    });
  });

  group('net quantity', () {
    test('free text amounts', () {
      expect(parseNetAmount('200 g')!.amount, 200);
      expect(parseNetAmount('1 kg')!.amount, 1000);
      expect(parseNetAmount('1.5 L')!.amount, 1500);
      expect(parseNetAmount('1,5 l')!.unit, 'ml');
      expect(parseNetAmount('500ml')!.unit, 'ml');
      expect(parseNetAmount('6 x 35 g')!.amount, 210);
      expect(parseNetAmount('35 gms')!.amount, 35);
      expect(parseNetAmount('no amount'), isNull);
      expect(parseNetAmount('0 g'), isNull);
      expect(parseNetAmount('90000 kg'), isNull, reason: 'not believable');
    });

    test('from label boxes: same box, the box to the right, the box below', () {
      expect(netQuantityFromBoxes([box('NET QTY: 52 g', 10, 10)])!.amount, 52);
      final right = [box('Net Wt.', 10, 10, w: 70), box('1 kg', 120, 12, w: 40), box('MRP Rs 99', 10, 60)];
      final r = netQuantityFromBoxes(right)!;
      expect(r.amount, 1000);
      expect(r.sources.map((b) => b.text), ['Net Wt.', '1 kg']);
      final below = [box('Net Content', 10, 10, w: 110), box('330 ml', 20, 34, w: 60)];
      expect(netQuantityFromBoxes(below)!.amount, 330);
      expect(netQuantityFromBoxes(below)!.isLiquid, isTrue);
      // a serving size or a per-100 line is NOT a net quantity (never guessed)
      expect(netQuantityFromBoxes([box('Serving Size 330ml', 10, 10), box('Per 100ml', 10, 40)]), isNull);
      expect(netQuantityFromBoxes(table([('Energy', '452 kcal')])), isNull);
    });

    test('the review draft carries it', () {
      final boxes = table([('Energy', '452 kcal'), ('Protein', '6.2 g')], after: ['Net Quantity: 200g']);
      final d = draftFrom(readLabel(boxes), net: netQuantityFromBoxes(boxes));
      expect(d.netQuantity!.amount, 200);
    });
  });

  group('portion math', () {
    test('options: Whole pack, 1/2, 1/4, 1 serving', () {
      final c = FoodChoice.product(chips());
      expect(portionOptions(c).map((o) => o.label), ['Whole pack', '1/2', '1/4', '1 serving']);
      expect(c.packG, 52);
      expect(c.servingG, 26);
    });

    test('grams, nutrients and labels per kind', () {
      final c = FoodChoice.product(chips());
      final o = {for (final x in portionOptions(c)) x.id: x.portion};
      expect(gramsOf(c, o['pack']!), 52);
      expect(gramsOf(c, o['half']!), 26);
      expect(gramsOf(c, o['quarter']!), 13);
      expect(gramsOf(c, o['serving']!), 26);
      expect(nutrientsOf(c, o['pack']!)!.kcal, closeTo(280.8, 1e-9));
      expect(portionLabel(c, o['pack']!), 'Whole pack (52 g)');
      expect(portionLabel(c, o['half']!), '1/2 pack (26 g)');
      expect(portionLabel(c, o['serving']!), '1 serving (26 g)');
      final g = gramsPortion(c, 40);
      expect(gramsOf(c, g), 40);
      expect(portionLabel(c, g), '40 g');
    });

    test('the entry: amounts EATEN in the old keys, G1 keys filled', () {
      final c = FoodChoice.product(chips());
      final p = portionOptions(c).firstWhere((o) => o.id == 'half').portion;
      final e = entryFor(c, p, date: '2026-11-07', at: DateTime(2026, 11, 7, 16), meal: 'snack');
      expect(e.calories, 140); // 540 * 0.26 = 140.4
      expect(e.proteinG, 1.8);
      expect(e.carbsG, 13.5);
      expect(e.fatG, 8.6);
      expect(e.sugarsG, 0.8);
      expect(e.fiberG, 1);
      expect(e.saltG, 0.42);
      expect(e.satFatG, 3.6);
      expect(e.grams, 26);
      expect(e.portion!.toJson(), {'kind': 'fraction', 'value': 0.5, 'pack_g': 52.0, 'basis': 'per100'});
      expect(e.quantity, '1/2 pack (26 g)');
      expect(e.barcode, '8901491101837');
      expect(e.meal, 'snack');
    });

    test('drinks: 1 ml = 1 g, marked approximate', () {
      final c = FoodChoice.product(chips(pack: 330, unit: 'ml', serving: null));
      expect(c.liquid, isTrue);
      final whole = portionOptions(c).first.portion;
      expect(whole.approx, isTrue);
      expect(whole.unit, 'ml');
      final e = entryFor(c, whole, date: '2026-11-07');
      expect(e.grams, 330);
      expect(e.toJson()['portion']['approx'], isTrue);
      expect(portionLabel(c, gramsPortion(c, 250)), '250 ml (about 250 g)');
      // a product without a known pack: "100 ml" and the slider
      final noPack = FoodChoice.product(chips(pack: null, serving: null)..quantity = null);
      expect(portionOptions(noPack).map((o) => o.label), ['100 g']);
    });

    test('OFF quantity text gives the pack size when the label did not', () {
      final c = FoodChoice.product(chips(pack: null)..quantity = '1 L');
      expect(c.packG, 1000);
      expect(c.liquid, isTrue);
    });

    test('a food logged before: per 100 g again when grams are known, else 1x / half / double', () {
      final c = FoodChoice.product(chips());
      final first = entryFor(c, gramsPortion(c, 40), date: '2026-11-06');
      final again = FoodChoice.entry(first);
      expect(again.per100!.kcal, closeTo(540, 1));
      expect(gramsOf(again, gramsPortion(again, 20)), 20);

      final oldEntry = FoodEntry(date: '2026-11-01', time: '13:00', name: 'Rice bowl', quantity: '1 bowl', calories: 300, carbsG: 60);
      final t = FoodChoice.entry(oldEntry);
      expect(t.per100, isNull);
      final opts = portionOptions(t);
      expect(opts.map((o) => o.label), ['1x', '1/2', '2x']);
      final dbl = opts.last.portion;
      final e = entryFor(t, dbl, date: '2026-11-07');
      expect(e.calories, 600);
      expect(e.carbsG, 120);
      expect(e.portion!.basis, 'perserving');
      expect(e.quantity, '2 x 1 bowl');
      expect(e.grams, isNull, reason: 'grams of a bowl are not known');
    });

    test('no nutrition data: the amount is noted, kcal only when typed', () {
      final c = FoodChoice.named('Gongura', kindLabel: 'Ingredient');
      expect(c.hasNutrition, isFalse);
      final e = entryFor(c, gramsPortion(c, 50), date: '2026-11-07');
      expect(e.calories, 0);
      expect(e.grams, 50);
      expect(entryFor(c, gramsPortion(c, 50), date: '2026-11-07', kcalOverride: 25).calories, 25);
    });

    test('default portion: remembered when it fits, else whole small pack / serving', () {
      final c = FoodChoice.product(chips());
      expect(defaultPortion(c).kind, 'pack');
      final big = FoodChoice.product(chips(pack: 1000));
      expect(defaultPortion(big).kind, 'serving');
      final half = FoodPortion(kind: 'fraction', value: 0.5, packG: 52);
      expect(defaultPortion(c, remembered: half), half);
      expect(defaultPortion(c, remembered: FoodPortion(kind: 'grams', value: 30)).value, 30);
      // a remembered pack portion does not fit a product without a pack size
      final noPack = FoodChoice.product(chips(pack: null));
      expect(defaultPortion(noPack, remembered: half).kind, 'serving');
      expect(sliderMax(c), greaterThanOrEqualTo(500));
    });
  });

  group('last portion per food, recents, allergens', () {
    test('portion memory remembers per food and is capped', () async {
      final store = MemoryPortionStore();
      var t = DateTime.utc(2026, 11, 7);
      final m = PortionMemory(store: store, clock: () => t = t.add(const Duration(minutes: 1)));
      final half = FoodPortion(kind: 'fraction', value: 0.5, packG: 52);
      await m.remember('barcode:1', half);
      expect(await m.last('barcode:1'), half);
      expect(await m.last('barcode:2'), isNull);
      for (var i = 0; i < PortionMemory.cap + 5; i++) {
        await m.remember('name:food $i', FoodPortion(kind: 'grams', value: 10));
      }
      final all = jsonDecode(store.value!) as Map;
      expect(all.length, PortionMemory.cap);
      expect(all.containsKey('barcode:1'), isFalse, reason: 'the oldest goes first');
      store.value = 'not json';
      expect(await m.last('x'), isNull);
    });

    test('recents: newest first, one per name, deleted skipped', () {
      FoodEntry e(String n, String d, String t, {bool del = false}) =>
          FoodEntry(date: d, time: t, name: n, deleted: del);
      final l = recentDistinct([
        e('Idli', '2026-11-05', '08:00'),
        e('Chips', '2026-11-06', '16:00'),
        e('idli ', '2026-11-07', '08:00'),
        e('Gone', '2026-11-08', '08:00', del: true),
      ]);
      expect(l.map((x) => x.name), ['idli ', 'Chips']);
    });

    test('allergens from the label reading, else from "Contains:" in the ingredients', () {
      final p = OffProduct(barcode: '1', ingredientsText: 'Wheat flour, sugar. Contains: wheat, milk and soy.');
      expect(allergensOf(p, null), ['wheat', 'milk', 'soy']);
      final rec = LabelRecord(barcode: '1', read: {'allergens': ['milk']});
      expect(allergensOf(p, rec), ['milk']);
      expect(allergensOf(OffProduct(barcode: '2'), null), isEmpty);
    });
  });

  group('crosscheck storage', () {
    late Directory tmp;
    setUp(() {
      tmp = Directory.systemTemp.createTempSync('gb_g1b_');
      ProductStore.dirOverride = tmp.path;
    });
    tearDown(() {
      ProductStore.dirOverride = null;
      try {
        tmp.deleteSync(recursive: true);
      } catch (_) {}
    });

    test('one confirmed field keeps the others; a change is a correction', () async {
      await LabelStore.save(
        LabelRecord(barcode: '89', confirmed: {'values': {'protein_g': 6.2, 'fat_g': 20.0}}),
      );
      await LabelStore.confirmField('89', 'protein_g', 6.2, read: 6.2);
      var r = (await LabelStore.load('89'))!;
      expect(r.corrections, isEmpty, reason: '"This is right" is not a correction');
      expect(r.confirmedValues['protein_g'], 6.2);
      await LabelStore.confirmField('89', 'energy_kcal', 425, read: 452);
      r = (await LabelStore.load('89'))!;
      expect(r.confirmedValues, {'protein_g': 6.2, 'fat_g': 20.0, 'energy_kcal': 425.0});
      expect(r.corrections.single, containsPair('field', 'energy_kcal'));
      expect(r.corrections.single['read'], 452);
      expect(r.corrections.single['via'], 'crosscheck');
      expect((r.extra['crosschecked'] as Map).keys, containsAll(['protein_g', 'energy_kcal']));
    });
  });
}
