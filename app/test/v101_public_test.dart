// 0.10.1 PUBLIC ACCESS (ADDENDUM U): the 'public' address kind (https
// *.ts.net, Tailscale Funnel), automatic ordering, learning from
// /api/addresses, https end to end, and the invite-code register flow.
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gymbuddy/api.dart';
import 'package:gymbuddy/login_screen.dart';
import 'package:gymbuddy/screens.dart';
import 'package:gymbuddy/server_addresses.dart';
import 'package:gymbuddy/server_target.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'settings_scroll.dart';

const _lan = 'http://192.168.1.5:8000';
const _ts = 'http://100.101.102.103:8000';
const _pub = 'https://laptop.tail1234.ts.net';

http.Response _health() =>
    http.Response(jsonEncode({'ok': true, 'server': 'gymbuddy', 'time': 't'}), 200);

http.Response _err(int status, String code) =>
    http.Response(jsonEncode({'error': code, 'detail': 'x'}), status);

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    ServerAddresses.resetForTests();
    ServerAddresses.store = MemoryAddressStore();
    ServerAddresses.onMobileData = () async => false;
  });

  group('public kind', () {
    test('classification', () {
      expect(kindOfUrl(_pub), AddressKind.public);
      expect(kindOfUrl('https://LAPTOP.tail1.TS.NET:443/'), AddressKind.public);
      expect(kindOfUrl('http://laptop.tail1.ts.net:8000'), AddressKind.tailscale);
      expect(kindOfUrl(_ts), AddressKind.tailscale);
      expect(kindOfUrl(_lan), AddressKind.lan);
      expect(kindOfUrl('https://example.com'), AddressKind.manual);
      expect(kindOfUrl('https://ts.net.evil.com'), AddressKind.manual);
      expect(kindOfUrl('https://evilts.net'), AddressKind.manual);
      expect(kindLabel(AddressKind.public), 'Anywhere, no app needed');
    });

    test('https ts.net is accepted without the warning; other public hosts still warn', () {
      final r = parseServerUrl('$_pub/');
      expect(r.ok, isTrue);
      expect(r.target!.isFunnel, isTrue);
      expect(r.target!.baseUrl, _pub);
      expect(r.target!.hostPort, 'laptop.tail1234.ts.net:443');
      expect(parseServerUrl('https://example.com').error, ServerUrlError.notLan);
      expect(parseServerUrl('https://8.8.8.8').error, ServerUrlError.notLan);
    });

    test('ConnectFlow: public QR skips confirmPublic, keeps the confirm dialog', () async {
      var publicAsked = 0;
      ServerTarget? confirmed;
      String? saved;
      final flow = ConnectFlow(
        probe: (_) async => ProbeResult.ok,
        confirmPublic: (_) async {
          publicAsked++;
          return true;
        },
        confirmConnect: (t) async {
          confirmed = t;
          return true;
        },
        save: (u) async => saved = u,
      );
      expect((await flow.run('$_pub/')).connected, isTrue);
      expect(publicAsked, 0);
      expect(confirmed!.baseUrl, _pub);
      expect(saved, _pub);
      await flow.run('https://example.com/');
      expect(publicAsked, 1);
      saved = null;
      final no = ConnectFlow(
        probe: (_) async => ProbeResult.ok,
        confirmPublic: (_) async => true,
        confirmConnect: (_) async => false,
        save: (u) async => saved = u,
      );
      expect((await no.run(_pub)).status, ConnectStatus.cancelled);
      expect(saved, isNull);
    });

    test('unreachable message for a public address is the neutral hint (0.13.2)', () async {
      final flow = ConnectFlow(
        probe: (_) async => ProbeResult.unreachable,
        confirmPublic: (_) async => true,
        confirmConnect: (_) async => true,
        save: (_) async {},
      );
      final m = (await flow.run(_pub)).message;
      expect(m, contains('Check that the server and the tunnel are running'));
      expect(m, isNot(contains('Tailscale')));
    });

    test('saved kind survives storage; lists without a kind are classified', () {
      expect(
        SavedAddress.tryJson({'kind': 'public', 'url': _pub}),
        const SavedAddress(AddressKind.public, _pub),
      );
      expect(SavedAddress.tryJson({'url': _pub})!.kind, AddressKind.public);
      expect(SavedAddress.tryJson({'kind': 'tailscale', 'url': _ts})!.kind, AddressKind.tailscale);
    });
  });

  group('ordering', () {
    const a = [
      SavedAddress(AddressKind.tailscale, _ts),
      SavedAddress(AddressKind.public, _pub),
      SavedAddress(AddressKind.lan, _lan),
      SavedAddress(AddressKind.lan, 'http://10.0.0.7:8000'),
      SavedAddress(AddressKind.manual, 'http://example.com:9000'),
    ];

    test('Wi-Fi, public, Tailscale IP, other; stable inside a kind', () {
      expect(orderForProbing(a, null).map((e) => e.url), [
        _lan,
        'http://10.0.0.7:8000',
        _pub,
        _ts,
        'http://example.com:9000',
      ]);
    });

    test('the last working address always goes first', () {
      expect(orderForProbing(a, _ts).map((e) => e.url).first, _ts);
      expect(orderForProbing(a, _pub).map((e) => e.url).take(2), [_pub, _lan]);
      expect(orderForProbing(a, 'http://gone:1').length, a.length);
    });

    test('active() probes in that order', () async {
      for (final e in a.take(3)) {
        await ServerAddresses.add(e.url);
      }
      final log = <String>[];
      await http.runWithClient(
        () async {
          expect(await ServerAddresses.active(), _ts);
          expect(log, ['192.168.1.5', 'laptop.tail1234.ts.net', '100.101.102.103']);
        },
        () => MockClient((req) async {
          log.add(req.url.host);
          if (req.url.host != '100.101.102.103') throw const SocketException('refused');
          return _health();
        }),
      );
    });
  });

  group('https end to end', () {
    test('health, version, test button, probe and the APK link use the https address', () async {
      await ServerAddresses.add(_pub);
      final seen = <String>[];
      await http.runWithClient(
        () async {
          expect(await Api.health(), contains('gymbuddy'));
          await Api.getPublic('/api/version');
          expect(
            (await Api.uri('http://192.168.1.99:8000/download/gymbuddy.apk?v=28')).toString(),
            '$_pub/download/gymbuddy.apk?v=28',
          );
          final t = parseServerUrl(_pub).target!;
          expect(await Api.probeServer(t), ProbeResult.ok);
          expect((await ServerAddresses.test(_pub)).ok, isTrue);
        },
        () => MockClient((req) async {
          seen.add('${req.url.scheme}://${req.url.host}${req.url.path}');
          return req.url.path == '/api/health' ? _health() : http.Response('{}', 200);
        }),
      );
      expect(seen, everyElement(startsWith('https://laptop.tail1234.ts.net/')));
      expect(seen.length, greaterThanOrEqualTo(4));
    });

    test('default 443 stays out of the base URL', () {
      expect(parseServerUrl('https://laptop.tail1234.ts.net').target!.baseUrl, _pub);
    });
  });

  group('learning', () {
    http.Response addrs(List<Map<String, String>> l) =>
        http.Response(jsonEncode({'addresses': l}), 200);

    test('learns public from a Wi-Fi connection and rejects spoofed public entries', () async {
      await ServerAddresses.add(_lan);
      final body = addrs([
        {'kind': 'lan', 'url': _lan},
        {'kind': 'public', 'url': _pub},
        {'kind': 'public', 'url': 'https://example.com'},
        {'kind': 'public', 'url': 'http://laptop.tail1.ts.net:8000'},
        {'kind': 'tailscale', 'url': _ts},
      ]);
      await http.runWithClient(
        () async {
          expect(await ServerAddresses.learn(_lan), 2);
          expect(await ServerAddresses.learn(_lan), 0);
        },
        () => MockClient((req) async => req.url.path == '/api/addresses' ? body : _health()),
      );
      final l = await ServerAddresses.list();
      expect(l.map((e) => e.url), [_lan, _pub, _ts]);
      expect(l.map((e) => e.kind), [AddressKind.lan, AddressKind.public, AddressKind.tailscale]);
    });

    test('learns Wi-Fi and Tailscale from the public address', () async {
      await ServerAddresses.add(_pub);
      final body = addrs([
        {'kind': 'public', 'url': _pub},
        {'kind': 'lan', 'url': _lan},
        {'kind': 'tailscale', 'url': _ts},
      ]);
      String? scheme;
      await http.runWithClient(
        () async {
          expect(await ServerAddresses.learn(_pub), 2);
        },
        () => MockClient((req) async {
          scheme = req.url.scheme;
          return body;
        }),
      );
      expect(scheme, 'https');
      expect(
        (await ServerAddresses.list()).map((e) => e.kind),
        [AddressKind.public, AddressKind.lan, AddressKind.tailscale],
      );
    });
  });

  group('register errors', () {
    test('error codes become human messages', () {
      ApiError f(int s, String code) => authFailure(s, jsonEncode({'error': code}), register: true);
      expect(f(403, 'invite_required').code, kInviteRequired);
      expect(f(403, 'invite_required').message, contains('invite code'));
      expect(f(403, 'registration_closed').message, contains('Registration is closed on this server'));
      expect(f(429, 'rate_limited').message, contains('Too many attempts, try later'));
      expect(f(403, 'invite_invalid').message, contains('invite code'));
      expect(authFailure(401, '{}', register: false).message, 'Wrong username or password');
      expect(authFailure(409, 'junk', register: true).message, 'Username already taken');
      expect(authFailure(429, '', register: false).message, contains('Too many attempts'));
      expect(authFailure(500, '{"detail":"boom"}', register: true).message, 'boom');
      expect(authFailure(502, '<html>', register: true).message, 'HTTP 502');
      expect(errorCodeOf('{"error":{"code":"Invite_Required"}}'), 'invite_required');
    });

    test('authenticate sends invite_code only when given and throws the coded error', () async {
      await ServerAddresses.add(_pub);
      final bodies = <Map<String, dynamic>>[];
      var answer = _err(403, 'invite_required');
      await http.runWithClient(
        () async {
          await expectLater(
            Api.authenticate('register', 'bob', 'secret1'),
            throwsA(isA<ApiError>().having((e) => e.code, 'code', 'invite_required')),
          );
          answer = _err(403, 'registration_closed');
          await expectLater(
            Api.authenticate('register', 'bob', 'secret1', inviteCode: 'ABCD2345'),
            throwsA(isA<ApiError>().having((e) => e.message, 'm', contains('closed'))),
          );
          answer = http.Response(
            jsonEncode({'token': 't', 'user': {'id': '1', 'username': 'bob'}}),
            200,
          );
          final j = await Api.authenticate('register', 'bob', 'secret1', inviteCode: '  ABCD2345 ');
          expect(j['token'], 't');
        },
        () => MockClient((req) async {
          bodies.add(jsonDecode(req.body) as Map<String, dynamic>);
          return answer;
        }),
      );
      expect(bodies[0].containsKey('invite_code'), isFalse);
      expect(bodies[1]['invite_code'], 'ABCD2345');
      expect(bodies[2]['invite_code'], 'ABCD2345');
    });

    testWidgets('register screen asks for the invite code, then sends it', (tester) async {
      tester.view.physicalSize = const Size(1080, 4000);
      tester.view.devicePixelRatio = 2.5;
      addTearDown(tester.view.reset);
      await ServerAddresses.add(_pub);
      ServerAddresses.probe = (_, _) async => ProbeResult.ok;
      final bodies = <Map<String, dynamic>>[];
      var answer = _err(403, 'invite_required');
      await http.runWithClient(
        () async {
          await tester.pumpWidget(MaterialApp(home: LoginScreen(onSignedIn: (_) {})));
          await tester.pumpAndSettle();
          expect(find.byKey(const ValueKey('invite-code')), findsNothing);
          await tester.enterText(find.widgetWithText(TextField, 'Username'), 'bob');
          await tester.enterText(find.widgetWithText(TextField, 'Password'), 'secret1');
          await tester.tap(find.text('Create account'));
          await tester.pumpAndSettle();
          expect(find.byKey(const ValueKey('invite-code')), findsOneWidget);
          expect(find.textContaining('needs an invite code'), findsOneWidget);
          answer = _err(403, 'registration_closed');
          await tester.enterText(find.byKey(const ValueKey('invite-code')), 'ABCD2345');
          await tester.tap(find.text('Create account'));
          await tester.pumpAndSettle();
          expect(find.textContaining('Registration is closed on this server'), findsOneWidget);
          answer = _err(429, 'rate_limited');
          await tester.tap(find.text('Create account'));
          await tester.pumpAndSettle();
          expect(find.textContaining('Too many attempts, try later'), findsOneWidget);
        },
        () => MockClient((req) async {
          if (req.url.path == '/api/auth/register') {
            bodies.add(jsonDecode(req.body) as Map<String, dynamic>);
            return answer;
          }
          return _health();
        }),
      );
      expect(bodies.first.containsKey('invite_code'), isFalse);
      expect(bodies[1]['invite_code'], 'ABCD2345');
    });
  });

  testWidgets('Settings lists the public address with its kind label', (tester) async {
    phoneView(tester); // 0.17.0: scroll to the rows instead of a taller view
    await ServerAddresses.add(_lan);
    await ServerAddresses.add(_pub);
    ServerAddresses.probe = (_, _) async => ProbeResult.ok;
    await tester.pumpWidget(const MaterialApp(home: SettingsScreen()));
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(find.text('laptop.tail1234.ts.net:443'), 200, scrollable: settingsScrollable());
    expect(find.textContaining('Anywhere, no app needed'), findsOneWidget);
    expect(find.text('laptop.tail1234.ts.net:443'), findsOneWidget);
  });

  test('every kind has a Settings label', () {
    for (final k in AddressKind.values) {
      expect(kindLabel(k), isNotEmpty);
    }
  });
}
