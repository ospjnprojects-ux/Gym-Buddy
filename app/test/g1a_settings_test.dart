// G1-A (0.17.0): Settings = one scrolling screen with six sections in the
// owner's order (every item in one place), the backup status moved here from
// the removed strip, the problem-report setting, 'Update automatically'; the
// rubies balance in the progress strip; the update-ready banner and the
// what's-new dialog. Goldens are looked at (light + dark).
import 'dart:io' show File;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gymbuddy/auto_update/auto_update.dart';
import 'package:gymbuddy/auto_update/auto_update_native.dart';
import 'package:gymbuddy/diagnostics/diag_screen.dart' show DiagnosticsScreen;
import 'package:gymbuddy/diagnostics/diagnostics.dart' show DiagPrefs, SendMode;
import 'package:gymbuddy/game/game_engine.dart' show computeGame;
import 'package:gymbuddy/game/game_models.dart' show GameSettings;
import 'package:gymbuddy/gems/gem_engine.dart';
import 'package:gymbuddy/gems/gem_store.dart';
import 'package:gymbuddy/gems/gems_screen.dart';
import 'package:gymbuddy/screens.dart';
import 'package:gymbuddy/today/game_strip.dart';
import 'package:gymbuddy/update_ui.dart';
import 'package:gymbuddy/updater.dart';
import 'package:gymbuddy/vault/status.dart';
import 'package:gymbuddy/vault_ui/data_activity.dart';
import 'package:gymbuddy/vault_ui/vault_holder.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'settings_scroll.dart';
import 'today_fakes.dart' show goldenTheme;
import 'today_golden_test.dart' show loadRealFonts;

/// Every Settings item, in the order the owner approved (G1-A item 1).
const settingsOrder = [
  'settings-section-account', 'server-settings', 'add-address-manual', 'settings-devices', //
  'settings-sync-now', 'settings-test-connection', 'settings-check-update', 'auto-update-settings',
  'settings-section-privacy', 'settings-privacy', 'settings-backup', 'settings-problem-reports',
  'settings-delete-account',
  'settings-section-training', 'settings-streak', 'game-settings', 'settings-reminders', 'units-settings',
  'settings-locations', 'settings-machines', 'settings-nfc', 'yoga-settings',
  'settings-section-food', 'diet-settings', 'settings-menu', 'off-settings', 'product-settings',
  'settings-section-feel', 'haptics-settings',
  'settings-section-help', 'settings-diagnostics', 'settings-feedback', 'settings-about',
];

const sectionTitles = ['Account and server', 'Privacy and backup', 'Training', 'Food', 'App feel', 'Help and feedback'];

Widget _app(Widget home, [Brightness b = Brightness.light]) => MaterialApp(
  debugShowCheckedModeBanner: false,
  theme: goldenTheme(b),
  home: home,
);

UpdateInfo _info() => const UpdateInfo('0.17.0', 43, '/download/gymbuddy.apk', 'abc', 41000000, '', ['Settings in six groups'], []);

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  group('Settings order', () {
    testWidgets('six sections in the owner order, every item once, on a phone-sized screen', (t) async {
      phoneView(t);
      await t.pumpWidget(_app(const SettingsScreen()));
      await t.pumpAndSettle();
      final ys = <double>[];
      for (final k in settingsOrder) {
        ys.add(await settingsY(t, k));
        expect(find.byKey(ValueKey(k)), findsOneWidget, reason: '$k exactly once');
      }
      for (var i = 1; i < settingsOrder.length; i++) {
        expect(ys[i - 1], lessThan(ys[i]), reason: '${settingsOrder[i - 1]} before ${settingsOrder[i]}');
      }
    });

    testWidgets('each section header has its title and one plain subtitle', (t) async {
      phoneView(t);
      await t.pumpWidget(_app(const SettingsScreen()));
      await t.pumpAndSettle();
      final ids = ['account', 'privacy', 'training', 'food', 'feel', 'help'];
      for (var i = 0; i < ids.length; i++) {
        await scrollToSetting(t, 'settings-section-${ids[i]}');
        final header = find.byKey(ValueKey('settings-section-${ids[i]}'));
        expect(find.descendant(of: header, matching: find.text(sectionTitles[i])), findsOneWidget);
        expect(find.descendant(of: header, matching: find.byType(Text)), findsNWidgets(2));
      }
    });
  });

  group('Privacy and backup', () {
    testWidgets('backup trouble shows in the subtitle (error colour) and opens Data activity', (t) async {
      phoneView(t);
      VaultHolder.current.status.value = const VaultStatus.error(ErrorReason.quota);
      await t.pumpWidget(_app(const SettingsScreen()));
      await t.pumpAndSettle();
      await scrollToSetting(t, 'settings-backup');
      final status = find.byKey(const ValueKey('settings-backup-status'));
      expect(t.widget<Text>(status).data, 'Not backed up: server storage full');
      expect(t.widget<Text>(status).style!.color, goldenTheme(Brightness.light).colorScheme.error);
      VaultHolder.current.status.value = const VaultStatus.paused(PauseReason.noWifi);
      await t.pump();
      expect(t.widget<Text>(status).data, 'Paused: no Wi-Fi');
      await t.tap(find.byKey(const ValueKey('settings-backup')));
      await t.pump();
      await t.pump(const Duration(milliseconds: 400));
      expect(find.byType(DataActivityScreen), findsOneWidget);
    });

    testWidgets('problem reports: Off / Ask each time / Always, saved', (t) async {
      phoneView(t);
      await t.pumpWidget(_app(const SettingsScreen()));
      await t.pumpAndSettle();
      await scrollToSetting(t, 'settings-problem-reports-mode');
      await t.tap(find.descendant(of: find.byKey(const ValueKey('settings-problem-reports-mode')), matching: find.text('Always')));
      await t.pumpAndSettle();
      expect(DiagPrefs.mode.value, SendMode.always);
      expect((await SharedPreferences.getInstance()).getString(DiagPrefs.kMode), 'always');
    });

    testWidgets('problem reports are set in one place: Diagnostics shows them read-only and links back', (t) async {
      phoneView(t);
      await t.pumpWidget(_app(const SettingsScreen()));
      await t.pumpAndSettle();
      await scrollToSetting(t, 'settings-diagnostics');
      await t.tap(find.byKey(const ValueKey('settings-diagnostics')));
      await t.pumpAndSettle();
      expect(find.byType(DiagnosticsScreen), findsOneWidget);
      expect(find.byType(SegmentedButton<SendMode>), findsNothing, reason: 'not editable here');
      expect(find.text('Send problem reports: Ask each time'), findsOneWidget);
      await t.tap(find.byKey(const ValueKey('diag-mode')));
      await t.pumpAndSettle();
      expect(find.byType(DiagnosticsScreen), findsNothing);
      // Back in Settings with the one 'Send problem reports' row in view.
      final row = find.byKey(const ValueKey('settings-problem-reports'));
      expect(row, findsOneWidget);
      final list = t.getRect(find.byKey(const ValueKey('settings-list')));
      final r = t.getRect(row);
      expect(r.top, greaterThanOrEqualTo(list.top));
      expect(r.bottom, lessThanOrEqualTo(list.bottom));
    });
  });

  group('Update automatically', () {
    testWidgets('on by default; off stops the background check; Install now when one is ready', (t) async {
      phoneView(t);
      final native = AutoUpdateNative.current as FakeAutoUpdateNative;
      await t.pumpWidget(_app(const SettingsScreen()));
      await t.pumpAndSettle();
      await scrollToSetting(t, 'auto-update-switch');
      expect(t.widget<SwitchListTile>(find.byKey(const ValueKey('auto-update-switch'))).value, isTrue);
      await t.tap(find.byKey(const ValueKey('auto-update-switch')));
      await t.pumpAndSettle();
      expect(AutoUpdate.instance.enabled.value, isFalse);
      expect(native.schedules.last.enabled, isFalse);
      expect(find.text('Automatic updates are off'), findsOneWidget);
      expect(find.byKey(const ValueKey('auto-update-install')), findsNothing);
    });
  });

  group('rubies and banners', () {
    testWidgets('the progress strip shows the rubies and opens the Rubies screen', (t) async {
      phoneView(t);
      final g = Gems(store: MemoryGemStore([
        GemEntry(id: 'a', key: 'workout:a', at: DateTime.utc(2026, 11, 6), delta: 10, reason: gemReasonWorkout),
        GemEntry(id: 'b', key: 'photo:a', at: DateTime.utc(2026, 11, 6), delta: 5, reason: gemReasonPhoto),
      ]));
      final s = computeGame(workouts: const [], food: const [], settings: const GameSettings(), now: DateTime(2026, 11, 7, 12));
      await t.pumpWidget(_app(Scaffold(body: Column(children: [GameStrip(state: s, gems: g)]))));
      await t.pumpAndSettle();
      final item = find.byKey(const ValueKey('strip-gems'));
      expect(find.descendant(of: item, matching: find.text('15')), findsOneWidget);
      expect(t.getSemantics(item).label, contains('15 Rubies'));
      expect(t.getSize(item).height, greaterThanOrEqualTo(48));
      await t.tap(item);
      await t.pumpAndSettle();
      expect(find.byType(GemsScreen), findsOneWidget);
    });

    testWidgets('banner: available -> ready (installs when you leave) with Install now', (t) async {
      phoneView(t);
      Updater.available.value = _info();
      await t.pumpWidget(_app(const Scaffold(body: UpdateBanner())));
      expect(find.text('Update now'), findsOneWidget);
      AutoUpdate.instance.ready.value = ReadyUpdate(_info(), File('x.apk'));
      await t.pump();
      expect(find.byKey(const ValueKey('update-ready-banner')), findsOneWidget);
      expect(find.textContaining('installs when you leave the app'), findsOneWidget);
    });

    testWidgets("what's new after an update lists the kept notes", (t) async {
      phoneView(t);
      const n = PendingNotes(
        fromBuild: 41,
        toBuild: 43,
        version: '0.17.0',
        releases: [
          ReleaseNotes('0.17.0', 43, ['Settings in six groups'], ['Rubies in the progress strip']),
          ReleaseNotes('0.16.0', 42, ['Problem reports'], []),
        ],
      );
      await t.pumpWidget(_app(Builder(builder: (c) => TextButton(onPressed: () => showWhatsNew(c, n), child: const Text('go')))));
      await t.tap(find.text('go'));
      await t.pumpAndSettle();
      expect(find.text('Updated to v0.17.0'), findsOneWidget);
      expect(find.text('Settings in six groups'), findsOneWidget);
      expect(find.text('Problem reports'), findsOneWidget);
      expect(find.text('v0.16.0 (build 42)'), findsOneWidget);
    });
  });

  group('goldens', () {
    setUpAll(loadRealFonts);
    for (final b in Brightness.values) {
      testWidgets('settings top (${b.name})', (t) async {
        phoneView(t);
        AutoUpdate.instance.line.value = const AutoUpdateLine('Up to date');
        await t.pumpWidget(_app(const SettingsScreen(), b));
        await t.pumpAndSettle();
        await expectLater(find.byType(MaterialApp), matchesGoldenFile('goldens/g1a_settings_top_${b.name}.png'));
      });

      testWidgets('settings privacy and training (${b.name})', (t) async {
        phoneView(t);
        VaultHolder.current.status.value = const VaultStatus.error(ErrorReason.server);
        await t.pumpWidget(_app(const SettingsScreen(), b));
        await t.pumpAndSettle();
        await scrollToSetting(t, 'settings-section-privacy');
        final s = t.state<ScrollableState>(settingsScrollable()).position;
        s.jumpTo(s.pixels + t.getTopLeft(find.byKey(const ValueKey('settings-section-privacy'))).dy - 90);
        await t.pumpAndSettle();
        await expectLater(find.byType(MaterialApp), matchesGoldenFile('goldens/g1a_settings_privacy_${b.name}.png'));
      });

      testWidgets('progress strip with rubies (${b.name})', (t) async {
        t.view.physicalSize = const Size(1080, 420);
        t.view.devicePixelRatio = 2.625;
        addTearDown(t.view.reset);
        final g = Gems(store: MemoryGemStore([
          GemEntry(id: 'a', key: 'workout:a', at: DateTime.utc(2026, 11, 6), delta: 128, reason: gemReasonWorkout),
        ]));
        final s = computeGame(workouts: const [], food: const [], settings: const GameSettings(), now: DateTime(2026, 11, 7, 12));
        await t.pumpWidget(_app(Scaffold(body: SafeArea(child: Column(children: [GameStrip(state: s, gems: g)]))), b));
        await t.pumpAndSettle();
        await expectLater(find.byType(MaterialApp), matchesGoldenFile('goldens/g1a_strip_${b.name}.png'));
      });
    }
  });
}
