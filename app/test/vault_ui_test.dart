// ADDENDUM Z phone UI: the app-level holder, the "off means off" rule at the
// HTTP level, the indicator, the notification for long uploads, ask before
// send, revoked handling, the old-data offer, restore, devices, and the
// screens (setup wizard, Data activity, restore, devices). Fake transport /
// key storage / native side; no real network.
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gymbuddy/auth.dart';
import 'package:gymbuddy/db.dart';
import 'package:gymbuddy/sync_permissions.dart';
import 'package:gymbuddy/vault/item_codec.dart';
import 'package:gymbuddy/vault/restore.dart';
import 'package:gymbuddy/vault/status.dart';
import 'package:gymbuddy/vault/transport.dart';
import 'package:gymbuddy/vault/vault_store.dart';
import 'package:gymbuddy/vault/vault_sync.dart';
import 'package:gymbuddy/vault_ui/backup_setup.dart';
import 'package:gymbuddy/vault_ui/data_activity.dart';
import 'package:gymbuddy/vault_ui/devices_screen.dart';
import 'package:gymbuddy/vault_ui/prove_it.dart';
import 'package:gymbuddy/vault_ui/restore_flow.dart';
import 'package:gymbuddy/vault_ui/vault_holder.dart';
import 'package:gymbuddy/vault_ui/vault_indicator.dart';
import 'package:gymbuddy/vault_ui/vault_widgets.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'test_support.dart';
import 'vault_fakes.dart';

/// [home] over an empty first route, so the page can pop itself.
Widget _app(Widget home) => MaterialApp(
  onGenerateRoute: (_) => MaterialPageRoute<void>(builder: (_) => const SizedBox()),
  onGenerateInitialRoutes: (_) => [
    MaterialPageRoute<void>(builder: (_) => const Scaffold(body: SizedBox.expand())),
    MaterialPageRoute<void>(builder: (_) => home),
  ],
);

/// A phone-sized screen (360 x 800 logical).
void _phone(WidgetTester t) {
  t.view.physicalSize = const Size(1080, 2400);
  t.view.devicePixelRatio = 3;
  addTearDown(t.view.reset);
}

/// Real I/O inside widget tests.
Future<T> _io<T>(WidgetTester t, Future<T> Function() f) async => (await t.runAsync(f)) as T;

void main() {
  setUpAll(() => databaseFactory = databaseFactoryFfi);
  setUp(() => SharedPreferences.setMockInitialValues({}));

  group('off means off (no /api/vault call)', () {
    test('backup never set up: start, backup now, app resume and the restore check of an offline login make no vault request', () async {
      final urls = <String>[];
      final client = MockClient((r) async {
        urls.add(r.url.path);
        return http.Response('{}', 200);
      });
      final rig = await makeRig();
      await rig.seed();
      final http0 = HttpVaultTransport(baseUrl: 'http://10.0.0.2:8000', headers: () async => {'Authorization': 'Bearer t'}, client: client);
      final h = VaultHolder(transport: () => http0, database: () async => rig.db, native: rig.native, bip39: () async => testBip());
      await h.start();
      expect(await h.backupNow(), isNull);
      h.didChangeAppLifecycleState(AppLifecycleState.resumed);
      await Future<void>.delayed(const Duration(milliseconds: 50));
      Session.offline = true;
      expect(await h.shouldOfferRestore(), isFalse);
      expect(h.status.value.state, VaultState.off);
      expect(urls.where((u) => u.startsWith('/api/vault')), isEmpty);
      expect(urls, isEmpty);
      h.dispose();
    });

    test('turned off after being on: nothing more is sent', () async {
      final rig = await makeRig();
      await rig.seed();
      await rig.enable();
      await rig.holder.backupNow();
      expect(rig.server.of('putItems'), isNotEmpty);
      final before = rig.server.requests.length;
      await (await rig.holder.sync())!.disable();
      await rig.holder.backupNow();
      rig.holder.didChangeAppLifecycleState(AppLifecycleState.resumed);
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(rig.server.requests.length, before);
      expect(rig.holder.status.value.state, VaultState.off);
    });

    test('backup on: uploads carry no readable marker and the status turns green', () async {
      final rig = await makeRig(clock: () => DateTime.utc(2026, 10, 22, 5, 2));
      await rig.seed();
      await rig.enable();
      final r = await rig.holder.backupNow();
      expect(r!.pushed, 4);
      expect(latin1.decode(rig.server.everythingSent, allowInvalid: true).contains(uiMarker), isFalse);
      expect(rig.holder.status.value.state, VaultState.idle);
      expect(rig.holder.status.value.lastBackupAt, DateTime.utc(2026, 10, 22, 5, 2));
    });
  });

  group('old readable sync', () {
    test('vaulted categories are taken out of the old sync; feedback is not a category', () {
      const s = VaultSettings(userId: 'u', enabled: true, categories: {VaultCategory.workouts, VaultCategory.places, VaultCategory.notes});
      expect(vaultedOldCategories(s), {syncWorkouts, syncGyms, syncMachines, syncNotes});
      expect(vaultedOldCategories(const VaultSettings(userId: 'u', categories: {VaultCategory.workouts})), isEmpty);
      expect(oldSyncToVault.keys, isNot(contains(syncProductsShare)));
      final all = VaultSettings(userId: 'u', enabled: true, categories: VaultCategory.values.toSet());
      expect(vaultedOldCategories(all), {for (final c in syncCategories) if (c != syncProductsShare) c});
    });

    test('vaultedOldCategoriesNow reads the signed-in user\'s backup settings', () async {
      Scope.uid = 'u9';
      expect(await vaultedOldCategoriesNow(), isEmpty);
      final db = await NotesDb.instance.db;
      await VaultStore(db, 'u9').update({'enabled': 1, 'categories': VaultStore.encodeCategories([VaultCategory.food])});
      expect(await vaultedOldCategoriesNow(), {syncFood});
      Scope.uid = '';
      expect(await vaultedOldCategoriesNow(), isEmpty);
    });
  });

  group('holder', () {
    test('a send longer than the threshold shows the ongoing notification, and it goes away after', () async {
      final gated = GatedTransport();
      final rig = await makeRig(server: gated, notifyAfter: const Duration(milliseconds: 40));
      await rig.seed();
      await rig.enable();
      final run = rig.holder.backupNow();
      await gated.entered.future;
      expect(rig.holder.status.value.state, VaultState.sending);
      expect(rig.native.notification, isFalse, reason: 'not before the threshold');
      await Future<void>.delayed(const Duration(milliseconds: 120));
      expect(rig.native.notification, isTrue);
      gated.gate.complete();
      await run;
      expect(rig.native.notification, isFalse);
      expect(rig.native.calls, ['notification:true', 'notification:false']);
    });

    test('a short send shows no notification', () async {
      final rig = await makeRig(notifyAfter: const Duration(seconds: 5));
      await rig.seed();
      await rig.enable();
      await rig.holder.backupNow();
      expect(rig.native.calls, isEmpty);
    });

    test('ask before each send: no UI or Not now sends nothing; Send sends', () async {
      final rig = await makeRig();
      await rig.seed();
      await rig.enable();
      await (await rig.holder.sync())!.setAskBeforeSend(true);
      await rig.holder.backupNow(); // no UI attached (app in the background)
      expect(rig.server.of('putItems'), isEmpty);
      SendPlan? seen;
      rig.holder.askUi = (p) async {
        seen = p;
        return false;
      };
      await rig.holder.backupNow();
      expect(rig.server.of('putItems'), isEmpty);
      expect(rig.holder.status.value.pause, PauseReason.askDeclined);
      expect(seen!.items, 4);
      expect(seen!.host, 'gym.example.net');
      await (await rig.holder.sync())!.refreshStatus();
      rig.holder.askUi = (p) async => true;
      await rig.holder.backupNow();
      expect(rig.server.of('putItems'), isNotEmpty);
    });

    test('401 device_revoked: status revoked, onRevoked fires once, local data stays', () async {
      final rig = await makeRig();
      await rig.seed();
      await rig.enable();
      var fired = 0;
      rig.holder.onRevoked = () => fired++;
      rig.server.alwaysFail = const VaultTransportException(VaultErrorKind.revoked, 'signed out', status: 401);
      await rig.holder.backupNow();
      await rig.holder.backupNow();
      expect(rig.holder.status.value.state, VaultState.revoked);
      expect(fired, 1);
      expect((await rig.db.query('workouts')).length, 2);
      // Log in again: the mark is lifted locally, backup resumes and merges.
      rig.server.alwaysFail = null;
      await rig.holder.afterLogin();
      expect((await (await rig.holder.sync())!.store.settings()).revoked, isFalse);
      await rig.holder.backupNow();
      expect(rig.holder.status.value.state, VaultState.idle);
    });

    test('Session.revoked ends the session and calls the revoked screen, not the login page', () async {
      Session.user = const AppUser('u1', 'sam');
      Session.token = 'tok';
      String? signedOut;
      var revoked = 0;
      Session.onSignedOut = (r) => signedOut = r;
      Session.onRevoked = () => revoked++;
      addTearDown(() {
        Session.onSignedOut = null;
        Session.onRevoked = null;
      });
      await Session.revoked();
      expect(revoked, 1);
      expect(signedOut, isNull);
      expect(Session.user, isNull);
      expect(Scope.uid, '');
    });

    test('old readable data: offered once after the first completed backup (if the old sync was used), never automatic', () async {
      SharedPreferences.setMockInitialValues({'last_sync_u1': '2026-10-01T00:00:00Z'});
      final rig = await makeRig(clock: () => DateTime.utc(2026, 10, 22, 5));
      await rig.seed();
      expect(rig.holder.oldDataOffer.value, isFalse);
      await rig.enable();
      expect(rig.holder.oldDataOffer.value, isFalse, reason: 'not before a backup completed');
      await rig.holder.backupNow();
      expect(rig.holder.oldDataOffer.value, isTrue);
      expect(rig.server.of('purge'), isEmpty);
      await rig.holder.settleOldDataOffer('dismissed');
      await rig.holder.backupNow();
      expect(rig.holder.oldDataOffer.value, isFalse);
    });

    test('no old sync ever ran: no offer', () async {
      final rig = await makeRig(clock: () => DateTime.utc(2026, 10, 22, 5));
      await rig.seed();
      await rig.enable();
      await rig.holder.backupNow();
      expect(rig.holder.oldDataOffer.value, isFalse);
    });

    test('device name is kept locally after login', () async {
      final rig = await makeRig();
      rig.native.name = 'Pixel 8';
      await rig.holder.afterLogin();
      expect((await (await rig.holder.sync())!.store.settings()).deviceName, 'Pixel 8');
    });
  });

  group('restore', () {
    Future<FakeVaultTransport> serverWithBackup() async {
      final old = await makeRig(clock: () => DateTime.utc(2026, 10, 20));
      await old.seed();
      await old.enable();
      await old.holder.backupNow();
      old.holder.dispose();
      return old.server;
    }

    test('new phone: offered after an online login, wrong words rejected, 5 tries lock for a minute, right words restore every row', () async {
      final server = await serverWithBackup();
      final rig = await makeRig(server: server);
      Session.offline = false;
      final before = server.requests.length;
      expect(await rig.holder.shouldOfferRestore(), isTrue);
      final log = await (await rig.holder.sync())!.store.activity();
      expect(log.single.kind, 'check');
      expect([for (final r in server.requests.skip(before)) r.op], ['stats'], reason: 'the check only reads counts');

      final typo = [...fixedWords()]..[3] = 'qqqq';
      var r = await rig.holder.restore(typo);
      expect(r.failure, RestoreFailure.badPhrase);
      expect(r.phraseError!.wordIndex, 3);
      r = await rig.holder.restore(otherWords());
      expect(r.failure, RestoreFailure.wrongPhrase);
      expect(await (await rig.holder.sync())!.keyManager.hasKey('u1'), isFalse, reason: 'a wrong key is never stored');
      for (var i = 0; i < 3; i++) {
        r = await rig.holder.restore(otherWords());
      }
      expect(r.retryAt, isNotNull);
      r = await rig.holder.restore(fixedWords());
      expect(r.failure, RestoreFailure.locked);

      final fresh = await makeRig(server: server);
      r = await fresh.holder.restore(fixedWords());
      expect(r.ok, isTrue);
      expect(r.rows, 4);
      expect((await fresh.db.query('workouts', where: 'user_id = ?', whereArgs: ['u1'])).length, 2);
      expect(fresh.holder.status.value.state, VaultState.idle);
      expect(await fresh.holder.shouldOfferRestore(), isFalse, reason: 'this phone has the key now');
    });

    test('no restore offer on an offline login or when the server has nothing', () async {
      final rig = await makeRig();
      Session.offline = true;
      expect(await rig.holder.shouldOfferRestore(), isFalse);
      expect(rig.server.requests, isEmpty);
      Session.offline = false;
      expect(await rig.holder.shouldOfferRestore(), isFalse);
    });
  });

  group('indicator', () {
    final now = DateTime(2026, 10, 22, 18);
    test('the five states (and revoked) in plain words', () {
      expect(indicatorText(const VaultStatus.off(), now), 'Nothing leaves this phone');
      expect(indicatorText(VaultStatus.idle(lastBackupAt: DateTime(2026, 10, 22, 10, 32)), now), 'Backed up 10:32');
      expect(indicatorText(VaultStatus.idle(lastBackupAt: DateTime(2026, 10, 21, 10, 32)), now), 'Backed up 21 Oct');
      expect(indicatorText(const VaultStatus.sending(done: 12, total: 40), now), 'Sending 12 of 40 (encrypted)');
      expect(indicatorText(const VaultStatus.paused(PauseReason.noWifi), now), 'Paused: no Wi-Fi');
      expect(indicatorText(const VaultStatus.paused(PauseReason.user), now), 'Paused by you');
      expect(indicatorText(const VaultStatus.error(ErrorReason.server), now), startsWith('Not backed up'));
      expect(indicatorText(const VaultStatus.revoked(), now), startsWith('Signed out'));
    });

    testWidgets('tapping it opens the Data activity screen', (t) async {
      _phone(t);
      final rig = await _io(t, () => makeRig());
      await t.pumpWidget(
        _app(
          Builder(
            builder: (c) => Scaffold(
              body: VaultIndicator(
                status: const VaultStatus.off(),
                onTap: () => Navigator.of(c).push(MaterialPageRoute(builder: (_) => DataActivityScreen(holder: rig.holder))),
              ),
            ),
          ),
        ),
      );
      expect(find.text('Nothing leaves this phone'), findsOneWidget);
      await t.tap(find.byKey(const ValueKey('vault-indicator')));
      await settleReal(t, done: () => find.byKey(const ValueKey('setup-backup')).evaluate().isNotEmpty);
      expect(find.text('Data activity'), findsOneWidget);
      await t.scrollUntilVisible(find.byKey(const ValueKey('log-empty')), 300, scrollable: find.byType(Scrollable).first);
    });
  });

  group('setup wizard', () {
    testWidgets('explain -> counts -> PIN + object -> practice -> optional 24 words (screenshots blocked) -> quiz -> on', (t) async {
      _phone(t);
      final rig = await _io(t, () async {
        final r = await makeRig();
        await r.seed();
        return r;
      });
      await t.pumpWidget(_app(BackupSetupScreen(holder: rig.holder)));
      await settleReal(t);
      expect(find.byKey(const ValueKey('encryption-diagram')), findsOneWidget);
      await t.scrollUntilVisible(find.byKey(const ValueKey('red-warning')), 300, scrollable: find.byType(Scrollable).first);
      await t.tap(find.byKey(const ValueKey('setup-next')));
      await settleReal(t, done: () => find.text('2 workouts').evaluate().isNotEmpty);
      expect(find.text('1 note'), findsOneWidget);
      expect(find.text('1 session'), findsOneWidget);
      expect(rig.native.secure, isFalse);
      await t.tap(find.byKey(const ValueKey('setup-next')));
      await settleReal(t, done: () => find.byKey(const ValueKey('object-card')).evaluate().isNotEmpty);
      expect(rig.native.secure, isTrue, reason: 'FLAG_SECURE while the PIN and object are visible');
      await chooseAndPractise(t, '482915');
      expect(find.byKey(const ValueKey('setup-step-turnOn')), findsOneWidget);
      expect(rig.native.secure, isFalse);
      // The words are optional, behind one button.
      await t.scrollUntilVisible(find.byKey(const ValueKey('setup-add-words')), 200, scrollable: find.byType(Scrollable).first);
      await t.tap(find.byKey(const ValueKey('setup-add-words')));
      await settleReal(t, done: () => find.byKey(const ValueKey('phrase-grid')).evaluate().isNotEmpty);
      expect(rig.native.secure, isTrue, reason: 'FLAG_SECURE while the words are visible');
      final words = [for (var i = 0; i < 24; i++) (t.widget<Text>(find.byKey(ValueKey('phrase-word-$i')))).data!];
      expect(words.toSet().length, greaterThan(15));
      expect(find.byType(SelectableText), findsNothing, reason: 'no copy by default');
      expect(find.text('I wrote it down'), findsOneWidget);
      await t.tap(find.byKey(const ValueKey('setup-next')));
      await t.pump();
      // Quiz: wrong first, then right.
      final labels = [for (var i = 0; i < 3; i++) t.widget<TextField>(find.byKey(ValueKey('quiz-$i'))).decoration!.labelText!];
      final pos = [for (final l in labels) int.parse(l.split(' ').last) - 1];
      for (var i = 0; i < 3; i++) {
        await t.enterText(find.byKey(ValueKey('quiz-$i')), 'abandon');
      }
      await t.pump();
      await t.tap(find.byKey(const ValueKey('setup-next')));
      await t.pump();
      expect(find.byKey(const ValueKey('quiz-error')), findsOneWidget);
      for (var i = 0; i < 3; i++) {
        await t.enterText(find.byKey(ValueKey('quiz-$i')), ' ${words[pos[i]].toUpperCase()} ');
      }
      await t.pump();
      await t.tap(find.byKey(const ValueKey('setup-next')));
      await t.pump();
      expect(find.byKey(const ValueKey('setup-step-turnOn')), findsOneWidget);
      expect(rig.native.secure, isFalse);
      expect(find.text('Recovery words: added (maximum security).'), findsOneWidget);
      expect(rig.native.keyStorage.writes, 0, reason: 'nothing stored before Turn on');
      await t.tap(find.byKey(const ValueKey('setup-next')));
      await settleReal(t, done: () => rig.server.of('putItems').isNotEmpty);
      expect(rig.native.keyStorage.writes, 2, reason: 'the key and the local PIN verifier');
      expect(rig.recovery.calls, ['put']);
      final s = await _io(t, () async => (await rig.holder.sync())!.store.settings());
      expect(s.enabled, isTrue);
      expect(s.mediaEnabled, isFalse, reason: 'media is off by default');
      expect(s.wifiOnly, isTrue);
      expect(rig.holder.recoveryState.value.line, 'Recovery: PIN + object set, recovery words saved');
      await settleReal(t, done: () => rig.holder.status.value.state == VaultState.idle);
      expect(find.byType(BackupSetupScreen), findsNothing);
    });

    testWidgets('leaving the PIN or phrase screen clears FLAG_SECURE', (t) async {
      _phone(t);
      final rig = await _io(t, () async {
        final r = await makeRig();
        await r.seed();
        return r;
      });
      await t.pumpWidget(_app(BackupSetupScreen(holder: rig.holder, counts: const {VaultCategory.workouts: 2})));
      await settleReal(t);
      await t.tap(find.byKey(const ValueKey('setup-next')));
      await settleReal(t);
      await t.tap(find.byKey(const ValueKey('setup-next')));
      await settleReal(t, done: () => find.byKey(const ValueKey('object-card')).evaluate().isNotEmpty);
      expect(rig.native.secure, isTrue);
      await t.pumpWidget(const SizedBox());
      expect(rig.native.secure, isFalse);
      await t.pumpWidget(_app(BackupSetupScreen(holder: rig.holder, initial: SetupStep.phrase, counts: const {})));
      await settleReal(t, done: () => find.byKey(const ValueKey('phrase-grid')).evaluate().isNotEmpty);
      expect(rig.native.secure, isTrue);
      await t.pumpWidget(const SizedBox());
      expect(rig.native.secure, isFalse);
    });
  });

  group('data activity', () {
    testWidgets('log, ask-before-send switch, pause, prove it, old data offer with confirm', (t) async {
      _phone(t);
      SharedPreferences.setMockInitialValues({'last_sync_u1': '2026-10-01T00:00:00Z'});
      final rig = await _io(t, () async {
        final r = await makeRig(clock: () => DateTime.utc(2026, 10, 22, 5));
        await r.seed();
        await r.enable();
        await r.holder.backupNow();
        return r;
      });
      var purges = 0;
      await t.pumpWidget(
        _app(
          DataActivityScreen(
            holder: rig.holder,
            purgeOld: () async {
              purges++;
              return {'workouts': 2};
            },
          ),
        ),
      );
      await settleReal(t, done: () => find.byKey(const ValueKey('backup-now')).evaluate().isNotEmpty);
      await t.scrollUntilVisible(find.text('Received - ok'), 300, scrollable: find.byType(Scrollable).first);
      expect(find.textContaining('to gym.example.net'), findsWidgets);
      await t.scrollUntilVisible(find.byKey(const ValueKey('old-data-offer')), -300, scrollable: find.byType(Scrollable).first);
      // Old readable data: cancel deletes nothing; confirm deletes once.
      expect(find.byKey(const ValueKey('old-data-offer')), findsOneWidget);
      await t.ensureVisible(find.byKey(const ValueKey('old-delete')));
      await t.pumpAndSettle();
      await t.tap(find.byKey(const ValueKey('old-delete')));
      await t.pumpAndSettle();
      await t.tap(find.byKey(const ValueKey('old-cancel')));
      await t.pumpAndSettle();
      expect(purges, 0);
      await t.tap(find.byKey(const ValueKey('old-delete')));
      await t.pumpAndSettle();
      await t.tap(find.byKey(const ValueKey('old-confirm')));
      await settleReal(t, done: () => purges == 1 && !rig.holder.oldDataOffer.value);
      await t.pump();
      expect(find.byKey(const ValueKey('old-data-offer')), findsNothing);
      // Ask before each send.
      await t.ensureVisible(find.byKey(const ValueKey('ask-before-send-switch')));
      await t.pumpAndSettle();
      await t.tap(find.byKey(const ValueKey('ask-before-send-switch')));
      await settleReal(t, done: () => t.widget<SwitchListTile>(find.byKey(const ValueKey('ask-before-send-switch'))).value);
      // Pause.
      await t.tap(find.byKey(const ValueKey('pause-button')));
      await settleReal(t, done: () => rig.holder.status.value.state == VaultState.paused && find.text('Resume backup').evaluate().isNotEmpty);
      expect(t.widget<FilledButton>(find.byKey(const ValueKey('backup-now'))).onPressed, isNull);
      // Prove it.
      await t.scrollUntilVisible(find.byKey(const ValueKey('prove-it-tile')), 200, scrollable: find.byType(Scrollable).first);
      await t.pump();
      await t.tap(find.byKey(const ValueKey('prove-it-tile')));
      await settleReal(t, done: () => find.byKey(const ValueKey('prove-readable')).evaluate().isNotEmpty);
      expect(find.textContaining('Legs'), findsWidgets, reason: 'readable side shows the real item');
      await t.scrollUntilVisible(find.byKey(const ValueKey('prove-probe')), 300, scrollable: find.byType(Scrollable).last);
      expect(find.textContaining('not found'), findsOneWidget);
    });

    test('prove it: the server side never contains the readable text', () async {
      final rig = await makeRig();
      await rig.seed();
      await rig.enable();
      final p = (await makeProof(rig.holder))!;
      // The newest workout ("Legs", 21 Oct) is the sample.
      expect(p.readable, contains('Legs'));
      expect(p.wire, isNot(contains('Legs')));
      expect(p.wire, isNot(contains('workout')));
      expect(p.probe, '2026-10-21');
      expect(p.probeFound, isFalse);
    });

    testWidgets('the ask-before-send sheet: Not now / Send', (t) async {
      _phone(t);
      bool? answer;
      const plan = SendPlan(items: 14, counts: {'workouts': 12, 'notes': 2}, mediaFiles: 0, host: 'gym.example.net');
      await t.pumpWidget(
        _app(Builder(builder: (c) => Scaffold(body: Center(child: TextButton(onPressed: () async => answer = await showAskBeforeSendSheet(c, plan, address: 'https://gym.example.net'), child: const Text('go')))))),
      );
      await t.tap(find.text('go'));
      await t.pumpAndSettle();
      expect(find.text('About to send 14 items (encrypted)'), findsOneWidget);
      expect(find.text('To https://gym.example.net'), findsOneWidget);
      await t.tap(find.byKey(const ValueKey('ask-not-now')));
      await t.pumpAndSettle();
      expect(answer, isFalse);
      await t.tap(find.text('go'));
      await t.pumpAndSettle();
      await t.tap(find.byKey(const ValueKey('ask-send')));
      await t.pumpAndSettle();
      expect(answer, isTrue);
    });
  });

  group('restore screen', () {
    testWidgets('word by word with suggestions and a typo hint, then progress and the summary', (t) async {
      _phone(t);
      final server = await _io(t, () async {
        final old = await makeRig();
        await old.seed();
        await old.enable();
        await old.holder.backupNow();
        old.holder.dispose();
        return old.server;
      });
      final rig = await _io(t, () => makeRig(server: server));
      await t.pumpWidget(_app(RestoreScreen(holder: rig.holder)));
      await settleReal(t);
      expect(rig.native.secure, isTrue);
      final words = fixedWords();
      // A typo: hint, and Next refuses it.
      await t.enterText(find.byKey(const ValueKey('restore-field')), 'zzqx');
      await t.pump();
      expect(find.text('Not in the word list'), findsOneWidget);
      await t.tap(find.byKey(const ValueKey('restore-next')));
      await t.pump();
      expect(find.byKey(const ValueKey('restore-error')), findsOneWidget);
      // Autocomplete: type a prefix, tap the suggestion.
      final w0 = words[0];
      await t.enterText(find.byKey(const ValueKey('restore-field')), w0.substring(0, w0.length < 4 ? w0.length : 4));
      await t.pump();
      await t.tap(find.byKey(ValueKey('suggest-$w0')));
      await t.pump();
      expect(find.text('Word 2 of 24'), findsOneWidget);
      // The rest pasted at once.
      await t.enterText(find.byKey(const ValueKey('restore-field')), words.sublist(1).join(' '));
      await t.pump();
      expect(find.text('24 entered'), findsOneWidget);
      await t.tap(find.byKey(const ValueKey('restore-check')));
      await settleReal(t, done: () => find.byKey(const ValueKey('restore-summary')).evaluate().isNotEmpty);
      expect(find.text('4 items restored (5 received).'), findsOneWidget);
      expect((await _io(t, () => rig.db.query('notes'))).single['body'], 'Easy on the press $uiMarker');
      await t.pumpWidget(const SizedBox());
      expect(rig.native.secure, isFalse);
    });

    testWidgets('wrong (but well-formed) words: a clear message, nothing stored', (t) async {
      _phone(t);
      final server = await _io(t, () async {
        final old = await makeRig();
        await old.enable();
        await old.holder.backupNow();
        old.holder.dispose();
        return old.server;
      });
      final rig = await _io(t, () => makeRig(server: server));
      await t.pumpWidget(_app(RestoreScreen(holder: rig.holder)));
      await settleReal(t);
      await t.enterText(find.byKey(const ValueKey('restore-field')), otherWords().join(' '));
      await t.pump();
      await t.tap(find.byKey(const ValueKey('restore-check')));
      await settleReal(t, done: () => find.byKey(const ValueKey('restore-error')).evaluate().isNotEmpty);
      expect(find.textContaining('do not open this account'), findsOneWidget);
      expect(rig.native.keyStorage.writes, 0);
    });

    testWidgets('a checksum error points at the words, not the server', (t) async {
      _phone(t);
      final rig = await _io(t, () => makeRig());
      await t.pumpWidget(_app(RestoreScreen(holder: rig.holder)));
      await settleReal(t);
      final w = [...fixedWords()];
      final tmp = w[5];
      w[5] = w[6];
      w[6] = tmp;
      await t.enterText(find.byKey(const ValueKey('restore-field')), w.join(' '));
      await t.pump();
      await t.tap(find.byKey(const ValueKey('restore-check')));
      await t.pump();
      expect(find.textContaining('do not add up'), findsOneWidget);
      expect(rig.server.requests, isEmpty);
    });

    testWidgets('Skip remembers the choice for the banner', (t) async {
      _phone(t);
      final rig = await _io(t, () => makeRig());
      await t.pumpWidget(_app(Builder(builder: (c) => Scaffold(body: TextButton(onPressed: () => Navigator.of(c).push(MaterialPageRoute(builder: (_) => RestoreOfferScreen(holder: rig.holder))), child: const Text('go'))))));
      await t.tap(find.text('go'));
      await t.pumpAndSettle();
      await t.tap(find.byKey(const ValueKey('restore-skip')));
      await settleReal(t, done: () => rig.holder.restoreBanner.value);
      expect((await _io(t, SharedPreferences.getInstance)).getBool('vault_restore_skipped_u1'), isTrue);
    });
  });

  group('devices', () {
    testWidgets('lists this phone first; signing another one out calls the server', (t) async {
      _phone(t);
      final rig = await _io(t, () => makeRig());
      rig.server.deviceList.addAll(const [
        VaultDevice(id: 'd2', name: 'Old Galaxy', lastSeenAt: '2026-10-01T10:00:00Z'),
        VaultDevice(id: 'd1', name: 'Pixel 8', lastSeenAt: '2026-10-22T10:00:00Z', current: true),
      ]);
      await t.pumpWidget(_app(DevicesScreen(holder: rig.holder)));
      await settleReal(t, done: () => find.text('Old Galaxy').evaluate().isNotEmpty);
      expect(t.getTopLeft(find.text('Pixel 8')).dy, lessThan(t.getTopLeft(find.text('Old Galaxy')).dy));
      expect(find.textContaining('This phone'), findsOneWidget);
      await t.tap(find.byKey(const ValueKey('device-signout-d2')));
      await t.pumpAndSettle();
      await t.tap(find.byKey(const ValueKey('device-signout-confirm')));
      await settleReal(t, done: () => find.text('Old Galaxy').evaluate().isEmpty);
      expect(rig.server.of('revokeDevice').single.detail, 'd2');
    });

    testWidgets('the revoked screen offers to log in again', (t) async {
      _phone(t);
      var tapped = 0;
      await t.pumpWidget(_app(RevokedScreen(onLogin: () => tapped++)));
      expect(find.text('This phone was signed out'), findsOneWidget);
      expect(find.textContaining('Your data is still on this phone'), findsOneWidget);
      await t.tap(find.byKey(const ValueKey('revoked-login')));
      expect(tapped, 1);
    });
  });
}
