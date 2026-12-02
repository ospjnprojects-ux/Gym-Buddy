// ADDENDUM C2 widget tests: connection -> first run / sign-in / pending -> control panel; level gating in the
// tabs; Access (pairing countdown, approve, switches, sign out) and Audit; a revoked panel goes back to sign-in.
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gymbuddy_server_gui/control_api.dart';
import 'package:gymbuddy_server_gui/main.dart';
import 'package:gymbuddy_server_gui/session.dart';

import 'c2_rig.dart';

void main() {
  testWidgets('THIS PC first run: create the login through the screens, then the panel opens', (t) async {
    await setView(t, Brightness.light);
    final r = PanelRig();
    await t.runAsync(r.session.init);
    await t.pumpWidget(r.app());
    await settle(t);
    expect(find.text('Which server do you want to control?'), findsOneWidget);

    await t.tap(find.byKey(const Key('use-this-pc')));
    await settle(t);
    expect(find.text('Create your server login'), findsOneWidget);

    await t.enterText(find.byKey(const Key('firstrun-name')), 'owner');
    await t.enterText(find.byKey(const Key('firstrun-password')), 'correct horse 1');
    await t.enterText(find.byKey(const Key('firstrun-confirm')), 'correct horse 9');
    await t.tap(find.byKey(const Key('firstrun-submit')));
    await settle(t);
    expect(find.text('The two passwords are not the same.'), findsOneWidget);

    await t.enterText(find.byKey(const Key('firstrun-confirm')), 'correct horse 1');
    await t.tap(find.byKey(const Key('firstrun-submit')));
    await settle(t, 30);
    expect(r.session.stage, PanelStage.ready);
    expect(find.byKey(const Key('account-button')), findsOneWidget);
    expect(find.byKey(const Key('phone-tab')), findsOneWidget, reason: 'THIS PC keeps the Phone (USB) tab');
    expect(find.byKey(const Key('access-tab')), findsOneWidget);
    expect(find.byKey(const Key('audit-tab')), findsOneWidget);
    await t.runAsync(r.controller!.poll);
    await settle(t);
    expect(find.byKey(const Key('stop-button')), findsOneWidget, reason: 'Start/Stop stay on THIS PC');
    // the admin key never travelled to /control, the token never into a log line
    final token = r.store.stored!.token;
    expect(r.logs.join('\n'), isNot(contains(token)));
    expect(r.logs.join('\n'), isNot(contains('correct horse 1')));
  });

  testWidgets('THIS PC server off: Start from the sign-in screen', (t) async {
    await setView(t, Brightness.light);
    final r = PanelRig()..server.up = false;
    r.server.addOperator('owner', 'correct horse 1');
    await t.runAsync(r.session.init);
    await t.pumpWidget(r.app());
    await t.tap(find.byKey(const Key('use-this-pc')));
    await settle(t);
    expect(find.text('The server on this PC is off'), findsOneWidget);
    await t.tap(find.byKey(const Key('local-start')));
    await settle(t);
    expect(find.text('Sign in to the server on this PC'), findsOneWidget);
    expect(find.byKey(const Key('signin-code')), findsNothing, reason: 'THIS PC makes its own pairing code');
  });

  testWidgets('THIS PC wrong password shows a plain message and clears the password', (t) async {
    await setView(t, Brightness.light);
    final r = PanelRig();
    r.server.addOperator('owner', 'correct horse 1');
    await t.runAsync(r.session.init);
    await t.pumpWidget(r.app());
    await t.tap(find.byKey(const Key('use-this-pc')));
    await settle(t);
    await t.enterText(find.byKey(const Key('signin-operator')), 'owner');
    await t.enterText(find.byKey(const Key('signin-password')), 'not the one');
    await t.tap(find.byKey(const Key('signin-submit')));
    await settle(t);
    expect(find.byKey(const Key('panel-error')), findsOneWidget);
    expect(find.textContaining('Wrong login name or password'), findsOneWidget);
    expect(t.widget<TextField>(find.byKey(const Key('signin-password'))).controller!.text, isEmpty);
  });

  testWidgets('ANOTHER SERVER: address, code + login, waiting, approved -> panel without PC-only parts', (t) async {
    await setView(t, Brightness.light);
    final r = PanelRig(kind: 'lan')
      ..server.remoteEnabled = true
      ..server.addOperator('coach', 'correct horse 1');
    await t.runAsync(r.session.init);
    await t.pumpWidget(r.app());
    await t.enterText(find.byKey(const Key('remote-address')), '192.168.1.20');
    await t.tap(find.byKey(const Key('remote-next')));
    await settle(t);
    expect(find.text('Sign in to 192.168.1.20:8000'), findsOneWidget);

    await t.enterText(find.byKey(const Key('signin-code')), r.server.newCode());
    await t.enterText(find.byKey(const Key('signin-operator')), 'coach');
    await t.enterText(find.byKey(const Key('signin-password')), 'correct horse 1');
    await t.tap(find.byKey(const Key('signin-submit')));
    await settle(t);
    expect(find.text('Waiting for approval'), findsOneWidget);
    expect(find.textContaining('gymbuddy devices approve dev1abcd'), findsOneWidget);

    await t.tap(find.byKey(const Key('pending-check')));
    await settle(t);
    expect(find.text('Waiting for approval'), findsOneWidget);

    r.server.approve('dev1abcd');
    await t.tap(find.byKey(const Key('pending-check')));
    await settle(t, 30);
    expect(r.session.stage, PanelStage.ready);
    await t.runAsync(r.controller!.poll);
    await settle(t);
    expect(find.byKey(const Key('phone-tab')), findsNothing, reason: 'Phone (USB) is PC-only');
    expect(find.byKey(const Key('start-button')), findsNothing);
    expect(find.byKey(const Key('stop-button')), findsNothing);
    expect(find.text('Connected'), findsOneWidget);
    expect(r.server.requests.where((x) => x.contains('/admin/')), isEmpty, reason: 'remote never uses the admin key');

    await openTab(t, r, 'products-tab');
    expect(find.byKey(const Key('products-remote')), findsOneWidget);
    await openTab(t, r, 'access-tab');
    expect(find.byKey(const Key('access-remote-note')), findsOneWidget);
    expect(find.text('coach'), findsWidgets);
  });

  testWidgets('ANOTHER SERVER refused while waiting: back to sign-in with the reason', (t) async {
    await setView(t, Brightness.light);
    final r = PanelRig(kind: 'lan')
      ..server.remoteEnabled = true
      ..server.addOperator('coach', 'correct horse 1');
    await t.runAsync(r.session.init);
    await t.pumpWidget(r.app());
    await t.runAsync(() => r.session.chooseRemote('192.168.1.20'));
    await t.runAsync(() => r.session.signIn(operator: 'coach', password: 'correct horse 1', code: r.server.newCode()));
    await settle(t);
    r.server.revoke('dev1abcd');
    await t.tap(find.byKey(const Key('pending-check')));
    await settle(t);
    expect(find.textContaining('refused'), findsOneWidget);
    expect(find.byKey(const Key('signin-submit')), findsOneWidget);
  });

  testWidgets('WATCH level: CONTROL/FULL actions are disabled with a reason; nothing crashes', (t) async {
    await setView(t, Brightness.light);
    final r = PanelRig(kind: 'lan');
    await t.runAsync(() => r.signInRemote(ControlLevel.watch));
    await t.pumpWidget(r.app());
    await settle(t);
    await t.runAsync(r.controller!.poll);
    await settle(t);
    expect(find.text('WATCH'), findsWidgets);

    await openTab(t, r, 'public-tab');
    expect(find.byKey(const Key('public-level')), findsOneWidget);
    expect(find.textContaining('needs CONTROL'), findsOneWidget);

    await openTab(t, r, 'users-tab');
    final backup = find.widgetWithText(FilledButton, 'Back up database');
    expect(backup, findsOneWidget);
    expect(t.widget<FilledButton>(backup).onPressed, isNull);
    final purge = find.byKey(const Key('purge-all-open'));
    expect(t.widget<OutlinedButton>(purge).onPressed, isNull);
    final sent = r.server.calls.where((c) => c.startsWith('POST')).toList();
    expect(sent, isEmpty, reason: 'a WATCH panel sends no change at all');
  });

  testWidgets('CONTROL level: a FULL-only refusal from the server is shown plainly, no crash', (t) async {
    await setView(t, Brightness.light);
    final r = PanelRig(kind: 'lan');
    await t.runAsync(() => r.signInRemote(ControlLevel.control));
    await t.pumpWidget(r.app());
    await settle(t);
    await t.runAsync(r.controller!.poll);
    // pretend the panel believes it is FULL: the server still refuses with 403 level_too_low
    r.controller!.login!.level = ControlLevel.full;
    final api = r.controller!.api as ControlAdminApi..level = ControlLevel.full;
    Object? err;
    await t.runAsync(() async {
      try {
        await r.controller!.setDisabled((await api.users()).first, true);
      } catch (e) {
        err = e;
      }
    });
    expect(err, isA<ControlException>());
    expect('$err', contains('needs FULL'));
  });

  testWidgets('a revoked panel returns to sign-in with a plain message', (t) async {
    await setView(t, Brightness.light);
    final r = PanelRig();
    await t.runAsync(r.signInThisPc);
    await t.pumpWidget(r.app());
    await settle(t);
    await t.runAsync(r.controller!.poll);
    await settle(t);
    r.server.revoke(r.server.devices.keys.single);
    await t.runAsync(r.controller!.poll);
    await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
    await settle(t, 20);
    expect(r.session.stage, PanelStage.signIn);
    expect(r.store.stored, isNull);
    expect(find.textContaining('no longer valid'), findsOneWidget);
  });

  testWidgets('Access on THIS PC: pairing code with QR and countdown, approve, refuse, add login', (t) async {
    await setView(t, Brightness.light, size: const Size(1200, 1300));
    final r = PanelRig();
    await t.runAsync(r.signInThisPc);
    await t.pumpWidget(r.app());
    await settle(t);
    await t.runAsync(r.controller!.poll);
    await openTab(t, r, 'access-tab');
    expect(find.byKey(const Key('access-this-panel')), findsOneWidget);
    expect(find.textContaining('Windows Data Protection'), findsOneWidget);

    await t.tap(find.byKey(const Key('make-pairing')));
    await settle(t);
    final code = r.controller!.pairing!.code;
    expect(find.text(code), findsOneWidget);
    expect(find.byKey(const Key('pairing-qr')), findsOneWidget);
    expect(find.text('Works for 5:00 more, once.'), findsOneWidget);
    r.server.now = r.server.now.add(const Duration(seconds: 61));
    await t.pump(const Duration(seconds: 1));
    expect(find.text('Works for 3:59 more, once.'), findsOneWidget);
    r.server.now = r.server.now.add(const Duration(minutes: 5));
    await t.pump(const Duration(seconds: 1));
    expect(find.text('This code has expired. Make a new one.'), findsOneWidget);

    // a remote panel asks; approve it as WATCH although it asked for CONTROL
    r.server
      ..clientKind = 'lan'
      ..remoteEnabled = true;
    final c2 = r.session.clientFor('http://192.168.1.20:8000');
    final asked = await t.runAsync(
      () => c2.pair(code: r.server.newCode(), operator: 'owner', password: 'correct horse 1', deviceName: 'Kitchen laptop', level: ControlLevel.control),
    );
    r.server.clientKind = 'local';
    await t.runAsync(r.controller!.refreshAccess);
    await settle(t);
    expect(find.text('Kitchen laptop'), findsOneWidget);
    await t.tap(find.byKey(Key('approve-level-${asked!.deviceId}')));
    await settle(t);
    await t.tap(find.text('WATCH').last);
    await settle(t);
    await t.tap(find.byKey(Key('approve-${asked.deviceId}')));
    await settle(t);
    expect(r.server.devices[asked.deviceId]!.status, 'approved');
    expect(r.server.devices[asked.deviceId]!.level, 'watch');

    await t.tap(find.byKey(Key('revoke-${asked.deviceId}')));
    await settle(t);
    await t.tap(find.byKey(const Key('revoke-yes')));
    await settle(t);
    expect(r.server.devices[asked.deviceId]!.status, 'revoked');

    await t.tap(find.byKey(const Key('add-operator')));
    await settle(t);
    await t.enterText(find.byKey(const Key('new-operator-name')), 'coach');
    await t.enterText(find.byKey(const Key('new-operator-password')), 'short');
    await t.tap(find.byKey(const Key('new-operator-ok')));
    await settle(t);
    expect(find.byKey(const Key('new-operator-problem')), findsOneWidget);
    await t.enterText(find.byKey(const Key('new-operator-password')), 'another good one');
    await t.enterText(find.byKey(const Key('new-operator-confirm')), 'another good one');
    await t.tap(find.byKey(const Key('new-operator-ok')));
    await settle(t);
    expect(r.server.operators.keys, containsAll(['owner', 'coach']));
    expect(find.byKey(const Key('operator-coach')), findsOneWidget);
  });

  testWidgets('Access remote switch asks first; sign out deletes the sign-in and revokes this panel', (t) async {
    await setView(t, Brightness.light, size: const Size(1200, 1300));
    final r = PanelRig();
    await t.runAsync(r.signInThisPc);
    await t.pumpWidget(r.app());
    await settle(t);
    await t.runAsync(r.controller!.poll);
    await openTab(t, r, 'access-tab');
    await t.tap(find.byKey(const Key('remote-switch')));
    await settle(t);
    expect(find.byKey(const Key('remote-on-confirm')), findsOneWidget);
    await t.tap(find.text('Allow'));
    await settle(t);
    expect(r.server.remoteEnabled, isTrue);
    await t.tap(find.byKey(const Key('lan-http-switch')));
    await settle(t);
    expect(r.server.allowLanHttp, isFalse);

    await t.tap(find.byKey(const Key('access-sign-out')));
    await settle(t);
    await t.tap(find.byKey(const Key('sign-out-yes')));
    await settle(t, 20);
    expect(r.session.stage, PanelStage.choose);
    expect(r.store.stored, isNull);
    expect(r.server.devices.values.single.status, 'revoked');
    expect(find.text('Which server do you want to control?'), findsOneWidget);
  });

  testWidgets('Audit: rows, changes-only filter, search and copy', (t) async {
    await setView(t, Brightness.light);
    final r = PanelRig();
    await t.runAsync(r.signInThisPc);
    await t.pumpWidget(r.app());
    await settle(t);
    await t.runAsync(r.controller!.poll);
    await t.runAsync(() => r.controller!.backup());
    await openTab(t, r, 'audit-tab');
    expect(find.text('/control/backup'), findsOneWidget);
    expect(find.text('/control/status'), findsNothing, reason: 'reading calls hidden by default');
    await t.tap(find.byKey(const Key('audit-changes-only')));
    await settle(t);
    expect(find.text('/control/status'), findsWidgets);
    await t.enterText(find.byKey(const Key('audit-search')), 'pair');
    await settle(t);
    expect(find.text('/control/pair'), findsOneWidget);
    expect(find.text('/control/status'), findsNothing);

    String? copied;
    t.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') copied = (call.arguments as Map)['text'] as String;
      return null;
    });
    addTearDown(() => t.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, null));
    await t.tap(find.byKey(const Key('audit-copy')));
    await settle(t);
    expect(copied, contains('/control/pair'));
    expect(copied, isNot(contains(r.store.stored!.token)));
  });

  test('THIS PC problems are explained and leave ANOTHER SERVER possible', () {
    expect(thisPcProblem(null, null), contains('another server'));
    expect(thisPcProblem(r'C:\G', repoPaths, exists: (_) => false), contains('setup.ps1'));
    expect(thisPcProblem(r'C:\G', repoPaths, exists: (_) => true), isNull);
  });
}
