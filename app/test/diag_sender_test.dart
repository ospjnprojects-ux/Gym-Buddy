// ADDENDUM D2 senders against a fake server: POST /api/diagnostics (batches
// of 20, 32 KB, offline queue, back-off, retry, idempotent client ids,
// rejected never retried) and POST /api/label-corrections (D2-B: consent,
// record shape, 10 per call, 64 KB, queue file).
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:gymbuddy/auth.dart';
import 'package:gymbuddy/diagnostics/diag_report.dart';
import 'package:gymbuddy/diagnostics/diagnostics.dart';
import 'package:gymbuddy/diagnostics/label_corrections.dart';
import 'package:gymbuddy/diagnostics/outbox.dart';
import 'package:gymbuddy/label_read/label_read.dart';
import 'package:gymbuddy/label_ui/label_values.dart';
import 'package:gymbuddy/native/native_label.dart';
import 'package:gymbuddy/server_addresses.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'diag_fakes.dart';
import 'label_ui_logic_test.dart' show table;

DiagReport rep(int i, {String stack = ''}) => DiagReport.build(
  kind: kindError,
  errorType: 'E$i',
  message: 'm$i',
  stack: stack,
  screen: 'S',
  breadcrumbs: const [],
  occurredAt: DateTime.utc(2026, 11, 7).add(Duration(minutes: i)),
);

void main() {
  late FakeDiagServer server;
  late ManualScheduler sched;
  late DateTime now;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    server = FakeDiagServer();
    sched = ManualScheduler();
    now = DateTime.utc(2026, 11, 7, 12);
    Diagnostics.transportOverride = server;
    Diagnostics.scheduler = sched.call;
    Diagnostics.clock = () => now;
  });

  void queueN(int n, {String stack = ''}) {
    for (var i = 0; i < n; i++) {
      final r = Diagnostics.store.add(rep(i, stack: stack));
      Diagnostics.store.setState([r.clientId], DiagState.queued);
    }
  }

  group('problem reports', () {
    test('45 queued -> 3 calls of <= 20, exact wire keys, all marked sent', () async {
      queueN(45);
      final o = await Diagnostics.outbox.run();
      expect((o.sent, o.remaining), (45, 0));
      expect(server.calls.map((c) => (c.$2['reports'] as List).length), [20, 20, 5]);
      expect(server.calls.every((c) => c.$1 == '/api/diagnostics'), isTrue);
      expect(server.problems, isEmpty);
      final w = (server.calls.first.$2['reports'] as List).first as Map;
      expect(w.keys.toSet(), {
        'client_id', 'fingerprint', 'kind', 'app_version', 'build', 'android', 'device_model', 'screen', //
        'error_type', 'message', 'stack', 'breadcrumbs', 'memory', 'occurred_at',
      });
      expect((w['memory'] as Map).keys.toSet(), {'free_mb', 'total_mb'});
      expect(w['build'], isA<int>());
      expect(Diagnostics.store.all.every((r) => r.state == DiagState.sent), isTrue);
    });

    test('every report on the wire is <= 32 KB even with a huge stack', () {
      final r = rep(1, stack: List.generate(4000, (i) => '#$i f$i (package:gymbuddy/a.dart:$i:1)').join('\n'));
      r.breadcrumbs.clear();
      expect(utf8.encode(jsonEncode(r.toWire())).length, lessThanOrEqualTo(maxReportBytes));
      expect((r.toWire()['stack'] as String).length, lessThanOrEqualTo(maxStack));
    });

    test('offline: kept, back-off 30 s, then 1 min; a retry later sends; force ignores the back-off', () async {
      queueN(3);
      server.script.addAll([0, 503]);
      var o = await Diagnostics.outbox.run();
      expect((o.sent, o.remaining, o.status), (0, 3, 0));
      expect(sched.planned, [const Duration(seconds: 30)]);
      // Within the back-off nothing is tried.
      o = await Diagnostics.outbox.run();
      expect(o.waiting, isTrue);
      expect(server.calls.length, 1);
      // The planned retry fires after 30 s and fails again (503): 1 min.
      now = now.add(const Duration(seconds: 31));
      sched.runAll();
      await Future<void>.delayed(Duration.zero);
      await Future<void>.delayed(Duration.zero);
      expect(server.calls.length, 2);
      expect(sched.planned.last, const Duration(minutes: 1));
      // A tap on Send goes through at once and resets the back-off.
      o = await Diagnostics.outbox.run(force: true);
      expect((o.sent, o.remaining), (3, 0));
      expect(Diagnostics.outbox.backoff.failures, 0);
    });

    test('401 / 404 / 429 are retried later; 400 / 413 / 422 are never retried', () async {
      for (final code in [401, 404, 429]) {
        Diagnostics.store.clear();
        Diagnostics.outbox.backoff.succeed();
        queueN(1);
        server.script.add(code);
        final o = await Diagnostics.outbox.run();
        expect((o.status, o.remaining), (code, 1), reason: '$code');
        expect(Diagnostics.store.all.single.state, DiagState.queued);
      }
      for (final code in [400, 413, 422]) {
        Diagnostics.store.clear();
        Diagnostics.outbox.backoff.succeed();
        queueN(1);
        server.script.add(code);
        final o = await Diagnostics.outbox.run();
        expect((o.rejected, o.remaining), (1, 0), reason: '$code');
        expect(Diagnostics.store.all.single.state, DiagState.rejected);
      }
    });

    test('429 with Retry-After: waits at least that long (longer than the 30 s step)', () async {
      queueN(2);
      server.script.add(429);
      final o = await Diagnostics.outbox.run();
      expect((o.status, o.remaining), (429, 2));
      expect(sched.planned, [const Duration(seconds: 120)]);
      expect(Diagnostics.outbox.backoff.wait, const Duration(seconds: 120));
      now = now.add(const Duration(seconds: 60));
      expect((await Diagnostics.outbox.run()).waiting, isTrue);
      now = now.add(const Duration(seconds: 61));
      expect((await Diagnostics.outbox.run()).sent, 2);
    });

    test('413 / 400 on a batch: retried one by one, only the refused report is dropped', () async {
      queueN(5);
      server.results.addAll([
        const PostResult(413, {'error': 'too_large'}), // the batch of 5
        const PostResult(400, {'error': 'bad_request'}), // report 1 alone
      ]);
      final o = await Diagnostics.outbox.run();
      expect((o.sent, o.rejected, o.remaining), (4, 1, 0));
      expect(server.calls.map((c) => (c.$2['reports'] as List).length), [5, 1, 1, 1, 1, 1]);
      expect(Diagnostics.store.all.where((r) => r.state == DiagState.rejected).length, 1);
      expect(sched.planned, isEmpty); // a refusal is not a reason to retry
    });

    test('the fake server refuses > 20 per call (too_many) and > 656 KB (413)', () async {
      final many = [for (var i = 0; i < 21; i++) rep(i).toWire()];
      expect((await server.post('/api/diagnostics', {'reports': many})).code, 'too_many');
      // 20 reports at their 32 KB cap always fit under the server's ~656 KB body limit.
      final big = [for (var i = 0; i < 20; i++) rep(i, stack: List.generate(3000, (j) => '#$j f$j').join('\n')).toWire()];
      expect(utf8.encode(jsonEncode({'reports': big})).length, lessThanOrEqualTo(656 * 1024));
      expect((await server.post('/api/diagnostics', {'reports': big})).status, 200);
      final huge = {'reports': [{'client_id': 'x', 'stack': 'z' * (700 * 1024)}]};
      expect((await server.post('/api/diagnostics', huge)).status, 413);
    });

    test('idempotent: a report whose "sent" mark was lost is a duplicate on the server', () async {
      queueN(2);
      await Diagnostics.outbox.run();
      for (final r in Diagnostics.store.all) {
        r.state = DiagState.queued; // the phone lost the mark
      }
      await Diagnostics.outbox.run();
      expect(server.reports.length, 2);
      expect(server.calls.length, 2);
    });

    test('backoff ladder caps at 30 min', () {
      final b = Backoff(clock: () => now);
      final d = [for (var i = 0; i < 9; i++) b.fail()];
      expect(d.take(6), Backoff.defaultSteps);
      expect(d.last, const Duration(minutes: 30));
      expect(b.ready, isFalse);
      b.succeed();
      expect(b.ready, isTrue);
    });
  });

  group('HttpJsonTransport (same device token as sync)', () {
    setUp(() {
      ServerAddresses.resetForTests();
      ServerAddresses.store = MemoryAddressStore([const SavedAddress(AddressKind.lan, 'http://192.168.1.5:8000')]);
    });

    test('POSTs JSON with Bearer + device id + build; reads the answer', () async {
      Session.token = 'tok';
      late http.Request seen;
      final t = HttpJsonTransport(
        client: MockClient((req) async {
          seen = req;
          return http.Response(jsonEncode({'accepted': 1, 'duplicates': 0, 'rejected': 0}), 200);
        }),
      );
      final r = await t.post('/api/diagnostics', {'reports': []}, headers: {'X-GymBuddy-Product-Sharing': 'on'});
      expect(seen.headers['X-GymBuddy-Product-Sharing'], 'on');
      expect((r.ok, r.body['accepted']), (true, 1));
      expect(seen.url.toString(), 'http://192.168.1.5:8000/api/diagnostics');
      expect(seen.headers['Authorization'], 'Bearer tok');
      expect(seen.headers['X-GymBuddy-Device'], isNotNull);
      expect(seen.headers['X-GymBuddy-Build'], isNotNull);
      expect(seen.headers['Content-Type'], contains('application/json'));
    });

    test('signed out: no request (401); network error: 0; a 401 here does not sign the user out', () async {
      Session.token = null;
      var calls = 0;
      final none = await HttpJsonTransport(client: MockClient((_) async {
        calls++;
        return http.Response('{}', 200);
      })).post('/x', {});
      expect((none.status, calls), (401, 0));
      Session.token = 'tok';
      final off = await HttpJsonTransport(client: MockClient((_) async => throw const SocketException('down'))).post('/x', {});
      expect(off.status, 0);
      final four = await HttpJsonTransport(client: MockClient((_) async => http.Response('', 401))).post('/x', {});
      expect(four.status, 401);
      final limited = await HttpJsonTransport(
        client: MockClient((_) async => http.Response('{"error":"rate_limited"}', 429, headers: {'retry-after': '90'})),
      ).post('/x', {});
      expect((limited.status, limited.code, limited.retryAfter), (429, 'rate_limited', const Duration(seconds: 90)));
      final nc = await HttpJsonTransport(
        client: MockClient((_) async => http.Response('{"error":"no_consent"}', 403)),
      ).post('/x', {});
      expect((nc.status, nc.code, nc.rejected), (403, 'no_consent', false));
      expect(Session.token, 'tok');
    });
  });

  group('label corrections (D2-B)', () {
    final draft = draftFrom(
      readLabel(table([('Energy', '452 kcal'), ('Protein', '6.2 g'), ('Fat', '20 g')], after: ['Ingredients: Wheat flour, sugar.'])),
    );
    final ocr = OcrResult(
      width: 600,
      height: 800,
      boxes: table([('Energy', '452 kcal'), ('Protein', '6.2 g')]),
    );
    final confirmation = LabelConfirmation(
      values: {for (final f in draft.fields) f.spec.nutrient: f.value}..[Nutrient.protein] = 6.9,
      servingG: draft.servingG,
      ingredientsText: draft.ingredientsText,
    );

    test('record shape: barcode, photo lines with conf, parsed vs confirmed, corrected fields', () {
      final rec = labelCorrectionFrom(
        barcode: '8906144570510',
        draft: draft,
        photos: [('8906144570510_nutrition_1730000000.jpg', ocr)],
        confirmation: confirmation,
        appVersion: '0.16.0',
        engine: 'mlkit-text-latin',
        clientId: 'c1',
        occurredAt: DateTime.utc(2026, 11, 7, 9),
      );
      expect(rec.keys.toSet(), {
        'client_id', 'barcode', 'app_version', 'engine', 'photos', 'parsed', 'confirmed', 'corrected', 'occurred_at',
      });
      expect(rec['occurred_at'], '2026-11-07T09:00:00.000Z');
      final ph = (rec['photos'] as List).single as Map;
      expect(ph['role'], 'nutrition');
      final lines = (ph['lines'] as List).cast<Map>();
      expect(lines.map((l) => l['text']), contains('Energy'));
      expect(lines.every((l) => l.keys.toSet().containsAll({'text', 'conf'}) && l.length == 2), isTrue);
      expect((rec['parsed'] as Map)['protein_g'], 6.2);
      expect((rec['confirmed'] as Map)['protein_g'], 6.9);
      expect(rec['corrected'], ['protein_g']);
      expect(jsonEncode(rec), isNot(contains('.jpg'))); // file names never leave
    });

    test('photo role from the file name', () {
      expect(photoRoleOf('8906144570510_ingredients_17.jpg'), 'ingredients');
      expect(photoRoleOf('x.png'), 'label');
    });

    test('<= 64 KB: a huge photo loses lines from the end', () {
      final lines = [for (var i = 0; i < 5000; i++) (text: 'line $i ${'w' * 40}', conf: 0.91)];
      final rec = buildLabelCorrection(
        clientId: 'c',
        barcode: '1',
        appVersion: 'v',
        engine: 'e',
        photos: [(role: 'nutrition', lines: lines)],
        parsed: const {},
        confirmed: const {},
        corrected: const [],
        occurredAt: now,
      );
      expect(utf8.encode(jsonEncode(rec)).length, lessThanOrEqualTo(maxLabelRecordBytes));
      final kept = ((rec['photos'] as List).single as Map)['lines'] as List;
      expect(kept.first['text'], startsWith('line 0 '));
      expect(kept.length, greaterThan(100));
    });

    test('no product-sharing consent: nothing kept, nothing sent', () async {
      final q = LabelCorrections(transport: server, consent: () async => false);
      expect(await q.add({'client_id': 'a'}), isFalse);
      expect(q.pending, isEmpty);
      expect(server.calls, isEmpty);
    });

    test('with consent: queued, sent in batches of 10, removed once accepted; resend = duplicate', () async {
      final q = LabelCorrections(transport: server, consent: () async => true, clock: () => now, sendOnAdd: false);
      for (var i = 0; i < 23; i++) {
        q.pending; // never blocks
        await q.add({'client_id': 'c$i', 'barcode': '8906144570510', 'records_test': i});
      }
      await q.outbox.run();
      expect(q.pending, isEmpty);
      expect(server.records.length, 23);
      expect(server.calls.every((c) => (c.$2['records'] as List).length <= 10), isTrue);
      final before = server.records.length;
      final r = await server.post('/api/label-corrections', {
        'records': [server.records['c1']],
      }, headers: {productSharingHeader: 'on'});
      expect((r.body['accepted'], r.body['duplicates']), (0, 1));
      expect(server.records.length, before);
    });

    test('offline: kept in the queue file, reloaded later, then sent; consent taken back = not sent', () async {
      final dir = Directory.systemTemp.createTempSync('gb_label_corr_');
      addTearDown(() => dir.deleteSync(recursive: true));
      var consent = true;
      server.script.add(0);
      final q = LabelCorrections(dir: () async => dir, transport: server, consent: () async => consent, scheduler: sched.call, sendOnAdd: false);
      await q.add({'client_id': 'k1', 'barcode': '1'});
      await q.outbox.run();
      await q.flush();
      expect(File('${dir.path}/label_corrections.json').existsSync(), isTrue);
      final again = LabelCorrections(dir: () async => dir, transport: server, consent: () async => consent);
      await again.load();
      expect(again.pending.single['client_id'], 'k1');
      consent = false;
      final o = await again.outbox.run(force: true);
      expect(o.sent, 0);
      expect(server.records, isEmpty);
      consent = true;
      await again.outbox.run(force: true);
      expect(server.records.keys, ['k1']);
      expect(again.pending, isEmpty);
    });

    test('every POST carries X-GymBuddy-Product-Sharing: on', () async {
      final q = LabelCorrections(transport: server, consent: () async => true, clock: () => now, sendOnAdd: false);
      await q.add({'client_id': 'h1'});
      await q.outbox.run();
      expect(server.records.keys, ['h1']);
      expect(server.sentHeaders.every((h) => h['X-GymBuddy-Product-Sharing'] == 'on'), isTrue);
    });

    test('403 no_consent: records kept, no retry planned, nothing sent until the consent changes', () async {
      var consent = true;
      final q = LabelCorrections(transport: server, consent: () async => consent, clock: () => now, scheduler: sched.call, sendOnAdd: false);
      server.results.add(const PostResult(403, {'error': 'no_consent'}));
      await q.add({'client_id': 'n1'});
      await q.outbox.run();
      expect(q.pending.single['client_id'], 'n1');
      expect(q.noConsentSince, isNotNull);
      expect(sched.planned, isEmpty);
      final calls = server.calls.length;
      await q.outbox.run(force: true);
      expect(server.calls.length, calls); // stopped: nothing asked
      consent = false; // the user switches sharing off ...
      await q.outbox.run();
      expect(q.noConsentSince, isNull);
      consent = true; // ... and on again: retried
      await q.outbox.run();
      expect(server.records.keys, ['n1']);
      expect(q.pending, isEmpty);
    });

    test('403 no_consent stop is re-checked after a day', () async {
      final q = LabelCorrections(transport: server, consent: () async => true, clock: () => now, sendOnAdd: false);
      server.results.add(const PostResult(403, {'error': 'no_consent'}));
      await q.add({'client_id': 'd1'});
      await q.outbox.run();
      expect(server.records, isEmpty);
      now = now.add(noConsentRecheck + const Duration(minutes: 1));
      await q.outbox.run(force: true);
      expect(server.records.keys, ['d1']);
    });

    test('429 on corrections honours Retry-After; 413 batch is split', () async {
      final q = LabelCorrections(transport: server, consent: () async => true, clock: () => now, scheduler: sched.call, sendOnAdd: false);
      server.script.add(429);
      server.retryAfter = const Duration(minutes: 3);
      await q.add({'client_id': 'r1'});
      await q.add({'client_id': 'r2'});
      await q.outbox.run();
      expect(sched.planned.last, const Duration(minutes: 3));
      expect(q.pending.length, 2);
      now = now.add(const Duration(minutes: 4));
      server.results.addAll([const PostResult(413, {'error': 'too_large'}), const PostResult(413, {'error': 'too_large'})]);
      final o = await q.outbox.run();
      expect((o.sent, o.rejected), (1, 1));
      expect(q.pending, isEmpty);
    });

    test('the label-review hook queues a record only with consent and never throws', () async {
      LabelCorrections.instance = LabelCorrections(transport: server, consent: () async => false);
      recordLabelCorrection(barcode: '1', draft: draft, photos: [('a.jpg', ocr)], confirmation: confirmation, engine: 'e');
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(server.records, isEmpty);
      LabelCorrections.instance = LabelCorrections(transport: server, consent: () async => true, clock: () => now);
      recordLabelCorrection(barcode: '1', draft: draft, photos: [('a.jpg', ocr)], confirmation: confirmation, engine: 'e');
      for (var i = 0; i < 50 && server.records.isEmpty; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      final rec = server.records.values.single;
      expect(rec['engine'], 'e');
      expect(rec['corrected'], ['protein_g']);
      expect(math.max(0, (rec['photos'] as List).length), 1);
    });
  });
}
