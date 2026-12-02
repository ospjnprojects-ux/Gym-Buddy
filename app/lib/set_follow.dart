import 'workout_model.dart';

export 'workout_model.dart' show SetField;

/// ADDENDUM W: [changed] set of [sets] was just edited ([field] already holds
/// the new value). It becomes manual for that field; the sets AFTER it take
/// the value (and stay non-manual) up to, not including, the next set whose
/// field is manual. Earlier sets and the sets from the next manual one on
/// are not touched. Reps and weight are independent.
void applyFollow(List<SetEntry> sets, int changed, SetField field) {
  if (changed < 0 || changed >= sets.length) return;
  final from = sets[changed];
  bool manual(SetEntry s) => field == SetField.reps ? s.repsManual : s.weightManual;
  if (field == SetField.reps) {
    from.repsManual = true;
  } else {
    from.weightManual = true;
  }
  for (var i = changed + 1; i < sets.length && !manual(sets[i]); i++) {
    if (field == SetField.reps) {
      sets[i].reps = from.reps;
    } else {
      sets[i].weightKg = from.weightKg;
    }
  }
}
