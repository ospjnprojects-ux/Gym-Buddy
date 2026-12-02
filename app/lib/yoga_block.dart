/// Yoga model (ADDENDUM P, 0.8.1). A YogaBlock is an ordered list of POSES
/// (asanas), each with its own HOLD time, repeated for some SETS, with a
/// TRANSITION gap between poses. A pose plays the role of a rep, the hold
/// time the role of the weight, a set is one round through all poses.
///
/// Lives at the top level of a yoga session / workout (kind "yoga") or as
/// one exercise item {"type":"yoga","yoga":YogaBlock} in a gym session.
///
/// The 0.7.0 shapes (pose with sets, flow with rounds, legacy "timed") are
/// migrated on read by [YogaBlock.fromJson] / [yogaFromExerciseJson] and
/// rewritten in the new shape on the next save. Pure Dart, no Flutter.
library;

const kindGym = 'gym', kindYoga = 'yoga';
const defaultTransitionS = 5;
const defaultHoldS = 30;
const maxYogaPoses = 100, maxYogaSets = 99;
const maxHoldS = 24 * 3600, maxTransitionS = 600;
const yogaLangKeys = ['sa', 'te', 'en'];

/// "gym" (default) or "yoga"; anything else reads as gym.
String cleanKind(Object? v) => v == kindYoga ? kindYoga : kindGym;

int _int(Object? v, int fallback, int lo, int hi) =>
    v is num && v.isFinite ? v.round().clamp(lo, hi) : fallback;

/// The three-script names map: always {sa, te, en}, trimmed strings.
Map<String, String> cleanNames(Object? raw) {
  final m = raw is Map ? raw : const {};
  return {
    for (final k in yogaLangKeys) k: m[k] is String ? (m[k] as String).trim() : '',
  };
}

const _poseKeys = {'key', 'names', 'hold_s', 'description'};
const _blockKeys = {'poses', 'sets', 'transition_s', 'results'};

class YogaPose {
  YogaPose({
    this.key,
    Map<String, String>? names,
    int holdS = defaultHoldS,
    this.description = '',
    Map<String, dynamic>? extra,
  }) : names = cleanNames(names),
       holdS = holdS.clamp(1, maxHoldS),
       extra = extra ?? {};

  /// A custom pose (no dictionary key) named only in [lang] (default en).
  factory YogaPose.custom(String name, {String lang = 'en', int holdS = defaultHoldS}) =>
      YogaPose(names: {lang: name}, holdS: holdS);

  /// Dictionary key (lib/presets/yoga_poses.dart), null for custom poses.
  String? key;

  /// {sa, te, en}; at least one non-empty (custom poses may fill only the
  /// user's language).
  Map<String, String> names;
  int holdS;
  String description;

  /// Unknown wire keys, preserved.
  Map<String, dynamic> extra;

  bool get isCustom => key == null;
  bool get hasName => names.values.any((n) => n.isNotEmpty);

  static YogaPose? tryJson(Object? j) {
    if (j is! Map) return null;
    final k = j['key'];
    return YogaPose(
      key: k is String && k.trim().isNotEmpty ? k.trim() : null,
      names: cleanNames(j['names']),
      holdS: _int(j['hold_s'], defaultHoldS, 1, maxHoldS),
      description: j['description'] is String ? j['description'] as String : '',
      extra: {
        for (final e in j.entries)
          if (e.key is String && !_poseKeys.contains(e.key)) e.key as String: e.value,
      },
    );
  }

  Map<String, dynamic> toJson() => {
    ...extra,
    'key': key,
    'names': {for (final k in yogaLangKeys) k: names[k] ?? ''},
    'hold_s': holdS,
    'description': description,
  };

  YogaPose copy() =>
      YogaPose(key: key, names: names, holdS: holdS, description: description, extra: {...extra});

  @override
  bool operator ==(Object other) =>
      other is YogaPose &&
      other.key == key &&
      other.holdS == holdS &&
      other.description == description &&
      other.names.toString() == names.toString();

  @override
  int get hashCode => Object.hash(key, holdS, description, names.toString());
}

class YogaBlock {
  YogaBlock({
    List<YogaPose>? poses,
    int sets = 1,
    int transitionS = defaultTransitionS,
    this.results,
    Map<String, dynamic>? extra,
  }) : poses = poses ?? [],
       sets = sets.clamp(1, maxYogaSets),
       transitionS = transitionS.clamp(0, maxTransitionS),
       extra = extra ?? {} {
    _normalizeResults();
  }

  List<YogaPose> poses;
  int sets;
  int transitionS;

  /// results[setIndex][poseIndex] = ACTUAL seconds held (null = not done);
  /// null while nothing was recorded.
  List<List<int?>>? results;

  /// Unknown wire keys, preserved.
  Map<String, dynamic> extra;

  bool get isEmpty => poses.isEmpty;

  /// A session / block counts its poses (item count caption "poses").
  int get poseCount => poses.length;

  /// Lenient. Reads the new shape, and the 0.7.0 shapes ([_legacy]):
  /// {kind:pose,sets:[{target_s,actual_s}],sides}, {kind:flow,rounds,
  /// rounds_done,poses:[{name,target_s,actual_s}]} and a bare {sets:[...]}
  /// ("timed"). [name] names the single pose of a legacy pose. [legacyTimed]
  /// is the old exercise "timed" object, used when [j] is not a map.
  factory YogaBlock.fromJson(Object? j, {Object? legacyTimed, String name = ''}) {
    if (j is Map) {
      if (_isLegacy(j)) return _legacy(j, name);
      final raw = j['poses'];
      final poses = raw is List
          ? raw.map(YogaPose.tryJson).nonNulls.take(maxYogaPoses).toList()
          : <YogaPose>[];
      final rr = j['results'];
      return YogaBlock(
        poses: poses,
        sets: _int(j['sets'], 1, 1, maxYogaSets),
        transitionS: _int(j['transition_s'], defaultTransitionS, 0, maxTransitionS),
        results: rr is List ? _cleanResults(rr) : null,
        extra: {
          for (final e in j.entries)
            if (e.key is String && !_blockKeys.contains(e.key)) e.key as String: e.value,
        },
      );
    }
    if (legacyTimed is Map) return _legacy(legacyTimed, name);
    return YogaBlock();
  }

  static bool _isLegacy(Map j) =>
      j['kind'] == 'pose' || j['kind'] == 'flow' || j['sets'] is List || j['rounds'] != null;

  static YogaBlock _legacy(Map j, String name) {
    if (j['kind'] == 'flow' || (j['rounds'] != null && j['poses'] is List)) {
      final raw = j['poses'];
      final src = raw is List ? raw.whereType<Map>().take(maxYogaPoses).toList() : <Map>[];
      final rounds = _int(j['rounds'], 1, 1, maxYogaSets);
      final poses = [
        for (final p in src)
          YogaPose(
            names: {'en': p['name'] is String ? p['name'] as String : ''},
            holdS: _int(p['target_s'], defaultHoldS, 1, maxHoldS),
          ),
      ];
      final actual = [
        for (final p in src) p['actual_s'] is num && p['actual_s'] >= 0 ? (p['actual_s'] as num).round() : null,
      ];
      List<List<int?>>? results;
      if (actual.any((a) => a != null)) {
        // actual_s is the latest round's time: earlier finished rounds get it
        // too (at least the first round holds it).
        final done = _int(j['rounds_done'], 1, 1, rounds);
        results = [
          for (var s = 0; s < rounds; s++) s < done ? [...actual] : List<int?>.filled(poses.length, null),
        ];
      }
      return YogaBlock(poses: poses, sets: rounds, results: results);
    }
    final raw = j['sets'];
    final sets = raw is List ? raw.whereType<Map>().take(maxYogaSets).toList() : <Map>[];
    if (sets.isEmpty) {
      return YogaBlock(poses: [YogaPose(names: {'en': name}, holdS: 60)]);
    }
    final hold = sets.first['target_s'] is num ? _int(sets.first['target_s'], 60, 1, maxHoldS) : 60;
    final actual = [
      for (final s in sets) s['actual_s'] is num && s['actual_s'] >= 0 ? (s['actual_s'] as num).round() : null,
    ];
    return YogaBlock(
      poses: [YogaPose(names: {'en': name}, holdS: hold)],
      sets: sets.length,
      results: actual.any((a) => a != null)
          ? [
              for (final a in actual) [a],
            ]
          : null,
    );
  }

  static List<List<int?>> _cleanResults(List raw) => [
    for (final row in raw.take(maxYogaSets))
      if (row is List)
        [
          for (final v in row.take(maxYogaPoses)) v is num && v.isFinite && v >= 0 ? v.round() : null,
        ]
      else
        <int?>[],
  ];

  /// Results shape: exactly [sets] rows of [poses] cells (null-padded).
  void _normalizeResults() {
    final r = results;
    if (r == null) return;
    final n = poses.length;
    results = [
      for (var s = 0; s < sets; s++)
        [
          for (var p = 0; p < n; p++) s < r.length && p < r[s].length ? r[s][p] : null,
        ],
    ];
  }

  /// Call after changing [poses] / [sets] outside the helpers.
  void normalize() {
    sets = sets.clamp(1, maxYogaSets);
    transitionS = transitionS.clamp(0, maxTransitionS);
    _normalizeResults();
  }

  Map<String, dynamic> toJson() => {
    ...extra,
    'poses': [for (final p in poses) p.toJson()],
    'sets': sets,
    'transition_s': transitionS,
    'results': results == null
        ? null
        : [
            for (final row in results!) [...row],
          ],
  };

  YogaBlock copy() => YogaBlock(
    poses: [for (final p in poses) p.copy()],
    sets: sets,
    transitionS: transitionS,
    results: results == null
        ? null
        : [
            for (final r in results!) [...r],
          ],
    extra: {...extra},
  );

  // -- editing helpers ----------------------------------------------------

  void addPose(YogaPose p) {
    if (poses.length >= maxYogaPoses) return;
    poses.add(p);
    _normalizeResults();
  }

  void removePoseAt(int i) {
    if (i < 0 || i >= poses.length) return;
    poses.removeAt(i);
    final r = results;
    if (r != null) {
      for (final row in r) {
        if (i < row.length) row.removeAt(i);
      }
    }
  }

  void movePose(int from, int to) {
    if (from < 0 || from >= poses.length || to < 0 || to >= poses.length || from == to) return;
    poses.insert(to, poses.removeAt(from));
    final r = results;
    if (r != null) {
      for (final row in r) {
        if (from < row.length && to < row.length) row.insert(to, row.removeAt(from));
      }
    }
  }

  /// Sets all holds to [s] seconds.
  void setAllHolds(int s) {
    for (final p in poses) {
      p.holdS = s.clamp(1, maxHoldS);
    }
  }

  // -- results ------------------------------------------------------------

  /// Records [seconds] held for pose [pose] of set [set] (creates the grid).
  void recordHold(int set, int pose, int seconds) {
    if (set < 0 || set >= sets || pose < 0 || pose >= poses.length) return;
    results ??= [
      for (var s = 0; s < sets; s++) List<int?>.filled(poses.length, null),
    ];
    _normalizeResults();
    results![set][pose] = seconds < 0 ? 0 : seconds;
  }

  /// Appends one more set (the '+' bar); recorded results are kept.
  bool addSet() {
    if (sets >= maxYogaSets) return false;
    sets++;
    _normalizeResults();
    return true;
  }

  /// Clears every recorded time (Repeat, workouts planned from a session).
  void resetResults() => results = null;

  /// A copy without recorded times (planning from a session, repeating).
  YogaBlock freshCopy() => copy()..resetResults();

  /// Seconds actually held (> 0), set by set, pose by pose.
  List<int> get holdSeconds => [
    for (final row in results ?? const <List<int?>>[])
      for (final v in row)
        if (v != null && v > 0) v,
  ];

  /// Poses actually held (cells with a time > 0), over all sets.
  int get posesDone => holdSeconds.length;

  int get totalHeldS => holdSeconds.fold(0, (a, b) => a + b);

  /// Longest single hold recorded.
  int get longestHoldS => holdSeconds.fold(0, (a, b) => a > b ? a : b);

  /// Seconds planned for one set (the holds, without transitions).
  int get plannedSetS => poses.fold(0, (a, p) => a + p.holdS);

  /// Planned total seconds of the whole run: holds + the transitions after
  /// every pose (the last pose of a set too: it leads to the set end).
  int get plannedTotalS => sets * (plannedSetS + poses.length * transitionS);

  /// Everything done: every cell of every set holds a time.
  bool get allDone =>
      poses.isNotEmpty &&
      results != null &&
      results!.length >= sets &&
      results!.take(sets).every((r) => r.length >= poses.length && r.every((v) => v != null));

  /// Index of the first set that is not complete, or null when all are done.
  int? get nextSet {
    if (results == null) return poses.isEmpty ? null : 0;
    for (var s = 0; s < sets; s++) {
      if (results![s].any((v) => v == null)) return s;
    }
    return null;
  }

  @override
  bool operator ==(Object other) =>
      other is YogaBlock &&
      other.sets == sets &&
      other.transitionS == transitionS &&
      _listEq(other.poses, poses) &&
      other.results.toString() == results.toString();

  @override
  int get hashCode => Object.hash(sets, transitionS, Object.hashAll(poses), results.toString());
}

bool _listEq(List a, List b) {
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}

/// The block of an exercise JSON for type yoga/timed (old or new shape);
/// a yoga exercise without data becomes one pose of the exercise [name].
YogaBlock yogaFromExerciseJson(Object? yoga, {Object? legacyTimed, String name = ''}) {
  final b = YogaBlock.fromJson(yoga, legacyTimed: legacyTimed, name: name);
  if (yoga is! Map && legacyTimed is! Map && b.isEmpty) {
    return YogaBlock(poses: [YogaPose(names: {'en': name}, holdS: 60)]);
  }
  return b;
}

/// English one-liner for cards that do not know the yoga language:
/// "3 sets - 5 poses" (see yogaBlockSummary in yoga_terms.dart for the
/// three-script version).
String yogaDetails(YogaBlock b) =>
    '${b.sets} set${b.sets == 1 ? '' : 's'} - ${b.poseCount} pose${b.poseCount == 1 ? '' : 's'}';

/// A stable display name for records / grouping: English, else Sanskrit,
/// else Telugu ('' when the pose has no name).
String yogaPoseKeyName(YogaPose p) {
  for (final k in ['en', 'sa', 'te']) {
    final n = p.names[k]?.trim() ?? '';
    if (n.isNotEmpty) return n;
  }
  return '';
}
