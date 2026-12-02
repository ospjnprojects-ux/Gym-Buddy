/// App-side glue for the gamification engine (ADDENDUM K): local settings
/// (per user, shared_preferences) and a cached [GameState] that is only
/// recomputed when workouts, food, settings or the day change.
library;

import 'dart:async';
import 'dart:isolate';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../day_marks.dart';
import '../db.dart' show Scope;
import '../food_model.dart';
import '../streaks.dart';
import '../workout_db.dart';
import '../workout_model.dart';
import 'game_engine.dart';

/// The local settings. Only the weekly goal is user-editable now: the
/// Gamification switch was removed (ADDENDUM M), so [enabled] is always true.
@immutable
class GamePrefs {
  const GamePrefs({this.enabled = true, this.weeklyGoal = GameConfig.defaultWeeklyGoal});
  final bool enabled;
  final int weeklyGoal;

  GamePrefs copyWith({bool? enabled, int? weeklyGoal}) =>
      GamePrefs(enabled: enabled ?? this.enabled, weeklyGoal: weeklyGoal ?? this.weeklyGoal);

  @override
  bool operator ==(Object other) =>
      other is GamePrefs && other.enabled == enabled && other.weeklyGoal == weeklyGoal;

  @override
  int get hashCode => Object.hash(enabled, weeklyGoal);
}

typedef GameData = ({List<Workout> workouts, List<FoodEntry> food, StreakRules rules});

Future<GameData> _loadData() async => (
  workouts: await WorkoutDb.instance.logged(),
  food: await FoodDb.instance.live(),
  rules: await StreakRules.load(),
);

Future<List<DayMark>> _loadMarks() async {
  try {
    return await DayMarkDb.instance.live();
  } catch (_) {
    return const [];
  }
}

class Game {
  Game._();
  static final Game instance = Game._();

  static String kWeeklyGoal(String uid) => 'game_weekly_goal_$uid';

  /// Current settings of the signed-in user (default: on, 3 per week).
  final prefs = ValueNotifier<GamePrefs>(const GamePrefs());
  String? _prefsFor;

  /// Data source; replaceable in tests.
  @visibleForTesting
  Future<GameData> Function() loader = _loadData;

  /// Day marks (streak engine); replaceable in tests. Unreadable = none.
  @visibleForTesting
  Future<List<DayMark>> Function() marksLoader = _loadMarks;

  /// Loads the settings of the current user (once per user).
  Future<GamePrefs> loadPrefs({bool force = false}) async {
    final uid = Scope.uid;
    if (!force && _prefsFor == uid) return prefs.value;
    try {
      final p = await SharedPreferences.getInstance();
      prefs.value = GamePrefs(
        weeklyGoal: (p.getInt(kWeeklyGoal(uid)) ?? GameConfig.defaultWeeklyGoal)
            .clamp(GameConfig.minWeeklyGoal, GameConfig.maxWeeklyGoal),
      );
    } catch (_) {
      prefs.value = const GamePrefs();
    }
    _prefsFor = uid;
    return prefs.value;
  }

  Future<void> setWeeklyGoal(int v) async {
    final g = v.clamp(GameConfig.minWeeklyGoal, GameConfig.maxWeeklyGoal);
    prefs.value = prefs.value.copyWith(weeklyGoal: g);
    try {
      await (await SharedPreferences.getInstance()).setInt(kWeeklyGoal(Scope.uid), g);
    } catch (_) {}
  }

  bool get enabled => prefs.value.enabled;

  String? _key;
  GameState? _state;
  Future<GameState>? _pending;
  String? _pendingKey;

  /// Everything the result depends on except the rows themselves (those are
  /// covered by the tables' change counters).
  String _keyFor(StreakRules r, DateTime now) =>
      '${Scope.uid}|${WorkoutDb.instance.changes.value}|${FoodDb.instance.changes.value}|'
      '${prefs.value.weeklyGoal}|${r.cacheKey}|${DayMarkDb.instance.changes.value}|${localDate(now)}';

  /// The state now; cached until data, settings or the day change. Null if
  /// the data cannot be read (e.g. no database).
  Future<GameState?> current({DateTime? now}) async {
    final t = now ?? DateTime.now();
    try {
      await loadPrefs();
      final rules = await StreakRules.load();
      final key = _keyFor(rules, t);
      if (key == _key && _state != null) return _state;
      if (key == _pendingKey && _pending != null) return await _pending;
      _pendingKey = key;
      final f = _pending = _compute(t);
      final s = await f;
      if (_pendingKey == key) {
        _key = key;
        _state = s;
        _pending = null;
        _pendingKey = null;
      }
      return s;
    } catch (_) {
      _pending = null;
      _pendingKey = null;
      return null;
    }
  }

  Future<GameState> _compute(DateTime now) async {
    final d = await loader();
    final marks = await marksLoader();
    final settings = GameSettings(weeklyGoal: prefs.value.weeklyGoal, streakRules: d.rules);
    GameState run() =>
        computeGame(
          workouts: d.workouts,
          food: d.food,
          settings: settings,
          now: now,
          dayMarks: marks,
        );
    // Big histories off the UI thread; small ones are faster inline.
    if (d.workouts.length + d.food.length < 400 || kIsWeb) return run();
    try {
      return await Isolate.run(run);
    } catch (_) {
      return run();
    }
  }

  /// Drops the cache (tests, user switch).
  void invalidate() {
    _key = null;
    _state = null;
    _pending = null;
    _pendingKey = null;
  }

  @visibleForTesting
  void resetForTest() {
    invalidate();
    _prefsFor = null;
    prefs.value = const GamePrefs();
    loader = _loadData;
  }
}
