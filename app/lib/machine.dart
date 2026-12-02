/// Machines / equipment (ADDENDUM O): one entry per location; the same machine
/// at two locations is two entries ([Machine.copyTo]). Wire key "machines".
/// Weights are always kg. Unknown wire keys are preserved in [Machine.extra].
library;

import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:uuid/uuid.dart';

import 'db.dart';
import 'muscles.dart';
import 'set_bars.dart' show WeightRules;
import 'workout_model.dart' show cleanIcon, unknownKeys;

enum MachineKind { cardio, bodyMachine, freeWeights, none }

extension MachineKindX on MachineKind {
  /// Wire value: cardio | body_machine | free_weights | none.
  String get wire => switch (this) {
    MachineKind.cardio => 'cardio',
    MachineKind.bodyMachine => 'body_machine',
    MachineKind.freeWeights => 'free_weights',
    MachineKind.none => 'none',
  };

  String get label => switch (this) {
    MachineKind.cardio => 'Cardio',
    MachineKind.bodyMachine => 'Body machine',
    MachineKind.freeWeights => 'Free weights',
    MachineKind.none => 'No equipment',
  };
}

/// Lenient: an unknown / missing wire value is [MachineKind.none].
MachineKind machineKindFrom(Object? v) => MachineKind.values.firstWhere(
  (k) => k.wire == v,
  orElse: () => MachineKind.none,
);

enum WeightType { stack, plateLoaded, free }

extension WeightTypeX on WeightType {
  /// Wire value: stack | plate_loaded | free.
  String get wire => switch (this) {
    WeightType.stack => 'stack',
    WeightType.plateLoaded => 'plate_loaded',
    WeightType.free => 'free',
  };

  String get label => switch (this) {
    WeightType.stack => 'Weight stack',
    WeightType.plateLoaded => 'Plate loaded',
    WeightType.free => 'Free weight',
  };
}

WeightType weightTypeFrom(Object? v, [WeightType fallback = WeightType.stack]) =>
    WeightType.values.firstWhere((t) => t.wire == v, orElse: () => fallback);

/// Defaults when nothing is known.
const defaultStepKg = 2.5;
const maxStepKg = 500.0;
const maxWeightKg = 5000.0;
const maxCustomWeights = 200;

double? _num(Object? v) => v is num && v.isFinite ? v.toDouble() : null;

/// A finite step > 0 (clamped to [maxStepKg]) or [fallback].
double cleanStep(Object? v, [double fallback = defaultStepKg]) {
  final n = _num(v);
  if (n == null || n <= 0) return fallback;
  return n > maxStepKg ? maxStepKg : n;
}

/// Sorted, de-duplicated finite positive weights (<= 200); null when empty.
List<double>? cleanCustomList(Object? v) {
  if (v is! List) return null;
  final out = <double>{};
  for (final e in v) {
    final n = _num(e);
    if (n != null && n > 0 && n <= maxWeightKg) out.add(n);
    if (out.length >= maxCustomWeights) break;
  }
  return out.isEmpty ? null : (out.toList()..sort());
}

/// The weight settings of a machine ("weight" on the wire).
class MachineWeight {
  MachineWeight({
    this.stepKg = defaultStepKg,
    this.minKg,
    this.maxKg,
    this.type = WeightType.stack,
    this.customKg,
  });

  double stepKg;
  double? minKg, maxKg;
  WeightType type;

  /// Explicit selectable weights (kg) for uneven stacks; null = use [stepKg].
  List<double>? customKg;

  /// Lenient: bad numbers fall back; max below min is dropped.
  factory MachineWeight.fromJson(Object? j, {WeightType fallbackType = WeightType.stack}) {
    final m = j is Map ? j : const {};
    var lo = _num(m['min_kg']), hi = _num(m['max_kg']);
    if (lo != null && (lo < 0 || lo > maxWeightKg)) lo = null;
    if (hi != null && (hi <= 0 || hi > maxWeightKg)) hi = null;
    if (lo != null && hi != null && hi < lo) hi = null;
    return MachineWeight(
      stepKg: cleanStep(m['step_kg']),
      minKg: lo,
      maxKg: hi,
      type: weightTypeFrom(m['type'], fallbackType),
      customKg: cleanCustomList(m['custom_kg']),
    );
  }

  Map<String, dynamic> toJson() => {
    'step_kg': stepKg,
    'min_kg': minKg,
    'max_kg': maxKg,
    'type': type.wire,
    'custom_kg': customKg,
  };

  /// What the set bars step with.
  WeightRules get rules =>
      WeightRules(stepKg: stepKg, minKg: minKg, maxKg: maxKg, customKg: customKg);

  MachineWeight copy() => MachineWeight(
    stepKg: stepKg,
    minKg: minKg,
    maxKg: maxKg,
    type: type,
    customKg: customKg == null ? null : [...customKg!],
  );
}

/// Speed / incline steps of a cardio machine ("cardio" on the wire).
class CardioSteps {
  CardioSteps({this.speedStep = 0.1, this.inclineStep = 0.5});
  double speedStep, inclineStep;

  static CardioSteps? tryJson(Object? j) {
    if (j is! Map) return null;
    return CardioSteps(
      speedStep: cleanStep(j['speed_step'], 0.1),
      inclineStep: cleanStep(j['incline_step'], 0.5),
    );
  }

  Map<String, dynamic> toJson() => {'speed_step': speedStep, 'incline_step': inclineStep};
}

const _machineKeys = {
  'id', 'name', 'kind', 'location_id', 'description', 'muscles', 'icon', 'weight', //
  'cardio', 'settings_note', 'updated_at', 'deleted',
};

List<T> _decodeList<T>(Object? v) {
  try {
    final d = v is String ? jsonDecode(v) : v;
    return d is List ? d.whereType<T>().toList() : <T>[];
  } on FormatException {
    return <T>[];
  }
}

Object? _decode(Object? v) {
  if (v is! String) return v;
  try {
    return v.isEmpty ? null : jsonDecode(v);
  } on FormatException {
    return null;
  }
}

class Machine {
  Machine({
    String? id,
    this.name = '',
    this.kind = MachineKind.bodyMachine,
    this.locationId,
    this.description = '',
    List<String>? muscles,
    this.icon = '',
    MachineWeight? weight,
    this.cardio,
    this.settingsNote = '',
    String? updatedAt,
    this.deleted = false,
    this.dirty = true,
    Map<String, dynamic>? extra,
  }) : id = id ?? const Uuid().v4(),
       muscles = muscles ?? [],
       weight = weight ?? MachineWeight(type: defaultWeightType(kind)),
       updatedAt = updatedAt ?? nowUtc(),
       extra = extra ?? {};

  final String id;
  String name;
  MachineKind kind;

  /// The Gym / Home row this machine lives at (null = unplaced).
  String? locationId;
  String description;
  List<String> muscles;

  /// Icon key (see presets/icon_keys.dart); '' = default for the kind.
  String icon;
  MachineWeight weight;

  /// Only for cardio machines.
  CardioSteps? cardio;

  /// Seat height, pin position, handle ...
  String settingsNote;
  String updatedAt;
  bool deleted;
  bool dirty;
  Map<String, dynamic> extra;

  /// Weight type a new machine of [k] starts with.
  static WeightType defaultWeightType(MachineKind k) =>
      k == MachineKind.freeWeights ? WeightType.free : WeightType.stack;

  /// Set-bar rules of this machine.
  WeightRules get rules => weight.rules;

  String get title => name.trim().isEmpty ? kind.label : name.trim();

  /// Lenient reader (server JSON or a DB row decoded by [fromRow]).
  factory Machine.fromJson(Map<String, dynamic> j, {bool dirty = false}) {
    final kind = machineKindFrom(j['kind']);
    final icon = cleanIcon(j['icon']);
    final loc = j['location_id'];
    return Machine(
      id: j['id'] as String,
      name: j['name'] is String ? j['name'] as String : '',
      kind: kind,
      locationId: loc is String && loc.isNotEmpty ? loc : null,
      description: j['description'] is String ? j['description'] as String : '',
      muscles: cleanMuscles(j['muscles']),
      icon: icon ?? '',
      weight: MachineWeight.fromJson(j['weight'], fallbackType: defaultWeightType(kind)),
      cardio: kind == MachineKind.cardio
          ? (CardioSteps.tryJson(j['cardio']) ?? CardioSteps())
          : CardioSteps.tryJson(j['cardio']),
      settingsNote: j['settings_note'] is String ? j['settings_note'] as String : '',
      updatedAt: j['updated_at'] as String? ?? nowUtc(),
      deleted: j['deleted'] == true || j['deleted'] == 1,
      dirty: dirty,
      extra: unknownKeys(j, _machineKeys),
    );
  }

  factory Machine.fromRow(Map<String, Object?> r) {
    final m = Map<String, dynamic>.from(r)
      ..remove('user_id')
      ..remove('dirty');
    m['muscles'] = _decodeList<Object?>(r['muscles']);
    m['weight'] = _decode(r['weight']);
    m['cardio'] = _decode(r['cardio']);
    final x = _decode(m.remove('extra'));
    if (x is Map) {
      for (final k in x.keys) {
        if (k is String && !_machineKeys.contains(k)) m[k] = x[k];
      }
    }
    return Machine.fromJson(m, dirty: r['dirty'] == 1);
  }

  Map<String, dynamic> toJson() => {
    ...extra,
    'id': id,
    'name': name,
    'kind': kind.wire,
    'location_id': locationId,
    'description': description,
    'muscles': muscles,
    'icon': icon,
    'weight': weight.toJson(),
    'cardio': cardio?.toJson(),
    'settings_note': settingsNote,
    'updated_at': updatedAt,
    'deleted': deleted,
  };

  Map<String, Object?> toRow() => {
    'id': id,
    'name': name,
    'kind': kind.wire,
    'location_id': locationId,
    'description': description,
    'muscles': jsonEncode(muscles),
    'icon': icon,
    'weight': jsonEncode(weight.toJson()),
    'cardio': cardio == null ? null : jsonEncode(cardio!.toJson()),
    'settings_note': settingsNote,
    'extra': jsonEncode(extra),
    'updated_at': updatedAt,
    'deleted': deleted ? 1 : 0,
    'dirty': dirty ? 1 : 0,
  };

  void touch() {
    updatedAt = nowUtc();
    dirty = true;
  }

  /// The same machine at another location ("Copy to another location"):
  /// new id, same settings, marked dirty.
  Machine copyTo(String? newLocationId) => Machine(
    name: name,
    kind: kind,
    locationId: newLocationId,
    description: description,
    muscles: [...muscles],
    icon: icon,
    weight: weight.copy(),
    cardio: cardio == null ? null : CardioSteps(speedStep: cardio!.speedStep, inclineStep: cardio!.inclineStep),
    settingsNote: settingsNote,
    extra: {...extra},
  );
}

/// Normalised key for name comparisons.
String nameKey(String s) => s.trim().toLowerCase().replaceAll(RegExp(r'\s+'), ' ');

/// Machines of the signed-in user (table "machines").
class MachineDb with UserTable {
  MachineDb._();
  static final MachineDb instance = MachineDb._();

  @override
  String get table => 'machines';

  /// Bumped on every write, so open lists can refresh.
  final changes = ValueNotifier<int>(0);

  Future<List<Machine>> _query(String where, [List<Object?> args = const []]) async =>
      (await rows(where: where, args: args, orderBy: 'name COLLATE NOCASE')).map(Machine.fromRow).toList();

  /// Every live machine of every location.
  Future<List<Machine>> all() => _query('deleted = 0');

  /// Live machines at [locationId] (null = the unplaced ones).
  Future<List<Machine>> atLocation(String? locationId, {MachineKind? kind}) => _query(
    [
      'deleted = 0',
      locationId == null ? 'location_id IS NULL' : 'location_id = ?',
      if (kind != null) 'kind = ?',
    ].join(' AND '),
    [?locationId, ?kind?.wire],
  );

  Future<List<Machine>> ofKind(MachineKind kind) => _query('deleted = 0 AND kind = ?', [kind.wire]);

  Future<Machine?> byId(String id) async {
    final l = await _query('id = ?', [id]);
    return l.isEmpty ? null : l.first;
  }

  /// A live machine at [locationId] with the same name (ignoring case/space).
  Future<Machine?> findByName(String? locationId, String name) async {
    final key = nameKey(name);
    for (final m in await atLocation(locationId)) {
      if (nameKey(m.name) == key) return m;
    }
    return null;
  }

  Future<void> save(Machine m) async {
    m.touch();
    await put(m.toRow());
    changes.value++;
  }

  Future<void> softDelete(Machine m) async {
    m.deleted = true;
    await save(m);
  }

  /// Saves a copy of [m] at [locationId] and returns it.
  Future<Machine> copyToLocation(Machine m, String? locationId) async {
    final c = m.copyTo(locationId);
    await save(c);
    return c;
  }

  Future<List<Machine>> dirty() => _query('dirty = 1');

  Future<void> markClean(List<Machine> sent) => markCleanRows(sent.map((m) => m.toRow()));

  Future<int> applyRemote(List<Machine> remote) async {
    final n = await applyRemoteRows(remote.map((m) => m.toRow()));
    if (n > 0) changes.value++;
    return n;
  }
}
