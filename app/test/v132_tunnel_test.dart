// 0.13.2 (ADDENDUM G1) CLOUDFLARE ADDRESSES: https *.trycloudflare.com is the
// 'tunnel' address kind ('Anywhere (tunnel)'), accepted only over https;
// learned from /api/addresses (old quick-tunnel names replaced); ordering
// LAN, tunnel, Funnel, Tailscale IP; neutral 'cannot reach' hints.
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:gymbuddy/server_addresses.dart';
import 'package:gymbuddy/server_target.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _lan = 'http://192.168.1.5:8000';
const _ts = 'http://100.101.102.103:8000';
const _pub = 'https://laptop.tail1234.ts.net';
const _cf = 'https://quiet-river-bold-moon.trycloudflare.com';
const _cfNew = 'https://brave-lake-kind-sun.trycloudflare.com';

http.Response _addrs(List<Map<String, String>> l) => http.Response(jsonEncode({'addresses': l}), 200);

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    ServerAddresses.resetForTests();
    ServerAddresses.store = MemoryAddressStore();
    ServerAddresses.onMobileData = () async => false;
  });

  group('parsing', () {
    test('https *.trycloudflare.com is a tunnel, without the home-network warning', () {
      for (final u in [_cf, 'https://QUIET-river.TryCloudflare.com/', '$_cf/download']) {
        final r = parseServerUrl(u);
        expect(r.ok, isTrue, reason: u);
        expect(r.target!.isTunnel, isTrue, reason: u);
        expect(r.target!.isFunnel, isFalse);
      }
      expect(parseServerUrl('$_cf/').target!.baseUrl, _cf);
    });

    test('http on a tunnel host is refused, even when public addresses are allowed', () {
      for (final allow in [false, true]) {
        final r = parseServerUrl('http://quiet-river.trycloudflare.com', allowPublic: allow);
        expect(r.ok, isFalse);
        expect(r.error, ServerUrlError.tunnelNeedsHttps);
        expect(r.message, 'Tunnel addresses must start with https://');
      }
      expect(kindOfUrl('http://quiet-river.trycloudflare.com'), AddressKind.manual);
    });

    test('lookalikes are not tunnels', () {
      expect(isCloudflareTunnelHost('quiet.trycloudflare.com'), isTrue);
      expect(isCloudflareTunnelHost('trycloudflare.com'), isFalse);
      expect(isCloudflareTunnelHost('.trycloudflare.com'), isFalse);
      expect(isCloudflareTunnelHost('trycloudflare.com.evil.net'), isFalse);
      expect(isCloudflareTunnelHost('eviltrycloudflare.com'), isFalse);
      expect(kindOfUrl('https://trycloudflare.com.evil.net'), AddressKind.manual);
    });

    test('kind and label', () {
      expect(kindOfUrl(_cf), AddressKind.tunnel);
      expect(kindLabel(AddressKind.tunnel), 'Anywhere (tunnel)');
      expect(SavedAddress.tryJson({'url': _cf})!.kind, AddressKind.tunnel);
      expect(SavedAddress.tryJson({'kind': 'tunnel', 'url': _cf})!.kind, AddressKind.tunnel);
      expect(const SavedAddress(AddressKind.tunnel, _cf).toJson(), {'kind': 'tunnel', 'url': _cf});
    });

    test('a scanned tunnel QR goes to the confirm dialog (no extra public warning)', () async {
      var warned = false, confirmed = false;
      String? saved;
      final flow = ConnectFlow(
        probe: (_) async => ProbeResult.ok,
        confirmPublic: (_) async => warned = true,
        confirmConnect: (_) async => confirmed = true,
        save: (u) async => saved = u,
      );
      final r = await flow.run('$_cf/');
      expect(r.connected, isTrue);
      expect((warned, confirmed, saved), (false, true, _cf));
      final bad = await ConnectFlow(
        probe: (_) async => ProbeResult.ok,
        confirmPublic: (_) async => true,
        confirmConnect: (_) async => true,
        save: (_) async {},
      ).run('http://quiet-river.trycloudflare.com');
      expect(bad.status, ConnectStatus.invalid);
    });
  });

  group('ordering', () {
    test('LAN, tunnel, public Funnel, Tailscale IP, other; last working first', () {
      final l = [
        const SavedAddress(AddressKind.tailscale, _ts),
        const SavedAddress(AddressKind.manual, 'http://example.com:9000'),
        const SavedAddress(AddressKind.public, _pub),
        const SavedAddress(AddressKind.tunnel, _cf),
        const SavedAddress(AddressKind.lan, _lan),
      ];
      expect(orderForProbing(l, null).map((a) => a.kind), [
        AddressKind.lan,
        AddressKind.tunnel,
        AddressKind.public,
        AddressKind.tailscale,
        AddressKind.manual,
      ]);
      expect(orderForProbing(l, _ts).first.url, _ts);
    });

    test('the automatic choice tries the tunnel right after Wi-Fi', () async {
      await ServerAddresses.add(_ts);
      await ServerAddresses.add(_cf);
      await ServerAddresses.add(_lan);
      final tried = <String>[];
      ServerAddresses.probe = (u, _) async {
        tried.add(u);
        return u == _ts ? ProbeResult.ok : ProbeResult.unreachable;
      };
      expect(await ServerAddresses.active(), _ts);
      expect(tried, [_lan, _cf, _ts]);
    });
  });

  group('learning', () {
    test('a Wi-Fi connection learns the tunnel address; spoofed tunnel entries are refused', () async {
      await ServerAddresses.add(_lan);
      final body = _addrs([
        {'kind': 'lan', 'url': _lan},
        {'kind': 'tunnel', 'url': _cf},
        {'kind': 'tunnel', 'url': 'http://plain.trycloudflare.com'}, // not https
        {'kind': 'tunnel', 'url': 'https://example.com'}, // not a tunnel host
        {'kind': 'public', 'url': _cfNew}, // wrong kind for the host
      ]);
      await http.runWithClient(
        () async => expect(await ServerAddresses.learn(_lan), 1),
        () => MockClient((req) async => body),
      );
      final l = await ServerAddresses.list();
      expect(l.map((a) => (a.kind, a.url)), [(AddressKind.lan, _lan), (AddressKind.tunnel, _cf)]);
    });

    test('a restarted quick tunnel (new name) replaces the old saved one', () async {
      await ServerAddresses.add(_lan);
      await ServerAddresses.add(_cf);
      await ServerAddresses.add(_ts);
      await http.runWithClient(
        () async => expect(await ServerAddresses.learn(_lan), 1),
        () => MockClient((req) async => _addrs([
          {'kind': 'lan', 'url': _lan},
          {'kind': 'tunnel', 'url': _cfNew},
        ])),
      );
      expect((await ServerAddresses.list()).map((a) => a.url), [_lan, _ts, _cfNew]);
    });

    test('no tunnel listed (or the answer failed): saved tunnels are kept', () async {
      await ServerAddresses.add(_lan);
      await ServerAddresses.add(_cf);
      await http.runWithClient(
        () async => expect(await ServerAddresses.learn(_lan), 0),
        () => MockClient((req) async => _addrs([
          {'kind': 'lan', 'url': _lan},
        ])),
      );
      await http.runWithClient(
        () async => expect(await ServerAddresses.learn(_lan), 0),
        () => MockClient((req) async => http.Response('nope', 500)),
      );
      expect((await ServerAddresses.list()).map((a) => a.url), [_lan, _cf]);
    });

    test('connected through the tunnel: learns Wi-Fi, never drops the address in use', () async {
      await ServerAddresses.add(_cf);
      await http.runWithClient(
        () async => expect(await ServerAddresses.learn(_cf), 1),
        () => MockClient((req) async => _addrs([
          {'kind': 'tunnel', 'url': _cfNew},
          {'kind': 'lan', 'url': _lan},
        ])),
      );
      final urls = (await ServerAddresses.list()).map((a) => a.url).toList();
      expect(urls, contains(_cf));
      expect(urls, contains(_lan));
    });
  });

  group('neutral hints', () {
    test('no saved address answers: the neutral hint, no Tailscale-first wording', () async {
      await ServerAddresses.add(_lan);
      await ServerAddresses.add(_cf);
      ServerAddresses.probe = (u, _) async => ProbeResult.unreachable;
      for (final mobile in [false, true]) {
        ServerAddresses.invalidate();
        ServerAddresses.onMobileData = () async => mobile;
        try {
          await ServerAddresses.active();
          fail('should not connect');
        } on NoServerReachable catch (e) {
          expect(e.message, contains('Check that the server and the tunnel are running'));
          expect(e.message, isNot(contains('Tailscale')));
        }
      }
      expect(addressHint, 'Check that the server and the tunnel are running.');
    });

    test('Test button and the QR flow for a tunnel use the neutral hint', () async {
      ServerAddresses.probe = (u, _) async => ProbeResult.unreachable;
      final t = await ServerAddresses.test(_cf);
      expect(t.ok, isFalse);
      expect(t.message, contains('Check that the server and the tunnel are running'));
      final r = await ConnectFlow(
        probe: (_) async => ProbeResult.unreachable,
        confirmPublic: (_) async => true,
        confirmConnect: (_) async => true,
        save: (_) async {},
      ).run(_cf);
      expect(r.message, contains('Check that the server and the tunnel are running'));
      expect(r.message, isNot(contains('Tailscale')));
    });
  });
}
