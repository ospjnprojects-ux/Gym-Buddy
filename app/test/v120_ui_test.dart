// 0.12.0 UI (ADDENDUM W Phase 2 + W-2): no ticks, inline expanding
// exercises with a pen, set-by-set 'Done set' with step times and targets,
// set follow in the set bars (manual dots), session variants in the editor,
// the session page and every start path.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gymbuddy/drag_delete.dart';
import 'package:gymbuddy/exercise_run.dart';
import 'package:gymbuddy/previous_data.dart';
import 'package:gymbuddy/session_screen.dart';
import 'package:gymbuddy/sessions_library.dart';
import 'package:gymbuddy/set_bars.dart';
import 'package:gymbuddy/today/session_action_sheet.dart';
import 'package:gymbuddy/variant_ui.dart';
import 'package:gymbuddy/workout_model.dart';
import 'package:gymbuddy/workout_widgets.dart';

final runStart = DateTime(2026, 10, 1, 18, 0);
final runNow = DateTime(2026, 10, 1, 18, 23, 30);

/// "Push day": Bench 3 x 10 @ 40, Shoulder press 3 x 8 @ 25, and a Heavy
/// variant (Bench 5 x 3 @ 60).
Routine pushDay() {
  final r = Routine(
    id: 'push',
    name: 'Push day',
    color: '#5B5BD6',
    exercises: [
      Exercise(id: 'bench', name: 'Bench press', reps: 10, sets: 3, weightKg: 40),
      Exercise(id: 'ohp', name: 'Shoulder press', reps: 8, sets: 3, weightKg: 25),
    ],
  );
  final v = r.addVariant('Heavy')!;
  r.setVariantSets(v.id, 'bench', expandSets(5, 3, 60));
  return r;
}

/// A done workout of [r] (main) on 24 Sep: Bench 10/10/8 @ 40, OHP 8 x 25.
Workout previousRun(Routine r) {
  final start = DateTime(2026, 9, 24, 18);
  final w = Workout.plan(name: r.name, routine: r, now: start)..begin(start);
  w.exercises[0].setList[2].reps = 8;
  var t = start;
  for (final e in w.exercises) {
    for (var i = 0; i < e.setList.length; i++) {
      t = t.add(const Duration(minutes: 2, seconds: 10));
      w.markSet(e, i, now: t);
    }
  }
  w.finish(t.add(const Duration(minutes: 5)));
  return w;
}

/// The running workout: Bench sets 1 and 2 done (1:42 and 2:05 after the start).
Workout runningWorkout(Routine r) {
  final w = Workout.plan(name: r.name, routine: r, now: runStart)..begin(runStart);
  final b = w.exercises[0];
  b.setList[1].weightKg = 42.5; // heavier than last time
  w.markSet(b, 0, now: runStart.add(const Duration(minutes: 1, seconds: 42)));
  w.markSet(b, 1, now: runStart.add(const Duration(minutes: 3, seconds: 47)));
  return w;
}

Widget _list(List<Exercise> items, SessionRun run, {Future<void> Function()? save}) => MaterialApp(
  home: DustbinScope(
    child: Scaffold(
      body: ExerciseList(items: items, save: save ?? () async {}, run: run),
    ),
  ),
);

/// Room for an open card with its bars and set rows.
Future<void> _tall(WidgetTester t) async {
  t.view.physicalSize = const Size(800, 2400);
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.reset);
}

void main() {
  group('W-2 inline expanding exercise', () {
    testWidgets('tap expands in place, one open at a time, tap again folds', (tester) async {
      final r = pushDay();
      final w = Workout.plan(routine: r, now: runStart);
      final a = w.exercises[0], b = w.exercises[1];
      await tester.pumpWidget(_list(w.exercises, SessionRun(workout: w)));
      expect(find.byKey(ValueKey('details-${a.id}')), findsNothing);
      expect(find.byKey(ValueKey('edit-${a.id}')), findsNothing); // the pen only on the open card

      await tester.tap(find.byKey(ValueKey('exercise-${a.id}')));
      await tester.pumpAndSettle();
      expect(find.byKey(ValueKey('details-${a.id}')), findsOneWidget);
      expect(find.byKey(ValueKey('card-bars-${a.id}')), findsOneWidget); // W-3: the bars in the card
      expect(find.byKey(ValueKey('edit-${a.id}')), findsOneWidget);
      expect(find.text('Edit exercise'), findsNothing); // a tap never opens the editor

      await tester.tap(find.byKey(ValueKey('exercise-${b.id}')));
      await tester.pumpAndSettle();
      expect(find.byKey(ValueKey('details-${a.id}')), findsNothing);
      expect(find.byKey(ValueKey('details-${b.id}')), findsOneWidget);

      await tester.tap(find.byKey(ValueKey('exercise-${b.id}')));
      await tester.pumpAndSettle();
      expect(find.byKey(ValueKey('details-${b.id}')), findsNothing);
    });

    testWidgets('the pen opens the editor in the card (W-3)', (tester) async {
      await _tall(tester);
      final r = pushDay();
      final w = Workout.plan(routine: r, now: runStart);
      final a = w.exercises[0];
      await tester.pumpWidget(_list(w.exercises, SessionRun(workout: w)));
      await tester.tap(find.byKey(ValueKey('exercise-${a.id}')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(ValueKey('edit-${a.id}')));
      await tester.pumpAndSettle();
      expect(find.text('Edit exercise'), findsOneWidget);
      expect(find.byKey(const ValueKey('inline-editor')), findsOneWidget);
      expect(find.byType(SetBarsEditor), findsOneWidget);
    });

    testWidgets('reduced motion: opens without an animation', (tester) async {
      final r = pushDay();
      final w = Workout.plan(routine: r, now: runStart);
      final a = w.exercises[0];
      await tester.pumpWidget(
        MediaQuery(
          data: const MediaQueryData(disableAnimations: true),
          child: _list(w.exercises, SessionRun(workout: w)),
        ),
      );
      await tester.tap(find.byKey(ValueKey('exercise-${a.id}')));
      await tester.pump();
      expect(find.byType(AnimatedSize), findsNothing);
      expect(find.byKey(ValueKey('details-${a.id}')), findsOneWidget);
    });
  });

  group('set-by-set run', () {
    testWidgets('Done set records the time, shows the step time, moves on; a tap on a done set clears it', (
      tester,
    ) async {
      await _tall(tester);
      final r = pushDay();
      final w = Workout.plan(routine: r, now: runStart)..begin(runStart);
      final a = w.exercises[0], b = w.exercises[1];
      var now = runStart.add(const Duration(minutes: 1, seconds: 42));
      var saves = 0;
      await tester.pumpWidget(
        _list(
          w.exercises,
          SessionRun(workout: w, clock: () => now),
          save: () async => saves++,
        ),
      );
      await tester.tap(find.byKey(ValueKey('exercise-${a.id}')));
      await tester.pumpAndSettle();
      expect(find.text('Done set 1'), findsOneWidget);
      await tester.tap(find.byKey(ValueKey('done-set-${a.id}')));
      await tester.pumpAndSettle();
      expect(a.setList[0].doneAt, now.toUtc().toIso8601String());
      expect(find.text('1:42'), findsOneWidget);
      expect(find.text('Done set 2'), findsOneWidget);
      expect(saves, 1);
      expect(a.done, isFalse);

      // Undo: tap the done row.
      await tester.tap(find.byKey(ValueKey('set-row-${a.id}-0')));
      await tester.pumpAndSettle();
      expect(a.setList[0].isDone, isFalse);
      expect(find.text('Done set 1'), findsOneWidget);

      // All three: the exercise is complete and the next one opens.
      for (var i = 0; i < 3; i++) {
        now = now.add(const Duration(minutes: 2));
        await tester.tap(find.byKey(ValueKey('done-set-${a.id}')));
        await tester.pumpAndSettle();
      }
      expect(a.done, isTrue);
      expect(find.byKey(ValueKey('complete-${a.id}')), findsOneWidget);
      expect(find.byKey(ValueKey('details-${b.id}')), findsOneWidget);
      expect(find.text('Done set 1'), findsOneWidget);
    });

    testWidgets('planned: no Done set; done: step times, no undo', (tester) async {
      await _tall(tester);
      final r = pushDay();
      final planned = Workout.plan(routine: r, now: runStart);
      await tester.pumpWidget(_list(planned.exercises, SessionRun(workout: planned)));
      await tester.tap(find.byKey(ValueKey('exercise-${planned.exercises[0].id}')));
      await tester.pumpAndSettle();
      expect(find.byKey(ValueKey('done-set-${planned.exercises[0].id}')), findsNothing);

      final done = previousRun(r);
      final e = done.exercises[0];
      await tester.pumpWidget(_list(done.exercises, SessionRun(workout: done)));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(ValueKey('exercise-${e.id}')));
      await tester.pumpAndSettle();
      expect(find.byKey(ValueKey('step-${e.id}-0')), findsOneWidget);
      expect(find.text('2:10'), findsWidgets);
      await tester.tap(find.byKey(ValueKey('set-row-${e.id}-0')));
      await tester.pumpAndSettle();
      expect(e.setList[0].isDone, isTrue); // only while running
    });

    testWidgets('targets of the previous result: line, per set, better / same / worse', (tester) async {
      await _tall(tester);
      final r = pushDay();
      final prev = PreviousData.pick([previousRun(r)], 'push', null)!;
      final w = runningWorkout(r);
      final a = w.exercises[0];
      a.setList[2]
        ..reps = 7
        ..doneAt = runStart.add(const Duration(minutes: 6)).toUtc().toIso8601String();
      await tester.pumpWidget(_list(w.exercises, SessionRun(workout: w, previous: prev, clock: () => runNow)));
      expect(find.text('Last time: 10/10/8 @ 40 kg, 24 Sep'), findsOneWidget); // collapsed line
      await tester.tap(find.byKey(ValueKey('exercise-${a.id}')));
      await tester.pumpAndSettle();
      expect(find.byKey(ValueKey('target-${a.id}')), findsOneWidget);
      expect(find.text('last 40 × 10'), findsNWidgets(2));
      expect(find.byKey(ValueKey('cmp-${a.id}-0-same')), findsOneWidget);
      expect(find.byKey(ValueKey('cmp-${a.id}-1-better')), findsOneWidget);
      expect(find.byKey(ValueKey('cmp-${a.id}-2-worse')), findsOneWidget);
    });

    test('clock and step texts', () {
      expect(clockText(const Duration(minutes: 5, seconds: 7)), '05:07');
      expect(clockText(const Duration(hours: 1, minutes: 5, seconds: 7)), '1:05:07');
      expect(stepText(const Duration(minutes: 1, seconds: 42)), '1:42');
      expect(stepText(const Duration(seconds: 9)), '0:09');
    });

    test('a workout logged after the fact shows no step times', () {
      final w = previousRun(pushDay())..manual = true;
      expect(SessionRun(workout: w).steps(), isEmpty);
    });
  });

  group('set follow in the set bars', () {
    testWidgets('a changed set is manual (dot), later non-manual sets follow, earlier never move', (tester) async {
      var sets = [
        SetEntry(reps: 10, weightKg: 40, repsManual: true, weightManual: true),
        SetEntry(reps: 10, weightKg: 40),
        SetEntry(reps: 10, weightKg: 40),
        SetEntry(reps: 10, weightKg: 50, weightManual: true),
        SetEntry(reps: 10, weightKg: 50),
      ];
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: StatefulBuilder(
              builder: (context, set) => SetBarsEditor(sets: sets, onChanged: (l) => set(() => sets = l)),
            ),
          ),
        ),
      );
      expect(find.byKey(const ValueKey('set-manual-3')), findsOneWidget);
      expect(find.byKey(const ValueKey('set-manual-0')), findsNothing); // set 1: never a dot
      final ed = tester.state<SetBarsEditorState>(find.byType(SetBarsEditor));
      ed.step(1, 1); // set 2: 40 -> 42.5
      await tester.pump();
      expect([for (final s in sets) s.weightKg], [40, 42.5, 42.5, 50, 50]);
      expect(sets[1].weightManual, isTrue);
      expect(sets[2].weightManual, isFalse);
      expect(find.byKey(const ValueKey('set-manual-1')), findsOneWidget);

      // A drag up on set 1: sets 2.. are manual now except set 3, which follows set 2.
      await tester.drag(find.byKey(const ValueKey('set-bar-0')), const Offset(0, -60));
      await tester.pumpAndSettle();
      expect(sets[0].weightKg, greaterThan(40));
      expect([for (final s in sets.skip(1)) s.weightKg], [42.5, 42.5, 50, 50]);

      // Reps are independent of weight.
      ed.step(0, 1, SetBarMode.reps);
      await tester.pump();
      expect([for (final s in sets) s.reps], [11, 11, 11, 11, 11]);
    });

    testWidgets('the + bar adds a non-manual copy; Ramp marks the sets manual', (tester) async {
      var sets = [SetEntry(reps: 8, weightKg: 30, repsManual: true, weightManual: true)];
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: StatefulBuilder(
              builder: (context, set) => SetBarsEditor(sets: sets, onChanged: (l) => set(() => sets = l)),
            ),
          ),
        ),
      );
      await tester.tap(find.byKey(const ValueKey('set-bar-add')));
      await tester.pumpAndSettle();
      expect((sets[1].weightKg, sets[1].weightManual, sets[1].isDone), (30, false, false));
      final ed = tester.state<SetBarsEditorState>(find.byType(SetBarsEditor));
      ed.select(0);
      ed.ramp(1);
      await tester.pump();
      expect((sets[1].weightKg, sets[1].weightManual), (32.5, true));
    });
  });

  group('variants: pure helpers', () {
    test('a planned workout switches variant; added exercises keep their sets', () {
      final r = pushDay();
      final heavy = r.variants.single;
      final w = Workout.plan(routine: r, now: runStart)..exercises.add(Exercise(name: 'Dips', reps: 12, sets: 2));
      applyVariant(w, r, heavy.id);
      expect((w.variantId, w.variantName), (heavy.id, 'Heavy'));
      expect(w.exercises[0].setsText, '5x3 @ 60kg');
      expect(w.exercises[1].setsText, '8x3 @ 25kg');
      expect(w.exercises[2].setsText, '12x2');
      applyVariant(w, r, null);
      expect((w.variantId, w.exercises[0].setsText), (null, '10x3 @ 40kg'));
    });

    test('editor sync: sets go to the variant, the rest to the session', () {
      final r = pushDay();
      final heavy = r.variants.single;
      final view = r.exercisesFor(heavy.id);
      view[1].setList = expandSets(6, 3, 30); // OHP edited in Heavy only
      view[0].name = 'Bench press (flat)';
      view.add(Exercise(id: 'dips', name: 'Dips', reps: 12, sets: 2));
      syncRoutineView(r, heavy.id, view);
      expect(r.exercises.map((e) => e.name), ['Bench press (flat)', 'Shoulder press', 'Dips']);
      expect(r.exercises[1].setsText, '8x3 @ 25kg'); // main untouched
      expect(r.exercisesFor(heavy.id)[1].setsText, '6x3 @ 30kg');
      expect(r.exercisesFor(heavy.id)[0].setsText, '5x3 @ 60kg');
      expect(r.exercisesFor(heavy.id)[2].setsText, '12x2'); // new: main sets

      // Removing in any version removes it everywhere (and its overrides).
      final v2 = r.exercisesFor(heavy.id)..removeAt(1);
      syncRoutineView(r, heavy.id, v2);
      expect(r.exercises.map((e) => e.id), ['bench', 'dips']);
      expect(heavy.sets.containsKey('ohp'), isFalse);

      // Main edits do not touch a variant's override.
      final m = r.exercisesFor(null);
      m[0].setList = expandSets(12, 3, 35);
      syncRoutineView(r, null, m);
      expect(r.exercises[0].setsText, '12x3 @ 35kg');
      expect(r.exercisesFor(heavy.id)[0].setsText, '5x3 @ 60kg');
    });

    test('quick log of a variant logs its sets and name', () {
      final r = pushDay();
      final heavy = r.variants.single;
      final w = quickLogWorkout(
        session: r,
        date: '2026-10-05',
        startMinute: 18 * 60,
        endMinute: 19 * 60,
        variantId: heavy.id,
      );
      expect((w.variantId, w.variantName), (heavy.id, 'Heavy'));
      expect(w.exercises[0].setsText, '5x3 @ 60kg');
    });
  });

  group('variants: screens', () {
    testWidgets('session page (planned): chips, switching applies the sets, targets per variant, Start workout', (
      tester,
    ) async {
      final r = pushDay();
      final heavy = r.variants.single;
      final w = Workout.plan(routine: r, now: runStart);
      await tester.pumpWidget(
        MaterialApp(
          home: SessionScreen(
            workout: w,
            clock: () => runNow,
            history: () async => [previousRun(r)],
            routineLoader: () async => r,
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('variant-chips')), findsOneWidget);
      expect(find.byKey(const ValueKey('start-workout')), findsOneWidget);
      expect(find.text('0/2 exercises complete'), findsOneWidget);
      expect(find.byKey(ValueKey('target-line-${w.exercises[0].id}')), findsOneWidget);

      await tester.tap(find.byKey(ValueKey('variant-${heavy.id}')));
      await tester.pumpAndSettle();
      expect(w.variantId, heavy.id);
      expect(w.exercises[0].setsText, '5x3 @ 60kg');
      // No Heavy result yet: no targets (never another variant's).
      expect(find.byKey(ValueKey('target-line-${w.exercises[0].id}')), findsNothing);
      expect(find.text('Start workout - Heavy'), findsOneWidget);
    });

    testWidgets('session page (running): elapsed clock, no variant chips', (tester) async {
      final r = pushDay();
      final w = runningWorkout(r);
      await tester.pumpWidget(
        MaterialApp(
          home: SessionScreen(
            workout: w,
            clock: () => runNow,
            history: () async => const [],
            routineLoader: () async => r,
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('23:30'), findsOneWidget);
      expect(find.byKey(const ValueKey('variant-chips')), findsNothing);
      expect(find.byKey(const ValueKey('start-workout')), findsNothing);
    });

    testWidgets('session page (done): total active time', (tester) async {
      final r = pushDay();
      final w = previousRun(r);
      await tester.pumpWidget(
        MaterialApp(
          home: SessionScreen(workout: w, history: () async => const [], routineLoader: () async => r),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('active-total')), findsOneWidget);
      expect(find.text('Active 13:00 over 6 sets'), findsOneWidget);
    });

    testWidgets('Start later with a variant chip passes the variant', (tester) async {
      final r = pushDay();
      final heavy = r.variants.single;
      String? got = 'unset';
      final ops = SessionOps(
        schedule: (id, date, {variantId}) async {
          got = variantId;
          return null;
        },
        begin: (w) async => null,
        save: (w) async {},
        open: (c, w) async {},
        gyms: () async => const [],
        fix: () async => null,
        clock: () => DateTime(2026, 10, 20, 12),
      );
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (c) => TextButton(
                onPressed: () => sessionPicked(c, r, date: '2026-10-22', ops: ops),
                child: const Text('go'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('go'));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(ValueKey('variant-${heavy.id}')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('action-startLater')));
      await tester.pumpAndSettle();
      expect(got, heavy.id);
    });

    testWidgets('session editor: chips switch the list to a variant; + Variant creates one', (tester) async {
      final r = pushDay();
      final heavy = r.variants.single;
      await tester.pumpWidget(
        MaterialApp(
          home: SessionEditorScreen(routine: r, others: const []),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('10x3 @ 40kg'), findsOneWidget);
      await tester.tap(find.byKey(ValueKey('variant-${heavy.id}')));
      await tester.pumpAndSettle();
      expect(find.text('5x3 @ 60kg'), findsOneWidget);
      expect(find.textContaining('Editing "Heavy"'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('variant-add')));
      await tester.pumpAndSettle();
      await tester.enterText(find.byKey(const ValueKey('variant-name')), 'heavy');
      await tester.pump();
      expect(find.textContaining('already a variant'), findsOneWidget);
      await tester.enterText(find.byKey(const ValueKey('variant-name')), 'Deload');
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('variant-create')));
      await tester.pumpAndSettle();
      expect(r.variants.map((v) => v.name), ['Heavy', 'Deload']);
      // Started from Heavy (the selected one).
      expect(r.exercisesFor(r.variants.last.id)[0].setsText, '5x3 @ 60kg');
      expect(find.textContaining('Editing "Deload"'), findsOneWidget);
    });

    testWidgets('long press a variant chip: rename', (tester) async {
      final r = pushDay();
      final heavy = r.variants.single;
      await tester.pumpWidget(
        MaterialApp(
          home: SessionEditorScreen(routine: r, others: const []),
        ),
      );
      await tester.pumpAndSettle();
      await tester.longPress(find.byKey(ValueKey('variant-${heavy.id}')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('variant-rename')));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField).last, 'Strength');
      await tester.tap(find.text('OK'));
      await tester.pumpAndSettle();
      expect(heavy.name, 'Strength');
      expect(find.text('Strength'), findsOneWidget);
    });
  });

  group('W-3 bars in the card, save as new normal', () {
    SessionRun runOf(Workout w, Routine? r, List<String> saved) => SessionRun(
      workout: w,
      clock: () => runNow,
      routine: r,
      saveRoutine: r == null ? null : () async => saved.add('saved'),
    );

    Future<void> open(WidgetTester t, Exercise e) async {
      await t.tap(find.byKey(ValueKey('exercise-${e.id}')));
      await t.pumpAndSettle();
    }

    testWidgets('the open card shows the bars (planned and running); + adds a set to this workout only', (t) async {
      await _tall(t);
      final r = pushDay();
      final w = Workout.plan(routine: r, now: runStart);
      final a = w.exercises[0];
      await t.pumpWidget(_list(w.exercises, runOf(w, r, [])));
      await open(t, a);
      expect(find.byKey(ValueKey('card-bars-${a.id}')), findsOneWidget);
      expect(find.byKey(ValueKey('set-row-${a.id}-0')), findsNothing); // planned: the bars are the sets
      await t.tap(find.byKey(const ValueKey('set-bar-add')));
      await t.pumpAndSettle();
      expect(a.setList, hasLength(4));
      expect(r.exercises[0].setList, hasLength(3)); // template untouched

      final run = runningWorkout(r);
      await t.pumpWidget(_list(run.exercises, runOf(run, r, [])));
      await open(t, run.exercises[0]);
      expect(find.byKey(ValueKey('card-bars-${run.exercises[0].id}')), findsOneWidget);
      expect(find.byKey(ValueKey('done-set-${run.exercises[0].id}')), findsOneWidget);
    });

    testWidgets('follow inside the card; differ detection; save as new normal writes Main, Undo restores', (t) async {
      await _tall(t);
      final r = pushDay();
      final w = Workout.plan(routine: r, now: runStart);
      final a = w.exercises[0];
      final saved = <String>[];
      await t.pumpWidget(_list(w.exercises, runOf(w, r, saved)));
      await open(t, a);
      expect(find.byKey(ValueKey('normal-${a.id}')), findsNothing); // same as the template
      t.state<SetBarsEditorState>(find.byKey(ValueKey('card-bars-${a.id}'))).step(1, 1);
      await t.pumpAndSettle();
      expect([for (final s in a.setList) s.weightKg], [40, 42.5, 42.5]);
      expect(r.exercises[0].setsText, '10x3 @ 40kg'); // never silent
      expect(find.byKey(ValueKey('normal-${a.id}')), findsOneWidget);

      await t.tap(find.byKey(ValueKey('normal-${a.id}')));
      await t.pumpAndSettle();
      expect([for (final s in r.exercises[0].setList) s.weightKg], [40, 42.5, 42.5]);
      expect(r.exercises[0].setList.every((s) => s.doneAt == null), isTrue);
      expect(saved, hasLength(1));
      expect(find.byKey(ValueKey('normal-${a.id}')), findsNothing);
      expect(find.textContaining('new normal for Push day'), findsOneWidget);

      await t.tap(find.text('UNDO'));
      await t.pumpAndSettle();
      expect(r.exercises[0].setsText, '10x3 @ 40kg');
      expect(saved, hasLength(2));
    });

    testWidgets('a variant workout writes the variant, Main stays', (t) async {
      await _tall(t);
      final r = pushDay();
      final heavy = r.variants.single;
      final w = Workout.plan(routine: r, now: runStart, variantId: heavy.id);
      final a = w.exercises[0];
      await t.pumpWidget(_list(w.exercises, runOf(w, r, [])));
      await open(t, a);
      t.state<SetBarsEditorState>(find.byKey(ValueKey('card-bars-${a.id}'))).step(0, -1, SetBarMode.reps);
      await t.pumpAndSettle();
      await t.tap(find.byKey(ValueKey('normal-${a.id}')));
      await t.pumpAndSettle();
      expect(r.exercisesFor(heavy.id)[0].setsText, '4x3 @ 60kg');
      expect(r.exercises[0].setsText, '10x3 @ 40kg');
    });

    testWidgets('the pen expands the card further; Just this workout leaves the template', (t) async {
      await _tall(t);
      final r = pushDay();
      final w = Workout.plan(routine: r, now: runStart);
      final a = w.exercises[0];
      await t.pumpWidget(_list(w.exercises, runOf(w, r, [])));
      await open(t, a);
      await t.tap(find.byKey(ValueKey('edit-${a.id}')));
      await t.pumpAndSettle();
      expect(find.byKey(const ValueKey('inline-editor')), findsOneWidget);
      expect(find.byType(BottomSheet), findsNothing); // in place, no sheet
      expect(find.byKey(ValueKey('card-bars-${a.id}')), findsNothing); // the editor has its own bars
      await t.enterText(find.byKey(const ValueKey('exercise-name')), 'Incline bench');
      await t.tap(find.byKey(const ValueKey('edit-just-this')));
      await t.pumpAndSettle();
      expect(w.exercises[0].name, 'Incline bench');
      expect(w.exercises[0].id, a.id);
      expect(r.exercises[0].name, 'Bench press');
      expect(find.byKey(const ValueKey('inline-editor')), findsNothing);
      expect(find.byKey(ValueKey('card-bars-${a.id}')), findsOneWidget); // back to the open card
    });

    testWidgets('pen + Save as new normal writes the session exercise; no session = no option', (t) async {
      await _tall(t);
      final r = pushDay();
      final w = Workout.plan(routine: r, now: runStart);
      final a = w.exercises[0];
      await t.pumpWidget(_list(w.exercises, runOf(w, r, [])));
      await open(t, a);
      await t.tap(find.byKey(ValueKey('edit-${a.id}')));
      await t.pumpAndSettle();
      await t.enterText(find.byKey(const ValueKey('exercise-name')), 'Incline bench');
      await t.tap(find.byKey(const ValueKey('edit-new-normal')));
      await t.pumpAndSettle();
      expect(r.exercises[0].name, 'Incline bench');
      expect(r.exercises[0].id, 'bench');
      expect(r.exercises[0].setsText, '10x3 @ 40kg');

      final adHoc = Workout.plan(now: runStart)..exercises = [Exercise(name: 'Curl', reps: 12, sets: 2)];
      await t.pumpWidget(_list(adHoc.exercises, runOf(adHoc, null, [])));
      await open(t, adHoc.exercises[0]);
      t.state<SetBarsEditorState>(find.byType(SetBarsEditor)).step(0, 1);
      await t.pumpAndSettle();
      expect(find.byKey(ValueKey('normal-${adHoc.exercises[0].id}')), findsNothing);
      await t.tap(find.byKey(ValueKey('edit-${adHoc.exercises[0].id}')));
      await t.pumpAndSettle();
      expect(find.byKey(const ValueKey('edit-just-this')), findsOneWidget);
      expect(find.byKey(const ValueKey('edit-new-normal')), findsNothing);
    });

    test('pure: template pairing, differ, write sets only / everything', () {
      final r = pushDay();
      final w = Workout.plan(routine: r, now: runStart);
      final a = w.exercises[0];
      expect(templateExercise(r, null, a, w.exercises)!.id, 'bench');
      expect(setsDifferFrom(templateExercise(r, null, a)!, a), isFalse);
      a.setList.add(SetEntry(reps: 10, weightKg: 40));
      expect(setsDifferFrom(templateExercise(r, null, a)!, a), isTrue);
      final snap = routineSnapshot(r);
      writeAsNewNormal(r, null, a, a, setsOnly: true, workoutItems: w.exercises);
      expect(r.exercises[0].setList, hasLength(4));
      restoreRoutine(r, snap);
      expect(r.exercises[0].setList, hasLength(3));
      // Not in the session: added (fresh) as a new exercise.
      final extra = Exercise(name: 'Dips', reps: 12, sets: 2);
      writeAsNewNormal(r, null, extra, extra);
      expect(r.exercises.map((e) => e.name), contains('Dips'));
    });
  });
}
