/// The exercise LIBRARY (ADDENDUM O): user-created definitions. Built-in
/// presets live in code (presets/library_presets.dart) and are never stored;
/// a def can be created from a preset. Wire key "exercise_defs".
library;

import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:uuid/uuid.dart';

import 'cardio.dart';
import 'db.dart';
import 'machine.dart';
import 'muscles.dart';
import 'workout_model.dart' show Exercise, unknownKeys;

const maxAliases = 20;

/// "strength" | "cardio" (anything else reads as strength).
String cleanDefType(Object? v) => v == typeCardio ? typeCardio : typeStrength;

/// Trimmed, non-empty, case-insensitively unique aliases (<= 20, <= 60 chars).
List<String> cleanAliases(Object? v) {
  if (v is! List) return [];
  final out = <String>[];
  final seen = <String>{};
  for (final e in v) {
    if (e is! String) continue;
    var t = e.trim();
    if (t.isEmpty) continue;
    if (t.length > 60) t = t.substring(0, 60);
    if (seen.add(t.toLowerCase())) out.add(t);
    if (out.length >= maxAliases) break;
  }
  return out;
}

const _defKeys = {
  'id', 'name', 'type', 'machine_id', 'muscles', 'description', 'aliases', //
  'updated_at', 'deleted',
};

class ExerciseDef {
  ExerciseDef({
    String? id,
    this.name = '',
    this.type = typeStrength,
    this.machineId,
    List<String>? muscles,
    this.description = '',
    List<String>? aliases,
    String? updatedAt,
    this.deleted = false,
    this.dirty = true,
    Map<String, dynamic>? extra,
  }) : id = id ?? const Uuid().v4(),
       muscles = muscles ?? [],
       aliases = cleanAliases(aliases ?? const []),
       updatedAt = updatedAt ?? nowUtc(),
       extra = extra ?? {};

  final String id;
  String name;

  /// "strength" | "cardio".
  String type;
  String? machineId;
  List<String> muscles;
  String description;
  List<String> aliases;
  String updatedAt;
  bool deleted;
  bool dirty;
  Map<String, dynamic> extra;

  bool get isCardio => type == typeCardio;

  factory ExerciseDef.fromJson(Map<String, dynamic> j, {bool dirty = false}) {
    final mid = j['machine_id'];
    return ExerciseDef(
      id: j['id'] as String,
      name: j['name'] is String ? j['name'] as String : '',
      type: cleanDefType(j['type']),
      machineId: mid is String && mid.isNotEmpty ? mid : null,
      muscles: cleanMuscles(j['muscles']),
      description: j['description'] is String ? j['description'] as String : '',
      aliases: cleanAliases(j['aliases']),
      updatedAt: j['updated_at'] as String? ?? nowUtc(),
      deleted: j['deleted'] == true || j['deleted'] == 1,
      dirty: dirty,
      extra: unknownKeys(j, _defKeys),
    );
  }

  factory ExerciseDef.fromRow(Map<String, Object?> r) {
    final m = Map<String, dynamic>.from(r)
      ..remove('user_id')
      ..remove('dirty');
    for (final k in ['muscles', 'aliases']) {
      try {
        m[k] = r[k] is String ? jsonDecode(r[k] as String) : <Object?>[];
      } on FormatException {
        m[k] = <Object?>[];
      }
    }
    try {
      final x = m.remove('extra');
      final e = x is String && x.isNotEmpty ? jsonDecode(x) : null;
      if (e is Map) {
        for (final k in e.keys) {
          if (k is String && !_defKeys.contains(k)) m[k] = e[k];
        }
      }
    } on FormatException {
      // corrupt extra: ignore
    }
    return ExerciseDef.fromJson(m, dirty: r['dirty'] == 1);
  }

  Map<String, dynamic> toJson() => {
    ...extra,
    'id': id,
    'name': name,
    'type': type,
    'machine_id': machineId,
    'muscles': muscles,
    'description': description,
    'aliases': aliases,
    'updated_at': updatedAt,
    'deleted': deleted,
  };

  Map<String, Object?> toRow() => {
    'id': id,
    'name': name,
    'type': type,
    'machine_id': machineId,
    'muscles': jsonEncode(muscles),
    'description': description,
    'aliases': jsonEncode(aliases),
    'extra': jsonEncode(extra),
    'updated_at': updatedAt,
    'deleted': deleted ? 1 : 0,
    'dirty': dirty ? 1 : 0,
  };

  void touch() {
    updatedAt = nowUtc();
    dirty = true;
  }

  /// A fresh workout item from this definition: id links, muscles, the
  /// machine's name as the legacy equipment text, 3 default sets.
  Exercise toExercise({Machine? machine}) => buildLibraryExercise(
    name: name,
    type: type,
    description: description,
    muscles: muscles,
    defId: id,
    machine: machine,
  );
}

/// Shared by user defs and presets ([ExerciseDef.toExercise], [LibraryHit.toExercise]).
Exercise buildLibraryExercise({
  required String name,
  required String type,
  String description = '',
  List<String> muscles = const [],
  String? defId,
  Machine? machine,
}) {
  if (type == typeCardio) {
    final activity = cardioActivities.firstWhere(
      (a) => a.toLowerCase() == name.trim().toLowerCase(),
      orElse: () => 'Other',
    );
    return Exercise(
      name: name,
      type: typeCardio,
      category: 'cardio',
      description: description,
      defId: defId,
      machineId: machine?.id,
      muscles: [...muscles],
      equipment: machine?.name ?? '',
      cardio: Cardio(activity: activity),
    );
  }
  return Exercise(
    name: name,
    category: machine?.kind == MachineKind.none ? 'bodyweight' : 'weight_training',
    description: description,
    defId: defId,
    machineId: machine?.id,
    muscles: [...muscles],
    equipment: machine?.name ?? '',
  );
}

class ExerciseDefDb with UserTable {
  ExerciseDefDb._();
  static final ExerciseDefDb instance = ExerciseDefDb._();

  @override
  String get table => 'exercise_defs';

  final changes = ValueNotifier<int>(0);

  Future<List<ExerciseDef>> _query(String where, [List<Object?> args = const []]) async =>
      (await rows(where: where, args: args, orderBy: 'name COLLATE NOCASE')).map(ExerciseDef.fromRow).toList();

  Future<List<ExerciseDef>> all() => _query('deleted = 0');

  Future<ExerciseDef?> byId(String id) async {
    final l = await _query('id = ?', [id]);
    return l.isEmpty ? null : l.first;
  }

  /// Live defs that use [machineId].
  Future<List<ExerciseDef>> forMachine(String machineId) =>
      _query('deleted = 0 AND machine_id = ?', [machineId]);

  /// Live defs available at [locationId]: those whose machine lives there plus
  /// the ones without any machine (bodyweight, free choice).
  Future<List<ExerciseDef>> atLocation(String? locationId) async {
    final ids = {for (final m in await MachineDb.instance.atLocation(locationId)) m.id};
    return [
      for (final d in await all())
        if (d.machineId == null || ids.contains(d.machineId)) d,
    ];
  }

  /// A live def with the same name (ignoring case/space), if any.
  Future<ExerciseDef?> findByName(String name) async {
    final key = nameKey(name);
    for (final d in await all()) {
      if (nameKey(d.name) == key) return d;
    }
    return null;
  }

  Future<void> save(ExerciseDef d) async {
    d.touch();
    await put(d.toRow());
    changes.value++;
  }

  Future<void> softDelete(ExerciseDef d) async {
    d.deleted = true;
    await save(d);
  }

  Future<List<ExerciseDef>> dirty() => _query('dirty = 1');

  Future<void> markClean(List<ExerciseDef> sent) => markCleanRows(sent.map((d) => d.toRow()));

  Future<int> applyRemote(List<ExerciseDef> remote) async {
    final n = await applyRemoteRows(remote.map((d) => d.toRow()));
    if (n > 0) changes.value++;
    return n;
  }
}
