// v0.7.2: a chosen session offers Start now / Start later / Already done -
// log it (quick log: times + gym). Clock is fixed (fakeNow = 6 Oct 2026 09:00).
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gymbuddy/sessions_library.dart' show SessionsLibraryScreen;
import 'package:gymbuddy/today/session_action_sheet.dart';
import 'package:gymbuddy/workout_model.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'today_fakes.dart';

final _iron = Gym(id: 'iron', name: 'Iron Temple', lat: 28.6139, lon: 77.2090);
final _other = Gym(id: 'far', name: 'Far Gym', lat: 19.0760, lon: 72.8777);

Future<MemorySource> _pump(WidgetTester tester, MemorySource src, {List<Workout>? opened}) async {
  tester.view.physicalSize = const Size(1080, 2340);
  tester.view.devicePixelRatio = 2.625;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(todayHarness(src, openWorkout: (c, w) async => opened?.add(w)));
  await tester.pumpAndSettle();
  return src;
}

/// "+" on [dayKey] -> Add a saved session -> the session.
Future<void> _addSession(WidgetTester tester, String dayKey, String id) async {
  // 0.9.0 wheel: another day's "+" is reached by turning the wheel to it.
  if (dayKey != 'today') await centreDay(tester, dayKey);
  await tester.tap(find.byKey(ValueKey('add-$dayKey')));
  await tester.pumpAndSettle();
  await tester.tap(find.byKey(const ValueKey('add-session')));
  await tester.pumpAndSettle();
  await tester.tap(find.byKey(ValueKey('pick-session-$id')));
  await tester.pumpAndSettle();
}

/// Today: the choice sheet, then "Already done - log it".
Future<void> _logToday(WidgetTester tester, String id) async {
  await _addSession(tester, 'today', id);
  await tester.tap(find.byKey(const ValueKey('action-logDone')));
  await tester.pumpAndSettle();
}

int _min(String? iso) => localMinuteOf(iso)!;

SessionOps _ops(List<Workout> saved, {List<Gym> gyms = const [], LatLonFix? fix, DateTime? now}) => SessionOps(
  schedule: (id, date, {variantId}) async => null,
  begin: (w) async => null,
  save: (w) async => saved.add(w),
  open: (c, w) async {},
  gyms: () async => gyms,
  fix: () async => fix,
  clock: () => now ?? fakeNow,
);

/// A button that opens the quick log sheet.
Widget _quickHarness(Routine r, String date, SessionOps ops, {int? start, int? end, List<Workout?>? result}) =>
    MaterialApp(
      home: Scaffold(
        body: Builder(
          builder: (c) => Center(
            child: FilledButton(
              key: const ValueKey('open-quick'),
              onPressed: () async =>
                  result?.add(await showQuickLogSheet(c, session: r, date: date, ops: ops, start: start, end: end)),
              child: const Text('open'),
            ),
          ),
        ),
      ),
    );

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  group('options by day', () {
    test('today = all three, future = Start later only, past = log only', () {
      expect(actionsFor(DayKind.today), [SessionAction.startNow, SessionAction.startLater, SessionAction.logDone]);
      expect(actionsFor(DayKind.future), [SessionAction.startLater]);
      expect(actionsFor(DayKind.past), [SessionAction.logDone]);
      expect(dayKindOf('2026-10-06', fakeToday), DayKind.today);
      expect(dayKindOf('2026-10-07', fakeToday), DayKind.future);
      expect(dayKindOf('2026-10-05', fakeToday), DayKind.past);
    });

    testWidgets('today sheet shows Start now, Start later and Already done', (tester) async {
      await _pump(tester, MemorySource(routines: demoSessions()));
      await _addSession(tester, 'today', 'push');
      expect(find.byKey(const ValueKey('action-startNow')), findsOneWidget);
      expect(find.byKey(const ValueKey('action-startLater')), findsOneWidget);
      expect(find.byKey(const ValueKey('action-logDone')), findsOneWidget);
      expect(find.text('Already done - log it'), findsOneWidget);
    });

    testWidgets('future day: only Start later, and it says why', (tester) async {
      final src = await _pump(tester, MemorySource(routines: demoSessions()));
      await _addSession(tester, '2026-10-07', 'push');
      expect(find.byKey(const ValueKey('action-startNow')), findsNothing);
      expect(find.byKey(const ValueKey('action-logDone')), findsNothing);
      expect(find.byKey(const ValueKey('action-future-note')), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('action-startLater')));
      await tester.pumpAndSettle();
      final w = src.live.single;
      expect((w.date, w.status), ('2026-10-07', statusPlanned));
    });

    testWidgets('past day: straight to the quick log, no choice screen', (tester) async {
      await _pump(tester, MemorySource(routines: demoSessions()));
      await _addSession(tester, '2026-10-05', 'push');
      expect(find.byKey(const ValueKey('action-startNow')), findsNothing);
      expect(find.byKey(const ValueKey('quick-save')), findsOneWidget);
    });
  });

  group('start now / start later', () {
    testWidgets('Start now creates a RUNNING workout and opens it', (tester) async {
      final opened = <Workout>[];
      final src = MemorySource(routines: demoSessions());
      await _pump(tester, src, opened: opened);
      await _addSession(tester, 'today', 'push');
      await tester.tap(find.byKey(const ValueKey('action-startNow')));
      for (var i = 0; i < 8; i++) {
        await tester.pump(const Duration(milliseconds: 100)); // running pulses forever
      }
      final w = opened.single;
      expect(w.isRunning, isTrue);
      expect((w.date, w.sessionId, w.name), (fakeToday, 'push', 'Push Day'));
      expect(src.live.single, same(w));
      expect(w.exercises.every((e) => !e.done), isTrue);
    });

    testWidgets('Start now takes the GPS fix (at_gym) in the background', (tester) async {
      final opened = <Workout>[];
      final src = MemorySource(routines: demoSessions())
        ..gymList = [_iron]
        ..fixAt = (lat: 28.6140, lon: 77.2091);
      await _pump(tester, src, opened: opened);
      await _addSession(tester, 'today', 'push');
      await tester.tap(find.byKey(const ValueKey('action-startNow')));
      for (var i = 0; i < 8; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      final w = opened.single;
      expect(w.startLat, 28.6140);
      expect(w.atGym, isTrue);
      expect(w.gymId, 'iron');
    });

    testWidgets('Start now never blocks when GPS fails', (tester) async {
      final opened = <Workout>[];
      final src = MemorySource(routines: demoSessions()); // fixAt = null
      await _pump(tester, src, opened: opened);
      await _addSession(tester, 'today', 'push');
      await tester.tap(find.byKey(const ValueKey('action-startNow')));
      for (var i = 0; i < 8; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      expect(opened.single.isRunning, isTrue);
      expect(opened.single.startLat, isNull);
      expect(opened.single.atGym, isFalse);
    });

    testWidgets('Start later on today plans a card (planned, not started)', (tester) async {
      final opened = <Workout>[];
      final src = MemorySource(routines: demoSessions());
      await _pump(tester, src, opened: opened);
      await _addSession(tester, 'today', 'push');
      await tester.tap(find.byKey(const ValueKey('action-startLater')));
      await tester.pumpAndSettle();
      final w = src.live.single;
      expect((w.isPlanned, w.date, w.startAt), (true, fakeToday, null));
      expect(opened, isEmpty);
      expect(find.byKey(const ValueKey('hero-slide')), findsOneWidget); // the planned card
    });
  });

  group('quick log', () {
    testWidgets('today: defaults, saves a DONE manual workout with everything ticked', (tester) async {
      final src = MemorySource(routines: demoSessions())..gymList = [_iron, _other];
      await _pump(tester, src);
      final xp = (await src.game())!.totalXp;
      await _logToday(tester, 'yoga');
      // end = now (09:00), start = end - 35 min.
      expect(find.text('End  09:00'), findsOneWidget);
      expect(find.text('Start  08:25'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('quick-gym-iron')));
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('quick-save')));
      await tester.pumpAndSettle();
      final w = src.live.single;
      final r = src.routines.firstWhere((x) => x.id == 'yoga');
      expect((w.isDone, w.manual, w.dirty), (true, true, true));
      expect((w.sessionId, w.name, w.color, w.icon, w.description), ('yoga', r.name, r.color, r.icon, r.description));
      expect(w.date, fakeToday);
      expect((_min(w.startAt), _min(w.endAt)), (8 * 60 + 25, 9 * 60));
      expect((w.gymId, w.atGym), ('iron', true));
      expect(w.exercises.length, r.exercises.length);
      expect(w.exercises.every((e) => e.done), isTrue);
      for (final y in w.exercises.where((e) => e.isYoga)) {
        expect(y.yoga.allDone, isTrue);
        expect(y.yoga.results!.expand((r) => r).toList(), [
          for (var s = 0; s < y.yoga.sets; s++) ...y.yoga.poses.map((p) => p.holdS),
        ]);
      }
      // The session itself is untouched.
      expect(r.exercises.every((e) => !e.done), isTrue);
      // Timeline, lanes and game follow.
      final day = (await src.days(fakeToday, fakeToday, fakeToday)).single;
      expect(day.workouts.single, same(w));
      expect((await src.lanes(fakeToday)).laneStateForDate(fakeToday).any((c) => c.sessionId == 'yoga'), isTrue);
      expect((await src.game())!.totalXp, greaterThan(xp));
      expect(find.text('Morning Yoga logged'), findsOneWidget);
    });

    testWidgets('no gym: not at the gym', (tester) async {
      final src = MemorySource(routines: demoSessions())..gymList = [_iron];
      await _pump(tester, src);
      await _logToday(tester, 'run');
      await tester.tap(find.byKey(const ValueKey('quick-save')));
      await tester.pumpAndSettle();
      expect((src.live.single.gymId, src.live.single.atGym), (null, false));
    });

    testWidgets('remembers the last gym per user', (tester) async {
      final src = MemorySource(routines: demoSessions())..gymList = [_iron, _other];
      await _pump(tester, src);
      await _logToday(tester, 'run');
      // The locations are one horizontally scrolling chip row (0.8.0).
      await tester.ensureVisible(find.byKey(const ValueKey('quick-gym-far')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('quick-gym-far')));
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('quick-save')));
      await tester.pumpAndSettle();
      expect(await LastGym.load(), 'far');
      // Next quick log: preselected without touching the chips.
      await _logToday(tester, 'push');
      await tester.tap(find.byKey(const ValueKey('quick-save')));
      await tester.pumpAndSettle();
      expect(src.live.map((w) => w.gymId).toList(), ['far', 'far']);
      expect(src.live.last.atGym, isTrue);
    });

    testWidgets('current location: nearest saved gym within its radius', (tester) async {
      final src = MemorySource(routines: demoSessions())
        ..gymList = [_iron, _other]
        ..fixAt = (lat: 28.6141, lon: 77.2092);
      await _pump(tester, src);
      await _logToday(tester, 'run');
      await tester.tap(find.byKey(const ValueKey('quick-locate')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('quick-save')));
      await tester.pumpAndSettle();
      final w = src.live.single;
      expect((w.gymId, w.atGym, w.startLat), ('iron', true, 28.6141));
    });

    testWidgets('current location outside every gym: coordinates recorded, no gym', (tester) async {
      final src = MemorySource(routines: demoSessions())
        ..gymList = [_iron]
        ..fixAt = (lat: 12.0, lon: 77.0);
      await _pump(tester, src);
      await _logToday(tester, 'run');
      await tester.tap(find.byKey(const ValueKey('quick-locate')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('quick-save')));
      await tester.pumpAndSettle();
      final w = src.live.single;
      expect((w.gymId, w.atGym, w.startLat, w.startLon), (null, false, 12.0, 77.0));
    });

    testWidgets('quick log of a day is shown on the timeline', (tester) async {
      final src = MemorySource(routines: demoSessions());
      await _pump(tester, src);
      await _addSession(tester, '2026-10-05', 'legs');
      await tester.tap(find.byKey(const ValueKey('quick-save')));
      await tester.pumpAndSettle();
      final w = src.live.single;
      expect(w.date, '2026-10-05');
      expect((_min(w.startAt), _min(w.endAt)), (19 * 60 - 75, 19 * 60)); // end 19:00 on a past day
      expect(find.byKey(ValueKey('bar-${w.id}')), findsOneWidget);
    });

    test('crossing midnight: an end before the start ends the next day', () {
      final r = demoSessions().first;
      final w = quickLogWorkout(session: r, date: '2026-10-05', startMinute: 23 * 60 + 30, endMinute: 30);
      final s = DateTime.parse(w.startAt!).toLocal(), e = DateTime.parse(w.endAt!).toLocal();
      expect(w.date, '2026-10-05');
      expect(localDate(s), '2026-10-05');
      expect(localDate(e), '2026-10-06');
      expect(e.difference(s), const Duration(hours: 1));
      expect(w.isDone, isTrue);
    });

    testWidgets('midnight crossing in the sheet shows the next-day note', (tester) async {
      final saved = <Workout>[];
      final res = <Workout?>[];
      await tester.pumpWidget(
        _quickHarness(demoSessions().first, '2026-10-05', _ops(saved), start: 23 * 60 + 30, end: 30, result: res),
      );
      await tester.tap(find.byKey(const ValueKey('open-quick')));
      await tester.pumpAndSettle();
      expect(find.text('Start  23:30'), findsOneWidget);
      expect(find.text('End  00:30'), findsOneWidget);
      expect(find.textContaining('ends the next day'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('quick-save')));
      await tester.pumpAndSettle();
      expect(res.single, same(saved.single));
      expect(localDate(DateTime.parse(saved.single.endAt!).toLocal()), '2026-10-06');
    });

    test('defaults: today = now rounded to 5, other days 19:00; start = end - estimate (or 60)', () {
      final now = DateTime(2026, 10, 6, 9, 17);
      expect(quickLogDefaults(date: fakeToday, today: fakeToday, now: now, estimatedMin: 70), (start: 555 - 70, end: 555));
      expect(quickLogDefaults(date: '2026-10-01', today: fakeToday, now: now), (start: 19 * 60 - 60, end: 19 * 60));
      // Never before midnight.
      expect(quickLogDefaults(date: fakeToday, today: fakeToday, now: DateTime(2026, 10, 6, 0, 20), estimatedMin: 90),
          (start: 0, end: 20));
    });
  });

  group('library tiles', () {
    testWidgets('the play button opens the same sheet; Start later on the chosen day', (tester) async {
      tester.view.physicalSize = const Size(1080, 2340);
      tester.view.devicePixelRatio = 2.625;
      addTearDown(tester.view.reset);
      final routines = demoSessions();
      final calls = <String>[];
      final ops = SessionOps(
        schedule: (id, date, {variantId}) async {
          calls.add('schedule $id $date');
          return Workout.plan(name: 'x', day: DateTime.parse(date), now: fakeNow);
        },
        begin: (w) async => null,
        save: (w) async {},
        open: (c, w) async {},
        gyms: () async => [],
        fix: () async => null,
        clock: () => fakeNow,
      );
      await tester.pumpWidget(MaterialApp(home: SessionsLibraryScreen(loader: () async => routines, ops: ops)));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('start-push')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('action-startNow')), findsOneWidget);
      expect(find.byKey(const ValueKey('action-other-day')), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('action-startLater')));
      await tester.pumpAndSettle();
      expect(calls, ['schedule push $fakeToday']);
    });
  });
}
