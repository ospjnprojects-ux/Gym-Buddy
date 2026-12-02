// 0.7.0 data layer: description/colour/icon, yoga, day marks, DB v8
// migrations, sync keys, repository helpers, unique session colours.
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:gymbuddy/api.dart';
import 'package:gymbuddy/auth.dart';
import 'package:gymbuddy/day_marks.dart';
import 'package:gymbuddy/db.dart';
import 'package:gymbuddy/sync_permissions.dart';
import 'package:gymbuddy/timeline/color_engine.dart';
import 'package:gymbuddy/timeline/timeline_repository.dart';
import 'package:gymbuddy/workout_db.dart';
import 'package:gymbuddy/workout_model.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

String _tmp(String name) =>
    '${Directory.systemTemp.createTempSync('gb7_').path}${Platform.pathSeparator}$name.db';

Map<String, dynamic> _j(Object o) => jsonDecode(jsonEncode(o)) as Map<String, dynamic>;

void main() {
  group('yoga exercise model (0.8.1 blocks; 0.7.0 shapes migrate on read)', () {
    test('legacy "timed" JSON is read as a yoga block and rewritten as yoga', () {
      final old = {
        'id': 'e1',
        'name': 'Plank',
        'category': 'bodyweight',
        'equipment': '',
        'type': 'timed',
        'done': false,
        'weight_kg': null,
        'reps': 0,
        'sets': 2,
        'timed': {
          'sets': [
            {'target_s': 60, 'actual_s': 45},
            {'target_s': 90, 'actual_s': null},
          ],
        },
      };
      final e = Exercise.fromJson(old);
      expect(e.type, typeYoga);
      expect(e.isYoga, isTrue);
      expect((e.yoga.sets, e.yoga.poses.single.holdS, e.yoga.poses.single.names['en']), (2, 60, 'Plank'));
      expect(e.yoga.results, [
        [45],
        [null],
      ]);
      expect(e.holdSeconds, [45]);
      final j = e.toJson();
      expect(j['type'], 'yoga');
      expect(j.containsKey('timed'), isFalse);
      expect((j['yoga'] as Map).containsKey('kind'), isFalse);
      expect((j['sets'], j['reps'], j['weight_kg'], j['category']), (2, 0, null, 'bodyweight'));
      // Second generation reads the new format back identically.
      final back = Exercise.fromJson(_j(j));
      expect(back.toJson(), j);
    });

    test('a legacy timed row with only "timed" data', () {
      final e = Exercise.fromJson({
        'id': 'x',
        'name': 'Dead hang',
        'type': 'timed',
        'timed': {
          'sets': [
            {'target_s': 30},
          ],
        },
      });
      expect(e.isYoga, isTrue);
      expect((e.yoga.poses.single.holdS, e.yoga.sets, e.yoga.results), (30, 1, null));
    });

    test('0.7.0 pose with sets / sides migrates (hold = first target, sets = len)', () {
      final e = Exercise.fromJson({
        'id': 'p',
        'name': 'Vrksasana',
        'type': 'yoga',
        'description': 'Tree',
        'yoga': {
          'kind': 'pose',
          'sets': [
            {'target_s': 30, 'actual_s': 28},
            {'target_s': 45, 'actual_s': null},
            {'target_s': 45, 'actual_s': 40},
          ],
          'sides': 'left_right',
        },
      });
      expect(e.yoga.poses.single.names['en'], 'Vrksasana');
      expect((e.yoga.poses.single.holdS, e.yoga.sets, e.yoga.transitionS), (30, 3, 5));
      expect(e.yoga.results, [
        [28],
        [null],
        [40],
      ]);
      final j = _j(e.toJson());
      expect(j['description'], 'Tree');
      final b = Exercise.fromJson(j);
      expect(b.yoga, e.yoga);
      expect(b.volume, 0);
    });

    test('0.7.0 flow migrates (sets = rounds, names.en, results from actual_s)', () {
      final e = Exercise.fromJson({
        'id': 'f',
        'name': 'Surya Namaskar A',
        'type': 'yoga',
        'yoga': {
          'kind': 'flow',
          'rounds': 3,
          'rounds_done': 2,
          'poses': [
            {'name': 'Tadasana', 'target_s': 5, 'actual_s': 5},
            {'name': 'Uttanasana', 'target_s': 8, 'actual_s': null},
            'junk',
          ],
        },
      });
      expect(e.yoga.sets, 3);
      expect(e.yoga.poses.map((p) => (p.names['en'], p.holdS)), [('Tadasana', 5), ('Uttanasana', 8)]);
      // The latest actuals are applied to the finished rounds (2 of 3).
      expect(e.yoga.results, [
        [5, null],
        [5, null],
        [null, null],
      ]);
      expect(e.yoga.poses.every((p) => p.key == null), isTrue);
      final j = _j(e.toJson());
      expect(j['sets'], 3);
      expect(Exercise.fromJson(j).toJson(), j);
      // No actuals at all: no results.
      final none = Exercise.fromJson({
        'name': 'F',
        'type': 'yoga',
        'yoga': {'kind': 'flow', 'rounds': 500, 'poses': [1, 'x', {'name': 'A'}]},
      });
      expect((none.yoga.sets, none.yoga.poses.length, none.yoga.results), (maxYogaSets, 1, null));
    });

    test('a yoga item without data becomes one pose of the item name', () {
      final e = Exercise.fromJson({'name': 'Savasana', 'type': 'yoga'});
      expect((e.yoga.poses.single.names['en'], e.yoga.poses.single.holdS, e.yoga.sets), ('Savasana', 60, 1));
    });

    test('block round trips; fresh() clears holds; copy() is deep; unknown keys survive', () {
      final f = Exercise(
        name: 'Flow',
        type: typeYoga,
        yoga: YogaBlock(
          poses: [YogaPose(names: {'en': 'A'}, holdS: 10)],
          sets: 3,
          results: [
            [9],
            [10],
            [null],
          ],
        ),
        done: true,
        extra: {'future': 1},
      );
      final fr = f.fresh();
      expect((fr.done, fr.yoga.results, fr.yoga.sets), (false, null, 3));
      expect(f.yoga.results![0][0], 9);
      expect(fr.id, isNot(f.id));
      expect(fr.toJson()['future'], 1);
      final c = f.copy();
      c.yoga.recordHold(2, 0, 7);
      expect(f.yoga.results![2][0], isNull);
    });

    test('strength JSON gets a description and no yoga key', () {
      final j = Exercise(name: 'Row', description: 'pull').toJson();
      expect((j['description'], j.containsKey('yoga'), j['type']), ('pull', false, 'strength'));
    });
  });

  group('workout / session fields', () {
    test('workout round trip with description, colour, icon; bad values dropped', () {
      final w = Workout.start(DateTime(2026, 10, 6, 7))
        ..description = 'Leg day'
        ..color = '#534AB7'
        ..icon = 'bolt';
      final j = _j(w.toJson());
      expect((j['description'], j['color'], j['icon']), ('Leg day', '#534AB7', 'bolt'));
      expect(Workout.fromJson(j).toJson(), w.toJson());
      expect(Workout.fromRow(w.toRow()).toJson(), w.toJson());
      final bad = Workout.fromJson({..._j(w.toJson()), 'color': 'purple', 'icon': 'Bad Icon!'});
      expect((bad.color, bad.icon), (null, null));
      expect(Workout.fromJson({..._j(w.toJson()), 'color': '#abcdef'}).color, '#ABCDEF');
    });

    test('ad-hoc workouts are neutral gray + default icon; sessions copy everything', () {
      final adhoc = Workout.plan(now: DateTime(2026, 10, 6));
      expect((adhoc.color, adhoc.icon), (neutralColor, defaultIcon));
      final r = Routine(
        name: 'Push',
        description: 'Chest and triceps',
        color: '#D85A30',
        icon: 'spa',
        estimatedMin: 50,
        exercises: [Exercise(name: 'Bench', done: true)],
      );
      final w = Workout.plan(name: r.name, routine: r, now: DateTime(2026, 10, 6));
      expect((w.name, w.description, w.color, w.icon, w.estimatedMin), ('Push', 'Chest and triceps', '#D85A30', 'spa', 50));
      expect((w.routineId, w.sessionId), (r.id, r.id));
      expect(w.exercises.single.done, isFalse);
    });

    test('routine JSON/row round trip', () {
      final r = Routine(name: 'Flow', description: 'd', color: '#1D9E75', icon: 'pool', estimatedMin: 30);
      final back = Routine.fromJson(_j(r.toJson()));
      expect(back.toJson(), r.toJson());
      expect(Routine.fromRow(r.toRow()).toJson(), r.toJson());
      expect(Routine.fromJson({'id': 'a', 'updated_at': 'x', 'color': 'nope'}).color, isNull);
    });

    test('DayMark JSON and rows', () {
      final m = DayMark(date: '2026-10-05', kind: markSick, reason: 'Flu', note: 'n');
      final b = DayMark.fromJson(_j(m.toJson()));
      expect((b.date, b.kind, b.reason, b.note, b.dirty), ('2026-10-05', 'sick', 'Flu', 'n', false));
      expect(DayMark.fromJson({..._j(m.toJson()), 'kind': 'weird'}).kind, markOther);
      expect(m.toRow()['id'], '2026-10-05');
      expect(DayMark.fromRow(m.toRow()).dirty, isTrue);
      expect(isIsoDate('2026-10-05'), isTrue);
      expect(isIsoDate('2026-1-5'), isFalse);
    });
  });

  group('database v8', () {
    setUpAll(() {
      sqfliteFfiInit();
      databaseFactory = databaseFactoryFfi;
    });

    Future<Set<String>> cols(Database db, String t) async => {
      for (final c in await db.rawQuery('PRAGMA table_info($t)')) c['name'] as String,
    };

    const v8Cols = {'description', 'color', 'icon'};

    test('v2 -> v8 keeps notes and workouts, adds every new column and day_marks', () async {
      final file = _tmp('v2');
      final v2 = await openDatabase(
        file,
        version: 2,
        onCreate: (db, _) async {
          await db.execute('''CREATE TABLE notes(id TEXT PRIMARY KEY, title TEXT NOT NULL DEFAULT '',
            body TEXT NOT NULL DEFAULT '', updated_at TEXT NOT NULL,
            deleted INTEGER NOT NULL DEFAULT 0, dirty INTEGER NOT NULL DEFAULT 1)''');
          await db.execute('''CREATE TABLE workouts(id TEXT PRIMARY KEY, date TEXT NOT NULL,
            day TEXT NOT NULL, start_at TEXT NOT NULL, end_at TEXT, start_lat REAL, start_lon REAL,
            end_lat REAL, end_lon REAL, exercises TEXT NOT NULL DEFAULT '[]',
            updated_at TEXT NOT NULL, deleted INTEGER NOT NULL DEFAULT 0, dirty INTEGER NOT NULL DEFAULT 1)''');
        },
      );
      await v2.insert('notes', {'id': 'n1', 'title': 'T', 'updated_at': '2026-01-01T00:00:00Z'});
      await v2.insert('workouts', {
        'id': 'w1',
        'date': '2026-01-02',
        'day': 'Friday',
        'start_at': '2026-01-02T10:00:00Z',
        'end_at': '2026-01-02T11:00:00Z',
        'exercises': jsonEncode([
          {'id': 'e', 'name': 'Plank', 'type': 'timed', 'timed': {'sets': [{'target_s': 60}]}},
        ]),
        'updated_at': '2026-01-02T11:00:00Z',
      });
      await v2.close();

      final db = await openGymDb(file);
      expect(await db.getVersion(), dbVersion);
      expect(await cols(db, 'workouts'), containsAll(v8Cols));
      expect(await cols(db, 'routines'), containsAll({...v8Cols, 'estimated_min'}));
      expect(await cols(db, 'day_marks'), containsAll({'date', 'kind', 'reason', 'note', 'user_id', 'id', 'dirty'}));
      expect((await db.query('notes')).single['title'], 'T');
      final w = Workout.fromRow((await db.query('workouts')).single);
      expect((w.status, w.description, w.color, w.icon), ('done', '', null, null));
      expect(w.exercises.single.isYoga, isTrue); // legacy timed row still readable
      await db.insert('day_marks', DayMark(date: '2026-01-03', kind: markRest).toRow());
      expect((await db.query('day_marks')).single['id'], '2026-01-03');
      await db.close();
      await File(file).delete();
    });

    test('v1 -> v8 jump', () async {
      final file = _tmp('v1');
      final v1 = await openDatabase(
        file,
        version: 1,
        onCreate: (db, _) => db.execute('''CREATE TABLE notes(id TEXT PRIMARY KEY, title TEXT NOT NULL DEFAULT '',
          body TEXT NOT NULL DEFAULT '', updated_at TEXT NOT NULL,
          deleted INTEGER NOT NULL DEFAULT 0, dirty INTEGER NOT NULL DEFAULT 1)'''),
      );
      await v1.insert('notes', {'id': 'n', 'updated_at': nowUtc()});
      await v1.close();
      final db = await openGymDb(file);
      expect(await db.getVersion(), dbVersion);
      expect(await cols(db, 'workouts'), containsAll(v8Cols));
      expect(await cols(db, 'routines'), containsAll(v8Cols));
      expect(await db.query('day_marks'), isEmpty);
      await db.close();
      await File(file).delete();
    });

    test('v7 -> v8 keeps rows, defaults the new columns', () async {
      final file = _tmp('v7');
      const tail = '''updated_at TEXT NOT NULL, deleted INTEGER NOT NULL DEFAULT 0,
        dirty INTEGER NOT NULL DEFAULT 1, PRIMARY KEY(user_id, id)''';
      const owner = "user_id TEXT NOT NULL DEFAULT '', id TEXT NOT NULL";
      final v7 = await openDatabase(
        file,
        version: 7,
        onCreate: (db, _) async {
          await db.execute('''CREATE TABLE workouts($owner, name TEXT NOT NULL DEFAULT '', routine_id TEXT,
            date TEXT NOT NULL, day TEXT NOT NULL, status TEXT NOT NULL DEFAULT '', start_at TEXT, end_at TEXT,
            start_lat REAL, start_lon REAL, end_lat REAL, end_lon REAL,
            exercises TEXT NOT NULL DEFAULT '[]', estimated_min INTEGER, gym_id TEXT, gym_name TEXT,
            gym_lat REAL, gym_lon REAL, at_gym INTEGER NOT NULL DEFAULT 0, manual INTEGER NOT NULL DEFAULT 0,
            extra TEXT NOT NULL DEFAULT '{}', checkin TEXT, $tail)''');
          await db.execute('''CREATE TABLE routines($owner, name TEXT NOT NULL DEFAULT '',
            exercises TEXT NOT NULL DEFAULT '[]', $tail)''');
        },
      );
      await v7.insert('routines', {'user_id': 'u1', 'id': 'r1', 'name': 'Push', 'updated_at': '2026-01-01T00:00:00Z'});
      await v7.insert('workouts', {
        'user_id': 'u1',
        'id': 'w1',
        'name': 'Push',
        'routine_id': 'r1',
        'date': '2026-01-02',
        'day': 'Friday',
        'status': 'planned',
        'updated_at': '2026-01-01T00:00:00Z',
        'extra': '{"future":1}',
      });
      await v7.close();
      final db = await openGymDb(file);
      expect(await db.getVersion(), dbVersion);
      final r = Routine.fromRow((await db.query('routines')).single);
      expect((r.name, r.description, r.color, r.icon, r.estimatedMin), ('Push', '', null, null, null));
      final w = Workout.fromRow((await db.query('workouts')).single);
      expect((w.name, w.routineId, w.extra['future']), ('Push', 'r1', 1));
      await db.close();
      // reopening a v8 database changes nothing
      final again = await openGymDb(file);
      expect((await again.query('workouts')), hasLength(1));
      await again.close();
      await File(file).delete();
    });

    test('a fresh install creates v8 directly', () async {
      final file = _tmp('fresh');
      final db = await openGymDb(file);
      expect(await db.getVersion(), dbVersion);
      expect(await cols(db, 'workouts'), containsAll(v8Cols));
      expect(syncedTables, contains('day_marks'));
      await db.close();
      await File(file).delete();
    });
  });

  group('repository (database)', () {
    late Directory dir;

    setUpAll(() async {
      sqfliteFfiInit();
      databaseFactory = databaseFactoryFfi;
      dir = Directory.systemTemp.createTempSync('gb7repo_');
      await databaseFactory.setDatabasesPath(dir.path);
      SharedPreferences.setMockInitialValues({'server_url': 'http://gym.test'});
      Scope.uid = 'u7';
      Session.token = 'tok';
    });

    final repo = TimelineRepository.instance;

    test('day marks: set, replace, clear (tombstone), per-user scoping', () async {
      final m = DayMarkDb.instance;
      await repo.setDayMark('2026-10-01', markSick, reason: 'Flu');
      await repo.setDayMark('2026-10-01', markTravel, reason: 'Trip', note: 'Goa');
      final l = await m.live();
      expect(l, hasLength(1));
      expect((l.single.kind, l.single.reason, l.single.note, l.single.dirty), ('travel', 'Trip', 'Goa', true));
      expect(await repo.clearDayMark('2026-10-01'), isTrue);
      expect(await repo.clearDayMark('2026-10-01'), isFalse);
      expect(await m.live(), isEmpty);
      final all = await (await m.db).query('day_marks');
      expect(all.single['deleted'], 1); // tombstone kept for sync
      expect((await m.dirty()).single.deleted, isTrue);
      // revive after a clear
      await repo.setDayMark('2026-10-01', markRest);
      expect((await m.live()).single.kind, 'rest');
      // another profile sees nothing
      Scope.uid = 'other';
      expect(await m.live(), isEmpty);
      await repo.setDayMark('2026-10-01', markBusy);
      expect((await m.live()).single.kind, 'busy');
      Scope.uid = 'u7';
      expect((await m.live()).single.kind, 'rest');
      await repo.clearDayMark('2026-10-01');
    });

    test('day marks sync: last write wins, markClean keeps newer edits', () async {
      final m = DayMarkDb.instance;
      await repo.setDayMark('2026-11-01', markRest);
      final sent = await m.dirty();
      await repo.setDayMark('2026-11-01', markSick); // edited after sending
      await m.markClean(sent);
      expect((await m.dirty()).single.kind, 'sick');
      final older = DayMark(date: '2026-11-01', kind: markBusy, updatedAt: '2000-01-01T00:00:00Z', dirty: false);
      expect(await m.applyRemote([older]), 0);
      final newer = DayMark(date: '2026-11-01', kind: markTravel, updatedAt: '2999-01-01T00:00:00Z', dirty: false);
      expect(await m.applyRemote([newer]), 1);
      expect((await m.onDate('2026-11-01'))!.kind, 'travel');
      expect((await m.dirty()), isEmpty);
      await repo.clearDayMark('2026-11-01');
    });

    test('Api.sync sends and applies day_marks (when that category is on)', () async {
      Scope.uid = 'u7sync';
      await repo.setDayMark('2026-12-01', markSick, reason: 'cold');
      Map<String, dynamic>? body;
      final client = MockClient((r) async {
        if (r.url.path == '/api/sync') {
          body = jsonDecode(r.body) as Map<String, dynamic>;
          return http.Response(
            jsonEncode({
              'accepted': 1,
              'server_time': '2026-12-01T10:00:00Z',
              'day_marks': [
                {
                  'date': '2026-12-02',
                  'kind': 'travel',
                  'reason': 'Trip',
                  'note': '',
                  'updated_at': '2026-12-01T09:00:00Z',
                  'deleted': false,
                },
              ],
            }),
            200,
          );
        }
        return http.Response('{}', 200);
      });
      await http.runWithClient(
        () => Api.sync(permissions: const SyncPermissions({syncDayMarks})),
        () => client,
      );
      expect((body!['day_marks'] as List).single['date'], '2026-12-01');
      expect((body!['day_marks'] as List).single['kind'], 'sick');
      final live = await DayMarkDb.instance.live();
      expect(live.map((m) => m.date).toSet(), {'2026-12-01', '2026-12-02'});
      expect(await DayMarkDb.instance.dirty(), isEmpty); // sent ones are clean
      Scope.uid = 'u7';
    });

    test('session save: auto colour, unique colours, default icon', () async {
      final db = RoutineDb.instance;
      final a = Routine(name: 'A');
      final b = Routine(name: 'B');
      await db.save(a);
      await db.save(b);
      expect(a.color, isNotNull);
      expect(b.color, isNot(a.color));
      expect(a.icon, defaultIcon);
      expect(colorDistance(parseHex(a.color)!, parseHex(b.color)!), greaterThanOrEqualTo(minColorDistance));
      // an exact duplicate chosen by the user is replaced by a distinct colour
      final c = Routine(name: 'C', color: a.color);
      await db.save(c);
      expect(c.color, isNot(a.color));
      expect(parseHex(c.color), isNotNull);
      // re-saving keeps own colour (no self-conflict)
      final keep = a.color;
      await db.save(a);
      expect(a.color, keep);
      // a clearly different chosen colour is kept
      final d = Routine(name: 'D', color: '#00FF00');
      await db.save(d);
      expect(d.color, '#00FF00');
      // deleting frees the colour
      await db.softDelete(d);
      final e = Routine(name: 'E', color: '#00FF00');
      await db.save(e);
      expect(e.color, '#00FF00');
      for (final r in [a, b, c, e]) {
        await db.softDelete(r);
      }
    });

    test('recolouring a session recolours its workouts; ensureColors backfills', () async {
      final db = RoutineDb.instance;
      final r = Routine(name: 'Legs', color: '#3F51B5', icon: 'bolt');
      await db.save(r);
      final w = (await repo.scheduleSession(r.id, '2026-10-20'))!;
      expect((w.color, w.icon), ('#3F51B5', 'bolt'));
      r
        ..color = '#D85A30'
        ..icon = 'spa';
      await db.save(r);
      final back = (await WorkoutDb.instance.byId(w.id))!;
      expect((back.color, back.icon), ('#D85A30', 'spa'));
      // legacy row with no colour
      await (await db.db).insert(
        'routines',
        Routine(name: 'Old').toRow()..['user_id'] = Scope.uid,
      );
      expect(await db.ensureColors(), 1);
      expect((await db.all()).every((x) => x.color != null && x.icon != null), isTrue);
      expect(await db.ensureColors(), 0);
    });

    test('scheduleSession / repeatWorkout / addItemToDay / workoutsForDay', () async {
      final r = Routine(
        name: 'Morning yoga',
        description: 'Gentle',
        estimatedMin: 25,
        icon: 'self_improvement',
        exercises: [
          Exercise(name: 'Tadasana', type: typeYoga, done: true),
          Exercise(name: 'Row'),
        ],
      );
      await RoutineDb.instance.save(r);
      expect(await repo.scheduleSession('missing', '2026-11-10'), isNull);
      final w = (await repo.scheduleSession(r.id, '2026-11-10'))!;
      expect((w.date, w.status, w.name, w.description, w.estimatedMin, w.routineId), ('2026-11-10', 'planned', 'Morning yoga', 'Gentle', 25, r.id));
      expect(w.color, r.color);
      expect(w.exercises.map((e) => e.name), ['Tadasana', 'Row']);
      expect(w.exercises.every((e) => !e.done), isTrue);
      expect(w.exercises.first.id, isNot(r.exercises.first.id));
      expect((await repo.workoutsForDay('2026-11-10')).map((x) => x.id), [w.id]);

      // add to the planned workout of that day
      final into = await repo.addItemToDay('2026-11-10', Exercise(name: 'Curl'));
      expect(into.id, w.id);
      expect((await WorkoutDb.instance.byId(w.id))!.exercises.map((e) => e.name), ['Tadasana', 'Row', 'Curl']);
      // empty day creates a planned workout
      final fresh = await repo.addItemToDay('2026-11-11', Exercise(name: 'Plank', type: typeYoga));
      expect((fresh.status, fresh.date, fresh.color, fresh.exercises.single.name), ('planned', '2026-11-11', neutralColor, 'Plank'));
      // a done-only day takes the item into the done workout
      final done = Workout.plan(name: 'Done', day: DateTime(2026, 11, 12))
        ..begin(DateTime(2026, 11, 12, 8))
        ..finish(DateTime(2026, 11, 12, 9));
      await WorkoutDb.instance.save(done);
      expect((await repo.addItemToDay('2026-11-12', Exercise(name: 'Fly'))).id, done.id);
      // a running one wins over a planned one
      final planned = Workout.plan(name: 'P', day: DateTime(2026, 11, 13));
      final running = Workout.plan(name: 'R', day: DateTime(2026, 11, 13))..begin(DateTime(2026, 11, 13, 7));
      await WorkoutDb.instance.save(planned);
      await WorkoutDb.instance.save(running);
      expect((await repo.addItemToDay('2026-11-13', Exercise(name: 'X'))).id, running.id);

      // repeat
      final done2 = (await WorkoutDb.instance.byId(done.id))!;
      done2.exercises.first.done = true;
      done2
        ..color = '#1D9E75'
        ..icon = 'pool'
        ..description = 'desc'
        ..routineId = r.id;
      await WorkoutDb.instance.save(done2);
      final rep = (await repo.repeatWorkout(done2.id, '2026-11-20'))!;
      expect((rep.date, rep.status, rep.name, rep.color, rep.icon, rep.description, rep.routineId), ('2026-11-20', 'planned', 'Done', '#1D9E75', 'pool', 'desc', r.id));
      expect(rep.id, isNot(done2.id));
      expect(rep.exercises.every((e) => !e.done), isTrue);
      expect(rep.startAt, isNull);
      expect(await repo.repeatWorkout('nope', '2026-11-20'), isNull);
      // deleted workouts disappear
      await WorkoutDb.instance.softDelete(rep);
      expect(await repo.workoutsForDay('2026-11-20'), isEmpty);
    });

    test('dayTimeline merges workouts and marks with derived status', () async {
      Scope.uid = 'u7tl';
      final repo = TimelineRepository.instance;
      final done = Workout.plan(name: 'D', day: DateTime(2026, 9, 2))
        ..begin(DateTime(2026, 9, 2, 8))
        ..finish(DateTime(2026, 9, 2, 9));
      await WorkoutDb.instance.save(done);
      await WorkoutDb.instance.save(Workout.plan(name: 'P', day: DateTime(2026, 9, 4)));
      await repo.setDayMark('2026-09-03', markRest, reason: 'Rest day');
      final t = await repo.dayTimeline('2026-09-01', '2026-09-06', today: '2026-09-05');
      expect(t.map((e) => e.date), ['2026-09-01', '2026-09-02', '2026-09-03', '2026-09-04', '2026-09-05', '2026-09-06']);
      expect(t.map((e) => e.derivedStatus.name), ['untracked', 'done', 'mark', 'planned', 'empty', 'empty']);
      expect(t[2].mark!.reason, 'Rest day');
      expect(t[1].workouts.single.id, done.id);
      expect(await repo.earliestWorkoutDate(), '2026-09-02');
      Scope.uid = 'u7';
    });
  });
}
