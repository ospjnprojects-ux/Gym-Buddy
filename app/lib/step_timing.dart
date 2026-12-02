import 'workout_model.dart';

/// One finished set of a workout and how long it took (ADDENDUM W).
typedef SetStep = ({String exerciseId, int setIndex, DateTime doneAt, Duration duration});

/// The finished sets in exercise / set order. The first step is measured from
/// the workout start (zero when it has none), the first step of each later
/// exercise from the previous exercise's last step; sets without done_at are
/// skipped; a duration is never negative.
List<SetStep> stepDurations(Workout w) {
  final out = <SetStep>[];
  var prev = w.startAt == null ? null : DateTime.tryParse(w.startAt!);
  for (final e in w.exercises) {
    if (!e.isStrength) continue;
    for (final (i, s) in e.setList.indexed) {
      final at = s.doneAt == null ? null : DateTime.tryParse(s.doneAt!);
      if (at == null) continue;
      final d = prev == null ? Duration.zero : at.difference(prev);
      out.add((
        exerciseId: e.id,
        setIndex: i,
        doneAt: at,
        duration: d.isNegative ? Duration.zero : d,
      ));
      prev = at;
    }
  }
  return out;
}

/// Sum of all step durations.
Duration totalActive(Iterable<SetStep> steps) =>
    steps.fold(Duration.zero, (a, s) => a + s.duration);

/// The slowest step (null without steps; the first of equals).
SetStep? longestStep(Iterable<SetStep> steps) {
  SetStep? best;
  for (final s in steps) {
    if (best == null || s.duration > best.duration) best = s;
  }
  return best;
}

/// The running clock: [now] minus [startAt] (ISO), never negative, zero
/// without a start.
Duration elapsedSince(String? startAt, DateTime now) {
  final s = startAt == null ? null : DateTime.tryParse(startAt);
  if (s == null) return Duration.zero;
  final d = now.difference(s);
  return d.isNegative ? Duration.zero : d;
}
