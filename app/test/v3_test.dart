import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:gymbuddy/auth.dart';
import 'package:gymbuddy/db.dart';
import 'package:gymbuddy/progress.dart';
import 'package:gymbuddy/updater.dart';
import 'package:gymbuddy/workout_db.dart';
import 'package:gymbuddy/workout_model.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

String _tmp(String name) =>
    '${Directory.systemTemp.path}/gymbuddy_${name}_${DateTime.now().microsecondsSinceEpoch}';

Workout _session(String date, List<Exercise> ex, {int minutes = 30}) {
  final s = DateTime.parse('${date}T08:00:00Z');
  return Workout(
    id: 'w-$date',
    date: date,
    day: 'Monday',
    startAt: s.toIso8601String(),
    endAt: s.add(Duration(minutes: minutes)).toIso8601String(),
    exercises: ex,
    updatedAt: s.toIso8601String(),
  );
}

void main() {
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  test('migration v2 -> v3 keeps rows and the first login claims them', () async {
    final file = '${_tmp('v2')}.db';
    final v2 = await openDatabase(
      file,
      version: 2,
      onCreate: (db, _) async {
        await db.execute('''CREATE TABLE notes(id TEXT PRIMARY KEY, title TEXT NOT NULL DEFAULT '',
        body TEXT NOT NULL DEFAULT '', updated_at TEXT NOT NULL,
        deleted INTEGER NOT NULL DEFAULT 0, dirty INTEGER NOT NULL DEFAULT 1)''');
        await db.execute('''CREATE TABLE workouts(id TEXT PRIMARY KEY, date TEXT NOT NULL,
        day TEXT NOT NULL, start_at TEXT NOT NULL, end_at TEXT,
        start_lat REAL, start_lon REAL, end_lat REAL, end_lon REAL,
        exercises TEXT NOT NULL DEFAULT '[]', updated_at TEXT NOT NULL,
        deleted INTEGER NOT NULL DEFAULT 0, dirty INTEGER NOT NULL DEFAULT 1)''');
      },
    );
    await v2.insert('notes', {'id': 'n1', 'title': 'Legs', 'updated_at': nowUtc(), 'dirty': 0});
    await v2.insert('workouts', {
      'id': 'w1',
      'date': '2026-10-01',
      'day': 'Thursday',
      'start_at': '2026-10-01T06:00:00Z',
      'end_at': '2026-10-01T07:00:00Z',
      'start_lat': 12.5,
      'exercises': jsonEncode([Exercise(name: 'Squat', weightKg: 80).toJson()]),
      'updated_at': '2026-10-01T07:00:00Z',
      'dirty': 0,
    });
    await v2.close();

    final db = await openGymDb(file);
    expect(await db.getVersion(), dbVersion);
    final w = (await db.query('workouts')).single;
    expect(w['status'], 'done'); // derived on upgrade
    expect(w['user_id'], '');
    expect(w['start_lat'], 12.5);
    expect(w['name'], '');
    expect(Workout.fromRow(w).exercises.single.name, 'Squat');
    expect((await db.query('notes')).single['title'], 'Legs');
    expect(await db.query('routines'), isEmpty);

    expect(await claimUnowned(db, 'u1'), 2);
    for (final t in ['notes', 'workouts']) {
      final r = (await db.query(t)).single;
      expect(r['user_id'], 'u1');
      expect(r['dirty'], 1); // re-uploaded to the claiming account
    }
    expect(await claimUnowned(db, 'u2'), 0); // only the first login claims
    await db.close();
    await File(file).delete();
  });

  test('queries are scoped to the signed-in profile', () async {
    await databaseFactory.deleteDatabase('${await getDatabasesPath()}/gymbuddy.db');
    Scope.uid = 'alice';
    await WorkoutDb.instance.save(_session('2026-10-05', [Exercise(name: 'Row')]));
    await RoutineDb.instance.save(Routine(name: 'Pull'));
    Scope.uid = 'bob';
    expect(await WorkoutDb.instance.logged(), isEmpty);
    expect(await RoutineDb.instance.all(), isEmpty);
    Scope.uid = 'alice';
    expect((await WorkoutDb.instance.logged()).single.exercises.single.name, 'Row');
    expect((await RoutineDb.instance.dirty()).single.name, 'Pull');
  });

  test('session from routine is prefilled with copies of the targets', () {
    final r = Routine(
      name: 'Push day',
      exercises: [
        Exercise(name: 'Bench', equipment: 'Barbell', weightKg: 60, reps: 8, sets: 4),
        Exercise(name: 'Dips', category: 'bodyweight', reps: 12, sets: 3),
      ],
    );
    final w = Workout.start(DateTime(2026, 10, 5, 18), '  ', r);
    expect(w.name, 'Evening workout'); // blank -> default by time of day
    expect(w.routineId, r.id);
    expect(w.exercises.map((e) => e.summary), r.exercises.map((e) => e.summary));
    expect(w.exercises.first.id, isNot(r.exercises.first.id));
    w.exercises.first.reps = 6; // adjusting the actual must not touch the plan
    expect(r.exercises.first.reps, 8);
    expect(Workout.start(DateTime(2026, 10, 5, 7), 'Yoga').name, 'Yoga');
    expect(Workout.start(DateTime(2026, 10, 5, 7)).exercises, isEmpty);
    final back = Workout.fromJson(jsonDecode(jsonEncode(w.toJson())) as Map<String, dynamic>);
    expect(back.name, 'Evening workout');
    expect(back.routineId, r.id);
    expect(Routine.fromRow(r.toRow()).exercises.length, 2);
  });

  test('volume and progress math', () {
    expect(exerciseVolume(Exercise(weightKg: 60, reps: 10, sets: 3)), 1800);
    expect(exerciseVolume(Exercise(reps: 20, sets: 2)), 0);
    final sessions = [
      _session('2026-09-28', [
        Exercise(name: 'Bench', weightKg: 60, reps: 10, sets: 3),
        Exercise(name: 'bench ', weightKg: 50, reps: 12, sets: 3),
      ]),
      _session('2026-10-01', [
        Exercise(name: 'Bench', weightKg: 65, reps: 8, sets: 3),
      ], minutes: 45),
      _session('2026-10-05', [Exercise(name: 'Push-up', reps: 20, sets: 2)], minutes: 20),
    ];
    final p = computeProgress(sessions);
    expect(p.map((e) => e.name), ['Push-up', 'Bench']); // most recent first
    final bench = p[1];
    expect(bench.bestWeight, 65);
    expect(bench.bestSet!.label, '8 x 65kg'); // heaviest set
    expect(bench.totalVolume, 1800 + 1800 + 1560);
    expect(bench.series, [3600, 1560]); // per session
    expect(bench.lastDone, '2026-10-01');
    expect(p[0].series, [40]); // no weights -> total reps
    final wk = weeklySummary(sessions, DateTime(2026, 10, 7, 12)); // week of Mon 10-05
    expect(wk.sessions, 1);
    expect(wk.minutes, 20);
    expect(weeklySummary(sessions, DateTime(2026, 10, 4)).minutes, 30 + 45);
  });

  test('sha256 verify helper', () async {
    final f = File(_tmp('apk'));
    await f.writeAsString('abc');
    const abc = 'ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad';
    final h = await sha256OfFile(f);
    expect(h, abc);
    expect(checksumMatches(h, abc.toUpperCase()), isTrue);
    expect(checksumMatches(h, ' $abc\n'), isTrue);
    expect(checksumMatches(h, abc.replaceFirst('b', 'c')), isFalse);
    expect(checksumMatches(h, null), isFalse);
    expect(checksumMatches(h, ''), isFalse);
    await f.delete();
  });

  test('version info parsing (release notes, defensive)', () {
    final u = UpdateInfo.fromJson({
      'version': '0.3.0',
      'build': 3,
      'sha256': 'ab',
      'size': 2097152,
      'notes': 'Profiles and routines',
      'major': ['Profiles', ' ', 'Routines'],
      'minor': ['Faster sync', 42],
    });
    expect(u.build, 3);
    expect(u.major, ['Profiles', 'Routines']);
    expect(u.minor, ['Faster sync', '42']);
    expect(u.fallbackNotes, ''); // lists win over notes
    expect(u.label, 'v0.3.0+3 (2.0 MB)');

    final old = UpdateInfo.fromJson({'version': '0.2.0', 'build': '2', 'notes': 'Bug fixes'});
    expect(old.build, 2);
    expect(old.major, isEmpty);
    expect(old.minor, isEmpty);
    expect(old.fallbackNotes, 'Bug fixes');
    expect(old.size, isNull);
    expect(old.sha256, isNull);

    final junk = UpdateInfo.fromJson({'major': 'oops', 'minor': null, 'size': -1, 'build': null});
    expect(junk.major, isEmpty);
    expect(junk.build, 0);
    expect(junk.size, isNull);
    expect(junk.apkUrl, '/download/gymbuddy.apk');
    expect(junk.fallbackNotes, '');
  });

  test('offline verifier: PBKDF2-HMAC-SHA256 test vector + validation', () {
    final dk = pbkdf2Sha256(utf8.encode('passwd'), utf8.encode('salt'), 1);
    expect(
      dk.map((b) => b.toRadixString(16).padLeft(2, '0')).join(),
      '55ac046e56e3089fec1691c22544b605f94185216dde0465e68b9d57c20dacbc',
    );
    expect(validateCredentials('ab', 'secret1', register: true), isNotNull);
    expect(validateCredentials('Sam!', 'secret1', register: true), isNotNull);
    expect(validateCredentials('sam', '123', register: true), isNotNull);
    expect(validateCredentials('sam.k_1', 'secret1', register: true), isNull);
  });
}
