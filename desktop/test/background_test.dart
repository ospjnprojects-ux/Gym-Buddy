// ADDENDUM S1: closing the window never stops the server; one first-time notice; the start-with-Windows switch.
import 'dart:io';
import 'dart:ui' show AppExitResponse;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gymbuddy_server_gui/api.dart';
import 'package:gymbuddy_server_gui/controller.dart';
import 'package:gymbuddy_server_gui/main.dart';
import 'package:gymbuddy_server_gui/ui.dart';

import 'fake_adb.dart';
import 'fake_api.dart';

class MemPrefs implements PrefsStore {
  final Map<String, dynamic> data = {};
  @override
  Future<Map<String, dynamic>> read() async => Map.of(data);
  @override
  Future<void> write(Map<String, dynamic> values) async {
    data
      ..clear()
      ..addAll(values);
  }
}

class Rig {
  final ServerController c;
  final FakeAdminApi api;
  final MemPrefs prefs;
  final List<List<String>> cli;
  Rig(this.c, this.api, this.prefs, this.cli);
}

Future<Rig> pumpRig(WidgetTester t, {List<ClientInfo> clients = const []}) async {
  t.view.physicalSize = const Size(1200, 900);
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.reset);
  const paths = RepoPaths(r'C:\Repo\GymBuddy');
  final api = FakeAdminApi(clientList: clients);
  final prefs = MemPrefs();
  final cli = <List<String>>[];
  var on = false;
  final c = ServerController(
    api: api,
    paths: paths,
    prefs: prefs,
    fileExists: (p) => true,
    cliRunner: (exe, args, cwd, env) async {
      cli.add(args.sublist(1));
      if (args.last == 'on') on = true;
      if (args.last == 'off') on = false;
      return ProcessResult(1, 0, 'Start with Windows: ${on ? 'ON' : 'OFF'} (task)', '');
    },
  );
  await t.pumpWidget(
    GymBuddyServerApp(
      home: ServerHome(controller: c, paths: paths, autoStartPolling: false, phone: fakePhone(FakeAdbRunner())),
    ),
  );
  await t.runAsync(c.poll);
  await t.runAsync(c.refreshAutostart);
  await t.pump();
  return Rig(c, api, prefs, cli);
}

void main() {
  testWidgets('closing the window: first time one notice, then silent; never asks about devices, never stops', (t) async {
    final r = await pumpRig(
      t,
      clients: const [ClientInfo(id: 'a', kind: 'app'), ClientInfo(id: 'b', kind: 'browser')],
    );
    expect(r.c.devicesConnected, 2);

    final first = t.binding.handleRequestAppExit();
    await t.pump();
    await t.pump(const Duration(milliseconds: 300));
    expect(find.byKey(const Key('exit-notice')), findsOneWidget);
    expect(
      find.descendant(of: find.byKey(const Key('exit-notice')), matching: find.textContaining('keeps running')),
      findsOneWidget,
    );
    expect(find.textContaining('Stop the server and close'), findsNothing);
    expect(find.byType(AlertDialog), findsOneWidget, reason: 'only the one-line notice');
    await t.tap(find.text('OK'));
    await t.pump();
    await t.pump(const Duration(milliseconds: 300));
    expect(await first, AppExitResponse.exit);
    expect(r.api.shutdownCalls, 0, reason: 'closing the window must not stop the server');
    expect(r.api.up, isTrue);

    final second = t.binding.handleRequestAppExit();
    await t.pump();
    await t.pump(const Duration(milliseconds: 300));
    expect(find.byKey(const Key('exit-notice')), findsNothing);
    expect(await second, AppExitResponse.exit);
    expect(r.api.shutdownCalls, 0);
    expect(r.api.up, isTrue);
  });

  testWidgets('Devices tab switch: off by default, turning it on explains first and can be cancelled', (t) async {
    final r = await pumpRig(t);
    final sw = find.byKey(const Key('autostart-switch'));
    expect(sw, findsOneWidget);
    expect(t.widget<SwitchListTile>(sw).value, isFalse);

    await t.tap(sw);
    await t.pump();
    await t.pump(const Duration(milliseconds: 300));
    expect(find.byKey(const Key('autostart-confirm')), findsOneWidget);
    expect(find.textContaining('Task Scheduler'), findsOneWidget);
    expect(find.textContaining('needs no administrator rights'), findsOneWidget);
    await t.tap(find.text('Cancel'));
    await t.pump();
    await t.pump(const Duration(milliseconds: 300));
    expect(t.widget<SwitchListTile>(sw).value, isFalse);
    expect(r.cli.where((a) => a.last == 'on'), isEmpty, reason: 'cancel changes nothing');

    await t.tap(sw);
    await t.pump();
    await t.pump(const Duration(milliseconds: 300));
    await t.tap(find.text('Turn on'));
    await t.pump();
    await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 100)));
    await t.pump(const Duration(milliseconds: 300));
    expect(r.cli.where((a) => a.last == 'on'), hasLength(1));
    expect(t.widget<SwitchListTile>(sw).value, isTrue);
    expect(find.textContaining('start by itself when you sign in'), findsOneWidget);

    await t.tap(sw); // turning off needs no confirmation
    await t.pump();
    await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 100)));
    await t.pump(const Duration(milliseconds: 300));
    expect(r.cli.where((a) => a.last == 'off'), hasLength(1));
    expect(t.widget<SwitchListTile>(sw).value, isFalse);
  });
}
