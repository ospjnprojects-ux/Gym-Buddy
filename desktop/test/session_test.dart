// ADDENDUM C2: the sign-in state machine (connection, first run, sign-in, pending/claim, sign out) and the
// DPAPI session store, all against the fake server. No real server, no server\data.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:gymbuddy_server_gui/api.dart';
import 'package:gymbuddy_server_gui/control_api.dart';
import 'package:gymbuddy_server_gui/session.dart';
import 'package:gymbuddy_server_gui/session_store.dart';

import 'fake_control_server.dart';

class Rig {
  final FakeControlServer server;
  final MemorySessionStore store;
  final MemoryHistoryStore history;
  final PanelSession session;
  final List<String> logs;
  Rig._(this.server, this.store, this.history, this.session, this.logs);

  factory Rig({
    String kind = 'local',
    StoredSession? stored,
    bool failSave = false,
    String? startProblem,
    void Function(FakeControlServer)? onStart,
  }) {
    final s = FakeControlServer(clientKind: kind);
    final store = MemorySessionStore(stored: stored, failSave: failSave);
    final history = MemoryHistoryStore();
    final logs = <String>[];
    final admin = HttpAdminApi(baseUrl: 'http://127.0.0.1:8000', tokenFile: writeTempAdminToken(s), client: s.client);
    final session = PanelSession(
      clientFor: (url) => ControlClient(baseUrl: url, client: s.client, log: logs.add),
      localAccess: HttpLocalAccessApi(admin),
      store: store,
      history: history,
      deviceName: 'Windows panel on TESTPC',
      startLocalServer: () async {
        onStart?.call(s);
        return startProblem;
      },
      claimEvery: const Duration(hours: 1), // tests call pollClaim themselves
      now: () => s.now,
    );
    return Rig._(s, store, history, session, logs);
  }
}

void main() {
  test('first run on THIS PC: create the login, then signed in at FULL with the token stored', () async {
    final r = Rig();
    await r.session.init();
    expect(r.session.stage, PanelStage.choose);
    await r.session.chooseThisPc();
    expect(r.session.stage, PanelStage.firstRun);

    await r.session.createFirstLogin('Owner', 'short', 'short');
    expect(r.session.error, contains('10 characters'));
    await r.session.createFirstLogin('owner', 'correct horse 1', 'correct horse 2');
    expect(r.session.error, contains('not the same'));
    await r.session.createFirstLogin('o', 'correct horse 1', 'correct horse 1');
    expect(r.session.error, contains('3-32'));
    expect(r.server.operators, isEmpty, reason: 'checked on the panel first');

    await r.session.createFirstLogin('Owner', 'correct horse 1', 'correct horse 1');
    expect(r.session.error, isNull);
    expect(r.session.stage, PanelStage.ready);
    expect(r.server.operators.keys, ['owner']);
    final s = r.store.stored!;
    expect(s.kind, ServerKind.thisPc);
    expect(s.level, ControlLevel.full);
    expect(s.operator, 'owner');
    expect(s.token, startsWith('gbc_'));
    expect(s.toString(), isNot(contains(s.token)));
    // the code came from the admin side, the pairing went through /control
    expect(r.server.requests, containsAll(['POST /admin/control/pairing', 'POST /control/pair', 'GET /control/me']));
    for (final secret in [s.token, 'correct horse 1']) {
      expect(r.logs.join('\n'), isNot(contains(secret)));
    }
  });

  test('THIS PC with the server off: Start, then sign in', () async {
    final r = Rig(onStart: (s) => s.up = true);
    r.server.up = false;
    r.server.addOperator('owner', 'correct horse 1');
    await r.session.init();
    await r.session.chooseThisPc();
    expect(r.session.stage, PanelStage.signIn);
    expect(r.session.localServerUp, isFalse);
    await r.session.startThisPcServer();
    expect(r.session.localServerUp, isTrue);
    expect(r.session.stage, PanelStage.signIn);
    await r.session.signIn(operator: 'owner', password: 'correct horse 1');
    expect(r.session.stage, PanelStage.ready);
  });

  test('THIS PC start failure is shown plainly', () async {
    final r = Rig(startProblem: "The server didn't start. Another program is already using port 8000.");
    r.server.up = false;
    await r.session.init();
    await r.session.chooseThisPc();
    await r.session.startThisPcServer();
    expect(r.session.error, contains('port 8000'));
    expect(r.session.localServerUp, isFalse);
  });

  test('THIS PC wrong password, then locked: plain messages with the unlock time', () async {
    final r = Rig();
    r.server.addOperator('owner', 'correct horse 1');
    await r.session.init();
    await r.session.chooseThisPc();
    expect(r.session.stage, PanelStage.signIn);
    await r.session.signIn(operator: 'owner', password: 'wrong one 1');
    expect(r.session.error, startsWith('Wrong login name or password'));
    for (var i = 0; i < 4; i++) {
      await r.session.signIn(operator: 'owner', password: 'wrong one 1');
    }
    expect(r.session.error, contains('locked'));
    expect(r.session.error, contains('Try again after'));
    expect(r.session.stage, PanelStage.signIn);
    r.server.operators['owner']!.disabled = true;
    r.server.operators['owner']!.lockedUntil = null;
    await r.session.signIn(operator: 'owner', password: 'correct horse 1');
    expect(r.session.error, contains('switched off'));
    expect(r.store.stored, isNull);
  });

  test('THIS PC on an older server says it needs an update', () async {
    final r = Rig()..server.noControl = true;
    await r.session.init();
    await r.session.chooseThisPc();
    expect(r.session.error, contains("doesn't support"));
  });

  test('ANOTHER SERVER: remote off, then pending, approved, ready; address remembered', () async {
    final r = Rig(kind: 'lan')..server.addOperator('owner', 'correct horse 1');
    await r.session.init();
    expect(await r.session.chooseRemote('not an address !'), isFalse);
    expect(r.session.error, contains('192.168.1.20:8000'));
    expect(await r.session.chooseRemote('192.168.1.20'), isTrue);
    expect(r.session.stage, PanelStage.signIn);
    expect(r.session.baseUrl, 'http://192.168.1.20:8000');

    await r.session.signIn(operator: 'owner', password: 'correct horse 1', code: '');
    expect(r.session.error, contains('pairing code'));

    await r.session.signIn(operator: 'owner', password: 'correct horse 1', code: r.server.newCode());
    expect(r.session.error, contains('Remote control is switched off'));
    expect(r.server.requests.where((x) => x.startsWith('POST /admin')), isEmpty, reason: 'never the admin key remotely');

    r.server.remoteEnabled = true;
    await r.session.signIn(operator: 'owner', password: 'correct horse 1', code: r.server.newCode(), level: ControlLevel.control);
    expect(r.session.stage, PanelStage.pending);
    expect(r.session.pendingOperator, 'owner');
    await r.session.pollClaim();
    expect(r.session.stage, PanelStage.pending);

    r.server.approve(r.server.devices.keys.single);
    await r.session.pollClaim();
    expect(r.session.stage, PanelStage.ready);
    expect(r.store.stored!.kind, ServerKind.remote);
    expect(r.store.stored!.level, ControlLevel.control);
    expect(r.history.items, ['http://192.168.1.20:8000']);
    expect(r.history.items.join(), isNot(contains('gbc_')));
    expect(r.server.requests.where((x) => x.startsWith('GET /admin') || x.startsWith('POST /admin')), isEmpty);
    final secret = r.server.devices.values.single.claimSecret!;
    expect(r.logs.join('\n'), isNot(contains(secret)));
    expect(r.logs.join('\n'), isNot(contains(r.store.stored!.token)));
  });

  test('ANOTHER SERVER: refused while pending goes back to sign-in with a reason', () async {
    final r = Rig(kind: 'lan')
      ..server.remoteEnabled = true
      ..server.addOperator('owner', 'correct horse 1');
    await r.session.init();
    await r.session.chooseRemote('192.168.1.20:8000');
    await r.session.signIn(operator: 'owner', password: 'correct horse 1', code: r.server.newCode());
    r.server.revoke(r.server.devices.keys.single);
    await r.session.pollClaim();
    expect(r.session.stage, PanelStage.signIn);
    expect(r.session.error, contains('refused'));
  });

  test('ANOTHER SERVER: rate limit and lost network keep waiting with a notice', () async {
    final r = Rig(kind: 'lan')
      ..server.remoteEnabled = true
      ..server.addOperator('owner', 'correct horse 1');
    await r.session.init();
    await r.session.chooseRemote('192.168.1.20:8000');
    await r.session.signIn(operator: 'owner', password: 'correct horse 1', code: r.server.newCode());
    r.server.rateLimitAfterS = 90;
    await r.session.pollClaim();
    expect(r.session.stage, PanelStage.pending);
    expect(r.session.notice, contains('slow down'));
    expect(r.session.nextClaimAt, r.server.now.add(const Duration(seconds: 90)));
    r.server
      ..rateLimitAfterS = null
      ..up = false;
    await r.session.pollClaim();
    expect(r.session.stage, PanelStage.pending);
    expect(r.session.notice, contains("Can't reach"));
    r.session.cancelPending();
    expect(r.session.stage, PanelStage.signIn);
  });

  test('ANOTHER SERVER: https needed through a tunnel; wrong code is one plain sentence', () async {
    final r = Rig(kind: 'tunnel')
      ..server.remoteEnabled = true
      ..server.addOperator('owner', 'correct horse 1');
    await r.session.init();
    await r.session.chooseRemote('http://gym.example.com');
    await r.session.signIn(operator: 'owner', password: 'correct horse 1', code: r.server.newCode());
    expect(r.session.error, contains('https'));
    r.server.https = true;
    await r.session.signIn(operator: 'owner', password: 'correct horse 1', code: 'WRONG-CODE9');
    expect(r.session.error, contains('Check the pairing code'));
    // expired code: same constant answer
    final old = r.server.newCode(ttl: const Duration(seconds: 1));
    r.server.now = r.server.now.add(const Duration(minutes: 6));
    await r.session.signIn(operator: 'owner', password: 'correct horse 1', code: old);
    expect(r.session.error, contains('5 minutes'));
  });

  test('stored sign-in opens straight to ready; sign out deletes it and revokes the panel on THIS PC', () async {
    final r = Rig();
    r.server.addOperator('owner', 'correct horse 1');
    await r.session.init();
    await r.session.chooseThisPc();
    await r.session.signIn(operator: 'owner', password: 'correct horse 1');
    final stored = r.store.stored!;

    final again = Rig(stored: stored);
    await again.session.init();
    expect(again.session.stage, PanelStage.ready);
    expect(again.session.client!.signedIn, isTrue);

    final gen = r.session.generation;
    await r.session.signOut();
    expect(r.store.stored, isNull);
    expect(r.session.stage, PanelStage.choose);
    expect(r.session.generation, gen + 1);
    expect(r.server.devices.values.single.status, 'revoked');
    expect(r.session.client!.signedIn, isFalse);
  });

  test('session ended by the server (revoked): back to sign-in, said plainly, store cleared', () async {
    final r = Rig();
    r.server.addOperator('owner', 'correct horse 1');
    await r.session.init();
    await r.session.chooseThisPc();
    await r.session.signIn(operator: 'owner', password: 'correct horse 1');
    await r.session.sessionEnded('This panel was revoked.');
    expect(r.session.stage, PanelStage.signIn);
    expect(r.session.error, 'This panel was revoked.');
    expect(r.store.stored, isNull);
    await r.session.sessionEnded('twice'); // ignored once not ready
    expect(r.session.error, 'This panel was revoked.');
  });

  test('a sign-in that cannot be protected still works for this run and says so', () async {
    final r = Rig(failSave: true);
    r.server.addOperator('owner', 'correct horse 1');
    await r.session.init();
    await r.session.chooseThisPc();
    await r.session.signIn(operator: 'owner', password: 'correct horse 1');
    expect(r.session.stage, PanelStage.ready);
    expect(r.session.notice, contains('sign in again next time'));
  });

  test('history keeps the newest 8 without duplicates', () {
    var h = <String>[];
    for (var i = 0; i < 10; i++) {
      h = pushHistory(h, 'http://h$i:8000');
    }
    h = pushHistory(h, 'http://h5:8000');
    expect(h.first, 'http://h5:8000');
    expect(h.length, 8);
    expect(h.where((x) => x == 'http://h5:8000').length, 1);
  });

  group('DPAPI session store (real Windows DPAPI, temp folder)', () {
    late Directory dir;
    setUp(() => dir = Directory.systemTemp.createTempSync('gb_c2_dpapi_'));
    tearDown(() => dir.deleteSync(recursive: true));

    test('round trip; the file never contains the token in clear; damaged file = signed out', () async {
      final store = DpapiSessionStore('${dir.path}\\session.dat');
      expect(await store.load(), isNull);
      const s = StoredSession(
        kind: ServerKind.remote,
        baseUrl: 'http://192.168.1.20:8000',
        token: 'gbc_THIS_MUST_NOT_BE_READABLE_123',
        deviceId: 'd1',
        operator: 'owner',
        level: ControlLevel.control,
      );
      expect(await store.save(s), isTrue);
      final raw = File('${dir.path}\\session.dat').readAsBytesSync();
      expect(String.fromCharCodes(raw), isNot(contains('gbc_THIS')));
      expect(String.fromCharCodes(raw), isNot(contains('192.168')));
      final back = await store.load();
      expect(back!.token, s.token);
      expect(back.level, ControlLevel.control);
      expect(back.kind, ServerKind.remote);
      raw[raw.length - 3] ^= 0xFF;
      File('${dir.path}\\session.dat').writeAsBytesSync(raw);
      expect(await store.load(), isNull);
      await store.clear();
      expect(File('${dir.path}\\session.dat').existsSync(), isFalse);
      expect(store.description, contains('Windows'));
    });

    test('history file holds addresses only', () async {
      final h = FileHistoryStore('${dir.path}\\sub\\servers.json');
      expect(await h.load(), isEmpty);
      await h.save(['http://192.168.1.20:8000']);
      expect(await h.load(), ['http://192.168.1.20:8000']);
    });

    test('panel files live under LOCALAPPDATA, never the server data folder', () {
      expect(panelDataDir({'LOCALAPPDATA': r'C:\Users\x\AppData\Local'}), r'C:\Users\x\AppData\Local\GymBuddy\ControlPanel');
      expect(panelDataDir({'USERPROFILE': r'C:\Users\x'}), r'C:\Users\x\AppData\Local\GymBuddy\ControlPanel');
    });
  });
}
