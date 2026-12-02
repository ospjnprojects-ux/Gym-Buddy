/// GymTimeModel (ADDENDUM V): when does the user usually start a workout?
/// Learned from DONE workouts' local start times in the last 8 weeks: the
/// median per weekday when that weekday has >= 4 samples, else the median of
/// every sample (circular-safe near midnight). Pure Dart, clock-injected.
library;

import '../workout_model.dart';
import 'time_math.dart';

/// A learned typical start time.
class LearnedTime {
  const LearnedTime({
    required this.minutes,
    required this.samples,
    required this.confidence,
    required this.perWeekday,
  });

  /// Minutes since local midnight (0..1439).
  final int minutes;

  /// Workouts the median was taken over.
  final int samples;

  /// 0..1: grows with the sample count (8 samples = full) and shrinks with
  /// the spread (mean distance from the median; 90 min or more = zero).
  final double confidence;

  /// True when computed from that weekday's own samples, false when it is the
  /// overall time used as a fallback.
  final bool perWeekday;

  String get text => minutesText(minutes);

  @override
  String toString() =>
      'LearnedTime($text, n=$samples, conf=${confidence.toStringAsFixed(2)}, '
      '${perWeekday ? 'weekday' : 'overall'})';
}

class GymTimeModel {
  GymTimeModel._(this._byWeekday, this.minPerWeekday);

  /// Samples needed for a weekday to use its own median.
  static const defaultMinPerWeekday = 4;
  static const defaultWindowWeeks = 8;

  /// Builds the model as of [now]. Manual (after the fact) entries are
  /// ignored unless [includeManual]; planned / running / deleted never count.
  factory GymTimeModel.fromWorkouts(
    Iterable<Workout> workouts, {
    required DateTime now,
    bool includeManual = false,
    int windowWeeks = defaultWindowWeeks,
    int minPerWeekday = defaultMinPerWeekday,
  }) {
    final from = now.subtract(Duration(days: windowWeeks * 7));
    final byWd = <int, List<int>>{for (var d = 1; d <= 7; d++) d: <int>[]};
    for (final w in workouts) {
      final s = startOf(w, includeManual: includeManual);
      if (s == null || s.isBefore(from) || s.isAfter(now)) continue;
      byWd[s.toLocal().weekday]!.add(minuteOfDay(s));
    }
    return GymTimeModel._(byWd, minPerWeekday)._finish();
  }

  /// The start of a counted workout, null when [w] does not count.
  static DateTime? startOf(Workout w, {bool includeManual = false}) {
    if (w.deleted || !w.isDone || (w.manual && !includeManual)) return null;
    return parseIso(w.startAt)?.toLocal();
  }

  final Map<int, List<int>> _byWeekday;
  final int minPerWeekday;

  /// The overall learned time (every sample of the window), null when none.
  LearnedTime? get overall => _overall;
  LearnedTime? _overall;

  late final Map<int, LearnedTime?> _table;

  GymTimeModel _finish() {
    final all = [for (final l in _byWeekday.values) ...l];
    _table = {
      for (final e in _byWeekday.entries)
        e.key: e.value.length >= minPerWeekday ? _learn(e.value, true) : null,
    };
    _overall = all.isEmpty ? null : _learn(all, false);
    return this;
  }

  static LearnedTime _learn(List<int> minutes, bool perWeekday) {
    final med = circularMedian(minutes);
    final spread = circularSpread(minutes, med);
    final countPart = (minutes.length / 8).clamp(0.0, 1.0);
    final spreadPart = 1 - (spread / 90).clamp(0.0, 1.0);
    return LearnedTime(
      minutes: med,
      samples: minutes.length,
      confidence: double.parse((countPart * spreadPart).toStringAsFixed(3)),
      perWeekday: perWeekday,
    );
  }

  /// Samples in the window per weekday (1 = Monday .. 7 = Sunday).
  Map<int, int> get sampleCounts => {for (final e in _byWeekday.entries) e.key: e.value.length};

  /// Weekday -> its own learned time (null where it has < 4 samples).
  Map<int, LearnedTime?> get weekdayTable => Map.unmodifiable(_table);

  /// The learned time for [weekday] (1..7): its own when enough samples, else
  /// the overall time, else null (nothing learned yet).
  LearnedTime? forWeekday(int weekday) => _table[weekday] ?? overall;

  /// The learned time for the local day of [date].
  LearnedTime? learnedFor(DateTime date) => forWeekday(date.toLocal().weekday);

  /// True when nothing was learned (no counted workout in the window).
  bool get isEmpty => overall == null;
}
