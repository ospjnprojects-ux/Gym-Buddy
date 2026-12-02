import 'step_timing.dart';
import 'workout_db.dart';
import 'workout_model.dart';

/// How a set compares with the one it is measured against.
enum SetCompare { better, same, worse }

/// One set of the previous result: its values and how long the step took.
class TargetSet {
  final int reps;
  final double? weightKg;
  final Duration? stepDuration;
  const TargetSet(this.reps, this.weightKg, [this.stepDuration]);

  SetEntry get entry => SetEntry(reps: reps, weightKg: weightKg);
}

/// What one exercise looked like in the previous result.
class ExerciseTarget {
  final String exerciseId, name;
  final String? defId;
  final List<TargetSet> sets;

  /// Local date ("YYYY-MM-DD") of that workout.
  final String date;
  const ExerciseTarget({
    required this.exerciseId,
    required this.name,
    this.defId,
    required this.sets,
    required this.date,
  });

  String get summary => PreviousData.summary(this);
}

/// The most recent done workout of a session variant, as targets.
class PreviousResult {
  final String workoutId, date;
  final String? variantId, variantName;
  final List<ExerciseTarget> exercises;
  const PreviousResult({
    required this.workoutId,
    required this.date,
    this.variantId,
    this.variantName,
    required this.exercises,
  });

  /// Target by exercise id, then library def id, then name. Exercises of a
  /// workout get new ids when it is made from a session, so the fallbacks
  /// are what normally matches.
  ExerciseTarget? targetFor(Exercise e) {
    for (final t in exercises) {
      if (t.exerciseId == e.id) return t;
    }
    if (e.defId != null) {
      for (final t in exercises) {
        if (t.defId == e.defId) return t;
      }
    }
    final n = e.name.trim().toLowerCase();
    if (n.isEmpty) return null;
    for (final t in exercises) {
      if (t.name.trim().toLowerCase() == n) return t;
    }
    return null;
  }
}

const _months = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];

/// Previous results to beat (ADDENDUM W).
class PreviousData {
  PreviousData._();

  /// The most recent DONE workout of [routineId] AND [variantId] (null =
  /// main), without [excludeWorkoutId]. Null when there is none: never
  /// another variant's result.
  static Future<PreviousResult?> previousFor(
    String routineId,
    String? variantId, {
    String? excludeWorkoutId,
  }) async => pick(
    await WorkoutDb.instance.logged(),
    routineId,
    variantId,
    excludeWorkoutId: excludeWorkoutId,
  );

  /// [previousFor] over [workouts] already loaded.
  static PreviousResult? pick(
    Iterable<Workout> workouts,
    String routineId,
    String? variantId, {
    String? excludeWorkoutId,
  }) {
    Workout? best;
    for (final w in workouts) {
      if (w.deleted || !w.isDone || w.routineId != routineId || w.id == excludeWorkoutId) continue;
      if (w.variantId != variantId) continue;
      if (best == null || _newer(w, best)) best = w;
    }
    return best == null ? null : _result(best);
  }

  static bool _newer(Workout a, Workout b) {
    final c = a.date.compareTo(b.date);
    if (c != 0) return c > 0;
    return (a.startAt ?? a.updatedAt).compareTo(b.startAt ?? b.updatedAt) > 0;
  }

  static PreviousResult _result(Workout w) {
    final times = {for (final s in stepDurations(w)) '${s.exerciseId}/${s.setIndex}': s.duration};
    return PreviousResult(
      workoutId: w.id,
      date: w.date,
      variantId: w.variantId,
      variantName: w.variantName,
      exercises: [
        for (final e in w.exercises)
          if (e.isStrength)
            ExerciseTarget(
              exerciseId: e.id,
              name: e.name,
              defId: e.defId,
              date: w.date,
              sets: [
                for (final (i, s) in e.setList.indexed)
                  TargetSet(s.reps, s.weightKg, times['${e.id}/$i']),
              ],
            ),
      ],
    );
  }

  /// Heavier wins, ties more reps; bodyweight sets compare by reps.
  static SetCompare compareSet(SetEntry now, SetEntry target) {
    final c = now.compareTo(target);
    return c > 0 ? SetCompare.better : (c < 0 ? SetCompare.worse : SetCompare.same);
  }

  /// "3 x 10 @ 40 kg, 12 Oct"; sets that differ: "12/10/8 @ 40/45/50 kg, 12 Oct".
  static String summary(ExerciseTarget t) {
    if (t.sets.isEmpty) return _day(t.date);
    final first = t.sets.first;
    final sameReps = t.sets.every((s) => s.reps == first.reps);
    final sameKg = t.sets.every((s) => s.weightKg == first.weightKg);
    final anyKg = t.sets.any((s) => s.weightKg != null);
    final reps = sameReps ? '${t.sets.length} x ${first.reps}' : t.sets.map((s) => s.reps).join('/');
    final kg = !anyKg
        ? ''
        : sameKg
        ? ' @ ${unitNumber(first.weightKg)} $unitSuffix'
        : ' @ ${t.sets.map((s) => unitNumber(s.weightKg)).join('/')} $unitSuffix';
    final day = _day(t.date);
    return '$reps$kg${day.isEmpty ? '' : ', $day'}';
  }

  /// "2026-10-12" -> "12 Oct" ("" when unknown).
  static String _day(String date) {
    final d = DateTime.tryParse(date);
    return d == null ? '' : '${d.day} ${_months[d.month - 1]}';
  }
}
