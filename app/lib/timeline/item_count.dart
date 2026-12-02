/// The COUNT chip of a session / workout bar (ADDENDUM L-2, P): strength and
/// cardio exercises count 1 each; a yoga session (kind "yoga") or a yoga
/// BLOCK item counts its poses. Caption: "ex" (all strength/cardio), "poses"
/// (all yoga) or "items" (mixed).
library;

import '../workout_model.dart';

/// Items in [exercises] (a yoga block counts its poses).
int itemCount(Iterable<Exercise> exercises) {
  var n = 0;
  for (final e in exercises) {
    n += e.isYoga ? e.yoga.poseCount : 1;
  }
  return n;
}

/// "ex", "poses" or "items" (an empty list says "ex").
String countCaption(Iterable<Exercise> exercises) {
  var yoga = 0, other = 0;
  for (final e in exercises) {
    if (e.isYoga) {
      yoga++;
    } else {
      other++;
    }
  }
  if (yoga > 0 && other > 0) return 'items';
  return yoga > 0 ? 'poses' : 'ex';
}

typedef ItemCount = ({int count, String caption});

/// Count and caption of a session or workout's items.
ItemCount itemCountOf(Iterable<Exercise> exercises) =>
    (count: itemCount(exercises), caption: countCaption(exercises));

/// Count and caption of a workout (a yoga workout: its poses, "poses").
ItemCount workoutCount(Workout w) =>
    w.isYogaSession ? (count: w.yoga?.poseCount ?? 0, caption: 'poses') : itemCountOf(w.exercises);

/// Count and caption of a session (routine); a yoga session: its poses.
ItemCount sessionCount(Routine r) =>
    r.isYogaSession ? (count: r.yoga?.poseCount ?? 0, caption: 'poses') : itemCountOf(r.exercises);

/// "5 ex", "11 poses", "8 items".
String countLabel(Iterable<Exercise> exercises) {
  final c = itemCountOf(exercises);
  return '${c.count} ${c.caption}';
}

/// [countLabel] of a workout / session (yoga sessions included).
String countLabelOf(ItemCount c) => '${c.count} ${c.caption}';
