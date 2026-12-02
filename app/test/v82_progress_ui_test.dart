// 0.8.2 PROGRESS GRAPHS UI (ADDENDUM R): chips, toggles, scrubbing with a
// tooltip, semantics summaries, the week row <-> month swipe, photo compare.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gymbuddy/progress/progress_model.dart';
import 'package:gymbuddy/progress_screen.dart';
import 'package:gymbuddy/progress_ui/body_cards.dart';
import 'package:gymbuddy/progress_ui/exercise_card.dart';
import 'package:gymbuddy/progress_ui/graph_chart.dart';
import 'package:gymbuddy/progress_ui/photos_card.dart';
import 'package:gymbuddy/progress_ui/session_time_card.dart';
import 'package:gymbuddy/progress_ui/streak_calendar.dart';

import 'progress_fakes.dart';

Widget _app(Widget child) => MaterialApp(home: Scaffold(body: SingleChildScrollView(child: child)));

GraphChartState _chart(WidgetTester t, String key) => t.state<GraphChartState>(find.byKey(ValueKey(key)));

void main() {
  final model = buildProgressModel(demoProgressData(), progressNow);

  void tall(WidgetTester t) {
    t.view.physicalSize = const Size(1080, 3000);
    t.view.devicePixelRatio = 2.5;
    addTearDown(t.view.reset);
  }

  testWidgets('session chips: most data first, switch, All overlays with a key', (t) async {
    tall(t);
    await t.pumpWidget(_app(SessionTimeCard(series: model.sessions)));
    await t.pumpAndSettle();
    final chart = t.widget<GraphChart>(find.byKey(const ValueKey('chart-session')));
    expect(chart.spec.semantics, contains(model.sessions.first.name)); // the richest (0.9.2)
    expect(chart.spec.average, isNotNull);
    await t.ensureVisible(find.byKey(const ValueKey('session-chip-r-push')));
    await t.pumpAndSettle();
    await t.tap(find.byKey(const ValueKey('session-chip-r-push')));
    await t.pumpAndSettle();
    expect(t.widget<GraphChart>(find.byKey(const ValueKey('chart-session'))).spec.semantics, contains('Push Day'));
    await t.ensureVisible(find.byKey(const ValueKey('session-chip-all')));
    await t.pumpAndSettle();
    await t.tap(find.byKey(const ValueKey('session-chip-all')));
    await t.pumpAndSettle();
    final all = t.widget<GraphChart>(find.byKey(const ValueKey('chart-session-all')));
    expect(all.spec.mode, GraphMode.lines);
    expect(all.spec.lines.length, model.sessions.length);
    expect(find.text('Morning Yoga'), findsWidgets); // the colour key
  });

  testWidgets('scrub: tap / drag picks the slot under the finger; tooltip in semantics', (t) async {
    tall(t);
    await t.pumpWidget(_app(SessionTimeCard(series: model.sessions, initialKey: 'r-push')));
    await t.pumpAndSettle();
    final f = find.byKey(const ValueKey('chart-session'));
    final r = t.getRect(f);
    await t.tapAt(Offset(r.left + 2, r.center.dy));
    await t.pump();
    expect(_chart(t, 'chart-session').selected, 0);
    await t.dragFrom(Offset(r.left + 2, r.center.dy), Offset(r.width - 40, 0));
    await t.pump();
    final n = model.sessions.firstWhere((s) => s.key == 'r-push').points.length;
    expect(_chart(t, 'chart-session').selected, n - 1);
    final sem = t.getSemantics(f);
    expect(sem.value, contains('#$n'));
    expect(sem.label, contains('Session time graph'));
    // Tapping the same slot again clears it.
    await t.tapAt(Offset(r.right - 40, r.center.dy));
    await t.pump();
    expect(_chart(t, 'chart-session').selected, isNull);
  });

  testWidgets('exercise: search filters chips, metric toggle, session colour key', (t) async {
    tall(t);
    await t.pumpWidget(_app(ExerciseCard(series: model.exercises, initialKey: 'bench press')));
    await t.pumpAndSettle();
    expect(find.text('Push Day'), findsOneWidget);
    expect(find.text('Upper Body'), findsOneWidget);
    expect(t.widget<GraphChart>(find.byKey(const ValueKey('chart-exercise'))).spec.semantics, contains('top'));
    await t.tap(find.byKey(const ValueKey('toggle-Volume')));
    await t.pumpAndSettle();
    expect(t.widget<GraphChart>(find.byKey(const ValueKey('chart-exercise'))).spec.semantics, contains('volume'));
    await t.tap(find.byKey(const ValueKey('exercise-search-toggle')));
    await t.pumpAndSettle();
    await t.enterText(find.byKey(const ValueKey('exercise-search')), 'run');
    await t.pumpAndSettle();
    expect(find.byKey(const ValueKey('exercise-chip-cardio:running')), findsOneWidget);
    expect(find.byKey(const ValueKey('exercise-chip-squat')), findsNothing);
    await t.tap(find.byKey(const ValueKey('exercise-chip-cardio:running')));
    await t.pumpAndSettle();
    expect(find.byKey(const ValueKey('toggle-Pace')), findsOneWidget);
    expect(find.text('Cardio'), findsOneWidget);
  });

  testWidgets('nutrition: week / month switch, goal line, macros stacked', (t) async {
    tall(t);
    await t.pumpWidget(
      _app(NutritionCard(week: model.nutritionWeek, month: model.nutritionMonth, goal: 2200)),
    );
    await t.pumpAndSettle();
    var kcal = t.widget<GraphChart>(find.byKey(const ValueKey('chart-kcal')));
    expect(kcal.spec.count, 7);
    expect(kcal.spec.goal, 2200);
    expect(t.widget<GraphChart>(find.byKey(const ValueKey('chart-macros'))).spec.mode, GraphMode.stacked);
    await t.tap(find.byKey(const ValueKey('toggle-Month')));
    await t.pumpAndSettle();
    kcal = t.widget<GraphChart>(find.byKey(const ValueKey('chart-kcal')));
    expect(kcal.spec.count, 30);
  });

  testWidgets('photos: tap opens the day; compare picks two days side by side', (t) async {
    tall(t);
    await t.pumpWidget(_app(PhotosCard(days: model.photos, photo: fakePhoto)));
    await t.pumpAndSettle();
    final first = model.photos.first.date, second = model.photos[1].date;
    await t.tap(find.byKey(ValueKey('photo-day-$first')));
    await t.pumpAndSettle();
    expect(find.byType(DayPhotosPage), findsOneWidget);
    await t.pageBack();
    await t.pumpAndSettle();
    await t.tap(find.byKey(const ValueKey('compare-toggle')));
    await t.pumpAndSettle();
    await t.tap(find.byKey(ValueKey('photo-day-$first')));
    await t.pump();
    await t.tap(find.byKey(ValueKey('photo-day-$second')));
    await t.pumpAndSettle();
    expect(find.byKey(const ValueKey('compare-page')), findsOneWidget);
  });

  testWidgets('calendar: swipe down opens the month, swipe up folds it; flame count', (t) async {
    tall(t);
    await t.pumpWidget(_app(StreakCalendarCard(model: model.calendar)));
    await t.pumpAndSettle();
    final st = t.state<StreakCalendarCardState>(find.byType(StreakCalendarCard));
    expect(st.expanded, isFalse);
    expect(find.text('${model.calendar.streak}'), findsOneWidget);
    // A small or sideways drag does nothing.
    await t.drag(find.byKey(const ValueKey('streak-week-row')), const Offset(0, 10));
    await t.drag(find.byKey(const ValueKey('streak-week-row')), const Offset(80, 30));
    await t.pumpAndSettle();
    expect(st.expanded, isFalse);
    await t.drag(find.byKey(const ValueKey('streak-week-row')), const Offset(0, 60));
    await t.pumpAndSettle();
    expect(st.expanded, isTrue);
    expect(find.byKey(const ValueKey('run-2026-10-05')), findsOneWidget);
    expect(find.byKey(const ValueKey('run-2026-10-01')), findsOneWidget);
    await t.drag(find.byKey(const ValueKey('streak-calendar')), const Offset(0, -60));
    await t.pumpAndSettle();
    expect(st.expanded, isFalse);
  });

  testWidgets('the whole tab: no stat cards, every graph present, semantics summaries', (t) async {
    t.view.physicalSize = const Size(1080, 9000); // the whole (data-ordered) list at once
    t.view.devicePixelRatio = 2.5;
    addTearDown(t.view.reset);
    final handle = t.ensureSemantics();
    await t.pumpWidget(
      MaterialApp(
        home: ProgressScreen(
          now: progressNow,
          loader: () async => demoProgressData(),
          gameLoader: () async => null,
          photoBuilder: fakePhoto,
        ),
      ),
    );
    await t.pumpAndSettle();
    for (final k in ['streak-calendar', 'graph-session-time', 'graph-weight', 'graph-exercise']) {
      expect(find.byKey(ValueKey(k)), findsOneWidget, reason: k);
    }
    for (final k in ['stat-streak', 'stat-best', 'stat-hours', 'stat-volume']) {
      expect(find.byKey(ValueKey(k)), findsNothing, reason: k);
    }
    expect(find.bySemanticsLabel(RegExp(r'Body weight graph, \d+ check-ins')), findsOneWidget);
    await t.scrollUntilVisible(
      find.byKey(const ValueKey('graph-photos')),
      300,
      scrollable: find.descendant(of: find.byKey(const ValueKey('progress-list')), matching: find.byType(Scrollable)).first,
    );
    expect(find.byKey(const ValueKey('graph-nutrition')), findsOneWidget);
    handle.dispose();
  });

  test('empty data builds an empty model (no crash)', () {
    final m = buildProgressModel(ProgressData.empty, progressNow);
    expect(m.sessions, isEmpty);
    expect(m.calendar.streak, 0);
    expect(m.hasNutrition, isFalse);
  });
}
