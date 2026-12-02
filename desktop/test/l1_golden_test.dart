// Goldens of the Console and Phone (USB) tabs (ADDENDUM L1), light + dark, with data and empty/off
// states, rendered with REAL fonts (Roboto, Material icons, Consolas) so a person can read them.
// Regenerate: flutter test test/l1_golden_test.dart --update-goldens
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gymbuddy_server_gui/api.dart';
import 'package:gymbuddy_server_gui/controller.dart';
import 'package:gymbuddy_server_gui/main.dart';
import 'package:gymbuddy_server_gui/ui.dart';

import 'console_fixtures.dart';
import 'fake_adb.dart';
import 'fake_api.dart';

Future<ByteData> _font(String path) async => ByteData.sublistView(await File(path).readAsBytes());

Future<void> _loadRealFonts() async {
  final root = Platform.environment['FLUTTER_ROOT'] ?? r'C:\src\flutter';
  final dir = '$root/bin/cache/artifacts/material_fonts';
  final roboto = FontLoader('Roboto');
  for (final f in ['regular', 'medium', 'bold', 'black', 'light']) {
    roboto.addFont(_font('$dir/roboto-$f.ttf'));
  }
  await roboto.load();
  await (FontLoader('MaterialIcons')..addFont(_font('$dir/materialicons-regular.otf'))).load();
  final mono = FontLoader('Consolas');
  for (final f in [r'C:\Windows\Fonts\consola.ttf', r'C:\Windows\Fonts\consolab.ttf']) {
    if (File(f).existsSync()) mono.addFont(_font(f));
  }
  await mono.load();
}

const _shot = Key('shot');
const _size = Size(1200, 760);

Future<void> _home(
  WidgetTester t,
  Brightness b, {
  required FakeAdminApi api,
  FakeAdbRunner? adb,
  bool adbFound = true,
}) async {
  t.view.physicalSize = _size;
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.reset);
  t.platformDispatcher.platformBrightnessTestValue = b;
  addTearDown(t.platformDispatcher.clearPlatformBrightnessTestValue);
  const paths = RepoPaths(r'C:\Repo\GymBuddy');
  final c = ServerController(api: api, paths: paths);
  await t.pumpWidget(
    RepaintBoundary(
      key: _shot,
      child: GymBuddyServerApp(
        home: ServerHome(
          controller: c,
          paths: paths,
          autoStartPolling: false,
          phone: fakePhone(adb ?? FakeAdbRunner(), adbFound: adbFound),
        ),
      ),
    ),
  );
  await t.runAsync(c.poll);
  await t.pump();
  final tab = adb == null ? 'console-tab' : 'phone-tab';
  await t.tap(find.byKey(Key(tab)));
  await t.pump();
  await t.pump(const Duration(milliseconds: 400));
  await t.runAsync(c.poll);
  await t.pump();
}

Future<void> _snap(WidgetTester t, String name, Brightness b) async {
  await t.pump(const Duration(milliseconds: 300));
  await expectLater(find.byKey(_shot), matchesGoldenFile('goldens/l1_$name${b == Brightness.dark ? '_dark' : ''}.png'));
}

void main() {
  setUpAll(_loadRealFonts);

  for (final b in Brightness.values) {
    testWidgets('golden console live log ${b.name}', (t) async {
      await _home(t, b, api: consoleApi());
      await _snap(t, 'console_live', b);
    });

    testWidgets('golden console errors (one expanded) ${b.name}', (t) async {
      await _home(t, b, api: consoleApi());
      await t.tap(find.textContaining('Errors ('));
      await t.pump();
      await t.tap(find.text("KeyError: 'content-length'"));
      await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      await t.pump();
      await _snap(t, 'console_errors', b);
    });

    testWidgets('golden console activity ${b.name}', (t) async {
      await _home(t, b, api: consoleApi());
      await t.tap(find.text('Activity'));
      await t.pump();
      await _snap(t, 'console_activity', b);
    });

    testWidgets('golden console server off ${b.name}', (t) async {
      await _home(t, b, api: consoleApi()..up = false);
      await _snap(t, 'console_off', b);
    });

    testWidgets('golden console old server ${b.name}', (t) async {
      await _home(t, b, api: consoleApi()..consoleMissing = true);
      await _snap(t, 'console_missing', b);
    });

    testWidgets('golden phone connected with log ${b.name}', (t) async {
      final adb = FakeAdbRunner();
      await _home(t, b, api: FakeAdminApi(), adb: adb);
      adb.streams.last.emit(sample('logcat_threadtime.txt').split('\n'));
      await t.pump(const Duration(milliseconds: 250));
      await _snap(t, 'phone_connected', b);
    });

    testWidgets('golden phone not running ${b.name}', (t) async {
      await _home(t, b, api: FakeAdminApi(), adb: FakeAdbRunner()..pid = '');
      await _snap(t, 'phone_not_running', b);
    });

    testWidgets('golden phone unauthorised ${b.name}', (t) async {
      await _home(
        t,
        b,
        api: FakeAdminApi(),
        adb: FakeAdbRunner()..devices = 'List of devices attached\nR58N unauthorized\n',
      );
      await _snap(t, 'phone_unauthorized', b);
    });

    testWidgets('golden phone none ${b.name}', (t) async {
      await _home(t, b, api: FakeAdminApi(), adb: FakeAdbRunner()..devices = 'List of devices attached\n\n');
      await _snap(t, 'phone_none', b);
    });
  }

  testWidgets('golden phone adb missing light', (t) async {
    await _home(t, Brightness.light, api: FakeAdminApi(), adb: FakeAdbRunner(), adbFound: false);
    await _snap(t, 'phone_no_adb', Brightness.light);
  });

  testWidgets('golden console minimum window 900x600 light', (t) async {
    await _home(t, Brightness.light, api: consoleApi());
    t.view.physicalSize = const Size(900, 600);
    await t.pump();
    await _snap(t, 'console_live_900', Brightness.light);
  });

  testWidgets('golden phone minimum window 900x600 dark', (t) async {
    final adb = FakeAdbRunner();
    await _home(t, Brightness.dark, api: FakeAdminApi(), adb: adb);
    adb.streams.last.emit(sample('logcat_threadtime.txt').split('\n'));
    t.view.physicalSize = const Size(900, 600);
    await t.pump(const Duration(milliseconds: 250));
    await _snap(t, 'phone_connected_900', Brightness.dark);
  });
}
