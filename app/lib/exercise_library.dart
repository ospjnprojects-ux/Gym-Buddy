/// Searching the exercise library (ADDENDUM O): ONE query over built-in presets
/// and the user's own definitions. Tokens match the exercise name, aliases, the
/// machine name and the muscle names / groups. Ranking: exact > prefix > token
/// (a match in the name beats an alias, then the machine, then a muscle); user
/// definitions beat a preset of the same score. Pure and clock-free;
/// [searchExerciseLibraryDb] loads the data first.
library;

import 'cardio.dart' show typeCardio;
import 'exercise_def.dart';
import 'machine.dart';
import 'muscles.dart';
import 'presets/library_presets.dart';
import 'presets/machine_presets.dart';
import 'workout_model.dart' show Exercise;

/// What to narrow a search by (all optional; categories combine with AND, the
/// values inside one set with OR).
class LibraryFilters {
  const LibraryFilters({
    this.kinds = const {},
    this.muscleGroups = const {},
    this.muscles = const {},
    this.type,
    this.locationId,
    this.includePresets = true,
    this.includeDefs = true,
  });

  /// Equipment kinds (an exercise without a machine counts as [MachineKind.none]).
  final Set<MachineKind> kinds;

  /// Muscle GROUP keys ('chest', 'legs' ...).
  final Set<String> muscleGroups;

  /// Single muscle keys.
  final Set<String> muscles;

  /// "strength" | "cardio" | null = both.
  final String? type;

  /// Restricts USER defs to machines at this location (plus defs without a
  /// machine) and decides which of the user's machines presets attach to.
  final String? locationId;
  final bool includePresets, includeDefs;

  bool get isEmpty =>
      kinds.isEmpty && muscleGroups.isEmpty && muscles.isEmpty && type == null && locationId == null;
}

/// One result: a user [def] or a built-in [preset].
class LibraryHit {
  const LibraryHit({
    required this.name,
    required this.type,
    required this.muscles,
    required this.kind,
    required this.score,
    this.def,
    this.preset,
    this.machine,
    this.machinePreset,
    this.aliases = const [],
    this.description = '',
  });

  final String name;
  final String type;
  final List<String> muscles;
  final List<String> aliases;
  final String description;
  final MachineKind kind;

  /// Higher = better (0 for an empty query).
  final int score;
  final ExerciseDef? def;
  final LibraryPreset? preset;

  /// The user's machine: the def's machine, or (for a preset) a machine at the
  /// filter location with the preset machine's name.
  final Machine? machine;

  /// The built-in machine a preset exercise normally uses.
  final MachinePreset? machinePreset;

  bool get isPreset => preset != null;
  bool get isCardio => type == typeCardio;

  /// Machine name to show ('' = none).
  String get machineName => machine?.name ?? machinePreset?.name ?? '';

  /// A fresh item for a session / workout (carries def_id for user defs).
  Exercise toExercise({Machine? machine}) => buildLibraryExercise(
    name: name,
    type: type,
    description: description,
    muscles: muscles,
    defId: def?.id,
    machine: machine ?? this.machine,
  );

  /// The definition to SAVE for this hit: the user def itself, or a new def
  /// created from the preset (not yet saved).
  ExerciseDef toDef({Machine? machine}) =>
      def ??
      ExerciseDef(
        name: name,
        type: type,
        machineId: (machine ?? this.machine)?.id,
        muscles: [...muscles],
        description: description,
        aliases: [...aliases],
      );
}

// ------------------------------------------------------------- text helpers

/// Lower-case, punctuation -> space, collapsed.
String normalizeText(String s) =>
    s.toLowerCase().replaceAll(RegExp(r"[^a-z0-9]+"), ' ').trim();

const _synonyms = <String, List<String>>{
  'pec': ['chest'],
  'pecs': ['chest'],
  'pectoral': ['chest'],
  'pectorals': ['chest'],
  'bicep': ['biceps'],
  'tricep': ['triceps'],
  'quad': ['quads'],
  'quadriceps': ['quads'],
  'hamstring': ['hamstrings'],
  'ham': ['hamstrings'],
  'glute': ['glutes'],
  'butt': ['glutes'],
  'bum': ['glutes'],
  'lat': ['lats'],
  'latissimus': ['lats'],
  'trap': ['traps'],
  'trapezius': ['traps'],
  'delt': ['delts'],
  'deltoid': ['delts'],
  'deltoids': ['delts'],
  'calf': ['calves'],
  'abdominals': ['abs'],
  'abdominal': ['abs'],
  'stomach': ['abs'],
  'belly': ['abs'],
  'thigh': ['quads', 'legs'],
  'thighs': ['quads', 'legs'],
  'leg': ['legs'],
  'arm': ['arms'],
  'run': ['running'],
  'jog': ['running'],
  'bike': ['cycling', 'bike'],
  'cycle': ['cycling'],
  'swim': ['swimming'],
  'lowerback': ['lower back'],
};

List<String> _alts(String t) {
  final out = <String>[t];
  if (t.length > 3 && t.endsWith('s') && !t.endsWith('ss')) out.add(t.substring(0, t.length - 1));
  final s = _synonyms[t];
  if (s != null) out.addAll(s);
  return out;
}

/// One searchable string with its importance.
class _Field {
  _Field(String raw, this.weight) : text = normalizeText(raw) {
    words = text.isEmpty ? const [] : text.split(' ');
    compact = text.replaceAll(' ', '');
  }
  final String text;
  final int weight;
  late final List<String> words;
  late final String compact;
}

const _wName = 4, _wAlias = 3, _wMachine = 2, _wMuscle = 1;

class _Entry {
  _Entry(this.fields);
  final List<_Field> fields;
}

/// Per token: 3 whole word, 2 word prefix, 1 inside a word (>= 3 chars), 0 none.
int _tokenTier(_Field f, List<String> alts) {
  var best = 0;
  for (final a in alts) {
    for (final w in f.words) {
      if (w == a) return 3;
      if (w.startsWith(a)) {
        if (best < 2) best = 2;
      } else if (best < 1 && a.length >= 3 && w.contains(a)) {
        best = 1;
      }
    }
  }
  return best;
}

/// 0 = no match; otherwise exact (3) > prefix (2) > token (1) in the high
/// digits, then the field weight.
int _scoreEntry(_Entry e, String query, String compactQuery, List<List<String>> tokens) {
  var best = 0;
  for (final f in e.fields) {
    if (f.text.isEmpty) continue;
    int tier;
    if (f.text == query || f.compact == compactQuery) {
      tier = 3;
    } else if (f.text.startsWith(query) || f.compact.startsWith(compactQuery)) {
      tier = 2;
    } else {
      var sum = 0;
      var ok = true;
      for (final alts in tokens) {
        final t = _tokenTier(f, alts);
        if (t == 0) {
          ok = false;
          break;
        }
        sum += t;
      }
      if (!ok) continue;
      tier = 1;
      final s = tier * 1000 + f.weight * 100 + sum;
      if (s > best) best = s;
      continue;
    }
    final s = tier * 1000 + f.weight * 100 + 9;
    if (s > best) best = s;
  }
  if (best > 0) return best;
  // Every token somewhere, in different fields ("chest dumbbell").
  var weightSum = 0;
  for (final alts in tokens) {
    var tokenBest = 0;
    for (final f in e.fields) {
      if (_tokenTier(f, alts) > 0 && f.weight > tokenBest) tokenBest = f.weight;
    }
    if (tokenBest == 0) return 0;
    weightSum += tokenBest;
  }
  return 300 + weightSum;
}

List<_Field> _muscleFields(List<String> keys) => [
  for (final k in keys) ...[
    _Field(muscleName(k), _wMuscle),
    _Field(k.replaceAll('_', ' '), _wMuscle),
  ],
  for (final g in groupsOf(keys)) _Field(muscleGroupName(g), _wMuscle),
];

// --------------------------------------------------------- preset indexing

class _PresetIndex {
  _PresetIndex(this.preset)
    : entry = _Entry([
        _Field(preset.name, _wName),
        for (final a in preset.aliases) _Field(a, _wAlias),
        if (preset.machine != null) _Field(preset.machine!.name, _wMachine),
        ..._muscleFields(preset.muscles),
      ]),
      groups = groupsOf(preset.muscles).toSet(),
      nameKey = normalizeText(preset.name);
  final LibraryPreset preset;
  final _Entry entry;
  final Set<String> groups;
  final String nameKey;
}

List<_PresetIndex>? _presetIndex;
List<_PresetIndex> get _presets => _presetIndex ??= [for (final p in libraryPresets) _PresetIndex(p)];

// ------------------------------------------------------------------ search

bool _passes(LibraryFilters f, String type, MachineKind kind, List<String> muscles, Set<String> groups) {
  if (f.type != null && f.type != type) return false;
  if (f.kinds.isNotEmpty && !f.kinds.contains(kind)) return false;
  if (f.muscleGroups.isNotEmpty && !groups.any(f.muscleGroups.contains)) return false;
  if (f.muscles.isNotEmpty && !muscles.any(f.muscles.contains)) return false;
  return true;
}

int _tieBreak(LibraryHit a, LibraryHit b) {
  final c = b.score.compareTo(a.score);
  if (c != 0) return c;
  if (a.isPreset != b.isPreset) return a.isPreset ? 1 : -1; // user defs first
  final l = a.name.length.compareTo(b.name.length);
  if (l != 0) return l;
  return a.name.toLowerCase().compareTo(b.name.toLowerCase());
}

/// Searches presets and [defs] for [query] (empty = everything that passes the
/// filters). [machines] resolves each def's machine (and the machine kind /
/// name used for matching). At most [limit] hits (0 = all), best first.
List<LibraryHit> searchExerciseLibrary(
  String query, {
  LibraryFilters filters = const LibraryFilters(),
  List<ExerciseDef> defs = const [],
  List<Machine> machines = const [],
  int limit = 100,
}) {
  final q = normalizeText(query);
  final cq = q.replaceAll(' ', '');
  final tokens = [for (final t in q.isEmpty ? <String>[] : q.split(' ')) _alts(t)];
  final byId = {for (final m in machines) m.id: m};
  final hits = <LibraryHit>[];
  final userNames = <String>{};

  if (filters.includeDefs) {
    final atLoc = filters.locationId == null
        ? null
        : {
            for (final m in machines)
              if (m.locationId == filters.locationId) m.id,
          };
    for (final d in defs) {
      if (d.deleted) continue;
      userNames.add(normalizeText(d.name));
      final m = d.machineId == null ? null : byId[d.machineId];
      if (atLoc != null && d.machineId != null && !atLoc.contains(d.machineId)) continue;
      final kind = m?.kind ?? MachineKind.none;
      if (!_passes(filters, d.type, kind, d.muscles, groupsOf(d.muscles).toSet())) continue;
      var score = 0;
      if (q.isNotEmpty) {
        final e = _Entry([
          _Field(d.name, _wName),
          for (final a in d.aliases) _Field(a, _wAlias),
          if (m != null) _Field(m.name, _wMachine),
          ..._muscleFields(d.muscles),
        ]);
        score = _scoreEntry(e, q, cq, tokens);
        if (score == 0) continue;
      }
      hits.add(LibraryHit(
        name: d.name,
        type: d.type,
        muscles: d.muscles,
        aliases: d.aliases,
        description: d.description,
        kind: kind,
        score: score,
        def: d,
        machine: m,
      ));
    }
  }

  if (filters.includePresets) {
    // Machines presets attach to: the filter location's, else all.
    final pool = [
      for (final m in machines)
        if (!m.deleted && (filters.locationId == null || m.locationId == filters.locationId)) m,
    ];
    for (final ix in _presets) {
      if (userNames.contains(ix.nameKey)) continue; // the user's own version wins
      final p = ix.preset;
      if (!_passes(filters, p.type, p.machineKind, p.muscles, ix.groups)) continue;
      var score = 0;
      if (q.isNotEmpty) {
        score = _scoreEntry(ix.entry, q, cq, tokens);
        if (score == 0) continue;
      }
      Machine? mine;
      final mp = p.machine;
      if (mp != null) {
        final key = normalizeText(mp.name);
        for (final m in pool) {
          if (normalizeText(m.name) == key) {
            mine = m;
            break;
          }
        }
      }
      hits.add(LibraryHit(
        name: p.name,
        type: p.type,
        muscles: p.muscles,
        aliases: p.aliases,
        description: p.description,
        kind: p.machineKind,
        score: score,
        preset: p,
        machine: mine,
        machinePreset: mp,
      ));
    }
  }

  if (q.isEmpty) {
    hits.sort((a, b) {
      if (a.isPreset != b.isPreset) return a.isPreset ? 1 : -1;
      return a.name.toLowerCase().compareTo(b.name.toLowerCase());
    });
  } else {
    hits.sort(_tieBreak);
  }
  return limit > 0 && hits.length > limit ? hits.sublist(0, limit) : hits;
}

/// Loads the user's defs and machines, then searches.
Future<List<LibraryHit>> searchExerciseLibraryDb(
  String query, {
  LibraryFilters filters = const LibraryFilters(),
  int limit = 100,
}) async => searchExerciseLibrary(
  query,
  filters: filters,
  defs: await ExerciseDefDb.instance.all(),
  machines: await MachineDb.instance.all(),
  limit: limit,
);

// --------------------------------------------------------- machine search

/// A machine result: the user's [machine] or a built-in [preset].
class MachineHit {
  const MachineHit({required this.name, required this.kind, required this.score, this.machine, this.preset});
  final String name;
  final MachineKind kind;
  final int score;
  final Machine? machine;
  final MachinePreset? preset;
  bool get isPreset => preset != null;
}

/// Searches the user's [machines] and the built-in machine presets (a preset
/// the user already has under the same name is left out). Same ranking.
List<MachineHit> searchMachines(
  String query, {
  List<Machine> machines = const [],
  MachineKind? kind,
  String? muscleGroup,
  bool includePresets = true,
  int limit = 100,
}) {
  final q = normalizeText(query);
  final cq = q.replaceAll(' ', '');
  final tokens = [for (final t in q.isEmpty ? <String>[] : q.split(' ')) _alts(t)];
  final out = <MachineHit>[];
  final have = <String>{};
  bool ok(MachineKind k, List<String> muscles) =>
      (kind == null || k == kind) && (muscleGroup == null || groupsOf(muscles).contains(muscleGroup));
  for (final m in machines) {
    if (m.deleted) continue;
    have.add(normalizeText(m.name));
    if (!ok(m.kind, m.muscles)) continue;
    var s = 0;
    if (q.isNotEmpty) {
      s = _scoreEntry(
        _Entry([_Field(m.name, _wName), _Field(m.kind.label, _wAlias), _Field(m.description, _wMuscle), ..._muscleFields(m.muscles)]),
        q,
        cq,
        tokens,
      );
      if (s == 0) continue;
    }
    out.add(MachineHit(name: m.name, kind: m.kind, score: s, machine: m));
  }
  if (includePresets) {
    for (final p in machinePresets) {
      if (have.contains(normalizeText(p.name)) || !ok(p.kind, p.muscles)) continue;
      var s = 0;
      if (q.isNotEmpty) {
        s = _scoreEntry(
          _Entry([_Field(p.name, _wName), _Field(p.kind.label, _wAlias), ..._muscleFields(p.muscles)]),
          q,
          cq,
          tokens,
        );
        if (s == 0) continue;
      }
      out.add(MachineHit(name: p.name, kind: p.kind, score: s, preset: p));
    }
  }
  out.sort((a, b) {
    final c = b.score.compareTo(a.score);
    if (c != 0) return c;
    if (a.isPreset != b.isPreset) return a.isPreset ? 1 : -1;
    return a.name.toLowerCase().compareTo(b.name.toLowerCase());
  });
  return limit > 0 && out.length > limit ? out.sublist(0, limit) : out;
}
