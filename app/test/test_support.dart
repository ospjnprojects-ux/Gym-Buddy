
import 'package:flutter_test/flutter_test.dart';
import 'package:gymbuddy/nutrition_dash/food_scan_router.dart';
import 'package:gymbuddy/nutrition_dash/food_widget_sync.dart';
import 'package:gymbuddy/auth.dart';
import 'package:gymbuddy/auto_update/auto_update.dart' show AutoUpdate;
import 'package:gymbuddy/auto_update/auto_update_native.dart';
import 'package:gymbuddy/db.dart' show NotesDb, Scope;
import 'package:gymbuddy/diagnostics/diagnostics.dart' show Diagnostics;
import 'package:gymbuddy/food/food_facade.dart' show FoodKnowledge;
import 'package:gymbuddy/gems/gem_store.dart';
import 'package:gymbuddy/haptics.dart';
import 'package:gymbuddy/label_ui/product_image.dart' show ProductImages;
import 'package:gymbuddy/location_prefs.dart';
import 'package:gymbuddy/native/native.dart';
import 'package:gymbuddy/nfc_router.dart';
import 'package:gymbuddy/nfc_service.dart';
import 'package:gymbuddy/nfc_store.dart';
import 'package:gymbuddy/nfc_ui.dart';
import 'package:gymbuddy/reminders/motivation_asset.dart';
import 'package:gymbuddy/reminders/target_times.dart';
import 'package:gymbuddy/reminders_ui/reminder_hub.dart';
import 'package:gymbuddy/reminders_ui/reminder_permission.dart' show AutoPrompt;

import 'package:gymbuddy/server_addresses.dart';
import 'package:gymbuddy/streaks.dart';
import 'package:gymbuddy/sync_permissions.dart';
import 'package:gymbuddy/units.dart';
import 'package:gymbuddy/updater.dart';
import 'package:gymbuddy/vault_ui/vault_holder.dart';
import 'package:gymbuddy/vault_ui/vault_native.dart';
import 'package:gymbuddy/version_policy.dart';
import 'package:gymbuddy/yoga_terms.dart';

/// Registered for EVERY test file by `flutter_test_config.dart`: puts the
/// app's global mutable state back to its defaults before each test and puts
/// replaced stores/singletons back after it, so one test can never leak
/// state (unit = lb, a fake permission store, ...) into the next.
void installGlobalTestIsolation() {
  // Taken before each test (after any setUpAll of its file / group) and put
  // back after it, so a test may replace stores freely.
  late Haptics haptics;
  late PermissionStore perms;
  late StreakSettingsStore streaks;
  late YogaSettingsStore yoga;
  late String uid;
  late AppUser? user;
  late String? token;
  late bool offline;
  late NfcService? nfc;
  late NfcIntake intake;
  late TargetTimesStore targetTimes; // 0.11.0 reminders

  setUp(() {
    haptics = Haptics.instance;
    perms = SyncPermissions.store;
    streaks = StreakSettingsStore.current;
    yoga = YogaPrefs.store;
    uid = Scope.uid;
    user = Session.user;
    token = Session.token;
    offline = Session.offline;
    nfc = NfcService.peek;
    intake = NfcIntake.instance;
    targetTimes = TargetTimesStores.current;
    resetGlobalValues();
  });

  tearDown(() {
    Haptics.instance = haptics;
    SyncPermissions.store = perms;
    StreakSettingsStore.current = streaks;
    YogaPrefs.store = yoga;
    Scope.uid = uid;
    Session.user = user;
    Session.token = token;
    Session.offline = offline;
    NfcService.restore(nfc);
    NfcIntake.instance = intake;
    TargetTimesStores.current = targetTimes;
    ServerAddresses.resetForTests();
    resetGlobalValues();
  });
}

/// Plain values (notifiers, flags) back to their defaults.
void resetGlobalValues() {
  UnitSetting.unit.value = WeightUnit.kg;
  LocationPrefs.yogaAtHome.value = true;
  YogaPrefs.language.value = YogaLanguage.defaultLanguage;
  VersionGate.required.value = null;
  Updater.available.value = null;
  CurrentLocation.resetForTests();
  // NFC screens (0.10.0): the foreground reader, the open workout page,
  // the 'Open the machine' switch and the location-name cache.
  NfcReader.resetForTests();
  OpenSession.resetForTests();
  NfcPrefs.resetForTests();
  NfcPlaces.resetForTests();
  // 0.11.0 native bridge: Fake widgets / notifications / scheduler / presence.
  NativeBridge.resetForTests();
  // 0.11.0 integration: the reminder hub (lazily the real one again) and any
  // pending notification intent.
  ReminderHub.resetForTests();
  // 0.12.3: the automatic notification-permission sheet stays away from
  // unrelated HomeShell tests (the reminder tests turn it on themselves).
  AutoPrompt.enabled = false;
  // 0.13.0 encrypted backup: one app-level holder (no automatic runs, timers
  // or lifecycle hooks in tests) and the fake Android side (memory key store).
  VaultHolder.resetForTests();
  VaultNative.instance = FakeVaultNative();
  // 0.13.2 health gems: the app-wide wallet (store, clock, balance) back to
  // a fresh real one.
  Gems.resetForTests();
  // 0.14.0 food quiz & name check: the app-wide facade (fresh store/sender).
  FoodKnowledge.resetForTests();
  // 0.13.3 motivation: the loaded message bank (the app hub reads the asset).
  resetMessageBankForTests();
  // 0.15.0 label camera flow: product picture cache (the fake native label
  // side comes with NativeBridge.resetForTests).
  ProductImages.resetForTests();
  // 0.16.0 problem reports + label corrections: memory-only ring, no prompt,
  // no retry timers, hooks uninstalled, setting back to 'Ask each time'.
  Diagnostics.resetForTests();
  // 0.17.0 food widget (G1-C): the diary -> widget writer and the camera deep link.
  FoodWidgetSync.resetForTests();
  FoodScanRouter.resetForTests();
  // 0.17.0 automatic updates (G1-A): a fresh service and the fake Android
  // side (no PackageInstaller, no WorkManager, Wi-Fi, plenty of space).
  AutoUpdate.resetForTests();
  AutoUpdateNative.current = FakeAutoUpdateNative();
  // A widget test (fake async) that started opening the shared database and
  // ended before it finished must not leave the next test waiting on that
  // open forever (0.17.0: the rubies part of the progress strip loads the
  // balance from the database on Today and Progress).
  NotesDb.instance.dropPendingOpenForTests();
}

/// Lets real I/O (database, files) finish: runs in real time, polling until
/// [done] is true (pumping a frame between polls so routes can finish popping)
/// instead of sleeping a fixed time that is too short on a busy machine.
/// Without [done] it just lets [minimum] of real time pass. Fails after
/// [timeout] when [done] never becomes true.
Future<void> settleReal(
  WidgetTester tester, {
  bool Function()? done,
  Duration timeout = const Duration(seconds: 30),
  Duration minimum = const Duration(milliseconds: 100),
}) async {
  final start = DateTime.now();
  while (true) {
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
    await tester.pump(const Duration(milliseconds: 50));
    final elapsed = DateTime.now().difference(start);
    if (done == null ? elapsed >= minimum : done()) return;
    if (elapsed > timeout) fail('settleReal: condition not reached within $timeout');
  }
}
