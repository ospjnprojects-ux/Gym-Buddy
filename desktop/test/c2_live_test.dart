// Opt-in ADDENDUM C2 check against the REAL server code: a TEMP server on a spare port with a throwaway data dir
// (never port 8000, never server\data). Start it yourself, then:
//   $env:GYMBUDDY_C2_LIVE='1'; $env:GYMBUDDY_PORT='8031'; $env:GYMBUDDY_DATA='<temp dir>'; flutter test test/c2_live_test.dart
// Covers: first login through the admin side, local sign-in (approved at once), /control reads, the level
// gate on the panel, audit, and the remote flow (simulated tunnel headers): off -> https -> pending -> approve
// -> claim once -> revoke -> 401.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:gymbuddy_server_gui/api.dart';
import 'package:gymbuddy_server_gui/control_api.dart';
import 'package:gymbuddy_server_gui/session.dart';
import 'package:gymbuddy_server_gui/session_store.dart';
import 'package:http/http.dart' as http;

/// Makes requests look like they came through a tunnel (what Cloudflare / Funnel add).
class _Tunnel extends http.BaseClient {
  final bool https;
  final http.Client inner = http.Client();
  _Tunnel({this.https = true});
  @override
  Future<http.StreamedResponse> send(http.BaseRequest r) {
    r.headers['X-Forwarded-For'] = '203.0.113.7';
    r.headers['X-Forwarded-Proto'] = https ? 'https' : 'http';
    return inner.send(r);
  }
}

void main() {
  final env = Platform.environment;
  final port = int.tryParse(env['GYMBUDDY_PORT'] ?? '') ?? 8000;
  final data = env['GYMBUDDY_DATA'] ?? '';
  final skip = env['GYMBUDDY_C2_LIVE'] != '1' || port == 8000 || data.isEmpty || data.toLowerCase().contains(r'server\data')
      ? 'opt-in (needs GYMBUDDY_C2_LIVE=1, a non-8000 GYMBUDDY_PORT and a temp GYMBUDDY_DATA)'
      : null;

  test('real server: first run, local sign-in, control calls, remote pending flow', () async {
    final base = 'http://127.0.0.1:$port';
    final admin = HttpAdminApi(baseUrl: base, tokenFile: '$data\\admin_token');
    final access = HttpLocalAccessApi(admin);
    final logs = <String>[];
    final store = MemorySessionStore();
    final s = PanelSession(
      clientFor: (u) => ControlClient(baseUrl: u, log: logs.add),
      localAccess: access,
      localBaseUrl: base,
      store: store,
      history: MemoryHistoryStore(),
      deviceName: 'C2 live test panel',
    );
    await s.init();
    expect(await ControlClient(baseUrl: base).health(), isTrue, reason: 'start the temp server first');
    await s.chooseThisPc();
    expect(s.stage, PanelStage.firstRun, reason: s.error ?? 'a fresh data dir has no operators');
    await s.createFirstLogin('owner', 'live test password 1', 'live test password 1');
    expect(s.error, isNull);
    expect(s.stage, PanelStage.ready);
    expect(store.stored!.level, ControlLevel.full);

    final api = ControlAdminApi(client: s.client!, local: admin, level: store.stored!.level);
    final me = await api.me();
    expect(me.operator, 'owner');
    expect((await api.status()).port, port);
    expect(await api.users(), isA<List<UserInfo>>());
    expect((await api.events(n: 50)).hasEvents, isTrue);
    expect((await api.stats()).pid, greaterThan(0));
    expect(await api.backup(), endsWith('.db'));
    final audit = await api.audit(n: 50);
    expect(audit.map((a) => a.route), contains('/control/backup'));
    expect(audit.map((a) => a.route), contains('/control/pair'));

    // wrong password on THIS PC: plain message, then the right one still works
    await s.signOut();
    expect(store.stored, isNull);
    await s.chooseThisPc();
    await s.signIn(operator: 'owner', password: 'not the password');
    expect(s.error, startsWith('Wrong login name or password'));

    // ---- remote, through a simulated tunnel
    final remoteHttp = ControlClient(baseUrl: base, client: _Tunnel(https: false), log: logs.add);
    final remote = ControlClient(baseUrl: base, client: _Tunnel(), log: logs.add);
    Future<ControlFailure?> pairFails(ControlClient c) async {
      try {
        await c.pair(code: (await access.createPairing()).code, operator: 'owner', password: 'live test password 1', deviceName: 'remote');
        return null;
      } on ControlException catch (e) {
        return e.kind;
      }
    }

    expect(await pairFails(remote), ControlFailure.remoteOff);
    await access.setSettings(remoteEnabled: true);
    expect(await pairFails(remoteHttp), ControlFailure.httpsRequired);
    final code = await access.createPairing();
    expect(code.remaining(DateTime.now()).inSeconds, inInclusiveRange(290, 300));
    final p = await remote.pair(code: code.code, operator: 'owner', password: 'live test password 1', deviceName: 'remote', level: ControlLevel.control);
    expect(p.status, 'pending');
    expect((await remote.claim(p.deviceId, p.claimSecret!)).status, 'pending');
    await access.approvePanel(p.deviceId, level: ControlLevel.watch);
    final got = await remote.claim(p.deviceId, p.claimSecret!);
    expect(got.approved, isTrue);
    expect(got.level, ControlLevel.watch);
    await expectLater(remote.claim(p.deviceId, p.claimSecret!), throwsA(isA<ControlException>()));
    remote.token = got.token;
    final rapi = ControlAdminApi(client: remote, level: ControlLevel.watch);
    expect((await rapi.me()).level, ControlLevel.watch);
    // the panel blocks it; and when it is forced, the server refuses it too
    await expectLater(rapi.backup(), throwsA(isA<ControlException>()));
    rapi.level = ControlLevel.full;
    await expectLater(
      rapi.backup(),
      throwsA(isA<ControlException>().having((e) => e.kind, 'kind', ControlFailure.levelTooLow)),
    );
    await access.revokePanel(p.deviceId);
    await expectLater(
      rapi.status(),
      throwsA(isA<ControlException>().having((e) => e.kind, 'kind', ControlFailure.unauthorized)),
    );
    await access.setSettings(remoteEnabled: false);

    for (final secret in [got.token!, p.claimSecret!, 'live test password 1', code.code]) {
      expect(logs.join('\n'), isNot(contains(secret)));
    }
  }, skip: skip, timeout: const Timeout(Duration(minutes: 2)));
}
