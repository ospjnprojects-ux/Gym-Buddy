// ADDENDUM Z2 phone UI (0.13.1): PIN + object recovery screens on top of the
// finished logic, with the fake recovery server and the fast test KDF.
// Setup on phone A, restore on phone B with PIN + object only, wrong tries
// (one message, never which part), lock countdown, permanent lock, offline /
// signed out, the practice schedule and its card, 3 wrong -> new PIN, Change
// PIN / object, Add recovery words, the settings entries, the KDF speed test,
// and "backup off makes no calls".
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gymbuddy/vault/crypto.dart';
import 'package:gymbuddy/vault/recovery.dart';
import 'package:gymbuddy/vault/status.dart';
import 'package:gymbuddy/vault_ui/backup_setup.dart';
import 'package:gymbuddy/vault_ui/data_activity.dart';
import 'package:gymbuddy/vault_ui/pin_practice.dart';
import 'package:gymbuddy/vault_ui/pin_restore.dart';
import 'package:gymbuddy/vault_ui/pin_widgets.dart';
import 'package:gymbuddy/vault_ui/restore_flow.dart';
import 'package:gymbuddy/vault_ui/vault_holder.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'recovery_fakes.dart';
import 'test_support.dart';
import 'vault_fakes.dart';

Widget _app(Widget home) => MaterialApp(
  onGenerateRoute: (_) => MaterialPageRoute<void>(builder: (_) => const SizedBox()),
  onGenerateInitialRoutes: (_) => [
    MaterialPageRoute<void>(builder: (_) => const Scaffold(body: SizedBox.expand())),
    MaterialPageRoute<void>(builder: (_) => home),
  ],
);

void _phone(WidgetTester t) {
  t.view.physicalSize = const Size(1080, 2400);
  t.view.devicePixelRatio = 3;
  addTearDown(t.view.reset);
}

Future<T> _io<T>(WidgetTester t, Future<T> Function() f) async => (await t.runAsync(f)) as T;

/// A clock the test moves by hand.
class _Clock {
  DateTime t = DateTime.utc(2026, 10, 23, 9);
  DateTime call() => t;
}

const _pin = '482915';

/// Phone A: backup on with the fixed key, PIN + object set (as the wizard
/// leaves it). Returns the object word.
Future<String> _phoneA(HolderRig a, {String word = 'apple'}) async {
  await a.seed();
  await a.enable();
  final r = await a.holder.setRecovery(pin: _pin, object: word);
  expect(r.ok, isTrue);
  await a.holder.backupNow();
  return word;
}

String _entryError(WidgetTester t) => t.widget<Text>(find.byKey(const ValueKey('entry-error'))).data!;

/// [settleReal], then lets a page transition finish.
Future<void> _settle(WidgetTester t, bool Function() done) async {
  await settleReal(t, done: done);
  await t.pump(const Duration(milliseconds: 600));
}

Future<void> _enterBoth(WidgetTester t, String pin, String word) async {
  await typePin(t, pin);
  await t.enterText(find.byKey(const ValueKey('object-field')), word);
  await t.pump();
  await t.tap(find.byKey(const ValueKey('entry-submit')));
}

void main() {
  setUpAll(() => databaseFactory = databaseFactoryFfi);
  setUp(() => SharedPreferences.setMockInitialValues({}));

  group('pieces', () {
    test('easy PINs are refused, waits read plainly', () {
      for (final p in ['000000', '123456', '987654', '121212']) {
        expect(isTooEasyPin(p), isTrue, reason: p);
      }
      expect(isTooEasyPin(_pin), isFalse);
      expect(formatWait(const Duration(seconds: 60)), '1:00');
      expect(formatWait(const Duration(milliseconds: 41200)), '0:42');
      expect(formatWait(const Duration(hours: 1)), '1 h');
      expect(formatWait(const Duration(hours: 2, minutes: 30)), '2 h 30 min');
    });

    test('a wrong PIN and a wrong object read the same; the text never names a part', () {
      final a = recoveryFailureText(RecoveryFailure.wrongSecret, fails: 1);
      expect(a, startsWith('That PIN and object do not open your backup'));
      for (final f in RecoveryFailure.values) {
        final s = recoveryFailureText(f, fails: 3).toLowerCase();
        expect(s.contains('pin is wrong') || s.contains('object is wrong') || s.contains('wrong pin') || s.contains('wrong object'), isFalse, reason: f.name);
      }
      expect(recoveryFailureText(RecoveryFailure.wrongSecret, fails: 3), contains('2 more tries before a wait'));
    });

    test('the key state line', () {
      expect(const RecoveryState().line, 'Recovery: PIN + object not set');
      expect(const RecoveryState(hasKey: true, pinSet: true).line, 'Recovery: PIN + object set');
      expect(const RecoveryState(hasKey: true, pinSet: true, wordsSaved: true).line, 'Recovery: PIN + object set, recovery words saved');
    });
  });

  group('setup on phone A', () {
    testWidgets('object card (Show another, max 5), PIN twice, warning, practice, Turn on uploads only scrambled values', (t) async {
      _phone(t);
      final rig = await _io(t, () async {
        final r = await makeRig();
        await r.seed();
        return r;
      });
      await t.pumpWidget(_app(BackupSetupScreen(holder: rig.holder, counts: const {}, objectRandom: VaultRandom(Random(3)))));
      await settleReal(t);
      await t.tap(find.byKey(const ValueKey('setup-next')));
      await settleReal(t);
      await t.tap(find.byKey(const ValueKey('setup-next')));
      await settleReal(t, done: () => find.byKey(const ValueKey('object-card')).evaluate().isNotEmpty);
      expect(find.text('Step 3 of 5'), findsOneWidget);
      expect(rig.native.secure, isTrue);
      expect(find.byType(TextField), findsNothing, reason: 'a custom pad: no text field, no autofill');

      // Show another: five times, never a repeat, then no more.
      final seen = {shownObject(t)};
      for (var i = 0; i < 5; i++) {
        await t.tap(find.byKey(const ValueKey('object-reroll')));
        await t.pump();
        seen.add(shownObject(t));
      }
      expect(seen.length, 6);
      expect(find.text('No more changes: this is your object'), findsOneWidget);
      expect(t.widget<TextButton>(find.byKey(const ValueKey('object-reroll'))).onPressed, isNull);
      final word = shownObject(t);

      // An easy PIN is refused; two different PINs start over; backspace works.
      await typePin(t, '111111');
      expect(find.byKey(const ValueKey('pin-error')), findsOneWidget);
      await typePin(t, '48291');
      await t.tap(find.byKey(const ValueKey('pin-backspace')));
      await t.pump();
      await typePin(t, '15');
      expect(find.text('Enter the same PIN again'), findsOneWidget);
      await typePin(t, '482916');
      expect(find.textContaining('not the same'), findsOneWidget);
      expect(find.text('Choose a 6-digit PIN'), findsOneWidget);

      // The real choice + the practice right away (wrong first).
      await typePin(t, _pin);
      await typePin(t, _pin);
      expect(find.byKey(const ValueKey('recovery-warning')), findsOneWidget);
      expect(find.textContaining('you need BOTH this PIN and this object'), findsOneWidget);
      expect(find.textContaining('a lot of computing time'), findsOneWidget);
      await t.tap(find.byKey(const ValueKey('pin-done-next')));
      await t.pump();
      expect(find.byKey(const ValueKey('setup-step-practice')), findsOneWidget);
      expect(find.text(word), findsNothing, reason: 'practice does not show the object');
      await _enterBoth(t, _pin, otherObject(word));
      await t.pump();
      await t.pump();
      expect(_entryError(t), contains('does not match'));
      await _enterBoth(t, _pin, word);
      await t.pump();
      await t.pump();
      expect(find.byKey(const ValueKey('practice-success')), findsOneWidget);
      await t.tap(find.byKey(const ValueKey('setup-next')));
      await t.pump();
      expect(rig.recovery.calls, isEmpty, reason: 'nothing sent before Turn on');

      await t.tap(find.byKey(const ValueKey('setup-next')));
      await t.pump();
      await settleReal(t, done: () => find.byType(BackupSetupScreen).evaluate().isEmpty);
      expect(rig.recovery.calls, ['put']);
      expect(rig.holder.recoveryState.value.line, 'Recovery: PIN + object set');
      expect(await _io(t, () async => (await rig.holder.recovery())!.checkLocal(pin: _pin, object: word)), isTrue);
      expect(rig.practice.data['u1']!.nextDueMs, isNotNull, reason: 'the practice schedule started');
      await settleReal(t, done: () => rig.holder.status.value.state == VaultState.idle);

      // Neither the PIN nor the object went over the wire or into prefs.
      final wire = latin1.decode([for (final b in rig.recovery.wire) ...b], allowInvalid: true);
      expect(wire.contains(_pin), isFalse);
      expect(wire.contains(word), isFalse);
      final prefs = await _io(t, SharedPreferences.getInstance);
      final all = [for (final k in prefs.getKeys()) '$k=${prefs.get(k)}'].join('|');
      expect(all.contains(_pin) || all.contains(word), isFalse);
    });

    testWidgets('Turn on while the server is unreachable: nothing turned on, one clear line, try again works', (t) async {
      _phone(t);
      final rig = await _io(t, () async {
        final r = await makeRig();
        await r.seed();
        return r;
      });
      await t.pumpWidget(_app(BackupSetupScreen(holder: rig.holder, counts: const {}, objectRandom: VaultRandom(Random(4)))));
      await settleReal(t);
      await t.tap(find.byKey(const ValueKey('setup-next')));
      await settleReal(t);
      await t.tap(find.byKey(const ValueKey('setup-next')));
      await settleReal(t, done: () => find.byKey(const ValueKey('object-card')).evaluate().isNotEmpty);
      await chooseAndPractise(t, _pin);
      rig.recovery.failNext = const RecoveryTransportException(RecoveryErrorKind.offline);
      await t.tap(find.byKey(const ValueKey('setup-next')));
      await settleReal(t, done: () => find.byKey(const ValueKey('setup-error')).evaluate().isNotEmpty);
      expect(find.textContaining('Could not reach your server'), findsOneWidget);
      expect((await _io(t, () async => (await rig.holder.sync())!.store.settings())).enabled, isFalse);
      await t.tap(find.byKey(const ValueKey('setup-next')));
      await settleReal(t, done: () => find.byType(BackupSetupScreen).evaluate().isEmpty);
      expect((await _io(t, () async => (await rig.holder.sync())!.store.settings())).enabled, isTrue);
      expect(rig.recovery.authHash, isNotNull);
      await settleReal(t, done: () => rig.holder.status.value.state == VaultState.idle);
    });
  });

  group('restore on phone B', () {
    testWidgets('offer -> PIN + object -> wrong tries (one message) -> right -> every row is back', (t) async {
      _phone(t);
      final clock = _Clock();
      final rec = FakeRecoveryServer(clock.call);
      final (server, word) = await _io(t, () async {
        final a = await makeRig(recovery: rec, clock: clock.call);
        final w = await _phoneA(a);
        a.holder.dispose();
        return (a.server, w);
      });
      final b = await _io(t, () => makeRig(server: server, recovery: rec, clock: clock.call));
      await t.pumpWidget(_app(RestoreOfferScreen(holder: b.holder)));
      expect(find.text('I have recovery words'), findsOneWidget);
      await t.tap(find.byKey(const ValueKey('restore-start')));
      await settleReal(t, done: () => find.byKey(const ValueKey('pin-restore')).evaluate().isNotEmpty && rec.calls.contains('status'));
      expect(b.native.secure, isTrue);

      // Wrong PIN, then wrong object: the same message, never which part.
      await _enterBoth(t, '111222', word);
      await settleReal(t, done: () => find.byKey(const ValueKey('entry-error')).evaluate().isNotEmpty);
      final m1 = _entryError(t);
      await _enterBoth(t, _pin, otherObject(word));
      await settleReal(t, done: () => rec.fails == 2 && find.byKey(const ValueKey('entry-error')).evaluate().isNotEmpty);
      final m2 = _entryError(t);
      expect(m1, startsWith('That PIN and object do not open your backup'));
      expect(m2, startsWith('That PIN and object do not open your backup'));
      expect(b.native.keyStorage.writes, 0, reason: 'a wrong try stores nothing');

      // Right: progress, then the summary.
      await _enterBoth(t, _pin, word);
      await settleReal(t, done: () => find.byKey(const ValueKey('restore-summary')).evaluate().isNotEmpty);
      expect(find.text('4 items restored (5 received).'), findsOneWidget);
      expect((await _io(t, () => b.db.query('notes'))).single['body'], 'Easy on the press $uiMarker');
      expect(b.holder.status.value.state, VaultState.idle);
      expect(b.holder.recoveryState.value.pinSet, isTrue, reason: 'phone B can practise now');
      expect(b.practice.data['u1']!.nextDueMs, isNotNull);
      await t.tap(find.byKey(const ValueKey('restore-done')));
      await t.pumpAndSettle();
      await t.pumpWidget(const SizedBox());
      expect(b.native.secure, isFalse);
    });

    testWidgets('5th wrong try: live countdown, pad locked until it ends; permanent lock asks for the owner', (t) async {
      _phone(t);
      final clock = _Clock();
      final rec = FakeRecoveryServer(clock.call);
      final (server, word) = await _io(t, () async {
        final a = await makeRig(recovery: rec, clock: clock.call);
        final w = await _phoneA(a);
        a.holder.dispose();
        return (a.server, w);
      });
      rec.fails = 4;
      final b = await _io(t, () => makeRig(server: server, recovery: rec, clock: clock.call));
      await t.pumpWidget(_app(PinRestoreScreen(holder: b.holder)));
      await settleReal(t, done: () => rec.calls.contains('status'));
      await _enterBoth(t, '111222', word);
      await settleReal(t, done: () => find.byKey(const ValueKey('lock-countdown')).evaluate().isNotEmpty);
      expect(t.widget<Text>(find.byKey(const ValueKey('lock-remaining'))).data, '1:00');
      // Locked: the pad does nothing.
      await typePin(t, '1');
      expect(t.widget<PinPad>(find.byType(PinPad)).enabled, isFalse);
      clock.t = clock.t.add(const Duration(seconds: 20));
      await t.pump(const Duration(seconds: 1));
      expect(t.widget<Text>(find.byKey(const ValueKey('lock-remaining'))).data, '0:40');
      clock.t = clock.t.add(const Duration(seconds: 41));
      await t.pump(const Duration(seconds: 1));
      await t.pump();
      expect(find.byKey(const ValueKey('lock-countdown')), findsNothing);
      expect(t.widget<PinPad>(find.byType(PinPad)).enabled, isTrue);

      // Permanent: shown as soon as the screen opens.
      rec.permanent = true;
      await t.pumpWidget(const SizedBox());
      await t.pumpWidget(_app(PinRestoreScreen(holder: b.holder)));
      await settleReal(t, done: () => find.byKey(const ValueKey('lock-permanent')).evaluate().isNotEmpty);
      expect(find.textContaining('Ask the owner to unlock it from the server PC'), findsOneWidget);
      expect(t.widget<PinPad>(find.byType(PinPad)).enabled, isFalse);
      // The owner unlocks: the next visit works.
      rec.adminUnlock();
      final asked = rec.calls.length;
      await t.pumpWidget(const SizedBox());
      await t.pumpWidget(_app(PinRestoreScreen(holder: b.holder)));
      await settleReal(t, done: () => rec.calls.length > asked);
      await t.pump();
      expect(find.byKey(const ValueKey('lock-permanent')), findsNothing);
    });

    testWidgets('offline, signed out and no package each have their own plain line; words path stays', (t) async {
      _phone(t);
      final b = await _io(t, () => makeRig());
      // No package on the server.
      await t.pumpWidget(_app(PinRestoreScreen(holder: b.holder)));
      await settleReal(t, done: () => find.byKey(const ValueKey('entry-error')).evaluate().isNotEmpty);
      expect(find.textContaining('no PIN backup'), findsOneWidget);
      // Offline at the status check.
      b.recovery.failNext = const RecoveryTransportException(RecoveryErrorKind.offline);
      await t.pumpWidget(const SizedBox());
      await t.pumpWidget(_app(PinRestoreScreen(holder: b.holder)));
      await settleReal(t, done: () => find.textContaining('Could not reach your server').evaluate().isNotEmpty);
      // Signed out.
      b.recovery.failNext = const RecoveryTransportException(RecoveryErrorKind.revoked, status: 401);
      await t.pumpWidget(const SizedBox());
      await t.pumpWidget(_app(PinRestoreScreen(holder: b.holder)));
      await settleReal(t, done: () => find.textContaining('signed out').evaluate().isNotEmpty);
      // "I have recovery words" opens the 24-word screen.
      await t.tap(find.byKey(const ValueKey('restore-with-words')));
      await settleReal(t, done: () => find.byKey(const ValueKey('restore-field')).evaluate().isNotEmpty);
    });
  });

  group('practice', () {
    testWidgets('due after a week: the card, Not now hides it for a day, a success sets the next one', (t) async {
      _phone(t);
      final clock = _Clock();
      final rig = await _io(t, () => makeRig(clock: clock.call));
      final word = await _io(t, () => _phoneA(rig));
      expect(rig.holder.practiceDue.value, isFalse);
      await t.pumpWidget(_app(Scaffold(body: Column(children: [PracticeCard(holder: rig.holder)]))));
      expect(find.byKey(const ValueKey('practice-card')), findsNothing);
      clock.t = clock.t.add(const Duration(days: 7));
      await _io(t, rig.holder.refreshRecovery);
      await t.pump();
      expect(find.text('Practise your backup PIN'), findsOneWidget);
      await t.tap(find.byKey(const ValueKey('practice-snooze')));
      await settleReal(t, done: () => !rig.holder.practiceDue.value);
      await t.pump();
      expect(find.byKey(const ValueKey('practice-card')), findsNothing);
      clock.t = clock.t.add(const Duration(days: 1));
      await _io(t, rig.holder.refreshRecovery);
      await t.pump();
      await t.tap(find.byKey(const ValueKey('practice-open')));
      await _settle(t, () => find.byKey(const ValueKey('pin-object-entry')).evaluate().isNotEmpty);
      expect(rig.native.secure, isTrue);
      final before = rig.recovery.calls.length;
      await _enterBoth(t, _pin, word);
      await settleReal(t, done: () => find.byKey(const ValueKey('practice-success')).evaluate().isNotEmpty);
      expect(find.text('Next practice in 7 days.'), findsOneWidget);
      expect(rig.recovery.calls.length, before, reason: 'practice never talks to the server');
      await t.tap(find.byKey(const ValueKey('practice-done')));
      await settleReal(t, done: () => find.byKey(const ValueKey('practice-card')).evaluate().isEmpty);
      expect(rig.holder.practiceDue.value, isFalse);
    });

    testWidgets('3 wrong in a row -> Set a new PIN and object (old ones never shown) -> Change PIN -> old one stops working', (t) async {
      _phone(t);
      final rig = await _io(t, () => makeRig());
      final word = await _io(t, () => _phoneA(rig));
      await t.pumpWidget(_app(PracticeScreen(holder: rig.holder)));
      await settleReal(t, done: () => find.byKey(const ValueKey('pin-object-entry')).evaluate().isNotEmpty);
      await _enterBoth(t, '111222', word);
      await settleReal(t, done: () => find.byKey(const ValueKey('entry-error')).evaluate().isNotEmpty);
      expect(_entryError(t), contains('2 tries left'));
      await _enterBoth(t, _pin, otherObject(word));
      await settleReal(t, done: () => find.textContaining('1 try left').evaluate().isNotEmpty);
      await _enterBoth(t, '111222', otherObject(word));
      await settleReal(t, done: () => find.byKey(const ValueKey('practice-reset-view')).evaluate().isNotEmpty);
      expect(find.text(word), findsNothing);
      expect(find.text(_pin), findsNothing);
      await t.tap(find.byKey(const ValueKey('practice-reset')));
      await _settle(t, () => find.byKey(const ValueKey('object-card')).evaluate().isNotEmpty);
      expect(find.text('Change PIN / object'), findsOneWidget);
      final newWord = shownObject(t);
      await typePin(t, '730146');
      await typePin(t, '730146');
      await t.tap(find.byKey(const ValueKey('pin-done-next')));
      await t.pump();
      final v = rig.recovery.version;
      await _enterBoth(t, '730146', newWord);
      await settleReal(t, done: () => find.byKey(const ValueKey('change-done')).evaluate().isNotEmpty);
      expect(rig.recovery.version, v + 1);
      expect(await _io(t, () async => (await rig.holder.practice())!.offerReset()), isFalse);
      final svc = (await _io(t, () => rig.holder.recovery()))!;
      expect((await _io(t, () => svc.unlockOnNewPhone(pin: _pin, object: word))).failure, RecoveryFailure.wrongSecret);
      expect((await _io(t, () => svc.unlockOnNewPhone(pin: '730146', object: newWord))).ok, isTrue);
    });
  });

  group('settings and data activity', () {
    testWidgets('entries appear with the key; key state line; Add recovery words; KDF speed test', (t) async {
      _phone(t);
      final rig = await _io(t, () => makeRig());
      await t.pumpWidget(_app(Scaffold(body: ListView(children: [RecoverySettingsCard(holder: rig.holder)]))));
      expect(find.byKey(const ValueKey('settings-recovery')), findsNothing, reason: 'no key on this phone yet');
      await _io(t, () => _phoneA(rig));
      await t.pump();
      expect(find.byKey(const ValueKey('settings-recovery')), findsOneWidget);
      expect(find.text('Recovery: PIN + object set'), findsOneWidget);
      expect(find.text('Practice now'), findsOneWidget);
      expect(find.text('Change PIN / object'), findsOneWidget);
      expect(find.text('Add recovery words'), findsOneWidget);

      // Add recovery words: words (screenshots blocked) -> quiz -> saved.
      await t.tap(find.byKey(const ValueKey('recovery-add-words')));
      await _settle(t, () => find.byKey(const ValueKey('phrase-grid')).evaluate().isNotEmpty);
      expect(rig.native.secure, isTrue);
      final words = [for (var i = 0; i < 24; i++) t.widget<Text>(find.byKey(ValueKey('phrase-word-$i'))).data!];
      expect(words, fixedWords());
      await t.tap(find.byKey(const ValueKey('words-next')));
      await t.pump();
      for (var i = 0; i < 3; i++) {
        final label = t.widget<TextField>(find.byKey(ValueKey('words-quiz-$i'))).decoration!.labelText!;
        await t.enterText(find.byKey(ValueKey('words-quiz-$i')), words[int.parse(label.split(' ').last) - 1]);
      }
      await t.pump();
      await t.tap(find.byKey(const ValueKey('words-next')));
      await settleReal(t, done: () => find.byKey(const ValueKey('practice-success')).evaluate().isNotEmpty);
      await t.tap(find.byKey(const ValueKey('words-next')));
      await _settle(t, () => find.text('Recovery: PIN + object set, recovery words saved').evaluate().isNotEmpty);
      expect(find.text('Add recovery words'), findsNothing);
      expect(rig.native.secure, isFalse);

      // Data activity: the same line in the status card, and the speed test.
      await t.pumpWidget(const SizedBox());
      await t.pumpWidget(_app(DataActivityScreen(holder: rig.holder)));
      await settleReal(t, done: () => find.byKey(const ValueKey('backup-now')).evaluate().isNotEmpty);
      expect(find.textContaining('Recovery: PIN + object set, recovery words saved.'), findsOneWidget);
      await t.scrollUntilVisible(find.byKey(const ValueKey('kdf-speed-test')), 300, scrollable: find.byType(Scrollable).first);
      await t.tap(find.byKey(const ValueKey('kdf-speed-test')));
      await settleReal(t, done: () => find.textContaining('One PIN check takes 1.4 s on this phone').evaluate().isNotEmpty);
    });

    test('a phone restored with the 24 words: PIN not set, words saved', () async {
      final a = await makeRig();
      await a.seed();
      await a.enable();
      await a.holder.backupNow();
      final b = await makeRig(server: a.server);
      expect((await b.holder.restore(fixedWords())).ok, isTrue);
      expect(b.holder.recoveryState.value.line, 'Recovery: PIN + object not set, recovery words saved');
      expect(b.holder.practiceDue.value, isFalse);
    });

    test('a 0.13.0 phone (backup on with the words, no PIN yet) reads as words saved', () async {
      final a = await makeRig();
      await a.enable();
      await a.holder.refreshRecovery();
      expect(a.holder.recoveryState.value, isA<RecoveryState>().having((s) => s.line, 'line', 'Recovery: PIN + object not set, recovery words saved'));
    });
  });

  group('backup off makes no calls', () {
    testWidgets('start, backup now, practice state, Data activity: no vault and no recovery request', (t) async {
      _phone(t);
      final rig = await _io(t, () async {
        final r = await makeRig();
        await r.seed();
        return r;
      });
      await _io(t, () async {
        await rig.holder.start();
        await rig.holder.backupNow();
        await rig.holder.refreshRecovery();
      });
      await t.pumpWidget(_app(DataActivityScreen(holder: rig.holder)));
      await settleReal(t, done: () => find.byKey(const ValueKey('setup-backup')).evaluate().isNotEmpty);
      expect(find.text('Restore my backup on this phone'), findsOneWidget);
      expect(rig.server.requests, isEmpty);
      expect(rig.recovery.calls, isEmpty);
      expect(rig.holder.practiceDue.value, isFalse);
    });
  });

  test('the asset list loads through the holder (703 objects)', () async {
    final rig = await makeRig();
    expect((await rig.holder.objectList()).length, testObjects().length);
    expect(File('assets/vault/objects.json').existsSync(), isTrue);
  });
}
