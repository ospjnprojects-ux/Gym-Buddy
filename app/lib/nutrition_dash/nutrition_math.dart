/// ADDENDUM G1-C: pure sums for the nutrition dashboard and the home-screen
/// widget. No Flutter, no clock: callers pass the days.
library;

import '../food_model.dart';
import 'nutrition_adapter.dart';

/// One nutrient over several entries: the sum of the entries that KNOW it.
/// [value] is null when none of them does (shown as "not recorded").
class NutrientSum {
  const NutrientSum(this.value, this.known, this.total);
  final double? value;

  /// Entries that recorded it / all entries.
  final int known, total;

  bool get isUnknown => value == null;
  bool get isPartial => value != null && known < total;

  static NutrientSum of(Iterable<double?> values) {
    double? sum;
    var k = 0, n = 0;
    for (final v in values) {
      n++;
      if (v == null) continue;
      k++;
      sum = (sum ?? 0) + v;
    }
    return NutrientSum(sum, k, n);
  }
}

/// Share of energy from protein, carbs and fat (4 / 4 / 9 kcal per g), each
/// 0..1 of the energy those three macros carry. Unknown macros count as 0 g
/// INSIDE the share only when at least one macro is known.
class EnergyShares {
  const EnergyShares(this.proteinKcal, this.carbsKcal, this.fatKcal);
  final double proteinKcal, carbsKcal, fatKcal;
  double get total => proteinKcal + carbsKcal + fatKcal;
  double get protein => total <= 0 ? 0 : proteinKcal / total;
  double get carbs => total <= 0 ? 0 : carbsKcal / total;
  double get fat => total <= 0 ? 0 : fatKcal / total;

  /// Whole percentages that add up to exactly 100 (largest remainder).
  List<int> get percents {
    final raw = [protein * 100, carbs * 100, fat * 100];
    final base = [for (final r in raw) r.floor()];
    var left = 100 - base.fold<int>(0, (a, b) => a + b);
    final order = [0, 1, 2]..sort((a, b) => (raw[b] - base[b]).compareTo(raw[a] - base[a]));
    for (final i in order) {
      if (left <= 0) break;
      if (raw[i] > 0) {
        base[i]++;
        left--;
      }
    }
    return base;
  }
}

/// Everything the dashboard shows for a set of entries (one day or a week).
class NutritionSummary {
  NutritionSummary._(this.facts, this.kcal, this.protein, this.carbs, this.fat, this.sugars, this.fiber, this.salt, this.satFat);

  factory NutritionSummary.of(Iterable<FoodEntry> entries) {
    final f = [for (final e in entries) if (!e.deleted) NutritionFacts.of(e)]
      ..sort((a, b) {
        final d = a.entry.date.compareTo(b.entry.date);
        return d != 0 ? d : a.entry.time.compareTo(b.entry.time);
      });
    return NutritionSummary._(
      f,
      f.fold<double>(0, (a, x) => a + x.kcal),
      NutrientSum.of(f.map((x) => x.protein)),
      NutrientSum.of(f.map((x) => x.carbs)),
      NutrientSum.of(f.map((x) => x.fat)),
      NutrientSum.of(f.map((x) => x.sugars)),
      NutrientSum.of(f.map((x) => x.fiber)),
      NutrientSum.of(f.map((x) => x.salt)),
      NutrientSum.of(f.map((x) => x.satFat)),
    );
  }

  /// Entries in time order (date, then time).
  final List<NutritionFacts> facts;
  final double kcal;
  final NutrientSum protein, carbs, fat, sugars, fiber, salt, satFat;

  int get count => facts.length;
  bool get isEmpty => facts.isEmpty;

  /// Entries without any of protein / carbs / fat.
  int get withoutMacros => facts.where((x) => !x.hasMacros).length;
  int get approxCount => facts.where((x) => x.approx).length;

  /// Null when no entry knows any macro (no pie, not a zero pie).
  EnergyShares? get shares {
    if (protein.isUnknown && carbs.isUnknown && fat.isUnknown) return null;
    final s = EnergyShares(
      (protein.value ?? 0) * kcalPerGProtein,
      (carbs.value ?? 0) * kcalPerGCarbs,
      (fat.value ?? 0) * kcalPerGFat,
    );
    return s.total <= 0 ? null : s;
  }
}

/// Monday of the week that holds [d] (local date, no time).
DateTime weekStart(DateTime d) {
  final day = DateTime(d.year, d.month, d.day);
  return day.subtract(Duration(days: day.weekday - 1));
}

/// The seven dates (Monday first) of the week that holds [d].
List<DateTime> weekDays(DateTime d) {
  final s = weekStart(d);
  return [for (var i = 0; i < 7; i++) DateTime(s.year, s.month, s.day + i)];
}

/// A week: one summary per day plus the whole week.
class WeekNutrition {
  WeekNutrition(this.days, Iterable<FoodEntry> entries)
    : perDay = [for (final d in days) NutritionSummary.of(entries.where((e) => e.date == ymd(d)))],
      total = NutritionSummary.of(entries.where((e) => days.any((d) => ymd(d) == e.date)));

  final List<DateTime> days;
  final List<NutritionSummary> perDay;
  final NutritionSummary total;

  int get loggedDays => perDay.where((s) => !s.isEmpty).length;

  /// Average kcal per LOGGED day (empty days are not counted as 0 kcal).
  double? get avgKcal => loggedDays == 0 ? null : total.kcal / loggedDays;
}

/// What the home-screen food widget shows (written as JSON to the native side).
Map<String, Object?> foodWidgetData(Iterable<FoodEntry> today, {required DateTime now, int kcalGoal = 0}) {
  final s = NutritionSummary.of(today);
  final sh = s.shares;
  double? r(double? v) => v == null ? null : double.parse(v.toStringAsFixed(1));
  return {
    'date': ymd(now),
    'kcal': s.kcal.round(),
    if (kcalGoal > 0) 'goal': kcalGoal,
    'protein': r(s.protein.value),
    'carbs': r(s.carbs.value),
    'fat': r(s.fat.value),
    // Bar lengths: energy share of each macro (0..1), null without macros.
    'shares': sh == null ? null : {'protein': r(sh.protein * 100), 'carbs': r(sh.carbs * 100), 'fat': r(sh.fat * 100)},
    'count': s.count,
    'updatedMs': now.millisecondsSinceEpoch,
  };
}
