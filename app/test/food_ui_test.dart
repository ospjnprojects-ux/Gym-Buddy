// Widget flows of FOOD > QUIZ & KNOWLEDGE (ADDENDUM Q1 UI): home counts and
// sending, check a name, wrong with a suggestion, undo, skip, a missing
// Telugu name, the empty state, a quiz round with a flag, facts search and
// the Sources link, the Diet entry and the Rubies screen food rules.
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gymbuddy/diet_screen.dart';
import 'package:gymbuddy/food/food_facade.dart';
import 'package:gymbuddy/food/review_sender.dart';
import 'package:gymbuddy/food_ui/check_names_screen.dart';
import 'package:gymbuddy/food_ui/facts_screen.dart';
import 'package:gymbuddy/food_ui/knowledge_home.dart';
import 'package:gymbuddy/food_ui/quiz_screen.dart';
import 'package:gymbuddy/gems/gem_config.dart';
import 'package:gymbuddy/gems/gem_store.dart';
import 'package:gymbuddy/gems/gems_screen.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'food_fakes.dart';
import 'food_ui_fakes.dart';

late IngredientRepo _repo;

void _phone(WidgetTester t) {
  t.view.physicalSize = const Size(400, 900) * 2;
  t.view.devicePixelRatio = 2;
  addTearDown(t.view.reset);
}

Future<List<ReviewAnswer>> _answers(UiRig r) => r.store.all();

void main() {
  setUpAll(() => _repo = smallRepo());
  setUp(() => SharedPreferences.setMockInitialValues({}));

  testWidgets('home: tiles with live counts, send disabled at 0, privacy note, auto-send off', (tester) async {
    _phone(tester);
    final r = UiRig(_repo);
    await tester.pumpWidget(uiApp(QuizKnowledgeScreen(food: r.food)));
    await tester.pumpAndSettle();
    expect(find.text('CHECK NAMES'), findsOneWidget);
    expect(find.text('QUIZ'), findsOneWidget);
    expect(find.text('FACTS'), findsOneWidget);
    expect(find.text('Checked 0 of 12'), findsOneWidget);
    expect(find.textContaining('30 $gemName left today'), findsOneWidget);
    expect(find.textContaining('20 $gemName left today'), findsOneWidget);
    expect(find.text(sendPrivacyNote), findsOneWidget);
    expect(find.text('Send my corrections (0)'), findsOneWidget);
    // 0.17.0 (G1): no rubies chip in the app bar (only the progress strip).
    expect(find.byKey(const ValueKey('gem-chip')), findsNothing);
    final btn = tester.widget<ButtonStyleButton>(
      find.ancestor(of: find.text('Send my corrections (0)'), matching: find.byWidgetPredicate((w) => w is ButtonStyleButton)),
    );
    expect(btn.onPressed, isNull);
    expect(tester.widget<SwitchListTile>(find.byKey(const ValueKey('qk-auto'))).value, isFalse);

    // An answer elsewhere updates the counts live.
    final papaya = _repo.byId('papaya')!;
    await r.food.check(papaya, Verdict.correct);
    await tester.pumpAndSettle();
    expect(find.text('Checked 1 of 12'), findsOneWidget);
    expect(find.text('Send my corrections (1)'), findsOneWidget);
    expect(find.textContaining('29 $gemName left today'), findsOneWidget);
  });

  testWidgets('send my corrections: posts, marks sent, says so', (tester) async {
    _phone(tester);
    final r = UiRig(_repo);
    await r.food.check(_repo.byId('papaya')!, Verdict.correct);
    await r.food.check(_repo.byId('okra')!, Verdict.wrong, suggestion: 'బెండకాయ');
    await tester.pumpWidget(uiApp(QuizKnowledgeScreen(food: r.food)));
    await tester.pumpAndSettle();
    expect(find.text('2 not sent yet. They are saved on this phone.'), findsOneWidget);
    await tester.tap(find.text('Send my corrections (2)'));
    await tester.pumpAndSettle();
    expect(r.transport.batches, hasLength(1));
    expect(r.transport.batches.single, hasLength(2));
    expect(find.text('Sent 2 corrections. Thank you!'), findsOneWidget);
    expect(find.text('Send my corrections (0)'), findsOneWidget);
    expect(find.text('Everything is sent.'), findsOneWidget);
  });

  testWidgets('send failure keeps the answers and shows the plain reason', (tester) async {
    _phone(tester);
    final r = UiRig(_repo, transport: FakeTransport([const ReviewPostResult(error: 'Could not reach the server. Your answers are saved on this phone.')]));
    await r.food.check(_repo.byId('papaya')!, Verdict.correct);
    await tester.pumpWidget(uiApp(QuizKnowledgeScreen(food: r.food)));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Send my corrections (1)'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Could not reach the server'), findsOneWidget);
    expect(find.text('Send my corrections (1)'), findsOneWidget);
  });

  testWidgets('auto-send switch persists and sends what is waiting', (tester) async {
    _phone(tester);
    final r = UiRig(_repo);
    await r.food.check(_repo.byId('papaya')!, Verdict.correct);
    await tester.pumpWidget(uiApp(QuizKnowledgeScreen(food: r.food)));
    await tester.pumpAndSettle();
    expect(r.transport.batches, isEmpty, reason: 'off by default: opening the page sends nothing');
    await tester.ensureVisible(find.byKey(const ValueKey('qk-auto')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('qk-auto')));
    await tester.pumpAndSettle();
    expect(await r.food.autoSend(), isTrue);
    expect(r.transport.batches, hasLength(1));
    expect(find.text('Send my corrections (0)'), findsOneWidget);
  });

  testWidgets('check a name: uncertain first, Correct saves, pays +1 with the pop, next card', (tester) async {
    _phone(tester);
    final r = UiRig(_repo);
    await tester.pumpWidget(uiApp(CheckNamesScreen(food: r.food)));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('check-card-papaya')), findsOneWidget);
    expect(find.byKey(const ValueKey('check-draft')), findsOneWidget);
    expect(find.text('Checked 0 of 12'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('check-correct')));
    await tester.pump();
    await tester.pump();
    expect(find.byKey(const ValueKey('gem-pop')), findsOneWidget);
    await tester.pumpAndSettle();
    final a = await _answers(r);
    expect(a.single.ingredientId, 'papaya');
    expect(a.single.verdict, Verdict.correct);
    expect(r.gems.balance.value, GemConfig.foodCheck);
    expect(find.byKey(const ValueKey('check-card-okra')), findsOneWidget);
    expect(find.text('Checked 1 of 12'), findsOneWidget);
  });

  testWidgets('Wrong opens the spelling field + hint; Save stores the suggestion and note', (tester) async {
    _phone(tester);
    final r = UiRig(_repo);
    await tester.pumpWidget(uiApp(CheckNamesScreen(food: r.food)));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('check-wrong')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('check-hint')), findsOneWidget);
    expect(find.textContaining("Telugu keyboard"), findsOneWidget);
    await tester.enterText(find.byKey(const ValueKey('check-spelling')), '  బొప్పాయి | boppayi ');
    await tester.enterText(find.byKey(const ValueKey('check-note')), 'also called parangi');
    await tester.tap(find.byKey(const ValueKey('check-save')));
    await tester.pumpAndSettle();
    final a = (await _answers(r)).single;
    expect(a.verdict, Verdict.wrong);
    expect(a.suggestion, 'బొప్పాయి | boppayi');
    expect(a.note, 'also called parangi');
    expect(find.byKey(const ValueKey('check-card-okra')), findsOneWidget);
  });

  testWidgets('Undo brings the card back first and removes the answer; Skip saves nothing', (tester) async {
    _phone(tester);
    final r = UiRig(_repo);
    await tester.pumpWidget(uiApp(CheckNamesScreen(food: r.food)));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('check-unsure')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('check-card-okra')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('check-undo')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('check-card-papaya')), findsOneWidget);
    expect(find.text('Undone: Papaya'), findsOneWidget);
    expect(await _answers(r), isEmpty);

    await tester.tap(find.byKey(const ValueKey('check-skip')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('check-card-okra')), findsOneWidget);
    expect(await _answers(r), isEmpty);
  });

  testWidgets('no Telugu name: asks for it; Save needs the name', (tester) async {
    _phone(tester);
    final r = UiRig(_repo);
    await tester.pumpWidget(uiApp(CheckNamesScreen(food: r.food)));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('check-skip')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('check-skip')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('check-card-salt')), findsOneWidget);
    expect(find.text('What is it called in Telugu?'), findsOneWidget);
    expect(find.byKey(const ValueKey('check-correct')), findsNothing);
    await tester.tap(find.byKey(const ValueKey('check-write')));
    await tester.pumpAndSettle();
    final save = find.byKey(const ValueKey('check-save'));
    expect(tester.widget<ButtonStyleButton>(save).onPressed, isNull);
    await tester.enterText(find.byKey(const ValueKey('check-spelling')), 'ఉప్పు');
    await tester.pump();
    expect(tester.widget<ButtonStyleButton>(save).onPressed, isNotNull);
    await tester.tap(save);
    await tester.pumpAndSettle();
    final a = (await _answers(r)).single;
    expect(a.ingredientId, 'salt');
    expect(a.suggestion, 'ఉప్పు');
  });

  testWidgets('empty state when every name is checked', (tester) async {
    _phone(tester);
    final r = UiRig(_repo);
    for (final i in _repo.all) {
      await r.food.check(i, Verdict.correct);
    }
    await tester.pumpWidget(uiApp(CheckNamesScreen(food: r.food)));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('check-empty')), findsOneWidget);
    expect(find.text('All names checked!'), findsOneWidget);
    expect(find.text('Checked 12 of 12'), findsOneWidget);
  });

  testWidgets('quiz round: right and wrong feedback, flag, summary with Rubies, play again', (tester) async {
    _phone(tester);
    final r = UiRig(_repo);
    final expected = await r.food.newRound(seed: 7); // same seed, same data = same questions
    await tester.pumpWidget(uiApp(QuizScreen(food: r.food, seed: 7)));
    await tester.pumpAndSettle();
    expect(find.text('Question 1 of 5'), findsOneWidget);
    for (final (n, q) in expected.questions.indexed) {
      final wrongPick = n == 1;
      final pick = wrongPick ? (q.correctIndex + 1) % q.options.length : q.correctIndex;
      await tester.tap(find.byKey(ValueKey('quiz-opt-$pick')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('quiz-feedback')), findsOneWidget);
      if (wrongPick) {
        expect(find.text('Not quite.'), findsOneWidget);
        expect(find.text('The right answer:'), findsOneWidget);
        await tester.tap(find.byKey(const ValueKey('quiz-flag')));
        await tester.pumpAndSettle();
        expect(find.text('Flagged, thank you'), findsOneWidget);
      } else {
        expect(find.text('Right! +${GemConfig.foodQuiz} $gemName'), findsOneWidget);
      }
      // Tapping again after answering changes nothing.
      await tester.tap(find.byKey(ValueKey('quiz-opt-$pick')), warnIfMissed: false);
      await tester.tap(find.byKey(const ValueKey('quiz-next')));
      await tester.pumpAndSettle();
    }
    expect(find.text('4 of 5 right'), findsOneWidget);
    expect(find.text('+${4 * GemConfig.foodQuiz} $gemName'), findsOneWidget);
    expect(r.gems.balance.value, 4 * GemConfig.foodQuiz);
    final flags = await _answers(r);
    expect(flags.single.verdict, Verdict.unsure);
    expect(flags.single.note, startsWith('Flagged in quiz'));
    expect(flags.single.ingredientId, expected.questions[1].ingredientId);

    await tester.tap(find.byKey(const ValueKey('quiz-again')));
    await tester.pumpAndSettle();
    expect(find.text('Question 1 of 5'), findsOneWidget);
  });

  testWidgets('quiz shows the draft fact chip on origin questions', (tester) async {
    _phone(tester);
    final r = UiRig(_repo);
    // Find a seed whose first question is an origin (draft) question.
    int? seed;
    for (var s = 0; s < 200 && seed == null; s++) {
      final round = await r.food.newRound(seed: s);
      if (round.questions.isNotEmpty && round.questions.first.draftFact) seed = s;
    }
    expect(seed, isNotNull);
    await tester.pumpWidget(uiApp(QuizScreen(food: r.food, seed: seed)));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('quiz-draft')), findsOneWidget);
    expect(find.text('draft fact'), findsOneWidget);
  });

  testWidgets('facts: search English / Telugu / transliteration, group chips, open detail', (tester) async {
    _phone(tester);
    final r = UiRig(_repo);
    await tester.pumpWidget(uiApp(FactsScreen(food: r.food)));
    await tester.pumpAndSettle();
    expect(find.text('12 foods'), findsOneWidget);
    await tester.enterText(find.byKey(const ValueKey('facts-search')), 'biyyam');
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('fact-rice')), findsOneWidget);
    expect(find.text('1 food'), findsOneWidget);
    await tester.enterText(find.byKey(const ValueKey('facts-search')), 'మామిడి');
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('fact-mango')), findsOneWidget);
    await tester.enterText(find.byKey(const ValueKey('facts-search')), 'Okra');
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('fact-okra')), findsOneWidget);
    await tester.enterText(find.byKey(const ValueKey('facts-search')), 'zzz');
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('facts-empty')), findsOneWidget);
    await tester.enterText(find.byKey(const ValueKey('facts-search')), '');
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('facts-group-fruits')));
    await tester.pumpAndSettle();
    expect(find.text('4 foods'), findsOneWidget);
    expect(find.byKey(const ValueKey('fact-rice')), findsNothing);
    await tester.tap(find.byKey(const ValueKey('fact-mango')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('fact-telugu')), findsOneWidget);
    expect(find.textContaining('H010'), findsOneWidget);
    expect(find.byKey(const ValueKey('fact-sources')), findsOneWidget);
  });

  testWidgets('Sources opens the cited URL; when the browser fails the link is copied', (tester) async {
    _phone(tester);
    final mango = _repo.byId('mango')!;
    final opened = <String>[];
    await tester.pumpWidget(uiApp(FactDetailScreen(ingredient: mango, open: (_, u) async => opened.add(u))));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.byKey(const ValueKey('fact-sources')));
    await tester.tap(find.byKey(const ValueKey('fact-sources')));
    await tester.pump();
    expect(opened, ['https://example.org/ifct']);

    // The browser cannot open it: the link is copied instead.
    final copied = <String?>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') copied.add((call.arguments as Map)['text'] as String?);
      return null;
    });
    addTearDown(() => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, null));
    final launched = <Uri>[];
    await tester.pumpWidget(
      uiApp(
        FactDetailScreen(
          key: const ValueKey('failing'),
          ingredient: mango,
          open: (c, u) => openSource(c, u, launch: (uri) async {
            launched.add(uri);
            return false;
          }),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.byKey(const ValueKey('fact-sources')));
    await tester.tap(find.byKey(const ValueKey('fact-sources')));
    await tester.pumpAndSettle();
    expect(launched.single.toString(), 'https://example.org/ifct');
    expect(copied, ['https://example.org/ifct']);
    expect(find.text('Could not open the browser. The link is copied.'), findsOneWidget);
  });

  testWidgets('Diet tab has the Quiz & Knowledge entry', (tester) async {
    _phone(tester);
    final r = UiRig(_repo);
    FoodKnowledge.instance = r.food;
    Gems.instance = r.gems;
    await tester.pumpWidget(uiApp(const DietScreen()));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('diet-knowledge')));
    await tester.pumpAndSettle();
    expect(find.byType(QuizKnowledgeScreen), findsOneWidget);
    expect(find.text('Checked 0 of 12'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('qk-check')));
    await tester.pumpAndSettle();
    expect(find.byType(CheckNamesScreen), findsOneWidget);
  });

  testWidgets('Rubies screen lists the food earn rules next to the others', (tester) async {
    _phone(tester);
    await tester.pumpWidget(uiApp(GemsScreen(gems: Gems(store: MemoryGemStore()))));
    await tester.pumpAndSettle();
    for (final rule in [...gemEarnRules, ...foodEarnRules]) {
      expect(find.text(rule.label), findsOneWidget);
    }
    expect(find.text('Check a food name'), findsOneWidget);
    expect(find.text('Up to ${GemConfig.foodQuizMaxPerDay} a day'), findsOneWidget);
  });
}
