/// Deviation and SCORE per workout (ADDENDUM V).
///
///  - deviation = actual start - target, in signed minutes (late = positive).
///    The actual start is the first presence ARRIVAL at a gym that day when
///    known, else the workout's start.
///  - score = round(100 * (1 - min(1, |dev| / D))) with
///    D = clamp(max(60, all-time max |dev|), 60, 240) minutes, so the worst
///    deviation ever scores near 0 (once it is above 60 min) and an on-time
///    start scores about 100.
///  - bands: "on time" (|dev| <= [GymTolerances.onTimeMin], default 10),
///    "close" (<= [GymTolerances.closeMin], default 30), else early / late.
///  - a workout is scored only when a target exists for the weekday it began
///    on; one workout per day (the first) is scored.
library;

import '../workout_model.dart';
import 'gym_time_model.dart';
import 'target_times.dart';
import 'time_math.dart';

enum ScoreBand {
  onTime('on time'),
  close('close'),
  early('early'),
  late('late');

  const ScoreBand(this.label);
  final String label;
}

/// Adjustable band limits (Settings).
class GymTolerances {
  const GymTolerances({this.onTimeMin = 10, this.closeMin = 30});
  final int onTimeMin, closeMin;

  ScoreBand bandOf(int deviationMin) {
    final a = deviationMin.abs();
    if (a <= onTimeMin) return ScoreBand.onTime;
    if (a <= closeMin) return ScoreBand.close;
    return deviationMin < 0 ? ScoreBand.early : ScoreBand.late;
  }
}

/// D, the deviation that scores 0, for an all-time worst of [maxAbsDeviation].
int scoreScaleMinutes(int maxAbsDeviation) => (maxAbsDeviation < 60 ? 60 : maxAbsDeviation).clamp(60, 240);

/// 0..100 for a deviation under scale [d].
int scoreOf(int deviationMin, int d) {
  final x = deviationMin.abs() / d;
  return (100 * (1 - (x > 1 ? 1 : x))).round();
}

/// "+12 min", "-5 min" or "on target".
String deviationText(int deviationMin) =>
    deviationMin == 0 ? 'on target' : '${deviationMin > 0 ? '+' : '-'}${deviationMin.abs()} min';

/// Where [DeviationEntry.actual] came from.
enum ActualSource { arrival, workoutStart }

class DeviationEntry {
  const DeviationEntry({
    required this.workoutId,
    required this.day,
    required this.name,
    required this.actual,
    required this.source,
    required this.targetMinutes,
    required this.deviationMin,
    required this.score,
    required this.band,
  });

  final String workoutId, name;

  /// Local day of the start, "YYYY-MM-DD".
  final String day;

  /// Local time used as the actual start.
  final DateTime actual;
  final ActualSource source;
  final int targetMinutes;

  /// Signed minutes: positive = later than the target.
  final int deviationMin;
  final int score;
  final ScoreBand band;

  /// "+12 min, 88" (the Timeline chip text).
  String get chip => '${deviationText(deviationMin)}, $score';
}

class GymTimeReport {
  const GymTimeReport({
    required this.entries,
    required this.scale,
    required this.weeklyAverage,
    required this.allTimeAverage,
    required this.weeklyCount,
    required this.worstDeviation,
  });

  /// Scored workouts, oldest first.
  final List<DeviationEntry> entries;

  /// D, in minutes (60..240).
  final int scale;

  /// Mean score of the scored workouts of the current week (Monday first), null when none.
  final double? weeklyAverage;

  /// Mean score of every scored workout, null when none.
  final double? allTimeAverage;
  final int weeklyCount;

  /// The largest |deviation| ever (minutes).
  final int worstDeviation;

  bool get isEmpty => entries.isEmpty;

  DeviationEntry? forWorkout(String id) {
    for (final e in entries) {
      if (e.workoutId == id) return e;
    }
    return null;
  }
}

/// A presence arrival counts for a workout only when it is at most this long
/// before the start (an earlier visit the same day is another outing) ...
const maxArrivalLead = Duration(hours: 4);

/// ... or this long after it (a geofence that fired late).
const maxArrivalLag = Duration(hours: 1);

/// Builds the scored report as of [now]. [arrivals] maps a local day to the
/// first presence arrival (any gym) of that day (see
/// `PresenceModel.firstArrivalByDay`).
GymTimeReport buildGymReport({
  required Iterable<Workout> workouts,
  required TargetTimes targets,
  required DateTime now,
  Map<String, DateTime> arrivals = const {},
  GymTolerances tolerances = const GymTolerances(),
  bool includeManual = false,
}) {
  // The first counted workout of every day.
  final firstOfDay = <String, ({Workout w, DateTime start})>{};
  for (final w in workouts) {
    final s = GymTimeModel.startOf(w, includeManual: includeManual);
    if (s == null || s.isAfter(now)) continue;
    final day = localDay(s);
    final old = firstOfDay[day];
    if (old == null || s.isBefore(old.start)) firstOfDay[day] = (w: w, start: s);
  }
  final raw = <({Workout w, String day, DateTime actual, ActualSource src, int target, int dev})>[];
  for (final e in firstOfDay.entries) {
    final start = e.value.start;
    final target = targets.forWeekday(start.weekday);
    if (target == null) continue;
    var actual = start;
    var src = ActualSource.workoutStart;
    final arrival = arrivals[e.key]?.toLocal();
    if (arrival != null &&
        !arrival.isBefore(start.subtract(maxArrivalLead)) &&
        !arrival.isAfter(start.add(maxArrivalLag))) {
      actual = arrival;
      src = ActualSource.arrival;
    }
    raw.add((
      w: e.value.w,
      day: e.key,
      actual: actual,
      src: src,
      target: target,
      dev: circularDiff(minuteOfDay(actual), target),
    ));
  }
  raw.sort((a, b) => a.actual.compareTo(b.actual));
  var worst = 0;
  for (final r in raw) {
    if (r.dev.abs() > worst) worst = r.dev.abs();
  }
  final d = scoreScaleMinutes(worst);
  final entries = [
    for (final r in raw)
      DeviationEntry(
        workoutId: r.w.id,
        day: r.day,
        name: r.w.title,
        actual: r.actual,
        source: r.src,
        targetMinutes: r.target,
        deviationMin: r.dev,
        score: scoreOf(r.dev, d),
        band: tolerances.bandOf(r.dev),
      ),
  ];
  final monday = dayStart(addDays(now, -(now.toLocal().weekday - 1)));
  final week = [
    for (final e in entries)
      if (!e.actual.isBefore(monday) && e.actual.isBefore(addDays(monday, 7))) e,
  ];
  double? avg(List<DeviationEntry> l) =>
      l.isEmpty ? null : l.fold<int>(0, (a, e) => a + e.score) / l.length;
  return GymTimeReport(
    entries: entries,
    scale: d,
    weeklyAverage: avg(week),
    allTimeAverage: avg(entries),
    weeklyCount: week.length,
    worstDeviation: worst,
  );
}
