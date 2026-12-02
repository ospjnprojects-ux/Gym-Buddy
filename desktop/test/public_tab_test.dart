import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gymbuddy_server_gui/api.dart';
import 'package:gymbuddy_server_gui/controller.dart';
import 'package:gymbuddy_server_gui/main.dart';
import 'package:gymbuddy_server_gui/ui.dart';

import 'fake_api.dart';

Future<ServerController> pump(WidgetTester t, FakeAdminApi api, {Size size = const Size(1200, 2600)}) async {
  t.view.physicalSize = size;
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.reset);
  const paths = RepoPaths(r'C:\Repo\GymBuddy');
  final c = ServerController(api: api, paths: paths);
  await t.pumpWidget(
    GymBuddyServerApp(
      home: ServerHome(controller: c, paths: paths, autoStartPolling: false),
    ),
  );
  await t.runAsync(c.poll);
  await t.pump();
  await t.tap(find.byKey(const Key('public-tab')));
  await t.pump();
  await t.pump(const Duration(milliseconds: 400));
  await t.runAsync(c.poll);
  await t.pump();
  return c;
}

void main() {
  String? clip;
  void mockClipboard(WidgetTester t) {
    clip = null;
    t.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') clip = (call.arguments as Map)['text'] as String?;
      return null;
    });
    addTearDown(() => t.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, null));
  }

  testWidgets('off: setup steps, copy command, warning, never auto-run', (t) async {
    mockClipboard(t);
    await pump(t, FakeAdminApi());
    expect(find.byKey(const Key('public-card')), findsOneWidget);
    expect(find.descendant(of: find.byKey(const Key('public-state')), matching: find.text('Off')), findsOneWidget);
    expect(find.byKey(const Key('public-url')), findsNothing);
    expect(find.byKey(const Key('public-warning')), findsOneWidget);
    expect(find.textContaining('public internet'), findsWidgets);
    expect(find.text(funnelCommand), findsOneWidget);
    await t.tap(find.byKey(const Key('copy-funnel')));
    await t.pump();
    expect(clip, 'tailscale funnel --bg 8000');
  });

  testWidgets('tailscale missing is explained in plain words', (t) async {
    await pump(t, FakeAdminApi()..tailscaleState = 'not_installed');
    expect(find.textContaining('not installed on this computer'), findsOneWidget);
  });

  testWidgets('active: public URL, copy, QR, third QR option', (t) async {
    mockClipboard(t);
    await pump(t, FakeAdminApi()..funnelActive = true);
    expect(find.byKey(const Key('public-url')), findsOneWidget);
    expect(find.byKey(const Key('public-qr')), findsOneWidget);
    expect(find.byKey(const Key('funnel-command')), findsNothing);
    await t.tap(find.byKey(const Key('copy-public-url')));
    await t.pump();
    expect(clip, 'https://laptop.tail1234.ts.net');
    await t.tap(find.byKey(const Key('qr-button')));
    await t.pump();
    await t.pump(const Duration(milliseconds: 300));
    await t.tap(find.descendant(of: find.byKey(const Key('qr-switch')), matching: find.text('Public')));
    await t.pump();
    expect(find.textContaining('No Tailscale needed on the phone'), findsOneWidget);
  });

  testWidgets('Public QR option is disabled when funnel is off', (t) async {
    await pump(t, FakeAdminApi());
    await t.tap(find.byKey(const Key('qr-button')));
    await t.pump();
    await t.pump(const Duration(milliseconds: 300));
    await t.tap(find.descendant(of: find.byKey(const Key('qr-switch')), matching: find.text('Public')));
    await t.pump();
    expect(find.textContaining('No Tailscale needed on the phone'), findsNothing);
  });

  testWidgets('registration: choose mode, explanations, open+public warning', (t) async {
    final api = FakeAdminApi()..funnelActive = true;
    await pump(t, api);
    for (final w in ['Open', 'Invite code', 'Closed']) {
      expect(find.text(w), findsWidgets);
    }
    expect(find.byKey(const Key('registration-open-warning')), findsOneWidget);
    expect(find.byKey(const Key('create-invite')), findsNothing);
    await t.ensureVisible(find.byKey(const Key('registration-invite')));
    await t.tap(find.byKey(const Key('registration-invite')));
    await t.pump();
    await t.pump(const Duration(milliseconds: 100));
    expect(api.registrationMode, 'invite');
    expect(find.byKey(const Key('registration-open-warning')), findsNothing);
    expect(find.byKey(const Key('create-invite')), findsOneWidget);
    expect(find.byKey(const Key('no-invites')), findsOneWidget);
  });

  testWidgets('invites: create shows code once with Copy, revoke removes it', (t) async {
    mockClipboard(t);
    final api = FakeAdminApi()..registrationMode = 'invite';
    await pump(t, api);
    await t.ensureVisible(find.byKey(const Key('create-invite')));
    await t.tap(find.byKey(const Key('create-invite')));
    await t.pump();
    await t.pump(const Duration(milliseconds: 400));
    await t.enterText(find.byKey(const Key('invite-label')), 'Sam');
    await t.tap(find.byKey(const Key('confirm-create-invite')));
    await t.pump();
    await t.pump(const Duration(milliseconds: 400));
    expect(api.lastCreate, (label: 'Sam', hours: 168));
    expect(find.byKey(const Key('new-invite-code')), findsOneWidget);
    await t.tap(find.byKey(const Key('copy-invite')));
    await t.pump();
    expect(clip, 'K7M2QX1A');
    await t.tap(find.text('Done'));
    await t.pump();
    await t.pump(const Duration(milliseconds: 400));
    expect(find.byKey(const Key('new-invite-code')), findsNothing);
    expect(find.byKey(const Key('invite-inv1')), findsOneWidget);
    expect(find.textContaining('K7******'), findsOneWidget); // only the hint, never the code
    expect(find.text('K7M2QX1A'), findsNothing);
    expect(find.text('Active'), findsOneWidget);
    await t.ensureVisible(find.byKey(const Key('revoke-inv1')));
    await t.tap(find.byKey(const Key('revoke-inv1')));
    await t.pump();
    await t.pump(const Duration(milliseconds: 400));
    await t.tap(find.byKey(const Key('confirm-revoke')));
    await t.pump();
    await t.pump(const Duration(milliseconds: 400));
    expect(api.inviteCalls, contains('revoke inv1'));
    expect(find.text('Revoked'), findsOneWidget);
    expect(t.widget<ButtonStyleButton>(find.byKey(const Key('revoke-inv1'))).onPressed, isNull);
  });

  testWidgets('invite states, active count and automatic-mode note', (t) async {
    final api = FakeAdminApi()
      ..registrationMode = 'invite'
      ..registrationExplicit = false
      ..inviteList = [
        const InviteInfo(id: 'a', hint: 'AB******'),
        const InviteInfo(id: 'b', hint: 'CD******', status: 'used', usedBy: 'sri'),
        const InviteInfo(id: 'c', hint: 'EF******', status: 'expired'),
      ];
    await pump(t, api);
    expect(find.byKey(const Key('registration-auto-note')), findsOneWidget);
    expect(find.textContaining('(1 active)'), findsOneWidget);
    expect(find.text('Used by sri'), findsOneWidget);
    expect(find.text('Expired'), findsOneWidget);
    expect(t.widget<ButtonStyleButton>(find.byKey(const Key('revoke-a'))).onPressed, isNotNull);
    expect(t.widget<ButtonStyleButton>(find.byKey(const Key('revoke-b'))).onPressed, isNull);
    expect(t.widget<ButtonStyleButton>(find.byKey(const Key('revoke-c'))).onPressed, isNull);
  });

  testWidgets('old server without registration endpoints: plain message', (t) async {
    await pump(t, FakeAdminApi()..registrationMissing = true);
    expect(find.byKey(const Key('registration-error')), findsOneWidget);
    expect(find.textContaining("doesn't support that feature"), findsOneWidget);
  });

  for (final active in [false, true]) {
    testWidgets('fits the 900x600 minimum window (public ${active ? 'on' : 'off'})', (t) async {
      final api = FakeAdminApi()
        ..funnelActive = active
        ..registrationMode = 'invite'
        ..inviteList = [const InviteInfo(id: 'a', hint: 'AB******'), const InviteInfo(id: 'b', hint: 'CD******', status: 'used', usedBy: 'sri')];
      await pump(t, api, size: const Size(900, 600));
      expect(t.takeException(), isNull);
    });
  }

  testWidgets('dark mode renders without errors', (t) async {
    t.platformDispatcher.platformBrightnessTestValue = Brightness.dark;
    addTearDown(t.platformDispatcher.clearPlatformBrightnessTestValue);
    await pump(t, FakeAdminApi()..funnelActive = true, size: const Size(900, 600));
    expect(t.takeException(), isNull);
  });
}
