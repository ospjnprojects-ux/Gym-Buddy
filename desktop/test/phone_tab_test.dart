// Phone (USB) tab with a fake adb: device states, stats, GymBuddy-only log, filters, no orphans.
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gymbuddy_server_gui/api.dart';
import 'package:gymbuddy_server_gui/controller.dart';
import 'package:gymbuddy_server_gui/main.dart';
import 'package:gymbuddy_server_gui/phone.dart';
import 'package:gymbuddy_server_gui/ui.dart';

import 'fake_adb.dart';
import 'fake_api.dart';

Future<PhoneController> pumpPhone(
  WidgetTester t,
  FakeAdbRunner adb, {
  bool adbFound = true,
  Size size = const Size(1200, 760),
  bool withLog = true,
}) async {
  t.view.physicalSize = size;
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.reset);
  const paths = RepoPaths(r'C:\Repo\GymBuddy');
  final c = ServerController(api: FakeAdminApi(), paths: paths);
  final phone = fakePhone(adb, adbFound: adbFound);
  await t.pumpWidget(
    GymBuddyServerApp(
      home: ServerHome(controller: c, paths: paths, autoStartPolling: false, phone: phone),
    ),
  );
  await t.runAsync(c.poll);
  await t.pump();
  await t.ensureVisible(find.byKey(const Key('phone-tab')));
  await t.tap(find.byKey(const Key('phone-tab')));
  await t.pump();
  await t.pump(const Duration(milliseconds: 400));
  if (withLog && adb.streams.isNotEmpty) {
    adb.streams.last.emit(sample('logcat_threadtime.txt').split('\n'));
    await t.pump(const Duration(milliseconds: 250));
    await t.pump();
  }
  return phone;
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

  testWidgets('connected: device, version, running pid, stats card and the GymBuddy log', (t) async {
    final phone = await pumpPhone(t, FakeAdbRunner(), size: const Size(1200, 1400));
    expect(phone.lines.map((l) => l.message), contains('GymBuddy 0.14.0 starting'));
    expect(find.text('SM-A525F'), findsOneWidget);
    expect(find.text('Android 14, connected by USB'), findsOneWidget);
    expect(find.text('GymBuddy 0.14.0 (build 34)'), findsOneWidget);
    expect(find.text('Running (pid 31993)'), findsOneWidget);
    expect(find.text('1.4 % of phone'), findsOneWidget);
    expect(find.text('133 MB'), findsOneWidget); // PSS
    expect(find.text('91.0 %'), findsOneWidget); // phone CPU idle
    expect(find.text('31.2 °C, 78%'), findsOneWidget);
    expect(find.text('GymBuddy 0.14.0 starting'), findsOneWidget);
    expect(find.text('FATAL EXCEPTION: main'), findsOneWidget);
    expect(find.textContaining('some other process'), findsNothing);
    expect(find.text('ActivityManager'), findsNothing);
  });

  testWidgets('known noise is hidden by default and can be shown', (t) async {
    await pumpPhone(t, FakeAdbRunner());
    expect(find.text('gralloc4'), findsNothing);
    expect(find.text('Hide known noise (4)'), findsOneWidget);
    await t.tap(find.byKey(const Key('phone-hide-noise')));
    await t.pump();
    expect(find.text('gralloc4'), findsNWidgets(2));
  });

  testWidgets('errors only, level filter, search, pause and clear', (t) async {
    final adb = FakeAdbRunner();
    await pumpPhone(t, adb, size: const Size(1200, 1400));
    expect(find.text('GymBuddy 0.14.0 starting'), findsOneWidget);
    await t.tap(find.byKey(const Key('phone-errors-only')));
    await t.pump();
    expect(find.text('GymBuddy 0.14.0 starting'), findsNothing);
    expect(find.text('FATAL EXCEPTION: main'), findsOneWidget);
    await t.tap(find.byKey(const Key('phone-errors-only')));
    await t.pump();

    await t.tap(find.byKey(const Key('phone-level')));
    await t.pumpAndSettle();
    await t.tap(find.text('Warnings and up').last);
    await t.pumpAndSettle();
    expect(find.text('GymBuddy 0.14.0 starting'), findsNothing);
    expect(find.text('[vault] upload slow: 4.2 s'), findsOneWidget);

    await t.enterText(find.byKey(const Key('phone-search')), 'vault');
    await t.pump();
    expect(find.text('FATAL EXCEPTION: main'), findsNothing);
    expect(find.text('[vault] upload slow: 4.2 s'), findsOneWidget);
    await t.enterText(find.byKey(const Key('phone-search')), '');
    await t.pump();

    await t.tap(find.byKey(const Key('phone-follow'))); // pause
    await t.pump();
    adb.streams.last.emit(['11-01 21:30:00.000 31993 32005 W flutter : after the pause']);
    await t.pump(const Duration(milliseconds: 250));
    expect(find.text('after the pause'), findsNothing);
    await t.tap(find.byKey(const Key('phone-follow'))); // follow
    await t.pump();
    expect(find.text('after the pause'), findsOneWidget);

    await t.tap(find.byKey(const Key('phone-clear')));
    await t.pump();
    expect(find.byKey(const Key('phone-log-empty')), findsOneWidget);
    expect(adb.calls.map((c) => c.join(' ')).join('\n'), isNot(contains('logcat -c')));
  });

  testWidgets('copy phone report, copy and export the log, launch app', (t) async {
    mockClipboard(t);
    String? savedText;
    final old = saveTextFile;
    saveTextFile = (n, s) async {
      savedText = s;
      return r'C:\Temp\phone.txt';
    };
    addTearDown(() => saveTextFile = old);
    final adb = FakeAdbRunner();
    await pumpPhone(t, adb);
    await t.tap(find.byKey(const Key('copy-phone-report')));
    await t.pump();
    expect(clip, startsWith('GymBuddy phone report'));
    expect(clip, contains('FATAL EXCEPTION: main'));
    expect(clip, isNot(contains('some other process')));
    await t.tap(find.byKey(const Key('phone-copy')));
    await t.pump();
    expect(clip!.split('\n'), hasLength(13), reason: '17 GymBuddy lines minus 4 known-noise lines');
    await t.tap(find.byKey(const Key('phone-export')));
    await t.pump();
    await t.pump(const Duration(milliseconds: 100));
    expect(savedText, clip);
    await t.tap(find.byKey(const Key('launch-app')));
    for (var i = 0; i < 10; i++) {
      await t.pump(const Duration(milliseconds: 200)); // the earlier snackbar leaves first
    }
    expect(adb.calls.map((c) => c.last), contains(startsWith('am start -n com.gymbuddy.app/')));
    expect(find.text('Opening GymBuddy on the phone.'), findsOneWidget);
  });

  testWidgets('leaving the tab and closing the window kill every adb process', (t) async {
    final adb = FakeAdbRunner();
    await pumpPhone(t, adb);
    expect(adb.liveStreams, 1);
    await t.tap(find.text('Devices'));
    await t.pump();
    await t.pump(const Duration(milliseconds: 400));
    expect(adb.liveStreams, 0);
    expect(adb.killAllCalls, greaterThanOrEqualTo(1));
    final calls = adb.calls.length;
    await t.pump(const Duration(seconds: 10));
    expect(adb.calls.length, calls, reason: 'no sampling while the tab is hidden');

    await t.ensureVisible(find.byKey(const Key('phone-tab')));
    await t.tap(find.byKey(const Key('phone-tab')));
    await t.pump();
    await t.pump(const Duration(milliseconds: 400));
    expect(adb.liveStreams, 1);
    await t.pumpWidget(const SizedBox()); // window closed
    await t.pump();
    expect(adb.liveStreams, 0);
  });

  testWidgets('not running: plain hint in the log area', (t) async {
    await pumpPhone(t, FakeAdbRunner()..pid = '');
    expect(find.text('Not running'), findsOneWidget);
    expect(find.text('Launch app'), findsOneWidget);
    expect(find.textContaining('GymBuddy is not running on the phone'), findsOneWidget);
  });

  testWidgets('not installed: says so, Launch is off', (t) async {
    await pumpPhone(
      t,
      FakeAdbRunner()
        ..pid = ''
        ..installed = false,
    );
    expect(find.text('GymBuddy is not installed on this phone'), findsOneWidget);
    expect(t.widget<ButtonStyleButton>(find.byKey(const Key('launch-app'))).onPressed, isNull);
  });

  for (final (devices, title, fix) in [
    ('List of devices attached\n\n', 'No phone connected', 'USB debugging'),
    ('List of devices attached\nR58N unauthorized\n', 'The phone has not allowed this computer yet', 'tap Allow'),
    ('List of devices attached\nR58N offline\n', 'The phone is offline', 'plug it in again'),
  ]) {
    testWidgets('state: $title', (t) async {
      await pumpPhone(t, FakeAdbRunner()..devices = devices);
      expect(find.text(title), findsOneWidget);
      expect(find.textContaining(fix), findsOneWidget);
      expect(find.byKey(const Key('phone-stats')), findsNothing);
    });
  }

  testWidgets('adb missing: explains and lets the user choose adb.exe', (t) async {
    final old = pickAdbFile;
    var asked = 0;
    pickAdbFile = () async {
      asked++;
      return null;
    };
    addTearDown(() => pickAdbFile = old);
    await pumpPhone(t, FakeAdbRunner(), adbFound: false);
    expect(find.textContaining('was not found'), findsOneWidget);
    await t.tap(find.byKey(const Key('choose-adb')));
    await t.pump();
    expect(asked, 1);
  });

  for (final dark in [false, true]) {
    testWidgets('fits the 900x600 minimum window${dark ? ' (dark)' : ''}', (t) async {
      if (dark) {
        t.platformDispatcher.platformBrightnessTestValue = Brightness.dark;
        addTearDown(t.platformDispatcher.clearPlatformBrightnessTestValue);
      }
      await pumpPhone(t, FakeAdbRunner(), size: const Size(900, 600));
      expect(t.takeException(), isNull);
    });
  }
}
