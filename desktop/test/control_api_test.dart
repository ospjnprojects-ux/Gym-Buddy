// ADDENDUM C2: pure tests of the control client, error mapping, level matrix, addresses and countdown.
import 'package:flutter_test/flutter_test.dart';
import 'package:gymbuddy_server_gui/api.dart';
import 'package:gymbuddy_server_gui/control_api.dart';

import 'fake_control_server.dart';

void main() {
  group('level gating matrix', () {
    const expected = <PanelAction, ControlLevel>{
      PanelAction.view: ControlLevel.watch,
      PanelAction.ackErrors: ControlLevel.control,
      PanelAction.backup: ControlLevel.control,
      PanelAction.tunnel: ControlLevel.control,
      PanelAction.registration: ControlLevel.control,
      PanelAction.invites: ControlLevel.control,
      PanelAction.disableUser: ControlLevel.full,
      PanelAction.resetPassword: ControlLevel.full,
      PanelAction.purge: ControlLevel.full,
      PanelAction.shutdown: ControlLevel.full,
    };
    test('every action has the server level (control.py)', () {
      expect(PanelAction.values.toSet(), expected.keys.toSet());
      for (final e in expected.entries) {
        expect(requiredLevel(e.key), e.value, reason: e.key.name);
      }
    });
    test('allowed exactly when level >= needed; reason names both levels', () {
      for (final a in PanelAction.values) {
        for (final l in ControlLevel.values) {
          final why = levelBlockReason(a, l);
          if (l.index >= requiredLevel(a).index) {
            expect(why, isNull, reason: '${a.name}/${l.name}');
          } else {
            expect(why, contains(levelLabel(l)));
            expect(why, contains(levelLabel(requiredLevel(a))));
          }
        }
        expect(levelBlockReason(a, null), isNull, reason: 'no control login = old admin window');
      }
    });
  });

  group('error mapping', () {
    ControlException m(int s, Map<String, dynamic> b, [ControlCallKind k = ControlCallKind.call, int? ra]) =>
        mapControlError(s, b, kind: k, retryAfterS: ra);

    test('every failure gets its own plain sentence', () {
      expect(m(403, {'error': 'pairing_failed', 'message': 'pairing failed'}, ControlCallKind.pair).kind, ControlFailure.pairingFailed);
      expect(m(403, {'error': 'pairing_failed'}, ControlCallKind.pair).message, contains('5 minutes'));
      expect(m(403, {'error': 'pairing_failed'}, ControlCallKind.pair).message, contains('locked'));
      final off = m(403, {'error': 'forbidden', 'message': 'not available'}, ControlCallKind.pair);
      expect(off.kind, ControlFailure.remoteOff);
      expect(off.message, contains('gymbuddy remote on'));
      expect(m(403, {'error': 'forbidden'}, ControlCallKind.call).kind, ControlFailure.remoteOff);
      final refused = m(403, {'error': 'forbidden'}, ControlCallKind.claim);
      expect(refused.kind, ControlFailure.refused);
      expect(refused.message, contains('new pairing code'));
      final https = m(403, {'error': 'https_required', 'message': 'remote control needs https'});
      expect(https.kind, ControlFailure.httpsRequired);
      expect(https.message, contains('https'));
      final lan = m(403, {'error': 'https_required', 'message': 'plain http on the local network is switched off'});
      expect(lan.kind, ControlFailure.lanHttpOff);
      final low = m(403, {'error': 'level_too_low', 'message': 'this device may not do that (needs full)'});
      expect(low.kind, ControlFailure.levelTooLow);
      expect(low.message, contains('FULL'));
      final rl = m(429, {'error': 'rate_limited'}, ControlCallKind.pair, 120);
      expect(rl.kind, ControlFailure.rateLimited);
      expect(rl.message, contains('2 minutes'));
      expect(rl.retryAfterS, 120);
      expect(m(429, {}, ControlCallKind.pair, 30).message, contains('30 seconds'));
      expect(m(401, {'error': 'unauthorized'}).kind, ControlFailure.unauthorized);
      expect(m(404, {'detail': 'Not Found'}).kind, ControlFailure.tooOld);
      expect(m(404, {'detail': 'no such error'}).message, 'No such error.');
      expect(m(422, {'detail': []}, ControlCallKind.pair).message, contains('pairing code'));
      expect(m(500, {'error': 'server_error'}).kind, ControlFailure.server);
      expect(m(400, {'detail': 'mode must be open, invite or closed'}).message, 'Mode must be open, invite or closed.');
    });

    test('a ControlException is an ApiException (existing tabs show it)', () {
      expect(m(401, {}), isA<ApiException>());
      expect(m(401, {}).status, 401);
    });
  });

  group('addresses, codes, countdown', () {
    test('normalizeServerAddress', () {
      expect(normalizeServerAddress('192.168.1.20'), 'http://192.168.1.20:8000');
      expect(normalizeServerAddress(' 192.168.1.20:8123/ '), 'http://192.168.1.20:8123');
      expect(normalizeServerAddress('https://gym.example.com/'), 'https://gym.example.com');
      expect(normalizeServerAddress('https://gym.example.com:8443/x?y'), 'https://gym.example.com:8443');
      expect(normalizeServerAddress('http://laptop.tail1234.ts.net'), 'http://laptop.tail1234.ts.net:8000');
      expect(normalizeServerAddress(''), isNull);
      expect(normalizeServerAddress('ftp://x'), isNull);
      expect(normalizeServerAddress('http://user:pw@host'), isNull);
      expect(normalizeServerAddress('two words'), isNull);
      expect(isLoopbackAddress('http://127.0.0.1:8000'), isTrue);
      expect(isLoopbackAddress('http://192.168.1.20:8000'), isFalse);
    });

    test('pairing payload and code normalising', () {
      final p = parsePairingPayload('{"v":1,"addresses":["http://192.168.1.20:8000"],"code":"ABCDEFGHJK"}');
      expect(p!.addresses, ['http://192.168.1.20:8000']);
      expect(p.code, 'ABCDEFGHJK');
      expect(parsePairingPayload('not json'), isNull);
      expect(parsePairingPayload('{"code":"X"}'), isNull);
      expect(normalizePairingCode(' abcde-fghjk '), 'ABCDEFGHJK');
    });

    test('expiry countdown runs from expires_in_s on this clock', () {
      final t0 = DateTime(2026, 11, 3, 10);
      final c = PairingCode.fromJson({'code': 'ABCDE-FGHJK', 'expires_in_s': 300}, t0);
      expect(formatCountdown(c.remaining(t0)), '5:00');
      expect(formatCountdown(c.remaining(t0.add(const Duration(seconds: 1)))), '4:59');
      expect(formatCountdown(c.remaining(t0.add(const Duration(seconds: 241)))), '0:59');
      expect(c.expired(t0.add(const Duration(seconds: 299))), isFalse);
      expect(c.expired(t0.add(const Duration(seconds: 300))), isTrue);
      expect(formatCountdown(c.remaining(t0.add(const Duration(minutes: 9)))), '0:00');
      expect(c.toString(), isNot(contains('ABCDE')));
    });
  });

  group('ControlClient against the fake server', () {
    test('pair on this PC is approved at once; token goes only in the Authorization header', () async {
      final s = FakeControlServer()..addOperator('owner', 'correct horse 1');
      final logs = <String>[];
      final c = ControlClient(baseUrl: 'http://127.0.0.1:8000', client: s.client, log: logs.add);
      final code = s.newCode();
      final r = await c.pair(code: code, operator: 'Owner', password: 'correct horse 1', deviceName: 'pc', level: ControlLevel.full);
      expect(r.approved, isTrue);
      expect(r.level, ControlLevel.full);
      expect(r.toString(), isNot(contains(r.token!)));
      c.token = r.token;
      final me = await c.me();
      expect(me.operator, 'owner');
      expect(me.level, ControlLevel.full);
      // the code is single use
      await expectLater(
        c.pair(code: code, operator: 'owner', password: 'correct horse 1', deviceName: 'pc'),
        throwsA(isA<ControlException>().having((e) => e.kind, 'kind', ControlFailure.pairingFailed)),
      );
      // TOKEN / PASSWORD / CODE NEVER LOGGED
      final all = logs.join('\n');
      expect(logs, isNotEmpty);
      for (final secret in [r.token!, 'correct horse 1', code, code.replaceAll('-', '')]) {
        expect(all, isNot(contains(secret)));
      }
      expect(all, contains('POST /control/pair -> 200'));
    });

    test('remote: pending -> approve -> claim gives the token exactly once', () async {
      final s = FakeControlServer(clientKind: 'lan')
        ..remoteEnabled = true
        ..addOperator('owner', 'correct horse 1');
      final logs = <String>[];
      final c = ControlClient(baseUrl: 'http://192.168.1.20:8000', client: s.client, log: logs.add);
      final r = await c.pair(code: s.newCode(), operator: 'owner', password: 'correct horse 1', deviceName: 'laptop');
      expect(r.status, 'pending');
      expect(r.claimSecret, isNotEmpty);
      expect((await c.claim(r.deviceId, r.claimSecret!)).status, 'pending');
      s.approve(r.deviceId);
      final ok = await c.claim(r.deviceId, r.claimSecret!);
      expect(ok.approved, isTrue);
      await expectLater(
        c.claim(r.deviceId, r.claimSecret!),
        throwsA(isA<ControlException>().having((e) => e.kind, 'kind', ControlFailure.refused)),
      );
      expect(logs.join('\n'), isNot(contains(r.claimSecret!)));
      expect(logs.join('\n'), isNot(contains(ok.token!)));
    });

    test('lockout: 5 wrong passwords lock the login, the answer never changes', () async {
      final s = FakeControlServer()..addOperator('owner', 'correct horse 1');
      final c = ControlClient(baseUrl: 'http://127.0.0.1:8000', client: s.client);
      final msgs = <String>{};
      for (var i = 0; i < 6; i++) {
        try {
          await c.pair(code: s.newCode(), operator: 'owner', password: 'wrong password $i', deviceName: 'pc');
          fail('should not pair');
        } on ControlException catch (e) {
          expect(e.kind, ControlFailure.pairingFailed);
          msgs.add(e.message);
        }
      }
      expect(msgs, hasLength(1), reason: 'constant answer, no enumeration');
      expect(s.operators['owner']!.lockedUntil, isNotNull);
      // even the right password fails while locked
      await expectLater(
        c.pair(code: s.newCode(), operator: 'owner', password: 'correct horse 1', deviceName: 'pc'),
        throwsA(isA<ControlException>()),
      );
    });

    test('unreachable and timeout become plain sentences without secrets', () async {
      final s = FakeControlServer()..up = false;
      final c = ControlClient(baseUrl: 'http://192.168.1.20:8000', client: s.client, token: 'gbc_SECRET');
      try {
        await c.me();
        fail('should throw');
      } on ControlException catch (e) {
        expect(e.kind, ControlFailure.unreachable);
        expect(e.message, contains('192.168.1.20:8000'));
        expect(e.message, isNot(contains('gbc_SECRET')));
      }
      expect(await c.health(), isFalse);
    });

    test('remote off, https only, lan http off', () async {
      final s = FakeControlServer(clientKind: 'tunnel')..addOperator('owner', 'correct horse 1');
      final c = ControlClient(baseUrl: 'https://gym.example.com', client: s.client);
      Future<ControlFailure> kind() async {
        try {
          await c.pair(code: s.newCode(), operator: 'owner', password: 'correct horse 1', deviceName: 'x');
          return ControlFailure.unknown;
        } on ControlException catch (e) {
          return e.kind;
        }
      }

      expect(await kind(), ControlFailure.remoteOff);
      s.remoteEnabled = true;
      expect(await kind(), ControlFailure.httpsRequired);
      s
        ..clientKind = 'lan'
        ..allowLanHttp = false;
      expect(await kind(), ControlFailure.lanHttpOff);
    });
  });

  group('ControlAdminApi', () {
    Future<(FakeControlServer, ControlAdminApi)> signedIn(String level, {bool remote = true}) async {
      final s = FakeControlServer(clientKind: remote ? 'lan' : 'local')
        ..remoteEnabled = true
        ..addOperator('owner', 'correct horse 1');
      final c = ControlClient(baseUrl: 'http://192.168.1.20:8000', client: s.client);
      final r = await c.pair(
        code: s.newCode(),
        operator: 'owner',
        password: 'correct horse 1',
        deviceName: 'p',
        level: parseLevel(level)!,
      );
      var token = r.token;
      if (!r.approved) {
        s.approve(r.deviceId);
        token = (await c.claim(r.deviceId, r.claimSecret!)).token;
      }
      c.token = token;
      return (s, ControlAdminApi(client: c, level: parseLevel(level)!));
    }

    test('WATCH reads but never sends a CONTROL or FULL request', () async {
      final (s, api) = await signedIn('watch');
      expect((await api.status()).version, '0.14.0');
      expect((await api.users()).map((u) => u.username), ['sri', 'guest']);
      expect(await api.audit(), isNotEmpty);
      final before = s.requests.length;
      for (final f in <Future<Object?> Function()>[
        api.backup,
        api.ackAllErrors,
        api.tunnel,
        api.getRegistration,
        api.invites,
        () => api.setDisabled('u1', true),
        () => api.resetPassword('u1', 'abcdefghij'),
        () => api.purgePreview(),
        api.shutdown,
      ]) {
        await expectLater(f(), throwsA(isA<ControlException>().having((e) => e.kind, 'k', ControlFailure.levelTooLow)));
      }
      expect(s.requests.length, before, reason: 'blocked on the panel, nothing was sent');
    });

    test('CONTROL may back up and run the tunnel, not disable users', () async {
      final (s, api) = await signedIn('control');
      expect(await api.backup(), 'gymbuddy-20261103-1000.db');
      expect((await api.tunnel()).state, 'stopped');
      expect((await api.getRegistration()).mode, 'invite');
      await expectLater(api.setDisabled('u1', true), throwsA(isA<ControlException>()));
      // the server refuses too, if the panel's idea of the level is wrong
      api.level = ControlLevel.full;
      await expectLater(
        api.setDisabled('u1', true),
        throwsA(isA<ControlException>().having((e) => e.kind, 'k', ControlFailure.levelTooLow)),
      );
      expect(s.calls, contains('POST /control/backup'));
    });

    test('FULL may do everything; purge sends user_id as text', () async {
      final (s, api) = await signedIn('full');
      await api.setDisabled('u1', true);
      await api.resetPassword('u1', 'abcdefghij');
      expect((await api.purgePreview(userId: 'u1')).counts['notes'], 3);
      expect(s.calls, containsAll(['POST /control/users/u1/disabled', 'POST /control/users/u1/reset-password']));
    });

    test('a revoked panel gets 401 and the app is told once per call', () async {
      final (s, api) = await signedIn('full');
      final told = <String>[];
      api.onUnauthorized = told.add;
      s.revoke(s.devices.keys.first);
      await expectLater(api.status(), throwsA(isA<ControlException>()));
      expect(told, hasLength(1));
      expect(told.single, contains('Sign in again'));
    });

    test('another server: local-only features say so, phones list is empty', () async {
      final (_, api) = await signedIn('full');
      expect(api.isRemote, isTrue);
      expect(await api.clients(), isEmpty);
      expect(await api.mcpLog(), isEmpty);
      await expectLater(api.products(), throwsA(isA<ApiException>().having((e) => e.message, 'm', localOnlyMessage)));
      await expectLater(api.feedback(), throwsA(isA<ApiException>()));
      expect(api.authHeaders, isEmpty);
    });
  });
}
