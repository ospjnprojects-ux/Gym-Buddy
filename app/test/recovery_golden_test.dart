// Golden images of the PIN + object recovery UI (0.13.1, ADDENDUM Z2): the
// object card + PIN pad, the warning box, practice, restore with PIN, the
// lock countdown and the permanent lock, the practice card and the settings
// entries. Light and dark where it matters. Real fonts (+ Segoe UI Emoji for
// the object pictures). Regenerate:
//   flutter test --update-goldens test/recovery_golden_test.dart
import 'dart:io';
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gymbuddy/vault/crypto.dart';
import 'package:gymbuddy/vault/recovery.dart';
import 'package:gymbuddy/vault_ui/backup_setup.dart';
import 'package:gymbuddy/vault_ui/pin_practice.dart';
import 'package:gymbuddy/vault_ui/pin_restore.dart';
import 'package:gymbuddy/vault_ui/pin_widgets.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'recovery_fakes.dart';
import 'test_support.dart';
import 'today_fakes.dart' show goldenTheme;
import 'today_golden_test.dart' show loadRealFonts;
import 'vault_fakes.dart';

const _shot = ValueKey('shot');

void _size(WidgetTester t, {double h = 800}) {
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
    expectLater(find.byKey(_shot), matchesGoldenFile('goldens/recovery_$name.png'));

class _Clock {
  DateTime t = DateTime.utc(2026, 10, 23, 9);
  DateTime call() => t;
}

void main() {
  setUpAll(() async {
    databaseFactory = databaseFactoryFfi;
    await loadRealFonts();
    const emoji = r'C:\Windows\Fonts\seguiemj.ttf';
    if (File(emoji).existsSync()) {
      await (FontLoader('Segoe UI Emoji')..addFont(Future.value(ByteData.sublistView(File(emoji).readAsBytesSync())))).load();
    }
  });
  setUp(() => SharedPreferences.setMockInitialValues({}));

  for (final b in Brightness.values) {
    testWidgets('choose your PIN: object card + pad ${b.name}', (t) async {
      _size(t);
      final rig = (await t.runAsync(() => makeRig()))!;
      await t.pumpWidget(_app(BackupSetupScreen(holder: rig.holder, initial: SetupStep.pin, counts: const {}, objectRandom: VaultRandom(Random(3))), b));
      await settleReal(t, done: () => find.byKey(const ValueKey('object-card')).evaluate().isNotEmpty);
      await typePin(t, '48');
      await _frames(t);
      await _match(t, _n('choose_pin', b));
    });

    testWidgets('remember these two: warning box ${b.name}', (t) async {
      _size(t, h: 860);
      final rig = (await t.runAsync(() => makeRig()))!;
      await t.pumpWidget(_app(BackupSetupScreen(holder: rig.holder, initial: SetupStep.pin, counts: const {}, objectRandom: VaultRandom(Random(3))), b));
      await settleReal(t, done: () => find.byKey(const ValueKey('object-card')).evaluate().isNotEmpty);
      await typePin(t, '482915');
      await typePin(t, '482915');
      await _frames(t);
      await _match(t, _n('warning', b));
    });

    testWidgets('practice: PIN entered, object typed with suggestions ${b.name}', (t) async {
      _size(t);
      final rig = (await t.runAsync(() async {
        final r = await makeRig();
        await r.enable();
        await r.holder.setRecovery(pin: '482915', object: 'apple');
        return r;
      }))!;
      await t.pumpWidget(_app(PracticeScreen(holder: rig.holder), b));
      await settleReal(t, done: () => find.byKey(const ValueKey('pin-object-entry')).evaluate().isNotEmpty);
      await typePin(t, '482915');
      await t.enterText(find.byKey(const ValueKey('object-field')), 'ap');
      await _frames(t);
      await _match(t, _n('practice', b));
    });

    testWidgets('restore with PIN: lock countdown ${b.name}', (t) async {
      _size(t);
      final clock = _Clock();
      final rig = (await t.runAsync(() async {
        final rec = FakeRecoveryServer(clock.call);
        final a = await makeRig(recovery: rec, clock: clock.call);
        await a.enable();
        await a.holder.setRecovery(pin: '482915', object: 'apple');
        rec.fails = 5;
        rec.lockedUntil = clock.t.add(const Duration(minutes: 9, seconds: 42));
        a.holder.dispose();
        return makeRig(recovery: rec, clock: clock.call);
      }))!;
      // The status reports the lock; the fake's status has no retry_after, so
      // the screen learns it from one wrong try.
      await t.pumpWidget(_app(PinRestoreScreen(holder: rig.holder), b));
      await settleReal(t, done: () => rig.recovery.calls.contains('status'));
      await typePin(t, '111222');
      await t.enterText(find.byKey(const ValueKey('object-field')), 'apple');
      await t.pump();
      await t.tap(find.byKey(const ValueKey('entry-submit')));
      await settleReal(t, done: () => find.byKey(const ValueKey('lock-countdown')).evaluate().isNotEmpty);
      await _frames(t);
      await _match(t, _n('lock_countdown', b));
      await t.pumpWidget(const SizedBox());
    });
  }

  testWidgets('restore with PIN: object entry', (t) async {
    _size(t);
    final rig = (await t.runAsync(() async {
      final rec = FakeRecoveryServer(() => DateTime.utc(2026, 10, 23));
      final a = await makeRig(recovery: rec);
      await a.enable();
      await a.holder.setRecovery(pin: '482915', object: 'apple');
      a.holder.dispose();
      return makeRig(recovery: rec);
    }))!;
    await t.pumpWidget(_app(PinRestoreScreen(holder: rig.holder), Brightness.light));
    await settleReal(t, done: () => rig.recovery.calls.contains('status'));
    await typePin(t, '482915');
    await t.enterText(find.byKey(const ValueKey('object-field')), 'apple');
    await _frames(t);
    await _match(t, 'restore_entry');
  });

  testWidgets('restore with PIN: permanent lock', (t) async {
    _size(t);
    final rig = (await t.runAsync(() async {
      final rec = FakeRecoveryServer(() => DateTime.utc(2026, 10, 23));
      final a = await makeRig(recovery: rec);
      await a.enable();
      await a.holder.setRecovery(pin: '482915', object: 'apple');
      rec.permanent = true;
      rec.fails = 20;
      a.holder.dispose();
      return makeRig(recovery: rec);
    }))!;
    await t.pumpWidget(_app(PinRestoreScreen(holder: rig.holder), Brightness.dark));
    await settleReal(t, done: () => find.byKey(const ValueKey('lock-permanent')).evaluate().isNotEmpty);
    await _frames(t);
    await _match(t, 'lock_permanent_dark');
  });

  for (final b in Brightness.values) {
    testWidgets('practice card + settings entries ${b.name}', (t) async {
      _size(t, h: 520);
      final clock = _Clock();
      final rig = (await t.runAsync(() async {
        final r = await makeRig(clock: clock.call);
        await r.enable();
        await r.holder.setRecovery(pin: '482915', object: 'apple');
        clock.t = clock.t.add(const Duration(days: 8));
        await r.holder.refreshRecovery();
        return r;
      }))!;
      await t.pumpWidget(
        _app(
          Scaffold(
            appBar: AppBar(title: const Text('Settings')),
            body: ListView(
              padding: const EdgeInsets.all(16),
              children: [PracticeCard(holder: rig.holder, margin: EdgeInsets.zero), RecoverySettingsCard(holder: rig.holder)],
            ),
          ),
          b,
        ),
      );
      await _frames(t);
      await _match(t, _n('settings', b));
    });
  }

  testWidgets('practice success', (t) async {
    _size(t, h: 520);
    await t.pumpWidget(
      _app(
        const Scaffold(
          body: SafeArea(child: SuccessMark(title: 'Well remembered!', text: 'Next practice in 7 days.')),
        ),
        Brightness.light,
      ),
    );
    await _frames(t);
    await _match(t, 'practice_success');
  });

  test('object pictures come from the shared list', () {
    expect(testObjects().find('apple'), isA<RecoveryObject>());
  });
}
