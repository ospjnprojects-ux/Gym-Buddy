// Console tab (ADDENDUM L1) against the fake API: live log, errors, activity, off and old-server states.
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gymbuddy_server_gui/api.dart';
import 'package:gymbuddy_server_gui/controller.dart';
import 'package:gymbuddy_server_gui/main.dart';
import 'package:gymbuddy_server_gui/ui.dart';

import 'console_fixtures.dart';
import 'fake_api.dart';

Future<ServerController> pumpConsole(WidgetTester t, FakeAdminApi api, {Size size = const Size(1200, 760)}) async {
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
  await t.tap(find.byKey(const Key('console-tab')));
  await t.pump();
  await t.pump(const Duration(milliseconds: 400));
  await t.runAsync(c.poll);
  await t.pump();
  return c;
}

Future<void> view(WidgetTester t, String label) async {
  await t.tap(find.descendant(of: find.byKey(const Key('console-views')), matching: find.textContaining(label)));
  await t.pump();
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

  testWidgets('live log: all events, colour by level, filters and search', (t) async {
    await pumpConsole(t, consoleApi());
    expect(find.text('GymBuddy server 0.14.0 started on port 8000'), findsOneWidget);
    expect(find.text('HEAD /api/vault/media/{id} 500 3ms'), findsOneWidget);
    final err = t.widget<Text>(find.text('HEAD /api/vault/media/{id} 500 3ms'));
    expect(err.style?.color, isNotNull, reason: 'errors are coloured');

    await t.tap(find.byKey(const Key('log-level')));
    await t.pumpAndSettle();
    await t.tap(find.text('Warnings and errors').last);
    await t.pumpAndSettle();
    expect(find.text('GymBuddy server 0.14.0 started on port 8000'), findsNothing);
    expect(find.text('POST /api/auth/login 401 12ms'), findsOneWidget);

    await t.tap(find.byKey(const Key('log-cat')));
    await t.pumpAndSettle();
    await t.tap(find.text('vault').last);
    await t.pumpAndSettle();
    expect(find.text('POST /api/auth/login 401 12ms'), findsNothing);
    expect(find.text('HEAD /api/vault/media/{id} 500 3ms'), findsOneWidget);

    await t.enterText(find.byKey(const Key('log-search')), 'nothing like this');
    await t.pump();
    expect(find.text('No events match these filters.'), findsOneWidget);
  });

  testWidgets('copy and export what is on screen; row click shows the full event', (t) async {
    mockClipboard(t);
    String? savedName, savedText;
    final old = saveTextFile;
    saveTextFile = (n, s) async {
      savedName = n;
      savedText = s;
      return r'C:\Temp\log.txt';
    };
    addTearDown(() => saveTextFile = old);
    await pumpConsole(t, consoleApi());
    await t.enterText(find.byKey(const Key('log-search')), 'login');
    await t.pump();
    await t.tap(find.byKey(const Key('log-copy')));
    await t.pump();
    expect(clip, contains('POST /api/auth/login 401 12ms'));
    expect(clip!.split('\n'), hasLength(1));
    await t.tap(find.byKey(const Key('log-export')));
    await t.pump();
    await t.pump(const Duration(milliseconds: 100));
    expect(savedName, startsWith('gymbuddy-server-log-'));
    expect(savedName, endsWith('.txt'));
    expect(savedText, clip);
    expect(find.textContaining(r'Saved to C:\Temp\log.txt'), findsOneWidget);

    await t.tap(find.byKey(const Key('event-6')));
    await t.pumpAndSettle();
    final detail = t.widget<SelectableText>(find.byKey(const Key('event-detail'))).data!;
    expect(detail, contains('route: /api/auth/login'));
    expect(detail, contains('status: 401'));
    expect(detail, contains('took: 12 ms'));
  });

  testWidgets('pause freezes the screen; new events wait; follow shows them', (t) async {
    final api = consoleApi();
    final c = await pumpConsole(t, api);
    await t.tap(find.byKey(const Key('log-follow')));
    await t.pump();
    expect(find.text('Follow'), findsOneWidget);
    api.eventList = [...api.eventList, const LogEvent(seq: 13, ts: '2026-11-02T15:42:00Z', msg: 'a brand new event')];
    await t.runAsync(c.poll);
    await t.pump();
    expect(find.text('a brand new event'), findsNothing);
    expect(find.byKey(const Key('log-paused-note')), findsOneWidget);
    await t.tap(find.byKey(const Key('log-follow')));
    await t.pump();
    await t.pump();
    expect(find.text('a brand new event'), findsOneWidget);
    expect(api.consoleCalls.where((s) => s.startsWith('logs')), ['logs since=0', 'logs since=12', 'logs since=12']);
  });

  testWidgets('a restarted server (numbering began again) keeps the screen and reads from 0', (t) async {
    final api = consoleApi();
    final c = await pumpConsole(t, api);
    api
      ..eventList = [const LogEvent(seq: 1, ts: '2026-11-02T16:00:00Z', msg: 'started again')]
      ..nextSeqOverride = 1;
    await t.runAsync(c.poll);
    api.nextSeqOverride = null;
    await t.runAsync(c.poll);
    await t.pump();
    await t.pump();
    expect(find.text('started again'), findsOneWidget);
    expect(c.consoleEvents, hasLength(13));
  });

  testWidgets('errors: grouped list, badge, expand to traceback, copy report, acknowledge', (t) async {
    mockClipboard(t);
    final api = consoleApi();
    await pumpConsole(t, api);
    final badge = t.widget<Badge>(find.byKey(const Key('console-tab-badge')));
    expect(badge.isLabelVisible, isTrue);
    expect((badge.label! as Text).data, '1');
    await view(t, 'Errors');
    expect(find.text('1 new of 2 kinds of error'), findsOneWidget);
    expect(find.text("KeyError: 'content-length'"), findsOneWidget);
    expect(find.textContaining('14 times'), findsOneWidget);
    expect(find.textContaining('/api/vault/media/{id} (500)'), findsOneWidget);
    expect(find.text('New'), findsOneWidget);

    await t.tap(find.text("KeyError: 'content-length'"));
    await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
    await t.pump();
    expect(api.consoleCalls, contains('error e1'));
    expect(find.byKey(const Key('trace-e1')), findsOneWidget);
    await t.tap(find.byKey(const Key('copy-report-e1')));
    await t.pump();
    expect(clip, startsWith('GymBuddy server error report'));
    expect(clip, contains('Server version: 0.3.0'));
    expect(clip, contains('Route: /api/vault/media/{id} (status 500)'));
    expect(clip, contains('Seen 14 times'));
    expect(clip, contains('Traceback:'));
    expect(clip, contains('[redacted]'));

    await t.tap(find.byKey(const Key('ack-e1')));
    await t.pump();
    await t.pump(const Duration(milliseconds: 100));
    expect(api.consoleCalls, contains('ack e1'));
    expect(find.text('New'), findsNothing);
    expect(find.text('2 kinds of error, all seen'), findsOneWidget);
    expect(t.widget<Badge>(find.byKey(const Key('console-tab-badge'))).isLabelVisible, isFalse);
  });

  testWidgets('acknowledge all', (t) async {
    final api = consoleApi()
      ..errorList = [for (final e in sampleErrors()) ServerErrorInfo(id: e.id, message: e.message, count: e.count)];
    await pumpConsole(t, api);
    await view(t, 'Errors');
    expect(find.text('2 new of 2 kinds of error'), findsOneWidget);
    await t.tap(find.byKey(const Key('ack-all')));
    await t.pump();
    await t.pump(const Duration(milliseconds: 100));
    expect(api.consoleCalls, contains('ack_all'));
    expect(find.text('2 kinds of error, all seen'), findsOneWidget);
  });

  testWidgets('no errors: friendly empty state', (t) async {
    await pumpConsole(t, consoleApi()..errorList = []);
    await view(t, 'Errors');
    expect(find.byKey(const Key('errors-empty')), findsOneWidget);
  });

  testWidgets('activity: working now, gauges, sparkline, last requests', (t) async {
    await pumpConsole(t, consoleApi());
    await view(t, 'Activity');
    expect(find.text('Working now'), findsOneWidget);
    expect(find.textContaining('PUT /api/vault/items/{id}  ·  2.4 s  ·  3.1 MB in'), findsOneWidget);
    expect(find.textContaining('Uploads to the vault in the last hour: 23 (7.0 MB)'), findsOneWidget);
    expect(find.text('2.4 %'), findsOneWidget);
    expect(find.text('3 h 12 min'), findsOneWidget);
    expect(find.text('211.7 GB'), findsOneWidget);
    expect(find.text('9.8 of 15.7 GB'), findsOneWidget);
    expect(find.byKey(const Key('rate-sparkline')), findsOneWidget);
    expect(find.text('Now 4 / min, peak 22 / min'), findsOneWidget);
    expect(find.text('Last 8 requests (newest first)'), findsOneWidget);
    expect(find.text('POST /api/sync'), findsOneWidget);
  });

  testWidgets('server off: plain message with a Start button', (t) async {
    final api = consoleApi()..up = false;
    final c = await pumpConsole(t, api);
    expect(find.byKey(const Key('console-off')), findsOneWidget);
    expect(find.text('The server is off'), findsOneWidget);
    expect(find.byKey(const Key('console-start')), findsOneWidget);
    expect(api.consoleCalls, isEmpty, reason: 'no console polling while the server is off');
    expect(c.isRunning, isFalse);
  });

  testWidgets('old server without the console: plain message, no badge', (t) async {
    await pumpConsole(t, consoleApi()..consoleMissing = true);
    expect(find.byKey(const Key('console-missing')), findsOneWidget);
    expect(find.text('This server version has no console yet'), findsOneWidget);
    expect(t.widget<Badge>(find.byKey(const Key('console-tab-badge'))).isLabelVisible, isFalse);
  });

  testWidgets('console is polled only while its tab is visible', (t) async {
    final api = consoleApi();
    final c = await pumpConsole(t, api);
    final n = api.consoleCalls.where((s) => s.startsWith('logs')).length;
    await t.tap(find.text('Devices'));
    await t.pump();
    await t.pump(const Duration(milliseconds: 400));
    for (var i = 0; i < 6; i++) {
      await t.runAsync(c.poll);
    }
    expect(api.consoleCalls.where((s) => s.startsWith('logs')).length, n);
    // only the light badge refresh (every 5th poll) happens on other tabs
    expect(api.consoleCalls.where((s) => s == 'errors').length, lessThanOrEqualTo(4));
  });

  for (final v in ['Live log', 'Errors', 'Activity']) {
    for (final dark in [false, true]) {
      testWidgets('fits the 900x600 minimum window ($v${dark ? ', dark' : ''})', (t) async {
        if (dark) {
          t.platformDispatcher.platformBrightnessTestValue = Brightness.dark;
          addTearDown(t.platformDispatcher.clearPlatformBrightnessTestValue);
        }
        await pumpConsole(t, consoleApi(), size: const Size(900, 600));
        await view(t, v);
        expect(t.takeException(), isNull);
      });
    }
  }
}
