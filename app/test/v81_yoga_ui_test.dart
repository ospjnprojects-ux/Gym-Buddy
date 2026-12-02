// 0.8.1 YOGA SCREENS (ADDENDUM P, Phone UI): the yoga editor (sessions and
// blocks), the run screen (bars, countdown + pose name, drum / bell cues,
// pause / resume / stop, the '+' bar), language switching, Settings, the
// Timeline / library displays, audits and golden images in the three
// scripts. Clock-independent: the run screen gets a fake clock and fake
// sounds. Regenerate the images:
//   flutter test --update-goldens test/v81_yoga_ui_test.dart
import 'dart:io';

import 'package:flutter/gestures.dart' show kLongPressTimeout;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_test/flutter_test.dart' as ft show testWidgets;
import 'package:gymbuddy/presets/yoga_poses.dart';
import 'package:gymbuddy/screens.dart';
import 'package:gymbuddy/session_screen.dart';
import 'package:gymbuddy/session_style.dart';
import 'package:gymbuddy/sessions_library.dart';
import 'package:gymbuddy/timeline/item_count.dart';
import 'package:gymbuddy/today/day_bars.dart' show WorkoutDetails;
import 'package:gymbuddy/today/session_action_sheet.dart' show quickLogWorkout;
import 'package:gymbuddy/workout_model.dart';
import 'package:gymbuddy/yoga_editor.dart';
import 'package:gymbuddy/yoga_run_screen.dart';
import 'package:gymbuddy/yoga_sounds.dart';
import 'package:gymbuddy/yoga_terms.dart';
import 'package:gymbuddy/yoga_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart' show databaseFactory, databaseFactoryFfiNoIsolate;

import 'settings_scroll.dart';
import 'test_support.dart';
import 'today_fakes.dart' show goldenTheme;
import 'today_golden_test.dart' show loadRealFonts;

// ------------------------------------------------------------------ fonts

/// Roboto, Material icons and Nirmala UI (Devanagari / Telugu) when present.
Future<void> loadYogaFonts() => loadRealFonts();

ThemeData _theme(Brightness b) => goldenTheme(b);

// ------------------------------------------------------------------ data

final t0 = DateTime(2026, 10, 8, 7);

YogaPose _p(String key, int hold) => poseDefByKey(key)!.toPose(holdS: hold);

/// Tadasana 10 s, Bhujangasana 20 s.
YogaBlock _two({int sets = 2, int transition = 5}) =>
    YogaBlock(poses: [_p('tadasana', 10), _p('bhujangasana', 20)], sets: sets, transitionS: transition);

YogaBlock _morning() => YogaBlock(
  poses: [
    _p('pranamasana', 15),
    _p('tadasana', 30),
    _p('vrksasana', 30),
    _p('bhujangasana', 30),
    _p('adho_mukha_svanasana', 45),
    _p('balasana', 60),
  ],
  sets: 3,
);

Routine _yogaSession() => Routine(
  id: 'yoga-1',
  name: 'Morning flow',
  description: 'Slow, steady breath',
  color: '#6D55F5',
  icon: 'self_improvement',
  kind: kindYoga,
  yoga: _morning(),
);

// ---------------------------------------------------------------- harness

Future<void> _phone(WidgetTester tester, {double height = 892, double dpr = 1.25}) async {
  tester.view.physicalSize = Size(412 * dpr, height * dpr);
  tester.view.devicePixelRatio = dpr;
  addTearDown(tester.view.reset);
}

/// Pumps a few frames without waiting to settle (the run screen ticks).
Future<void> _frames(WidgetTester tester, [int n = 6]) async {
  for (var i = 0; i < n; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

class _Run {
  DateTime now = t0;
  final sounds = FakeYogaSounds();
  int saves = 0;
  YogaRunExit? exit;
  bool popped = false;
}

/// Opens [YogaRunScreen] for [b] (fake clock / sounds) from a button.
Future<_Run> _openRun(WidgetTester tester, YogaBlock b, {Brightness br = Brightness.light, String title = 'Morning flow'}) async {
  final r = _Run();
  await tester.pumpWidget(
    MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: _theme(br),
      home: Builder(
        builder: (c) => Scaffold(
          body: Center(
            child: TextButton(
              onPressed: () async {
                r.exit = await Navigator.of(c).push<YogaRunExit>(
                  MaterialPageRoute(
                    builder: (_) => YogaRunScreen(
                      block: b,
                      title: title,
                      onSave: () async => r.saves++,
                      clock: () => r.now,
                      sounds: r.sounds,
                      wakelock: false,
                    ),
                  ),
                );
                r.popped = true;
              },
              child: const Text('open'),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.text('open'));
  await _frames(tester, 6);
  return r;
}

/// Moves the fake clock to t0 + [s] seconds and lets the screen tick.
Future<void> _at(WidgetTester tester, _Run r, num s) async {
  r.now = t0.add(Duration(milliseconds: (s * 1000).round()));
  await tester.pump(const Duration(milliseconds: 120));
  await tester.pump(const Duration(milliseconds: 120));
}

String _big(WidgetTester tester) => tester.widget<Text>(find.byKey(const ValueKey('run-big'))).textSpan!.toPlainText();

double _fill(WidgetTester tester, int i) => tester.widget<PoseBar>(find.byKey(ValueKey('run-bar-$i'))).fill;

/// Disposes the screen (its ticker) before the test ends.
Future<void> _close(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox());
  await tester.pump();
}

/// Opens [open] from a button in a plain app.
Future<void> _open(WidgetTester tester, Future<void> Function(BuildContext) open, {Brightness b = Brightness.light}) async {
  await tester.pumpWidget(
    MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: _theme(b),
      home: Builder(
        builder: (c) => Scaffold(
          body: Center(child: TextButton(onPressed: () => open(c), child: const Text('open'))),
        ),
      ),
    ),
  );
  await tester.tap(find.text('open'));
  await tester.pumpAndSettle();
}

void main() {
  setUpAll(() => databaseFactory = databaseFactoryFfiNoIsolate);
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    FakeYogaSettings.reset();
    YogaPrefs.store = FakeYogaSettings(uid: 'test');
    YogaPrefs.language.value = YogaLanguage.en;
  });
  tearDown(() {
    YogaPrefs.store = PrefsYogaSettings();
    YogaPrefs.language.value = YogaLanguage.defaultLanguage;
    YogaRunScreen.debugClock = null;
    YogaRunScreen.debugSounds = null;
    YogaRunScreen.debugWakelock = true;
  });

  // ------------------------------------------------------------ run screen

  group('run screen', () {
    testWidgets('bars fill bottom-up, done bars stay filled, cues drum / drum / bell in order', (tester) async {
      await _phone(tester);
      final b = _two();
      final r = await _openRun(tester, b);
      expect(_big(tester), '00:10   Tadasana');
      expect(_fill(tester, 0), 0);
      expect(find.byKey(const ValueKey('run-plus')), findsOneWidget);

      await _at(tester, r, 5);
      expect(_big(tester), '00:05   Tadasana');
      expect(_fill(tester, 0), closeTo(0.5, 0.02));
      expect(_fill(tester, 1), 0);

      await _at(tester, r, 10); // hold over: drum, then the calm gap
      expect(r.sounds.played, [YogaCue.drum]);
      expect(b.results![0][0], 10);
      expect(r.saves, greaterThanOrEqualTo(1));
      expect(_fill(tester, 0), 1);
      expect(_big(tester), '00:05   Bhujangasana'); // the gap names the next pose

      await _at(tester, r, 25);
      expect(_big(tester), '00:10   Bhujangasana');
      expect(_fill(tester, 0), 1); // done stays filled
      expect(_fill(tester, 1), closeTo(0.5, 0.02));

      await _at(tester, r, 35);
      expect(r.sounds.played, [YogaCue.drum, YogaCue.drum]);
      await _at(tester, r, 40); // the set's last gap is over: bell, set 2 begins
      expect(r.sounds.played, [YogaCue.drum, YogaCue.drum, YogaCue.bell]);
      expect(find.text('Set 2 / 2'), findsOneWidget);
      expect(_fill(tester, 0), 0);
      expect(_big(tester), '00:10   Tadasana');
      await _close(tester);
    });

    testWidgets('pause / resume: paused time does not count; no cue while paused', (tester) async {
      await _phone(tester);
      final r = await _openRun(tester, _two());
      await _at(tester, r, 4);
      await tester.tap(find.byKey(const ValueKey('run-pause')));
      await tester.pump();
      expect(find.text('Resume'), findsOneWidget);
      await _at(tester, r, 90);
      expect(_big(tester), '00:06   Tadasana');
      expect(r.sounds.played, isEmpty);
      await tester.tap(find.byKey(const ValueKey('run-pause')));
      await tester.pump();
      expect(find.text('Pause'), findsOneWidget);
      await _at(tester, r, 91);
      expect(_big(tester), '00:05   Tadasana');
      await _close(tester);
    });

    testWidgets('locked screen / background: catches up by timestamps, old cues are not replayed', (tester) async {
      await _phone(tester);
      final b = _two(sets: 3);
      final r = await _openRun(tester, b);
      await _at(tester, r, 100); // 100 s later at once: set 1 (40 s) + set 2 (40 s) + 20 s
      expect(r.sounds.played, isEmpty); // nothing from long ago
      expect(find.text('Set 3 / 3'), findsOneWidget);
      expect(b.results![1], [10, 20]);
      expect(_big(tester), '00:15   Bhujangasana');
      await _close(tester);
    });

    testWidgets('early stop asks, keeps what was held; Close leaves without finishing', (tester) async {
      await _phone(tester);
      final b = _two();
      final r = await _openRun(tester, b);
      await _at(tester, r, 7);
      await tester.tap(find.byKey(const ValueKey('run-stop')));
      await _frames(tester, 4);
      expect(find.text('Stop here?'), findsOneWidget);
      await _at(tester, r, 30); // paused while asking
      await tester.tap(find.byKey(const ValueKey('run-stop-confirm')));
      await _frames(tester, 4);
      expect(b.results![0][0], 7);
      expect(b.results![0][1], isNull);
      expect(find.byKey(const ValueKey('run-finish')), findsOneWidget);
      expect(find.byKey(const ValueKey('run-pause')), findsNothing);
      expect(tester.widget<PlusBar>(find.byKey(const ValueKey('run-plus'))).enabled, isFalse);
      await tester.tap(find.byKey(const ValueKey('run-close')));
      await _frames(tester, 6);
      expect((r.popped, r.exit), (true, YogaRunExit.close));
    });

    testWidgets("'Keep going' resumes where it was", (tester) async {
      await _phone(tester);
      final r = await _openRun(tester, _two());
      await _at(tester, r, 3);
      await tester.tap(find.byKey(const ValueKey('run-stop')));
      await _frames(tester, 4);
      await _at(tester, r, 50);
      await tester.tap(find.byKey(const ValueKey('run-keep-going')));
      await _frames(tester, 4);
      await _at(tester, r, 51);
      expect(_big(tester), '00:06   Tadasana');
      await _close(tester);
    });

    testWidgets("the '+' bar repeats the set after the last one; Finish returns finish", (tester) async {
      await _phone(tester);
      final b = _two(sets: 1, transition: 0);
      final r = await _openRun(tester, b);
      await _at(tester, r, 10);
      await _at(tester, r, 30); // last hold and the set end at once: the bell covers it
      expect(r.sounds.played, [YogaCue.drum, YogaCue.bell]);
      expect(find.byKey(const ValueKey('run-finish')), findsOneWidget);
      expect(tester.widget<PlusBar>(find.byKey(const ValueKey('run-plus'))).prominent, isTrue);
      await tester.tap(find.byKey(const ValueKey('run-plus')));
      await _frames(tester, 6);
      expect(b.sets, 2);
      expect(_big(tester), '00:10   Tadasana');
      expect(find.text('Set 2 / 2'), findsOneWidget);
      await _at(tester, r, 60);
      expect(b.allDone, isTrue);
      expect(b.results, [
        [10, 20],
        [10, 20],
      ]);
      await tester.tap(find.byKey(const ValueKey('run-finish')));
      await _frames(tester, 6);
      expect(r.exit, YogaRunExit.finish);
    });

    testWidgets('+ while running adds one more round to the end', (tester) async {
      await _phone(tester);
      final b = _two(sets: 1);
      final r = await _openRun(tester, b);
      await _at(tester, r, 2);
      await tester.tap(find.byKey(const ValueKey('run-plus')));
      await _frames(tester, 2);
      expect(b.sets, 2);
      expect(find.text('Set 1 / 2'), findsOneWidget);
      await _close(tester);
    });

    testWidgets('language bar switches the pose name and the terms at once (persisted)', (tester) async {
      await _phone(tester);
      final r = await _openRun(tester, _two());
      await _at(tester, r, 1);
      await tester.tap(find.byKey(const ValueKey('yoga-lang-sa')));
      await _frames(tester, 3);
      expect(_big(tester), '00:09   ताडासन');
      expect(find.text('सेट 1 / 2'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('yoga-lang-te')));
      await _frames(tester, 3);
      expect(_big(tester), '00:09   తాడాసనం');
      expect(find.text('సెట్ 1 / 2'), findsOneWidget);
      expect(await YogaPrefs.store.language(), YogaLanguage.te);
      await _close(tester);
    });

    testWidgets('no vibration: the run never fires a haptic', (tester) async {
      final calls = <String>[];
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (c) async {
        if (c.method == 'HapticFeedback.vibrate') calls.add('${c.arguments}');
        return null;
      });
      addTearDown(() => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, null));
      await _phone(tester);
      final r = await _openRun(tester, _two());
      for (final s in [5, 10, 15, 35, 40]) {
        await _at(tester, r, s);
      }
      await tester.tap(find.byKey(const ValueKey('run-pause')));
      await tester.pump();
      expect(r.sounds.played, isNotEmpty);
      expect(calls, isEmpty);
      await _close(tester);
    });
  });

  // ---------------------------------------------------------------- editor

  group('editor', () {
    testWidgets('Add yoga block: search in any script, add several, hold chips, saved item', (tester) async {
      await _phone(tester, height: 1000, dpr: 2.5);
      Exercise? saved;
      await _open(tester, (c) async => saved = await showYogaPicker(c));
      // The search opens by itself on a new, empty block.
      await tester.enterText(find.byKey(const ValueKey('yoga-search')), 'cobra');
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('yoga-pick-bhujangasana')), findsOneWidget);
      expect(find.byKey(const ValueKey('yoga-pick-savasana')), findsNothing);
      // Each result shows the three names.
      final tile = find.byKey(const ValueKey('yoga-pick-bhujangasana'));
      expect(find.descendant(of: tile, matching: find.text('Bhujangasana')), findsOneWidget);
      expect(find.descendant(of: tile, matching: find.textContaining('भुजङ्गासन')), findsOneWidget);
      expect(find.descendant(of: tile, matching: find.textContaining('భుజంగాసనం')), findsOneWidget);
      await tester.tap(tile);
      await tester.pump();
      await tester.enterText(find.byKey(const ValueKey('yoga-search')), 'ताड'); // Devanagari
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('yoga-pick-tadasana')));
      await tester.pump();
      expect(find.text('+ 2 poses'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('pose-search-done')));
      await tester.pumpAndSettle();
      expect(find.text('Bhujangasana'), findsOneWidget);
      // The hold sheet: quick chip 1:00.
      await tester.tap(find.byKey(const ValueKey('yoga-pose-tap-0')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('hold-quick-60')));
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('hold-done')));
      await tester.pumpAndSettle();
      expect(find.descendant(of: find.byKey(const ValueKey('yoga-hold-0')), matching: find.text('1:00')), findsOneWidget);
      // Sets 1 -> 2: total = 2 x (60 + 30 + 2 x 5) = 200 s.
      await tester.tap(find.descendant(of: find.byKey(const ValueKey('yoga-sets')), matching: find.byIcon(Icons.add)));
      await tester.pump();
      expect(find.text('2 poses  ·  3:20'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('yoga-save')));
      await tester.pumpAndSettle();
      expect(saved!.isYoga, isTrue);
      expect(saved!.yoga.poses.map((p) => (p.key, p.holdS)), [('bhujangasana', 60), ('tadasana', 30)]);
      expect((saved!.yoga.sets, saved!.yoga.transitionS, saved!.yoga.results), (2, 5, null));
      expect(saved!.name, 'Yoga');
    });

    testWidgets('a custom pose is stored in the yoga language (Sanskrit by default)', (tester) async {
      YogaPrefs.language.value = YogaLanguage.sa;
      await _phone(tester, height: 1000, dpr: 2.5);
      Exercise? saved;
      await _open(tester, (c) async => saved = await showYogaPicker(c));
      await tester.enterText(find.byKey(const ValueKey('yoga-search')), 'पार्श्वफलकासन');
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('yoga-custom')));
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('pose-search-done')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('yoga-save')));
      await tester.pumpAndSettle();
      final p = saved!.yoga.poses.single;
      expect((p.key, p.names['sa'], p.names['en'], p.holdS), (null, 'पार्श्वफलकासन', '', defaultHoldS));
      expect(saved!.name, 'पार्श्वफलकासन');
    });

    testWidgets('hold-drag a pose to the bin removes it; Undo puts it back in place', (tester) async {
      await _phone(tester, height: 1000, dpr: 2.5);
      final item = Exercise(name: 'Block', type: typeYoga, yoga: _two());
      Exercise? saved;
      await _open(tester, (c) async => saved = await showYogaEditor(c, item));
      final g = await tester.startGesture(tester.getCenter(find.text('Tadasana')));
      await tester.pump(kLongPressTimeout + const Duration(milliseconds: 100));
      await g.moveBy(const Offset(0, -10));
      await tester.pump(const Duration(milliseconds: 300));
      await g.moveTo(tester.getCenter(find.byKey(const ValueKey('dustbin'))));
      await tester.pump();
      expect(find.text('Release to delete'), findsOneWidget);
      await g.up();
      await tester.pumpAndSettle();
      expect(find.text('Tadasana'), findsNothing);
      await tester.tap(find.text('UNDO'));
      await tester.pumpAndSettle();
      expect(find.text('Tadasana'), findsOneWidget);
      expect(tester.getTopLeft(find.text('Tadasana')).dy, lessThan(tester.getTopLeft(find.text('Bhujangasana')).dy));
      await tester.tap(find.byKey(const ValueKey('yoga-save')));
      await tester.pumpAndSettle();
      expect(saved!.id, item.id);
      expect(saved!.yoga.poses.map((p) => p.key), ['tadasana', 'bhujangasana']);
    });

    testWidgets('reorder by the drag handle', (tester) async {
      await _phone(tester, height: 1000, dpr: 2.5);
      final item = Exercise(name: 'Block', type: typeYoga, yoga: _two());
      Exercise? saved;
      await _open(tester, (c) async => saved = await showYogaEditor(c, item));
      final handle = find.descendant(
        of: find.byKey(const ValueKey('yoga-pose-tap-0')),
        matching: find.byIcon(Icons.drag_indicator),
      );
      await tester.timedDrag(handle, const Offset(0, 160), const Duration(milliseconds: 400));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('yoga-save')));
      await tester.pumpAndSettle();
      expect(saved!.yoga.poses.map((p) => p.key), ['bhujangasana', 'tadasana']);
    });

    testWidgets('yoga session: chooser in the library, plan card, terms follow the language bar', (tester) async {
      await _phone(tester, height: 1000, dpr: 2.5);
      await tester.pumpWidget(
        MaterialApp(theme: _theme(Brightness.light), home: SessionsLibraryScreen(loader: () async => [])),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('empty-new-session')));
      await tester.pumpAndSettle();
      expect(find.text('Gym session'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('new-kind-yoga')));
      await tester.pumpAndSettle();
      expect(find.text('New yoga session'), findsOneWidget);
      expect(find.byKey(const ValueKey('yoga-plan')), findsOneWidget);
      expect(find.byKey(const ValueKey('session-estimate')), findsNothing); // the plan's own time
      expect(find.text('Set'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('yoga-lang-sa')));
      await tester.pumpAndSettle();
      expect(find.text('सेट'), findsOneWidget);
      expect(find.text('समय'), findsOneWidget);
      expect(find.text('Transition'), findsOneWidget); // app chrome stays
      await tester.tap(find.byKey(const ValueKey('yoga-lang-te')));
      await tester.pumpAndSettle();
      expect(find.text('సెట్'), findsOneWidget);
      expect(YogaPrefs.language.value, YogaLanguage.te);
    });

    testWidgets('yoga session editor: adding poses fills the count chip and the estimate', (tester) async {
      await _phone(tester, height: 1000, dpr: 2.5);
      final r = Routine(name: 'Evening', kind: kindYoga, yoga: YogaBlock(), color: '#6D55F5');
      await tester.pumpWidget(
        MaterialApp(home: SessionEditorScreen(routine: r, others: const [])),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('yoga-add-pose')));
      await tester.pumpAndSettle();
      await tester.enterText(find.byKey(const ValueKey('yoga-search')), 'Child');
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('yoga-pick-balasana')));
      await tester.pump();
      await tester.enterText(find.byKey(const ValueKey('yoga-search')), 'shava');
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('yoga-pick-savasana')));
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('pose-search-done')));
      await tester.pumpAndSettle();
      expect(r.yoga!.poseCount, 2);
      expect(find.descendant(of: find.byType(CountChip), matching: find.textContaining('poses')), findsOneWidget);
      await settleReal(tester, done: () => r.estimatedMin != null);
      await tester.pump(const Duration(seconds: 1));
      expect(r.estimatedMin, isNotNull);
    });
  });

  // ---------------------------------------------------- start / workouts

  group('workouts', () {
    testWidgets('a started yoga session goes straight into its run; Finish ends it (check-in next)', (tester) async {
      await _phone(tester, height: 1000, dpr: 2.5);
      var now = t0;
      final sounds = FakeYogaSounds();
      YogaRunScreen.debugClock = () => now;
      YogaRunScreen.debugSounds = () => sounds;
      YogaRunScreen.debugWakelock = false;
      final w = Workout.plan(routine: Routine(name: 'Flow', kind: kindYoga, yoga: _two(sets: 1)), now: t0)..begin(t0);
      await tester.pumpWidget(MaterialApp(home: SessionScreen(workout: w)));
      await _frames(tester, 8);
      expect(find.byType(YogaRunScreen), findsOneWidget);
      now = t0.add(const Duration(seconds: 40));
      await _frames(tester, 3);
      expect(sounds.played.last, YogaCue.bell);
      await tester.tap(find.byKey(const ValueKey('run-finish')));
      // Saving goes to the (in-process) database: give it real time.
      for (var i = 0; i < 600 && !w.isDone; i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
        await _frames(tester, 2);
      }
      await _frames(tester, 6);
      expect(w.isDone, isTrue);
      expect(w.yoga!.results, [
        [10, 20],
      ]);
      expect(find.byType(YogaRunScreen), findsNothing);
      await tester.pumpWidget(const SizedBox());
      await tester.pump();
    });

    testWidgets('a running yoga workout page: Begin, the plan and the held times', (tester) async {
      await _phone(tester, height: 1000, dpr: 2.5);
      final y = _two()..recordHold(0, 0, 9);
      final w = Workout.plan(routine: Routine(name: 'Flow', kind: kindYoga, yoga: y), now: t0)..begin(t0);
      w.yoga!.recordHold(0, 0, 9); // plan() starts fresh; something was held already
      await tester.pumpWidget(MaterialApp(home: SessionScreen(workout: w)));
      await _frames(tester, 4);
      expect(find.byType(YogaRunScreen), findsNothing); // only a fresh start runs at once
      expect(find.text('Run again'), findsOneWidget);
      expect(find.byKey(const ValueKey('yoga-held-0')), findsOneWidget);
      expect(find.text('Held 0:09'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
      await tester.pump();
    });

    test('quick log of a yoga session marks every hold as done', () {
      final w = quickLogWorkout(
        session: Routine(name: 'Flow', kind: kindYoga, yoga: _two(sets: 2)),
        date: '2026-10-08',
        startMinute: 7 * 60,
        endMinute: 7 * 60 + 30,
      );
      expect(w.isDone, isTrue);
      expect(w.yoga!.allDone, isTrue);
      expect(w.yoga!.results, [
        [10, 20],
        [10, 20],
      ]);
    });
  });

  // ------------------------------------------------------- display (cards)

  group('display', () {
    testWidgets('count chip + Timeline details show yoga in the chosen script', (tester) async {
      final w = Workout.plan(routine: _yogaSession(), now: t0);
      YogaPrefs.language.value = YogaLanguage.sa;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Column(
              children: [
                CountChip(count: workoutCount(w), color: w.color),
                WorkoutDetails(w: w, fg: Colors.black, muted: Colors.grey, accent: Colors.purple),
              ],
            ),
          ),
        ),
      );
      expect(find.text('6 आसन', findRichText: true), findsOneWidget);
      expect(find.text('3 सेट · 6 आसन'), findsOneWidget);
      expect(find.text('भुजङ्गासन'), findsOneWidget);
      expect(find.text('No items yet - add them on the full page or with + on this day.'), findsNothing);
      YogaPrefs.language.value = YogaLanguage.te;
      await tester.pump();
      expect(find.text('6 ఆసనాలు', findRichText: true), findsOneWidget);
      expect(find.text('భుజంగాసనం'), findsOneWidget);
      YogaPrefs.language.value = YogaLanguage.en;
      await tester.pump();
      expect(find.text('6 poses', findRichText: true), findsOneWidget);
      expect(find.text('Bhujangasana'), findsOneWidget);
      expect(find.text('Adho Mukha Svanasana'), findsOneWidget);
    });

    testWidgets('library tile: a yoga session counts its poses', (tester) async {
      YogaPrefs.language.value = YogaLanguage.sa;
      await tester.pumpWidget(MaterialApp(home: Scaffold(body: SessionTile(routine: _yogaSession()))));
      expect(find.text('6 आसन', findRichText: true), findsOneWidget);
    });

    test('labels', () {
      expect(yogaClock(30), '00:30');
      expect(yogaClock(125), '02:05');
      expect(yogaClock(3725), '1:02:05');
      expect(holdLabel(90), '1:30');
      expect(countText((count: 5, caption: 'poses'), YogaLanguage.te), '5 ఆసనాలు');
      expect(countText((count: 4, caption: 'ex'), YogaLanguage.sa), '4 ex');
      final p = _p('bhujangasana', 30);
      expect([for (final l in YogaLanguage.values) yogaName(p, l)], ['भुजङ्गासन', 'భుజంగాసనం', 'Bhujangasana']);
      expect(otherNames(p.names, YogaLanguage.en, main: 'Bhujangasana'), 'भुजङ्गासन  ·  భుజంగాసనం  ·  Cobra pose');
      expect(yogaName(YogaPose.custom('Side plank'), YogaLanguage.sa), 'Side plank'); // falls back
    });
  });

  // -------------------------------------------------------------- settings

  testWidgets('settings: yoga language, sounds on/off and volume persist per user', (tester) async {
    YogaPrefs.store = PrefsYogaSettings(uid: 'u7');
    phoneView(tester); // 0.17.0: the yoga card is far down (Training): scroll to it
    await tester.pumpWidget(const MaterialApp(home: SettingsScreen()));
    await tester.pumpAndSettle();
    await scrollToSetting(tester, 'yoga-settings');
    final card = find.byKey(const ValueKey('yoga-settings'));
    expect(card, findsOneWidget);
    final te = find.descendant(of: card, matching: find.byKey(const ValueKey('yoga-lang-te')));
    await tester.ensureVisible(te);
    await tester.pumpAndSettle();
    await tester.tap(te);
    await tester.pumpAndSettle();
    final slider = find.byKey(const ValueKey('yoga-volume'));
    await tester.ensureVisible(slider);
    await tester.pumpAndSettle();
    await tester.tapAt(tester.getTopLeft(slider) + Offset(tester.getSize(slider).width * 0.25, tester.getSize(slider).height / 2));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.byKey(const ValueKey('yoga-sounds-on')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('yoga-sounds-on')));
    await tester.pumpAndSettle();
    final store = PrefsYogaSettings(uid: 'u7');
    expect(await store.language(), YogaLanguage.te);
    expect(await store.muted(), isTrue);
    expect(await store.volume(), lessThan(defaultYogaVolume));
    expect(await PrefsYogaSettings(uid: 'other').muted(), isFalse); // per user
    expect(tester.widget<Slider>(slider).onChanged, isNull); // muted: slider off
  });

  // ---------------------------------------------------------------- audits

  test('AUDIT: yoga screens use no Wrap chip group, no haptics and no direct audio', () {
    for (final f in ['lib/yoga_ui.dart', 'lib/yoga_editor.dart', 'lib/yoga_run_screen.dart']) {
      final src = File(f).readAsStringSync();
      expect(RegExp(r'\bWrap\(').hasMatch(src), isFalse, reason: f);
      expect(src.contains('Haptics.play') || src.contains('HapticFeedback'), isFalse, reason: f);
      expect(src.contains('AudioPlayer('), isFalse, reason: '$f: sounds only through YogaSounds');
    }
    expect(File('lib/countdown_panel.dart').existsSync(), isFalse); // stand-ins replaced
    expect(File('lib/yoga_sheets.dart').existsSync(), isFalse);
  });

  // ---------------------------------------------------------------- goldens

  group('goldens', () {
    setUpAll(loadYogaFonts);
    void testWidgets(String name, Future<void> Function(WidgetTester) body) => ft.testWidgets(name, (tester) async {
      debugDisableShadows = false;
      try {
        await body(tester);
      } finally {
        debugDisableShadows = true;
      }
    });

    Future<void> golden(WidgetTester tester, String name) =>
        expectLater(find.byType(MaterialApp), matchesGoldenFile('goldens/$name.png'));

    for (final (lang, b) in [
      (YogaLanguage.sa, Brightness.light),
      (YogaLanguage.sa, Brightness.dark),
      (YogaLanguage.te, Brightness.light),
      (YogaLanguage.en, Brightness.dark),
    ]) {
      testWidgets('yoga session editor ${lang.code} ${b.name}', (tester) async {
        YogaPrefs.language.value = lang;
        await _phone(tester, height: 1100);
        await tester.pumpWidget(
          MaterialApp(
            debugShowCheckedModeBanner: false,
            theme: _theme(b),
            home: SessionEditorScreen(routine: _yogaSession(), others: const []),
          ),
        );
        await tester.pumpAndSettle();
        await golden(tester, 'yoga_editor_${lang.code}_${b.name}');
      });
    }

    for (final (lang, b) in [
      (YogaLanguage.sa, Brightness.light),
      (YogaLanguage.sa, Brightness.dark),
      (YogaLanguage.te, Brightness.light),
      (YogaLanguage.te, Brightness.dark),
      (YogaLanguage.en, Brightness.light),
      (YogaLanguage.en, Brightness.dark),
    ]) {
      testWidgets('run screen mid-run ${lang.code} ${b.name}', (tester) async {
        YogaPrefs.language.value = lang;
        await _phone(tester);
        final r = await _openRun(tester, _morning(), br: b);
        // Set 2, fourth pose (Bhujangasana, 30 s) 18 s in: 3 bars full.
        final setS = _morning().plannedTotalS ~/ 3; // 210 + 6 x 5 = 240
        await _at(tester, r, setS + 15 + 5 + 30 + 5 + 30 + 5 + 18);
        await _frames(tester, 8); // the bar row has scrolled to the current pose
        await golden(tester, 'yoga_run_${lang.code}_${b.name}');
        await _close(tester);
      });
    }

    testWidgets('run screen in a transition (sa light)', (tester) async {
      YogaPrefs.language.value = YogaLanguage.sa;
      await _phone(tester);
      final r = await _openRun(tester, _morning());
      await _at(tester, r, 15 + 2);
      await _frames(tester, 8);
      await golden(tester, 'yoga_run_gap_sa');
      await _close(tester);
    });

    for (final b in Brightness.values) {
      testWidgets("run screen finished: the '+' bar (te ${b.name})", (tester) async {
        YogaPrefs.language.value = YogaLanguage.te;
        await _phone(tester);
        final block = _morning()..sets = 1;
        final r = await _openRun(tester, block, br: b);
        await _at(tester, r, block.plannedTotalS + 1);
        await _frames(tester, 8);
        expect(find.byKey(const ValueKey('run-finish')), findsOneWidget);
        await golden(tester, 'yoga_run_plus_te_${b.name}');
        await _close(tester);
      });
    }

    testWidgets('hold sheet + pose search (en light)', (tester) async {
      await _phone(tester);
      await _open(tester, (c) => showPoseSearch(c, onAdd: (_) {}));
      await tester.enterText(find.byKey(const ValueKey('yoga-search')), 'asana');
      await tester.pumpAndSettle();
      FocusManager.instance.primaryFocus?.unfocus();
      await tester.pumpAndSettle();
      await golden(tester, 'yoga_search_en');
    });
  });
}
