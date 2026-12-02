/// Countdown ("timed") exercises (ADDENDUM I-E): sets with a target
/// duration and the actual time held. Pure logic, no Flutter.
library;

import 'cardio.dart' show formatClock;

const timedNames = ['Plank', 'Wall sit', 'Dead hang', 'Yoga', 'Stretch', 'Meditation', 'Other'];
const timedQuickTargets = [30, 60, 120];
const timedStep = 5;
const maxTimedSets = 50;

class TimedSet {
  TimedSet({this.targetS = 60, this.actualS});
  int targetS;
  int? actualS;

  static TimedSet? tryJson(Object? j) {
    if (j is! Map || j['target_s'] is! num) return null;
    final a = j['actual_s'];
    return TimedSet(
      targetS: (j['target_s'] as num).round().clamp(1, 24 * 3600),
      actualS: a is num && a.isFinite && a >= 0 ? a.round() : null,
    );
  }

  Map<String, dynamic> toJson() => {'target_s': targetS, 'actual_s': actualS};
  TimedSet copy() => TimedSet(targetS: targetS, actualS: actualS);

  /// "1:00 target / 0:30 done" ("--" while not done yet).
  String get label =>
      '${formatClock(targetS)} target / ${actualS == null ? '--' : formatClock(actualS!)} done';
}

class Timed {
  Timed([List<TimedSet>? sets]) : sets = sets == null || sets.isEmpty ? [TimedSet()] : sets;
  List<TimedSet> sets;

  factory Timed.fromJson(Object? j) {
    final raw = j is Map ? j['sets'] : null;
    return Timed(
      raw is List ? raw.map(TimedSet.tryJson).nonNulls.take(maxTimedSets).toList() : null,
    );
  }

  Map<String, dynamic> toJson() => {
    'sets': [for (final s in sets) s.toJson()],
  };

  Timed copy() => Timed([for (final s in sets) s.copy()]);

  /// Index of the first set without an actual time, or null when all are done.
  int? get nextSet {
    final i = sets.indexWhere((s) => s.actualS == null);
    return i < 0 ? null : i;
  }

  bool get allDone => sets.every((s) => s.actualS != null);

  /// Clears the recorded times (Repeat / duplicate).
  void reset() {
    for (final s in sets) {
      s.actualS = null;
    }
  }

  /// Grows (copying the last target) or shrinks to [n] (1..50) sets.
  void resize(int n) {
    n = n.clamp(1, maxTimedSets);
    if (sets.length > n) sets.removeRange(n, sets.length);
    while (sets.length < n) {
      sets.add(TimedSet(targetS: sets.isEmpty ? 60 : sets.last.targetS));
    }
  }

  void setAllTargets(int s) {
    for (final x in sets) {
      x.targetS = s;
    }
  }

  /// "3 x 1:00" before anything was done; otherwise every set's
  /// "1:00 target / 0:30 done".
  String get details {
    if (sets.every((s) => s.actualS == null)) {
      final same = sets.every((s) => s.targetS == sets.first.targetS);
      return same
          ? '${sets.length} x ${formatClock(sets.first.targetS)}'
          : sets.map((s) => formatClock(s.targetS)).join(' / ');
    }
    return sets.map((s) => s.label).join(', ');
  }
}

/// Target step: +/- [timedStep] seconds, at least 5 s.
int stepTarget(int s, int delta) => (s + delta).clamp(timedStep, 24 * 3600);

/// Timestamp-based countdown (survives backgrounding: nothing accumulates
/// in timers; elapsed time is always computed from the clock).
class CountdownClock {
  CountdownClock(this.targetS);
  final int targetS;
  DateTime? _since; // running since (null = paused / not started)
  Duration _banked = Duration.zero; // elapsed before the last pause

  bool get running => _since != null;
  bool get started => running || _banked > Duration.zero;

  void start(DateTime now) => _since ??= now;

  void pause(DateTime now) {
    if (_since == null) return;
    _banked += now.difference(_since!);
    _since = null;
  }

  void resume(DateTime now) => start(now);

  Duration elapsed(DateTime now) {
    final e = _banked + (_since == null ? Duration.zero : now.difference(_since!));
    final cap = Duration(seconds: targetS);
    return e > cap ? cap : (e.isNegative ? Duration.zero : e);
  }

  /// Whole seconds left, rounded up (so "0:01" shows until it is really over).
  int remainingS(DateTime now) {
    final ms = targetS * 1000 - elapsed(now).inMilliseconds;
    return ms <= 0 ? 0 : (ms + 999) ~/ 1000;
  }

  double progress(DateTime now) => targetS <= 0 ? 1 : elapsed(now).inMilliseconds / (targetS * 1000);

  bool finished(DateTime now) => remainingS(now) == 0;

  /// Stop: the ACTUAL time held (whole seconds, at most the target).
  int stop(DateTime now) {
    pause(now);
    return finished(now) ? targetS : elapsed(now).inSeconds;
  }
}
