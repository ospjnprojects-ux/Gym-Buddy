// ADDENDUM G1-C golden images of the nutrition dashboard (real fonts):
// full day light + dark, empty day light + dark, week light + dark.
// Regenerate: flutter test --update-goldens test/g1c_golden_test.dart
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gymbuddy/food_model.dart';
import 'package:gymbuddy/nutrition_dash/nutrition_dashboard.dart';

import 'food_ui_fakes.dart' show shotKey, uiApp;
import 'g1c_fixtures.dart';
import 'today_golden_test.dart' show loadRealFonts;

void _size(WidgetTester t, double h) {
  t.view.physicalSize = Size(360, h) * 2;
  t.view.devicePixelRatio = 2;
  addTearDown(t.view.reset);
}

String _n(String name, Brightness b) => b == Brightness.dark ? '${name}_dark' : name;

Widget _page(Widget d, Brightness b) => uiApp(
  Scaffold(
    body: SafeArea(child: ListView(padding: const EdgeInsets.only(top: 8), children: [d])),
  ),
  brightness: b,
);

Future<List<FoodEntry>> _week(String from, String to) async => weekRest();

void main() {
  setUpAll(loadRealFonts);

  for (final b in Brightness.values) {
    testWidgets('full day (${b.name})', (tester) async {
      _size(tester, 1080);
      await tester.pumpWidget(_page(NutritionDashboard(day: DateTime(2026, 11, 5), entries: fullDay(), kcalGoal: 2000), b));
      await tester.pumpAndSettle();
      await expectLater(find.byKey(shotKey), matchesGoldenFile('goldens/g1c_${_n('day_full', b)}.png'));
    });

    testWidgets('empty day (${b.name})', (tester) async {
      _size(tester, 260);
      await tester.pumpWidget(_page(NutritionDashboard(day: DateTime(2026, 11, 5), entries: const []), b));
      await tester.pumpAndSettle();
      await expectLater(find.byKey(shotKey), matchesGoldenFile('goldens/g1c_${_n('day_empty', b)}.png'));
    });

    testWidgets('week (${b.name})', (tester) async {
      _size(tester, 1000);
      await tester.pumpWidget(
        _page(
          NutritionDashboard(day: DateTime(2026, 11, 5), entries: fullDay(), kcalGoal: 2000, loadWeek: _week, initialWeek: true),
          b,
        ),
      );
      await tester.pumpAndSettle();
      await expectLater(find.byKey(shotKey), matchesGoldenFile('goldens/g1c_${_n('week', b)}.png'));
    });
  }
}
