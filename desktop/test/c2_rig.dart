// Shared set-up for the ADDENDUM C2 widget tests and goldens: the real panel screens and control panel,
// driven against FakeControlServer (MockClient). No real server, no network, no server\data.
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gymbuddy_server_gui/api.dart';
import 'package:gymbuddy_server_gui/control_api.dart';
import 'package:gymbuddy_server_gui/controller.dart';
import 'package:gymbuddy_server_gui/main.dart';
import 'package:gymbuddy_server_gui/panel_ui.dart';
import 'package:gymbuddy_server_gui/session.dart';
import 'package:gymbuddy_server_gui/session_store.dart';

import 'fake_adb.dart';
import 'fake_control_server.dart';

Future<ByteData> _font(String path) async => ByteData.sublistView(await File(path).readAsBytes());

/// Real Roboto, Material icons and Consolas, so goldens are readable by a person.
Future<void> loadRealFonts() async {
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

const shotKey = Key('shot');
const repoPaths = RepoPaths(r'C:\Repo\GymBuddy');

class PanelRig {
  final FakeControlServer server;
  final MemorySessionStore store;
  final MemoryHistoryStore history;
  late final PanelSession session;
  late final HttpAdminApi admin;
  ServerController? controller;
  final List<String> logs = [];

  PanelRig({String kind = 'local', StoredSession? stored, List<String> history = const [], String? localProblem})
    : server = FakeControlServer(clientKind: kind),
      store = MemorySessionStore(stored: stored),
      history = MemoryHistoryStore(history) {
    admin = HttpAdminApi(baseUrl: 'http://127.0.0.1:8000', tokenFile: writeTempAdminToken(server), client: server.client);
    session = PanelSession(
      clientFor: (url) => ControlClient(baseUrl: url, client: server.client, log: logs.add),
      localAccess: HttpLocalAccessApi(admin, now: () => server.now),
      localUnavailableReason: localProblem,
      store: store,
      history: this.history,
      deviceName: 'Windows panel on GYM-PC',
      startLocalServer: () async {
        server.up = true;
        return null;
      },
      claimEvery: const Duration(seconds: 70),
      now: () => server.now,
    );
  }

  Widget app() => RepaintBoundary(
    key: shotKey,
    child: GymBuddyServerApp(
      home: PanelRoot(
        session: session,
        homeBuilder: (s) => buildSignedInHome(
          s,
          paths: repoPaths,
          port: 8000,
          admin: admin,
          access: HttpLocalAccessApi(admin, now: () => server.now),
          storage:
              r'The sign-in is kept encrypted for your Windows user only (Windows Data Protection) in '
              r'C:\Users\owner\AppData\Local\GymBuddy\ControlPanel\session.dat. Your password is never stored. Sign out deletes it.',
          phone: fakePhone(FakeAdbRunner()),
          autoStartPolling: false,
          now: () => server.now,
          onController: (c) => controller = c,
        ),
      ),
    ),
  );

  /// Signs in on THIS PC as owner (FULL) without the screens.
  Future<void> signInThisPc() async {
    server.addOperator('owner', 'correct horse 1');
    await session.init();
    await session.chooseThisPc();
    await session.signIn(operator: 'owner', password: 'correct horse 1');
    expect(session.stage, PanelStage.ready, reason: session.error);
  }

  /// Signs in to ANOTHER server at [level] (pending -> approved -> claimed) without the screens.
  Future<void> signInRemote(ControlLevel level) async {
    server
      ..remoteEnabled = true
      ..addOperator('coach', 'correct horse 1');
    await session.init();
    await session.chooseRemote('192.168.1.20:8000');
    await session.signIn(operator: 'coach', password: 'correct horse 1', code: server.newCode(), level: level);
    server.approve(server.devices.keys.last);
    await session.pollClaim();
    expect(session.stage, PanelStage.ready, reason: session.error);
  }
}

Future<void> setView(WidgetTester t, Brightness b, {Size size = const Size(1200, 760)}) async {
  t.view.physicalSize = size;
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.reset);
  t.platformDispatcher.platformBrightnessTestValue = b;
  addTearDown(t.platformDispatcher.clearPlatformBrightnessTestValue);
}

/// Lets MockClient answers and the resulting rebuilds through (no pumpAndSettle: spinners never settle).
Future<void> settle(WidgetTester t, [int frames = 12]) async {
  for (var i = 0; i < frames; i++) {
    await t.pump(const Duration(milliseconds: 20));
  }
}

Future<void> openTab(WidgetTester t, PanelRig r, String key) async {
  // ten tabs scroll sideways when the window is narrow: bring the tab into view first
  await t.ensureVisible(find.byKey(Key(key)));
  await t.pump();
  await t.tap(find.byKey(Key(key)));
  await settle(t);
  await t.runAsync(r.controller!.poll);
  await settle(t);
}
