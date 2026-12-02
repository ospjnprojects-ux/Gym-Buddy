// Goldens of the ADDENDUM C2 screens (connection, sign-in, first run, waiting, Access, Audit), light + dark,
// rendered with REAL fonts so a person can read them. Regenerate:
//   flutter test test/c2_golden_test.dart --update-goldens
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gymbuddy_server_gui/control_api.dart';

import 'c2_rig.dart';
import 'fake_control_server.dart';

Future<void> _snap(WidgetTester t, String name, Brightness b) async {
  await t.pump(const Duration(milliseconds: 300));
  await expectLater(find.byKey(shotKey), matchesGoldenFile('goldens/c2_$name${b == Brightness.dark ? '_dark' : ''}.png'));
}

/// THIS PC signed in as owner, with a realistic Access tab: a waiting panel, an approved phone, a revoked
/// laptop, three logins (one with wrong passwords, one switched off), remote control on, a live pairing code.
Future<PanelRig> _accessRig(WidgetTester t) async {
  final r = PanelRig();
  await t.runAsync(r.signInThisPc);
  final s = r.server;
  s.remoteEnabled = true;
  s.addOperator('coach', 'another good one').failed = 2;
  s.addOperator('old.laptop', 'another good one').disabled = true;
  s.devices['a7f3c2d19e'] = FakeDevice('a7f3c2d19e', 'coach', 'Android phone (Pixel 8)', 'watch')
    ..status = 'approved'
    ..level = 'watch'
    ..token = 'gbc_x';
  s.devices['5b1e0f4c2a'] = FakeDevice('5b1e0f4c2a', 'old.laptop', 'Windows panel on OLD-LAPTOP', 'full')..status = 'revoked';
  s.devices['c90d7e6b11'] = FakeDevice('c90d7e6b11', 'coach', 'Windows panel on KITCHEN-PC', 'control')
    ..claimSecret = 'x';
  return r;
}

void main() {
  setUpAll(loadRealFonts);

  for (final b in Brightness.values) {
    testWidgets('golden connect ${b.name}', (t) async {
      await setView(t, b);
      final r = PanelRig(history: ['http://192.168.1.20:8000', 'https://gym.example.com']);
      await t.runAsync(r.session.init);
      await t.pumpWidget(r.app());
      await settle(t);
      await _snap(t, 'connect', b);
    });

    testWidgets('golden sign-in this PC ${b.name}', (t) async {
      await setView(t, b);
      final r = PanelRig()..server.addOperator('owner', 'correct horse 1');
      await t.runAsync(r.session.init);
      await t.pumpWidget(r.app());
      await t.tap(find.byKey(const Key('use-this-pc')));
      await settle(t);
      await t.enterText(find.byKey(const Key('signin-operator')), 'owner');
      await t.enterText(find.byKey(const Key('signin-password')), 'wrong pw 123');
      await t.tap(find.byKey(const Key('signin-submit')));
      await settle(t);
      await _snap(t, 'signin_this_pc', b);
    });

    testWidgets('golden sign-in another server ${b.name}', (t) async {
      await setView(t, b, size: const Size(1200, 900));
      final r = PanelRig(kind: 'lan')..server.addOperator('coach', 'correct horse 1');
      await t.runAsync(r.session.init);
      await t.pumpWidget(r.app());
      await t.enterText(find.byKey(const Key('remote-address')), '192.168.1.20');
      await t.tap(find.byKey(const Key('remote-next')));
      await settle(t);
      await t.enterText(find.byKey(const Key('signin-code')), r.server.newCode());
      await t.enterText(find.byKey(const Key('signin-operator')), 'coach');
      await t.enterText(find.byKey(const Key('signin-password')), 'correct horse 1');
      await t.tap(find.byKey(const Key('signin-submit')));
      await settle(t);
      await _snap(t, 'signin_remote_off', b);
    });

    testWidgets('golden first run ${b.name}', (t) async {
      await setView(t, b, size: const Size(1200, 860));
      final r = PanelRig();
      await t.runAsync(r.session.init);
      await t.pumpWidget(r.app());
      await t.tap(find.byKey(const Key('use-this-pc')));
      await settle(t);
      await t.enterText(find.byKey(const Key('firstrun-password')), 'correct horse 1');
      await t.enterText(find.byKey(const Key('firstrun-confirm')), 'correct horse 1');
      await settle(t);
      await _snap(t, 'first_run', b);
    });

    testWidgets('golden waiting for approval ${b.name}', (t) async {
      await setView(t, b);
      final r = PanelRig(kind: 'lan')
        ..server.remoteEnabled = true
        ..server.addOperator('coach', 'correct horse 1');
      await t.runAsync(r.session.init);
      await t.pumpWidget(r.app());
      await t.runAsync(() => r.session.chooseRemote('192.168.1.20'));
      await t.runAsync(() => r.session.signIn(operator: 'coach', password: 'correct horse 1', code: r.server.newCode()));
      await settle(t);
      await _snap(t, 'pending', b);
      r.session.cancelPending(); // no timer left behind
    });

    testWidgets('golden Access on this PC ${b.name}', (t) async {
      await setView(t, b, size: const Size(1200, 1460));
      final r = await _accessRig(t);
      await t.pumpWidget(r.app());
      await settle(t);
      await t.runAsync(r.controller!.poll);
      await openTab(t, r, 'access-tab');
      await t.tap(find.byKey(const Key('make-pairing')));
      await settle(t);
      r.server.now = r.server.now.add(const Duration(seconds: 47));
      for (var i = 0; i < 4; i++) {
        await t.pump(const Duration(seconds: 2)); // let the snackbar run out; the countdown ticks on the fixed clock
      }
      await _snap(t, 'access_this_pc', b);
    });

    testWidgets('golden Access on another server (WATCH) ${b.name}', (t) async {
      await setView(t, b);
      final r = PanelRig(kind: 'lan');
      await t.runAsync(() => r.signInRemote(ControlLevel.watch));
      await t.pumpWidget(r.app());
      await settle(t);
      await t.runAsync(r.controller!.poll);
      await openTab(t, r, 'access-tab');
      await _snap(t, 'access_remote_watch', b);
    });

    testWidgets('golden Public tab at WATCH ${b.name}', (t) async {
      await setView(t, b);
      final r = PanelRig(kind: 'lan');
      await t.runAsync(() => r.signInRemote(ControlLevel.watch));
      await t.pumpWidget(r.app());
      await settle(t);
      await t.runAsync(r.controller!.poll);
      await openTab(t, r, 'public-tab');
      await _snap(t, 'public_watch', b);
    });

    testWidgets('golden Audit ${b.name}', (t) async {
      await setView(t, b);
      final r = PanelRig();
      await t.runAsync(r.signInThisPc);
      final s = r.server;
      final times = [5, 9, 31, 64, 65, 120];
      final rows = [
        ('POST', '/control/backup', 200, 'lan', 'coach', 'Windows panel on KITCHEN-PC'),
        ('POST', '/control/users/{uid}/disabled', 403, 'lan', 'coach', 'Windows panel on KITCHEN-PC'),
        ('POST', '/control/pair', 403, 'tunnel', null, null),
        ('POST', '/control/pair', 403, 'tunnel', null, null),
        ('POST', '/control/errors/ack_all', 200, 'local', 'owner', 'Windows panel on GYM-PC'),
        ('GET', '/control/status', 401, 'lan', null, null),
      ];
      for (var i = 0; i < rows.length; i++) {
        final (m, route, st, kind, op, dev) = rows[i];
        s.audit.insert(0, {
          'id': 100 + i,
          'ts': s.now.add(Duration(minutes: times[i])).toIso8601String(),
          'method': m,
          'route': route,
          'status': st,
          'client_kind': kind,
          'operator': op,
          'device': dev,
        });
      }
      await t.pumpWidget(r.app());
      await settle(t);
      await t.runAsync(r.controller!.poll);
      await openTab(t, r, 'audit-tab');
      await _snap(t, 'audit', b);
    });
  }
}
