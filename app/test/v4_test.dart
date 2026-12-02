import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gymbuddy/db.dart';
import 'package:gymbuddy/progress.dart';
import 'package:gymbuddy/session_screen.dart';
import 'package:gymbuddy/slide_control.dart';
import 'package:gymbuddy/workout_db.dart';
import 'package:gymbuddy/workout_model.dart';
import 'package:gymbuddy/workout_sheet.dart';
import 'package:gymbuddy/workout_widgets.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'today_fakes.dart';

Workout _w(String status, {int minutes = 75, List<Exercise>? ex, String name = 'S'}) {
  final w = Workout.plan(name: name, now: DateTime(2026, 10, 6, 7))..exercises = ex ?? [];
  if (status != statusPlanned) w.begin(DateTime(2026, 10, 6, 7));
  if (status == statusDone) w.finish(DateTime(2026, 10, 6, 7).add(Duration(minutes: minutes)));
  return w;
}

void main() {
  group('status', () {
    test('derivation when status is missing or unknown', () {
      expect(deriveStatus(null, null, null), statusPlanned);
      expect(deriveStatus(null, '2026-10-06T07:00:00Z', null), statusRunning);
      expect(deriveStatus(null, '2026-10-06T07:00:00Z', '2026-10-06T08:00:00Z'), statusDone);
      expect(deriveStatus('bogus', '2026-10-06T07:00:00Z', null), statusRunning);
      expect(deriveStatus('planned', null, null), statusPlanned);
      final old = Workout.fromJson({
        'id': 'a',
        'date': '2026-10-06',
        'day': 'Tuesday',
        'start_at': '2026-10-06T07:00:00Z',
        'end_at': null,
        'updated_at': '2026-10-06T07:00:00Z',
      });
      expect(old.status, statusRunning);
    });

    test('planned -> running -> done, JSON carries status and nullable start_at', () {
      final w = Workout.plan(
        name: 'Legs',
        day: DateTime(2026, 10, 9),
        now: DateTime(2026, 10, 6, 7),
      );
      expect(w.isPlanned, isTrue);
      expect(w.date, '2026-10-09');
      expect(w.day, 'Friday');
      final j = w.toJson();
      expect(j['status'], 'planned');
      expect(j['start_at'], isNull);
      expect(j['end_at'], isNull);
      expect(Workout.fromJson(j).toJson(), j);
      expect(Workout.fromRow(w.toRow()).isPlanned, isTrue);

      w.begin(DateTime(2026, 10, 7, 18)); // started a day early: date follows
      expect(w.status, statusRunning);
      expect(w.date, '2026-10-07');
      expect(w.toJson()['start_at'], isNotNull);
      w.finish(DateTime(2026, 10, 7, 19, 15));
      expect(w.status, statusDone);
      expect(formatSpan(w.elapsed()), '1h 15m');
    });

    test('planned sessions never count toward progress or weekly stats', () {
      final done = _w(statusDone, ex: [Exercise(name: 'Bench', weightKg: 60, reps: 10, sets: 3)]);
      final plan = _w(
        statusPlanned,
        ex: [Exercise(name: 'Bench', weightKg: 200, reps: 10, sets: 3)],
      );
      final p = computeProgress([done, plan]);
      expect(p.single.bestWeight, 60);
      expect(p.single.entries, hasLength(1));
      final wk = weeklySummary([done, plan], DateTime(2026, 10, 6, 12));
      expect(wk.sessions, 1);
      expect(wk.minutes, 75);
      expect(averageSessionLength([done, plan, _w(statusRunning)]), const Duration(minutes: 75));
    });
  });

  test('migration v3 -> v4: start_at nullable, status derived', () async {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    final file =
        '${Directory.systemTemp.path}/gymbuddy_v3_${DateTime.now().microsecondsSinceEpoch}.db';
    const tail = '''updated_at TEXT NOT NULL, deleted INTEGER NOT NULL DEFAULT 0,
      dirty INTEGER NOT NULL DEFAULT 1, PRIMARY KEY(user_id, id)''';
    const owner = "user_id TEXT NOT NULL DEFAULT '', id TEXT NOT NULL";
    final v3 = await openDatabase(
      file,
      version: 3,
      onCreate: (db, _) async {
        await db.execute(
          "CREATE TABLE notes($owner, title TEXT NOT NULL DEFAULT '', "
          "body TEXT NOT NULL DEFAULT '', $tail)",
        );
        await db.execute(
          "CREATE TABLE workouts($owner, name TEXT NOT NULL DEFAULT '', "
          'routine_id TEXT, date TEXT NOT NULL, day TEXT NOT NULL, start_at TEXT NOT NULL, '
          'end_at TEXT, start_lat REAL, start_lon REAL, end_lat REAL, end_lon REAL, '
          "exercises TEXT NOT NULL DEFAULT '[]', $tail)",
        );
        await db.execute(
          "CREATE TABLE routines($owner, name TEXT NOT NULL DEFAULT '', "
          "exercises TEXT NOT NULL DEFAULT '[]', $tail)",
        );
      },
    );
    Map<String, Object?> row(String id, String? end) => {
      'user_id': 'u1',
      'id': id,
      'name': 'Gym $id',
      'date': '2026-10-05',
      'day': 'Monday',
      'start_at': '2026-10-05T07:00:00Z',
      'end_at': end,
      'start_lat': 1.5,
      'updated_at': '2026-10-05T07:00:00Z',
    };
    await v3.insert('workouts', row('r', null));
    await v3.insert('workouts', row('d', '2026-10-05T08:00:00Z'));
    await v3.close();

    final db = await openGymDb(file);
    expect(await db.getVersion(), dbVersion);
    final rows = {for (final r in await db.query('workouts')) r['id']: r};
    expect(rows['r']!['status'], 'running');
    expect(rows['d']!['status'], 'done');
    expect(rows['d']!['start_lat'], 1.5);
    expect(rows['d']!['user_id'], 'u1');
    expect(rows['d']!['name'], 'Gym d');
    final p = Workout.plan(name: 'Later');
    await db.insert('workouts', {...p.toRow(), 'user_id': 'u1'}); // NULL start_at is fine now
    final back = await db.query('workouts', where: 'id = ?', whereArgs: [p.id]);
    expect(Workout.fromRow(back.single).isPlanned, isTrue);
    expect(back.single['start_at'], isNull);
    await db.close();
    await File(file).delete();
  });

  group('time bar', () {
    test('fill = elapsed / max(60 min, average), capped', () {
      expect(timeBarFill(const Duration(minutes: 30), Duration.zero), 0.5);
      expect(timeBarFill(const Duration(minutes: 30), const Duration(minutes: 45)), 0.5);
      expect(timeBarFill(const Duration(minutes: 30), const Duration(minutes: 120)), 0.25);
      expect(timeBarFill(const Duration(hours: 3), Duration.zero), 1.0);
      expect(timeBarFill(Duration.zero, Duration.zero), 0.0);
    });

    test('labels per state', () {
      final p = timeBarState(_w(statusPlanned));
      expect((p.left, p.right, p.center, p.fill), ('--:--', '--:--', null, 0.0));

      final r = _w(statusRunning);
      final rs = timeBarState(r, now: DateTime(2026, 10, 6, 7, 45));
      expect(rs.left, localTime(r.startAt));
      expect(rs.right, '--:--');
      expect(rs.center, isNull); // nothing ticks while running
      expect(rs.fill, 0.75);

      final d = _w(statusDone, minutes: 75);
      final ds = timeBarState(d);
      expect(ds.left, localTime(d.startAt));
      expect(ds.right, localTime(d.endAt));
      expect(ds.center, '1h 15m');
      expect(ds.fill, 1.0);
    });
  });

  group('slide control', () {
    test('completes only at the threshold; early release cancels', () {
      final s = SlideProgress();
      expect(s.drag(100, 200), isFalse);
      expect(s.value, 0.5);
      s.release();
      expect(s.value, 0); // snapped back
      expect(s.completed, isFalse);
      expect(s.drag(150, 200), isFalse);
      expect(s.drag(40, 200), isTrue); // 0.95 >= 0.92
      expect(s.value, 1);
      expect(s.drag(10, 200), isFalse); // fires once
      s.release();
      expect(s.completed, isTrue);
      s.reset();
      expect((s.value, s.completed), (0.0, false));
      expect(s.drag(-50, 200), isFalse);
      expect(s.value, 0);
    });

    testWidgets('widget: partial slide does nothing, full slide fires with haptic', (tester) async {
      final haptics = <String>[];
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (
        call,
      ) async {
        if (call.method == 'HapticFeedback.vibrate') haptics.add('${call.arguments}');
        return null;
      });
      var fired = 0;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Center(
              child: SizedBox(
                width: 360,
                child: SlideAction(
                  label: 'SLIDE TO STOP',
                  color: Colors.red,
                  icon: Icons.stop,
                  onCompleted: () async => fired++,
                ),
              ),
            ),
          ),
        ),
      );
      final thumb = find.byKey(const ValueKey('slide-thumb'));
      await tester.drag(thumb, const Offset(120, 0));
      await tester.pumpAndSettle();
      expect(fired, 0);
      expect(haptics, isEmpty);
      await tester.drag(thumb, const Offset(400, 0));
      await tester.pumpAndSettle();
      expect(fired, 1);
      expect(haptics, contains('HapticFeedbackType.heavyImpact'));
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, null);
    });
  });

  group('single delete path', () {
    testWidgets('edit sheet has no Delete button', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => Scaffold(
              body: Center(
                child: TextButton(
                  onPressed: () => showExerciseSheet(
                    context,
                    initial: Exercise(name: 'Bench', reps: 8, sets: 3),
                    suggestions: Suggestions.empty,
                    machines: const [],
                  ),
                  child: const Text('open'),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      expect(find.text('Edit exercise'), findsOneWidget);
      expect(find.textContaining('Delete'), findsNothing);
      expect(find.byIcon(Icons.delete_outline), findsNothing);
    });

    testWidgets('cards: no delete button; swipe right duplicates, left edits; inline add', (
      tester,
    ) async {
      final items = [Exercise(name: 'Bench', reps: 8, sets: 3)];
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ExerciseList(items: items, save: () async {}),
          ),
        ),
      );
      expect(find.byIcon(Icons.delete_outline), findsNothing);
      expect(find.byIcon(Icons.delete), findsNothing);
      expect(find.text('Add exercise'), findsOneWidget); // inline last row

      await tester.drag(find.textContaining('Bench'), const Offset(500, 0));
      await tester.pumpAndSettle();
      expect(items, hasLength(2)); // duplicated, original kept
      expect(items[0].id, isNot(items[1].id));

      await tester.drag(find.textContaining('1. Bench'), const Offset(-500, 0));
      for (var i = 0; i < 600 && find.text('Edit exercise').evaluate().isEmpty; i++) {
        // the sheet waits for the (absent) DB's suggestions to fail
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 100)));
        await tester.pump(const Duration(milliseconds: 100));
      }
      await tester.pumpAndSettle();
      expect(find.text('Edit exercise'), findsOneWidget);
      expect(items, hasLength(2)); // swipe never removes
    });
  });

  group('session screen', () {
    testWidgets('planned: slide to start + Start workout (0.12.0), inline add, no timer', (tester) async {
      await tester.pumpWidget(MaterialApp(home: SessionScreen(workout: _w(statusPlanned))));
      await tester.pump();
      expect(find.text('SLIDE TO START  >>>'), findsOneWidget);
      expect(find.text('Add exercise'), findsOneWidget);
      expect(find.byType(FilledButton), findsOneWidget); // only 'Start workout' in the bottom bar
      expect(find.byKey(const ValueKey('start-workout')), findsOneWidget);
      expect(find.text('--:--'), findsNWidgets(2));
    });

    testWidgets('done: summary instead of a slide control', (tester) async {
      await tester.pumpWidget(MaterialApp(home: SessionScreen(workout: _w(statusDone))));
      await tester.pump();
      expect(find.byType(SlideAction), findsNothing);
      expect(find.textContaining('1h 15m'), findsNWidgets(2)); // bar centre + summary
    });
  });

  group('Today', () {
    Future<void> pump(WidgetTester tester, List<Workout> ws) async {
      tester.view.physicalSize = const Size(1080, 2400);
      tester.view.devicePixelRatio = 2.5;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        todayHarness(MemorySource(workouts: ws), key: const ValueKey('t')),
      );
      // Running workouts pulse: pump frames instead of settling.
      for (var i = 0; i < 5; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
    }

    testWidgets('empty state: inviting card, Pick a session in the bottom half', (tester) async {
      await pump(tester, []);
      expect(find.text('Nothing planned yet'), findsOneWidget);
      final pick = find.text('Pick a session');
      expect(pick, findsOneWidget);
      final h = tester.view.physicalSize.height / tester.view.devicePixelRatio;
      expect(tester.getCenter(pick).dy, greaterThan(h / 2));
      expect(find.text('Start empty workout'), findsOneWidget);
      expect(find.text('Plan something'), findsOneWidget);
    });

    testWidgets('several workouts today: consecutive large rows, the wheel opens on the running one', (tester) async {
      final done = _w(statusDone, name: 'Morning yoga');
      final plan = _w(statusPlanned, name: 'Evening calisthenics');
      final run = _w(statusRunning, name: 'Lunch run');
      await pump(tester, [done, plan, run]);
      expect(find.text('Nothing planned yet'), findsNothing);
      expect(find.byKey(const ValueKey('hero-continue')), findsOneWidget); // running in focus
      expect(find.text('Lunch run'), findsWidgets);
      // 0.9.0: no pager; every one of today's workouts is its own large row.
      expect(find.byKey(const ValueKey('pager-dots')), findsNothing);
      final s = todayState(tester);
      expect(s.centreKey, 'w:${run.id}');
      expect(s.rows.where((r) => r.today).map((r) => r.w?.id), containsAll([done.id, plan.id, run.id]));
      expect(find.textContaining(' of 3'), findsWidgets);
    });
  });
}
