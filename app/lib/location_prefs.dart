/// Location defaults (ADDENDUM O): "Yoga and home workouts default to Home".
/// Device-wide preference (default ON) plus the pure rule that applies it.
library;

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'gym.dart';
import 'workout_model.dart' show Exercise, Workout;

class LocationPrefs {
  LocationPrefs._();
  static const key = 'yoga_home_default';

  /// On: a workout of only yoga items (or one started from nothing at Home)
  /// is placed at the Home location when it has no location yet.
  static final ValueNotifier<bool> yogaAtHome = ValueNotifier(true);

  static Future<void> load() async {
    try {
      yogaAtHome.value = (await SharedPreferences.getInstance()).getBool(key) ?? true;
    } catch (_) {}
  }

  static Future<void> set(bool v) async {
    yogaAtHome.value = v;
    try {
      await (await SharedPreferences.getInstance()).setBool(key, v);
    } catch (_) {}
  }
}

/// True when [items] are all yoga (and there is at least one).
bool isYogaOnly(Iterable<Exercise> items) => items.isNotEmpty && items.every((e) => e.isYoga);

/// The location a workout should get by default, or null to leave it as is:
/// Home when the setting is on, the workout has no location and it holds
/// only yoga items. Pure (the caller passes the setting and Home).
Gym? defaultLocationFor(Workout w, {required bool yogaAtHome, required Gym? home}) {
  if (!yogaAtHome || home == null || w.gymId != null) return null;
  return w.isYogaSession || isYogaOnly(w.exercises) ? home : null;
}

/// Applies [defaultLocationFor] with the stored setting and the user's Home
/// (created when missing). Never throws (no DB in tests = no change).
Future<bool> applyDefaultLocation(Workout w) async {
  try {
    if (!LocationPrefs.yogaAtHome.value || w.gymId != null || !(w.isYogaSession || isYogaOnly(w.exercises))) {
      return false;
    }
    final g = defaultLocationFor(w, yogaAtHome: true, home: await GymDb.instance.ensureHome());
    if (g == null) return false;
    w.setGym(g);
    return true;
  } catch (_) {
    return false;
  }
}
