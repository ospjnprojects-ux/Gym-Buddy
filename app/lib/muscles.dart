/// The muscle vocabulary (ADDENDUM O). Keys are the wire values (lower-case
/// [a-z_]); unknown keys from other versions are kept as-is and shown with a
/// readable fallback name.
library;

class MuscleGroup {
  const MuscleGroup(this.key, this.name);
  final String key, name;
}

/// Groups in picker order.
const muscleGroups = <MuscleGroup>[
  MuscleGroup('chest', 'Chest'),
  MuscleGroup('back', 'Back'),
  MuscleGroup('shoulders', 'Shoulders'),
  MuscleGroup('arms', 'Arms'),
  MuscleGroup('core', 'Core'),
  MuscleGroup('legs', 'Legs'),
  MuscleGroup('other', 'Other'),
];

class Muscle {
  const Muscle(this.key, this.name, this.group);
  final String key, name, group;
}

/// Every muscle key with its display name and group, in picker order.
const muscles = <Muscle>[
  Muscle('chest_upper', 'Upper chest', 'chest'),
  Muscle('chest_mid', 'Mid chest', 'chest'),
  Muscle('chest_lower', 'Lower chest', 'chest'),
  Muscle('lats', 'Lats', 'back'),
  Muscle('traps', 'Traps', 'back'),
  Muscle('rhomboids', 'Rhomboids', 'back'),
  Muscle('lower_back', 'Lower back', 'back'),
  Muscle('delts_front', 'Front delts', 'shoulders'),
  Muscle('delts_side', 'Side delts', 'shoulders'),
  Muscle('delts_rear', 'Rear delts', 'shoulders'),
  Muscle('rotator_cuff', 'Rotator cuff', 'shoulders'),
  Muscle('biceps', 'Biceps', 'arms'),
  Muscle('triceps', 'Triceps', 'arms'),
  Muscle('forearms', 'Forearms', 'arms'),
  Muscle('abs', 'Abs', 'core'),
  Muscle('obliques', 'Obliques', 'core'),
  Muscle('quads', 'Quads', 'legs'),
  Muscle('hamstrings', 'Hamstrings', 'legs'),
  Muscle('glutes', 'Glutes', 'legs'),
  Muscle('adductors', 'Adductors', 'legs'),
  Muscle('abductors', 'Abductors', 'legs'),
  Muscle('hip_flexors', 'Hip flexors', 'legs'),
  Muscle('calves', 'Calves', 'legs'),
  Muscle('neck', 'Neck', 'other'),
  Muscle('full_body', 'Full body', 'other'),
  Muscle('cardio', 'Cardio', 'other'),
];

final Map<String, Muscle> _byKey = {for (final m in muscles) m.key: m};

/// Is [key] one of the built-in muscle keys?
bool isKnownMuscle(String? key) => _byKey.containsKey(key);

/// The built-in muscle for [key], or null.
Muscle? muscleOf(String? key) => _byKey[key];

/// Keys of one group, in picker order.
List<String> musclesInGroup(String group) => [
  for (final m in muscles)
    if (m.group == group) m.key,
];

/// Display name; unknown keys become a readable fallback ("my_muscle" ->
/// "My muscle").
String muscleName(String key) {
  final m = _byKey[key];
  if (m != null) return m.name;
  final t = key.replaceAll('_', ' ').trim();
  return t.isEmpty ? key : t[0].toUpperCase() + t.substring(1);
}

/// Group key of a muscle ('other' for unknown keys).
String muscleGroupOf(String key) => _byKey[key]?.group ?? 'other';

/// Display name of a group key (unknown: the key itself).
String muscleGroupName(String group) {
  for (final g in muscleGroups) {
    if (g.key == group) return g.name;
  }
  return group;
}

final _keyShape = RegExp(r'^[a-z][a-z_]{0,39}$');

/// Cleans a wire list of muscle keys: strings only, trimmed + lower-cased,
/// valid shape ([a-z_], <= 40), de-duplicated in order. Unknown but well-formed
/// keys are KEPT (a newer version may know them).
List<String> cleanMuscles(Object? v) {
  if (v is! List) return const [];
  final out = <String>[];
  for (final e in v) {
    if (e is! String) continue;
    final k = e.trim().toLowerCase();
    if (_keyShape.hasMatch(k) && !out.contains(k)) out.add(k);
  }
  return out;
}

/// The group keys covered by [keys], in group order.
List<String> groupsOf(Iterable<String> keys) {
  final have = {for (final k in keys) muscleGroupOf(k)};
  return [
    for (final g in muscleGroups)
      if (have.contains(g.key)) g.key,
  ];
}
