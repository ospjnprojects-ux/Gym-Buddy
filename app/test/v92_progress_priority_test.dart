// 0.9.2 DATA PRIORITY on the Progress tab: richness scores, ranking (ties,
// empty, one item, huge counts), the layout that follows the data (hero,
// standard cards, "Just getting started" rows, hint rows), the frost badge,
// and goldens of rich / sparse / mixed / empty data in light and dark.
// Regenerate: flutter test --update-goldens test/v92_progress_priority_test.dart
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gymbuddy/progress/progress_model.dart';
import 'package:gymbuddy/progress/richness.dart';
import 'package:gymbuddy/progress_screen.dart';
import 'package:gymbuddy/progress_ui/graph_chart.dart';

import 'progress_fakes.dart';
import 'progress_scenarios.dart';
import 'today_fakes.dart' show goldenTheme;
import 'today_golden_test.dart' show loadRealFonts;

Widget _screen(ProgressData d, {Brightness b = Brightness.light}) => MaterialApp(
  debugShowCheckedModeBanner: false,
  theme: goldenTheme(Brightness.light),
  darkTheme: goldenTheme(Brightness.dark),
  themeMode: b == Brightness.dark ? ThemeMode.dark : ThemeMode.light,
  home: ProgressScreen(now: progressNow, loader: () async => d, gameLoader: () async => null, photoBuilder: fakePhoto),
);

double _h(WidgetTester t, String key) => t.widget<GraphChart>(find.byKey(ValueKey(key))).height;

void main() {
  group('richness', () {
    test('0 for nothing, grows with diminishing steps, saturates at full', () {
      expect(richness(0), 0);
      expect(richness(-3), 0);
      expect(richness(1), greaterThan(0));
      expect(richness(40), 1);
      expect(richness(1000000), 1); // huge counts
      expect(richness(5) - richness(1), greaterThan(richness(25) - richness(21)));
      for (var n = 1; n < 60; n++) {
        expect(richness(n + 1), greaterThanOrEqualTo(richness(n)));
      }
      expect(richness(3, full: 1), 1);
    });

    test('emphasisSize stays between compact and large, monotone', () {
      expect(emphasisSize(0, compact: 100, large: 200), 100);
      expect(emphasisSize(1, compact: 100, large: 200), 200);
      expect(emphasisSize(5, compact: 100, large: 200), 200); // clamped
      expect(emphasisSize(-1, compact: 100, large: 200), 100);
      expect(emphasisSize(0.5, compact: 100, large: 200), closeTo(150, 1e-9));
      expect(emphasisSize(0.25, compact: 100, large: 200), lessThan(125)); // thin stays compact
      expect(emphasisSize(0.8, compact: 100, large: 200), greaterThan(180)); // rich gets large
      for (var r = 0.0; r < 1; r += 0.05) {
        expect(
          emphasisSize(r + 0.05, compact: 100, large: 200),
          greaterThanOrEqualTo(emphasisSize(r, compact: 100, large: 200)),
        );
      }
    });

    test('rankByData: most first, ties by the tie key then input order, empty, one item', () {
      expect(rankByData(<int>[], (x) => x), isEmpty);
      expect(rankByData([7], (x) => x), [7]);
      final items = [('a', 3, 1), ('b', 9, 1), ('c', 3, 5), ('d', 0, 9), ('e', 3, 5)];
      expect(rankByData(items, (x) => x.$2).map((x) => x.$1), ['b', 'a', 'c', 'e', 'd']);
      expect(rankByData(items, (x) => x.$2, tie: (x) => x.$3).map((x) => x.$1), ['b', 'c', 'e', 'a', 'd']);
      expect(rankByData(items, (x) => x.$2, dropEmpty: true).map((x) => x.$1), isNot(contains('d')));
      final huge = [for (var i = 0; i < 5000; i++) i];
      expect(rankByData(huge, (x) => x * 1000).first, 4999);
    });

    test('section emphasis: only the top section reaches hero, later ones quieter', () {
      expect(sectionEmphasis(0, 1), 1);
      expect(sectionEmphasis(1, 1), lessThan(0.75));
      expect(sectionEmphasis(2, 1), lessThan(sectionEmphasis(1, 1)));
      expect(sectionEmphasis(1, 0.2), lessThan(0.2));
      expect(sectionEmphasis(1, 0.2), greaterThan(0.1));
      expect(sectionEmphasis(9, 1), greaterThan(0));
      expect(sectionEmphasis(0, 0), 0);
    });

    test('prominence: the richest is the hero, 1-3 entries are sparse', () {
      expect(prominenceOf(0, 30), Prominence.hero);
      expect(prominenceOf(0, 3), Prominence.sparse); // a sparse "richest" is no hero
      expect(prominenceOf(1, 30), Prominence.standard);
      expect(prominenceOf(4, 2), Prominence.sparse);
      expect(prominenceOf(0, 0), Prominence.sparse);
    });

    test('sections rank by richness, empty ones last with 0', () {
      final r = rankSections({
        ProgressSection.nutrition: 30,
        ProgressSection.bodyWeight: 2,
        ProgressSection.sessionTime: 6,
      });
      expect(r.first.section, ProgressSection.nutrition);
      expect(r.map((e) => e.section).take(3), [
        ProgressSection.nutrition,
        ProgressSection.sessionTime,
        ProgressSection.bodyWeight,
      ]);
      expect(r.skip(3).every((e) => e.count == 0 && e.richness == 0), isTrue);
      expect(rankSections({}).map((e) => e.section), ProgressSection.values); // all empty: default order
    });
  });

  group('model ranking', () {
    test('rich: sessions and exercises ordered by amount of data', () {
      final m = buildProgressModel(richScenario(), progressNow);
      expect(m.sessions.map((s) => s.name).take(3), ['Push Day', 'Leg Day', 'Cardio']);
      expect(m.sessions.first.points.length, 45);
      expect(m.exercises.first.name, 'Bench Press');
      final counts = [for (final e in m.exercises) e.points.length];
      expect(counts, [...counts]..sort((a, b) => b.compareTo(a)));
      // Training is the richest data: session time and exercises lead.
      expect(m.sections.take(2).map((e) => e.section).toSet(), {
        ProgressSection.sessionTime,
        ProgressSection.exercises,
      });
    });

    test('mixed: nutrition outranks the thin training data', () {
      final m = buildProgressModel(mixedScenario(), progressNow);
      expect(m.sections.first.section, ProgressSection.nutrition);
      expect(m.sections.last.count, 0); // photos
    });
  });

  group('layout follows the data', () {
    void tall(WidgetTester t) {
      t.view.physicalSize = const Size(1080, 7000);
      t.view.devicePixelRatio = 2.5;
      addTearDown(t.view.reset);
    }

    testWidgets('rich: hero exercise graph dominates, sparse ones are rows, chips count', (t) async {
      tall(t);
      await t.pumpWidget(_screen(richScenario()));
      await t.pumpAndSettle();
      expect(find.byKey(const ValueKey('exercise-section')), findsOneWidget);
      final hero = _h(t, 'chart-exercise');
      final squat = _h(t, 'chart-exercise-squat');
      expect(hero, greaterThan(squat + 40));
      expect(find.byKey(const ValueKey('exercise-sparse')), findsOneWidget);
      expect(find.byKey(const ValueKey('exercise-row-yoga:plank')), findsOneWidget);
      expect(find.byKey(const ValueKey('exercise-row-bicep curl')), findsOneWidget);
      // The session with the most workouts is selected and tall.
      expect(t.widget<GraphChart>(find.byKey(const ValueKey('chart-session'))).spec.semantics, contains('Push Day, 45'));
      expect(_h(t, 'chart-session'), greaterThan(200));
      // Tapping a sparse row shows it in the hero.
      await t.tap(find.byKey(const ValueKey('exercise-row-yoga:plank')));
      await t.pumpAndSettle();
      expect(t.widget<GraphChart>(find.byKey(const ValueKey('chart-exercise'))).spec.semantics, startsWith('Plank'));
      // No hint rows: every section has data.
      expect(find.byKey(const ValueKey('hint-photos')), findsNothing);
    });

    testWidgets('sparse: small graphs, empty sections are hint rows at the end', (t) async {
      tall(t);
      await t.pumpWidget(_screen(sparseScenario()));
      await t.pumpAndSettle();
      expect(_h(t, 'chart-session'), lessThan(150));
      expect(find.byKey(const ValueKey('hint-nutrition')), findsOneWidget);
      expect(find.byKey(const ValueKey('hint-photos')), findsOneWidget);
      expect(find.byKey(const ValueKey('graph-nutrition')), findsNothing);
      final hintY = t.getTopLeft(find.byKey(const ValueKey('hint-nutrition'))).dy;
      expect(hintY, greaterThan(t.getTopLeft(find.byKey(const ValueKey('graph-weight'))).dy));
    });

    testWidgets('mixed: nutrition comes first and is the largest graph', (t) async {
      tall(t);
      await t.pumpWidget(_screen(mixedScenario()));
      await t.pumpAndSettle();
      final nut = t.getTopLeft(find.byKey(const ValueKey('graph-nutrition'))).dy;
      expect(nut, lessThan(t.getTopLeft(find.byKey(const ValueKey('graph-session-time'))).dy));
      expect(nut, lessThan(t.getTopLeft(find.byKey(const ValueKey('graph-weight'))).dy));
      expect(_h(t, 'chart-kcal'), greaterThan(_h(t, 'chart-weight')));
      expect(find.byKey(const ValueKey('hint-photos')), findsOneWidget);
    });

    testWidgets('frost badge: snowflake + used/budget + the meter, next to the flame', (t) async {
      tall(t);
      final sem = t.ensureSemantics();
      await t.pumpWidget(_screen(demoProgressData()));
      await t.pumpAndSettle();
      expect(find.byKey(const ValueKey('frost-badge')), findsOneWidget);
      expect(find.descendant(of: find.byKey(const ValueKey('frost-badge')), matching: find.text('1/6')), findsOneWidget);
      expect(find.byKey(const ValueKey('frost-meter')), findsOneWidget);
      expect(find.bySemanticsLabel('1 of 6 rest days used this month'), findsOneWidget);
      sem.dispose();
    });

    testWidgets('empty: only the streak row and hint rows', (t) async {
      tall(t);
      await t.pumpWidget(_screen(ProgressData.empty));
      await t.pumpAndSettle();
      for (final s in ProgressSection.values) {
        // Gym time (0.11.0) shows only with its data source (none here).
        expect(find.byKey(ValueKey('hint-${s.name}')), s == ProgressSection.gymTime ? findsNothing : findsOneWidget, reason: s.name);
      }
      expect(find.byType(GraphChart), findsNothing);
    });
  });

  group('goldens', () {
    setUpAll(loadRealFonts);
    final scenarios = {
      'rich': richScenario,
      'sparse': sparseScenario,
      'mixed': mixedScenario,
      'empty': () => ProgressData.empty,
    };
    for (final e in scenarios.entries) {
      for (final b in Brightness.values) {
        final name = 'priority_${e.key}${b == Brightness.dark ? '_dark' : ''}';
        testWidgets('golden $name', (t) async {
          debugDisableShadows = false;
          try {
            t.view.physicalSize = const Size(412, 2700) * 1.5;
            t.view.devicePixelRatio = 1.5;
            addTearDown(t.view.reset);
            await t.pumpWidget(_screen(e.value(), b: b));
            for (var i = 0; i < 14; i++) {
              await t.pump(const Duration(milliseconds: 100));
            }
            await expectLater(find.byType(MaterialApp), matchesGoldenFile('goldens/progress_$name.png'));
          } finally {
            debugDisableShadows = true;
          }
        });
      }
    }
  });
}
