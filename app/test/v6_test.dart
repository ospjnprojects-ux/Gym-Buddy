import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gymbuddy/checkin_card.dart';
import 'package:gymbuddy/db.dart';
import 'package:gymbuddy/diet_screen.dart';
import 'package:gymbuddy/feedback_model.dart';
import 'package:gymbuddy/food_model.dart';
import 'package:gymbuddy/media_store.dart';
import 'package:gymbuddy/off_api.dart';
import 'package:gymbuddy/workout_db.dart' show Suggestions;
import 'package:gymbuddy/workout_model.dart';
import 'package:gymbuddy/workout_sheet.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

const _id1 = '11111111-1111-4111-8111-111111111111';
const _id2 = '22222222-2222-4222-8222-222222222222';

String _tmp(String name) =>
    '${Directory.systemTemp.createTempSync('gb6_').path}${Platform.pathSeparator}$name.db';

Map<String, dynamic> _photoJson([String id = _id1]) => {
  'id': id,
  'kind': 'photo',
  'mime': 'image/jpeg',
  'bytes': 1234,
  'duration_s': null,
  'created_at': '2026-10-06T07:00:00Z',
};

Workout _done(String date, {double? kg, List<MediaRef>? photos, String? at}) => Workout(
  id: 'w-$date',
  date: date,
  day: 'Monday',
  startAt: '${date}T06:00:00Z',
  endAt: '${date}T07:00:00Z',
  updatedAt: '${date}T07:00:00Z',
  checkin: Checkin(bodyWeightKg: kg, photos: photos, at: at ?? '${date}T07:05:00Z'),
);

void main() {
  group('MediaRef / check-in JSON', () {
    test('MediaRef round trip keeps unknown keys; junk is dropped', () {
      final m = MediaRef.tryJson({..._photoJson(), 'future': 1})!;
      expect(m.toJson(), {..._photoJson(), 'future': 1});
      expect(m.fileName, '$_id1.jpg');
      expect(MediaRef.tryJson({'id': '../etc', 'kind': 'photo'}), isNull);
      expect(MediaRef.tryJson({'id': _id1, 'kind': 'gif'}), isNull);
      expect(MediaRef.tryJson('x'), isNull);
      // kind defaults from the list it is in
      expect(mediaList([
        {'id': _id2},
        42,
      ], kindVoice).single.kind, kindVoice);
    });

    test('Checkin round trip, lenient parse, empty detection', () {
      final j = {
        'body_weight_kg': 72.4,
        'note': 'Felt strong',
        'photos': [_photoJson()],
        'voice': [
          {'id': _id2, 'kind': 'voice', 'mime': 'audio/mp4', 'bytes': 10, 'duration_s': 4, 'created_at': 'x'},
        ],
        'videos': [],
        'at': '2026-10-06T07:05:00Z',
        'mood': 'great',
      };
      final c = Checkin.tryJson(j)!;
      expect(c.toJson(), j);
      expect(c.isEmpty, isFalse);
      expect(Checkin.tryJson(null), isNull);
      final bad = Checkin.tryJson({'body_weight_kg': -3, 'note': 5, 'photos': 'no'})!;
      expect((bad.bodyWeightKg, bad.note, bad.photos.length), (null, '', 0));
      expect(bad.isEmpty, isTrue);
      final r = c.remove(_id2)!;
      expect((r.index, c.voice.length), (0, 0));
      expect(stepBodyWeight(72.4, 0.1), 72.5);
      expect(stepBodyWeight(20.0, -0.1), 20.0);
    });

    test('workout carries checkin through JSON and the DB row; absent stays absent', () {
      final w = _done('2026-10-05', kg: 80, photos: [MediaRef.tryJson(_photoJson())!]);
      final back = Workout.fromJson(jsonDecode(jsonEncode(w.toJson())) as Map<String, dynamic>);
      expect(back.checkin!.bodyWeightKg, 80);
      expect(back.checkin!.photos.single.id, _id1);
      final row = Workout.fromRow({...w.toRow(), 'user_id': 'u'});
      expect(row.checkin!.photos.single.bytes, 1234);
      final none = Workout.plan(name: 'x');
      expect(none.toJson().containsKey('checkin'), isFalse);
      expect(none.toRow()['checkin'], isNull);
      // A 0.5 app kept the server's check-in among the unknown keys.
      final old = Workout.fromRow({
        ...none.toRow(),
        'extra': jsonEncode({
          'checkin': {'body_weight_kg': 70.0},
        }),
      });
      expect(old.checkin!.bodyWeightKg, 70.0);
      expect(old.extra.containsKey('checkin'), isFalse);
    });

    test('weight series and photo timeline', () {
      final s = [
        _done('2026-10-03', kg: 81),
        _done('2026-10-01', kg: 82, photos: [MediaRef.tryJson(_photoJson())!]),
        _done('2026-10-05', photos: [MediaRef.tryJson(_photoJson(_id2))!]),
      ];
      expect(weightSeries(s).map((p) => p.kg), [82, 81]);
      expect(photoTimeline(s).map((p) => p.photo.id), [_id2, _id1]); // newest first
    });
  });

  group('timed exercises', () {
    test('JSON: summary fields, no set_list, round trip', () {
      final e = Exercise.fromJson({
        'name': 'Plank',
        'type': 'timed',
        'timed': {
          'sets': [
            {'target_s': 60, 'actual_s': null},
            {'target_s': 60, 'actual_s': 30},
          ],
        },
      });
      final j = e.toJson();
      // 0.8.1: timed exercises are yoga blocks and are rewritten as yoga.
      expect((j['type'], j['sets'], j['reps'], j['weight_kg']), ('yoga', 2, 0, null));
      expect(j.containsKey('set_list'), isFalse);
      expect(j.containsKey('timed'), isFalse);
      final y = j['yoga'] as Map<String, dynamic>;
      expect((y['sets'], y['transition_s'], (y['poses'] as List).length), (2, 5, 1));
      expect(y['results'], [
        [null],
        [30],
      ]);
      final back = Exercise.fromJson(jsonDecode(jsonEncode(j)) as Map<String, dynamic>);
      expect(back.isYoga, isTrue);
      expect(back.yoga.results, [
        [null],
        [30],
      ]);
      expect(back.volume, 0);
      expect(back.setsText, '2 sets - 1 pose');
      expect(Timed.fromJson({'sets': 'junk'}).sets.single.targetS, 60);
    });

    test('details, resize, steps', () {
      final t = Timed([TimedSet(targetS: 30)])..resize(3);
      expect(t.details, '3 x 0:30');
      t.sets[1].targetS = 45;
      expect(t.details, '0:30 / 0:45 / 0:30');
      expect(stepTarget(5, -5), 5);
      expect(stepTarget(60, 5), 65);
    });

    test('countdown clock: pause/resume/stop math', () {
      final t0 = DateTime(2026, 10, 6, 7);
      final c = CountdownClock(60)..start(t0);
      expect(c.remainingS(t0), 60);
      c.pause(t0.add(const Duration(seconds: 20)));
      // paused time does not count
      expect(c.remainingS(t0.add(const Duration(minutes: 5))), 40);
      c.resume(t0.add(const Duration(minutes: 5)));
      final stopAt = t0.add(const Duration(minutes: 5, seconds: 10));
      expect(c.remainingS(stopAt), 30);
      expect(c.stop(stopAt), 30); // actual held, less than the target
      expect(c.running, isFalse);
      final d = CountdownClock(30)..start(t0);
      expect(d.finished(t0.add(const Duration(seconds: 31))), isTrue);
      expect(d.stop(t0.add(const Duration(seconds: 31))), 30); // capped at target
      expect(CountdownClock(10).remainingS(t0), 10); // not started
      final r = CountdownClock(10)..start(t0);
      expect(r.remainingS(t0.add(const Duration(milliseconds: 9100))), 1); // rounds up
    });

    test('recording all sets ticks the exercise; fresh() resets', () {
      final e = Exercise(
        name: 'Wall sit',
        type: typeYoga,
        yoga: YogaBlock(poses: [YogaPose(names: {'en': 'Wall sit'}, holdS: 30)], sets: 2),
      );
      e.recordYogaHold(0, 0, 30);
      expect((e.yoga.results![0][0], e.done, e.yoga.nextSet), (30, false, 1));
      e.recordYogaHold(1, 0, 12);
      expect((e.done, e.yoga.allDone), (true, true));
      final f = e.fresh();
      expect((f.done, f.yoga.nextSet, f.yoga.results), (false, 0, null));
      expect(e.yoga.allDone, isTrue); // original untouched
    });

    testWidgets('a legacy timed item opens the yoga pose editor (quick holds, same id)', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(1080, 2600);
      tester.view.devicePixelRatio = 2.5;
      addTearDown(tester.view.reset);
      Exercise? saved;
      final legacy = Exercise.fromJson({
        'id': _id1,
        'name': 'Dead hang',
        'type': 'timed',
        'timed': {
          'sets': [
            {'target_s': 60},
          ],
        },
      });
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (c) => Scaffold(
              body: TextButton(
                onPressed: () async => saved = await showExerciseSheet(
                  c,
                  initial: legacy,
                  suggestions: Suggestions.empty,
                ),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('yoga-hold-0')), findsOneWidget);
      expect(find.text('Timed'), findsNothing);
      // 0.8.1: the pose's hold pill opens the hold sheet (5 s steps).
      await tester.tap(find.byKey(const ValueKey('yoga-pose-tap-0')));
      await tester.pumpAndSettle();
      await tester.tap(find.byIcon(Icons.add).last); // +5 s
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('hold-done')));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.byKey(const ValueKey('yoga-save')));
      await tester.tap(find.byKey(const ValueKey('yoga-save')));
      await tester.pumpAndSettle();
      expect(saved!.isYoga, isTrue);
      expect(saved!.id, _id1);
      expect(saved!.name, 'Dead hang');
      expect(saved!.yoga.poses.single.holdS, 65);
      expect(saved!.toJson()['type'], 'yoga');
    });
  });

  group('diet', () {
    final offJson = {
      'code': '3274080005003',
      'status': 'success',
      'product': {
        'product_name': 'Muesli',
        'brands': 'Crunchy Co, Other',
        'serving_quantity': 40,
        'serving_size': '40 g',
        'quantity': '500 g',
        'nutriments': {
          'energy-kcal_100g': 380,
          'proteins_100g': 10,
          'carbohydrates_100g': '62.5',
          'fat_100g': 8,
        },
      },
    };

    test('Open Food Facts parsing: found / not found / missing nutrients / kJ', () {
      final r = parseOffResponse('3274080005003', offJson);
      expect(r.status, OffStatus.found);
      expect((r.product!.title, r.product!.servingG, r.product!.carbs100), (
        'Muesli - Crunchy Co',
        40,
        62.5,
      ));
      expect(
        parseOffResponse('1', {
          'status': 'failure',
          'result': {'id': 'product_not_found'},
        }).status,
        OffStatus.notFound,
      );
      expect(parseOffResponse('1', 'garbage').status, OffStatus.notFound);
      final noN = parseOffResponse('2', {
        'status': 'success',
        'product': {'product_name': 'Mystery', 'nutriments': {}},
      });
      expect((noN.status, noN.product!.name), (OffStatus.noNutrition, 'Mystery'));
      final kj = parseOffResponse('3', {
        'status': 'success',
        'product': {
          'nutriments': {'energy_100g': 1000},
        },
      });
      expect(kj.product!.kcal100, closeTo(239, 0.1));
      // cache JSON round trip
      final p = OffProduct.fromCache(jsonDecode(jsonEncode(r.product!.toJson())));
      expect((p.kcal100, p.servingSize), (380, '40 g'));
    });

    test('calorie math from per-100 g and grams', () {
      final p = parseOffResponse('3274080005003', offJson).product!;
      final x = portionFor(p, 40);
      expect((x.kcal, x.protein, x.carbs, x.fat), (152, 4.0, 25.0, 3.2));
      final e = entryFromProduct(p, 150, at: DateTime(2026, 10, 6, 8, 30));
      expect((e.calories, e.quantity, e.meal, e.source, e.barcode), (
        570,
        '150 g',
        'breakfast',
        sourceOff,
        '3274080005003',
      ));
      expect((e.date, e.time), ('2026-10-06', '08:30'));
    });

    test('User-Agent: contact email only when the user entered one', () {
      expect(OffApi.userAgentFor('0.6.0', null), 'GymBuddy/0.6.0 (Android; personal use)');
      expect(OffApi.userAgentFor('0.6.0', '  '), 'GymBuddy/0.6.0 (Android; personal use)');
      expect(
        OffApi.userAgentFor('0.6.0', 'me@example.org'),
        'GymBuddy/0.6.0 (Android; personal use; me@example.org)',
      );
      expect(OffApi.validBarcode('3274080005003'), isTrue);
      expect(OffApi.validBarcode('abc'), isFalse);
      expect(OffApi.productUri('123456').toString(), contains('/api/v3/product/123456.json'));
    });

    test('meal from time, grouping by meal, day totals, eat again', () {
      expect(mealForTime(DateTime(2026, 1, 1, 7)), 'breakfast');
      expect(mealForTime(DateTime(2026, 1, 1, 13)), 'lunch');
      expect(mealForTime(DateTime(2026, 1, 1, 16)), 'snack');
      expect(mealForTime(DateTime(2026, 1, 1, 20)), 'dinner');
      expect(mealForTime(DateTime(2026, 1, 1, 2)), 'snack');
      FoodEntry f(String meal, String time, double kcal, [double? p]) =>
          FoodEntry(date: '2026-10-06', time: time, meal: meal, name: meal, calories: kcal, proteinG: p);
      final l = [
        f('dinner', '20:00', 600, 30),
        f('breakfast', '09:00', 300),
        f('breakfast', '07:30', 200, 10),
        f('lunch', '13:00', 500)..deleted = true,
      ];
      final g = groupByMeal(l);
      expect(g.keys, ['breakfast', 'dinner']);
      expect(g['breakfast']!.map((e) => e.time), ['07:30', '09:00']);
      final t = dayTotals(l);
      expect((t.kcal, t.protein, t.carbs, t.count), (1100, 40, null, 3));
      final again = l.first.copyTo(DateTime(2026, 10, 7, 12, 5));
      expect((again.date, again.time, again.meal, again.dirty), ('2026-10-07', '12:05', 'lunch', true));
      expect(again.id, isNot(l.first.id));
      expect(dayLabel(DateTime(2026, 10, 6), DateTime(2026, 10, 6, 22)), 'Today');
      expect(dayLabel(DateTime(2026, 10, 5), DateTime(2026, 10, 6)), 'Yesterday');
      expect(dayLabel(DateTime(2026, 10, 1), DateTime(2026, 10, 6)), 'Thu 1 Oct');
    });

    test('FoodEntry JSON round trip keeps unknown keys, lenient', () {
      final j = {
        'id': 'f1',
        'date': '2026-10-06',
        'time': '08:00',
        'meal': 'breakfast',
        'name': 'Oats',
        'quantity': '1 bowl',
        'calories': 320.0,
        'protein_g': 12.0,
        'carbs_g': null,
        'fat_g': null,
        'barcode': null,
        'source': 'manual',
        'updated_at': '2026-10-06T08:00:00Z',
        'deleted': false,
        'future': [1],
      };
      expect(FoodEntry.fromJson(j).toJson(), j);
      final row = FoodEntry.fromJson(j).toRow();
      expect(FoodEntry.fromRow({...row, 'user_id': 'u'}).toJson(), j);
      final bad = FoodEntry.fromJson({'id': 'x', 'meal': 'brunch', 'calories': -5});
      expect((bad.meal, bad.calories), ('other', 0));
    });
  });

  group('feedback + upload queue', () {
    test('feedback model round trip; unknown kind/status normalised', () {
      final f = FeedbackItem(
        id: 'fb1',
        kind: 'bug',
        message: 'Crash on save',
        voice: [MediaRef(id: _id2, kind: kindVoice, bytes: 5, durationS: 3, createdAt: 'x')],
        appVersion: '0.6.0',
        screen: 'More',
        createdAt: '2026-10-06T07:00:00Z',
        updatedAt: '2026-10-06T07:00:00Z',
      );
      final back = FeedbackItem.fromJson(jsonDecode(jsonEncode(f.toJson())));
      expect(back.toJson(), f.toJson());
      expect(back.voice.single.durationS, 3);
      final row = FeedbackItem.fromRow({...f.toRow(), 'user_id': 'u'});
      expect(row.toJson(), f.toJson());
      final odd = FeedbackItem.fromJson({'id': 'x', 'kind': 'rant', 'status': 'closed'});
      expect((odd.kind, odd.status), ('other', 'new'));
    });

    test('upload plan order and outcome classification', () {
      MediaRow r(String id, String kind, int attempts, String at, [String state = mediaPending]) =>
          MediaRow(
            MediaRef(id: id, kind: kind, createdAt: at),
            attempts: attempts,
            state: state,
          );
      final plan = planUploads([
        r('aaaaaaaa-1', kindVideo, 0, '2026-10-01'),
        r('aaaaaaaa-2', kindPhoto, 2, '2026-09-01'),
        r('aaaaaaaa-3', kindVoice, 0, '2026-10-02'),
        r('aaaaaaaa-4', kindPhoto, 0, '2026-10-03', mediaUploaded),
        r('aaaaaaaa-5', kindPhoto, 0, '2026-10-01', mediaDelete),
        r('aaaaaaaa-6', kindPhoto, 0, '2026-10-01'),
      ]);
      expect(plan.map((x) => x.ref.id), ['aaaaaaaa-6', 'aaaaaaaa-3', 'aaaaaaaa-1', 'aaaaaaaa-2']);
      expect(classifyUpload(200), UploadOutcome.done);
      expect(classifyUpload(413), UploadOutcome.tooLarge);
      expect(classifyUpload(507), UploadOutcome.quota);
      expect(classifyUpload(401), UploadOutcome.stop);
      expect(classifyUpload(426), UploadOutcome.stop);
      expect(classifyUpload(500), UploadOutcome.retry);
      expect(classifyUpload(-1), UploadOutcome.retry);
    });
  });

  group('v6 database', () {
    setUpAll(() {
      sqfliteFfiInit();
      databaseFactory = databaseFactoryFfi;
    });

    test('v5 -> v6 adds the check-in column and new tables, keeps rows', () async {
      final file = _tmp('v5to6');
      const owner = "user_id TEXT NOT NULL DEFAULT '', id TEXT NOT NULL";
      const tail = '''updated_at TEXT NOT NULL, deleted INTEGER NOT NULL DEFAULT 0,
        dirty INTEGER NOT NULL DEFAULT 1, PRIMARY KEY(user_id, id)''';
      final v5 = await openDatabase(
        file,
        version: 5,
        onCreate: (db, _) async {
          await db.execute("CREATE TABLE notes($owner, title TEXT NOT NULL DEFAULT '', body TEXT NOT NULL DEFAULT '', $tail)");
          await db.execute(
            "CREATE TABLE workouts($owner, name TEXT NOT NULL DEFAULT '', routine_id TEXT, "
            "date TEXT NOT NULL, day TEXT NOT NULL, status TEXT NOT NULL DEFAULT '', "
            'start_at TEXT, end_at TEXT, start_lat REAL, start_lon REAL, end_lat REAL, '
            "end_lon REAL, exercises TEXT NOT NULL DEFAULT '[]', estimated_min INTEGER, "
            'gym_id TEXT, gym_name TEXT, gym_lat REAL, gym_lon REAL, '
            'at_gym INTEGER NOT NULL DEFAULT 0, manual INTEGER NOT NULL DEFAULT 0, '
            "extra TEXT NOT NULL DEFAULT '{}', $tail)",
          );
          await db.execute("CREATE TABLE routines($owner, name TEXT NOT NULL DEFAULT '', exercises TEXT NOT NULL DEFAULT '[]', $tail)");
          await db.execute(
            "CREATE TABLE gyms($owner, name TEXT NOT NULL DEFAULT '', lat REAL NOT NULL DEFAULT 0, "
            'lon REAL NOT NULL DEFAULT 0, radius_m REAL NOT NULL DEFAULT 150, $tail)',
          );
        },
      );
      await v5.insert('workouts', {
        'user_id': 'u1',
        'id': 'w1',
        'name': 'Legs',
        'date': '2026-10-05',
        'day': 'Monday',
        'status': 'done',
        'start_at': '2026-10-05T06:00:00Z',
        'end_at': '2026-10-05T07:00:00Z',
        'updated_at': '2026-10-05T07:00:00Z',
        'extra': jsonEncode({
          'checkin': {'body_weight_kg': 79.5},
        }),
      });
      await v5.close();

      final db = await openGymDb(file);
      expect(await db.getVersion(), dbVersion);
      final r = (await db.query('workouts')).single;
      expect((r['name'], r['checkin']), ('Legs', null));
      final w = Workout.fromRow(r);
      expect(w.checkin!.bodyWeightKg, 79.5); // from the 0.5 extra column
      await db.insert('workouts', {...w.toRow(), 'user_id': 'u1'}, conflictAlgorithm: ConflictAlgorithm.replace);
      expect(jsonDecode((await db.query('workouts')).single['checkin'] as String)['body_weight_kg'], 79.5);
      for (final t in ['feedback', 'food', 'media', 'food_products']) {
        expect(await db.query(t), isEmpty, reason: t);
      }
      await db.close();
      await File(file).delete();
    });

    test('v1 -> v6 jump still works', () async {
      final file = _tmp('v1to6');
      final v1 = await openDatabase(
        file,
        version: 1,
        onCreate: (db, _) => db.execute(
          '''CREATE TABLE notes(id TEXT PRIMARY KEY, title TEXT NOT NULL DEFAULT '',
          body TEXT NOT NULL DEFAULT '', updated_at TEXT NOT NULL,
          deleted INTEGER NOT NULL DEFAULT 0, dirty INTEGER NOT NULL DEFAULT 1)''',
        ),
      );
      await v1.insert('notes', {'id': 'n1', 'title': 'Hi', 'updated_at': '2026-01-01T00:00:00Z'});
      await v1.close();
      final db = await openGymDb(file);
      expect(await db.getVersion(), dbVersion);
      expect((await db.query('notes')).single['title'], 'Hi');
      final cols = (await db.rawQuery('PRAGMA table_info(workouts)')).map((c) => c['name']);
      expect(cols, contains('checkin'));
      expect(await db.query('food'), isEmpty);
      await db.close();
      await File(file).delete();
    });

    test('feedback status is server-owned; food + media scoped per user', () async {
      SharedPreferences.setMockInitialValues({});
      await databaseFactory.deleteDatabase('${await getDatabasesPath()}/gymbuddy.db');
      Scope.uid = 'alice';
      final f = FeedbackItem(kind: 'idea', message: 'Dark mode');
      await FeedbackDb.instance.save(f);
      expect((await FeedbackDb.instance.dirty()).single.message, 'Dark mode');
      // Server says "seen" with an OLDER timestamp: the text stays, status follows the server.
      final remote = FeedbackItem.fromJson({
        ...f.toJson(),
        'message': 'stale',
        'status': 'seen',
        'updated_at': '2000-01-01T00:00:00Z',
      });
      await FeedbackDb.instance.applyRemote([remote]);
      final local = (await FeedbackDb.instance.all()).single;
      expect((local.message, local.status), ('Dark mode', 'seen'));

      await FoodDb.instance.save(FoodEntry(date: '2026-10-06', time: '08:00', name: 'Eggs', calories: 150));
      await FoodDb.instance.save(FoodEntry(date: '2026-10-06', time: '13:00', name: 'Eggs', calories: 150));
      expect(await FoodDb.instance.onDate('2026-10-06'), hasLength(2));
      expect((await FoodDb.instance.frequent()).single.name, 'Eggs');
      final p = parseOffResponse('12345678', {
        'status': 'success',
        'product': {
          'product_name': 'Bar',
          'nutriments': {'energy-kcal_100g': 400},
        },
      }).product!;
      await FoodDb.instance.cacheProduct(p);
      expect((await FoodDb.instance.cachedProduct('12345678'))!.kcal100, 400);

      final dir = Directory.systemTemp.createTempSync('gb6media_');
      MediaStore.dirOverride = dir.path;
      final src = File('${dir.path}/rec.m4a')..writeAsBytesSync(List.filled(10, 1));
      final ref = await MediaStore.instance.adopt(src.path, kindVoice, durationS: 2, forFeedback: true);
      expect(File('${dir.path}/${ref.fileName}').existsSync(), isTrue);
      expect(src.existsSync(), isFalse);
      expect(await MediaStore.instance.pendingCount(), 1);
      await MediaStore.instance.markDeleted(ref);
      expect((await MediaStore.instance.row(ref.id))!.state, mediaDelete);
      await MediaStore.instance.restore(ref);
      expect(await MediaStore.instance.pendingCount(), 1);

      Scope.uid = 'bob';
      expect(await FeedbackDb.instance.all(), isEmpty);
      expect(await FoodDb.instance.onDate('2026-10-06'), isEmpty);
      expect(await MediaStore.instance.pendingCount(), 0);
      Scope.uid = 'alice';
      await MediaStore.instance.discard(ref);
      expect(await MediaStore.instance.pendingCount(), 0);
      expect(File('${dir.path}/${ref.fileName}').existsSync(), isFalse);
      // Offline lookup of a cached product never touches the network.
      final hit = await OffApi.lookup('12345678');
      expect((hit.status, hit.product!.name), (OffStatus.found, 'Bar'));
    });
  });
}
