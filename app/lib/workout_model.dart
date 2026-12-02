import 'dart:convert';

import 'package:uuid/uuid.dart';

import 'cardio.dart';
import 'checkin_model.dart';
import 'db.dart' show nowUtc;
import 'gym.dart';
import 'muscles.dart' show cleanMuscles;
import 'nfc_checkin.dart';
import 'units.dart';
import 'yoga_block.dart';

export 'cardio.dart';
export 'checkin_model.dart';
export 'timed.dart';
export 'yoga_block.dart';
export 'gym.dart' show Gym, GymDb;

const categories = ['weight_training', 'bodyweight', 'cardio', 'other'];
const categoryLabels = {
  'weight_training': 'Weights',
  'bodyweight': 'Bodyweight',
  'cardio': 'Cardio',
  'other': 'Other',
};
const defaultEquipment = [
  'Barbell',
  'Dumbbell',
  'Machine',
  'Cable',
  'Bodyweight',
  'Kettlebell',
  'Band',
];
const weekdays = ['Monday', 'Tuesday', 'Wednesday', 'Thursday', 'Friday', 'Saturday', 'Sunday'];

String _two(int n) => n.toString().padLeft(2, '0');

/// "15x3" = 15 reps, 3 sets.
String formatRepsSets(int reps, int sets) => '${reps}x$sets';

/// 60 -> "60", 62.5 -> "62.5", null -> "BW" (no weight).
String kgNumber(double? kg) {
  if (kg == null) return 'BW';
  return kg == kg.roundToDouble()
      ? '${kg.toInt()}'
      : kg.toStringAsFixed(2).replaceFirst(RegExp(r'0+$'), '');
}

/// 60 -> "60kg", 62.5 -> "62.5kg", null -> "". Stored kg shown in [unit]
/// (default: the app-wide Settings unit; lb: 60 -> "132.3lb").
String formatWeight(double? kg, [WeightUnit? unit]) {
  final u = unit ?? UnitSetting.unit.value;
  return kg == null ? '' : (u == WeightUnit.kg ? '${kgNumber(kg)}kg' : formatWeightIn(kg, u));
}

/// A weight number without suffix in the Settings unit ("BW" for none).
String unitNumber(double? kg) =>
    kg == null ? 'BW' : (UnitSetting.unit.value == WeightUnit.kg ? kgNumber(kg) : weightNumber(kg, WeightUnit.lb));

/// " kg" / " lb" suffix of the Settings unit.
String get unitSuffix => unitLabel(UnitSetting.unit.value);

/// Body weight with one decimal in the Settings unit: "72.5 kg", "159.8 lb".
String bodyWeightText(double kg) => UnitSetting.unit.value == WeightUnit.kg
    ? '${kg.toStringAsFixed(1)} kg'
    : '${kgToLb(kg).toStringAsFixed(1)} lb';

/// [kg] moved by [delta]; at or below zero it becomes "no weight" (null).
double? stepKg(double? kg, double delta) {
  final v = ((kg ?? 0) + delta) * 100;
  return v.round() > 0 ? v.round() / 100 : null;
}

/// "1h 15m", "45m", "<1m" - a finished span (no ticking seconds anywhere).
String formatSpan(Duration d) {
  if (d.inMinutes < 1) return '<1m';
  final h = d.inHours, m = d.inMinutes % 60;
  return h > 0 ? '${h}h ${m}m' : '${m}m';
}

/// Planned length: 75 -> "1h 15m", 60 -> "1h", 45 -> "45m".
String formatEstimate(int minutes) {
  final h = minutes ~/ 60, m = minutes % 60;
  return h == 0 ? '${m}m' : (m == 0 ? '${h}h' : '${h}h ${m}m');
}

/// Local "HH:mm" for a UTC ISO timestamp ("--:--" when unknown).
String localTime(String? iso) {
  final t = iso == null ? null : DateTime.tryParse(iso)?.toLocal();
  return t == null ? '--:--' : '${_two(t.hour)}:${_two(t.minute)}';
}

/// Phone-local calendar date "YYYY-MM-DD".
String localDate(DateTime t) => '${t.year}-${_two(t.month)}-${_two(t.day)}';

/// Suggested session name for the local time of day.
String defaultSessionName([DateTime? now]) {
  final h = (now ?? DateTime.now()).toLocal().hour;
  final part = h >= 5 && h < 12
      ? 'Morning'
      : h >= 12 && h < 17
      ? 'Afternoon'
      : h >= 17 && h < 21
      ? 'Evening'
      : 'Night';
  return '$part workout';
}

List<Exercise> exercisesFrom(Object? v) {
  final list = v is String ? jsonDecode(v) : v;
  return list is List
      ? list.map((e) => Exercise.fromJson(Map<String, dynamic>.from(e as Map))).toList()
      : [];
}

String exercisesText(List<Exercise> l) => jsonEncode(l.map((e) => e.toJson()).toList());

/// "#RRGGBB" (upper case) or null for anything else.
String? cleanColor(Object? v) {
  if (v is! String) return null;
  final t = v.trim();
  return RegExp(r'^#[0-9A-Fa-f]{6}$').hasMatch(t) ? t.toUpperCase() : null;
}

/// An icon key (<= 40 chars of [a-z0-9_]) or null.
String? cleanIcon(Object? v) {
  if (v is! String) return null;
  final t = v.trim();
  return RegExp(r'^[a-z0-9_]{1,40}$').hasMatch(t) ? t : null;
}

/// Ad-hoc workouts (no session): neutral gray + the default icon.
const neutralColor = '#8A8F98', defaultIcon = 'fitness_center';

double? _num(Object? v) => v is num && v.isFinite ? v.toDouble() : null;

String? _idOrNull(Object? v) => v is String && v.trim().isNotEmpty ? v : null;

const maxSets = 50;

/// Which value of a set [applyFollow] works on.
enum SetField { reps, weight }

/// One set (ADDENDUM G): reps and an optional weight (null = bodyweight).
/// ADDENDUM W: [doneAt] (ISO UTC, null = not done) and whether the user set
/// reps / weight by hand ("manual": later sets do not overwrite it, see
/// set_follow.dart).
class SetEntry {
  int reps;
  double? weightKg;
  String? doneAt;
  bool repsManual, weightManual;
  SetEntry({
    this.reps = 10,
    this.weightKg,
    this.doneAt,
    this.repsManual = false,
    this.weightManual = false,
  });

  /// Lenient: junk -> null (dropped by the caller); negatives clamp/clear.
  /// The flags are read as stored; [listFrom] infers the missing ones.
  static SetEntry? tryJson(Object? j) {
    if (j is! Map || j['reps'] is! num) return null;
    final kg = _num(j['weight_kg']);
    final at = j['done_at'];
    return SetEntry(
      reps: (j['reps'] as num).toInt().clamp(0, 9999),
      weightKg: kg == null || kg <= 0 ? null : kg,
      doneAt: at is String && DateTime.tryParse(at) != null ? at : null,
      repsManual: j['reps_manual'] == true,
      weightManual: j['weight_manual'] == true,
    );
  }

  /// A stored set list. A set without a stored flag counts as manual when its
  /// value differs from the previous set's (set 0 is always manual).
  static List<SetEntry> listFrom(List raw) {
    final out = <SetEntry>[];
    for (final r in raw) {
      final s = tryJson(r);
      if (s == null) continue;
      final m = r as Map;
      if (out.isEmpty) {
        s
          ..repsManual = true
          ..weightManual = true;
      } else {
        final prev = out.last;
        if (!m.containsKey('reps_manual')) s.repsManual = s.reps != prev.reps;
        if (!m.containsKey('weight_manual')) s.weightManual = s.weightKg != prev.weightKg;
      }
      out.add(s);
    }
    return out;
  }

  Map<String, dynamic> toJson() => {
    'reps': reps,
    'weight_kg': weightKg,
    if (doneAt != null) 'done_at': doneAt,
    if (repsManual) 'reps_manual': true,
    if (weightManual) 'weight_manual': true,
  };
  SetEntry copy() => SetEntry(
    reps: reps,
    weightKg: weightKg,
    doneAt: doneAt,
    repsManual: repsManual,
    weightManual: weightManual,
  );
  double get volume => (weightKg ?? 0) * reps;

  bool get isDone => doneAt != null;

  /// "15 x 40kg", "15 reps" without weight.
  String get label => weightKg == null ? '$reps reps' : '$reps x ${formatWeight(weightKg)}';

  /// Best-set order: heavier wins, ties -> more reps. Unweighted sets lose.
  int compareTo(SetEntry o) {
    final c = (weightKg ?? -1).compareTo(o.weightKg ?? -1);
    return c != 0 ? c : reps.compareTo(o.reps);
  }
}

/// [sets] identical sets (old rows/clients: reps x sets at weight_kg).
List<SetEntry> expandSets(int reps, int sets, double? kg) => List.generate(
  sets.clamp(1, maxSets),
  (_) => SetEntry(reps: reps.clamp(0, 9999), weightKg: kg != null && kg > 0 ? kg : null),
);

/// The state a stored set list is read in: set 0 is manual, and so is every
/// value that differs from the previous set's (those were set by hand).
List<SetEntry> flagManual(List<SetEntry> l) {
  for (final (i, s) in l.indexed) {
    if (i == 0) {
      s.repsManual = s.weightManual = true;
    } else {
      s.repsManual = s.repsManual || s.reps != l[i - 1].reps;
      s.weightManual = s.weightManual || s.weightKg != l[i - 1].weightKg;
    }
  }
  return l;
}

/// Pyramid: set i (from set 2 on) = set 1 + i * [step]; a negative step is
/// a drop set. Weights at or below zero become "no weight"; the changed
/// sets are manual.
void rampSets(List<SetEntry> sets, double step) {
  if (sets.isEmpty) return;
  final base = sets.first.weightKg;
  for (var i = 1; i < sets.length; i++) {
    sets[i]
      ..weightKg = stepKg(base, step * i)
      ..weightManual = true;
  }
}

/// Undo of a removed set: back at [index] (clamped), unless it is already
/// in the list or the list is full. True when it was put back.
bool restoreSet(List<SetEntry> sets, SetEntry s, int index) {
  if (sets.contains(s) || sets.length >= maxSets) return false;
  sets.insert(index.clamp(0, sets.length), s);
  return true;
}

/// Grows (copying the last value; not done, not manual) or shrinks [sets] to [n] (1..50) entries.
void resizeSets(List<SetEntry> sets, int n) {
  n = n.clamp(1, maxSets);
  if (sets.length > n) sets.removeRange(n, sets.length);
  while (sets.length < n) {
    sets.add(sets.isEmpty ? SetEntry() : SetEntry(reps: sets.last.reps, weightKg: sets.last.weightKg));
  }
}

/// Unknown keys of a JSON object (kept and sent back: forward compatibility).
Map<String, dynamic> unknownKeys(Map<String, dynamic> j, Set<String> known) => {
  for (final e in j.entries)
    if (!known.contains(e.key)) e.key: e.value,
};

const _exerciseKeys = {
  'id', 'name', 'category', 'equipment', 'weight_kg', 'reps', 'sets', 'set_list', //
  'type', 'done', 'cardio', 'timed', 'description', 'yoga', //
  'def_id', 'machine_id', 'muscles',
};

class Exercise {
  final String id;
  String name;
  String category;
  String equipment;

  /// "strength" (sets) or "cardio" (activity/speed/distance/time, no sets).
  String type;

  bool _done;

  /// Cardio values; only sent for cardio exercises.
  Cardio cardio;

  /// The yoga BLOCK of a yoga item (ADDENDUM P): poses, sets, transition
  /// and the recorded holds. Only sent for yoga items; the 0.7.0 shapes
  /// (pose / flow / timed) are migrated on read.
  YogaBlock yoga;

  /// How-to notes (shown on cards and editors).
  String description;

  /// ADDENDUM O: the library entry (ExerciseDef id) and the machine used (a
  /// Machine id), plus the muscles worked (keys, copied from the def at add
  /// time). All optional; [equipment] stays as the legacy free text.
  String? defId, machineId;
  List<String> muscles;

  /// Keys this version does not know, preserved on the way back.
  Map<String, dynamic> extra;

  /// One entry per set, in order (1..50). The old summary fields derive
  /// from it: sets = length, reps = first set's reps, weight = max weight.
  List<SetEntry> setList;

  Exercise({
    String? id,
    this.name = '',
    this.category = 'weight_training',
    this.equipment = '',
    double? weightKg,
    int reps = 10,
    int sets = 3,
    List<SetEntry>? setList,
    String? type,
    bool done = false,
    Cardio? cardio,
    YogaBlock? yoga,
    this.description = '',
    this.defId,
    this.machineId,
    List<String>? muscles,
    Map<String, dynamic>? extra,
  }) : id = id ?? const Uuid().v4(),
       _done = done, // ignore: prefer_initializing_formals
       muscles = muscles ?? [],
       yoga = yoga ?? YogaBlock(),
       type = type == typeTimed || yoga != null
           ? typeYoga
           : exerciseTypes.contains(type)
           ? type!
           : category == 'cardio'
           ? typeCardio
           : typeStrength,
       cardio = cardio ?? Cardio(),
       extra = extra ?? {},
       setList = flagManual(
         setList != null && setList.isNotEmpty
             ? setList.take(maxSets).toList()
             : expandSets(reps, sets, weightKg),
       );

  factory Exercise.fromJson(Map<String, dynamic> j) {
    final raw = j['set_list'];
    final name = j['name'] as String? ?? '';
    final activity = cardioActivities.firstWhere(
      (a) => a.toLowerCase() == name.trim().toLowerCase(),
      orElse: () => 'Other',
    );
    return Exercise(
      id: j['id'] as String?,
      name: name,
      category: categories.contains(j['category']) ? j['category'] as String : 'other',
      equipment: j['equipment'] as String? ?? '',
      weightKg: _num(j['weight_kg']),
      reps: (j['reps'] as num?)?.toInt() ?? 0,
      sets: (j['sets'] as num?)?.toInt() ?? 0,
      // Missing/empty (old rows): derived from the summary fields above.
      setList: raw is List ? SetEntry.listFrom(raw) : null,
      // Missing type (old rows): derived from category == "cardio".
      type: j['type'] as String?,
      done: j['done'] == true || j['done'] == 1,
      cardio: Cardio.fromJson(j['cardio'], fallbackActivity: activity),
      yoga: j['type'] == typeYoga || j['type'] == typeTimed || j['yoga'] is Map
          ? yogaFromExerciseJson(j['yoga'], legacyTimed: j['timed'], name: name)
          : null,
      description: j['description'] is String ? j['description'] as String : '',
      defId: _idOrNull(j['def_id']),
      machineId: _idOrNull(j['machine_id']),
      muscles: cleanMuscles(j['muscles']),
      extra: unknownKeys(j, _exerciseKeys),
    );
  }

  /// Gym exercises: derived from the sets (>= 1 set, all with a done_at);
  /// an old row that only has the stored tick and no done_at counts by the
  /// tick. Cardio / yoga: the stored flag, set from their own runs.
  bool get done {
    if (!isStrength) return _done;
    if (setList.any((s) => s.doneAt != null)) return setList.every((s) => s.doneAt != null);
    return _done;
  }

  /// Strength: false clears every set's done_at; true marks the sets still
  /// open as done now. Other types: the stored flag.
  set done(bool v) {
    if (isStrength) {
      for (final s in setList) {
        s.doneAt = v ? (s.doneAt ?? nowUtc()) : null;
      }
    }
    _done = v;
  }

  bool get isCardio => type == typeCardio;
  bool get isYoga => type == typeYoga;
  bool get isStrength => type == typeStrength;

  /// Cardio/timed send no set_list and empty summary fields (never fake sets).
  Map<String, dynamic> toJson() => {
    ...extra,
    'id': id,
    'name': name,
    'category': category,
    'equipment': equipment,
    'type': type,
    'description': description,
    'done': done,
    if (defId != null) 'def_id': defId,
    if (machineId != null) 'machine_id': machineId,
    if (muscles.isNotEmpty) 'muscles': muscles,
    if (isCardio) ...{
      'weight_kg': null,
      'reps': 0,
      'sets': 0,
      'cardio': cardio.toJson(),
    } else if (isYoga) ...{
      'category': 'bodyweight',
      'weight_kg': null,
      'reps': 0,
      'sets': yoga.sets,
      'yoga': yoga.toJson(),
    } else ...{
      'weight_kg': weightKg,
      'reps': reps,
      'sets': sets,
      'set_list': [for (final s in setList) s.toJson()],
    },
  };

  /// Switches strength / cardio / yoga (category follows; "timed" = yoga).
  void setType(String t) {
    type = t == typeTimed ? typeYoga : t;
    if (t == typeCardio) {
      category = 'cardio';
    } else if (isYoga) {
      category = 'bodyweight';
    } else if (category == 'cardio') {
      category = 'weight_training';
    }
  }

  /// Records [actualS] held for pose [pose] of yoga set [set]; everything
  /// done ticks the exercise.
  void recordYogaHold(int set, int pose, int actualS) {
    if (!isYoga) return;
    yoga.recordHold(set, pose, actualS);
    if (yoga.allDone) done = true;
  }

  int get sets => setList.length;
  int get reps => setList.first.reps;

  /// Heaviest set (null if no set has a weight).
  double? get weightKg => setList
      .map((s) => s.weightKg)
      .nonNulls
      .fold<double?>(null, (m, w) => m == null || w > m ? w : m);

  /// Quick-row edits: every set gets these reps / this weight; [sets]
  /// resizes (new sets copy the last one).
  set reps(int v) {
    for (final s in setList) {
      s.reps = v;
    }
  }

  set weightKg(double? v) {
    for (final s in setList) {
      s.weightKg = v;
    }
  }

  set sets(int n) => resizeSets(setList, n);

  /// Volume: sum of reps * weight over sets with a weight (cardio: none).
  double get volume => !isStrength ? 0 : setList.fold(0.0, (a, s) => a + s.volume);

  /// All reps (bodyweight work's trend measure).
  int get totalReps => !isStrength ? 0 : setList.fold(0, (a, s) => a + s.reps);

  SetEntry get bestSet => setList.reduce((a, b) => b.compareTo(a) > 0 ? b : a);

  /// Same values (incl. the tick), new id. Deep copy.
  Exercise copy() =>
      Exercise.fromJson(toJson()..remove('id'))..setList = [for (final s in setList) s.copy()];

  /// Un-ticked copy (sets not done, manual flags kept): duplicate, "Repeat", workouts planned from a session
  /// (yoga holds / rounds lose their recorded times).
  Exercise fresh() => copy()
    ..done = false
    ..yoga.resetResults();

  /// Seconds actually held in a yoga item (> 0 only, set by set).
  List<int> get holdSeconds => isYoga ? yoga.holdSeconds : const [];

  String get repsSets => formatRepsSets(reps, sets);

  /// Compact sets: "15x3 @ 40kg", "15 x 40 / 45 / 50 kg",
  /// "15x5 @ 40 -> 60 kg", "12/10/8 @ 40/45/50", "12/10/8 @ 40kg".
  /// Cardio: "5.2 km - 30:00 - 10.4 km/h - 2% incline".
  String get setsText {
    if (isCardio) return cardio.details.isEmpty ? 'Cardio' : cardio.details;
    if (isYoga) return yogaDetails(yoga);
    final kgs = [for (final s in setList) s.weightKg];
    final sameReps = setList.every((s) => s.reps == reps);
    final sameKg = kgs.every((k) => k == kgs.first);
    final kgPart = sameKg ? formatWeight(kgs.first) : null;
    if (sameReps) {
      if (sameKg) return kgPart!.isEmpty ? repsSets : '$repsSets @ $kgPart';
      return sets <= 4
          ? '$reps x ${kgs.map(unitNumber).join(' / ')} $unitSuffix'
          : '$repsSets @ ${unitNumber(kgs.first)} -> ${unitNumber(kgs.last)} $unitSuffix';
    }
    final r = setList.map((s) => s.reps).join('/');
    if (sameKg) return kgPart!.isEmpty ? r : '$r @ $kgPart';
    return '$r @ ${kgs.map(unitNumber).join('/')}';
  }

  /// Card title: "Bench Press - Barbell"; cardio "Running" (or
  /// "Intervals - Running" when the name differs from the activity).
  String get title {
    if (isCardio) {
      final n = name.trim();
      return n.isEmpty || n.toLowerCase() == cardio.activity.toLowerCase()
          ? cardio.activity
          : '$n - ${cardio.activity}';
    }
    return [name, equipment].where((s) => s.isNotEmpty).join(' - ');
  }

  /// "Bench Press - Barbell - 15x3 @ 60kg", "Running - 5 km - 30:00".
  String get summary => isCardio
      ? [title, cardio.details].where((s) => s.isNotEmpty).join(' - ')
      : isYoga
      ? [name, yogaDetails(yoga)].where((s) => s.isNotEmpty).join(' - ')
      : [name, equipment, setsText].where((s) => s.isNotEmpty).join(' - ');
}

/// Ticked / total, e.g. (3, 5) for the session header "3/5 done".
({int done, int total}) doneCount(List<Exercise> l) =>
    (done: l.where((e) => e.done).length, total: l.length);

/// "Repeat": a fresh un-ticked copy of item [i] right below it. Returns it.
Exercise repeatExercise(List<Exercise> l, int i) {
  final c = l[i].fresh();
  l.insert(i + 1, c);
  return c;
}

/// Session lifecycle (ADDENDUM F).
const statusPlanned = 'planned', statusRunning = 'running', statusDone = 'done';
const statuses = [statusPlanned, statusRunning, statusDone];

/// A known [raw] status wins; otherwise (old clients/rows, junk) it is
/// derived: end_at set -> done, start_at set -> running, else planned.
String deriveStatus(Object? raw, String? startAt, String? endAt) => statuses.contains(raw)
    ? raw as String
    : endAt != null
    ? statusDone
    : startAt != null
    ? statusRunning
    : statusPlanned;

/// A session (v0.2.0 "workout"); the wire key stays "workouts".
class Workout {
  final String id;
  String name;
  String? routineId;
  String date; // the day it is planned for / took place (phone local)
  String day;
  String status;
  String? startAt; // null while planned
  String? endAt;
  double? startLat, startLon, endLat, endLon;
  List<Exercise> exercises;
  String updatedAt;
  bool deleted;
  bool dirty;

  // ADDENDUM H.
  int? estimatedMin;
  String? gymId, gymName;
  double? gymLat, gymLon; // copy of the chosen gym at planning time
  bool atGym; // started within a saved gym's radius / manual at a saved gym
  bool manual; // entered after the fact

  /// End-of-session check-in (ADDENDUM I); null = none.
  Checkin? checkin;

  /// ADDENDUM L: how-to / notes, and the colour + icon copied from the
  /// session at creation ("#RRGGBB" / icon key; null = ad hoc).
  String description;
  String? color, icon;

  /// ADDENDUM P: "gym" (default) or "yoga". A yoga workout carries its
  /// [yoga] block at the top level and no exercise items; a gym workout may
  /// hold yoga blocks as exercise items instead.
  String kind;
  YogaBlock? yoga;

  /// ADDENDUM W: the session variant it was started from (null = main) and
  /// its name (kept as text when the variant is deleted later).
  String? variantId, variantName;

  /// Keys this version does not know, preserved on the way back.
  Map<String, dynamic> extra;

  Workout({
    this.variantId,
    this.variantName,
    this.checkin,
    this.description = '',
    this.color,
    this.icon,
    String kind = kindGym,
    YogaBlock? yoga,
    required this.id,
    this.name = '',
    this.routineId,
    required this.date,
    required this.day,
    String? status,
    this.startAt,
    this.endAt,
    this.startLat,
    this.startLon,
    this.endLat,
    this.endLon,
    List<Exercise>? exercises,
    required this.updatedAt,
    this.deleted = false,
    this.dirty = true,
    this.estimatedMin,
    this.gymId,
    this.gymName,
    this.gymLat,
    this.gymLon,
    this.atGym = false,
    this.manual = false,
    Map<String, dynamic>? extra,
  }) : status = deriveStatus(status, startAt, endAt),
       kind = cleanKind(kind),
       yoga = cleanKind(kind) == kindYoga ? (yoga ?? YogaBlock()) : null,
       exercises = exercises ?? [],
       extra = extra ?? {};

  bool get isYogaSession => kind == kindYoga;

  /// Every yoga block of the workout: the top-level one, then the yoga
  /// items.
  List<YogaBlock> get yogaBlocks => [
    ?yoga,
    for (final e in exercises)
      if (e.isYoga) e.yoga,
  ];

  /// Seconds actually held in the whole workout (> 0 only).
  List<int> get holdSeconds => [for (final b in yogaBlocks) ...b.holdSeconds];

  /// Exercise-like items for code that walks exercises (records, game): the
  /// top-level yoga block as a yoga item named like the workout, then the
  /// exercises.
  List<Exercise> get recordItems => [
    if (yoga != null) Exercise(id: '$id-yoga', name: name, type: typeYoga, yoga: yoga),
    ...exercises,
  ];

  /// New PLANNED session for [day] (default today). From a [routine],
  /// exercises are prefilled with copies of the planned targets.
  factory Workout.plan({
    String? name,
    Routine? routine,
    DateTime? day,
    DateTime? now,
    int? estimatedMin,
    Gym? gym,
    String? kind,
    String? variantId,
  }) {
    final t = (now ?? DateTime.now()).toLocal(), d = (day ?? t).toLocal();
    final n = name?.trim() ?? '';
    final variant = routine?.variantById(variantId);
    return Workout(
      variantId: variant?.id,
      variantName: variant?.name,
      kind: routine?.kind ?? kind ?? kindGym,
      yoga: routine?.yoga?.freshCopy(),
      id: const Uuid().v4(),
      name: n.isEmpty ? defaultSessionName(t) : n,
      routineId: routine?.id,
      date: localDate(d),
      day: weekdays[d.weekday - 1],
      status: statusPlanned,
      exercises: routine?.exercisesFor(variant?.id).map((e) => e.fresh()).toList(),
      updatedAt: t.toUtc().toIso8601String(),
      estimatedMin: estimatedMin ?? routine?.estimatedMin,
      description: routine?.description ?? '',
      color: routine == null ? neutralColor : routine.color,
      icon: routine == null ? defaultIcon : routine.icon,
    )..setGym(gym);
  }

  /// Planned and started right away at [now].
  factory Workout.start([DateTime? now, String? name, Routine? routine, String? variantId]) =>
      Workout.plan(now: now, name: name, routine: routine, variantId: variantId)..begin(now);

  /// The session this workout was made from (wire key "routine_id").
  String? get sessionId => routineId;

  bool get isPlanned => status == statusPlanned;
  bool get isRunning => status == statusRunning;
  bool get isDone => status == statusDone;

  /// Copies [g] (or clears the location). A manual session at a saved gym
  /// counts as "at the gym" (Home never does).
  void setGym(Gym? g) {
    gymId = g?.id;
    gymName = g?.name;
    gymLat = g?.lat;
    gymLon = g?.lon;
    if (manual) atGym = g != null && !g.isHome;
  }

  /// The start GPS fix: at_gym when it lies within the chosen gym's or any
  /// saved gym's radius (a matching saved gym fills an empty gym choice).
  void applyStartFix(
    double lat,
    double lon,
    Iterable<Gym> gyms, {
    Iterable<NfcCheckin> checkins = const [],
  }) {
    startLat = lat;
    startLon = lon;
    final chosen =
        gymLat != null && gymLon != null && distanceM(gymLat!, gymLon!, lat, lon) <= gymRadiusM;
    final near = gymAt(gyms, lat, lon);
    if (!chosen && near != null && gymId == null) setGym(near);
    atGym = chosen || near != null;
    applyNfcCheckins(checkins, gyms);
  }

  /// ADDENDUM T: a start within 90 minutes after an NFC check-in at this
  /// workout's location (any location when none is chosen yet, which then
  /// fills it) verifies at_gym. Only ever turns at_gym ON; true when it did.
  bool applyNfcCheckins(Iterable<NfcCheckin> checkins, [Iterable<Gym> gyms = const []]) {
    final c = matchingCheckin(startAt, checkins, locationId: gymId, gyms: gyms);
    if (c == null) return false;
    if (gymId == null) {
      for (final g in gyms) {
        if (g.id == c.locationId && !g.deleted) setGym(g);
      }
    }
    atGym = true;
    return true;
  }

  /// Planned -> running: start time now; the date becomes the actual day.
  void begin([DateTime? now]) {
    final t = (now ?? DateTime.now()).toLocal();
    startAt = t.toUtc().toIso8601String();
    endAt = null;
    date = localDate(t);
    day = weekdays[t.weekday - 1];
    status = statusRunning;
  }

  /// Running -> done.
  void finish([DateTime? now]) {
    endAt = (now ?? DateTime.now()).toUtc().toIso8601String();
    status = statusDone;
  }

  /// Toggles set [i] of strength exercise [e]: done now, or back to open.
  /// The caller saves. Finishing never needs every set done.
  void markSet(Exercise e, int i, {DateTime? now}) {
    if (!e.isStrength || i < 0 || i >= e.setList.length) return;
    final s = e.setList[i];
    s.doneAt = s.doneAt == null ? (now ?? DateTime.now()).toUtc().toIso8601String() : null;
    e._done = false;
  }

  /// The first set of [e] that is not done yet (null when all are done).
  int? nextSetIndex(Exercise e) {
    final i = e.setList.indexWhere((s) => s.doneAt == null);
    return i < 0 ? null : i;
  }

  String get title => name.isEmpty ? 'Workout' : name;

  Duration elapsed([DateTime? now]) {
    final s = startAt == null ? null : DateTime.tryParse(startAt!);
    if (s == null) return Duration.zero;
    final e = endAt == null ? (now ?? DateTime.now()) : DateTime.tryParse(endAt!);
    return (e ?? s).difference(s);
  }

  Duration? get estimate =>
      estimatedMin == null || estimatedMin! <= 0 ? null : Duration(minutes: estimatedMin!);

  /// Contract JSON (server). Server workouts are never dirty.
  factory Workout.fromJson(Map<String, dynamic> j, {bool dirty = false}) {
    final est = j['estimated_min'];
    return Workout(
      id: j['id'] as String,
      name: j['name'] as String? ?? '',
      routineId: j['routine_id'] as String?,
      date: j['date'] as String? ?? '',
      day: j['day'] as String? ?? '',
      status: j['status'] as String?,
      startAt: _ts(j['start_at']),
      endAt: _ts(j['end_at']),
      startLat: _num(j['start_lat']),
      startLon: _num(j['start_lon']),
      endLat: _num(j['end_lat']),
      endLon: _num(j['end_lon']),
      exercises: exercisesFrom(j['exercises']),
      updatedAt: j['updated_at'] as String,
      deleted: _bool(j['deleted']),
      dirty: dirty,
      estimatedMin: est is num && est.isFinite && est > 0 ? est.round() : null,
      gymId: _ts(j['gym_id']),
      gymName: _ts(j['gym_name']),
      gymLat: _num(j['gym_lat']),
      gymLon: _num(j['gym_lon']),
      atGym: _bool(j['at_gym']),
      manual: _bool(j['manual']),
      checkin: Checkin.tryJson(_jsonValue(j['checkin'])),
      description: j['description'] is String ? j['description'] as String : '',
      color: cleanColor(j['color']),
      icon: cleanIcon(j['icon']),
      kind: cleanKind(j['kind']),
      yoga: cleanKind(j['kind']) == kindYoga ? YogaBlock.fromJson(_jsonValue(j['yoga'])) : null,
      variantId: _ts(j['variant_id']),
      variantName: _ts(j['variant_name']),
      extra: unknownKeys(j, _workoutKeys),
    );
  }

  /// Has a check-in with any content.
  bool get hasCheckin => checkin != null && !checkin!.isEmpty;

  /// Known fields only (the DB row has a column for each).
  Map<String, dynamic> _known() => {
    'id': id,
    'name': name,
    'routine_id': routineId,
    'date': date,
    'day': day,
    'status': status,
    'start_at': startAt,
    'end_at': endAt,
    'start_lat': startLat,
    'start_lon': startLon,
    'end_lat': endLat,
    'end_lon': endLon,
    'exercises': exercises.map((e) => e.toJson()).toList(),
    'updated_at': updatedAt,
    'deleted': deleted,
    'estimated_min': estimatedMin,
    'gym_id': gymId,
    'gym_name': gymName,
    'gym_lat': gymLat,
    'gym_lon': gymLon,
    'at_gym': atGym,
    'manual': manual,
    'description': description,
    'color': color,
    'icon': icon,
    'kind': kind,
    if (yoga != null) 'yoga': yoga!.toJson(),
    if (variantId != null) 'variant_id': variantId,
    if (variantName != null) 'variant_name': variantName,
  };

  /// "checkin" is absent when there is none.
  Map<String, dynamic> toJson() => {
    ...extra,
    ..._known(),
    if (checkin != null) 'checkin': checkin!.toJson(),
  };

  /// Local DB row: exercises as JSON text, bools as ints, unknown keys
  /// in the "extra" column.
  factory Workout.fromRow(Map<String, Object?> r) {
    final m = Map<String, dynamic>.from(r)
      ..remove('user_id')
      ..remove('dirty');
    final x = m.remove('extra');
    try {
      final e = x is String && x.isNotEmpty ? jsonDecode(x) : null;
      if (e is Map) {
        for (final k in e.keys) {
          // A check-in a 0.5 app stored among the unknown keys still counts.
          if (k is String && (!_workoutKeys.contains(k) || (k == 'checkin' && m[k] == null))) {
            m[k] = e[k];
          }
        }
      }
    } on FormatException {
      // corrupt extra: ignore
    }
    return Workout.fromJson(m, dirty: r['dirty'] == 1);
  }

  Map<String, Object?> toRow() => _known()
    ..['exercises'] = exercisesText(exercises)
    ..['deleted'] = deleted ? 1 : 0
    ..['at_gym'] = atGym ? 1 : 0
    ..['manual'] = manual ? 1 : 0
    ..['variant_id'] = variantId
    ..['variant_name'] = variantName
    ..['extra'] = jsonEncode(extra)
    ..['yoga'] = yoga == null ? null : jsonEncode(yoga!.toJson())
    ..['checkin'] = checkin == null ? null : jsonEncode(checkin!.toJson())
    ..['dirty'] = dirty ? 1 : 0;

  /// Marks a local edit.
  void touch() {
    updatedAt = nowUtc();
    dirty = true;
  }
}

const _workoutKeys = {
  'id', 'name', 'routine_id', 'date', 'day', 'status', 'start_at', 'end_at', //
  'start_lat', 'start_lon', 'end_lat', 'end_lon', 'exercises', 'updated_at', 'deleted',
  'estimated_min', 'gym_id', 'gym_name', 'gym_lat', 'gym_lon', 'at_gym', 'manual',
  'dirty', 'user_id', 'extra', 'checkin', 'description', 'color', 'icon', 'kind', 'yoga',
  'variant_id', 'variant_name',
};

bool _bool(Object? v) => v == true || v == 1;

/// A JSON column (text) or an already decoded value.
Object? _jsonValue(Object? v) {
  if (v is! String) return v;
  try {
    return jsonDecode(v);
  } on FormatException {
    return null;
  }
}

/// A past session entered after the fact: [date] local day, [start] and
/// [end] local times of day (minutes since midnight). An end at or before
/// the start crosses midnight (ends the next day). Status done, manual.
/// From a saved [session]: its id, colour, icon and description are copied.
Workout pastSession({
  required String name,
  required DateTime date,
  required int startMinute,
  required int endMinute,
  int? estimatedMin,
  Gym? gym,
  List<Exercise>? exercises,
  Routine? session,
}) {
  final d = DateTime(date.year, date.month, date.day);
  final s = d.add(Duration(minutes: startMinute));
  var e = d.add(Duration(minutes: endMinute));
  if (!e.isAfter(s)) e = e.add(const Duration(days: 1));
  final n = name.trim();
  return Workout(
    id: const Uuid().v4(),
    routineId: session?.id,
    description: session?.description ?? '',
    color: session?.color,
    icon: session?.icon,
    kind: session?.kind ?? kindGym,
    yoga: session?.yoga?.freshCopy(),
    name: n.isEmpty ? defaultSessionName(s) : n,
    date: localDate(s),
    day: weekdays[s.weekday - 1],
    status: statusDone,
    startAt: s.toUtc().toIso8601String(),
    endAt: e.toUtc().toIso8601String(),
    exercises: exercises,
    updatedAt: nowUtc(),
    estimatedMin: estimatedMin,
    manual: true,
  )..setGym(gym);
}

/// Minutes since local midnight of a UTC ISO timestamp (null if unknown).
int? localMinuteOf(String? iso) {
  final t = iso == null ? null : DateTime.tryParse(iso)?.toLocal();
  return t == null ? null : t.hour * 60 + t.minute;
}

/// Edits the facts of a finished (history) session in place: name, local
/// [date], start/end time of day (minutes since midnight; an end at or
/// before the start crosses midnight), estimate and gym. Everything derived
/// follows: day name, start_at/end_at (so duration, hours and streak day),
/// and at_gym - manual sessions: a gym is chosen; tracked sessions: the start
/// GPS fix lies within the chosen gym or a saved gym (no fix: a gym is
/// chosen). The caller saves it (bumps updated_at, marks dirty -> syncs).
void editFinishedSession(
  Workout w, {
  required String name,
  required DateTime date,
  required int startMinute,
  required int endMinute,
  int? estimatedMin,
  Gym? gym,
  Iterable<Gym> savedGyms = const [],
}) {
  final d = DateTime(date.year, date.month, date.day);
  final s = d.add(Duration(minutes: startMinute));
  var e = d.add(Duration(minutes: endMinute));
  if (!e.isAfter(s)) e = e.add(const Duration(days: 1));
  final n = name.trim();
  w
    ..name = n.isEmpty ? (w.name.trim().isEmpty ? defaultSessionName(s) : w.name) : n
    ..date = localDate(s)
    ..day = weekdays[s.weekday - 1]
    ..status = statusDone
    ..startAt = s.toUtc().toIso8601String()
    ..endAt = e.toUtc().toIso8601String()
    ..estimatedMin = estimatedMin == null || estimatedMin <= 0 ? null : estimatedMin
    ..setGym(gym);
  if (!w.manual) {
    final lat = w.startLat, lon = w.startLon;
    w.atGym = lat == null || lon == null
        ? gym != null
        : (gym != null && gym.contains(lat, lon)) || gymAt(savedGyms, lat, lon) != null;
  }
}

/// Empty strings from older rows count as "not set".
String? _ts(Object? v) => v is String && v.isNotEmpty ? v : null;

/// Mean length of finished sessions (zero when there are none).
Duration averageSessionLength(Iterable<Workout> sessions) {
  final l = [
    for (final w in sessions)
      if (!w.deleted && w.isDone) w.elapsed(),
  ].where((d) => d > Duration.zero).toList();
  return l.isEmpty ? Duration.zero : l.reduce((a, b) => a + b) ~/ l.length;
}

/// Default estimate for a new plan (minutes, rounded to 5): the routine's
/// typical length (its finished sessions), else the user's average, else 60.
int defaultEstimateMin(Iterable<Workout> history, [Routine? routine]) {
  var avg = routine == null
      ? Duration.zero
      : averageSessionLength(history.where((w) => w.routineId == routine.id));
  if (avg == Duration.zero) avg = averageSessionLength(history);
  if (avg == Duration.zero) return 60;
  return ((avg.inMinutes / 5).round() * 5).clamp(5, 600);
}

/// Time-bar fill while running: elapsed / [estimate] when the session has
/// one, else elapsed / max(60 min, average); capped at 1.
double timeBarFill(Duration elapsed, Duration average, [Duration? estimate]) {
  const hour = Duration(minutes: 60);
  final scale = estimate != null && estimate > Duration.zero
      ? estimate
      : average > hour
      ? average
      : hour;
  return (elapsed.inSeconds / scale.inSeconds).clamp(0.0, 1.0);
}

/// What the time bar shows: end labels, the centred total (done only), fill.
typedef TimeBarState = ({String left, String right, String? center, double fill});

TimeBarState timeBarState(Workout w, {DateTime? now, Duration average = Duration.zero}) {
  if (w.isPlanned || w.startAt == null) {
    return (left: '--:--', right: '--:--', center: null, fill: 0.0);
  }
  if (!w.isDone || w.endAt == null) {
    return (
      left: localTime(w.startAt),
      right: '--:--',
      center: null,
      fill: timeBarFill(w.elapsed(now), average, w.estimate),
    );
  }
  return (
    left: localTime(w.startAt),
    right: localTime(w.endAt),
    center: formatSpan(w.elapsed()),
    fill: 1.0,
  );
}

/// Reusable plan ("session" in the UI, wire key "routines"); exercises are
/// the planned targets. [color] is unique among the user's sessions.
class Routine {
  final String id;
  String name;
  String description;
  String? color; // "#RRGGBB"
  String? icon; // icon key (lib/presets/icon_keys.dart)
  int? estimatedMin;
  List<Exercise> exercises;
  String updatedAt;
  bool deleted;
  bool dirty;

  /// ADDENDUM P: "gym" (default) or "yoga"; a yoga session has its [yoga]
  /// block at the top level and no exercise items.
  String kind;
  YogaBlock? yoga;

  /// ADDENDUM W: other versions of the same exercises with their own sets
  /// (max [maxVariants]); the main version is [exercises].
  List<RoutineVariant> variants;

  Routine({
    String? id,
    this.name = '',
    this.description = '',
    this.color,
    this.icon,
    this.estimatedMin,
    List<Exercise>? exercises,
    String? updatedAt,
    this.deleted = false,
    this.dirty = true,
    String kind = kindGym,
    YogaBlock? yoga,
    List<RoutineVariant>? variants,
  }) : id = id ?? const Uuid().v4(),
       variants = variants ?? [],
       kind = cleanKind(kind),
       yoga = cleanKind(kind) == kindYoga ? (yoga ?? YogaBlock()) : null,
       exercises = exercises ?? [],
       updatedAt = updatedAt ?? nowUtc();

  bool get isYogaSession => kind == kindYoga;

  factory Routine.fromJson(Map<String, dynamic> j, {bool dirty = false}) {
    final est = j['estimated_min'];
    return Routine(
      id: j['id'] as String,
      name: j['name'] as String? ?? '',
      description: j['description'] is String ? j['description'] as String : '',
      color: cleanColor(j['color']),
      icon: cleanIcon(j['icon']),
      estimatedMin: est is num && est.isFinite && est > 0 ? est.round() : null,
      exercises: exercisesFrom(j['exercises']),
      updatedAt: j['updated_at'] as String,
      deleted: j['deleted'] == true || j['deleted'] == 1,
      dirty: dirty,
      kind: cleanKind(j['kind']),
      yoga: cleanKind(j['kind']) == kindYoga ? YogaBlock.fromJson(_jsonValue(j['yoga'])) : null,
      variants: RoutineVariant.listFrom(_jsonValue(j['variants'])),
    );
  }

  factory Routine.fromRow(Map<String, Object?> r) =>
      Routine.fromJson(Map<String, dynamic>.from(r), dirty: r['dirty'] == 1);

  Map<String, dynamic> toJson() => {
    'id': id,
    'name': name,
    'description': description,
    'color': color,
    'icon': icon,
    'estimated_min': estimatedMin,
    'exercises': exercises.map((e) => e.toJson()).toList(),
    'updated_at': updatedAt,
    'deleted': deleted,
    'kind': kind,
    if (yoga != null) 'yoga': yoga!.toJson(),
    if (variants.isNotEmpty) 'variants': _variantsJson(),
  };

  Map<String, Object?> toRow() => toJson()
    ..['variants'] = jsonEncode(_variantsJson())
    ..['yoga'] = yoga == null ? null : jsonEncode(yoga!.toJson())
    ..['exercises'] = exercisesText(exercises)
    ..['deleted'] = deleted ? 1 : 0
    ..['dirty'] = dirty ? 1 : 0;

  void touch() {
    updatedAt = nowUtc();
    dirty = true;
  }

  /// Overrides of exercises that are no longer in the session are not stored.
  List<Map<String, dynamic>> _variantsJson() {
    final ids = {for (final e in exercises) e.id};
    return [for (final v in variants) v.toJson(only: ids)];
  }

  RoutineVariant? variantById(String? id) =>
      id == null ? null : variants.where((v) => v.id == id).firstOrNull;

  /// True when [name] is usable for a variant: not empty, not another
  /// variant's name (case-insensitive).
  bool variantNameFree(String name, {String? exceptId}) {
    final n = name.trim().toLowerCase();
    return n.isNotEmpty && !variants.any((v) => v.id != exceptId && v.name.toLowerCase() == n);
  }

  /// The exercises of variant [variantId] (null / unknown = main): deep
  /// copies with the SAME ids, the variant's set lists applied; exercises
  /// without an override keep the main sets.
  List<Exercise> exercisesFor(String? variantId) {
    final v = variantById(variantId);
    return [
      for (final e in exercises)
        Exercise.fromJson(e.toJson())
          ..setList = [
            for (final s in (v != null && e.isStrength ? v.sets[e.id] : null) ?? e.setList) s.copy(),
          ],
    ];
  }

  /// A new variant copying the sets of main or of variant [fromVariantId].
  /// Null when [name] is not free or there are already [maxVariants].
  RoutineVariant? addVariant(String name, [String? fromVariantId]) {
    if (variants.length >= maxVariants || !variantNameFree(name)) return null;
    final v = RoutineVariant(
      id: const Uuid().v4(),
      name: name.trim(),
      sets: {
        for (final e in exercisesFor(fromVariantId))
          if (e.isStrength) e.id: e.setList,
      },
    );
    variants.add(v);
    return v;
  }

  bool renameVariant(String variantId, String name) {
    final v = variantById(variantId);
    if (v == null || !variantNameFree(name, exceptId: variantId)) return false;
    v.name = name.trim();
    return true;
  }

  /// Workouts already done keep their variant_name text.
  bool deleteVariant(String variantId) {
    final n = variants.length;
    variants.removeWhere((v) => v.id == variantId);
    return variants.length < n;
  }

  /// Replaces the sets of [exerciseId] in a variant (a copy; 1..50 sets).
  bool setVariantSets(String variantId, String exerciseId, List<SetEntry> sets) {
    final v = variantById(variantId);
    if (v == null || sets.isEmpty || !exercises.any((e) => e.id == exerciseId)) return false;
    v.sets[exerciseId] = [for (final s in sets.take(maxSets)) s.copy()..doneAt = null];
    return true;
  }

  /// Removes an exercise and every variant's override of it. (A new exercise
  /// needs nothing: variants without an entry use the main sets.)
  void removeExercise(String exerciseId) {
    exercises.removeWhere((e) => e.id == exerciseId);
    for (final v in variants) {
      v.sets.remove(exerciseId);
    }
  }
}

const maxVariants = 8;

/// A version of a session (ADDENDUM W): the same exercises with different
/// sets / weights. [sets] maps an exercise id of the session to its sets.
class RoutineVariant {
  final String id;
  String name;
  Map<String, List<SetEntry>> sets;

  RoutineVariant({String? id, this.name = '', Map<String, List<SetEntry>>? sets})
    : id = id ?? const Uuid().v4(),
      sets = sets ?? {};

  /// Lenient: junk -> null.
  static RoutineVariant? tryJson(Object? j) {
    if (j is! Map) return null;
    final name = j['name'];
    if (name is! String || name.trim().isEmpty) return null;
    final raw = j['sets'];
    final sets = <String, List<SetEntry>>{};
    if (raw is Map) {
      for (final e in raw.entries) {
        final l = e.value is List ? SetEntry.listFrom(e.value as List) : <SetEntry>[];
        if (e.key is String && l.isNotEmpty) sets[e.key as String] = l.take(maxSets).toList();
      }
    }
    return RoutineVariant(id: _idOrNull(j['id']), name: name.trim(), sets: sets);
  }

  /// At most [maxVariants]; later duplicate names (case-insensitive) dropped.
  static List<RoutineVariant> listFrom(Object? raw) {
    final out = <RoutineVariant>[];
    if (raw is! List) return out;
    for (final r in raw) {
      final v = tryJson(r);
      if (v == null || out.length >= maxVariants) continue;
      if (out.any((o) => o.id == v.id || o.name.toLowerCase() == v.name.toLowerCase())) continue;
      out.add(v);
    }
    return out;
  }

  Map<String, dynamic> toJson({Set<String>? only}) => {
    'id': id,
    'name': name,
    'sets': {
      for (final e in sets.entries)
        if (only == null || only.contains(e.key)) e.key: [for (final s in e.value) s.toJson()],
    },
  };
}
