/// BODY WEIGHT, NUTRITION and PROGRESS PHOTO data (ADDENDUM R items 3-5).
/// Everything is local (check-ins and the diet log never sync). Pure Dart;
/// the clock is injected.
library;

import '../food_model.dart';
import '../workout_model.dart';

// ------------------------------------------------------------ body weight

class WeightPoint {
  const WeightPoint(this.at, this.date, this.kg);
  final DateTime at;

  /// "YYYY-MM-DD" of the workout.
  final String date;
  final double kg;
}

DateTime _when(Workout w) =>
    DateTime.tryParse(w.checkin?.at ?? '')?.toLocal() ??
    DateTime.tryParse(w.endAt ?? w.startAt ?? '')?.toLocal() ??
    DateTime.tryParse(w.date) ??
    DateTime(1970);

/// Check-in body weights, oldest first (kg).
List<WeightPoint> buildWeightSeries(Iterable<Workout> sessions) => [
  for (final w in sessions)
    if (!w.deleted && w.checkin?.bodyWeightKg != null) WeightPoint(_when(w), w.date, w.checkin!.bodyWeightKg!),
]..sort((a, b) => a.at.compareTo(b.at));

// -------------------------------------------------------------- nutrition

enum NutritionRange { week, month }

int rangeDays(NutritionRange r) => r == NutritionRange.week ? 7 : 30;

class NutritionDay {
  const NutritionDay({
    required this.day,
    required this.kcal,
    required this.protein,
    required this.carbs,
    required this.fat,
    required this.count,
  });

  /// Local midnight.
  final DateTime day;
  final double kcal, protein, carbs, fat;

  /// Entries logged that day (0 = nothing logged).
  final int count;

  String get date => localDate(day);
  double get macros => protein + carbs + fat;
}

/// The last 7 / 30 days ending today (oldest first), empty days included.
List<NutritionDay> buildNutrition(
  Iterable<FoodEntry> entries, {
  required DateTime now,
  NutritionRange range = NutritionRange.week,
}) {
  final t = now.toLocal();
  final n = rangeDays(range);
  final days = [for (var i = n - 1; i >= 0; i--) DateTime(t.year, t.month, t.day - i)];
  final by = <String, List<FoodEntry>>{};
  final from = localDate(days.first), to = localDate(days.last);
  for (final e in entries) {
    if (e.deleted || e.date.compareTo(from) < 0 || e.date.compareTo(to) > 0) continue;
    (by[e.date] ??= []).add(e);
  }
  return [
    for (final d in days)
      () {
        final s = dayTotals(by[localDate(d)] ?? const []);
        return NutritionDay(
          day: d,
          kcal: s.kcal,
          protein: s.protein ?? 0,
          carbs: s.carbs ?? 0,
          fat: s.fat ?? 0,
          count: s.count,
        );
      }(),
  ];
}

/// Average kcal over the days that have entries (0 when none).
double averageKcal(List<NutritionDay> days) {
  final l = days.where((d) => d.count > 0).toList();
  return l.isEmpty ? 0 : l.fold(0.0, (a, d) => a + d.kcal) / l.length;
}

// ----------------------------------------------------------------- photos

class DayPhoto {
  const DayPhoto(this.photo, this.workoutId, this.title);
  final MediaRef photo;
  final String workoutId, title;
}

class PhotoDay {
  const PhotoDay({required this.date, required this.photos, this.weightKg});

  /// "YYYY-MM-DD"
  final String date;
  final List<DayPhoto> photos;

  /// A check-in body weight of that day (the last one), if any.
  final double? weightKg;

  DateTime get day => DateTime.tryParse(date) ?? DateTime(1970);
}

/// Check-in photos grouped per workout day, newest day first; inside a day
/// in check-in order.
List<PhotoDay> buildPhotoDays(Iterable<Workout> sessions) {
  final ws = sessions.where((w) => !w.deleted && (w.checkin?.photos.isNotEmpty ?? false)).toList()
    ..sort((a, b) => _when(a).compareTo(_when(b)));
  final by = <String, List<Workout>>{};
  for (final w in ws) {
    (by[w.date] ??= []).add(w);
  }
  final keys = by.keys.toList()..sort((a, b) => b.compareTo(a));
  return [
    for (final k in keys)
      PhotoDay(
        date: k,
        photos: [
          for (final w in by[k]!)
            for (final p in w.checkin!.photos) DayPhoto(p, w.id, w.title),
        ],
        weightKg: by[k]!.map((w) => w.checkin!.bodyWeightKg).nonNulls.lastOrNull,
      ),
  ];
}
