import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gymbuddy/api.dart';
import 'package:gymbuddy/main.dart';
import 'package:gymbuddy/qr_connect.dart';
import 'package:gymbuddy/server_target.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  group('parseServerUrl', () {
    test('accepts the landing-page QR with trailing path, keeps scheme+host+port', () {
      final r = parseServerUrl('http://192.168.1.23:8000/');
      expect(r.ok, isTrue);
      expect(r.target!.baseUrl, 'http://192.168.1.23:8000');
      expect(r.target!.hostPort, '192.168.1.23:8000');
      final deep = parseServerUrl('  http://192.168.0.5:8000/download/gymbuddy.apk?x=1#y ');
      expect(deep.target!.baseUrl, 'http://192.168.0.5:8000');
    });

    test('accepts LAN / localhost-style hosts', () {
      for (final u in [
        'http://10.0.0.2:8000',
        'http://172.16.4.1:8000/',
        'http://172.31.255.254:8000',
        'https://192.168.1.5',
        'http://gym-laptop.local:8000/',
        'http://localhost:8000',
        'http://127.0.0.1:8000',
        'HTTP://192.168.1.5:8000',
        'http://[fd12::1]:8000/',
      ]) {
        expect(parseServerUrl(u).ok, isTrue, reason: u);
      }
      expect(parseServerUrl('https://192.168.1.5').target!.hostPort, '192.168.1.5:443');
      expect(parseServerUrl('http://[fd12::1]:8000/').target!.hostPort, '[fd12::1]:8000');
    });

    test('rejects dangerous schemes and garbage', () {
      for (final u in [
        'javascript:alert(1)',
        'JavaScript://192.168.1.5:8000/%0aalert(1)',
        'file:///sdcard/x',
        'file://192.168.1.5/x',
        'content://com.android/x',
        'intent://scan/#Intent;scheme=zxing;end',
        'ftp://192.168.1.5',
        'data:text/html,<b>x</b>',
        '',
        '   ',
        'hello world',
        'WIFI:S:home;T:WPA;P:secret;;',
        '192.168.1.5:8000',
        'http://',
        'http:///path',
        'http://user:pass@192.168.1.5:8000/',
        'http://192.168.1.5:0/',
        'http://192.168.1.5:8000/\nhttp://evil.com',
        'x' * 3000,
      ]) {
        expect(parseServerUrl(u).ok, isFalse, reason: u);
      }
      expect(parseServerUrl('javascript:alert(1)').error, ServerUrlError.badScheme);
      expect(parseServerUrl('file:///sdcard/x').error, ServerUrlError.badScheme);
    });

    test('rejects public / look-alike hosts unless explicitly allowed', () {
      for (final u in [
        'http://8.8.8.8:8000',
        'https://evil.example.com/',
        'http://192.168.1.5.evil.com:8000',
        'http://localhost.evil.com',
        'http://172.32.0.1:8000',
        'http://172.15.0.1:8000',
        'http://11.0.0.1',
        'http://169.254.1.1:8000',
        'http://3232235777:8000',
        'http://.local',
      ]) {
        final r = parseServerUrl(u);
        expect(r.ok, isFalse, reason: u);
      }
      final r = parseServerUrl('https://evil.example.com/');
      expect(r.error, ServerUrlError.notLan);
      expect(r.target!.host, 'evil.example.com');
      expect(parseServerUrl('https://gym.example.com', allowPublic: true).ok, isTrue);
    });

    test('isLanHost / hostPortOf / health check', () {
      expect(isLanHost('192.168.300.1'), isFalse);
      expect(isLanHost('fe80::1'), isTrue);
      expect(isLanHost('2001:4860::8888'), isFalse);
      expect(hostPortOf('http://10.0.0.2:8000'), '10.0.0.2:8000');
      expect(hostPortOf(''), isNull);
      expect(isGymBuddyHealth({'ok': true, 'server': 'gymbuddy', 'time': 'x'}), isTrue);
      expect(isGymBuddyHealth({'ok': true, 'server': 'other'}), isFalse);
      expect(isGymBuddyHealth({'ok': 'true', 'server': 'gymbuddy'}), isFalse);
      expect(isGymBuddyHealth([true]), isFalse);
      expect(isGymBuddyHealth(null), isFalse);
    });
  });

  group('ConnectFlow', () {
    late List<String> calls;
    late String? saved;
    ConnectFlow flow({
      ProbeResult probe = ProbeResult.ok,
      bool public = false,
      bool confirm = true,
    }) => ConnectFlow(
      probe: (t) async {
        calls.add('probe ${t.hostPort}');
        return probe;
      },
      confirmPublic: (t) async {
        calls.add('public ${t.host}');
        return public;
      },
      confirmConnect: (t) async {
        calls.add('confirm ${t.hostPort}');
        return confirm;
      },
      save: (u) async => saved = u,
    );

    setUp(() {
      calls = [];
      saved = null;
    });

    test('happy path: probe, confirm, then save base URL', () async {
      final r = await flow().run('http://192.168.1.23:8000/');
      expect(r.connected, isTrue);
      expect(r.message, 'Connected to 192.168.1.23:8000');
      expect(calls, ['probe 192.168.1.23:8000', 'confirm 192.168.1.23:8000']);
      expect(saved, 'http://192.168.1.23:8000');
    });

    test('declining the confirm dialog saves nothing', () async {
      final r = await flow(confirm: false).run('http://192.168.1.23:8000/');
      expect(r.status, ConnectStatus.cancelled);
      expect(saved, isNull);
    });

    test('invalid QR never touches the network', () async {
      final r = await flow().run('javascript:alert(1)');
      expect(r.status, ConnectStatus.invalid);
      expect(r.canRetry, isTrue);
      expect(calls, isEmpty);
      expect(saved, isNull);
    });

    test('public host: warning first, no probe when declined', () async {
      final r = await flow().run('https://evil.example.com/');
      expect(r.status, ConnectStatus.cancelled);
      expect(calls, ['public evil.example.com']);
      expect(saved, isNull);
      final ok = await flow(public: true).run('https://gym.example.com/');
      expect(ok.connected, isTrue);
      expect(saved, 'https://gym.example.com');
    });

    test('unreachable / not GymBuddy -> no confirm, no save, offers retry', () async {
      final a = await flow(probe: ProbeResult.unreachable).run('http://10.0.0.9:8000/');
      expect(a.status, ConnectStatus.unreachable);
      expect(a.canRetry, isTrue);
      final b = await flow(probe: ProbeResult.notGymBuddy).run('http://10.0.0.9:8000/');
      expect(b.status, ConnectStatus.notGymBuddy);
      expect(calls.where((c) => c.startsWith('confirm')), isEmpty);
      expect(saved, isNull);
    });

    test('first-launch auto scan rule and unreachable detection', () {
      expect(shouldAutoScan(savedUrl: '', alreadyAutoScanned: false), isTrue);
      expect(shouldAutoScan(savedUrl: '', alreadyAutoScanned: true), isFalse);
      expect(shouldAutoScan(savedUrl: 'http://10.0.0.2:8000', alreadyAutoScanned: false), isFalse);
      expect(looksUnreachable(Exception('SocketException: Connection refused')), isTrue);
      expect(looksUnreachable(ApiError(401, 'Wrong username or password')), isFalse);
    });
  });

  group('login screen', () {
    tearDown(() {
      QrConnect.autoScanned = false;
    });

    testWidgets('first launch auto-opens the scanner once; scan button in bottom half', (
      tester,
    ) async {
      SharedPreferences.setMockInitialValues({});
      QrConnect.autoScanned = false;
      var scans = 0;
      QrConnect.scan = (_) async {
        scans++;
        return ScanOutcome.cancelled;
      };
      await tester.pumpWidget(const GymBuddyApp());
      await tester.pumpAndSettle();
      expect(scans, 1);
      final btn = find.text('Scan QR to connect');
      expect(btn, findsOneWidget);
      final screen = tester.view.physicalSize / tester.view.devicePixelRatio;
      expect(tester.getCenter(btn).dy, greaterThan(screen.height / 2));
      expect(find.text('Enter address manually'), findsOneWidget);
      await tester.tap(btn);
      await tester.pumpAndSettle();
      expect(scans, 2);
    });

    testWidgets('invalid QR shows an error and offers to scan again', (tester) async {
      SharedPreferences.setMockInitialValues({});
      QrConnect.scan = (_) async => const ScanOutcome.code('javascript:alert(1)');
      await tester.pumpWidget(const GymBuddyApp());
      await tester.pumpAndSettle();
      await tester.scrollUntilVisible(
        find.textContaining('Only http:// or https://'),
        100,
        scrollable: find.byType(Scrollable).first,
      );
      expect(find.textContaining('Only http:// or https://'), findsOneWidget);
      expect(find.text('Scan QR to connect'), findsOneWidget);
      expect((await SharedPreferences.getInstance()).getString('server_url'), isNull);
    });
  });
}
