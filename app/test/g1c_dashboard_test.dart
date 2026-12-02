// ADDENDUM G1-C: the nutrition dashboard widget (day / week, unknown values,
// time-ordered list, accessible labels).
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gymbuddy/food_model.dart';
import 'package:gymbuddy/nutrition_dash/nutrition_dashboard.dart';

import 'food_ui_fakes.dart' show uiApp;
import 'g1c_fixtures.dart';

void _phone(WidgetTester t, {double h = 2000}) {
  t.view.physicalSize = Size(360, h) * 2;
  t.view.devicePixelRatio = 2;
  addTearDown(t.view.reset);
}

Widget _page(Widget d) => uiApp(Scaffold(body: ListView(children: [d])));

void main() {
  testWidgets('old entries only: the four extras are greyed "not recorded"', (tester) async {
    _phone(tester);
    await tester.pumpWidget(
      _page(NutritionDashboard(day: DateTime(2026, 11, 5), entries: [food('Dosa', kcal: 168, p: 4, c: 29, f: 4)])),
    );
    expect(find.text('not recorded'), findsNWidgets(4)); // extras rows
    for (final n in ['of which sugars', 'Fibre', 'of which saturated', 'Salt']) {
      expect(find.text(n), findsOneWidget);
    }
    expect(find.text('0 g'), findsNothing, reason: 'unknown is never shown as zero');
    expect(find.byKey(const ValueKey('diet-summary')), findsOneWidget);
    expect(tester.widget<Text>(find.byKey(const ValueKey('diet-total'))).data, '168');
  });

  testWidgets('full day: partial extras, footnotes, kcal left of the goal, list in time order', (tester) async {
    _phone(tester);
    await tester.pumpWidget(_page(NutritionDashboard(day: DateTime(2026, 11, 5), entries: fullDay(), kcalGoal: 2000)));
    expect(find.text('404 kcal left of 2000'), findsOneWidget);
    expect(find.text('14 g'), findsOneWidget); // sugars 13.9 g, 3 of 5 foods know them
    expect(find.text('3 of 5 foods'), findsNWidgets(3)); // sugars, saturated fat, salt
    expect(find.text('2 of 5 foods'), findsOneWidget); // fibre
    expect(find.text('* 1 of 5 foods has no protein, carbs or fat recorded (kcal only).'), findsOneWidget);
    expect(find.text('2 amounts are approximate (marked ~).'), findsOneWidget);
    expect(find.text('~ Aavin milk'), findsOneWidget);
    expect(find.text('about 200 g (ml counted as g)'), findsOneWidget);
    expect(find.text('about 1/2 pack (pack size unknown)'), findsOneWidget);
    expect(find.text('no protein, carbs or fat recorded'), findsOneWidget);
    final order = ['Masala oats', '~ Aavin milk', 'Rice with pachipulusu', '~ Act II popcorn', 'Chapati and dal'];
    final ys = [for (final n in order) tester.getTopLeft(find.text(n)).dy];
    expect(ys, [...ys]..sort());
    expect(find.text('07:45'), findsOneWidget);
    expect(find.text('Breakfast'), findsOneWidget);
  });

  testWidgets('the pie and the bars speak their numbers', (tester) async {
    _phone(tester);
    final h = tester.ensureSemantics();
    await tester.pumpWidget(_page(NutritionDashboard(day: DateTime(2026, 11, 5), entries: [food('A', kcal: 390, p: 25, c: 50, f: 10)])));
    expect(
      find.bySemanticsLabel('Composition by energy: protein 26 percent, carbs 51 percent, fat 23 percent. 390 kcal logged.'),
      findsOneWidget,
    );
    expect(find.bySemanticsLabel('Protein 25 grams, 26 percent of energy'), findsOneWidget);
    expect(find.bySemanticsLabel('Sugars not recorded'), findsOneWidget);
    h.dispose();
  });

  testWidgets('empty day: a small card, no pie, no zero rows', (tester) async {
    _phone(tester);
    await tester.pumpWidget(_page(NutritionDashboard(day: DateTime(2026, 11, 5), entries: const [])));
    expect(find.byKey(const ValueKey('nd-empty')), findsOneWidget);
    expect(find.text('0 foods logged'), findsOneWidget);
    expect(find.byKey(const ValueKey('nd-pie')), findsNothing);
    expect(find.text('0 g'), findsNothing);
    expect(tester.getSize(find.byKey(const ValueKey('diet-summary'))).height, lessThan(300));
  });

  testWidgets('week view: the Monday-first week of the shown day, averages, day rows', (tester) async {
    _phone(tester, h: 2400);
    final asked = <String>[];
    final picked = <DateTime>[];
    Future<List<FoodEntry>> load(String from, String to) async {
      asked.add('$from..$to');
      return [...weekRest(), food('stale copy of thursday', kcal: 9999)];
    }

    await tester.pumpWidget(
      _page(NutritionDashboard(day: DateTime(2026, 11, 5), entries: fullDay(), loadWeek: load, onPickDay: picked.add)),
    );
    await tester.tap(find.text('Week'));
    await tester.pumpAndSettle();
    expect(asked, ['2026-11-02..2026-11-08']);
    // Thursday comes from the shown list, not the loader's copy.
    expect(find.textContaining('stale'), findsNothing);
    expect(find.text('851'), findsOneWidget); // (890 + 900 + 1596 + 350 + 520) / 5
    expect(find.text('average of 5 logged days'), findsOneWidget);
    expect(find.text('Thu 5 Nov'), findsOneWidget);
    expect(find.text('1596 kcal'), findsOneWidget);
    expect(find.text('nothing logged'), findsNWidgets(2)); // Wed, Sun
    await tester.tap(find.text('Mon 2 Nov'));
    expect(picked, [DateTime(2026, 11, 2)]);
    await tester.tap(find.text('Day'));
    await tester.pumpAndSettle();
    expect(find.text('Details'), findsOneWidget);
  });
}
