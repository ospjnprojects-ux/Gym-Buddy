// ADDENDUM F2 (C3) Products tab, logic: label models and texts, the /control/labels calls (WATCH sees, CONTROL
// queues), error sentences, and LabelsController against FakeControlServer. No real server, no network.
import 'package:flutter_test/flutter_test.dart';
import 'package:gymbuddy_server_gui/api.dart';
import 'package:gymbuddy_server_gui/control_api.dart';
import 'package:gymbuddy_server_gui/labels_controller.dart';
import 'package:gymbuddy_server_gui/labels_model.dart';

import 'c3_fixtures.dart';
import 'fake_control_server.dart';

/// A signed-in /control client at [level] on a fake server seen as [kind]; [local] = THIS PC's admin side.
Future<({FakeControlServer server, ControlAdminApi api, List<String> logs})> signedIn(
  ControlLevel level, {
  String kind = 'lan',
  bool thisPc = false,
}) async {
  final s = FakeControlServer(clientKind: thisPc ? 'local' : kind)
    ..remoteEnabled = true
    ..addOperator('coach', 'correct horse 1');
  final logs = <String>[];
  final client = ControlClient(baseUrl: thisPc ? 'http://127.0.0.1:8000' : 'http://192.168.1.20:8000', client: s.client, log: logs.add);
  final pr = await client.pair(code: s.newCode(), operator: 'coach', password: 'correct horse 1', deviceName: 'test', level: level);
  var token = pr.token;
  if (token == null) {
    s.approve(pr.deviceId);
    token = (await client.claim(pr.deviceId, pr.claimSecret!)).token;
  }
  client.token = token;
  final local = thisPc ? HttpAdminApi(baseUrl: 'http://127.0.0.1:8000', tokenFile: writeTempAdminToken(s), client: s.client) : null;
  seedLabels(s, withProducts: thisPc);
  return (server: s, api: ControlAdminApi(client: client, local: local, level: level), logs: logs);
}

void main() {
  group('models and texts', () {
    test('label.json with a second opinion, a barcode mismatch, a conflict and a repair', () {
      final r = LabelResult.fromJson({
        'barcode': mis,
        'label': misLabel(),
        'has_cutout': true,
        'has_clean': true,
        'photos': {'nutrition': true, 'ingredients': true, 'product': true},
        'jobs': [],
      });
      final l = r.label!;
      expect(l.ready, isTrue);
      expect(l.secondOpinion, isTrue);
      expect(l.differences, 1);
      expect(l.comparison.map((c) => c.key), ['kcal', 'protein', 'carbs', 'fat', 'sugars', 'salt'], reason: 'form order');
      expect(l.comparison.firstWhere((c) => c.key == 'carbs').verdictText, 'Differ');
      expect(confirmedSourceText(l.confirmedSource), 'the values typed on a phone');
      expect(l.nutritionFields.first, 'energy_kcal');
      expect(l.nutritionFields, isNot(contains('trans_fat_g')), reason: 'a conflict is left empty, never guessed');
      expect(l.conflicts.single.text, contains('the photos disagree'));
      expect(l.conflicts.single.text, contains('0.2 g on the ingredients photo'));
      expect(l.repairs.single, contains('decimal point lost'));
      expect(l.servingText, 'Serving 330 ml · values per 100 ml');
      expect(l.engineText, 'rapidocr 3.10 (PP-OCRv6 small) · 12.4 s');
      expect(l.barcodeCheck!.mismatch, isTrue);
      expect(l.barcodeCheck!.warning, allOf(contains('8906144570480'), contains(mis), contains('Nothing was renamed')));
      expect(l.cutout.state, 'ready');
      expect(r.readStateText, 'Read: differs from the stored values');
      expect(r.readBlocked(), isNull);
      expect(r.cutoutBlocked(), isNull);
      expect(sourcesText(l.sources['energy_kcal']!), 'both label photos');
      expect(sourcesText(l.sources['sodium_mg']!), 'the nutrition table photo');
      expect(fmtValue('sodium_mg', l.nutrition['sodium_mg']), '2.34 mg');
      expect(fmtValue('energy_kcal', 40.8), '40.8 kcal');
      expect(fmtNum(0.0125), '0.0125');
      expect(fmtNum(10.25), '10.25');
      expect(fmtNum(10.0), '10');
    });

    test('a failed read, a job waiting, missing photos, and garbage never throw', () {
      final r = LabelResult.fromJson({
        'barcode': curd,
        'label': curdLabel(),
        'photos': {'nutrition': true, 'ingredients': false, 'product': false},
        'jobs': [
          {'id': 'a', 'barcode': curd, 'kind': 'read', 'state': 'failed', 'reason': 'the label engine crashed'},
          {'id': 'b', 'barcode': curd, 'kind': 'read', 'state': 'queued', 'note': 'waiting for free memory: 900 MB free, needs 1500 MB (next try in 60 s)'},
        ],
      });
      expect(r.label!.failed, isTrue);
      expect(r.readStateText, 'Waiting to be read');
      expect(r.readBlocked(), 'Already waiting in the queue.');
      expect(r.cutoutBlocked(), contains('No product photo'));
      expect(r.jobs.first.stateText, 'Failed: the label engine crashed');
      expect(r.jobs.last.stateText, 'Waiting for free memory: 900 MB free, needs 1500 MB (next try in 60 s)');
      expect(const LabelJob(note: 'resumed after a server restart').stateText, 'Waiting: resumed after a server restart');
      expect(const LabelJob(state: 'done', note: '6.1 s').stateText, 'Done (6.1 s)');
      expect(const LabelJob(state: 'running').stateText, 'Running now');
      expect(const LabelJob(kind: 'cutout').kindLabel, 'Clean photo');

      expect(LabelResult.fromJson('nonsense', barcode: '12345670').barcode, '12345670');
      expect(LabelResult.fromJson({'label': 'x', 'photos': 3, 'jobs': 'y'}).label, isNull);
      expect(LabelReading.fromJson({'merged': {'nutrition': {'fat_g': 'abc', 'protein_g': '3.5'}}}).nutrition, {'fat_g': null, 'protein_g': 3.5});
      expect(LabelStatus.fromJson(null).summary, 'Label reader state unknown · nothing in the queue');
      expect(const LabelResult(barcode: '12345670').readStateText, 'Not read yet');
      expect(const LabelResult(barcode: '12345670').readBlocked(), contains('No label photo'));
    });

    test('checks read as plain sentences; suspect ones are flagged', () {
      const bad = LabelCheck(check: 'energy_vs_macros', ok: false, detail: 'energy 408 vs 4P+4C+9F = 40.8');
      expect(bad.title, 'Energy fits protein, carbohydrate and fat');
      expect(bad.resultText, 'Suspect value: energy 408 vs 4P+4C+9F = 40.8');
      expect(const LabelCheck(check: 'energy_vs_macros').resultText, startsWith('Not checked'));
      expect(const LabelCheck(check: 'range_sodium_mg', ok: false).title, 'Sodium is in a believable range');
      expect(const LabelCheck(check: 'saturated<=fat', ok: true, detail: '3 <= 5').resultText, 'Passed (3 <= 5)');
      final l = LabelReading.fromJson({
        'state': 'ready',
        'merged': {
          'checks': [
            {'check': 'energy_vs_macros', 'ok': false, 'detail': 'x'},
            {'check': 'sugars<=carbohydrate', 'ok': true},
          ],
        },
      });
      expect(l.suspectChecks, 1);
    });

    test('queue status: summary, known barcodes, engine and memory warnings', () {
      final s = FakeControlServer();
      seedLabels(s, withProducts: false);
      final st = LabelStatus.fromJson(s.labelStatusView());
      expect(st.summary, 'Label reader running · 1 waiting, 1 running · 2 done and 1 failed recently');
      expect(st.knownBarcodes, [oats, curd, mis]);
      expect(st.activeFor(curd).single.kind, 'cutout');
      expect(st.barcodeMismatch, [mis]);
      expect(st.warning, isNull);
      s.labelEngineFound = false;
      expect(LabelStatus.fromJson(s.labelStatusView()).warning, contains('not installed'));
      s
        ..labelEngineFound = true
        ..labelFreeRamMb = 900;
      expect(LabelStatus.fromJson(s.labelStatusView()).warning, contains('Only 900 MB of memory is free'));
      s.labelRunner = 'stopped';
      expect(LabelStatus.fromJson(s.labelStatusView()).warning, contains('not running'));
    });

    test('queue answers and the level rule', () {
      expect(queueAnswerText('read', {'queued': [mis], 'already_queued': [], 'skipped': []}), startsWith('Reading the label is queued.'));
      expect(queueAnswerText('cutout', {'queued': [], 'already_queued': [mis]}), 'Making the clean photo is already in the queue.');
      expect(queueAnswerText('read', {'skipped': [{'barcode': mis, 'reason': 'the queue is full'}]}), 'Not queued: the queue is full.');
      expect(labelJobBlockReason(ControlLevel.watch), 'Your login on this panel is WATCH; this needs CONTROL.');
      expect(labelJobBlockReason(ControlLevel.control), isNull);
      expect(labelJobBlockReason(ControlLevel.full), isNull);
      expect(labelJobBlockReason(null), isNull, reason: 'the old admin-key window');
      expect(levelBlockReason(PanelAction.backup, ControlLevel.watch), 'Your login on this panel is WATCH; this needs CONTROL.',
          reason: 'the existing sentence is unchanged');
      expect(validLabelBarcode('12345670'), isTrue);
      expect(validLabelBarcode('1234567'), isFalse);
      expect(validLabelBarcode('12a45670'), isFalse);
    });
  });

  group('/control/labels', () {
    test('WATCH reads everything but a job is refused before it is sent', () async {
      final f = await signedIn(ControlLevel.watch);
      final st = LabelStatus.fromJson(await f.api.labelsStatus());
      expect(st.queue.length, 2);
      final r = LabelResult.fromJson(await f.api.labelResult(curd));
      expect(r.label!.reason, 'the label engine crashed');
      await expectLater(
        f.api.queueLabelJob('read', mis),
        throwsA(isA<ControlException>()
            .having((e) => e.kind, 'kind', ControlFailure.levelTooLow)
            .having((e) => e.message, 'message', 'Your login on this panel is WATCH; this needs CONTROL.')),
      );
      expect(f.server.requests.where((x) => x.startsWith('POST /control/labels')), isEmpty, reason: 'never sent');
      // the server checks again: a WATCH token that sends it anyway gets the level error
      await expectLater(
        f.api.client.post('/control/labels/read', {'barcode': mis}),
        throwsA(isA<ControlException>().having((e) => e.message, 'm', contains('it needs CONTROL'))),
      );
      expect(f.server.audit.first['route'], '/control/labels/read');
      expect(f.server.audit.first['status'], 403);
      expect(f.server.requests.where((x) => x.contains('/admin/')), isEmpty, reason: 'another server never uses the admin key');
    });

    test('CONTROL queues read and cut-out; doubles, missing photos and bad barcodes are plain', () async {
      final f = await signedIn(ControlLevel.control);
      final a = await f.api.queueLabelJob('read', mis);
      expect(queueAnswerText('read', a), startsWith('Reading the label is queued.'));
      expect(f.server.labelQueue.last, containsPair('barcode', mis));
      expect(queueAnswerText('read', await f.api.queueLabelJob('read', mis)), contains('already in the queue'));
      expect(f.server.calls.where((c) => c == 'POST /control/labels/read').length, 2);

      f.server.labelProducts['87654321'] = FakeLabelProduct(photos: const {'nutrition': false, 'ingredients': false, 'product': false});
      Future<String> fail(Future<Object?> Function() call, {String? bc}) async {
        try {
          await call();
        } on ApiException catch (e) {
          return labelsError(e, barcode: bc).message;
        }
        return 'no error';
      }

      expect(await fail(() => f.api.queueLabelJob('read', '87654321')), 'This product has no label photo on the server, so there is nothing to read.');
      expect(await fail(() => f.api.queueLabelJob('cutout', '87654321')), 'This product has no product photo on the server, so there is nothing to cut out.');
      expect(await fail(() => f.api.labelResult('12345670'), bc: '12345670'), 'The server has no photos or label reading for barcode 12345670.');
      expect(await fail(() => f.api.labelResult('12ab')), 'Barcode must be 8-14 digits.');
      expect(() => f.api.queueLabelJob('scan', mis), throwsArgumentError);
    });

    test('an older server without label reading, a revoked panel, and no secrets in the log', () async {
      final f = await signedIn(ControlLevel.full);
      var ended = '';
      f.api.onUnauthorized = (m) => ended = m;
      f.server.labelsMissing = true;
      try {
        await f.api.labelsStatus();
        fail('expected an error');
      } on ApiException catch (e) {
        expect(labelsError(e).message, contains('no label reading yet'));
      }
      f.server.labelsMissing = false;
      f.server.revoke(f.server.devices.keys.single);
      await expectLater(f.api.labelsStatus(), throwsA(isA<ControlException>()));
      expect(ended, contains('Sign in again'));
      final all = f.logs.join('\n');
      expect(all, contains('GET /control/labels -> '));
      expect(all, isNot(contains('TOKEN')));
      expect(all, isNot(contains('CLAIM_SECRET')));
    });
  });

  group('LabelsController', () {
    test('poll keeps the queue and the barcode on screen fresh; queue() refreshes both', () async {
      final f = await signedIn(ControlLevel.control);
      final c = LabelsController(f.api);
      var notified = 0;
      c.addListener(() => notified++);
      await c.poll();
      expect(c.statusLoaded, isTrue);
      expect(c.status!.running, 1);
      await c.setFocus(oats);
      expect(c.results[oats]!.readStateText, 'Reading now');

      // the runner finishes the job: the next poll picks it up because a job of the focus was running
      f.server
        ..finishLabelJob(f.server.labelQueue.first['id'] as String, 'failed', reason: 'the job took longer than 600 s and was stopped')
        ..labelProducts[oats]!.label = {'state': 'failed', 'reason': 'the job took longer than 600 s and was stopped'};
      await c.poll();
      expect(c.results[oats]!.readStateText, 'Read failed');
      expect(c.results[oats]!.label!.reason, contains('600 s'));
      expect(c.status!.failedRecent, 2);

      final msg = await c.queue('read', oats);
      expect(msg, startsWith('Reading the label is queued.'));
      expect(c.results[oats]!.activeJob('read'), isNotNull);
      expect(c.status!.queued, 2);
      expect(c.isSending('read', oats), isFalse);
      expect(notified, greaterThan(4));
    });

    test('WATCH: the reason, no request; errors are kept per barcode; photos only on THIS PC', () async {
      final f = await signedIn(ControlLevel.watch);
      final c = LabelsController(f.api);
      expect(c.jobBlockReason, contains('needs CONTROL'));
      await expectLater(c.queue('cutout', mis), throwsA(isA<ApiException>().having((e) => e.message, 'm', contains('WATCH'))));
      expect(f.server.requests.where((x) => x.startsWith('POST')).where((x) => x.contains('labels')), isEmpty);
      await c.setFocus('12345670');
      expect(c.resultErrors['12345670'], contains('no photos or label reading'));
      expect(c.canShowPhotos, isFalse);
      expect(c.photoUrl(mis, 'clean'), isNull);
    });

    test('THIS PC: photo URLs go to the admin routes with the admin key (cache-busted by the cut-out time)', () async {
      final f = await signedIn(ControlLevel.full, thisPc: true);
      final c = LabelsController(f.api);
      await c.setFocus(mis);
      expect(c.canShowPhotos, isTrue);
      expect(c.photoUrl(mis, 'clean'), 'http://127.0.0.1:8000/admin/labels/$mis/image/clean?v=2026-11-03T10%3A44%3A02Z');
      expect(c.photoUrl(mis, 'cutout'), startsWith('http://127.0.0.1:8000/admin/labels/$mis/image/cutout'));
      expect(c.photoUrl(mis, 'product'), 'http://127.0.0.1:8000/admin/products/$mis/photo/product');
      expect(c.photoHeaders, {'X-Admin-Token': f.server.adminToken});
    });
  });
}
