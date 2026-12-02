import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:gymbuddy/db.dart';
import 'package:gymbuddy/workout_model.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  group('formatting', () {
    test('reps x sets', () {
      expect(formatRepsSets(15, 3), '15x3');
      expect(Exercise(reps: 8, sets: 5).repsSets, '8x5');
    });

    test('weight and summary', () {
      expect(formatWeight(null), '');
      expect(formatWeight(60), '60kg');
      expect(formatWeight(62.5), '62.5kg');
      expect(formatWeight(1.25), '1.25kg');
      final e = Exercise(
        name: 'Bench Press',
        equipment: 'Barbell',
        weightKg: 60,
        reps: 15,
        sets: 3,
      );
      expect(e.summary, 'Bench Press - Barbell - 15x3 @ 60kg');
      expect(Exercise(name: 'Push-up', reps: 20, sets: 2).summary, 'Push-up - 20x2');
    });

    test('duration (no seconds anywhere)', () {
      expect(formatSpan(const Duration(minutes: 5, seconds: 7)), '5m');
      expect(formatSpan(const Duration(hours: 1, minutes: 15, seconds: 3)), '1h 15m');
      expect(formatSpan(const Duration(seconds: 40)), '<1m');
      expect(formatSpan(const Duration(seconds: -4)), '<1m');
    });
  });

  group('model', () {
    test('start uses local date/day and UTC Z timestamps', () {
      final local = DateTime(2026, 10, 5, 23, 30); // a Monday, local time
      final w = Workout.start(local);
      expect(w.name, 'Night workout');
      expect(w.date, '2026-10-05');
      expect(w.day, 'Monday');
      expect(w.startAt!.endsWith('Z'), isTrue);
      expect(DateTime.parse(w.startAt!), local.toUtc());
      expect(w.isRunning, isTrue);
    });

    test('JSON and row round trip', () {
      final w = Workout.start()
        ..startLat = 12.5
        ..startLon = 77.25
        ..exercises = [
          Exercise(name: 'Squat', equipment: 'Barbell', weightKg: 100, reps: 5, sets: 5),
          Exercise(name: 'Run', category: 'cardio', reps: 1, sets: 1),
        ];
      final j = jsonDecode(jsonEncode(w.toJson())) as Map<String, dynamic>;
      expect(j['end_at'], isNull);
      expect(j['deleted'], isFalse);
      expect((j['exercises'] as List).first['weight_kg'], 100);
      final back = Workout.fromJson(j);
      expect(back.toJson(), w.toJson());
      expect(back.dirty, isFalse);

      final row = w.toRow();
      expect(row['exercises'], isA<String>());
      expect(row['deleted'], 0);
      final fromRow = Workout.fromRow(row);
      expect(fromRow.toJson(), w.toJson());
      expect(fromRow.dirty, isTrue);
      expect(fromRow.exercises.map((e) => e.name), ['Squat', 'Run']);
    });

    test('copy gets a new id', () {
      final e = Exercise(name: 'Row', reps: 12, sets: 3);
      final c = e.copy();
      expect(c.id, isNot(e.id));
      expect(c.summary, e.summary);
    });
  });

  test('migration v1 -> v3 keeps notes and adds workouts', () async {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    // Temp file so the DB survives close/reopen.
    final file =
        '${Directory.systemTemp.path}/gymbuddy_mig_'
        '${DateTime.now().microsecondsSinceEpoch}.db';

    final v1 = await openDatabase(
      file,
      version: 1,
      onCreate: (db, _) => db.execute('''
      CREATE TABLE notes(id TEXT PRIMARY KEY, title TEXT NOT NULL DEFAULT '',
        body TEXT NOT NULL DEFAULT '', updated_at TEXT NOT NULL,
        deleted INTEGER NOT NULL DEFAULT 0, dirty INTEGER NOT NULL DEFAULT 1)'''),
    );
    await v1.insert('notes', {'id': 'n1', 'title': 'Legs', 'updated_at': nowUtc()});
    await v1.close();

    final v2 = await openGymDb(file);
    expect(await v2.getVersion(), dbVersion);
    expect((await v2.query('notes')).single['title'], 'Legs');
    final w = Workout.start()..exercises = [Exercise(name: 'Curl')];
    await v2.insert('workouts', w.toRow());
    expect(Workout.fromRow((await v2.query('workouts')).single).exercises.single.name, 'Curl');
    await v2.close();
    await File(file).delete();
  });
}
