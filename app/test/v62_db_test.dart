// 0.6.2: deleting a session / feedback cleans up its media (local file +
// server DELETE, retried, 404 = done); orphan and tombstone sweep at sync.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:gymbuddy/auth.dart';
import 'package:gymbuddy/db.dart';
import 'package:gymbuddy/feedback_model.dart';
import 'package:gymbuddy/feedback_screen.dart';
import 'package:gymbuddy/media_store.dart';
import 'package:gymbuddy/workout_db.dart';
import 'package:gymbuddy/workout_history.dart';
import 'package:gymbuddy/workout_model.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

Workout _done({bool manual = true, DateTime? start, Duration length = const Duration(hours: 1)}) {
  final s = start ?? DateTime(2026, 10, 3, 18);
  return Workout.plan(name: 'Push', now: s)
    ..manual = manual
    ..begin(s)
    ..finish(s.add(length));
}

void main() {
  group('deletes clean up media (database)', () {
    late Directory dir;

    setUpAll(() async {
      sqfliteFfiInit();
      databaseFactory = databaseFactoryFfi;
      SharedPreferences.setMockInitialValues({'server_url': 'http://gym.test'});
      await databaseFactory.deleteDatabase('${await getDatabasesPath()}/gymbuddy.db');
      Scope.uid = 'u62';
      Session.token = 'tok';
      dir = Directory.systemTemp.createTempSync('gb62media_');
      MediaStore.dirOverride = dir.path;
    });

    Future<MediaRef> adopt(String kind, {bool forFeedback = false}) async {
      final src = File('${dir.path}/src-${DateTime.now().microsecondsSinceEpoch}')
        ..writeAsBytesSync(List.filled(8, 7));
      return MediaStore.instance.adopt(src.path, kind, forFeedback: forFeedback);
    }

    File fileOf(MediaRef m) => File('${dir.path}/${m.fileName}');

    test('deleting a session queues every check-in file; Undo restores; sync DELETEs', () async {
      final photo = await adopt(kindPhoto), voice = await adopt(kindVoice), video = await adopt(kindVideo);
      // The photo was already uploaded: Undo must not re-upload it.
      final row = (await MediaStore.instance.row(photo.id))!..state = mediaUploaded;
      await MediaStore.instance.put(row.toRow());
      final w = _done()..checkin = Checkin(photos: [photo], voice: [voice], videos: [video]);
      await WorkoutDb.instance.save(w);

      await softDeleteSession(w);
      expect((await WorkoutDb.instance.byId(w.id))!.deleted, isTrue);
      for (final m in [photo, voice, video]) {
        expect((await MediaStore.instance.row(m.id))!.state, mediaDelete);
        expect(fileOf(m).existsSync(), isTrue); // kept for Undo
      }
      await undeleteSession(w);
      expect((await WorkoutDb.instance.byId(w.id))!.deleted, isFalse);
      expect((await MediaStore.instance.row(photo.id))!.state, mediaUploaded);
      expect((await MediaStore.instance.row(voice.id))!.state, mediaLocal); // never queued

      await softDeleteSession(w);
      final calls = <String>[];
      var status = 500; // server trouble first: retried at the next sync
      final client = MockClient((r) async {
        calls.add('${r.method} ${r.url.path}');
        return http.Response('', r.method == 'DELETE' ? status : 200);
      });
      await MediaStore.instance.run(client: client);
      // Only the photo that an older version uploaded needs a server DELETE;
      // local-only voice and video never reached the server.
      expect(calls.where((c) => c.startsWith('DELETE')), ['DELETE /api/media/${photo.id}']);
      expect(calls.any((c) => c.startsWith('PUT')), isFalse);
      for (final m in [photo, voice, video]) {
        expect(fileOf(m).existsSync(), isFalse); // local file gone at once
      }
      expect((await MediaStore.instance.row(photo.id))!.state, mediaDelete); // retried
      expect((await MediaStore.instance.row(voice.id))!.state, mediaGone);
      calls.clear();
      status = 404; // already gone = success
      await MediaStore.instance.run(client: client);
      expect(calls.where((c) => c.startsWith('DELETE')).toSet(), {'DELETE /api/media/${photo.id}'});
      for (final m in [photo, voice, video]) {
        expect((await MediaStore.instance.row(m.id))!.state, mediaGone);
      }
      calls.clear();
      await MediaStore.instance.run(client: client);
      expect(calls, isEmpty); // idempotent: nothing left to do
    });

    test('deleting feedback queues its voice notes', () async {
      final v = await adopt(kindVoice, forFeedback: true);
      final f = FeedbackItem(message: 'hi', voice: [v]);
      await FeedbackDb.instance.save(f);
      await deleteFeedback(f);
      expect((await MediaStore.instance.row(v.id))!.state, mediaDelete);
      await undeleteFeedback(f);
      expect((await MediaStore.instance.row(v.id))!.state, mediaPending);
      expect((await FeedbackDb.instance.all()).single.deleted, isFalse);
    });

    test('sync sweep: tombstones from older apps get DELETEd, old orphans dropped', () async {
      // A session deleted by 0.6.1 (no media marked) and an orphan from a
      // check-in that was never saved (app killed).
      final lost = await adopt(kindPhoto);
      await MediaStore.instance.put((await MediaStore.instance.row(lost.id))!.toRow()..['state'] = mediaUploaded);
      final w = _done()..checkin = Checkin(photos: [lost]);
      w.deleted = true;
      await WorkoutDb.instance.save(w);
      final orphan = MediaRef(id: 'bbbbbbbb-1', kind: kindPhoto, createdAt: '2026-01-01T00:00:00Z');
      fileOf(orphan).writeAsBytesSync([1, 2, 3]);
      await MediaStore.instance.put(MediaRow(orphan).toRow());

      final calls = <String>[];
      final client = MockClient((r) async {
        calls.add('${r.method} ${r.url.path}');
        return http.Response('{"ok":true}', 200);
      });
      final usage = mediaUsage([
        for (final x in await WorkoutDb.instance.withCheckins())
          (deleted: x.deleted, media: x.checkin?.allMedia ?? const <MediaRef>[]),
      ]);
      await MediaStore.instance.run(
        client: client,
        referenced: usage.referenced,
        fromDeleted: usage.fromDeleted,
      );
      expect(calls, contains('DELETE /api/media/${lost.id}'));
      expect(calls.where((c) => c.contains(orphan.id)), isEmpty); // never uploaded
      expect(await MediaStore.instance.row(orphan.id), isNull);
      expect(fileOf(orphan).existsSync(), isFalse);
      expect(fileOf(lost).existsSync(), isFalse);
    });
  });

}
