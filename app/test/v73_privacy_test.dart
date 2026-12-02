// 0.7.3 privacy (ADDENDUM M): sync permissions gate Api.sync, the purge call,
// check-in media never uploads, the explicit 'Save to gallery' action.
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gymbuddy/api.dart';
import 'package:gymbuddy/auth.dart';
import 'package:gymbuddy/db.dart';
import 'package:gymbuddy/feedback_model.dart';
import 'package:gymbuddy/gallery_saver.dart';
import 'package:gymbuddy/media_store.dart';
import 'package:gymbuddy/media_view.dart';
import 'package:gymbuddy/privacy_screen.dart';
import 'package:gymbuddy/product_store.dart';
import 'package:gymbuddy/sync_permissions.dart';
import 'package:gymbuddy/workout_db.dart';
import 'package:gymbuddy/workout_model.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

// A valid 1x1 PNG.
final _png = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==',
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('SyncPermissions', () {
    late MemoryPermissionStore mem;
    setUp(() {
      SharedPreferences.setMockInitialValues({});
      mem = MemoryPermissionStore();
      SyncPermissions.store = mem;
      Scope.uid = 'a';
    });
    tearDown(() => SyncPermissions.store = const PrefsPermissionStore());

    test('every category is OFF by default; feedback is not a category', () async {
      final p = await SyncPermissions.load();
      expect(p.enabled, isEmpty);
      expect(p.feedbackOnly, isTrue);
      expect(syncCategories, [
        'workouts', 'sessions', 'notes', 'gyms', 'day_marks', 'food', 'machines', 'exercise_defs',
        'products_share',
      ]);
      expect(syncCategories, isNot(contains('feedback')));
    });

    test('per user, persisted, and turning on resets the pull cursor', () async {
      await SyncPermissions.setEnabled(syncNotes, true);
      expect((await SyncPermissions.load()).allows(syncNotes), isTrue);
      expect((await SyncPermissions.load()).feedbackOnly, isFalse);
      Scope.uid = 'b';
      expect((await SyncPermissions.load()).enabled, isEmpty);
      Scope.uid = 'a';
      await SyncPermissions.setEnabled(syncNotes, false);
      expect((await SyncPermissions.load()).enabled, isEmpty);
    });

    test('products_share is the product consent', () async {
      expect(await SyncPermissions.isEnabled(syncProductsShare), isFalse);
      await SyncPermissions.setEnabled(syncProductsShare, true);
      expect(await ProductPrefs.consent(), ShareConsent.allowed);
      expect(await SyncPermissions.isEnabled(syncProductsShare), isTrue);
      await SyncPermissions.setEnabled(syncProductsShare, false);
      expect(await ProductPrefs.consent(), ShareConsent.never);
    });
  });

  group('Api.sync gating, purge and media (database)', () {
    late Directory dir;

    setUpAll(() async {
      sqfliteFfiInit();
      databaseFactory = databaseFactoryFfi;
      dir = Directory.systemTemp.createTempSync('gb73_');
      await databaseFactory.setDatabasesPath(dir.path);
      MediaStore.dirOverride = '${dir.path}/media';
      Scope.uid = 'u73';
      Session.token = 'tok';
    });

    setUp(() {
      SharedPreferences.setMockInitialValues({'server_url': 'http://gym.test'});
      SyncPermissions.store = MemoryPermissionStore();
    });
    tearDown(() => SyncPermissions.store = const PrefsPermissionStore());

    Future<File> src() async {
      final f = File('${dir.path}/s-${DateTime.now().microsecondsSinceEpoch}.bin');
      await f.writeAsBytes(_png);
      return f;
    }

    /// Runs [Api.sync]; returns the sync request body and every other request.
    Future<({Map<String, dynamic> body, List<String> others})> runSync(
      SyncPermissions perm, {
      Map<String, dynamic> response = const {},
    }) async {
      late Map<String, dynamic> body;
      final others = <String>[];
      final client = MockClient((r) async {
        if (r.url.path == '/api/sync') {
          body = jsonDecode(r.body) as Map<String, dynamic>;
          return http.Response(
            jsonEncode({'accepted': 0, 'server_time': '2026-10-07T10:00:00Z', ...response}),
            200,
          );
        }
        others.add('${r.method} ${r.url.path}${r.url.hasQuery ? '?${r.url.query}' : ''}');
        return http.Response('{}', 200);
      });
      await http.runWithClient(() => Api.sync(permissions: perm), () => client);
      return (body: body, others: others);
    }

    test('only feedback enabled: the request carries just feedback; local data stays', () async {
      final note = Note.create()..title = 'private';
      await NotesDb.instance.save(note);
      await GymDb.instance.save(Gym(name: 'Home gym', lat: 1, lon: 2));
      await FeedbackDb.instance.save(FeedbackItem(message: 'hello'));

      final r = await runSync(SyncPermissions.none, response: {
        'notes': [
          {'id': 'n-remote', 'title': 'from server', 'body': '', 'updated_at': '2999-01-01T00:00:00Z'},
        ],
        'gyms': [
          {'id': 'g-remote', 'name': 'srv', 'lat': 1, 'lon': 1, 'updated_at': '2999-01-01T00:00:00Z'},
        ],
      });
      expect(r.body.keys.toSet(), {'device_id', 'since', 'feedback'});
      expect((r.body['feedback'] as List).single['message'], 'hello');
      // Not pushed: still dirty. Not pulled: remote rows were not applied.
      expect((await NotesDb.instance.dirtyNotes()).map((n) => n.id), contains(note.id));
      expect((await GymDb.instance.dirty()), isNotEmpty);
      expect((await NotesDb.instance.visibleNotes()).map((n) => n.id), [note.id]);
      expect((await GymDb.instance.all()).map((g) => g.name), ['Home gym']);
      expect(await FeedbackDb.instance.dirty(), isEmpty); // feedback was sent
      expect(r.others, isEmpty);
    });

    test('an enabled category is pushed and pulled; the others stay out', () async {
      final r = await runSync(
        const SyncPermissions({syncNotes}),
        response: {
          'notes': [
            {'id': 'n-remote', 'title': 'from server', 'body': '', 'updated_at': '2999-01-01T00:00:00Z'},
          ],
          'gyms': [
            {'id': 'g-remote', 'name': 'srv', 'lat': 1, 'lon': 1, 'updated_at': '2999-01-01T00:00:00Z'},
          ],
        },
      );
      expect(r.body.keys.toSet(), {'device_id', 'since', 'notes', 'feedback'});
      expect((r.body['notes'] as List).map((n) => n['title']), contains('private'));
      expect(await NotesDb.instance.dirtyNotes(), isEmpty);
      expect((await NotesDb.instance.visibleNotes()).map((n) => n.title), contains('from server'));
      expect((await GymDb.instance.all()).map((g) => g.name), ['Home gym']); // gyms still off
    });

    test('default permissions (nothing enabled) send only feedback', () async {
      late Map<String, dynamic> body;
      final client = MockClient((r) async {
        if (r.url.path == '/api/sync') body = jsonDecode(r.body) as Map<String, dynamic>;
        return http.Response(jsonEncode({'accepted': 0, 'server_time': '2026-10-07T11:00:00Z'}), 200);
      });
      await http.runWithClient(() => Api.sync(), () => client);
      expect(body.keys.toSet(), {'device_id', 'since', 'feedback'});
    });

    test('check-in media is never uploaded; feedback voice uploads with purpose=feedback', () async {
      final channelCalls = <String>[];
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
        GallerySaver.channel,
        (c) async => channelCalls.add(c.method),
      );
      addTearDown(
        () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(GallerySaver.channel, null),
      );
      final photo = await MediaStore.instance.adopt((await src()).path, kindPhoto);
      final voice = await MediaStore.instance.adopt((await src()).path, kindVoice);
      final video = await MediaStore.instance.adopt((await src()).path, kindVideo);
      for (final m in [photo, voice, video]) {
        expect((await MediaStore.instance.row(m.id))!.state, mediaLocal);
      }
      // A queue entry left by an older version is dropped, the file is kept.
      final old = await MediaStore.instance.adopt((await src()).path, kindPhoto);
      await MediaStore.instance.put(MediaRow(old, state: mediaPending).toRow());
      final t0 = DateTime(2026, 10, 3, 18);
      final w = Workout.plan(name: 'Push', now: t0)
        ..manual = true
        ..begin(t0)
        ..finish(t0.add(const Duration(hours: 1)))
        ..checkin = Checkin(photos: [photo, old], voice: [voice], videos: [video]);
      await WorkoutDb.instance.save(w);

      final note = await MediaStore.instance.adopt((await src()).path, kindVoice, forFeedback: true);
      await FeedbackDb.instance.save(FeedbackItem(message: 'with voice', voice: [note]));

      final r = await runSync(SyncPermissions.none);
      final puts = r.others.where((o) => o.startsWith('PUT')).toList();
      expect(puts, ['PUT /api/media/${note.id}?kind=voice&purpose=feedback']);
      for (final m in [photo, old, voice, video]) {
        expect(File('${MediaStore.dirOverride}/${m.fileName}').existsSync(), isTrue, reason: 'kept');
        expect((await MediaStore.instance.row(m.id))!.state, mediaLocal);
      }
      expect((await MediaStore.instance.row(note.id))!.state, mediaUploaded);
      expect(await MediaStore.instance.pendingCount(), 0);
      expect(channelCalls, isEmpty); // nothing is ever written to the gallery by itself
    });

    test('local media never downloads', () async {
      final ghost = MediaRef(kind: kindPhoto);
      var calls = 0;
      final client = MockClient((r) async {
        calls++;
        return http.Response('x', 200);
      });
      final f = await http.runWithClient(() => MediaStore.instance.local(ghost), () => client);
      expect(f, isNull);
      expect(calls, 0);
    });

    test('purge: POST /api/me/purge with Bearer, returns the counts', () async {
      late http.Request req;
      final client = MockClient((r) async {
        req = r;
        return http.Response(
          jsonEncode({'deleted': {'notes': 3, 'workouts': 2, 'gyms': 0}, 'media_files': 5}),
          200,
        );
      });
      final counts = await http.runWithClient(() => Api.purgeMyData(), () => client);
      expect((req.method, req.url.path), ('POST', '/api/me/purge'));
      expect(req.headers['Authorization'], 'Bearer tok');
      expect(counts, {'notes': 3, 'workouts': 2, 'gyms': 0, 'media_files': 5});
      expect(purgeSummary(counts), 'Deleted: 3 notes, 2 workouts, 5 media files.');
      expect(purgeSummary({'notes': 0}), 'Nothing was stored on the server for you.');
    });

    test('purge: 404 (old server) and offline are explained', () async {
      final client = MockClient((r) async => http.Response('{"detail":"Not Found"}', 404));
      await expectLater(
        http.runWithClient(() => Api.purgeMyData(), () => client),
        throwsA(isA<ApiError>().having((e) => e.status, 'status', 404)),
      );
      expect(purgeError(ApiError(404, 'x')), contains('cannot delete data remotely'));
      expect(purgeError(const SocketException('no route')), contains('Cannot reach the server'));
    });
  });

  group('Privacy page', () {
    setUp(() {
      SharedPreferences.setMockInitialValues({});
      SyncPermissions.store = MemoryPermissionStore();
      Scope.uid = 'p1';
    });
    tearDown(() => SyncPermissions.store = const PrefsPermissionStore());

    void tall(WidgetTester t) {
      t.view.physicalSize = const Size(1080, 9000);
      t.view.devicePixelRatio = 2.5;
      addTearDown(t.view.reset);
    }

    testWidgets('one switch per category, all off; list of what can leave', (tester) async {
      tall(tester);
      await tester.pumpWidget(const MaterialApp(home: PrivacyScreen()));
      await tester.pumpAndSettle();
      for (final c in syncCategories) {
        final sw = tester.widget<SwitchListTile>(find.byKey(ValueKey('perm-$c')));
        expect(sw.value, isFalse, reason: c);
      }
      expect(find.text('What can leave this phone'), findsOneWidget);
      for (final t in ['Feedback', 'Barcode lookups', 'Update checks', 'Shared products']) {
        expect(find.descendant(of: find.byKey(const ValueKey('leave-list')), matching: find.text(t)),
            findsOneWidget);
      }
      expect(find.text('Delete my synced data from the server'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('perm-notes')));
      await tester.pumpAndSettle();
      expect(tester.widget<SwitchListTile>(find.byKey(const ValueKey('perm-notes'))).value, isTrue);
      expect((await SyncPermissions.load()).allows(syncNotes), isTrue);
    });

    testWidgets('delete: confirm, call purge, show counts', (tester) async {
      tall(tester);
      var calls = 0;
      await tester.pumpWidget(
        MaterialApp(
          home: PrivacyScreen(
            purge: () async {
              calls++;
              return {'notes': 4, 'workouts': 1};
            },
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('purge-button')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('purge-cancel')));
      await tester.pumpAndSettle();
      expect(calls, 0); // cancel does nothing
      await tester.tap(find.byKey(const ValueKey('purge-button')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('purge-confirm')));
      await tester.pumpAndSettle();
      expect(calls, 1);
      expect(find.text('Deleted: 4 notes, 1 workouts.'), findsWidgets);
    });

    testWidgets('delete: 404 and offline show a clear message', (tester) async {
      tall(tester);
      for (final (err, text) in [
        (ApiError(404, 'Not Found') as Object, 'cannot delete data remotely'),
        (const SocketException('down') as Object, 'Cannot reach the server'),
      ]) {
        await tester.pumpWidget(MaterialApp(home: PrivacyScreen(purge: () async => throw err)));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('purge-button')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('purge-confirm')));
        await tester.pumpAndSettle();
        expect(find.textContaining(text), findsWidgets);
        await tester.pumpWidget(const SizedBox());
      }
    });
  });

  group('Save to gallery', () {
    late Directory dir;
    final calls = <MethodCall>[];

    setUp(() {
      dir = Directory.systemTemp.createTempSync('gb73g_');
      MediaStore.dirOverride = dir.path;
      calls.clear();
    });
    tearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(GallerySaver.channel, null);
    });

    MediaRef photo() {
      final m = MediaRef(kind: kindPhoto);
      File('${dir.path}/${m.fileName}').writeAsBytesSync(_png);
      return m;
    }

    void mockChannel(Future<Object?> Function(MethodCall) h) {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
        GallerySaver.channel,
        (c) async {
          calls.add(c);
          return h(c);
        },
      );
    }

    testWidgets('only a tap on the photo page saves, and only that photo', (tester) async {
      mockChannel((_) async => 'Pictures/GymBuddy/x.jpg');
      final m = photo();
      await tester.pumpWidget(MaterialApp(home: PhotoPage(media: m)));
      await tester.pump();
      expect(calls, isEmpty); // opening the photo never touches the gallery
      await tester.tap(find.byKey(const ValueKey('save-to-gallery')));
      await tester.pump();
      await tester.pump();
      expect(calls, hasLength(1));
      expect(calls.single.method, 'saveImage');
      expect(((calls.single.arguments as Map)['path'] as String).endsWith(m.fileName), isTrue);
      expect(find.textContaining('Saved a copy to your gallery'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('a failure is explained', (tester) async {
      mockChannel((_) async => throw PlatformException(code: 'unsupported', message: 'needs Android 10'));
      final m = photo();
      await tester.pumpWidget(MaterialApp(home: PhotoPage(media: m)));
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('save-to-gallery')));
      await tester.pump();
      await tester.pump();
      expect(find.textContaining('Could not save to the gallery: needs Android 10'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    });

    test('a missing file or a non-photo is refused without calling the platform', () async {
      mockChannel((_) async => 'ok');
      final gone = await GallerySaver.savePhoto(MediaRef(kind: kindPhoto));
      expect(gone.ok, isFalse);
      final voice = await GallerySaver.savePhoto(MediaRef(kind: kindVoice));
      expect(voice.ok, isFalse);
      expect(calls, isEmpty);
    });
  });
}
