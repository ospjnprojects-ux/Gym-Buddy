// 0.12.1 bug "the day streak is not incrementing": every way a workout is
// started must take the start GPS fix (at_gym), so a 20+ minute finished
// workout at a saved gym raises the streak. The Timeline's slide to start
// (planned / "Start later" workouts, the reminder's Start, variant starts)
// and "Start empty workout" never took one: their days only counted after an
// NFC check-in. Also: the day boundary, and the "why this day did not count"
// note in the Progress day details.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gymbuddy/progress_calendar.dart';
import 'package:gymbuddy/streaks.dart';
import 'package:gymbuddy/workout_model.dart';

import 'today_fakes.dart';

final _gym = Gym(id: 'g1', name: 'Iron Temple', lat: 52.0, lon: 4.0);
const _atGym = (lat: 52.0003, lon: 4.0002); // ~40 m from the gym
const _rules = StreakRules();

Future<MemorySource> _pump(WidgetTester tester, MemorySource src, List<Workout> opened) async {
  src
    ..gymList = [_gym]
    ..fixAt = _atGym;
  tester.view.physicalSize = const Size(1080, 2340);
  tester.view.devicePixelRatio = 2.625;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(todayHarness(src, openWorkout: (c, w) async => opened.add(w)));
  await tester.pumpAndSettle();
  return src;
}

Future<void> _frames(WidgetTester tester) async {
  for (var i = 0; i < 6; i++) {
    await tester.pump(const Duration(milliseconds: 100)); // running: pulses forever
  }
}

int _streak(MemorySource src, {DateTime? at}) =>
    computeStreaks(src.live, _rules, today: at ?? fakeNow, marks: src.marks).current;

/// The started workout is at the gym, and 25 minutes later Stop raises the
/// streak by one.
void _expectCounts(MemorySource src, Workout w, int before) {
  expect(w.isRunning, isTrue);
  expect(w.startLat, _atGym.lat, reason: 'the start GPS fix was taken');
  expect(w.atGym, isTrue, reason: 'started within the saved gym');
  expect(w.gymId, 'g1');
  w.finish(fakeNow.add(const Duration(minutes: 25)));
  expect(streakSession(w, _rules), isTrue);
  expect(w.date, fakeToday);
  expect(_streak(src, at: fakeNow.add(const Duration(minutes: 26))), before + 1);
}

void main() {
  group('every start path takes the start GPS fix (at_gym)', () {
    testWidgets('Timeline slide to start (a planned / Start later workout)', (tester) async {
      final opened = <Workout>[];
      final src = await _pump(tester, demoSource(), opened);
      final before = _streak(src);
      final thumb = find.descendant(
        of: find.byKey(const ValueKey('hero-slide')),
        matching: find.byKey(const ValueKey('slide-thumb')),
      );
      await tester.drag(thumb, const Offset(400, 0));
      await _frames(tester);
      expect(src.calls, contains('begin Push Day'));
      _expectCounts(src, opened.single, before);
    });

    testWidgets('the reminder\'s Start (startSuggested -> the planned workout)', (tester) async {
      final opened = <Workout>[];
      final src = await _pump(tester, demoSource(), opened);
      final before = _streak(src);
      await todayState(tester).startSuggested(null);
      await _frames(tester);
      _expectCounts(src, opened.single, before);
    });

    testWidgets('Start empty workout', (tester) async {
      final opened = <Workout>[];
      final src = await _pump(tester, MemorySource(), opened);
      await tester.tap(find.byKey(const ValueKey('add-today')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('add-startEmpty')));
      await _frames(tester);
      _expectCounts(src, opened.single, 0);
    });

    testWidgets('no GPS fix: the workout stays unverified (and the day says why)', (tester) async {
      final opened = <Workout>[];
      final src = await _pump(tester, demoSource(), opened);
      src.fixAt = null;
      await todayState(tester).startSuggested(null);
      await _frames(tester);
      final w = opened.single..finish(fakeNow.add(const Duration(minutes: 25)));
      expect(w.atGym, isFalse);
      expect(streakSession(w, _rules), isFalse);
      expect(streakMisses(w, _rules), ['not verified at a saved gym (no start location, no NFC check-in)']);
    });
  });

  group('streak rules on one workout', () {
    Workout done({required int minutes, bool atGym = true, double? lat, DateTime? start}) {
      final s = start ?? DateTime(2026, 10, 6, 18);
      return Workout.start(s, 'Push')
        ..atGym = atGym
        ..startLat = lat
        ..startLon = lat == null ? null : 4.0
        ..finish(s.add(Duration(minutes: minutes)));
    }

    test('20+ min at a saved gym counts; the reasons otherwise', () {
      expect(streakMisses(done(minutes: 20), _rules), isEmpty);
      expect(streakSession(done(minutes: 20), _rules), isTrue);
      expect(streakMisses(done(minutes: 14), _rules), ['lasted 14 min (needs 20)']);
      expect(streakMisses(done(minutes: 30, atGym: false), _rules), [
        'not verified at a saved gym (no start location, no NFC check-in)',
      ]);
      expect(streakMisses(done(minutes: 30, atGym: false, lat: 51.0), _rules), ['started outside every saved gym']);
      expect(streakMisses(done(minutes: 30, atGym: false), _rules.copyWith(gymRequired: false)), isEmpty);
      final running = Workout.start(DateTime(2026, 10, 6, 18), 'Run');
      expect(streakMisses(running, _rules), ['still running']);
    });

    test('dayStreakMisses: null when one workout counts or nothing finished', () {
      expect(dayStreakMisses([done(minutes: 10), done(minutes: 40)], _rules), isNull);
      expect(dayStreakMisses([Workout.start(DateTime(2026, 10, 6, 18), 'Run')], _rules), isNull);
      expect(dayStreakMisses(const [], _rules), isNull);
      expect(dayStreakMisses([done(minutes: 10)], _rules), ['Push: lasted 10 min (needs 20)']);
    });

    test('a workout across midnight counts for the day it began, also the morning after', () {
      final late = done(minutes: 45, start: DateTime(2026, 10, 6, 23, 50));
      expect(late.date, '2026-10-06');
      final before = done(minutes: 30, start: DateTime(2026, 10, 5, 18));
      final s = computeStreaks([before, late], _rules, today: DateTime(2026, 10, 7, 0, 40));
      expect(s.current, 2);
      expect(s.lastDay, DateTime.utc(2026, 10, 6));
      // The next evening (nothing yet today): still 2, today is pending.
      expect(computeStreaks([before, late], _rules, today: DateTime(2026, 10, 7, 21)).current, 2);
    });
  });

  group('Progress day details: why a day did not count', () {
    Future<void> open(WidgetTester tester, List<Workout> sessions) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (c) => TextButton(
                onPressed: () => showDaySheet(c, DateTime(2026, 10, 6), sessions, rules: _rules),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
    }

    Workout w({required int minutes, required bool atGym}) => Workout.start(DateTime(2026, 10, 6, 18), 'Push Day')
      ..atGym = atGym
      ..finish(DateTime(2026, 10, 6, 18, minutes));

    testWidgets('a short, unverified workout: the note says both', (tester) async {
      await open(tester, [w(minutes: 15, atGym: false)]);
      expect(find.byKey(const ValueKey('streak-miss')), findsOneWidget);
      expect(find.text('Did not count for the streak'), findsOneWidget);
      expect(
        find.text('Push Day: lasted 15 min (needs 20), not verified at a saved gym (no start location, no NFC check-in)'),
        findsOneWidget,
      );
      expect(find.textContaining('Settings > Streak'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('a counting day has no note', (tester) async {
      await open(tester, [w(minutes: 45, atGym: true)]);
      expect(find.byKey(const ValueKey('streak-miss')), findsNothing);
    });
  });
}
