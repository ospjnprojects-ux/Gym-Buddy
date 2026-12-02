/// One-time, idempotent migration (ADDENDUM O): the legacy free-text
/// `equipment` of logged exercises becomes Machine rows at each workout's
/// location (Home when the workout has none). Exercises get a machine_id;
/// the text is kept. Running it again changes nothing.
library;

import 'machine.dart';
import 'presets/machine_presets.dart';
import 'workout_db.dart';
import 'workout_model.dart';

/// Guesses the kind of equipment from free text. Unknown text -> body machine
/// when it mentions machine-like words, else [MachineKind.none].
MachineKind inferMachineKind(String text) {
  final t = ' ${text.toLowerCase().replaceAll(RegExp(r'[^a-z0-9]+'), ' ').trim()} ';
  bool has(List<String> words) => words.any((w) => t.contains(' $w ') || t.contains(' ${w}s '));
  if (has(['treadmill', 'bike', 'cycle', 'cycling', 'elliptical', 'rower', 'rowing', 'stair', 'stairmaster', 'cross trainer', 'ski erg', 'stepper', 'spinning', 'spin'])) {
    return MachineKind.cardio;
  }
  if (has(['bodyweight', 'body weight', 'bw', 'band', 'bands', 'resistance band', 'none', 'mat', 'pull up bar', 'bench', 'no equipment', 'calisthenics', 'trx', 'rope'])) {
    return MachineKind.none;
  }
  if (has(['barbell', 'dumbbell', 'kettlebell', 'plate', 'ez bar', 'ez', 'trap bar', 'free weight', 'free weights', 'weights', 'bar', 'db', 'kb'])) {
    return MachineKind.freeWeights;
  }
  return MachineKind.bodyMachine;
}

/// The machine settings for legacy [text]: a matching built-in preset when one
/// fits (same name, or the text contains the preset name), else defaults for
/// the inferred kind.
Machine machineFromLegacyText(String text, String? locationId) {
  final name = text.trim();
  final key = nameKey(name);
  for (final p in machinePresets) {
    final pk = nameKey(p.name);
    if (pk == key || key == p.key.replaceAll('_', ' ') || (pk.length > 5 && key.contains(pk))) {
      return p.toMachine(locationId)..name = name;
    }
  }
  final kind = inferMachineKind(name);
  final alias = switch (key) {
    'dumbbell' || 'dumbbells' => 'dumbbells',
    'barbell' => 'barbell',
    'kettlebell' || 'kettlebells' => 'kettlebells',
    'bodyweight' || 'body weight' => 'bodyweight',
    'band' || 'bands' => 'resistance_bands',
    _ => null,
  };
  if (alias != null) return machinePresetByKey(alias)!.toMachine(locationId)..name = name;
  return Machine(
    name: name,
    kind: kind,
    locationId: locationId,
    weight: MachineWeight(
      stepKg: switch (kind) {
        MachineKind.bodyMachine => 5,
        MachineKind.freeWeights => 2.5,
        _ => 2.5,
      },
      type: Machine.defaultWeightType(kind),
    ),
    cardio: kind == MachineKind.cardio ? CardioSteps() : null,
  );
}

/// What a run did.
typedef EquipmentMigrationResult = ({int machinesCreated, int exercisesLinked, int workoutsChanged});

/// Runs the migration for the signed-in user. Safe to call on every start.
Future<EquipmentMigrationResult> migrateLegacyEquipment() async {
  final home = await GymDb.instance.ensureHome();
  final gyms = {for (final g in await GymDb.instance.all()) g.id};
  final machines = MachineDb.instance;
  final cache = <String, Machine>{}; // "location|name" -> machine
  var created = 0, linked = 0, changed = 0;
  for (final w in await WorkoutDb.instance.rows(orderBy: 'date ASC').then((r) => r.map(Workout.fromRow).toList())) {
    final loc = w.gymId != null && gyms.contains(w.gymId) ? w.gymId! : home.id;
    var touched = false;
    for (final e in w.exercises) {
      final text = e.equipment.trim();
      if (text.isEmpty || e.machineId != null || e.isYoga) continue;
      final ck = '$loc|${nameKey(text)}';
      var m = cache[ck] ?? await machines.findByName(loc, text);
      if (m == null) {
        m = machineFromLegacyText(text, loc);
        await machines.save(m);
        created++;
      }
      cache[ck] = m;
      e.machineId = m.id;
      linked++;
      touched = true;
    }
    if (touched) {
      await WorkoutDb.instance.save(w);
      changed++;
    }
  }
  return (machinesCreated: created, exercisesLinked: linked, workoutsChanged: changed);
}
