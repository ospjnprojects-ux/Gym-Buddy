import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gymbuddy/api.dart';
import 'package:gymbuddy/db.dart';
import 'package:gymbuddy/edge_swipe.dart';
import 'package:gymbuddy/gym.dart';
import 'package:gymbuddy/gyms_screen.dart';
import 'package:gymbuddy/past_session_screen.dart';
import 'package:gymbuddy/progress.dart';
import 'package:gymbuddy/progress_screen.dart';
import 'package:gymbuddy/session_screen.dart';
import 'package:gymbuddy/streaks.dart';
import 'package:gymbuddy/update_ui.dart';
import 'package:gymbuddy/updater.dart';
import 'package:gymbuddy/version_policy.dart';
import 'package:gymbuddy/workout_db.dart';
import 'package:gymbuddy/workout_model.dart';
import 'package:gymbuddy/workout_sheet.dart';
import 'package:gymbuddy/workout_widgets.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'test_support.dart';
import 'today_fakes.dart';

final _gym = Gym(id: 'g1', name: 'Iron Temple', lat: 28.6139, lon: 77.2090);

/// A finished session on [date] ("YYYY-MM-DD"), entered after the fact.
Workout _past(
  String date, {
  int start = 18 * 60,
  int minutes = 45,
  bool gym = true,
  List<Exercise>? ex,
}) => pastSession(
  name: 'S $date',
  date: DateTime.parse(date),
  startMinute: start,
  endMinute: (start + minutes) % (24 * 60),
  gym: gym ? _gym : null,
  exercises: ex,
);

void _close(LatLon? p, double lat, double lon) {
  expect(p, isNotNull);
  expect(p!.lat, closeTo(lat, 1e-4));
  expect(p.lon, closeTo(lon, 1e-4));
}

String _tmp(String n) =>
    '${Directory.systemTemp.path}/gymbuddy_${n}_${DateTime.now().microsecondsSinceEpoch}.db';

void main() {
  group('gym coordinate parser', () {
    test('plain, hemisphere, DMS formats', () {
      _close(parseCoordinates('28.6139, 77.2090'), 28.6139, 77.2090);
      _close(parseCoordinates('  28.6139 77.2090 '), 28.6139, 77.2090);
      _close(parseCoordinates('-33.8688,151.2093'), -33.8688, 151.2093);
      _close(parseCoordinates('28.6139° N, 77.2090° E'), 28.6139, 77.2090);
      _close(parseCoordinates('28.6139N 77.2090E'), 28.6139, 77.2090);
      _close(parseCoordinates('N 28.6139, E 77.2090'), 28.6139, 77.2090);
      _close(parseCoordinates('33.8688° S, 151.2093° E'), -33.8688, 151.2093);
      _close(parseCoordinates('40.7128 N 74.0060 W'), 40.7128, -74.0060);
      _close(parseCoordinates('77.2090° E, 28.6139° N'), 28.6139, 77.2090); // lon first
      _close(parseCoordinates('28°36\'50"N 77°12\'32"E'), 28.613889, 77.208889);
      _close(parseCoordinates('geo:28.6,77.2'), 28.6, 77.2);
    });

    test('Google Maps URLs', () {
      _close(parseCoordinates('https://www.google.com/maps/@28.6139,77.2090,15z'), 28.6139, 77.209);
      _close(
        parseCoordinates(
          'https://www.google.com/maps/place/India+Gate/@28.61,77.22,17z/data=!3m1!4b1!4m6'
          '!3m5!1s0x0:0x0!8m2!3d28.6129!4d77.2295',
        ),
        28.6129, // the place pin wins over the map centre
        77.2295,
      );
      _close(parseCoordinates('https://maps.google.com/?q=28.6139,77.2090'), 28.6139, 77.209);
      _close(
        parseCoordinates('https://www.google.com/maps/search/?api=1&query=28.6139%2C77.2090'),
        28.6139,
        77.209,
      );
      _close(
        parseCoordinates('https://maps.google.com/maps?ll=28.6139,77.2090&z=15'),
        28.6139,
        77.209,
      );
      _close(parseCoordinates('https://maps.google.com/?q=-33.86,+151.21'), -33.86, 151.21);
    });

    test('bad input is rejected', () {
      for (final bad in [
        '',
        'hello',
        '28.6139',
        '1, 2, 3',
        '91, 10',
        '28.6, 181',
        '-28.6 S, 77.2',
        'N 28.6 N 77.2',
        '28.6 E 77.2 E',
        '28°61\'0"N 77°0\'0"E',
        'gym at 28.6, 77.2',
        'https://maps.app.goo.gl/AbC123',
        'https://www.google.com/maps/@91,10,15z',
      ]) {
        expect(parseCoordinates(bad), isNull, reason: bad);
      }
    });

    test('distance, radius and at-gym on start', () {
      expect(distanceM(28.6139, 77.2090, 28.6139, 77.2090), 0);
      expect(distanceM(0, 0, 0, 1), closeTo(111195, 50));
      expect(gymAt([_gym], 28.6148, 77.2090), _gym); // ~100 m
      expect(gymAt([_gym], 28.6239, 77.2090), isNull); // ~1.1 km

      final w = Workout.plan(name: 'Legs');
      w.applyStartFix(28.6148, 77.2090, [_gym]);
      expect((w.atGym, w.gymId, w.gymName), (true, 'g1', 'Iron Temple'));
      final far = Workout.plan(gym: _gym)..applyStartFix(28.70, 77.30, [_gym]);
      expect(far.atGym, isFalse);
      expect(far.gymId, 'g1'); // the plan's gym stays
    });
  });

  group('streak engine', () {
    const rules = StreakRules();
    final today = DateTime(2026, 10, 6, 12);

    test('consecutive days; one or two off days in a row keep it, three break', () {
      final s = [
        for (final d in ['01', '02', '04', '05']) _past('2026-10-$d'),
      ];
      final r = computeStreaks(s, rules, today: today);
      expect((r.current, r.best), (4, 4));
      expect(r.lastDay, DateTime.utc(2026, 10, 5));
      // Two off days in a row (3rd, 4th) are still fine ...
      final two = [
        for (final d in ['01', '02', '05', '06']) _past('2026-10-$d'),
      ];
      expect(computeStreaks(two, rules, today: today).current, 4);
      // ... three in a row (2nd, 3rd, 4th) break it.
      final b = [
        for (final d in ['01', '05', '06']) _past('2026-10-$d'),
      ];
      expect(computeStreaks(b, rules, today: today).current, 2);
      expect(computeStreaks(b, rules, today: today).best, 2);
      // Break after one off day.
      expect(computeStreaks(s, const StreakRules(restDays: 0), today: today).best, 2);
    });

    test('today not trained yet keeps it; too long ago ends it', () {
      final s = [_past('2026-10-03'), _past('2026-10-04')];
      expect(computeStreaks(s, rules, today: DateTime(2026, 10, 6)).current, 2);
      expect(computeStreaks(s, rules, today: DateTime(2026, 10, 7)).current, 2);
      expect(computeStreaks(s, rules, today: DateTime(2026, 10, 8)).current, 0);
      expect(computeStreaks(s, rules, today: DateTime(2026, 10, 8)).best, 2);
      expect(computeStreaks(s, const StreakRules(restDays: 0), today: today).current, 0);
      expect(computeStreaks(<Workout>[], rules, today: today), (
        current: 0,
        best: 0,
        lastDay: null,
      ));
    });

    test('minimum minutes, at-gym rule, status, deleted, future days', () {
      final t = DateTime(2026, 10, 6, 20);
      expect(computeStreaks([_past('2026-10-06', minutes: 15)], rules, today: t).current, 0);
      expect(computeStreaks([_past('2026-10-06', minutes: 20)], rules, today: t).current, 1);
      expect(
        computeStreaks(
          [_past('2026-10-06', minutes: 15)],
          const StreakRules(minMinutes: 10),
          today: t,
        ).current,
        1,
      );
      expect(computeStreaks([_past('2026-10-06', gym: false)], rules, today: t).current, 0);
      final running = Workout.plan(gym: _gym, now: DateTime(2026, 10, 6, 7))
        ..begin(DateTime(2026, 10, 6, 7));
      running.atGym = true;
      expect(computeStreaks([running], rules, today: t).current, 0); // not finished
      expect(computeStreaks([_past('2026-10-06')..deleted = true], rules, today: t).current, 0);
      expect(computeStreaks([_past('2026-10-08')], rules, today: t).current, 0); // future
      // Two sessions on one day count once.
      final two = [_past('2026-10-05'), _past('2026-10-05', start: 7 * 60), _past('2026-10-06')];
      expect(computeStreaks(two, rules, today: t).current, 2);
    });

    test('midnight: a session across midnight counts for the day it started', () {
      final late = _past('2026-10-04', start: 23 * 60 + 30, minutes: 60); // 23:30 -> 00:30
      expect(late.date, '2026-10-04');
      expect(late.elapsed(), const Duration(hours: 1));
      expect(DateTime.parse(late.endAt!).toLocal().day, 5);
      const strict = StreakRules(restDays: 0);
      expect(computeStreaks([late], strict, today: DateTime(2026, 10, 5, 23, 59)).current, 1);
      expect(computeStreaks([late], strict, today: DateTime(2026, 10, 6, 0, 1)).current, 0);
      final s = [late, _past('2026-10-05', start: 7 * 60)];
      expect(computeStreaks(s, strict, today: DateTime(2026, 10, 5, 9)).current, 2);
    });

    test('settings persist (defaults break after 3 off days, 20 min)', () async {
      SharedPreferences.setMockInitialValues({});
      final d = await StreakRules.load();
      expect((d.breakAfterOffDays, d.minMinutes), (3, 20));
      await d.copyWith(breakAfterOffDays: 5, minMinutes: 30).save();
      final l = await StreakRules.load();
      expect((l.breakAfterOffDays, l.minMinutes), (5, 30));
    });
  });

  group('past sessions', () {
    test('done, manual, at the gym only with a saved gym; end before start = next day', () {
      final w = _past('2026-10-05', start: 7 * 60, minutes: 75);
      expect((w.status, w.manual, w.atGym), (statusDone, true, true));
      expect((w.date, w.day), ('2026-10-05', 'Monday'));
      expect(formatSpan(w.elapsed()), '1h 15m');
      expect(_past('2026-10-05', gym: false).atGym, isFalse);
      expect(
        pastSpan(const TimeOfDay(hour: 23, minute: 0), const TimeOfDay(hour: 1, minute: 0)),
        const Duration(hours: 2),
      );
      expect(
        pastSpan(const TimeOfDay(hour: 7, minute: 0), const TimeOfDay(hour: 8, minute: 30)),
        const Duration(minutes: 90),
      );
    });
  });

  group('calendar and totals', () {
    test('month grid is Monday-first with whole weeks', () {
      final oct = monthGrid(2026, 10); // Oct 1 2026 = Thursday
      expect(oct.length, 35);
      expect(oct.take(3), everyElement(isNull));
      expect(oct[3], DateTime(2026, 10, 1));
      expect(oct[33], DateTime(2026, 10, 31));
      expect(oct.last, isNull);
      final feb = monthGrid(2027, 2); // starts on a Monday, 28 days
      expect(feb.length, 28);
      expect(feb.first, DateTime(2027, 2, 1));
      expect(monthGrid(2026, 3).length, 42); // Sunday 1st, 31 days -> 6 rows
      expect(monthAt(-1, DateTime(2026, 1, 15)), DateTime(2025, 12));
      expect(monthAt(0, DateTime(2026, 10, 31)), DateTime(2026, 10));
    });

    test('done sessions map to their day; planned do not', () {
      final m = sessionsByDay([
        _past('2026-10-05'),
        _past('2026-10-05', start: 6 * 60),
        _past('2026-10-01'),
        Workout.plan(day: DateTime(2026, 10, 2)),
      ]);
      expect(m.keys.toSet(), {'2026-10-05', '2026-10-01'});
      expect(m['2026-10-05'], hasLength(2));
      expect(m['2026-10-05']!.first.startAt!.compareTo(m['2026-10-05']!.last.startAt!), 1);
    });

    test('hours all / month / week, sessions, active days, volume and distance', () {
      final s = [
        _past('2026-09-20', minutes: 60), // last month
        _past('2026-10-01', minutes: 30), // this month, last week
        _past(
          '2026-10-05',
          minutes: 90,
          ex: [Exercise(name: 'Bench', weightKg: 50, reps: 10, sets: 2)],
        ),
        _past(
          '2026-10-05',
          start: 7 * 60,
          minutes: 30,
          ex: [Exercise(type: typeCardio, cardio: Cardio(distanceKm: 5.5, durationS: 1800))],
        ),
      ];
      final t = computeTotals(s, DateTime(2026, 10, 6, 12));
      expect(t.all, const Duration(minutes: 210));
      expect(t.month, const Duration(minutes: 150));
      expect(t.week, const Duration(minutes: 120));
      expect((t.sessions, t.activeDays), (4, 3));
      expect(t.volume, 1000);
      expect(t.cardioKm, 5.5);
      expect(formatHours(const Duration(minutes: 90)), '1.5 h');
      expect(formatHours(const Duration(hours: 2)), '2 h');
    });
  });

  group('cardio', () {
    test('any two of speed / distance / time compute the third', () {
      final c = Cardio();
      final l = CardioLink();
      l.set(c, CardioField.speed, 10);
      expect(c.durationS, isNull);
      l.set(c, CardioField.distance, 5);
      expect(c.durationS, 1800); // 5 km at 10 km/h
      l.set(c, CardioField.time, 2400); // now distance + time -> speed
      expect(c.speedKmh, 7.5);
      expect(c.distanceKm, 5);
      l.set(c, CardioField.speed, 12); // time + speed -> distance
      expect(c.distanceKm, 8);
      l.set(c, CardioField.distance, null); // a derived field comes back from the other two
      expect(c.distanceKm, 8);
      l.set(c, CardioField.time, null); // only one entered value left: nothing recomputed
      expect((c.durationS, c.speedKmh, c.distanceKm), (null, 12.0, 8.0));
      // Seeded from an existing entry: distance + time are the entered pair.
      final e = Cardio(distanceKm: 10, durationS: 3600, speedKmh: 10);
      CardioLink(e).set(e, CardioField.time, 3000);
      expect(e.speedKmh, 12);
      expect(Cardio(distanceKm: 5, durationS: 1500).paceSPerKm, 300);
      expect(formatPace(346), '5:46 /km');
      expect(formatClock(3725), '1:02:05');
    });

    test('JSON: no set_list or weights; old category rows derive the type', () {
      final e = Exercise(
        name: 'Running',
        type: typeCardio,
        cardio: Cardio(
          activity: 'Running',
          incline: 2,
          speedKmh: 10.4,
          distanceKm: 5.2,
          durationS: 1800,
        ),
      );
      final j = e.toJson();
      expect(j.containsKey('set_list'), isFalse);
      expect((j['weight_kg'], j['type']), (null, 'cardio'));
      expect(j['cardio'], {
        'activity': 'Running',
        'incline': 2.0,
        'speed_kmh': 10.4,
        'distance_km': 5.2,
        'duration_s': 1800,
      });
      expect(e.volume, 0);
      expect(e.summary, 'Running - 5.2 km - 30:00 - 10.4 km/h - 2% incline');
      final back = Exercise.fromJson(j);
      expect(back.toJson(), j);
      final old = Exercise.fromJson({
        'name': 'Cycling',
        'category': 'cardio',
        'reps': 1,
        'sets': 1,
      });
      expect(old.isCardio, isTrue);
      expect(old.cardio.activity, 'Cycling');
      expect(Exercise.fromJson({'name': 'Bench', 'reps': 5, 'sets': 3}).type, typeStrength);
      expect(Cardio.fromJson({'speed_kmh': -3, 'distance_km': 'x', 'duration_s': 60}).toJson(), {
        'activity': 'Other',
        'incline': null,
        'speed_kmh': null,
        'distance_km': null,
        'duration_s': 60,
      });
      expect(mostUsedActivities({'Rowing': 3, 'Walking': 1}).take(3), [
        'Rowing',
        'Walking',
        'Running',
      ]);
    });

    test('progress per activity: distance, pace, longest', () {
      Exercise run(double km, int s) => Exercise(
        type: typeCardio,
        cardio: Cardio(activity: 'Running', distanceKm: km, durationS: s),
      );
      final p = computeProgress([
        _past('2026-10-01', ex: [run(5, 1800)]),
        _past('2026-10-03', ex: [run(8, 2640)]),
      ]).single;
      expect((p.cardio, p.name, p.totalKm, p.longestKm), (true, 'Running', 13.0, 8.0));
      expect(p.bestPace, 330);
      expect(p.series, [5, 8]);
    });
  });

  group('done ticks', () {
    test('count, repeat inserts a fresh copy below, JSON keeps the tick', () {
      final l = [Exercise(name: 'Bench', done: true), Exercise(name: 'Row')];
      expect(doneCount(l), (done: 1, total: 2));
      final c = repeatExercise(l, 0);
      expect(l.map((e) => e.name), ['Bench', 'Bench', 'Row']);
      expect(l[1], same(c));
      expect((c.done, c.id == l[0].id), (false, false));
      expect(Exercise.fromJson(l[0].toJson()).done, isTrue);
      expect(l[0].copy().done, isTrue); // edit sheet keeps the tick
      expect(l[0].fresh().done, isFalse); // duplicate / repeat / from routine
      final r = Routine(
        name: 'Push',
        exercises: [Exercise(name: 'Dips', done: true)],
      );
      expect(Workout.plan(routine: r).exercises.single.done, isFalse);
    });

    testWidgets('0.12.0: no ticks; done sets complete it, Repeat adds an open copy, a tap on a done set reopens', (
      tester,
    ) async {
      final items = [Exercise(name: 'Bench', reps: 8, sets: 1), Exercise(name: 'Row')];
      final w = Workout.plan(now: DateTime(2026, 10, 20, 18))
        ..exercises = items
        ..begin(DateTime(2026, 10, 20, 18));
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ExerciseList(
              items: items,
              save: () async {},
              run: SessionRun(workout: w, clock: () => DateTime(2026, 10, 20, 18, 2)),
            ),
          ),
        ),
      );
      expect(find.byKey(ValueKey('tick-${items[0].id}')), findsNothing);
      await tester.tap(find.byKey(ValueKey('exercise-${items[0].id}')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(ValueKey('done-set-${items[0].id}')));
      await tester.pumpAndSettle();
      expect(items[0].done, isTrue);
      expect(find.byKey(ValueKey('complete-${items[0].id}')), findsOneWidget);
      // The next unfinished one opened; open Bench again for Repeat / undo.
      await tester.tap(find.byKey(ValueKey('exercise-${items[0].id}')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(ValueKey('repeat-${items[0].id}')));
      await tester.pumpAndSettle();
      expect(items, hasLength(3));
      expect((items[1].name, items[1].done), ('Bench', false));
      await tester.tap(find.byKey(ValueKey('set-row-${items[0].id}-0'))); // undo reopens
      await tester.pumpAndSettle();
      expect(items[0].done, isFalse);
    });
  });

  group('edge swipe filter', () {
    test('32 dp from either edge', () {
      expect(startsAtScreenEdge(10, 400), isTrue);
      expect(startsAtScreenEdge(31.9, 400), isTrue);
      expect(startsAtScreenEdge(32, 400), isFalse);
      expect(startsAtScreenEdge(200, 400), isFalse);
      expect(startsAtScreenEdge(380, 400), isTrue);
    });

    testWidgets('a card swipe that starts at the edge does nothing', (tester) async {
      final items = [Exercise(name: 'Bench')];
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ExerciseList(items: items, save: () async {}),
          ),
        ),
      );
      final y = tester.getCenter(find.textContaining('1. Bench')).dy;
      await tester.dragFrom(Offset(6, y), const Offset(500, 0));
      await tester.pumpAndSettle();
      expect(items, hasLength(1)); // back gesture zone: ignored
      await tester.dragFrom(Offset(120, y), const Offset(500, 0));
      await tester.pumpAndSettle();
      expect(items, hasLength(2)); // inside: duplicates
    });
  });

  group('version policy', () {
    test('cumulative notes: every release newer than the installed build', () {
      final u = UpdateInfo.fromJson({
        'version': '0.5.0',
        'build': 8,
        'min_build': 7,
        'major': ['Progress'],
        'history': [
          {
            'version': '0.5.0',
            'build': 8,
            'major': ['Progress'],
            'minor': [],
          },
          {
            'version': '0.4.1',
            'build': 7,
            'major': ['Per-set weights'],
            'minor': ['Fix'],
          },
          {
            'version': '0.4.0',
            'build': 6,
            'major': ['Plan, slide, done'],
            'minor': [],
          },
          'junk',
          {'version': 'x', 'build': 'bad'},
        ],
      });
      expect(u.minBuild, 7);
      expect(u.history, hasLength(3));
      expect(u.releasesSince(6).map((r) => r.build), [8, 7]);
      expect(u.releasesSince(5).map((r) => r.build), [8, 7, 6]);
      expect(u.releasesSince(7).single.version, '0.5.0');
      final noHistory = UpdateInfo.fromJson({
        'version': '0.5.0',
        'build': 8,
        'major': ['A'],
      });
      expect(noHistory.minBuild, 1);
      expect(noHistory.releasesSince(3).single.major, ['A']);
    });

    testWidgets('update details list each skipped release, newest first', (tester) async {
      final u = UpdateInfo.fromJson({
        'version': '0.5.0',
        'build': 8,
        'history': [
          {
            'version': '0.5.0',
            'build': 8,
            'major': ['Calendar'],
            'minor': [],
          },
          {
            'version': '0.4.1',
            'build': 7,
            'major': ['Per-set weights'],
            'minor': [],
          },
        ],
      });
      await tester.pumpWidget(MaterialApp(home: Scaffold(body: UpdateDetails(u, installed: 6))));
      expect(find.text('v0.5.0 (build 8)'), findsOneWidget);
      expect(find.text('v0.4.1 (build 7)'), findsOneWidget);
      expect(
        tester.getTopLeft(find.text('Calendar')).dy,
        lessThan(tester.getTopLeft(find.text('Per-set weights')).dy),
      );
    });

    test('426 handling: parse, block (persisted), sync disabled, cleared by an update', () async {
      expect(updateRequiredMinBuild(426, '{"error":"update_required","min_build":7}'), 7);
      expect(updateRequiredMinBuild(426, 'not json'), 0);
      expect(updateRequiredMinBuild(200, '{"min_build":7}'), isNull);
      expect(updateRequiredMinBuild(401, ''), isNull);

      SharedPreferences.setMockInitialValues({});
      await VersionGate.block(7, 6);
      expect(VersionGate.required.value, 7);
      await expectLater(Api.sync(), throwsA(isA<UpdateRequired>())); // no network, no data touched
      VersionGate.required.value = null;
      await VersionGate.restore(6); // restart, still old
      expect(VersionGate.required.value, 7);
      await VersionGate.restore(8); // updated
      expect(VersionGate.required.value, isNull);
      expect((await SharedPreferences.getInstance()).getInt('required_min_build'), isNull);
      await VersionGate.block(0, 8); // 426 without min_build: any newer build
      expect(VersionGate.required.value, 9);
      VersionGate.required.value = null;
    });

    testWidgets('426 screen blocks with Update now', (tester) async {
      await tester.pumpWidget(const MaterialApp(home: UpdateRequiredScreen()));
      expect(find.text('Update required'), findsOneWidget);
      expect(find.text('Update now'), findsOneWidget);
      expect(find.textContaining('workouts are safe'), findsOneWidget);
    });
  });

  group('data', () {
    test('new workout fields and unknown keys survive JSON and DB rows', () {
      final j = <String, dynamic>{
        'id': 'w1',
        'date': '2026-10-05',
        'day': 'Monday',
        'status': 'done',
        'start_at': '2026-10-05T07:00:00Z',
        'end_at': '2026-10-05T08:00:00Z',
        'updated_at': '2026-10-05T08:00:00Z',
        'estimated_min': 75,
        'gym_id': 'g1',
        'gym_name': 'Iron Temple',
        'gym_lat': 28.6,
        'gym_lon': 77.2,
        'at_gym': true,
        'manual': false,
        'mood': 'great', // from a newer app
        'exercises': [
          {'id': 'e1', 'name': 'Bench', 'reps': 5, 'sets': 1, 'rpe': 8},
        ],
      };
      final w = Workout.fromJson(j);
      expect((w.estimatedMin, w.gymName, w.atGym, w.manual), (75, 'Iron Temple', true, false));
      expect(w.estimate, const Duration(minutes: 75));
      expect(w.toJson()['mood'], 'great');
      expect((w.toJson()['exercises'] as List).single['rpe'], 8);
      final row = w.toRow();
      expect(row.containsKey('mood'), isFalse); // kept in the "extra" column
      final back = Workout.fromRow(row);
      expect(back.toJson(), w.toJson());
      expect(back.extra, {'mood': 'great'});
      // Old JSON: defaults.
      final old = Workout.fromJson({'id': 'a', 'date': '', 'day': '', 'updated_at': ''});
      expect((old.estimatedMin, old.gymId, old.atGym, old.manual), (null, null, false, false));
    });

    test('time bar fills against the estimate when there is one', () {
      expect(
        timeBarFill(const Duration(minutes: 30), Duration.zero, const Duration(minutes: 45)),
        closeTo(0.667, 0.001),
      );
      expect(timeBarFill(const Duration(minutes: 30), Duration.zero), 0.5);
      expect(
        timeBarFill(const Duration(minutes: 90), Duration.zero, const Duration(minutes: 45)),
        1.0,
      );
      final w = Workout.plan(estimatedMin: 120, now: DateTime(2026, 10, 6, 7))
        ..begin(DateTime(2026, 10, 6, 7));
      expect(timeBarState(w, now: DateTime(2026, 10, 6, 8)).fill, 0.5);
      expect(defaultEstimateMin([]), 60);
      final r = Routine(name: 'Legs');
      final hist = [
        _past('2026-10-01', minutes: 50)..routineId = r.id,
        _past('2026-10-02', minutes: 92),
      ];
      expect(defaultEstimateMin(hist, r), 50); // the routine's typical length
      expect(defaultEstimateMin(hist), 70); // (50 + 92) / 2 = 71 -> 70
    });
  });

  group('migrations', () {
    setUpAll(() {
      sqfliteFfiInit();
      databaseFactory = databaseFactoryFfi;
    });

    test('v2 -> v5 jumps straight to the current schema', () async {
      final file = _tmp('v2to5');
      final v2 = await openDatabase(
        file,
        version: 2,
        onCreate: (db, _) async {
          await db.execute(
            '''CREATE TABLE notes(id TEXT PRIMARY KEY, title TEXT NOT NULL DEFAULT '',
          body TEXT NOT NULL DEFAULT '', updated_at TEXT NOT NULL,
          deleted INTEGER NOT NULL DEFAULT 0, dirty INTEGER NOT NULL DEFAULT 1)''',
          );
          await db.execute('''CREATE TABLE workouts(id TEXT PRIMARY KEY, date TEXT NOT NULL,
          day TEXT NOT NULL, start_at TEXT NOT NULL, end_at TEXT,
          start_lat REAL, start_lon REAL, end_lat REAL, end_lon REAL,
          exercises TEXT NOT NULL DEFAULT '[]', updated_at TEXT NOT NULL,
          deleted INTEGER NOT NULL DEFAULT 0, dirty INTEGER NOT NULL DEFAULT 1)''');
        },
      );
      await v2.insert('workouts', {
        'id': 'w1',
        'date': '2026-10-01',
        'day': 'Thursday',
        'start_at': '2026-10-01T06:00:00Z',
        'end_at': '2026-10-01T07:00:00Z',
        'exercises': '[{"id":"e","name":"Squat","reps":5,"sets":3,"weight_kg":80}]',
        'updated_at': '2026-10-01T07:00:00Z',
        'dirty': 0,
      });
      await v2.close();

      final db = await openGymDb(file);
      expect(await db.getVersion(), dbVersion);
      final r = (await db.query('workouts')).single;
      expect((r['status'], r['at_gym'], r['manual'], r['extra']), ('done', 0, 0, '{}'));
      final w = Workout.fromRow(r);
      expect(w.exercises.single.setList, hasLength(3));
      expect(w.exercises.single.type, typeStrength);
      expect(await db.query('gyms'), isEmpty);
      await db.insert('gyms', {..._gym.toRow(), 'user_id': 'u'});
      expect(Gym.fromRow((await db.query('gyms')).single).name, 'Iron Temple');
      expect(await claimUnowned(db, 'u1'), 1); // the workout (the gym already had an owner)
      await db.close();
      await File(file).delete();
    });

    test('v4 -> v5 adds the columns and the gyms table, keeps rows', () async {
      final file = _tmp('v4to5');
      const owner = "user_id TEXT NOT NULL DEFAULT '', id TEXT NOT NULL";
      const tail = '''updated_at TEXT NOT NULL, deleted INTEGER NOT NULL DEFAULT 0,
        dirty INTEGER NOT NULL DEFAULT 1, PRIMARY KEY(user_id, id)''';
      final v4 = await openDatabase(
        file,
        version: 4,
        onCreate: (db, _) async {
          await db.execute(
            "CREATE TABLE notes($owner, title TEXT NOT NULL DEFAULT '', body TEXT NOT NULL DEFAULT '', $tail)",
          );
          await db.execute(
            "CREATE TABLE workouts($owner, name TEXT NOT NULL DEFAULT '', routine_id TEXT, "
            "date TEXT NOT NULL, day TEXT NOT NULL, status TEXT NOT NULL DEFAULT '', "
            'start_at TEXT, end_at TEXT, start_lat REAL, start_lon REAL, end_lat REAL, '
            "end_lon REAL, exercises TEXT NOT NULL DEFAULT '[]', $tail)",
          );
          await db.execute(
            "CREATE TABLE routines($owner, name TEXT NOT NULL DEFAULT '', "
            "exercises TEXT NOT NULL DEFAULT '[]', $tail)",
          );
        },
      );
      await v4.insert('workouts', {
        'user_id': 'u1',
        'id': 'p',
        'name': 'Planned',
        'date': '2026-10-07',
        'day': 'Wednesday',
        'status': 'planned',
        'updated_at': '2026-10-05T07:00:00Z',
      });
      await v4.close();

      final db = await openGymDb(file);
      expect(await db.getVersion(), dbVersion);
      final r = (await db.query('workouts')).single;
      expect((r['name'], r['status'], r['user_id']), ('Planned', 'planned', 'u1'));
      expect((r['estimated_min'], r['gym_id'], r['at_gym'], r['extra']), (null, null, 0, '{}'));
      final w = Workout.fromRow(r)
        ..estimatedMin = 60
        ..atGym = true
        ..extra = {'future': 1};
      await db.insert('workouts', {
        ...w.toRow(),
        'user_id': 'u1',
      }, conflictAlgorithm: ConflictAlgorithm.replace);
      final back = Workout.fromRow((await db.query('workouts')).single);
      expect((back.estimatedMin, back.atGym, back.extra['future']), (60, true, 1));
      expect(await db.query('gyms'), isEmpty);
      await db.close();
      await File(file).delete();
    });

    test('gyms sync plumbing: scoped, dirty, last-write-wins', () async {
      await databaseFactory.deleteDatabase('${await getDatabasesPath()}/gymbuddy.db');
      Scope.uid = 'alice';
      await GymDb.instance.save(Gym(name: 'Home gym', lat: 1, lon: 2));
      expect((await GymDb.instance.dirty()).single.name, 'Home gym');
      Scope.uid = 'bob';
      expect(await GymDb.instance.all(), isEmpty);
      Scope.uid = 'alice';
      final g = (await GymDb.instance.all()).single;
      await GymDb.instance.markClean([g]);
      expect(await GymDb.instance.dirty(), isEmpty);
      final remote = Gym.fromJson({
        ...g.toJson(),
        'name': 'Renamed',
        'updated_at': '2099-01-01T00:00:00Z',
      });
      expect(await GymDb.instance.applyRemote([remote]), 1);
      expect((await GymDb.instance.all()).single.name, 'Renamed');
      await GymDb.instance.softDelete((await GymDb.instance.all()).single);
      expect(await GymDb.instance.all(), isEmpty);
    });
  });

  group('screens', () {
    testWidgets('exercise sheet: Cardio type with activity chips and linked fields', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(1080, 2600);
      tester.view.devicePixelRatio = 2.5;
      addTearDown(tester.view.reset);
      Exercise? saved;
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => Scaffold(
              body: TextButton(
                // 0.8.0: a NEW exercise goes through the creation flow; the
                // sheet edits one (here a blank prefilled item).
                onPressed: () async => saved = await showExerciseSheet(
                  context,
                  prefill: Exercise(),
                  suggestions: Suggestions.empty,
                  machines: const [],
                ),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      expect(find.text('Strength'), findsOneWidget);
      await tester.tap(find.text('Cardio'));
      await tester.pumpAndSettle();
      for (final l in [
        'Running',
        'Cycling',
        'Stair climber',
        'Incline',
        'Speed',
        'Distance',
        'Time',
      ]) {
        expect(find.text(l), findsWidgets, reason: l);
      }
      expect(find.text('Sets'), findsNothing); // no set strip / weights
      await tester.tap(find.text('Cycling'));
      await tester.pumpAndSettle();
      final save = find.text('Save  Cycling');
      await tester.ensureVisible(save);
      await tester.pumpAndSettle();
      await tester.tap(save);
      await tester.pumpAndSettle();
      expect(saved!.isCardio, isTrue);
      expect((saved!.name, saved!.cardio.activity), ('Cycling', 'Cycling'));
      expect(saved!.toJson().containsKey('set_list'), isFalse);
    });

    testWidgets('gym editor parses pasted coordinates before saving', (tester) async {
      Gym? g;
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => Scaffold(
              body: TextButton(
                onPressed: () async => g = await showGymEditor(context),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      expect(find.text('Use my current location'), findsOneWidget);
      expect(find.text('Open Google Maps'), findsOneWidget);
      await tester.enterText(find.byType(TextField).first, 'Iron Temple');
      await tester.enterText(find.byKey(const ValueKey('gym-coords')), 'not a place');
      await tester.pump();
      expect(find.textContaining('Not recognised'), findsOneWidget);
      await tester.enterText(
        find.byKey(const ValueKey('gym-coords')),
        'https://www.google.com/maps/@28.6139,77.2090,15z',
      );
      await tester.pump();
      expect(find.textContaining('28.613900, 77.209000'), findsOneWidget);
      await tester.tap(find.text('Save gym'));
      await settleReal(tester, done: () => g != null); // the save goes through the real DB
      await tester.pumpAndSettle();
      expect((g!.name, g!.lat, g!.radiusM), ('Iron Temple', 28.6139, 150.0));
    });

    // 0.8.2 (ADDENDUM R): the stat cards are gone; the week row with the
    // flame, swipe down for the month, a day opens its sheet.
    testWidgets('progress: week row, flame, day sheet, month calendar', (tester) async {
      tester.view.physicalSize = const Size(1080, 2600);
      tester.view.devicePixelRatio = 2.5;
      addTearDown(tester.view.reset);
      final sessions = [_past('2026-10-04'), _past('2026-10-05')];
      await tester.pumpWidget(
        MaterialApp(
          home: ProgressScreen(
            now: DateTime(2026, 10, 6, 12),
            loader: () async => ProgressData(sessions: sessions, rules: const StreakRules(), gyms: 1),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('streak-week-row')), findsOneWidget);
      expect(
        find.descendant(of: find.byKey(const ValueKey('calendar-flame')), matching: find.text('2')),
        findsOneWidget,
      );
      expect(find.byKey(const ValueKey('stat-streak')), findsNothing);
      expect(find.text('total workout hours'), findsNothing);
      await tester.tap(find.byKey(const ValueKey('day-2026-10-05')));
      await tester.pumpAndSettle();
      expect(find.descendant(of: find.byType(BottomSheet), matching: find.text('S 2026-10-05')), findsOneWidget);
      await tester.tapAt(const Offset(10, 10)); // dismiss the sheet
      await tester.pumpAndSettle();
      // Swipe down on the week row: the month opens.
      await tester.drag(find.byKey(const ValueKey('streak-week-row')), const Offset(0, 80));
      await tester.pumpAndSettle();
      expect(find.text('October'), findsOneWidget);
      await tester.fling(find.byType(PageView), const Offset(300, 0), 1000);
      await tester.pumpAndSettle();
      expect(find.text('September'), findsOneWidget);
      // The handle folds it back to the week.
      await tester.tap(find.byKey(const ValueKey('calendar-handle')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('streak-week-row')), findsOneWidget);
    });

    testWidgets('past session screen: date, times, gym, exercises, save', (tester) async {
      tester.view.physicalSize = const Size(1080, 2600);
      tester.view.devicePixelRatio = 2.5;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(MaterialApp(home: PastSessionScreen(now: DateTime(2026, 10, 7, 14, 30))));
      await tester.pumpAndSettle();
      expect(find.text('Log a workout'), findsOneWidget);
      expect(find.text('Save workout'), findsOneWidget);
      expect(find.byKey(const ValueKey('past-start')), findsOneWidget);
      expect(find.byKey(const ValueKey('past-end')), findsOneWidget);
      expect(find.text('No location'), findsOneWidget);
      expect(find.text('Add exercise'), findsOneWidget);
      expect(find.text('1h 0m'), findsOneWidget);
      expect(find.textContaining('2026-10-07'), findsOneWidget);
    });

    testWidgets('past session screen just after midnight defaults to yesterday, ending the next day', (tester) async {
      tester.view.physicalSize = const Size(1080, 2600);
      tester.view.devicePixelRatio = 2.5;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(MaterialApp(home: PastSessionScreen(now: DateTime(2026, 10, 7, 0, 12))));
      await tester.pumpAndSettle();
      expect(find.textContaining('2026-10-06'), findsOneWidget);
      expect(find.textContaining('1h 0m'), findsOneWidget);
      expect(find.textContaining('ends the next day'), findsOneWidget);
    });
    testWidgets('Today hero shows the estimate and the gym of the plan', (tester) async {
      tester.view.physicalSize = const Size(1080, 2400);
      tester.view.devicePixelRatio = 2.5;
      addTearDown(tester.view.reset);
      final planned = Workout.plan(name: 'Legs', estimatedMin: 75, gym: _gym, now: fakeNow);
      await tester.pumpWidget(todayHarness(MemorySource(workouts: [planned])));
      await tester.pumpAndSettle();
      // 0.7.4: summary first (just the estimate); the gym is in the details.
      expect(find.text('~1h 15m'), findsOneWidget);
      expect(find.text('SLIDE TO START  >>>'), findsOneWidget);
      final gym = find.textContaining('Iron Temple', findRichText: true);
      expect(gym, findsNothing);
      await tester.tap(find.byKey(const ValueKey('hero-name')));
      await tester.pumpAndSettle();
      expect(gym, findsOneWidget);
    });

    testWidgets('log a workout for a given day starts on that day', (tester) async {
      tester.view.physicalSize = const Size(1080, 2600);
      tester.view.devicePixelRatio = 2.5;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(MaterialApp(home: PastSessionScreen(date: DateTime(2026, 10, 2))));
      await tester.pumpAndSettle();
      expect(find.textContaining('2026-10-02'), findsOneWidget);
    });

    testWidgets('done session shows estimated vs actual', (tester) async {
      final w = Workout.plan(estimatedMin: 60, now: DateTime(2026, 10, 6, 7))
        ..begin(DateTime(2026, 10, 6, 7))
        ..finish(DateTime(2026, 10, 6, 8, 15));
      await tester.pumpWidget(MaterialApp(home: SessionScreen(workout: w)));
      await tester.pump();
      expect(find.textContaining('Estimated 1h - actual 1h 15m'), findsOneWidget);
    });
  });
}
