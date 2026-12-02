/// What may leave this phone (ADDENDUM M). Per user, stored locally; every
/// category is OFF until the user turns it on. Feedback is not a category:
/// it is always allowed (the user sends it deliberately).
///
/// Turning a category off never deletes local data; it only stops that
/// category from being pushed to or pulled from the server.
library;

import 'package:shared_preferences/shared_preferences.dart';

import 'api.dart' show Api;
import 'db.dart' show Scope;
import 'product_store.dart';

const syncWorkouts = 'workouts',
    syncSessions = 'sessions',
    syncNotes = 'notes',
    syncGyms = 'gyms',
    syncDayMarks = 'day_marks',
    syncFood = 'food',
    syncMachines = 'machines',
    syncExerciseDefs = 'exercise_defs',
    syncProductsShare = 'products_share';

/// Order shown on the Privacy page.
const syncCategories = [
  syncWorkouts,
  syncSessions,
  syncNotes,
  syncGyms,
  syncDayMarks,
  syncFood,
  syncMachines,
  syncExerciseDefs,
  syncProductsShare,
];

/// Plain-words title and explanation per category.
const syncLabels = <String, ({String title, String detail})>{
  syncWorkouts: (
    title: 'Workouts and check-ins',
    detail: 'Logged workouts with their sets and check-in text. Photos, voice and video never leave the phone.',
  ),
  syncSessions: (title: 'Sessions', detail: 'Your reusable session plans.'),
  syncNotes: (title: 'Notes', detail: 'Your notes.'),
  syncGyms: (title: 'Gyms', detail: 'Saved gyms and their locations.'),
  syncDayMarks: (title: 'Day marks', detail: 'Rest, sick, travel and missed-day marks.'),
  syncFood: (title: 'Food diary', detail: 'Your diet entries and calories.'),
  syncMachines: (
    title: 'Machines and equipment',
    detail: 'Your machines per location with their weight steps and settings notes.',
  ),
  syncExerciseDefs: (
    title: 'Exercise library',
    detail: 'Exercises you created, with their muscles and aliases.',
  ),
  syncProductsShare: (
    title: 'Share products with my server',
    detail: 'Barcode, nutrition, ingredients and label photos of products. Never your diary.',
  ),
};

/// Where the switches are kept. Tests use [MemoryPermissionStore].
abstract class PermissionStore {
  Future<bool?> read(String key);
  Future<void> write(String key, bool value);
}

class PrefsPermissionStore implements PermissionStore {
  const PrefsPermissionStore();
  @override
  Future<bool?> read(String key) async => (await SharedPreferences.getInstance()).getBool(key);
  @override
  Future<void> write(String key, bool value) async =>
      (await SharedPreferences.getInstance()).setBool(key, value);
}

/// In-memory fake for tests.
class MemoryPermissionStore implements PermissionStore {
  final values = <String, bool>{};
  @override
  Future<bool?> read(String key) async => values[key];
  @override
  Future<void> write(String key, bool value) async => values[key] = value;
}

/// The enabled categories of one sync run.
class SyncPermissions {
  const SyncPermissions(this.enabled);
  final Set<String> enabled;

  static const none = SyncPermissions({});

  bool allows(String category) => enabled.contains(category);

  /// Only feedback goes to the server.
  bool get feedbackOnly => enabled.where((c) => c != syncProductsShare).isEmpty;

  @override
  String toString() => 'SyncPermissions($enabled)';

  /// Replaceable in tests.
  static PermissionStore store = const PrefsPermissionStore();

  static String _key(String category) => 'sync_perm_${Scope.uid}_$category';

  /// Reads one category. products_share is the existing consent switch.
  static Future<bool> isEnabled(String category) async {
    try {
      if (category == syncProductsShare) {
        return mayUpload(await ProductPrefs.consent());
      }
      return await store.read(_key(category)) ?? false;
    } catch (_) {
      return false; // unreadable = off
    }
  }

  static Future<SyncPermissions> load() async => SyncPermissions({
    for (final c in syncCategories)
      if (await isEnabled(c)) c,
  });

  static Future<void> setEnabled(String category, bool value) async {
    if (!syncCategories.contains(category)) return;
    if (category == syncProductsShare) {
      await ProductPrefs.setConsent(value ? ShareConsent.allowed : ShareConsent.never);
      return;
    }
    final was = await isEnabled(category);
    await store.write(_key(category), value);
    // The sync cursor moved on while it was off: pull everything again.
    if (value && !was) await Api.resetLastSync();
  }
}
