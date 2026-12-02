import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gymbuddy/day_marks.dart';
import 'package:gymbuddy/pickers.dart';
import 'package:gymbuddy/screens.dart';
import 'package:gymbuddy/session_style.dart';
import 'package:gymbuddy/sessions_library.dart';
import 'package:gymbuddy/streaks.dart';
import 'package:gymbuddy/timeline/color_engine.dart';
import 'package:gymbuddy/workout_db.dart' show Suggestions;
import 'package:gymbuddy/workout_model.dart';
import 'package:gymbuddy/workout_sheet.dart';
import 'package:gymbuddy/workout_widgets.dart';
import 'package:gymbuddy/yoga_terms.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'settings_scroll.dart';

Exercise _pose({int sets = 2, int hold = 30}) => Exercise(
  name: 'Vrksasana',
  type: typeYoga,
  yoga: YogaBlock(poses: [YogaPose(names: {'en': 'Vrksasana'}, holdS: hold)], sets: sets),
);

Exercise _flow({int rounds = 2}) => Exercise(
  name: 'Mini flow',
  type: typeYoga,
  yoga: YogaBlock(
    poses: [
      YogaPose(names: {'en': 'Tadasana'}, holdS: 10),
      YogaPose(names: {'en': 'Uttanasana'}, holdS: 20),
    ],
    sets: rounds,
  ),
);

/// Pumps [open] behind an "open" button and taps it.
Future<void> _open(WidgetTester tester, Future<void> Function(BuildContext c) open) async {
  tester.view.physicalSize = const Size(1080, 2600);
  tester.view.devicePixelRatio = 2.5;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MaterialApp(
      home: Builder(
        builder: (c) => Scaffold(
          body: Center(
            child: TextButton(onPressed: () => open(c), child: const Text('open')),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.text('open'));
  await tester.pumpAndSettle();
}

void main() {
  // The yoga run screen / editor tests live in v81_yoga_ui_test.dart.

  group('exercise sheet and cards', () {
    testWidgets('Add exercise (0.8.0 flow): search the library, a preset fills name + muscles', (
      tester,
    ) async {
      Exercise? saved;
      await _open(
        tester,
        (c) async => saved = await showExerciseSheet(c, suggestions: Suggestions.empty),
      );
      expect(find.text('Timed'), findsNothing);
      expect(find.text('Yoga'), findsNothing);
      await tester.enterText(find.byKey(const ValueKey('flow-search')), 'pulldown');
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('flow-hit-Lat Pulldown')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('flow-save')));
      await tester.pumpAndSettle();
      expect(saved!.name, 'Lat Pulldown');
      expect(saved!.isStrength, isTrue);
      expect(saved!.muscles, contains('lats'));
    });

    testWidgets('list: Add exercise + Add yoga block tiles, yoga target vs actual, collapsible description', (
      tester,
    ) async {
      final pose = _pose(sets: 2, hold: 60)..description = 'Stand tall on one leg, gaze on a fixed point.';
      pose.yoga.recordHold(0, 0, 52);
      YogaPrefs.language.value = YogaLanguage.en;
      addTearDown(() => YogaPrefs.language.value = YogaLanguage.defaultLanguage);
      final items = [pose, _flow()];
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ExerciseList(
              items: items,
              save: () async {},
              run: SessionRun(workout: Workout.plan(now: DateTime(2026, 10, 20))..exercises = items),
              onPlay: (_) {},
            ),
          ),
        ),
      );
      expect(find.text('Add exercise'), findsOneWidget);
      expect(find.text('Add yoga block'), findsOneWidget);
      expect(find.textContaining('2 sets'), findsNWidgets(2));
      expect(find.text('Time 0:52'), findsOneWidget);
      expect(find.byTooltip('Start yoga'), findsNWidgets(2));
      // 0.12.0 (W-2): the description shows in the opened card.
      await tester.tap(find.byKey(ValueKey('exercise-${pose.id}')));
      await tester.pumpAndSettle();
      final desc = find.byKey(ValueKey('desc-${pose.id}'));
      expect(desc, findsOneWidget);
      Text text() => tester.widget<Text>(
        find.descendant(of: desc, matching: find.textContaining('Stand tall')),
      );
      expect(text().maxLines, 1);
      await tester.tap(desc);
      await tester.pumpAndSettle();
      expect(text().maxLines, isNull); // expanded
    });
  });

  group('session colours', () {
    final push = assignColor(const []);
    final lab = toOkLab(parseHex(push)!);
    final near = colorFromHueLight(lab.hue + 4, lab.l);
    final others = [SessionColor('a', 'Push day', push)];

    test('slider colours are readable with white text; the near colour is too close', () {
      for (final s in pickerSwatches) {
        expect(contrastWithWhite(parseHex(s)!), greaterThanOrEqualTo(4.5), reason: s);
      }
      expect(pickerSwatches.toSet().length, pickerSwatches.length);
      expect(isTooClose(near, others), isNotNull);
      expect(isTooClose(near, others)!.exact, isFalse);
    });

    testWidgets('picker: exact duplicate is blocked, near one warns, suggestion fixes it', (
      tester,
    ) async {
      ColorIconChoice? got;
      await _open(
        tester,
        (c) async => got = await showColorIconPicker(c, color: push, icon: 'pool', others: others),
      );
      expect(find.byKey(const ValueKey('color-warning')), findsOneWidget);
      expect(find.textContaining('"Push day" already uses this colour'), findsOneWidget);
      final done = find.byKey(const ValueKey('color-done'));
      expect(tester.widget<FilledButton>(done).onPressed, isNull);
      await tester.tap(find.byKey(const ValueKey('color-suggest')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('color-warning')), findsNothing);
      await tester.ensureVisible(find.byKey(const ValueKey('icon-self_improvement')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('icon-self_improvement')));
      await tester.pumpAndSettle();
      await tester.tap(done);
      await tester.pumpAndSettle();
      expect(got!.icon, 'self_improvement');
      expect(isTooClose(got!.color, others), isNull);
    });

    testWidgets('picker: a near colour is allowed after confirming', (tester) async {
      ColorIconChoice? got;
      await _open(
        tester,
        (c) async => got = await showColorIconPicker(c, color: near, icon: 'pool', others: others),
      );
      expect(find.textContaining('Very close to "Push day"'), findsOneWidget);
      expect(find.text('Pick a different colour'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('color-done')));
      await tester.pumpAndSettle();
      expect(find.text('Very similar colour'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('color-confirm-anyway')));
      await tester.pumpAndSettle();
      expect(got!.color, near);
    });

    testWidgets('session editor: a new session gets a distinct auto colour; fields present', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(1080, 3000);
      tester.view.devicePixelRatio = 2.5;
      addTearDown(tester.view.reset);
      final r = Routine(name: '');
      await tester.pumpWidget(
        MaterialApp(home: SessionEditorScreen(routine: r, isNew: true, others: others)),
      );
      await tester.pump();
      expect(find.text('New session'), findsOneWidget);
      expect(r.color, isNotNull);
      expect(isTooClose(r.color!, others), isNull);
      expect(find.byKey(const ValueKey('session-name')), findsOneWidget);
      expect(find.byKey(const ValueKey('description-field')), findsOneWidget);
      expect(find.byKey(const ValueKey('session-estimate')), findsOneWidget);
      expect(find.text('Start now'), findsOneWidget);
      expect(find.text('Schedule'), findsOneWidget);
      expect(find.text('Add yoga block'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('session-style')));
      await tester.pumpAndSettle();
      expect(find.text('Each session has its own colour on the Timeline'), findsOneWidget);
    });
  });

  group('sessions library', () {
    final sessions = [
      Routine(
        name: 'Push day',
        description: 'Chest and shoulders',
        color: '#3F51B5',
        icon: 'fitness_center',
        exercises: [Exercise(name: 'Bench'), Exercise(name: 'Dips'), Exercise(name: 'Press')],
      ),
      Routine(name: 'Morning yoga', color: '#1D9E75', icon: 'self_improvement', exercises: [_flow()]),
    ];

    testWidgets('list with colour, icon, name and count chips; search filters', (tester) async {
      await tester.pumpWidget(
        MaterialApp(home: SessionsLibraryScreen(loader: () async => sessions)),
      );
      await tester.pumpAndSettle();
      expect(find.text('Sessions'), findsOneWidget);
      expect(find.text('Push day'), findsOneWidget);
      expect(find.text('Morning yoga'), findsOneWidget);
      expect(find.text('3 ex'), findsOneWidget);
      expect(find.text('2 आसन'), findsOneWidget); // a yoga block counts its poses (yoga default: Sanskrit)
      expect(find.byType(SessionIconBadge), findsNWidgets(2));
      expect(find.byTooltip('Start, plan or log'), findsNWidgets(2));
      expect(find.text('New session'), findsOneWidget);
      await tester.enterText(find.byKey(const ValueKey('session-search')), 'chest');
      await tester.pumpAndSettle();
      expect(find.text('Push day'), findsOneWidget);
      expect(find.text('Morning yoga'), findsNothing);
      // the single delete rule: no delete buttons anywhere
      expect(find.byIcon(Icons.delete_outline), findsNothing);
    });

    testWidgets('empty library explains what a session is', (tester) async {
      await tester.pumpWidget(MaterialApp(home: SessionsLibraryScreen(loader: () async => [])));
      await tester.pumpAndSettle();
      expect(find.text('No sessions yet'), findsOneWidget);
      expect(find.text('Create a session'), findsOneWidget);
    });

    testWidgets('session picker returns the tapped session', (tester) async {
      Routine? got;
      await _open(tester, (c) async => got = await showSessionPicker(c, loader: () async => sessions));
      expect(find.text('Add a session'), findsOneWidget);
      await tester.tap(find.text('Morning yoga'));
      await tester.pumpAndSettle();
      expect(got!.name, 'Morning yoga');
    });
  });

  group('settings and streak', () {
    // 0.17.0 (G1-A): six sections; the full order is in g1a_settings_test.dart.
    testWidgets('Settings: Account and server first, then Privacy and backup, Training (Streak first), Food', (
      tester,
    ) async {
      SharedPreferences.setMockInitialValues({});
      phoneView(tester);
      await tester.pumpWidget(const MaterialApp(home: SettingsScreen()));
      await tester.pumpAndSettle();
      final order = [
        'server-settings', 'settings-privacy', 'settings-streak', 'game-settings', 'settings-reminders', //
        'units-settings', 'settings-locations', 'settings-machines', 'diet-settings', 'off-settings',
      ];
      final ys = [for (final k in order) await settingsY(tester, k)];
      for (var i = 1; i < order.length; i++) {
        expect(ys[i - 1], lessThan(ys[i]), reason: '${order[i - 1]} before ${order[i]}');
      }
      await scrollToSetting(tester, 'settings-streak');
      expect(find.text('Streak'), findsOneWidget);
      expect(find.byKey(const ValueKey('game-enabled')), findsNothing); // no Gamification switch
      await scrollToSetting(tester, 'game-weekly-goal');
      expect(find.byKey(const ValueKey('game-weekly-goal')), findsOneWidget); // goal stepper stays
    });

  });

  group('day mark sheet', () {
    testWidgets('reason chips prefill the reason; streak hint; saves kind, reason, note', (
      tester,
    ) async {
      final calls = <List<String>>[];
      await _open(
        tester,
        (c) => showModalBottomSheet<void>(
          context: c,
          isScrollControlled: true,
          builder: (_) => DayMarkSheet(
            date: DateTime(2026, 10, 5),
            onSave: (d, k, r, n) async {
              calls.add([d, k, r, n]);
              return DayMark(date: d, kind: k, reason: r, note: n);
            },
          ),
        ),
      );
      expect(find.text('Why no workout?'), findsOneWidget);
      expect(find.text('Monday, 5 October'), findsOneWidget);
      expect(tester.widget<FilledButton>(find.byKey(const ValueKey('day-mark-save'))).onPressed, isNull);
      await tester.tap(find.text('Sick'));
      await tester.pumpAndSettle();
      expect(find.text('Not feeling well'), findsOneWidget);
      expect(find.text('Keeps your streak alive'), findsOneWidget);
      // One horizontally scrolling chip row (0.8.0): scroll the chip into view.
      await tester.ensureVisible(find.text('Overslept'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Overslept'));
      await tester.pumpAndSettle();
      expect(find.textContaining('Breaks your streak'), findsOneWidget);
      await tester.enterText(find.byKey(const ValueKey('day-mark-note')), 'Alarm failed');
      await tester.tap(find.byKey(const ValueKey('day-mark-save')));
      await tester.pumpAndSettle();
      expect(calls.single, ['2026-10-05', 'overslept', 'Overslept', 'Alarm failed']);
    });

    testWidgets('showDayMarkSheet edits an existing mark', (tester) async {
      DayMark? got;
      await _open(
        tester,
        (c) async => got = await showDayMarkSheet(
          c,
          DateTime(2026, 10, 3),
          existing: DayMark(date: '2026-10-03', kind: markTravel, reason: 'Conference'),
          rules: const StreakRules(),
          onSave: (d, k, r, n) async => DayMark(date: d, kind: k, reason: r, note: n),
        ),
      );
      expect(find.text('Conference'), findsOneWidget);
      await tester.tap(find.text('Rest day'));
      await tester.pumpAndSettle();
      expect(find.text('Conference'), findsOneWidget); // a custom reason is kept
      await tester.tap(find.byKey(const ValueKey('day-mark-save')));
      await tester.pumpAndSettle();
      expect((got!.kind, got!.reason), (markRest, 'Conference'));
    });
  });
}
