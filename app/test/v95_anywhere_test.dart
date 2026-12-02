import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gymbuddy/api.dart';
import 'package:gymbuddy/screens.dart';
import 'package:gymbuddy/server_addresses.dart';
import 'package:gymbuddy/server_target.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _lan = 'http://192.168.1.5:8000';
const _ts = 'http://100.101.102.103:8000';

http.Response _health() =>
    http.Response(jsonEncode({'ok': true, 'server': 'gymbuddy', 'time': 't'}), 200);

/// Hosts in [up] answer /api/health (and any other path with 200 {}); the
/// others refuse the connection. [log] records every host asked, in order.
MockClient _fake(Set<String> up, List<String> log, {Map<String, http.Response>? paths}) =>
    MockClient((req) async {
      log.add(req.url.host);
      if (!up.contains(req.url.host)) throw const SocketException('refused');
      final p = paths?[req.url.path];
      if (p != null) return p;
      return req.url.path == '/api/health' ? _health() : http.Response('{}', 200);
    });

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    ServerAddresses.resetForTests();
    ServerAddresses.store = MemoryAddressStore();
    ServerAddresses.onMobileData = () async => false;
  });

  group('Tailscale validation', () {
    test('100.64.0.0 to 100.127.255.255 are Tailscale, 100.128.x and 100.63.x are not', () {
      for (final h in ['100.64.0.0', '100.100.1.2', '100.127.255.255']) {
        expect(isTailscaleHost(h), isTrue, reason: h);
      }
      for (final h in ['100.128.0.1', '100.63.255.255', '100.200.1.1', '99.64.0.1', '100.64.0.256']) {
        expect(isTailscaleHost(h), isFalse, reason: h);
      }
    });

    test('*.ts.net is Tailscale, lookalikes are not', () {
      expect(isTailscaleHost('laptop.tail1234.ts.net'), isTrue);
      expect(isTailscaleHost('LAPTOP.TAIL1.TS.NET'), isTrue);
      expect(isTailscaleHost('.ts.net'), isFalse);
      expect(isTailscaleHost('ts.net.evil.com'), isFalse);
      expect(isTailscaleHost('evilts.net'), isFalse);
    });

    test('parse: Tailscale accepted without the home-network warning, others still warn', () {
      for (final u in [
        'http://100.64.0.1:8000/',
        'http://100.127.255.254:8000',
        'http://100.101.102.103',
        'http://laptop.tail1.ts.net:8000',
      ]) {
        final r = parseServerUrl(u);
        expect(r.ok, isTrue, reason: u);
        expect(r.target!.isTailscale, isTrue);
      }
      expect(parseServerUrl('http://100.101.102.103:8000').target!.hostPort, '100.101.102.103:8000');
      for (final u in ['http://100.128.0.1:8000', 'http://example.com:8000', 'http://8.8.8.8:8000']) {
        final r = parseServerUrl(u);
        expect(r.error, ServerUrlError.notLan, reason: u);
        expect(parseServerUrl(u, allowPublic: true).ok, isTrue);
      }
    });

    test('ConnectFlow: Tailscale QR skips confirmPublic but keeps the confirm dialog', () async {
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
      final r = await flow.run('http://100.101.102.103:8000/');
      expect(r.connected, isTrue);
      expect(publicAsked, 0);
      expect(confirmed!.hostPort, '100.101.102.103:8000');
      expect(saved, _ts);
      await flow.run('http://example.com:8000/');
      expect(publicAsked, 1);
    });
  });

  group('address list store', () {
    test('add, dedupe, preferred, remove, kinds', () async {
      await ServerAddresses.add(_lan);
      await ServerAddresses.add('$_lan/');
      await ServerAddresses.add(_ts);
      var l = await ServerAddresses.list();
      expect(l.map((a) => a.url), [_lan, _ts]);
      expect(l.map((a) => a.kind), [AddressKind.lan, AddressKind.tailscale]);
      expect(await Api.serverUrl(), _lan);
      await ServerAddresses.setPreferred(_ts);
      expect(await Api.serverUrl(), _ts);
      await ServerAddresses.add('http://example.com:9000');
      l = await ServerAddresses.list();
      expect(l.last.kind, AddressKind.manual);
      await ServerAddresses.remove(_ts);
      expect((await ServerAddresses.list()).map((a) => a.url), [_lan, 'http://example.com:9000']);
      await ServerAddresses.remove(_lan);
      await ServerAddresses.remove('http://example.com:9000');
      expect(await Api.serverUrl(), '');
    });

    test('prefs store: legacy server_url becomes the first address; list survives reload', () async {
      SharedPreferences.setMockInitialValues({'server_url': _lan});
      ServerAddresses.store = PrefsAddressStore();
      expect((await ServerAddresses.list()).single, const SavedAddress(AddressKind.lan, _lan));
      await ServerAddresses.add(_ts);
      await ServerAddresses.store.setLastWorking(_ts);
      final fresh = PrefsAddressStore();
      expect((await fresh.load()).map((a) => a.url), [_lan, _ts]);
      expect(await fresh.lastWorking(), _ts);
      await ServerAddresses.setPreferred(_ts);
      expect((await SharedPreferences.getInstance()).getString('server_url'), _ts);
      expect(await fresh.lastWorking(), isNull); // preferred change forgets the old choice
    });

    test('Api.setServerUrl makes it preferred, addServerUrl does not', () async {
      await Api.setServerUrl(_lan);
      await Api.addServerUrl(_ts);
      expect(await Api.serverUrl(), _lan);
      await Api.setServerUrl(_ts);
      expect(await Api.serverUrl(), _ts);
      await Api.setServerUrl('');
      expect(await Api.serverUrl(), _ts);
    });
  });

  group('automatic address choice', () {
    test('first fails, second works: tries in order and remembers it', () async {
      await ServerAddresses.add(_lan);
      await ServerAddresses.add(_ts);
      final log = <String>[];
      await http.runWithClient(() async {
        expect(await ServerAddresses.active(), _ts);
        expect(log, ['192.168.1.5', '100.101.102.103']);
        expect(await ServerAddresses.store.lastWorking(), _ts);
        log.clear();
        expect(await ServerAddresses.active(), _ts); // cached, no new probe
        expect(log, isEmpty);
      }, () => _fake({'100.101.102.103'}, log));
    });

    test('the last working address is tried first on the next resolve', () async {
      await ServerAddresses.add(_lan);
      await ServerAddresses.add(_ts);
      await ServerAddresses.store.setLastWorking(_ts);
      final log = <String>[];
      await http.runWithClient(() async {
        expect(await ServerAddresses.active(), _ts);
        expect(log, ['100.101.102.103']);
      }, () => _fake({'100.101.102.103', '192.168.1.5'}, log));
    });

    test('cache expires with the injected clock; last working is probed first', () async {
      await ServerAddresses.add(_lan);
      await ServerAddresses.add(_ts);
      var t = DateTime(2026, 1, 1);
      ServerAddresses.now = () => t;
      final log = <String>[];
      final up = <String>{'100.101.102.103'};
      await http.runWithClient(() async {
        expect(await ServerAddresses.active(), _ts);
        up.add('192.168.1.5');
        t = t.add(const Duration(seconds: 61));
        log.clear();
        expect(await ServerAddresses.active(), _ts);
        expect(log, ['100.101.102.103']);
        expect(await ServerAddresses.inUse(), _ts);
      }, () => _fake(up, log));
    });

    test('all fail: clear message, neutral tunnel hint on mobile data (0.13.2)', () async {
      await ServerAddresses.add(_lan);
      await ServerAddresses.add(_ts);
      ServerAddresses.onMobileData = () async => true;
      final log = <String>[];
      await http.runWithClient(() async {
        await expectLater(
          ServerAddresses.active(),
          throwsA(
            isA<NoServerReachable>().having(
              (e) => e.message,
              'message',
              allOf(
                contains('mobile data'),
                contains('Check that the server and the tunnel are running'),
              ),
            ),
          ),
        );
        expect(log, ['192.168.1.5', '100.101.102.103']);
        log.clear();
        // a quick second call does not wait for new timeouts
        await expectLater(ServerAddresses.active(), throwsA(isA<NoServerReachable>()));
        expect(log, isEmpty);
      }, () => _fake({}, log));
      final msg = NoServerReachable(await ServerAddresses.unreachableMessage()).message;
      expect(looksUnreachable(msg), isTrue);
    });

    test('a hung address times out and the next one is used', () async {
      await ServerAddresses.add(_lan);
      await ServerAddresses.add(_ts);
      ServerAddresses.connectTimeout = const Duration(milliseconds: 60);
      await http.runWithClient(
        () async {
          final sw = Stopwatch()..start();
          expect(await ServerAddresses.active(), _ts);
          expect(sw.elapsed, lessThan(const Duration(seconds: 20)));
        },
        () => MockClient((req) async {
          if (req.url.host == '192.168.1.5') return Completer<http.Response>().future;
          return _health();
        }),
      );
    });

    test('a single saved address is used without probing', () async {
      await ServerAddresses.add(_lan);
      final log = <String>[];
      await http.runWithClient(() async {
        expect(await ServerAddresses.active(), _lan);
        expect(log, isEmpty);
      }, () => _fake({}, log));
    });

    test('Api.getPublic fails over to the other address mid-session', () async {
      await ServerAddresses.add(_lan);
      await ServerAddresses.add(_ts);
      final up = <String>{'192.168.1.5'};
      final log = <String>[];
      await http.runWithClient(() async {
        await Api.getPublic('/api/version');
        expect(await ServerAddresses.inUse(), _lan);
        up
          ..clear()
          ..add('100.101.102.103');
        final j = await Api.getPublic('/api/health');
        expect(j['ok'], isTrue);
        expect(await ServerAddresses.inUse(), _ts);
      }, () => _fake(up, log));
    });

    test('APK url is rebuilt on the working address, a stale host is dropped', () async {
      await ServerAddresses.add(_lan);
      await ServerAddresses.add(_ts);
      final log = <String>[];
      await http.runWithClient(() async {
        expect(
          (await Api.uri('http://192.168.1.99:8000/download/gymbuddy.apk?v=26')).toString(),
          '$_ts/download/gymbuddy.apk?v=26',
        );
        expect((await Api.uri('/download/gymbuddy.apk')).toString(), '$_ts/download/gymbuddy.apk');
      }, () => _fake({'100.101.102.103'}, log));
    });

    test('Test button: reasons', () async {
      final log = <String>[];
      await http.runWithClient(() async {
        final ok = await ServerAddresses.test(_ts);
        expect(ok.ok, isTrue);
        final bad = await ServerAddresses.test(_lan);
        expect(bad.ok, isFalse);
        expect(bad.message, contains('No answer'));
        final ts = await ServerAddresses.test('http://100.64.0.9:8000');
        expect(ts.message, contains('Tailscale'));
      }, () => _fake({'100.101.102.103'}, log));
      await http.runWithClient(() async {
        final r = await ServerAddresses.test(_lan);
        expect(r.message, contains('not a GymBuddy'));
      }, () => MockClient((_) async => http.Response('{"ok":true,"server":"other"}', 200)));
    });

    test('mobile data detection from interface names', () {
      expect(isMobileDataFromInterfaces(['rmnet_data0', 'tun0']), isTrue);
      expect(isMobileDataFromInterfaces(['wlan0', 'rmnet_data1']), isFalse);
      expect(isMobileDataFromInterfaces(['wlan0']), isFalse);
    });
  });

  group('learning addresses', () {
    http.Response addrs(List<Map<String, String>> l) =>
        http.Response(jsonEncode({'addresses': l}), 200);

    test('adds the address of the other kind, ignores duplicates and bad kinds', () async {
      await ServerAddresses.add(_lan);
      final log = <String>[];
      final body = addrs([
        {'kind': 'lan', 'url': _lan},
        {'kind': 'tailscale', 'url': _ts},
        {'kind': 'tailscale', 'url': 'http://example.com:8000'}, // not a Tailscale host
        {'kind': 'lan', 'url': 'http://10.0.0.7:8000'}, // same kind as the one in use
      ]);
      await http.runWithClient(() async {
        expect(await ServerAddresses.learn(_lan), 1);
        expect(await ServerAddresses.learn(_lan), 0);
      }, () => _fake({'192.168.1.5'}, log, paths: {'/api/addresses': body}));
      expect((await ServerAddresses.list()).map((a) => a.url), [_lan, _ts]);
    });

    test('failures and junk are ignored', () async {
      await ServerAddresses.add(_lan);
      await http.runWithClient(() async {
        expect(await ServerAddresses.learn(_lan), 0);
      }, () => _fake({}, []));
      await http.runWithClient(() async {
        expect(await ServerAddresses.learn(_lan), 0);
      }, () => MockClient((_) async => http.Response('not json', 200)));
      await http.runWithClient(() async {
        expect(await ServerAddresses.learn(_lan), 0);
      }, () => MockClient((_) async => http.Response('{}', 404)));
      ServerAddresses.connectTimeout = const Duration(milliseconds: 50);
      await http.runWithClient(() async {
        expect(await ServerAddresses.learn(_lan), 0);
      }, () => MockClient((_) => Completer<http.Response>().future));
      expect((await ServerAddresses.list()).length, 1);
    });
  });

  group('Settings -> Server', () {
    testWidgets('lists addresses with labels, Test, preferred, remove, add buttons', (tester) async {
      // 0.17.0: a phone-sized view; the steps below scroll to each row.
      tester.view.physicalSize = const Size(1080, 2340);
      tester.view.devicePixelRatio = 2.625;
      addTearDown(tester.view.reset);
      await ServerAddresses.add(_lan);
      await ServerAddresses.add(_ts);
      await ServerAddresses.store.setLastWorking(_ts);
      ServerAddresses.probe = (u, _) async => u == _ts ? ProbeResult.ok : ProbeResult.unreachable;
      await tester.pumpWidget(const MaterialApp(home: SettingsScreen()));
      await tester.pumpAndSettle();
      expect(find.text('Connected to 100.101.102.103:8000'), findsOneWidget);
      expect(find.textContaining('Wi-Fi - preferred'), findsOneWidget);
      expect(find.textContaining('Anywhere - in use'), findsOneWidget);
      expect(find.byKey(const ValueKey('address-hint')), findsOneWidget);
      await tester.scrollUntilVisible(
        find.byKey(const ValueKey('address-hint')),
        200,
        scrollable: find.byType(Scrollable).first,
      );
      Future<void> tapKey(String k) async {
        await tester.ensureVisible(find.byKey(ValueKey(k)));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(ValueKey(k)));
        await tester.pumpAndSettle();
      }

      await tapKey('addr-test-0');
      await tester.pumpAndSettle();
      expect(find.textContaining('No answer'), findsOneWidget);
      await tapKey('addr-test-1');
      expect(find.textContaining('Works'), findsOneWidget);

      await tapKey('addr-prefer-1');
      expect(await Api.serverUrl(), _ts);
      expect(find.textContaining('Anywhere - preferred'), findsOneWidget);

      await tapKey('addr-remove-1');
      expect((await ServerAddresses.list()).map((a) => a.url), [_ts]);
      expect(find.text('192.168.1.5:8000'), findsNothing);
      // From the top: the list is lazy and the button may be above the view.
      tester.state<ScrollableState>(find.byType(Scrollable).first).position.jumpTo(0);
      await tester.pump();
      await tester.scrollUntilVisible(
        find.text('Add address by QR'),
        200,
        scrollable: find.byType(Scrollable).first,
      );
      expect(find.text('Add address by QR'), findsOneWidget);
      expect(find.byKey(const ValueKey('add-address-manual')), findsOneWidget);
    });
  });
}
