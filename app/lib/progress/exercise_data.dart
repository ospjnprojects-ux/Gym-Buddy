/// EXERCISE graph data (ADDENDUM R item 3): per exercise, X = the n-th
/// workout it was done in (1, 2, 3 ...), Y = a metric (strength: top weight
/// or volume from the per-set math, reps for bodyweight; cardio: distance,
/// pace or time; yoga: longest hold). Every point remembers the SESSION it
/// came from (its colour tints the bar). Weights stay in kg here; widgets
/// convert to the Settings unit. Pure Dart.
library;

import '../workout_model.dart';
import 'session_time_data.dart' show sessionKeyOf;

enum ExerciseKind { strength, cardio, yoga }

enum ExerciseMetric { topWeight, volume, reps, distance, pace, duration, hold }

/// The session a point came from (colour key entry).
class SessionTag {
  const SessionTag(this.key, this.name, this.color);
  final String key, name;

  /// "#RRGGBB"
  final String color;
}

class ExercisePoint {
  ExercisePoint({
    required this.n,
    required this.date,
    required this.workoutId,
    required this.session,
    required this.values,
  });

  /// 1-based: the n-th workout with this exercise.
  final int n;
  final String date, workoutId;
  final SessionTag session;

  /// Metric -> value (kg, kg x reps, reps, km, s/km, s, s). Missing = not
  /// logged that time.
  final Map<ExerciseMetric, double> values;
}

class ExerciseSeries {
  ExerciseSeries({
    required this.key,
    required this.name,
    required this.kind,
    required this.points,
  });

  /// Grouping key ("bench press", "cardio:running", "yoga:plank").
  final String key;
  final String name;
  final ExerciseKind kind;

  /// Oldest first.
  final List<ExercisePoint> points;

  /// Metrics with at least one value, in toggle order.
  late final List<ExerciseMetric> metrics = [
    for (final m in switch (kind) {
      ExerciseKind.strength => const [ExerciseMetric.topWeight, ExerciseMetric.volume, ExerciseMetric.reps],
      ExerciseKind.cardio => const [ExerciseMetric.distance, ExerciseMetric.pace, ExerciseMetric.duration],
      ExerciseKind.yoga => const [ExerciseMetric.hold],
    })
      if (points.any((p) => p.values.containsKey(m))) m,
  ]..removeWhere((m) => m == ExerciseMetric.reps && _weighted);

  bool get _weighted => points.any((p) => p.values.containsKey(ExerciseMetric.topWeight));

  ExerciseMetric get defaultMetric => metrics.isEmpty ? ExerciseMetric.reps : metrics.first;

  /// Values of [m] per point (null = not logged that time).
  List<double?> valuesFor(ExerciseMetric m) => [for (final p in points) p.values[m]];

  /// Distinct sessions in order of first appearance (the colour key).
  late final List<SessionTag> legend = () {
    final seen = <String, SessionTag>{};
    for (final p in points) {
      seen.putIfAbsent(p.session.key, () => p.session);
    }
    return seen.values.toList();
  }();

  String get lastDate => points.isEmpty ? '' : points.last.date;

  /// Best value of [m] (the lowest for pace).
  double? best(ExerciseMetric m) {
    double? b;
    for (final v in valuesFor(m).nonNulls) {
      if (b == null || (m == ExerciseMetric.pace ? v < b : v > b)) b = v;
    }
    return b;
  }
}

bool _counts(Workout w) => !w.deleted && !w.isPlanned && w.startAt != null;

class _Acc {
  _Acc(this.name, this.kind);
  final String name;
  final ExerciseKind kind;
  final points = <ExercisePoint>[];
}

/// Per-exercise series, the most recently done first. Several entries of the
/// same exercise in one workout fold into one point (top = heaviest set,
/// volume / reps / distance / time summed, pace = time / distance, hold =
/// the longest hold).
List<ExerciseSeries> buildExerciseSeries(Iterable<Workout> sessions) {
  final sorted = sessions.where(_counts).toList()
    ..sort((a, b) => a.startAt!.compareTo(b.startAt!));
  final acc = <String, _Acc>{};
  final last = <String, int>{};
  var order = 0;
  for (final w in sorted) {
    order++;
    final tag = SessionTag(sessionKeyOf(w), w.title, cleanColor(w.color) ?? neutralColor);
    final perWorkout = <String, Map<ExerciseMetric, double>>{};
    void put(String key, String name, ExerciseKind kind, Map<ExerciseMetric, double> v) {
      acc.putIfAbsent(key, () => _Acc(name, kind));
      final cur = perWorkout[key];
      if (cur == null) {
        perWorkout[key] = v;
        return;
      }
      for (final e in v.entries) {
        final old = cur[e.key];
        cur[e.key] = old == null
            ? e.value
            : switch (e.key) {
                ExerciseMetric.topWeight || ExerciseMetric.hold => e.value > old ? e.value : old,
                _ => old + e.value,
              };
      }
    }

    for (final e in w.exercises) {
      if (e.isYoga) continue; // yoga items are walked as blocks below
      if (e.isCardio) {
        final c = e.cardio;
        put('cardio:${c.activity.toLowerCase()}', c.activity, ExerciseKind.cardio, {
          if (c.distanceKm != null && c.distanceKm! > 0) ExerciseMetric.distance: c.distanceKm!,
          if (c.durationS != null && c.durationS! > 0) ExerciseMetric.duration: c.durationS!.toDouble(),
        });
        continue;
      }
      final name = e.name.trim();
      if (name.isEmpty) continue;
      final top = e.weightKg;
      put(name.toLowerCase(), name, ExerciseKind.strength, {
        if (top != null && top > 0) ExerciseMetric.topWeight: top,
        if (e.volume > 0) ExerciseMetric.volume: e.volume,
        if (e.totalReps > 0) ExerciseMetric.reps: e.totalReps.toDouble(),
      });
    }
    for (final b in w.yogaBlocks) {
      final r = b.results;
      if (r == null) continue;
      for (var i = 0; i < b.poses.length; i++) {
        final name = yogaPoseKeyName(b.poses[i]);
        if (name.isEmpty) continue;
        var hold = 0;
        for (final row in r) {
          final v = i < row.length ? row[i] : null;
          if (v != null && v > hold) hold = v;
        }
        if (hold <= 0) continue;
        put('yoga:${name.toLowerCase()}', name, ExerciseKind.yoga, {ExerciseMetric.hold: hold.toDouble()});
      }
    }
    for (final e in perWorkout.entries) {
      final v = e.value;
      if (v.isEmpty) continue;
      final a = acc[e.key]!;
      final km = v[ExerciseMetric.distance], s = v[ExerciseMetric.duration];
      if (a.kind == ExerciseKind.cardio && km != null && s != null && km > 0) {
        v[ExerciseMetric.pace] = s / km;
      }
      a.points.add(
        ExercisePoint(n: a.points.length + 1, date: w.date, workoutId: w.id, session: tag, values: v),
      );
      last[e.key] = order;
    }
  }
  final keys = acc.keys.where((k) => acc[k]!.points.isNotEmpty).toList()
    ..sort((a, b) => last[b]!.compareTo(last[a]!));
  return [
    for (final k in keys) ExerciseSeries(key: k, name: acc[k]!.name, kind: acc[k]!.kind, points: acc[k]!.points),
  ];
}

/// Search over the exercise names (case-insensitive tokens, any order).
List<ExerciseSeries> searchExercises(List<ExerciseSeries> all, String query) {
  final tokens = query.toLowerCase().split(RegExp(r'\s+')).where((t) => t.isNotEmpty).toList();
  if (tokens.isEmpty) return all;
  return [
    for (final s in all)
      if (tokens.every((t) => s.name.toLowerCase().contains(t))) s,
  ];
}
