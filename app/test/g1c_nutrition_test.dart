// ADDENDUM G1-C: the adapter (G1-B keys, unknown != 0, old entries) and the
// pure sums behind the nutrition dashboard and the food widget.
import 'package:flutter_test/flutter_test.dart';
import 'package:gymbuddy/food_model.dart';
import 'package:gymbuddy/nutrition_dash/nutrition_adapter.dart';
import 'package:gymbuddy/nutrition_dash/nutrition_math.dart';

import 'g1c_fixtures.dart';

void main() {
  group('adapter', () {
    test('an old entry (before 0.17.0) has unknown extras, never zero', () {
      final x = NutritionFacts.of(food('Dosa', kcal: 168, p: 4, c: 29, f: 4));
      expect([x.sugars, x.fiber, x.salt, x.satFat, x.grams, x.portion], everyElement(isNull));
      expect(x.approx, isFalse);
      expect(x.note, isNull);
      expect(x.hasMacros, isTrue);
    });

    test('G1-B keys are read from extra, numbers as text too; junk is unknown', () {
      final x = NutritionFacts.of(
        food('X', extra: {'sugars_g': '12,5', 'fiber_g': -1, 'salt_g': 'abc', 'sat_fat_g': double.nan, 'grams': 150}),
      );
      expect(x.sugars, 12.5);
      expect(x.fiber, isNull);
      expect(x.salt, isNull);
      expect(x.satFat, isNull);
      expect(x.grams, 150);
    });

    test('top-level wire keys (sync / server JSON) reach the adapter', () {
      final e = FoodEntry.fromJson({
        'id': 'w1',
        'date': '2026-11-05',
        'time': '09:00',
        'calories': 200,
        'sugars_g': 3,
        'sat_fat_g': 1.2,
        'portion': {'kind': 'serving', 'value': 2, 'pack_g': null, 'basis': 'perserving'},
      });
      final x = NutritionFacts.of(e);
      expect(x.sugars, 3);
      expect(x.satFat, 1.2);
      expect(x.portion!.label, '2 servings');
      expect(x.approx, isTrue, reason: 'servings without grams are an estimate');
      expect(x.note, 'about 2 servings (serving size unknown)');
    });

    test('the keys survive the database row format (extra column)', () {
      final e = fullDay()[1];
      final back = FoodEntry.fromRow(e.toRow());
      final x = NutritionFacts.of(back);
      expect(x.sugars, 4);
      expect(x.fiber, 6);
      expect(x.portion!.kind, 'pack');
      expect(x.portion!.packG, 80);
    });

    test('portion notes and approximate amounts', () {
      final d = {for (final e in fullDay()) e.name: NutritionFacts.of(e)};
      expect(d['Masala oats']!.approx, isFalse);
      expect(d['Masala oats']!.note, 'whole pack, 80 g');
      expect(d['Aavin milk']!.approx, isTrue);
      expect(d['Aavin milk']!.approxReason, 'ml counted as g');
      expect(d['Aavin milk']!.note, 'about 200 g (ml counted as g)');
      expect(d['Act II popcorn']!.note, 'about 1/2 pack (pack size unknown)');
      expect(d['Chapati and dal']!.hasMacros, isFalse);
      expect(const PortionInfo(kind: 'fraction', value: 0.25).label, '1/4 pack');
      expect(const PortionInfo(kind: 'fraction', value: 0.4).label, '40% of a pack');
      expect(const PortionInfo(kind: 'grams', value: 150).label, '150 g');
      expect(PortionInfo.parse({'kind': ''}), isNull);
      expect(PortionInfo.parse('pack'), isNull);
      expect(NutritionFacts.of(food('Juice', extra: {'portion': {'kind': 'grams', 'value': 250, 'approx': true}, 'grams': 250})).note,
          'about 250 g (approximate amount)');
    });
  });

  group('sums', () {
    test('a full day: kcal, macros, partial extras, time order, no deleted', () {
      final l = fullDay()..add(food('Deleted cake', time: '11:00', kcal: 999, p: 9)..deleted = true);
      final s = NutritionSummary.of(l);
      expect(s.count, 5);
      expect(s.kcal, 320 + 116 + 540 + 190 + 430);
      expect(s.protein.value, closeTo(32.4, 1e-9));
      expect(s.protein.known, 4);
      expect(s.protein.isPartial, isTrue);
      expect(s.sugars.value, closeTo(13.9, 1e-9));
      expect(s.sugars.known, 3);
      expect(s.fiber.value, closeTo(8.5, 1e-9));
      expect(s.fiber.known, 2);
      expect(s.withoutMacros, 1);
      expect(s.approxCount, 2);
      expect([for (final f in s.facts) f.entry.time], ['07:45', '10:30', '13:15', '16:40', '20:10']);
    });

    test('nobody recorded it = unknown, not 0; an empty day has no pie', () {
      final s = NutritionSummary.of([food('A', kcal: 100), food('B', kcal: 50)]);
      expect(s.sugars.isUnknown, isTrue);
      expect(s.sugars.value, isNull);
      expect(s.protein.isUnknown, isTrue);
      expect(s.shares, isNull);
      final empty = NutritionSummary.of(const []);
      expect(empty.isEmpty, isTrue);
      expect(empty.shares, isNull);
      expect(empty.kcal, 0);
    });

    test('energy shares use 4 / 4 / 9 kcal per g and percents add up to 100', () {
      final s = NutritionSummary.of([food('A', p: 25, c: 50, f: 10)]).shares!;
      expect(s.proteinKcal, 100);
      expect(s.carbsKcal, 200);
      expect(s.fatKcal, 90);
      expect(s.protein, closeTo(100 / 390, 1e-9));
      expect(s.percents, [26, 51, 23]);
      expect(s.percents.reduce((a, b) => a + b), 100);
      final only = NutritionSummary.of([food('B', p: 20)]).shares!;
      expect(only.percents, [100, 0, 0]);
    });

    test('week: Monday first, per day, average over logged days only', () {
      final days = weekDays(DateTime(2026, 11, 5, 15));
      expect(days.first, DateTime(2026, 11, 2));
      expect(days.last, DateTime(2026, 11, 8));
      expect(weekDays(DateTime(2026, 11, 8)).first, DateTime(2026, 11, 2));
      final w = WeekNutrition(days, [...fullDay(), ...weekRest(), food('Next week', date: '2026-11-09', kcal: 5000)]);
      expect(w.loggedDays, 5);
      expect(w.perDay[3].count, 5);
      expect(w.perDay[6].isEmpty, isTrue);
      expect(w.total.kcal, 1596 + 890 + 900 + 350 + 520);
      expect(w.avgKcal, closeTo((1596 + 890 + 900 + 350 + 520) / 5, 1e-9));
      expect(WeekNutrition(days, const []).avgKcal, isNull);
    });

    test('food widget data: today, goal, unknown macros stay null', () {
      final now = DateTime(2026, 11, 5, 18, 30);
      final m = foodWidgetData(fullDay(), now: now, kcalGoal: 2000);
      expect(m['date'], '2026-11-05');
      expect(m['kcal'], 1596);
      expect(m['goal'], 2000);
      expect(m['protein'], 32.4);
      expect(m['count'], 5);
      final sh = m['shares']! as Map;
      expect((sh['protein'] as double) + (sh['carbs'] as double) + (sh['fat'] as double), closeTo(100, 0.2));
      final none = foodWidgetData([food('A', kcal: 100)], now: now);
      expect(none.containsKey('goal'), isFalse);
      expect(none['protein'], isNull);
      expect(none['shares'], isNull);
      expect(foodWidgetData(const [], now: now)['kcal'], 0);
    });
  });
}
