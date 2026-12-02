// Golden images of 0.12.0 (ADDENDUM W Phase 2 + W-2): the workout page
// with collapsed exercises, an expanded running exercise (done sets, step
// times, targets, Done set), the planned page with variant chips, a past
// session's step times and the set bars with manual dots; light and dark,
// real fonts. Regenerate:
//   flutter test --update-goldens test/v120_golden_test.dart
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gymbuddy/session_screen.dart';
import 'package:gymbuddy/set_bars.dart';
import 'package:gymbuddy/workout_model.dart';

import 'today_fakes.dart' show goldenTheme;
import 'today_golden_test.dart' show loadRealFonts;
import 'v120_ui_test.dart' show previousRun, pushDay, runNow, runningWorkout;

const _shot = ValueKey('shot');

Future<void> _size(WidgetTester t, Size logical, {double dpr = 2}) async {
  t.view.physicalSize = logical * dpr;
  t.view.devicePixelRatio = dpr;
  addTearDown(t.view.reset);
}

Future<void> _settle(WidgetTester t, [int n = 10]) async {
  for (var i = 0; i < n; i++) {
    await t.pump(const Duration(milliseconds: 100));
  }
}

String _n(String name, Brightness b) => b == Brightness.dark ? '${name}_dark' : name;

Widget _app(Widget home, Brightness b) => RepaintBoundary(
  key: _shot,
  child: MaterialApp(
    debugShowCheckedModeBanner: false,
    theme: goldenTheme(Brightness.light),
    darkTheme: goldenTheme(Brightness.dark),
    themeMode: b == Brightness.dark ? ThemeMode.dark : ThemeMode.light,
    home: home,
  ),
);

/// Real shadows for these images (the test default draws outlines).
Future<void> _shadows(Future<void> Function() body) async {
  debugDisableShadows = false;
  try {
    await body();
  } finally {
    debugDisableShadows = true;
  }
}

void main() {
  setUpAll(loadRealFonts);

  Future<void> golden(WidgetTester t, String name) =>
      expectLater(find.byKey(_shot), matchesGoldenFile('goldens/v120_$name.png'));

  for (final b in Brightness.values) {
    testWidgets('golden running: collapsed and expanded ${b.name}', (t) => _shadows(() async {
      await _size(t, const Size(400, 1300));
      final r = pushDay();
      final w = runningWorkout(r);
      await t.pumpWidget(
        _app(
          SessionScreen(
            workout: w,
            clock: () => runNow,
            history: () async => [previousRun(r)],
            routineLoader: () async => r,
          ),
          b,
        ),
      );
      await _settle(t);
      await golden(t, _n('run_collapsed', b));
      await t.tap(find.byKey(ValueKey('exercise-${w.exercises[0].id}')));
      await _settle(t);
      await golden(t, _n('run_expanded', b));
    }));

    testWidgets('golden planned with variant chips ${b.name}', (t) => _shadows(() async {
      await _size(t, const Size(400, 900));
      final r = pushDay();
      final w = Workout.plan(routine: r, now: runNow);
      await t.pumpWidget(
        _app(
          SessionScreen(
            workout: w,
            clock: () => runNow,
            history: () async => [previousRun(r)],
            routineLoader: () async => r,
          ),
          b,
        ),
      );
      await _settle(t);
      await golden(t, _n('planned_variants', b));
    }));

    testWidgets('golden planned expanded and edit-expanded ${b.name}', (t) => _shadows(() async {
      await _size(t, const Size(400, 1700));
      final r = pushDay();
      final w = Workout.plan(name: r.name, routine: r, now: runNow);
      await t.pumpWidget(
        _app(
          SessionScreen(
            workout: w,
            clock: () => runNow,
            history: () async => [previousRun(r)],
            routineLoader: () async => r,
            saveRoutine: (_) async {},
          ),
          b,
        ),
      );
      await _settle(t);
      await t.tap(find.byKey(ValueKey('exercise-${w.exercises[0].id}')));
      await _settle(t);
      await golden(t, _n('planned_expanded', b));
      await t.tap(find.byKey(ValueKey('edit-${w.exercises[0].id}')));
      await _settle(t);
      await golden(t, _n('edit_expanded', b));
    }));

    testWidgets('golden past session step times ${b.name}', (t) => _shadows(() async {
      await _size(t, const Size(400, 1000));
      final r = pushDay();
      final w = previousRun(r);
      await t.pumpWidget(
        _app(SessionScreen(workout: w, history: () async => const [], routineLoader: () async => r), b),
      );
      await _settle(t);
      await t.tap(find.byKey(ValueKey('exercise-${w.exercises[0].id}')));
      await _settle(t);
      await golden(t, _n('past_steps', b));
    }));
  }

  testWidgets('golden set bars with manual dots', (t) => _shadows(() async {
    await _size(t, const Size(400, 420));
    final sets = [
      SetEntry(reps: 10, weightKg: 40, repsManual: true, weightManual: true),
      SetEntry(reps: 10, weightKg: 42.5, weightManual: true),
      SetEntry(reps: 10, weightKg: 42.5),
      SetEntry(reps: 8, weightKg: 50, weightManual: true, repsManual: true),
      SetEntry(reps: 8, weightKg: 50),
    ];
    await t.pumpWidget(
      _app(
        Scaffold(
          body: Padding(
            padding: const EdgeInsets.all(16),
            child: SetBarsEditor(sets: sets, onChanged: (_) {}),
          ),
        ),
        Brightness.light,
      ),
    );
    await _settle(t);
    await golden(t, 'set_bars_manual');
  }));
}


