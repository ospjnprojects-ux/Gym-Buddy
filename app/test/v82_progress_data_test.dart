// 0.8.2 PROGRESS GRAPHS data layer (ADDENDUM R): the pure builders in
// lib/progress/*. Clock-independent (the clock is always injected).
import 'package:flutter_test/flutter_test.dart';
import 'package:gymbuddy/day_marks.dart';
import 'package:gymbuddy/food_model.dart';
import 'package:gymbuddy/progress/body_data.dart';
import 'package:gymbuddy/progress/calendar_data.dart';
import 'package:gymbuddy/progress/chart_math.dart';
import 'package:gymbuddy/progress/exercise_data.dart';
import 'package:gymbuddy/progress/progress_model.dart';
import 'package:gymbuddy/progress/session_time_data.dart';
import 'package:gymbuddy/streaks.dart';
import 'package:gymbuddy/workout_model.dart';

import 'progress_fakes.dart';

Workout _done(String date, {int minutes = 45, Routine? session, List<Exercise>? ex, String? name}) => pastSession(
  name: name ?? session?.name ?? 'Workout',
  date: DateTime.parse(date),
  startMinute: 18 * 60,
  endMinute: 18 * 60 + minutes,
  gym: demoGym,
  session: session,
  exercises: ex,
);

void main() {
  group('joined runs (two or more consecutive days)', () {
    test('runs of 2+ join, singles do not, nulls break', () {
      expect(joinRuns([true, true, false, true, false, true, true, true]), [
        (start: 0, end: 1),
        (start: 5, end: 7),
      ]);
      expect(joinRuns([true, false, true]), isEmpty);
      expect(joinRuns([]), isEmpty);
      expect(joinRuns(List.filled(7, true)), [(start: 0, end: 6)]);
    });

    test('a run breaks at the week-row edge in the month view', () {
      // Sat 3, Sun 4, Mon 5, Tue 6 Oct 2026: one streak, two rows.
      final ws = [for (final d in ['03', '04', '05', '06']) _done('2026-10-$d')];
      final m = buildStreakCalendar(sessions: ws, rules: const StreakRules(), now: DateTime(2026, 10, 8, 9));
      final rows = m.month(2026, 10);
      expect(rows.length, 5);
      expect(rowRuns(rows[0]), [(start: 5, end: 6)]); // Sat-Sun of the first row
      expect(rowRuns(rows[1]), [(start: 0, end: 1)]); // Mon-Tue of the second
      expect(rows[0].take(3), everyElement(isNull)); // Mon-Wed before the 1st
    });
  });

  group('streak calendar', () {
    test('kinds: workout, ice rest, excused, missed, untracked, today, future', () {
      final ws = [
        _done('2026-09-28'),
        _done('2026-09-29'),
        _done('2026-10-01'),
        _done('2026-10-02'),
        _done('2026-10-05'),
        _done('2026-10-06'),
        _done('2026-10-07'),
      ];
      final marks = [DayMark(date: '2026-10-03', kind: markSick)];
      final m = buildStreakCalendar(
        sessions: ws,
        rules: const StreakRules(),
        marks: marks,
        now: DateTime(2026, 10, 8, 9),
      );
      DayKind k(String iso) => m.kindOf(DateTime.parse(iso));
      expect(k('2026-10-05'), DayKind.workout);
      expect(k('2026-10-04'), DayKind.rest); // Sunday: the weekly rest day
      expect(k('2026-10-03'), DayKind.excused); // sick
      expect(k('2026-09-30'), DayKind.missed);
      expect(k('2026-09-20'), DayKind.untracked); // before the first workout
      expect(k('2026-10-08'), DayKind.today);
      expect(k('2026-10-09'), DayKind.future);
      final week = m.week();
      expect(week.first.iso, '2026-10-05');
      expect(week.last.iso, '2026-10-11');
      expect(week[3].isToday, isTrue);
      expect(rowRuns(week), [(start: 0, end: 2)]);
      expect(m.streak, 7);
      expect(m.restUsed, 1); // Sunday 4 Oct (sick is free)
      expect(isFrozen(DayKind.rest) && isFrozen(DayKind.excused), isTrue);
      expect(StreakCalendarModel.describeRow(week), contains('Monday 5 workout'));
    });

    test('planned / deleted workouts never fill a day', () {
      final planned = Workout.plan(name: 'Plan', day: DateTime(2026, 10, 6), now: DateTime(2026, 10, 5));
      final gone = _done('2026-10-05')..deleted = true;
      final m = buildStreakCalendar(sessions: [planned, gone], rules: const StreakRules(), now: DateTime(2026, 10, 8));
      expect(m.kindOf(DateTime(2026, 10, 5)), isNot(DayKind.workout));
      expect(m.kindOf(DateTime(2026, 10, 6)), isNot(DayKind.workout));
    });
  });

  group('session time', () {
    test('X = occurrence number per session, Y = minutes, average, newest first', () {
      final a = Routine(id: 'a', name: 'Push', color: '#4F5BD5');
      final b = Routine(id: 'b', name: 'Legs', color: '#D2481F');
      final s = buildSessionSeries([
        _done('2026-10-01', minutes: 50, session: a),
        _done('2026-10-03', minutes: 60, session: b),
        _done('2026-10-05', minutes: 70, session: a),
        _done('2026-10-02', minutes: 40, session: a),
        _done('2026-10-04', minutes: 30, name: 'Quick one'), // ad hoc
      ]);
      expect(s.map((x) => x.name), ['Push', 'Quick one', 'Legs']);
      final push = s.first;
      expect([for (final p in push.points) p.n], [1, 2, 3]);
      expect(push.minutes, [50, 40, 70]);
      expect(push.average, closeTo(53.33, 0.01));
      expect(push.color, '#4F5BD5');
      expect(s[1].key, 'name:quick one');
      expect(push.summary, contains('3 workouts'));
    });

    test('running / planned workouts are left out', () {
      final r = Workout.start(DateTime(2026, 10, 8, 10));
      expect(buildSessionSeries([r]), isEmpty);
    });
  });

  group('exercise graphs', () {
    test('strength: top weight and volume from the per-set math, tinted by session', () {
      final a = Routine(id: 'a', name: 'Push', color: '#4F5BD5');
      final b = Routine(id: 'b', name: 'Upper', color: '#9C2FB5');
      Exercise bench(List<(int, double)> sets) => Exercise(
        name: 'Bench Press',
        setList: [for (final (r, w) in sets) SetEntry(reps: r, weightKg: w)],
      );
      final s = buildExerciseSeries([
        _done('2026-10-01', session: a, ex: [bench([(10, 60), (8, 65)])]),
        _done('2026-10-03', session: b, ex: [bench([(10, 62.5)]), bench([(5, 70)])]), // folded
      ]);
      final x = s.single;
      expect(x.kind, ExerciseKind.strength);
      expect(x.metrics, [ExerciseMetric.topWeight, ExerciseMetric.volume]);
      expect(x.valuesFor(ExerciseMetric.topWeight), [65, 70]);
      expect(x.valuesFor(ExerciseMetric.volume), [600 + 520, 625 + 350]);
      expect([for (final p in x.points) p.n], [1, 2]);
      expect([for (final p in x.points) p.session.color], ['#4F5BD5', '#9C2FB5']);
      expect(x.legend.map((t) => t.name), ['Push', 'Upper']);
      expect(x.best(ExerciseMetric.topWeight), 70);
    });

    test('bodyweight work falls back to reps', () {
      final s = buildExerciseSeries([
        _done('2026-10-01', ex: [Exercise(name: 'Pull-up', setList: [SetEntry(reps: 8), SetEntry(reps: 6)])]),
      ]);
      expect(s.single.metrics, [ExerciseMetric.reps]);
      expect(s.single.valuesFor(ExerciseMetric.reps), [14]);
    });

    test('cardio: distance, pace (lower = faster, best = lowest), time', () {
      Exercise run(double km, int s) => Exercise(
        name: 'Running',
        type: typeCardio,
        cardio: Cardio(activity: 'Running', distanceKm: km, durationS: s),
      );
      final s = buildExerciseSeries([
        _done('2026-10-01', ex: [run(5, 1800)]),
        _done('2026-10-02', ex: [run(4, 1320)]),
      ]).single;
      expect(s.kind, ExerciseKind.cardio);
      expect(s.metrics, [ExerciseMetric.distance, ExerciseMetric.pace, ExerciseMetric.duration]);
      expect(s.valuesFor(ExerciseMetric.pace), [360, 330]);
      expect(s.best(ExerciseMetric.pace), 330);
    });

    test('yoga: longest hold per pose, per workout', () {
      final w = _done('2026-10-03', session: yogaSession)
        ..yoga = YogaBlock(
          sets: 2,
          poses: [YogaPose(names: {'en': 'Plank'}, holdS: 60)],
          results: [
            [50],
            [62],
          ],
        );
      final s = buildExerciseSeries([w]).single;
      expect(s.key, 'yoga:plank');
      expect(s.valuesFor(ExerciseMetric.hold), [62]);
      expect(s.metrics, [ExerciseMetric.hold]);
    });

    test('search: tokens in any order, case-insensitive', () {
      final s = buildExerciseSeries(demoProgressWorkouts());
      expect(searchExercises(s, 'press bench').map((x) => x.name), ['Bench Press']);
      expect(searchExercises(s, '').length, s.length);
      expect(searchExercises(s, 'zzz'), isEmpty);
    });
  });

  group('body, nutrition, photos', () {
    test('weight series is oldest first', () {
      final w = buildWeightSeries(demoProgressWorkouts());
      expect(w.length, greaterThan(10));
      for (var i = 1; i < w.length; i++) {
        expect(w[i].at.isAfter(w[i - 1].at), isTrue);
      }
      expect(w.first.kg, greaterThan(w.last.kg)); // the demo trend goes down
    });

    test('nutrition: last 7 / 30 days ending today, empty days included', () {
      final now = DateTime(2026, 10, 8, 9);
      final food = [
        FoodEntry(date: '2026-10-08', time: '08:00', calories: 500, proteinG: 30, carbsG: 50, fatG: 10),
        FoodEntry(date: '2026-10-08', time: '13:00', calories: 700, proteinG: 40),
        FoodEntry(date: '2026-10-01', time: '13:00', calories: 999), // 8 days ago
        FoodEntry(date: '2026-10-06', time: '13:00', calories: 300, deleted: true),
      ];
      final w = buildNutrition(food, now: now);
      expect(w.length, 7);
      expect(w.first.date, '2026-10-02');
      expect(w.last.date, '2026-10-08');
      expect(w.last.kcal, 1200);
      expect(w.last.protein, 70);
      expect(w.last.macros, 70 + 50 + 10);
      expect(w.where((d) => d.count == 0).length, 6);
      expect(averageKcal(w), 1200);
      final m = buildNutrition(food, now: now, range: NutritionRange.month);
      expect(m.length, 30);
      expect(m.firstWhere((d) => d.date == '2026-10-01').kcal, 999);
    });

    test('photos group per day, newest day first, with the day weight', () {
      final days = buildPhotoDays(demoProgressWorkouts());
      expect(days, isNotEmpty);
      for (var i = 1; i < days.length; i++) {
        expect(days[i].date.compareTo(days[i - 1].date), lessThan(0));
      }
      expect(days.any((d) => d.photos.length == 2), isTrue);
      expect(days.first.weightKg, isNotNull);
    });
  });

  group('chart maths', () {
    test('nice ceilings, padded ranges, slots, labels', () {
      expect(niceCeil(73), 80);
      expect(niceCeil(41), 50);
      expect(niceCeil(2800), 3000);
      expect(niceCeil(2.2), 2.5);
      expect(niceCeil(0), 1);
      final f = floatingRange([60, 62.5, 70]);
      expect(f.lo, greaterThan(0));
      expect(f.lo, lessThan(60));
      expect(f.hi, greaterThanOrEqualTo(70));
      expect(floatingRange([50, 50]).lo, lessThan(50));
      final r = paddedRange([76.1, 79.4]);
      expect(r.lo, lessThan(76.1));
      expect(r.hi, greaterThan(79.4));
      expect(slotAt(0, 300, 10), 0);
      expect(slotAt(299, 300, 10), 9);
      expect(slotAt(500, 300, 10), 9);
      expect(slotAt(10, 300, 0), -1);
      expect(compactNumber(12500), '13k');
      expect(compactNumber(1250), '1.3k');
      expect(compactNumber(950), '950');
      expect(clockText(330), '5:30');
      expect(minutesText(75), '1h 15m');
    });
  });

  group('whole model', () {
    test('demo data builds every graph', () {
      final m = buildProgressModel(demoProgressData(), progressNow);
      expect(m.sessions.map((s) => s.name), contains('Push Day'));
      // 0.9.2: ranked by amount of data (ties: the most recent first).
      final n = [for (final s in m.sessions) s.points.length];
      expect(n, [...n]..sort((a, b) => b.compareTo(a)));
      expect(m.exercises.first.name, 'Bench Press'); // Push + Upper: the most entries
      expect(m.calendar.streak, greaterThan(0));
      expect(m.hasNutrition, isTrue);
      expect(m.nutritionWeek.length, 7);
      expect(m.kcalGoal, 2200);
    });

    test('2,000 workouts build fast enough', () {
      final ws = <Workout>[];
      for (var i = 0; i < 2000; i++) {
        final d = DateTime(2021, 1, 1).add(Duration(days: i));
        ws.add(
          _done(
            localDate(d),
            minutes: 40 + i % 30,
            session: [push, pull, legs][i % 3],
            ex: [
              Exercise(name: 'Bench Press', setList: [SetEntry(reps: 8, weightKg: 60.0 + i % 20)]),
              Exercise(name: 'Squat', setList: [SetEntry(reps: 5, weightKg: 100.0 + i % 15)]),
            ],
          ),
        );
      }
      final data = ProgressData(sessions: ws, food: demoFood());
      final sw = Stopwatch()..start();
      final m = buildProgressModel(data, DateTime(2026, 6, 25, 12));
      sw.stop();
      expect(m.sessions.fold(0, (a, s) => a + s.points.length), 2000);
      expect(m.exercises.firstWhere((e) => e.name == 'Squat').points.length, 2000);
      expect(sw.elapsedMilliseconds, lessThan(10000));
    });
  });
}
