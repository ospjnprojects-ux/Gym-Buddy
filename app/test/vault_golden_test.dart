// Golden images of the encrypted backup UI (0.13.0, ADDENDUM Z): setup
// (explain, choose, 24 words, quiz), the header indicator in every state
// (light + dark), Data activity, the ask-before-send sheet, Prove it, restore
// (entry + progress) and the revoked screen. Real fonts. Regenerate:
//   flutter test --update-goldens test/vault_golden_test.dart
import 'dart:io';
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gymbuddy/vault/crypto.dart';
import 'package:gymbuddy/vault/restore.dart';
import 'package:gymbuddy/vault/status.dart';
import 'package:gymbuddy/vault/vault_sync.dart';
import 'package:gymbuddy/vault_ui/backup_setup.dart';
import 'package:gymbuddy/vault_ui/data_activity.dart';
import 'package:gymbuddy/vault_ui/devices_screen.dart';
import 'package:gymbuddy/vault_ui/prove_it.dart';
import 'package:gymbuddy/vault_ui/restore_flow.dart';
import 'package:gymbuddy/vault_ui/vault_indicator.dart';
import 'package:gymbuddy/vault_ui/vault_widgets.dart';
import 'package:gymbuddy/vault/item_codec.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'test_support.dart';
import 'today_fakes.dart' show goldenTheme;
import 'today_golden_test.dart' show loadRealFonts;
import 'vault_fakes.dart';

const _shot = ValueKey('shot');

void _size(WidgetTester t, {double h = 780}) {
  t.view.physicalSize = Size(360, h) * 2;
  t.view.devicePixelRatio = 2;
  addTearDown(t.view.reset);
}

String _n(String name, Brightness b) => b == Brightness.dark ? '${name}_dark' : name;

Widget _app(Widget home, Brightness b) => RepaintBoundary(
  key: _shot,
  child: MaterialApp(
    debugShowCheckedModeBanner: false,
    theme: goldenTheme(Brightness.light),
    darkTheme: goldenTheme(Brightness.dark),
    themeMode: b == Brightness.dark ? ThemeMode.dark : ThemeMode.light,
    // Still frames: the sending arrow stops in the middle.
    builder: (c, child) => MediaQuery(data: MediaQuery.of(c).copyWith(disableAnimations: true), child: child!),
    onGenerateRoute: (_) => MaterialPageRoute<void>(builder: (_) => const SizedBox()),
    onGenerateInitialRoutes: (_) => [
      MaterialPageRoute<void>(builder: (_) => const Scaffold()),
      MaterialPageRoute<void>(builder: (_) => home),
    ],
  ),
);

Future<void> _frames(WidgetTester t, [int n = 6]) async {
  for (var i = 0; i < n; i++) {
    await t.pump(const Duration(milliseconds: 100));
  }
}

Future<void> _match(WidgetTester t, String name) =>
    expectLater(find.byKey(_shot), matchesGoldenFile('goldens/vault_$name.png'));

/// 22 Oct 2026 10:32 local.
final _now = DateTime(2026, 10, 22, 10, 32);

void main() {
  setUpAll(() async {
    databaseFactory = databaseFactoryFfi;
    await loadRealFonts();
    // "Prove it" uses the platform monospace font; Consolas stands in here.
    const mono = r'C:\Windows\Fonts\consola.ttf';
    if (File(mono).existsSync()) {
      await (FontLoader('monospace')..addFont(Future.value(ByteData.sublistView(File(mono).readAsBytesSync())))).load();
    }
  });
  setUp(() => SharedPreferences.setMockInitialValues({'last_sync_u1': '2026-10-01T00:00:00Z'}));

  for (final b in Brightness.values) {
    testWidgets('indicator states ${b.name}', (t) async {
      _size(t, h: 330);
      final states = <VaultStatus>[
        const VaultStatus.off(),
        VaultStatus.idle(lastBackupAt: _now),
        const VaultStatus.sending(done: 12, total: 40),
        const VaultStatus.paused(PauseReason.noWifi),
        const VaultStatus.error(ErrorReason.server),
        const VaultStatus.revoked(),
      ];
      await t.pumpWidget(
        _app(
          Scaffold(
            body: SafeArea(
              child: Column(
                children: [
                  for (final s in states) ...[
                    VaultIndicator(status: s, now: () => _now, onTap: () {}),
                    const SizedBox(height: 12),
                  ],
                ],
              ),
            ),
          ),
          b,
        ),
      );
      await _frames(t);
      await _match(t, _n('indicator', b));
    });
  }

  testWidgets('setup: explain', (t) async {
    _size(t, h: 900);
    final rig = (await t.runAsync(() => makeRig()))!;
    await t.pumpWidget(_app(BackupSetupScreen(holder: rig.holder, counts: const {}), Brightness.light));
    await settleReal(t);
    await _frames(t);
    await _match(t, 'setup_explain');
  });

  testWidgets('setup: choose with counts', (t) async {
    _size(t, h: 980);
    final rig = (await t.runAsync(() => makeRig()))!;
    await t.pumpWidget(
      _app(
        BackupSetupScreen(
          holder: rig.holder,
          initial: SetupStep.choose,
          counts: const {
            VaultCategory.workouts: 87,
            VaultCategory.sessions: 12,
            VaultCategory.library: 34,
            VaultCategory.places: 9,
            VaultCategory.streaks: 21,
            VaultCategory.food: 140,
            VaultCategory.notes: 6,
            VaultCategory.reminders: 3,
          },
        ),
        Brightness.light,
      ),
    );
    await settleReal(t);
    await _frames(t);
    await _match(t, 'setup_choose');
  });

  for (final b in Brightness.values) {
    testWidgets('setup: the 24 words ${b.name}', (t) async {
      _size(t, h: 900);
      final rig = (await t.runAsync(() => makeRig(seedRandom: 11)))!;
      await t.pumpWidget(_app(BackupSetupScreen(holder: rig.holder, initial: SetupStep.phrase, counts: const {}), b));
      await settleReal(t, done: () => find.byKey(const ValueKey('phrase-grid')).evaluate().isNotEmpty);
      await _frames(t);
      expect(rig.native.secure, isTrue);
      await _match(t, _n('setup_phrase', b));
    });
  }

  testWidgets('setup: quiz', (t) async {
    _size(t);
    final rig = (await t.runAsync(() => makeRig(seedRandom: 11)))!;
    await t.pumpWidget(_app(BackupSetupScreen(holder: rig.holder, initial: SetupStep.quiz, counts: const {}, quizRandom: VaultRandom(Random(1))), Brightness.light));
    await settleReal(t, done: () => find.byKey(const ValueKey('quiz-0')).evaluate().isNotEmpty);
    await t.enterText(find.byKey(const ValueKey('quiz-0')), 'orbit');
    await _frames(t);
    await _match(t, 'setup_quiz');
  });

  for (final b in Brightness.values) {
    testWidgets('data activity ${b.name}', (t) async {
      _size(t, h: 1250);
      final rig = (await t.runAsync(() async {
        final r = await makeRig(clock: () => DateTime.utc(2026, 10, 22, 5, 2));
        await r.seed();
        await r.enable();
        await r.holder.backupNow();
        return r;
      }))!;
      await t.pumpWidget(_app(DataActivityScreen(holder: rig.holder, now: () => _now), b));
      await settleReal(t, done: () => find.byKey(const ValueKey('backup-now')).evaluate().isNotEmpty);
      await _frames(t);
      await _match(t, _n('activity', b));
    });
  }

  testWidgets('data activity: backup off', (t) async {
    _size(t);
    final rig = (await t.runAsync(() => makeRig()))!;
    await t.pumpWidget(_app(DataActivityScreen(holder: rig.holder, now: () => _now), Brightness.light));
    await settleReal(t, done: () => find.byKey(const ValueKey('setup-backup')).evaluate().isNotEmpty);
    await _frames(t);
    await _match(t, 'activity_off');
  });

  for (final b in Brightness.values) {
    testWidgets('ask before send sheet ${b.name}', (t) async {
      _size(t);
      const plan = SendPlan(items: 14, counts: {'workouts': 12, 'notes': 2}, mediaFiles: 0, host: 'gym.example.net');
      await t.pumpWidget(
        _app(
          Builder(
            builder: (c) {
              WidgetsBinding.instance.addPostFrameCallback((_) => showAskBeforeSendSheet(c, plan, address: 'https://gym.example.net'));
              return const Scaffold(body: SizedBox.expand());
            },
          ),
          b,
        ),
      );
      await _frames(t, 10);
      await _match(t, _n('ask_sheet', b));
    });
  }

  testWidgets('prove it is scrambled', (t) async {
    _size(t, h: 900);
    final rig = (await t.runAsync(() async {
      final r = await makeRig(seedRandom: 3);
      await r.seed();
      await r.enable();
      return r;
    }))!;
    await t.pumpWidget(_app(ProveItScreen(holder: rig.holder), Brightness.light));
    await settleReal(t, done: () => find.byKey(const ValueKey('prove-wire')).evaluate().isNotEmpty);
    await _frames(t);
    await _match(t, 'prove_it');
  });

  testWidgets('restore: word entry', (t) async {
    _size(t);
    final rig = (await t.runAsync(() => makeRig()))!;
    await t.pumpWidget(_app(RestoreScreen(holder: rig.holder), Brightness.light));
    await settleReal(t);
    final w = fixedWords();
    await t.enterText(find.byKey(const ValueKey('restore-field')), w.sublist(0, 6).join(' '));
    await t.pump();
    await t.enterText(find.byKey(const ValueKey('restore-field')), 'ab');
    await _frames(t);
    await _match(t, 'restore_entry');
  });

  for (final b in Brightness.values) {
    testWidgets('restore progress ${b.name}', (t) async {
      _size(t);
      await t.pumpWidget(
        _app(
          Scaffold(
            appBar: AppBar(title: const Text('Restoring')),
            body: const RestoreProgressView(progress: RestoreProgress(RestorePhase.items, 120, 310)),
          ),
          b,
        ),
      );
      await _frames(t);
      await _match(t, _n('restore_progress', b));
    });
  }

  for (final b in Brightness.values) {
    testWidgets('revoked ${b.name}', (t) async {
      _size(t);
      await t.pumpWidget(_app(RevokedScreen(onLogin: () {}), b));
      await _frames(t);
      await _match(t, _n('revoked', b));
    });
  }
}
