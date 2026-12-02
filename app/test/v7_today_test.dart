// Phase 3 (ADDENDUM L / L-2 / L-3), reshaped for the 0.9.0 WHEEL (ADDENDUM
// Q): the Timeline wheel, lanes gutter, today's card, expand in place, add
// to any day, day marks, navigation. Clock-independent (fakeNow).
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gymbuddy/home_shell.dart' show MoreScreen;
import 'package:gymbuddy/sessions_library.dart' show SessionsLibraryScreen;
import 'package:gymbuddy/timeline/lane_engine.dart';
import 'package:gymbuddy/today/day_bars.dart';
import 'package:gymbuddy/today/lanes.dart';
import 'package:gymbuddy/today/wheel_rows.dart';
import 'package:gymbuddy/today_screen.dart';
import 'package:gymbuddy/workout_model.dart';

import 'today_fakes.dart';

Future<MemorySource> _pump(WidgetTester tester, MemorySource src, {List<Workout>? opened}) async {
  tester.view.physicalSize = const Size(1080, 2340);
  tester.view.devicePixelRatio = 2.625;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(todayHarness(src, openWorkout: (c, w) async => opened?.add(w)));
  await tester.pumpAndSettle();
  return src;
}

TodayScreenState _state(WidgetTester tester) => todayState(tester);

String _id(MemorySource src, String title, String date) => src.live.firstWhere((w) => w.title == title && w.date == date).id;

void main() {
  group('gutter geometry', () {
    test('<= 72 dp for up to 6 lanes, 12 dp spacing, bars start after the gutter', () {
      for (var n = 1; n <= 6; n++) {
        final l = LaneLayout(n.toDouble());
        expect(l.gutter, lessThanOrEqualTo(maxGutterWidth));
        expect(l.spacing, 12);
        expect(l.contentLeft, LaneLayout.lead + 12 * n + LaneLayout.gap);
        expect(l.xOf(n - 1), lessThan(l.contentLeft));
      }
      expect(const LaneLayout(0).contentLeft, LaneLayout.margin);
      expect(const LaneLayout(4).shows(3), isTrue);
      expect(const LaneLayout(4).shows(4), isFalse);
      expect(const LaneLayout(4).shows(-1), isFalse);
    });

    test('caps end at the first / last bar of the session inside a day', () {
      final d = DayLanes(const [], [null, 'a', 'b', 'a', null]);
      expect((d.firstPiece('a'), d.lastPiece('a')), (1, 3));
      expect((d.firstPiece('b'), d.lastPiece('b')), (2, 2));
      expect(d.firstPiece('zzz'), isNull);
      expect(d.firstPiece(null), isNull);
    });

    test('rails through a day: start at the first bar, end at the last, pass the rest', () {
      const s = LaneCell(LaneKind.starts, 'a', '#378ADD');
      const e = LaneCell(LaneKind.ends, 'a', '#378ADD');
      const p = LaneCell(LaneKind.passes, 'a', '#378ADD');
      const se = LaneCell(LaneKind.startsEnds, 'a', '#378ADD');
      final starts = DayLanes(const [s], ['x', 'a', null]);
      expect(starts.railAt(0, 0), (above: false, below: false)); // before the first bar
      expect(starts.railAt(0, 1), (above: false, below: true)); // the cap
      expect(starts.railAt(0, 2), (above: true, below: true));
      final ends = DayLanes(const [e], ['a', 'x']);
      expect(ends.railAt(0, 0), (above: true, below: false));
      expect(ends.railAt(0, 1), (above: false, below: false));
      expect(DayLanes(const [p], [null]).railAt(0, 0), (above: true, below: true));
      final both = DayLanes(const [se], ['a', 'b', 'a']);
      expect(both.railAt(0, 0), (above: false, below: true));
      expect(both.railAt(0, 1), (above: true, below: true));
      expect(both.railAt(0, 2), (above: true, below: false));
    });

    testWidgets('demo data: 4 lanes near today; first run: no gutter', (tester) async {
      await _pump(tester, demoSource());
      expect(_state(tester).gutterSlots, 4);
      await _pump(tester, MemorySource());
      expect(_state(tester).gutterSlots, 0);
    });
  });

  group('today', () {
    testWidgets('BIG in the centre on a flat belt, yesterday / tomorrow a sliver, rolling only at the ends', (tester) async {
      final src = await _pump(tester, demoSource());
      final s = _state(tester);
      final today = 'w:${_id(src, 'Push Day', fakeToday)}';
      expect(s.centreKey, today);
      final g = s.geometry!;
      final vh = g.mid * 2;
      final card = g.frame.item(s.strip.indexOfKey(today))!;
      expect(card.scale, 1); // flat, full size, in front
      expect(card.projected, card.extent);
      expect(card.depth, 0);
      expect(s.largeHeight / vh, inInclusiveRange(0.78, 0.88)); // TALL (0.9.4)
      final y = g.frame.item(s.strip.indexOfKey('untracked:2026-10-05'))!;
      expect(y.tucked, greaterThan(0)); // slides slightly under today's card
      expect(y.visEnd, moreOrLessEquals(card.start, epsilon: 0.01));
      expect(y.visEnd - y.visStart, inInclusiveRange(20, 110)); // only a sliver shows
      expect(y.start, lessThan(-g.frame.flatHalf + 30)); // it reaches the end of the belt
      final t = g.frame.item(s.strip.indexOfKey('w:${_id(src, 'Leg Day', '2026-10-07')}'))!;
      expect(t.visEnd - t.visStart, greaterThan(20)); // tomorrow peeks
      // Everything between the end bands is straight.
      for (final it in g.frame.items.where((i) => i.start >= -g.frame.flatHalf && i.end <= g.frame.flatHalf)) {
        expect((it.scale, it.opacity), (1, 1));
      }
      expect(find.text('SLIDE TO START  >>>'), findsOneWidget);
    });

    testWidgets('a short drag springs back to today, a long one lands on a neighbouring row', (tester) async {
      final src = await _pump(tester, demoSource());
      final s = _state(tester);
      final home = s.scrollController.offset;
      final view = find.byKey(const ValueKey('today-timeline'));
      await tester.drag(view, const Offset(0, -20));
      await tester.pumpAndSettle();
      expect(s.scrollController.offset, home);
      await tester.drag(view, const Offset(0, -260));
      await tester.pumpAndSettle();
      expect(s.centreKey, 'w:${_id(src, 'Leg Day', '2026-10-07')}');
      expect(s.scrollController.offset, s.anchorOf(s.centreKey!)); // exactly on the centre line
    });

    testWidgets('slide to start begins the plan and opens the workout page', (tester) async {
      final opened = <Workout>[];
      final src = await _pump(tester, demoSource(), opened: opened);
      final thumb = find.descendant(
        of: find.byKey(const ValueKey('hero-slide')),
        matching: find.byKey(const ValueKey('slide-thumb')),
      );
      await tester.drag(thumb, const Offset(400, 0));
      for (var i = 0; i < 5; i++) {
        await tester.pump(const Duration(milliseconds: 100)); // running: pulses forever
      }
      expect(src.calls, contains('begin Push Day'));
      expect(opened.single.title, 'Push Day');
      expect(opened.single.isRunning, isTrue);
    });

    testWidgets('tap toggles the details in place; done card: pencil + Repeat today', (tester) async {
      final opened = <Workout>[];
      await _pump(tester, demoSource(todayDone: true), opened: opened);
      expect(find.byKey(const ValueKey('hero-repeat')), findsOneWidget);
      expect(find.byKey(const ValueKey('hero-edit')), findsOneWidget);
      expect(find.text('Bench Press'), findsNothing);
      await tester.tap(find.byKey(const ValueKey('hero-name')));
      await tester.pumpAndSettle();
      expect(find.text('Bench Press'), findsOneWidget);
      expect(find.text('8x4 @ 60kg'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('hero-card')));
      await tester.pumpAndSettle();
      expect(find.text('Bench Press'), findsNothing); // tap again: summary
      await tester.tap(find.byKey(const ValueKey('hero-edit')));
      await tester.pumpAndSettle();
      expect(opened.single.title, 'Push Day'); // the pencil opens the full page
    });
  });

  group('bars', () {
    testWidgets('collapsed: icon, name and count only; tap expands like today\'s card, one at a time', (tester) async {
      final src = await _pump(tester, demoSource());
      final s = _state(tester);
      final legs = _id(src, 'Leg Day', '2026-10-07');
      expect(find.text('Heavy squats, then volume.'), findsNothing);
      await centreRow(tester, 'w:$legs'); // 0.9.4: today's card is so tall that tomorrow is a sliver
      await tester.tap(find.byKey(ValueKey('bar-head-$legs')));
      await tester.pumpAndSettle();
      expect(s.expandedId, legs);
      expect(s.centreKey, 'w:$legs');
      // Summary first: the estimate, the pencil and the slide; no item list.
      expect(find.text('~1h 15m'), findsOneWidget);
      expect(find.text('Back Squat'), findsNothing);
      expect(find.text('START TODAY  >>>'), findsOneWidget);
      expect(find.byKey(ValueKey('edit-$legs')), findsOneWidget);
      await tester.tap(find.byKey(ValueKey('summary-$legs'))); // details on tap
      await tester.pumpAndSettle();
      expect(find.text('Heavy squats, then volume.'), findsOneWidget);
      expect(find.text('Back Squat'), findsOneWidget);
      expect(find.text('5x5 @ 80kg'), findsOneWidget);
      await tester.tap(find.byKey(ValueKey('bar-head-$legs'))); // the card toggles back
      await tester.pumpAndSettle();
      expect(find.text('Back Squat'), findsNothing);

      final yoga = _id(src, 'Morning Yoga', '2026-10-08');
      await centreRow(tester, 'w:$yoga');
      await tester.tap(find.byKey(ValueKey('bar-head-$yoga'))); // another bar: the first folds
      await tester.pumpAndSettle();
      expect(s.expandedId, yoga);
      expect(find.text('Heavy squats, then volume.'), findsNothing);
      expect(find.text('Surya Namaskar A'), findsNothing); // its own summary first
      await tester.tap(find.byKey(ValueKey('summary-$yoga')));
      await tester.pumpAndSettle();
      expect(find.text('Surya Namaskar A'), findsOneWidget);
      await tester.tap(find.byKey(ValueKey('collapse-$yoga'))); // the top row folds it
      await tester.pumpAndSettle();
      expect(s.expandedId, isNull);
      expect(find.text('Surya Namaskar A'), findsNothing);
      await tester.tap(find.byKey(ValueKey('bar-head-$yoga'))); // re-expanding resets to the summary
      await tester.pumpAndSettle();
      expect(find.text('Surya Namaskar A'), findsNothing);
    });

    testWidgets('an open bar folds once the wheel rests on another row', (tester) async {
      final src = await _pump(tester, demoSource());
      final s = _state(tester);
      final legs = _id(src, 'Leg Day', '2026-10-07');
      await centreRow(tester, 'w:$legs');
      await tester.tap(find.byKey(ValueKey('bar-head-$legs')));
      await tester.pumpAndSettle();
      expect(s.expandedId, legs);
      await tester.drag(find.byKey(const ValueKey('today-timeline')), const Offset(0, -300));
      await tester.pumpAndSettle();
      expect(s.centreKey, isNot('w:$legs'));
      expect(s.expandedId, isNull);
      expect(s.scrollController.offset, s.anchorOf(s.centreKey!)); // still exactly centred
    });

    testWidgets('done past bar: Repeat today plans a copy for today', (tester) async {
      final src = await _pump(tester, demoSource());
      final run = _id(src, 'Easy Run', '2026-10-04');
      await centreRow(tester, 'w:$run');
      await tester.tap(find.byKey(ValueKey('bar-head-$run')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(ValueKey('repeat-$run')));
      await tester.pumpAndSettle();
      expect(src.calls.where((c) => c.startsWith('repeat ')).single, endsWith(fakeToday));
      expect(src.live.where((w) => w.date == fakeToday && w.title == 'Easy Run'), hasLength(1));
      expect(_state(tester).rows.where((r) => r.today && r.w?.title == 'Easy Run'), hasLength(1));
    });

    testWidgets('hold-drag a bar to the top bin deletes it', (tester) async {
      final src = await _pump(tester, demoSource());
      final legs = _id(src, 'Leg Day', '2026-10-07');
      await centreRow(tester, 'w:$legs');
      final g = await tester.startGesture(tester.getCenter(find.byKey(ValueKey('bar-head-$legs'))));
      await tester.pump(const Duration(milliseconds: 700));
      await g.moveBy(const Offset(0, -20));
      await tester.pump(const Duration(milliseconds: 300)); // bin slides in
      final bin = find.byKey(const ValueKey('dustbin'));
      expect(bin, findsOneWidget);
      await g.moveTo(tester.getCenter(bin));
      await tester.pump(const Duration(milliseconds: 100));
      await g.up();
      await tester.pumpAndSettle();
      expect(src.calls, contains('delete Leg Day'));
      expect(_state(tester).rows.any((r) => r.w?.id == legs), isFalse);
    });

    testWidgets('a yoga row: its expanded details list the poses', (tester) async {
      final src = await _pump(tester, demoSource());
      final yoga = _id(src, 'Morning Yoga', '2026-10-03');
      await centreRow(tester, 'w:$yoga');
      await tester.tap(find.byKey(ValueKey('bar-head-$yoga')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(ValueKey('summary-$yoga')));
      await tester.pumpAndSettle();
      expect(find.text('Surya Namaskar A'), findsOneWidget);
      expect(find.text('Vrksasana'), findsWidgets);
    });
  });

  group('untracked days and marks', () {
    testWidgets('yesterday untracked: Why? opens the reason sheet and saves a mark', (tester) async {
      final src = await _pump(tester, demoSource());
      await centreRow(tester, 'untracked:2026-10-05');
      expect(find.text('No workout logged'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('why-2026-10-05')));
      await tester.pumpAndSettle();
      expect(find.text('Why no workout?'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('mark-rest')));
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('day-mark-save')));
      await tester.pumpAndSettle();
      expect(src.calls, contains('mark 2026-10-05 rest'));
      expect(find.text('No workout logged'), findsNothing);
      expect(find.byKey(const ValueKey('mark-2026-10-05')), findsOneWidget);
      expect(_state(tester).rows.any((r) => r.kind == RowKind.mark && r.date == '2026-10-05'), isTrue);
    });

    testWidgets('a mark row: tap edits it, hold-drag to the bin removes it (Undo)', (tester) async {
      final src = await _pump(tester, demoSource());
      await centreRow(tester, 'mark:2026-10-02');
      expect(find.textContaining('Legs sore', findRichText: true), findsOneWidget);
      final g = await tester.startGesture(tester.getCenter(find.byKey(const ValueKey('mark-2026-10-02'))));
      await tester.pump(const Duration(milliseconds: 700));
      await g.moveBy(const Offset(0, -20));
      await tester.pump(const Duration(milliseconds: 300));
      await g.moveTo(tester.getCenter(find.byKey(const ValueKey('dustbin'))));
      await tester.pump(const Duration(milliseconds: 100));
      await g.up();
      await tester.pumpAndSettle();
      expect(src.calls, contains('clear 2026-10-02'));
      expect(find.text('UNDO'), findsOneWidget);
    });

    testWidgets('days before the first workout stay quiet (no nagging)', (tester) async {
      await _pump(tester, MemorySource());
      expect(find.text('No workout logged'), findsNothing);
      expect(find.byKey(const ValueKey('day-2026-10-05')), findsOneWidget);
      expect(find.byKey(const ValueKey('why-2026-10-05')), findsNothing);
    });
  });

  group('add to any day', () {
    testWidgets('+ on a future day: Add a saved session schedules it there', (tester) async {
      final src = await _pump(tester, demoSource());
      await centreDay(tester, '2026-10-07');
      await tester.tap(find.byKey(const ValueKey('add-2026-10-07')));
      await tester.pumpAndSettle();
      expect(find.text('Add to Wed 7 Oct'), findsOneWidget);
      expect(find.text('Log a workout for this day'), findsNothing); // future
      expect(find.text('Add exercise'), findsOneWidget);
      expect(find.text('Add yoga block'), findsOneWidget);
      expect(find.text('Yoga session'), findsOneWidget);
      expect(find.text('Add a day mark'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('add-session')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('pick-session-run')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('action-startLater')));
      await tester.pumpAndSettle();
      expect(src.calls, contains('schedule run 2026-10-07'));
      expect(src.live.where((w) => w.date == '2026-10-07').map((w) => w.title), contains('Easy Run'));
      // Two workouts on the day: two rows, scrolled through vertically.
      expect(_state(tester).rows.where((r) => r.date == '2026-10-07' && r.kind == RowKind.workout), hasLength(2));
    });

    testWidgets('+ on today offers Start empty workout and Log a workout', (tester) async {
      final opened = <Workout>[];
      final src = await _pump(tester, MemorySource(), opened: opened);
      await tester.tap(find.byKey(const ValueKey('add-today')));
      await tester.pumpAndSettle();
      expect(find.text('Add to today'), findsOneWidget);
      expect(find.text('Log a workout for this day'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('add-startEmpty')));
      for (var i = 0; i < 6; i++) {
        await tester.pump(const Duration(milliseconds: 100)); // running: pulses forever
      }
      expect(opened.single.isRunning, isTrue); // plan while working out
      expect(src.calls.single, startsWith('begin'));
    });

    testWidgets('+ on a past day: Add a day mark', (tester) async {
      final src = await _pump(tester, demoSource());
      await centreDay(tester, '2026-10-05');
      await tester.tap(find.byKey(const ValueKey('add-2026-10-05')));
      await tester.pumpAndSettle();
      expect(find.text('Log a workout for this day'), findsOneWidget);
      expect(find.text('Add a saved session'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('add-mark')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('mark-sick')));
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('day-mark-save')));
      await tester.pumpAndSettle();
      expect(src.calls, contains('mark 2026-10-05 sick'));
    });
  });

  group('saved session on a past day', () {
    testWidgets('+ on a past day with a workout offers both; saving logs a done manual workout', (tester) async {
      final src = demoSource();
      src.workouts.add(
        pastSession(name: 'Walk', date: DateTime(2026, 10, 5), startMinute: 7 * 60, endMinute: 8 * 60),
      );
      await _pump(tester, src);
      // Give the day an earlier workout first; several per day are allowed.
      final before = src.live.where((w) => w.date == '2026-10-05').length;
      expect(before, greaterThan(0));
      final xpBefore = (await src.game())!.totalXp;
      await centreDay(tester, '2026-10-05');
      await tester.tap(find.byKey(const ValueKey('add-2026-10-05')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('add-session')), findsOneWidget);
      expect(find.byKey(const ValueKey('add-log')), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('add-session')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('pick-session-push')));
      await tester.pumpAndSettle();
      // Past day: no choice screen, straight to the quick log (end 19:00).
      expect(find.byKey(const ValueKey('action-startNow')), findsNothing);
      final run = src.routines.firstWhere((r) => r.id == 'push');
      expect(find.text('Start  17:50'), findsOneWidget); // 19:00 - 70 min
      expect(find.text('End  19:00'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('quick-save')));
      await tester.pumpAndSettle();
      final day = src.live.where((w) => w.date == '2026-10-05').toList();
      expect(day.length, before + 1);
      final w = day.last;
      expect(w.isDone, isTrue);
      expect(w.manual, isTrue);
      expect(w.dirty, isTrue);
      expect(w.sessionId, 'push');
      expect(w.color, run.color);
      expect(w.icon, run.icon);
      expect(w.name, run.name);
      expect(w.exercises.length, run.exercises.length);
      expect(w.exercises.every((e) => e.done), isTrue);
      expect(localDate(DateTime.parse(w.startAt!).toLocal()), '2026-10-05');
      // Timeline, lanes and game inputs follow the source.
      expect((await src.days('2026-10-05', '2026-10-05', fakeToday)).single.workouts.contains(w), isTrue);
      final lanes = await src.lanes(fakeToday);
      expect(lanes.laneStateForDate('2026-10-05').any((c) => c.sessionId == 'push'), isTrue);
      expect((await src.game())!.totalXp, greaterThan(xpBefore));
      expect(_state(tester).rows.any((r) => r.w?.id == w.id), isTrue);
    });
  });

  group('empty first run', () {
    testWidgets('Pick a session plans it for today and it becomes today\'s card', (tester) async {
      final src = MemorySource(routines: demoSessions());
      await _pump(tester, src);
      expect(find.text('Nothing planned yet'), findsOneWidget);
      expect(_state(tester).centreKey, 'today-empty');
      await tester.tap(find.byKey(const ValueKey('hero-pick')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('pick-session-push')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('action-startLater')));
      await tester.pumpAndSettle();
      expect(src.calls, contains('schedule push $fakeToday'));
      expect(find.text('Nothing planned yet'), findsNothing);
      expect(find.byKey(const ValueKey('hero-slide')), findsOneWidget);
      expect(find.byKey(const ValueKey('hero-name')), findsOneWidget);
      expect(_state(tester).centreKey, startsWith('w:')); // the new card stays in the centre
    });
  });

  group('lazy past', () {
    testWidgets('older days load in chunks down to the earliest workout', (tester) async {
      final old = Workout.plan(name: 'Old one', day: DateTime(2026, 7, 28), now: fakeNow)
        ..begin(DateTime(2026, 7, 28, 7))
        ..finish(DateTime(2026, 7, 28, 8));
      await _pump(tester, MemorySource(workouts: [old]));
      final s = _state(tester);
      expect(s.rows.first.kind, RowKind.start);
      final firstDate = s.rows[1].date!;
      expect(firstDate.compareTo('2026-07-28'), greaterThan(0)); // not everything at once
      for (var i = 0; i < 12 && find.text('The start of your history').evaluate().isEmpty; i++) {
        s.scrollController.jumpTo(s.scrollController.position.minScrollExtent);
        await tester.pumpAndSettle();
      }
      expect(find.text('The start of your history'), findsOneWidget);
      expect(s.rows[1].date, '2026-07-28');
      await centreRow(tester, 'w:${old.id}');
      expect(find.text('Old one'), findsOneWidget);
    });
  });

  group('navigation', () {
    testWidgets('More lists Sessions, Locations, Machines, Feedback, Notes, Settings; Sessions opens the library', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(1080, 2600);
      tester.view.devicePixelRatio = 2.5;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(const MaterialApp(home: MoreScreen()));
      await tester.pump();
      final ys = [
        for (final t in ['Sessions', 'Locations', 'Machines', 'Feedback', 'Notes', 'Settings']) tester.getTopLeft(find.text(t)).dy,
      ];
      expect([...ys]..sort(), ys); // in this order
      expect(find.text('Session history'), findsNothing);
      await tester.tap(find.text('Sessions'));
      for (var i = 0; i < 5; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      expect(find.byType(SessionsLibraryScreen), findsOneWidget);
    });

    test('day helpers', () {
      expect(dayLabel('2026-10-06'), 'Tue 6 Oct');
      expect(addDays('2026-10-31', 1), '2026-11-01');
      expect(addDays('2026-03-01', -1), '2026-02-28');
      expect(daysBetween('2026-09-06', '2026-10-06'), 30);
    });
  });
}
