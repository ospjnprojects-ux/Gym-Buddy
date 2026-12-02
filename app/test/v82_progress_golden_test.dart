// Golden images of the Progress graphs (0.8.2, ADDENDUM R): every graph and
// the week row / month calendar in light and dark with realistic sample data
// (test/progress_fakes.dart), real Roboto + Material Icons fonts.
// Regenerate: flutter test --update-goldens test/v82_progress_golden_test.dart
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gymbuddy/progress/body_data.dart';
import 'package:gymbuddy/progress/exercise_data.dart';
import 'package:gymbuddy/progress/progress_model.dart';
import 'package:gymbuddy/progress_screen.dart';
import 'package:gymbuddy/progress_ui/body_cards.dart';
import 'package:gymbuddy/progress_ui/exercise_card.dart';
import 'package:gymbuddy/progress_ui/photos_card.dart';
import 'package:gymbuddy/progress_ui/session_time_card.dart';
import 'package:gymbuddy/progress_ui/streak_calendar.dart';
import 'package:gymbuddy/units.dart';

import 'progress_fakes.dart';
import 'today_fakes.dart' show goldenTheme;
import 'today_golden_test.dart' show loadRealFonts;

const _dpr = 2.0;
const _shot = ValueKey('shot');

Future<void> _size(WidgetTester tester, [Size logical = const Size(412, 900)]) async {
  tester.view.physicalSize = logical * _dpr;
  tester.view.devicePixelRatio = _dpr;
  addTearDown(tester.view.reset);
}

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 12; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

Widget _app(Widget child, Brightness b) => MaterialApp(
  debugShowCheckedModeBanner: false,
  theme: goldenTheme(Brightness.light),
  darkTheme: goldenTheme(Brightness.dark),
  themeMode: b == Brightness.dark ? ThemeMode.dark : ThemeMode.light,
  home: Scaffold(
    body: SingleChildScrollView(
      child: RepaintBoundary(
        key: _shot,
        child: Builder(
          builder: (c) => ColoredBox(
            color: Theme.of(c).colorScheme.surface,
            child: Padding(padding: const EdgeInsets.symmetric(vertical: 8), child: child),
          ),
        ),
      ),
    ),
  ),
);

Future<void> _golden(WidgetTester tester, String name) =>
    expectLater(find.byKey(_shot), matchesGoldenFile('goldens/progress_$name.png'));

void main() {
  setUpAll(loadRealFonts);
  final model = buildProgressModel(demoProgressData(), progressNow);

  void both(String name, Widget Function() build, {Future<void> Function(WidgetTester)? act}) {
    for (final b in Brightness.values) {
      final n = b == Brightness.dark ? '${name}_dark' : name;
      testWidgets('golden $n', (tester) async {
        debugDisableShadows = false;
        try {
          await _size(tester);
          await tester.pumpWidget(_app(build(), b));
          await _settle(tester);
          if (act != null) {
            await act(tester);
            await _settle(tester);
          }
          await _golden(tester, n);
        } finally {
          debugDisableShadows = true;
        }
      });
    }
  }

  Future<void> scrub(WidgetTester tester, double fraction, {Finder? chart}) async {
    final f = chart ?? find.byType(CustomPaint).last;
    final r = tester.getRect(f);
    await tester.tapAt(Offset(r.left + (r.width - 34) * fraction, r.center.dy));
  }

  both('week_row', () => StreakCalendarCard(model: model.calendar));
  both('month', () => StreakCalendarCard(model: model.calendar, initiallyExpanded: true));
  both(
    'month_september',
    () => StreakCalendarCard(model: model.calendar, initiallyExpanded: true),
    act: (t) async {
      await t.fling(find.byType(PageView), const Offset(300, 0), 1000);
    },
  );
  both('session_time', () => SessionTimeCard(series: model.sessions));
  both(
    'session_time_scrub',
    () => SessionTimeCard(series: model.sessions, initialKey: 'r-push'),
    act: (t) => scrub(t, 0.62, chart: find.byKey(const ValueKey('chart-session'))),
  );
  both('session_time_all', () => SessionTimeCard(series: model.sessions, initialKey: SessionTimeCard.allKey));
  both('weight', () => BodyWeightCard(points: model.weight));
  both(
    'weight_scrub',
    () => BodyWeightCard(points: model.weight),
    act: (t) => scrub(t, 0.45, chart: find.byKey(const ValueKey('chart-weight'))),
  );
  both('exercise_top', () => ExerciseCard(series: model.exercises, initialKey: 'bench press'));
  both(
    'exercise_volume_scrub',
    () => ExerciseCard(series: model.exercises, initialKey: 'bench press', initialMetric: ExerciseMetric.volume),
    act: (t) => scrub(t, 0.8, chart: find.byKey(const ValueKey('chart-exercise'))),
  );
  both(
    'exercise_pace',
    () => ExerciseCard(series: model.exercises, initialKey: 'cardio:running', initialMetric: ExerciseMetric.pace),
  );
  both('exercise_yoga', () => ExerciseCard(series: model.exercises, initialKey: 'yoga:plank'));
  both(
    'nutrition_week',
    () => NutritionCard(week: model.nutritionWeek, month: model.nutritionMonth, goal: model.kcalGoal),
  );
  both(
    'nutrition_month',
    () => NutritionCard(
      week: model.nutritionWeek,
      month: model.nutritionMonth,
      goal: model.kcalGoal,
      initialRange: NutritionRange.month,
    ),
    act: (t) => scrub(t, 0.7, chart: find.byKey(const ValueKey('chart-macros'))),
  );
  both('photos', () => PhotosCard(days: model.photos, photo: fakePhoto));
  both('empty', () => Column(
    children: [
      SessionTimeCard(series: const []),
      BodyWeightCard(points: const []),
      ExerciseCard(series: const []),
      NutritionCard(week: const [], month: const []),
      PhotosCard(days: const [], photo: fakePhoto),
    ],
  ));

  testWidgets('golden exercise_top in lb', (tester) async {
    await _size(tester);
    UnitSetting.unit.value = WeightUnit.lb;
    addTearDown(() => UnitSetting.unit.value = WeightUnit.kg);
    await tester.pumpWidget(_app(ExerciseCard(series: model.exercises, initialKey: 'squat'), Brightness.light));
    await _settle(tester);
    await _golden(tester, 'exercise_squat_lb');
  });

  for (final b in Brightness.values) {
    final n = b == Brightness.dark ? 'screen_dark' : 'screen';
    testWidgets('golden $n (the whole tab, top)', (tester) async {
      debugDisableShadows = false;
      try {
        await _size(tester, const Size(412, 892));
        await tester.pumpWidget(
          MaterialApp(
            debugShowCheckedModeBanner: false,
            theme: goldenTheme(Brightness.light),
            darkTheme: goldenTheme(Brightness.dark),
            themeMode: b == Brightness.dark ? ThemeMode.dark : ThemeMode.light,
            home: ProgressScreen(
              now: progressNow,
              loader: () async => demoProgressData(),
              gameLoader: () async => null,
              photoBuilder: fakePhoto,
            ),
          ),
        );
        await _settle(tester);
        await expectLater(find.byType(MaterialApp), matchesGoldenFile('goldens/progress_$n.png'));
      } finally {
        debugDisableShadows = true;
      }
    });
  }
}
