/// Quiz engine (ADDENDUM Q1): short rounds of questions about the bundled
/// ingredient reference. Pure and deterministic: the same seed and the same
/// reference give the same round. Distractors come from the SAME food group
/// first (so "rice" is not told apart from "tamarind" by its group alone);
/// a question never repeats inside a round (one question per ingredient and
/// kind, and at most one per ingredient). The quiz never changes data.
library;

import 'dart:math';

import 'food_models.dart';
import 'ingredient_repo.dart';

const quizRoundSize = 5, quizOptions = 4;

/// The two origin answers (fixed order).
const originNative = 'Native to India', originIntroduced = 'Introduced';

class QuizEngine {
  QuizEngine(this.repo);
  final IngredientRepo repo;

  /// A new round of up to [count] questions. [seed] makes it repeatable
  /// (null: time based by the caller). [excludeIds] are ingredients to leave
  /// out (e.g. names the user marked wrong), [avoidQuestions] question ids to
  /// skip when possible (recently asked). [kinds] limits the kinds.
  QuizRound round({
    int count = quizRoundSize,
    required int seed,
    Set<String> excludeIds = const {},
    Set<String> avoidQuestions = const {},
    Set<QuizKind> kinds = const {...QuizKind.values},
  }) {
    final rng = Random(seed);
    final pool = [
      for (final i in repo.all)
        if (!excludeIds.contains(i.id)) i,
    ]..shuffle(rng);
    final used = <QuizKind, int>{};
    final questions = <QuizQuestion>[];
    final ids = <String>{};
    for (final pass in [true, false]) {
      // First pass skips recently asked questions; second fills the gap.
      for (final ing in pool) {
        if (questions.length >= count) break;
        if (questions.any((q) => q.ingredientId == ing.id)) continue;
        final order = [...kinds]..shuffle(rng);
        order.sort((a, b) => (used[a] ?? 0).compareTo(used[b] ?? 0));
        for (final k in order) {
          final q = _build(k, ing, rng);
          if (q == null || ids.contains(q.id)) continue;
          if (pass && avoidQuestions.contains(q.id)) continue;
          questions.add(q);
          ids.add(q.id);
          used[k] = (used[k] ?? 0) + 1;
          break;
        }
      }
      if (questions.length >= count) break;
    }
    return QuizRound(questions);
  }

  /// One question of [kind] about [ing] (null when it cannot be asked: no
  /// Telugu name, unsure origin, not enough different options).
  QuizQuestion? questionFor(QuizKind kind, Ingredient ing, {int seed = 0}) => _build(kind, ing, Random(seed));

  QuizQuestion? _build(QuizKind kind, Ingredient ing, Random rng) {
    switch (kind) {
      case QuizKind.enToTe:
        if (!ing.hasTelugu) return null;
        return _names(kind, ing, rng, prompt: ing.nameEn, correct: _te(ing), pick: _te, need: (i) => i.hasTelugu);
      case QuizKind.teToEn:
        if (!ing.hasTelugu) return null;
        return _names(
          kind,
          ing,
          rng,
          prompt: ing.nameTe,
          promptSub: ing.transliteration,
          correct: QuizOption(ing.nameEn),
          pick: (i) => QuizOption(i.nameEn),
          need: (i) => true,
        );
      case QuizKind.group:
        if (ing.group.isEmpty) return null;
        final groups = repo.groups.where((g) => g != ing.group).toList()..shuffle(rng);
        if (groups.isEmpty) return null;
        final opts = [ing.group, ...groups.take(quizOptions - 1)]..shuffle(rng);
        return QuizQuestion(
          id: _id(kind, ing),
          kind: kind,
          ingredientId: ing.id,
          prompt: ing.nameEn,
          promptSub: ing.hasTelugu ? ing.nameTe : '',
          options: [for (final g in opts) QuizOption(g)],
          correctIndex: opts.indexOf(ing.group),
          draftFact: !ing.verified && ing.uncertain,
          explanation: '${ing.nameEn}: ${ing.group}',
        );
      case QuizKind.origin:
        if (!ing.hasOrigin) return null;
        final native = ing.origin == Origin.native;
        return QuizQuestion(
          id: _id(kind, ing),
          kind: kind,
          ingredientId: ing.id,
          prompt: ing.nameEn,
          promptSub: ing.hasTelugu ? ing.nameTe : '',
          options: const [QuizOption(originNative), QuizOption(originIntroduced)],
          correctIndex: native ? 0 : 1,
          draftFact: true, // origins are always draft facts
          explanation: ing.originText.isEmpty ? (native ? originNative : originIntroduced) : ing.originText,
        );
    }
  }

  static QuizOption _te(Ingredient i) => QuizOption(i.nameTe, sub: i.transliteration);

  static String _id(QuizKind k, Ingredient i) => '${quizKindCode(k)}:${i.id}';

  QuizQuestion? _names(
    QuizKind kind,
    Ingredient ing,
    Random rng, {
    required String prompt,
    String promptSub = '',
    required QuizOption correct,
    required QuizOption Function(Ingredient) pick,
    required bool Function(Ingredient) need,
  }) {
    final seen = <String>{correct.text};
    final picked = <QuizOption>[];
    // Same group first, then everything else; each part in seeded order.
    final same = [
      for (final i in repo.all)
        if (i.id != ing.id && i.group == ing.group && need(i)) i,
    ]..shuffle(rng);
    final other = [
      for (final i in repo.all)
        if (i.id != ing.id && i.group != ing.group && need(i)) i,
    ]..shuffle(rng);
    for (final i in [...same, ...other]) {
      if (picked.length >= quizOptions - 1) break;
      final o = pick(i);
      if (o.text.isEmpty || !seen.add(o.text)) continue;
      picked.add(o);
    }
    if (picked.isEmpty) return null;
    final opts = [correct, ...picked]..shuffle(rng);
    return QuizQuestion(
      id: _id(kind, ing),
      kind: kind,
      ingredientId: ing.id,
      prompt: prompt,
      promptSub: promptSub,
      options: opts,
      correctIndex: opts.indexOf(correct),
      draftFact: !ing.verified,
      explanation: ing.hasTelugu
          ? '${ing.nameEn} = ${ing.nameTe}${ing.transliteration.isEmpty ? '' : ' (${ing.transliteration})'}'
          : ing.nameEn,
    );
  }
}

/// One answered question of a round.
class QuizAnswerRecord {
  const QuizAnswerRecord(this.question, this.picked);
  final QuizQuestion question;
  final int picked;
  bool get correct => question.isCorrect(picked);
}

/// A round in progress: ask [current], call [answer], repeat until [done].
class QuizRound {
  QuizRound(List<QuizQuestion> questions) : questions = List.unmodifiable(questions);
  final List<QuizQuestion> questions;
  final _answers = <QuizAnswerRecord>[];

  List<QuizAnswerRecord> get answers => List.unmodifiable(_answers);
  int get asked => _answers.length;
  bool get done => _answers.length >= questions.length;
  QuizQuestion? get current => done ? null : questions[_answers.length];
  int get correctCount => _answers.where((a) => a.correct).length;

  /// Records the pick for [current]; null when the round is over or [option]
  /// is out of range.
  QuizAnswerRecord? answer(int option) {
    final q = current;
    if (q == null || option < 0 || option >= q.options.length) return null;
    final r = QuizAnswerRecord(q, option);
    _answers.add(r);
    return r;
  }
}
