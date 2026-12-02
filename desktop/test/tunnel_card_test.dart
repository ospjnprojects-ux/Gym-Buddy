import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gymbuddy_server_gui/api.dart';
import 'package:gymbuddy_server_gui/controller.dart';
import 'package:gymbuddy_server_gui/main.dart';
import 'package:gymbuddy_server_gui/ui.dart';

import 'fake_api.dart';

Future<ServerController> pump(WidgetTester t, FakeAdminApi api) async {
  t.view.physicalSize = const Size(1200, 2000);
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

  bool enabled(WidgetTester t, String key) {
    final w = t.widget(find.byKey(Key(key)));
    return (w as dynamic).onPressed != null;
  }

  testWidgets('off: chip, plain warning, Start enabled, Stop disabled, no address', (t) async {
    await pump(t, FakeAdminApi());
    expect(find.byKey(const Key('tunnel-card')), findsOneWidget);
    expect(find.descendant(of: find.byKey(const Key('tunnel-state')), matching: find.text('Off')), findsOneWidget);
    expect(find.byKey(const Key('tunnel-url')), findsNothing);
    expect(find.byKey(const Key('tunnel-not-installed')), findsNothing);
    expect(find.textContaining('changes every time you start'), findsOneWidget);
    expect(find.textContaining('admin pages stay blocked'), findsOneWidget);
    expect(enabled(t, 'tunnel-start'), isTrue);
    expect(enabled(t, 'tunnel-stop'), isFalse);
  });

  testWidgets('Start calls the API and shows address, Copy and QR; Stop turns it off', (t) async {
    mockClipboard(t);
    final api = FakeAdminApi();
    await pump(t, api);
    await t.tap(find.byKey(const Key('tunnel-start')));
    await t.pump();
    await t.pump(const Duration(milliseconds: 100));
    expect(api.tunnelCalls, ['start']);
    expect(find.byKey(const Key('tunnel-url')), findsOneWidget);
    expect(find.text('https://fake-words.trycloudflare.com'), findsOneWidget);
    expect(find.byWidgetPredicate((w) => w.key.toString().contains('tunnel-qr-')), findsOneWidget);
    expect(find.descendant(of: find.byKey(const Key('tunnel-state')), matching: find.text('On')), findsOneWidget);
    expect(enabled(t, 'tunnel-start'), isFalse);
    expect(enabled(t, 'tunnel-stop'), isTrue);
    await t.tap(find.byKey(const Key('copy-tunnel-url')));
    await t.pump();
    expect(clip, 'https://fake-words.trycloudflare.com');
    await t.tap(find.byKey(const Key('tunnel-stop')));
    await t.pump();
    await t.pump(const Duration(milliseconds: 100));
    expect(api.tunnelCalls, ['start', 'stop']);
    expect(find.byKey(const Key('tunnel-url')), findsNothing);
    expect(find.descendant(of: find.byKey(const Key('tunnel-state')), matching: find.text('Off')), findsOneWidget);
  });

  testWidgets('starting: waiting note, no address yet, then the address appears on the next poll', (t) async {
    final api = FakeAdminApi()..tunnelSlow = true;
    final c = await pump(t, api);
    await t.tap(find.byKey(const Key('tunnel-start')));
    await t.pump();
    await t.pump(const Duration(milliseconds: 100));
    expect(find.byKey(const Key('tunnel-waiting')), findsOneWidget);
    expect(find.byKey(const Key('tunnel-url')), findsNothing);
    expect(enabled(t, 'tunnel-start'), isFalse);
    api.tunnelState = 'running';
    await t.runAsync(c.poll);
    await t.pump();
    expect(find.byKey(const Key('tunnel-waiting')), findsNothing);
    expect(find.byKey(const Key('tunnel-url')), findsOneWidget);
  });

  testWidgets('not installed: explains where the exe goes and Start is disabled', (t) async {
    mockClipboard(t);
    await pump(t, FakeAdminApi()..tunnelInstalled = false);
    expect(find.byKey(const Key('tunnel-not-installed')), findsOneWidget);
    expect(find.text(r'C:\Repo\GymBuddy\tools\cloudflared\cloudflared.exe'), findsOneWidget);
    expect(find.textContaining('rename the file to cloudflared.exe'), findsOneWidget);
    expect(enabled(t, 'tunnel-start'), isFalse);
    await t.tap(find.byKey(const Key('copy-tunnel-path')));
    await t.pump();
    expect(clip, r'C:\Repo\GymBuddy\tools\cloudflared\cloudflared.exe');
  });

  testWidgets('error state shows the plain message and allows another try', (t) async {
    final api = FakeAdminApi()
      ..tunnelState = 'error'
      ..tunnelError = 'The tunnel did not give an address within 30 seconds.';
    await pump(t, api);
    expect(find.byKey(const Key('tunnel-error')), findsOneWidget);
    expect(find.textContaining('did not give an address'), findsOneWidget);
    expect(find.descendant(of: find.byKey(const Key('tunnel-state')), matching: find.text('Problem')), findsOneWidget);
    expect(enabled(t, 'tunnel-start'), isTrue);
  });

  testWidgets('TunnelInfo parses the server JSON', (t) async {
    final i = TunnelInfo.fromJson({
      'installed': false,
      'state': 'error',
      'url': null,
      'started_at': null,
      'error': 'nope',
    });
    expect(i.installed, isFalse);
    expect(i.state, 'error');
    expect(i.url, '');
    expect(i.error, 'nope');
    final r = TunnelInfo.fromJson({'installed': true, 'state': 'running', 'url': 'https://a.trycloudflare.com'});
    expect(r.running, isTrue);
    final s = ServerStatus.fromJson({
      'addresses': [
        {'kind': 'tunnel', 'url': 'https://a.trycloudflare.com'},
      ],
    });
    expect(s.tunnelUrl, 'https://a.trycloudflare.com');
    expect(const ServerStatus().tunnelUrl, '');
  });
}
