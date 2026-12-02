// ADDENDUM D2-A: the ONE redaction function of problem reports.
import 'package:flutter_test/flutter_test.dart';
import 'package:gymbuddy/diagnostics/diag_report.dart';
import 'package:gymbuddy/diagnostics/redact.dart';

void main() {
  group('redact removes', () {
    final cases = <String, (String, String)>{
      'android app path': ('open failed: /data/user/0/com.gymbuddy.app/files/media/abc.m4a', '<path>'),
      'storage path': ('cannot read /storage/emulated/0/Pictures/x.jpg now', '<path>'),
      'windows path': (r'C:\Users\someone\Documents\x.txt missing', '<path>'),
      'file url': ('file:///data/user/0/com.gymbuddy.app/cache/x.png', '<path>'),
      'server url': ('GET http://192.168.1.23:8000/api/sync failed', '<url>'),
      'tunnel url': ('https://quiet-river-1234.trycloudflare.com/api/x', '<url>'),
      'bare ip+port': ('Connection refused 192.168.1.23:8000', '<addr>'),
      'bare host+port': ('host gymbuddy.local:8000 unreachable', '<addr>'),
      'tunnel host': ('lookup quiet-river.trycloudflare.com failed', '<addr>'),
      'localhost': ('connect localhost:8000', '<addr>'),
      'bearer': ('Authorization: Bearer abc.def-123', 'Bearer <token>'),
      'token=': ('token=s3cr3tValue&x=1', 'token=<redacted>'),
      'password:': ('password: hunter2', 'password: <redacted>'),
      'uuid': ('item 3f2b8c1e-1a2b-4c3d-9e8f-0123456789ab gone', '<id>'),
      'long hex': ('vault id a1b2c3d4e5f60718293a4b5c6d7e8f90', '<id>'),
      'random token': ('tok Xq7FakeTok9Lm2Np4Rs6Tu8Vw0Yz3Ab5Cd7Ef9Gh', '<token>'),
      'ean-13': ('product 8906144570480 not found', '<num>'),
      'upc-a': ('product 034340570480', '<num>'),
      'ean-8': ('code 96385074', '<num>'),
      'printed split ean': ('printed 8906144 570480 on the label', '<num>'),
      'phone number': ('call +919876543210', '<num>'),
      'email': ('user someone.person@example.com', '<email>'),
      'telugu text': ('FormatException: పచ్చిపులుసు', '<text>'),
      'quoted user value': ("Invalid double 'two cups'", "'<text>'"),
    };
    for (final e in cases.entries) {
      test(e.key, () {
        final (input, marker) = e.value;
        final out = redact(input);
        expect(out, contains(marker), reason: out);
        // None of the sensitive pieces survive.
        for (final secret in [
          '192.168', '8906144', '570480', '034340570480', '96385074', 'someone', 'hunter2', 's3cr3t',
          'a1b2c3d4', '3f2b8c1e', 'Xq7FakeTok', 'trycloudflare', 'com.gymbuddy.app/files', 'two cups', 'పచ్చి', '9876543210',
          'example.com', 'abc.def-123', 'gymbuddy.local',
        ]) {
          if (input.contains(secret)) expect(out, isNot(contains(secret)), reason: out);
        }
      });
    }
  });

  group('redact keeps', () {
    test('Dart frames with line numbers', () {
      const st =
          '#0      FeedbackCompose._send (package:gymbuddy/feedback_screen.dart:221:5)\n'
          '#1      _rootRunUnary (dart:async/zone.dart:1538:47)\n'
          '#2      State.setState (package:flutter/src/widgets/framework.dart:1219:30)';
      expect(redact(st), st);
    });
    test('type names in quotes and short numbers', () {
      const m = "type 'String' is not a subtype of type 'Map<String, dynamic>?' in type cast";
      expect(redact(m), m);
      expect(redact('RangeError (index): Invalid value: Not in inclusive range 0..3: 5'),
          'RangeError (index): Invalid value: Not in inclusive range 0..3: 5');
      expect(redact('HTTP 404 after 1500 ms'), 'HTTP 404 after 1500 ms');
      expect(redact('Null check operator used on a null value'), 'Null check operator used on a null value');
    });
    test('Kotlin frames', () {
      const k = 'at com.gymbuddy.gymbuddy.LabelChannel.recognize(LabelChannel.kt:88)';
      expect(redact(k), k);
    });
    test('routes with one segment and an api route', () {
      expect(redact('POST /api failed'), 'POST /api failed');
    });
    test('fast on long runs (it runs on the UI isolate when an error happens)', () {
      final big = '${'y' * 7900}\n${'#1 a (package:gymbuddy/a.dart:1:1)\n' * 200}${'Ab1' * 3000}';
      final sw = Stopwatch()..start();
      for (var i = 0; i < 10; i++) {
        redact(big);
      }
      expect(sw.elapsedMilliseconds / 10, lessThan(100));
    });
    test('empty and never throws on odd input', () {
      expect(redact(''), '');
      expect(redact('\u0000\uFFFF' * 1000), isA<String>());
    });
  });

  test('reports are built only from redacted text (message, stack, screen, crumbs capped)', () {
    final r = DiagReport.build(
      kind: kindError,
      errorType: 'SocketException',
      message: 'Connection refused http://192.168.1.5:8000/api/products/8906144570480 ${'x' * 900}',
      stack: '#0 Api.sync (package:gymbuddy/api.dart:12:3)\n${'/data/user/0/com.gymbuddy.app/f\n' * 600}',
      screen: 'SettingsScreen',
      breadcrumbs: const [],
      occurredAt: DateTime.utc(2026, 11, 7, 10),
    );
    expect(r.message, isNot(contains('192.168')));
    expect(r.message, isNot(contains('8906144570480')));
    expect(r.message.length, lessThanOrEqualTo(maxMessage));
    expect(r.stack.length, lessThanOrEqualTo(maxStack));
    expect(r.stack, isNot(contains('com.gymbuddy.app')));
    expect(r.stack, startsWith('#0 Api.sync (package:gymbuddy/api.dart:12:3)'));
  });
}
