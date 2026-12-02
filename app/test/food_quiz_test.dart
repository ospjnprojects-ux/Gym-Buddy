// ADDENDUM Q1 quiz engine: seeded and repeatable, 4 options with same-group
// distractors, every kind, no repeats inside a round, draft-fact flags.
import 'package:flutter_test/flutter_test.dart';
import 'package:gymbuddy/food/food_models.dart';
import 'package:gymbuddy/food/ingredient_repo.dart';
import 'package:gymbuddy/food/quiz_engine.dart';

import 'food_fakes.dart';

List<String> _sig(QuizRound r) => [for (final q in r.questions) '${q.id}|${q.options.map((o) => o.text).join(',')}|${q.correctIndex}'];

void main() {
  late IngredientRepo repo;
  late QuizEngine engine;
  setUp(() async {
    repo = await fixtureRepo();
    engine = QuizEngine(repo);
  });

  test('the same seed gives the same round; another seed differs', () {
    expect(_sig(engine.round(seed: 7)), _sig(engine.round(seed: 7)));
    final others = {for (var s = 0; s < 8; s++) _sig(engine.round(seed: s)).join('#')};
    expect(others.length, greaterThan(1));
  });

  test('a round has 5 questions, none repeated, one per ingredient, each with a valid answer', () {
    for (var seed = 0; seed < 40; seed++) {
      final r = engine.round(seed: seed);
      expect(r.questions, hasLength(5));
      final ids = r.questions.map((q) => q.id).toList();
      expect(ids.toSet(), hasLength(ids.length), reason: 'seed $seed');
      expect(r.questions.map((q) => q.ingredientId).toSet(), hasLength(5), reason: 'seed $seed');
      for (final q in r.questions) {
        final texts = q.options.map((o) => o.text).toList();
        expect(texts.toSet(), hasLength(texts.length), reason: '${q.id} options differ');
        expect(q.correctIndex, inInclusiveRange(0, q.options.length - 1));
        final ing = repo.byId(q.ingredientId)!;
        switch (q.kind) {
          case QuizKind.enToTe:
            expect(q.prompt, ing.nameEn);
            expect(q.correct.text, ing.nameTe);
          case QuizKind.teToEn:
            expect(q.prompt, ing.nameTe);
            expect(q.promptSub, ing.transliteration);
            expect(q.correct.text, ing.nameEn);
          case QuizKind.group:
            expect(q.correct.text, ing.group);
          case QuizKind.origin:
            expect(ing.hasOrigin, isTrue);
            expect(q.correct.text, ing.origin == Origin.native ? originNative : originIntroduced);
        }
      }
    }
  });

  test('name questions have 4 options and distractors from the same group first', () {
    // fruits has 4 members in the fixture: a fruit's 3 distractors are fruits.
    final mango = repo.byId('mango')!;
    for (var seed = 0; seed < 10; seed++) {
      final q = engine.questionFor(QuizKind.enToTe, mango, seed: seed)!;
      expect(q.options, hasLength(quizOptions));
      final fruitNames = repo.inGroup('fruits').map((i) => i.nameTe).toSet();
      expect(q.options.map((o) => o.text).toSet(), fruitNames);
      final back = engine.questionFor(QuizKind.teToEn, mango, seed: seed)!;
      expect(back.options.map((o) => o.text).toSet(), repo.inGroup('fruits').map((i) => i.nameEn).toSet());
    }
    // cereals has 3 members: two same-group distractors + one from elsewhere.
    final rice = engine.questionFor(QuizKind.enToTe, repo.byId('rice')!, seed: 3)!;
    expect(rice.options, hasLength(4));
    expect(rice.options.map((o) => o.text), containsAll([repo.byId('wheat')!.nameTe, repo.byId('ragi')!.nameTe]));
  });

  test('group question: 4 distinct groups; origin question: two answers, always a draft fact', () {
    final g = engine.questionFor(QuizKind.group, repo.byId('tomato')!, seed: 1)!;
    expect(g.options, hasLength(4));
    expect(g.correct.text, 'vegetables (kura)');
    final tomato = engine.questionFor(QuizKind.origin, repo.byId('tomato')!)!;
    expect(tomato.options.map((o) => o.text), [originNative, originIntroduced]);
    expect(tomato.correct.text, originIntroduced);
    expect(tomato.draftFact, isTrue);
    expect(engine.questionFor(QuizKind.origin, repo.byId('mango')!)!.correct.text, originNative);
    // 'unsure' origin items are never asked about their origin
    expect(engine.questionFor(QuizKind.origin, repo.byId('okra')!), isNull);
    expect(engine.questionFor(QuizKind.origin, repo.byId('wheat')!), isNull);
  });

  test('items without a Telugu name get no name questions; names flag draft unless verified by the owner', () {
    expect(engine.questionFor(QuizKind.enToTe, repo.byId('salt')!), isNull);
    expect(engine.questionFor(QuizKind.teToEn, repo.byId('salt')!), isNull);
    for (var seed = 0; seed < 20; seed++) {
      final r = engine.round(seed: seed, count: 12);
      expect(r.questions.any((q) => q.ingredientId == 'salt' && q.isNameQuestion), isFalse);
    }
    expect(engine.questionFor(QuizKind.enToTe, repo.byId('mango')!)!.draftFact, isTrue);
    expect(engine.questionFor(QuizKind.enToTe, repo.byId('ragi')!)!.draftFact, isFalse);
  });

  test('excluded ingredients and recently asked questions are left out when possible', () {
    for (var seed = 0; seed < 10; seed++) {
      final r = engine.round(seed: seed, excludeIds: {'mango', 'rice', 'tomato'});
      expect(r.questions.any((q) => {'mango', 'rice', 'tomato'}.contains(q.ingredientId)), isFalse);
    }
    final first = engine.round(seed: 5);
    final again = engine.round(seed: 5, avoidQuestions: {for (final q in first.questions) q.id});
    expect(again.questions.map((q) => q.id).toSet().intersection(first.questions.map((q) => q.id).toSet()), isEmpty);
    // a tiny pool still returns what it can, without repeating
    final tiny = IngredientRepo.parse('[{"id":"a","name_en":"A","name_te_draft":"అ","group":"g"},{"id":"b","name_en":"B","name_te_draft":"బ","group":"g"}]');
    final r = QuizEngine(tiny).round(seed: 1);
    expect(r.questions.length, lessThanOrEqualTo(2));
    expect(r.questions.map((q) => q.id).toSet(), hasLength(r.questions.length));
  });

  test('a round is played question by question; wrong picks do not stop it', () {
    final r = engine.round(seed: 2);
    expect(r.done, isFalse);
    expect(r.answer(99), isNull); // out of range: nothing recorded
    var correct = 0;
    for (var i = 0; i < 5; i++) {
      final q = r.current!;
      final pick = i.isEven ? q.correctIndex : (q.correctIndex + 1) % q.options.length;
      final rec = r.answer(pick)!;
      expect(rec.correct, i.isEven);
      if (rec.correct) correct++;
    }
    expect(r.done, isTrue);
    expect(r.current, isNull);
    expect(r.answer(0), isNull);
    expect((r.asked, r.correctCount), (5, correct));
  });
}
