import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gymbuddy_server_gui/api.dart';
import 'package:gymbuddy_server_gui/controller.dart';
import 'package:gymbuddy_server_gui/main.dart';
import 'package:gymbuddy_server_gui/ui.dart';

import 'fake_api.dart';

Future<ServerController> pump(WidgetTester t, FakeAdminApi api) async {
  t.view.physicalSize = const Size(1200, 760);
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
  return c;
}

void main() {
  testWidgets('status bar is top-right with Show QR to its left', (t) async {
    await pump(
      t,
      FakeAdminApi(
        clientList: const [
          ClientInfo(id: 'a', kind: 'app', username: 'sri', ip: '192.168.1.20', activity: 'syncing'),
          ClientInfo(id: 'b', kind: 'browser', ip: '192.168.1.21'),
        ],
      ),
    );
    final bar = find.byKey(const Key('status-bar'));
    final qr = find.byKey(const Key('qr-button'));
    expect(bar, findsOneWidget);
    expect(find.descendant(of: bar, matching: find.text('Running')), findsOneWidget);
    expect(find.descendant(of: bar, matching: find.text('2 devices connected')), findsOneWidget);
    expect(find.descendant(of: bar, matching: find.byKey(const Key('stop-button'))), findsOneWidget);
    final barRect = t.getRect(bar), qrRect = t.getRect(qr);
    expect(qrRect.right, lessThanOrEqualTo(barRect.left));
    expect(barRect.right, greaterThan(1200 - 40)); // hugs the right edge
    expect(barRect.top, lessThan(80)); // inside the top app bar
    for (final tab in ['Devices', 'MCP', 'Users', 'Logs']) {
      expect(find.text(tab), findsOneWidget);
    }
    expect(find.text('192.168.1.20'), findsOneWidget);
    expect(find.text('sri'), findsOneWidget);
  });

  testWidgets('stopped server shows Start, disabled QR and a plain empty state', (t) async {
    await pump(t, FakeAdminApi(up: false));
    expect(find.byKey(const Key('start-button')), findsOneWidget);
    expect(find.text('Stopped'), findsOneWidget);
    expect(find.text('0 devices connected'), findsOneWidget);
    final qr = t.widget<ButtonStyleButton>(find.byKey(const Key('qr-button')));
    expect(qr.onPressed, isNull);
    expect(find.text('The server is stopped'), findsOneWidget);
    expect(find.byKey(const Key('error-banner')), findsNothing);
  });

  testWidgets('QR dialog shows URL and scan hint', (t) async {
    await pump(t, FakeAdminApi());
    await t.tap(find.byKey(const Key('qr-button')));
    await t.pump();
    await t.pump(const Duration(milliseconds: 300));
    expect(find.textContaining('Inside the Gym Buddy app: connects to this server'), findsOneWidget);
    expect(find.text('http://192.168.1.5:8000'), findsOneWidget);
  });

  testWidgets('no devices -> friendly empty state', (t) async {
    await pump(t, FakeAdminApi());
    expect(find.text('No devices connected'), findsOneWidget);
  });

  testWidgets('setup problem screen renders', (t) async {
    await t.pumpWidget(GymBuddyServerApp(home: buildHome(null, 8000)));
    expect(find.text("Can't find the GymBuddy folder"), findsOneWidget);
  });

  testWidgets('running Tailscale shows both addresses, chip and QR switch', (t) async {
    await pump(t, FakeAdminApi());
    expect(find.byKey(const Key('wifi-address')), findsOneWidget);
    expect(find.byKey(const Key('anywhere-address')), findsOneWidget);
    expect(find.byKey(const Key('anywhere-chip')), findsOneWidget);
    expect(find.byKey(const Key('tailscale-card')), findsNothing);
    await t.tap(find.byKey(const Key('qr-button')));
    await t.pump();
    await t.tap(find.descendant(of: find.byKey(const Key('qr-switch')), matching: find.text('Anywhere')));
    await t.pump();
    expect(find.text('http://100.101.102.103:8000'), findsOneWidget);
  });

  for (final state in ['needs_login', 'stopped', 'not_installed']) {
    testWidgets('Tailscale $state shows setup card and opens download page', (t) async {
      final opened = <String>[];
      final old = openInBrowser;
      openInBrowser = (u) async => opened.add(u);
      addTearDown(() => openInBrowser = old);
      await pump(t, FakeAdminApi()..tailscaleState = state);
      expect(find.byKey(const Key('tailscale-card')), findsOneWidget);
      expect(find.byKey(const Key('anywhere-chip')), findsNothing);
      await t.tap(find.byKey(const Key('tailscale-download')));
      expect(opened, ['https://tailscale.com/download']);
      await t.tap(find.byKey(const Key('tailscale-steps')));
      await t.pump();
      await t.pump(const Duration(milliseconds: 300));
      expect(find.byKey(const Key('firewall-command')), findsOneWidget);
      String? clip;
      t.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'Clipboard.setData') clip = (call.arguments as Map)['text'] as String?;
        return null;
      });
      addTearDown(() => t.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, null));
      await t.tap(find.byKey(const Key('copy-firewall')));
      await t.pump();
      await t.pump(const Duration(milliseconds: 300));
      expect(clip, contains('New-NetFirewallRule'));
      expect(clip, contains('-LocalPort 8000'));
      expect(find.textContaining('Command copied'), findsOneWidget);
    });
  }

  testWidgets('fits the minimum window with the setup card', (t) async {
    t.view.physicalSize = const Size(900, 600);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    const paths = RepoPaths(r'C:\Repo\GymBuddy');
    final c = ServerController(api: FakeAdminApi()..tailscaleState = 'not_installed', paths: paths);
    await t.pumpWidget(
      GymBuddyServerApp(
        home: ServerHome(controller: c, paths: paths, autoStartPolling: false),
      ),
    );
    await t.runAsync(c.poll);
    await t.pump();
    expect(t.takeException(), isNull);
  });
}
