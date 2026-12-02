// Golden images of FOOD > QUIZ & KNOWLEDGE (ADDENDUM Q1 UI), light + dark,
// real fonts (Roboto + Nirmala UI for the Telugu script, see loadRealFonts)
// and the REAL bundled asset (184 ingredients). Regenerate:
//   flutter test --update-goldens test/food_ui_golden_test.dart
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gymbuddy/diet_screen.dart';
import 'package:gymbuddy/food/food_facade.dart';
import 'package:gymbuddy/food_ui/check_names_screen.dart';
import 'package:gymbuddy/food_ui/facts_screen.dart';
import 'package:gymbuddy/food_ui/knowledge_home.dart';
import 'package:gymbuddy/food_ui/quiz_screen.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'food_ui_fakes.dart';
import 'today_golden_test.dart' show loadRealFonts;

late IngredientRepo _real, _small;

void _size(WidgetTester t, {double h = 780}) {
  t.view.physicalSize = Size(360, h) * 2;
  t.view.devicePixelRatio = 2;
  addTearDown(t.view.reset);
}

String _n(String name, Brightness b) => b == Brightness.dark ? '${name}_dark' : name;

Future<void> _match(String name) =>
    expectLater(find.byKey(shotKey), matchesGoldenFile('goldens/food_ui_$name.png'));

/// First seed whose first question is of [kind] (deterministic).
Future<int> _seedFor(FoodKnowledge f, QuizKind kind) async {
  for (var s = 0; s < 500; s++) {
    final r = await f.newRound(seed: s);
    if (r.questions.isNotEmpty && r.questions.first.kind == kind) return s;
  }
  throw StateError('no seed for $kind');
}

void main() {
  setUpAll(() async {
    await loadRealFonts();
    _real = realRepo();
    _small = smallRepo();
  });
  setUp(() => SharedPreferences.setMockInitialValues({}));

  for (final b in Brightness.values) {
    testWidgets('home (${b.name})', (tester) async {
      _size(tester);
      final r = UiRig(_real);
      for (final id in ['rice', 'wheat', 'mango', 'banana', 'tomato']) {
        await r.food.check(_real.byId(id)!, Verdict.correct);
      }
      await tester.pumpWidget(uiApp(QuizKnowledgeScreen(food: r.food), brightness: b));
      await tester.pumpAndSettle();
      await _match(_n('home', b));
    });

    testWidgets('check names card (${b.name})', (tester) async {
      _size(tester);
      final r = UiRig(_real);
      await tester.pumpWidget(uiApp(CheckNamesScreen(food: r.food), brightness: b));
      await tester.pumpAndSettle();
      await _match(_n('check', b));
    });

    testWidgets('quiz English to Telugu (${b.name})', (tester) async {
      _size(tester);
      final r = UiRig(_real);
      final seed = await _seedFor(r.food, QuizKind.enToTe);
      await tester.pumpWidget(uiApp(QuizScreen(food: r.food, seed: seed), brightness: b));
      await tester.pumpAndSettle();
      await _match(_n('quiz_en_te', b));
    });

    testWidgets('facts list (${b.name})', (tester) async {
      _size(tester);
      final r = UiRig(_real);
      await tester.pumpWidget(uiApp(FactsScreen(food: r.food), brightness: b));
      await tester.pumpAndSettle();
      await _match(_n('facts', b));
    });

    testWidgets('fact detail (${b.name})', (tester) async {
      _size(tester, h: 900);
      await tester.pumpWidget(uiApp(FactDetailScreen(ingredient: _real.byId('rice')!), brightness: b));
      await tester.pumpAndSettle();
      await _match(_n('fact_detail', b));
    });
  }

  testWidgets('check names: no Telugu name yet', (tester) async {
    _size(tester);
    final r = UiRig(_real);
    final mackerel = _real.byId('mackerel')!;
    // Answer everything before it, so it is the card on top.
    for (final c in (await r.food.checkQueue()).cards.takeWhile((c) => c.id != mackerel.id)) {
      await r.food.check(c, Verdict.correct);
    }
    await tester.pumpWidget(uiApp(CheckNamesScreen(food: r.food)));
    await tester.pumpAndSettle();
    expect(find.text('What is it called in Telugu?'), findsOneWidget);
    await _match('check_no_telugu');
  });

  testWidgets('check names: Wrong sheet with Telugu typed', (tester) async {
    _size(tester);
    final r = UiRig(_real);
    await tester.pumpWidget(uiApp(CheckNamesScreen(food: r.food)));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('check-wrong')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const ValueKey('check-spelling')), 'బొప్పాయి | boppayi');
    await tester.enterText(find.byKey(const ValueKey('check-note')), 'also called parangi');
    await tester.pumpAndSettle();
    await _match('check_wrong_sheet');
  });

  testWidgets('check names: all checked (dark)', (tester) async {
    _size(tester);
    final r = UiRig(_small);
    for (final i in _small.all) {
      await r.food.check(i, Verdict.correct);
    }
    await tester.pumpWidget(uiApp(CheckNamesScreen(food: r.food), brightness: Brightness.dark));
    await tester.pumpAndSettle();
    await _match('check_empty_dark');
  });

  testWidgets('quiz Telugu to English, answered wrong, with flag button', (tester) async {
    _size(tester);
    final r = UiRig(_real);
    final seed = await _seedFor(r.food, QuizKind.teToEn);
    final q = (await r.food.newRound(seed: seed)).questions.first;
    await tester.pumpWidget(uiApp(QuizScreen(food: r.food, seed: seed)));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(ValueKey('quiz-opt-${(q.correctIndex + 1) % q.options.length}')));
    await tester.pumpAndSettle();
    await _match('quiz_te_en_wrong');
  });

  testWidgets('quiz origin question: draft fact chip, answered right (dark)', (tester) async {
    _size(tester);
    final r = UiRig(_real);
    final seed = await _seedFor(r.food, QuizKind.origin);
    final q = (await r.food.newRound(seed: seed)).questions.first;
    await tester.pumpWidget(uiApp(QuizScreen(food: r.food, seed: seed), brightness: Brightness.dark));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(ValueKey('quiz-opt-${q.correctIndex}')));
    await tester.pumpAndSettle();
    await _match('quiz_origin_right_dark');
  });

  testWidgets('quiz round summary', (tester) async {
    _size(tester);
    final r = UiRig(_real);
    final round = await r.food.newRound(seed: 3);
    await tester.pumpWidget(uiApp(QuizScreen(food: r.food, seed: 3)));
    await tester.pumpAndSettle();
    for (final (n, q) in round.questions.indexed) {
      await tester.tap(find.byKey(ValueKey('quiz-opt-${n == 2 ? (q.correctIndex + 1) % 4 : q.correctIndex}')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('quiz-next')));
      await tester.pumpAndSettle();
    }
    expect(find.text('4 of 5 right'), findsOneWidget);
    await _match('quiz_summary');
  });

  testWidgets('quiz summary confetti frame (motion on)', (tester) async {
    _size(tester);
    final r = UiRig(_real);
    final round = await r.food.newRound(seed: 3);
    await tester.pumpWidget(uiApp(QuizScreen(food: r.food, seed: 3), still: false));
    await tester.pumpAndSettle();
    for (final q in round.questions) {
      await tester.tap(find.byKey(ValueKey('quiz-opt-${q.correctIndex}')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('quiz-next')));
      await tester.pump();
    }
    for (var i = 0; i < 8; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    await _match('quiz_summary_confetti');
    await tester.pumpAndSettle();
  });

  testWidgets('Diet tab app bar with the Quiz & Knowledge entry', (tester) async {
    _size(tester, h: 300);
    await tester.pumpWidget(uiApp(const DietScreen()));
    await tester.pumpAndSettle();
    await _match('diet_entry');
  });
}
