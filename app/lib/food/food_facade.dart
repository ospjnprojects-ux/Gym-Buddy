/// FOOD > QUIZ & KNOWLEDGE: the one class the UI uses (ADDENDUM Q1). Pure
/// Dart (no widgets), clock-injected, every dependency replaceable in tests.
/// Nothing here throws into the UI: failures return empty/none results.
///
/// PUBLIC API
/// ```text
///   (`FoodKnowledge.instance`; tests: `FoodKnowledge.resetForTests()`)
///
/// Reference (offline, bundled asset):
///   Future<IngredientRepo> repo()                       loads the asset once
///   Future<List<String>> groups()
///   Future<Ingredient?> ingredient(String id)
///   Future<List<Ingredient>> facts({String query, String? group})
///        FACTS: search English/Telugu/transliteration/aliases, optional group.
///        A fact card shows Ingredient fields; `ifctUrl` is the 'Sources' link.
///
/// CHECK NAMES:
///   Future<CheckQueue> checkQueue()      cards to show: unchecked uncertain
///        ones first, then other unchecked ones, then the ones answered
///        'Not sure' (revisit). `done`/`total` feed the progress bar.
///        'Skip' = the UI just shows the next card (nothing is saved).
///   Future<CheckResult> check(Ingredient i, Verdict v, {String? suggestion, String? note})
///        saves at once (uuid client_id), pays +1 ruby once per ingredient
///        (cap 30/day, in gem_config), then sends if 'send automatically' is on.
///        `suggestion` is kept only for Verdict.wrong; both texts are trimmed
///        and cut to the server limits.
///   Future<ReviewAnswer?> undoLast()     hides the newest answer (the ruby stays paid).
///   Future<ReviewCounts> counts()        total / unsent / correct / wrong / unsure / checked.
///   Future<ReviewAnswer?> lastAnswerFor(String ingredientId, {String field})
///
/// QUIZ:
///   Future<QuizRound> newRound({int count = 5, int? seed})
///        4 options (distractors from the same group), kinds: English->Telugu,
///        Telugu->English, group, native/introduced (origin: always
///        `draftFact`). No question repeats inside a round; ingredients whose
///        name the user marked 'wrong' are left out of the name questions.
///   Future<QuizOutcome> answerQuiz(QuizRound round, int option)
///        records the pick in the round; a correct pick pays +2 rubies (key
///        quiz:<questionId>:<day>, cap 20/day). `outcome.question.correct` and
///        `.explanation` are the right answer to show after a wrong pick.
///   Future<void> flag(QuizQuestion q, {String? note})
///        'Doubt this? Flag it': creates a Check-names answer (verdict
///        'Not sure', note 'Flagged in quiz: <kind>'; name questions -> field
///        name_te, others -> field fact). Pays nothing. The quiz never edits data.
///
/// SENDING (manual by default):
///   Future<int> unsentCount()                            the N of 'Send my corrections (N)'
///   Future<SendOutcome> send()                           batches of 50; safe to repeat
///   Future<bool> autoSend()  /  Future<void> setAutoSend(bool)    persisted per user, default off
///   Future<SendOutcome?> sendIfAuto()                    call when the screen opens
///   const sendPrivacyNote                                'Only your name checks and notes are sent, nothing else'
///   Future<({int checks, int quiz})> gemsLeftToday()
///   ValueNotifier<int> changes                           bumped on every answer/undo/send
/// ```
library;

import 'dart:math';

import 'package:flutter/foundation.dart';

import '../gems/gem_store.dart' show GemResult, Gems;
import 'food_gems.dart';
import 'food_models.dart';
import 'ingredient_repo.dart';
import 'quiz_engine.dart';
import 'review_sender.dart';
import 'review_store.dart';

export '../gems/gem_store.dart' show GemResult;
export 'food_models.dart';
export 'ingredient_repo.dart' show IngredientRepo;
export 'quiz_engine.dart' show QuizAnswerRecord, QuizRound, quizOptions, quizRoundSize;
export 'review_sender.dart' show SendOutcome;

const sendPrivacyNote = 'Only your name checks and notes are sent, nothing else.';

/// The check cards in order, with progress.
class CheckQueue {
  const CheckQueue(this.cards, {required this.done, required this.total});

  /// Cards still to show, first = next.
  final List<Ingredient> cards;

  /// Ingredients with a settled (correct/wrong) answer, and all ingredients.
  final int done, total;
  double get progress => total == 0 ? 0 : done / total;
}

/// What one name check did.
class CheckResult {
  const CheckResult(this.answer, this.gems, {this.sendOutcome});
  final ReviewAnswer answer;
  final GemResult gems;

  /// Set when 'send automatically' is on and a send was tried.
  final SendOutcome? sendOutcome;
}

/// What one quiz answer did.
class QuizOutcome {
  const QuizOutcome(this.record, this.gems);
  final QuizAnswerRecord record;
  final GemResult gems;
  bool get correct => record.correct;
  QuizQuestion get question => record.question;
}

class FoodKnowledge {
  FoodKnowledge({
    Future<IngredientRepo> Function()? loadRepo,
    ReviewStore? store,
    ReviewSender? sender,
    Gems? gems,
    DateTime Function()? clock,
    Random? seeds,
  }) : clock = clock ?? DateTime.now,
       _load = loadRepo ?? IngredientRepo.load,
       store = store ?? DbReviewStore(),
       // ignore: prefer_initializing_formals
       _gems = gems,
       _seeds = seeds ?? Random() {
    this.sender = sender ?? ReviewSender(store: this.store, clock: this.clock);
  }

  /// The app-wide instance; tests swap it (registered in test_support.dart).
  static FoodKnowledge instance = FoodKnowledge();
  static void resetForTests() => instance = FoodKnowledge();

  final DateTime Function() clock;
  final ReviewStore store;
  late final ReviewSender sender;
  final Future<IngredientRepo> Function() _load;
  final Gems? _gems;
  final Random _seeds;

  /// Bumped when an answer, an undo or a send changed something.
  final changes = ValueNotifier<int>(0);

  IngredientRepo? _repo;
  Future<IngredientRepo>? _loading;

  FoodGems get _foodGems => FoodGems(_gems ?? Gems.instance, clock: clock);
  void _changed() => changes.value++;

  // ---- reference ----

  Future<IngredientRepo> repo() async {
    final have = _repo;
    if (have != null) return have;
    final r = await (_loading ??= _load());
    // An empty result (asset missing) is not cached, so a later call retries.
    if (r.isEmpty) {
      _loading = null;
    } else {
      _repo = r;
    }
    return r;
  }

  Future<List<String>> groups() async => (await repo()).groups;
  Future<Ingredient?> ingredient(String id) async => (await repo()).byId(id);

  Future<List<Ingredient>> facts({String query = '', String? group}) async =>
      (await repo()).search(query, group: group);

  // ---- check names ----

  Future<List<ReviewAnswer>> _answers() async {
    try {
      return await store.all();
    } catch (_) {
      return const [];
    }
  }

  Future<CheckQueue> checkQueue() async {
    final r = await repo();
    final latest = latestNameVerdicts(await _answers());
    bool settled(Ingredient i) => latest[i.id] == Verdict.correct || latest[i.id] == Verdict.wrong;
    final fresh = <Ingredient>[], again = <Ingredient>[];
    for (final i in r.all) {
      if (settled(i)) continue;
      (latest.containsKey(i.id) ? again : fresh).add(i);
    }
    int uncertainFirst(Ingredient a, Ingredient b) => (b.uncertain ? 1 : 0) - (a.uncertain ? 1 : 0);
    // List.sort is not stable: sort an indexed copy so ties keep file order.
    List<Ingredient> ordered(List<Ingredient> l) {
      final idx = [for (var n = 0; n < l.length; n++) (n, l[n])];
      idx.sort((a, b) {
        final c = uncertainFirst(a.$2, b.$2);
        return c != 0 ? c : a.$1.compareTo(b.$1);
      });
      return [for (final e in idx) e.$2];
    }

    return CheckQueue([...ordered(fresh), ...ordered(again)], done: r.all.where(settled).length, total: r.length);
  }

  Future<CheckResult> check(Ingredient i, Verdict v, {String? suggestion, String? note}) async {
    final a = ReviewAnswer(
      clientId: newClientId(),
      ingredientId: i.id,
      field: reviewFieldName,
      verdict: v,
      at: clock().toUtc(),
      suggestion: v == Verdict.wrong ? cleanText(suggestion, reviewMaxSuggestion) : null,
      note: cleanText(note, reviewMaxNote),
    );
    await store.add(a, clock());
    final gems = await _foodGems.payCheck(i.id);
    _changed();
    return CheckResult(a, gems, sendOutcome: await _autoSend());
  }

  Future<ReviewAnswer?> undoLast() async {
    try {
      final a = await store.undoLast(clock());
      if (a != null) _changed();
      return a;
    } catch (_) {
      return null;
    }
  }

  Future<ReviewCounts> counts() async => countAnswers(await _answers());

  Future<ReviewAnswer?> lastAnswerFor(String ingredientId, {String field = reviewFieldName}) async {
    ReviewAnswer? last;
    for (final a in await _answers()) {
      if (a.ingredientId == ingredientId && a.field == field) last = a;
    }
    return last;
  }

  // ---- quiz ----

  Future<QuizRound> newRound({int count = quizRoundSize, int? seed, Set<String> avoidQuestions = const {}}) async {
    final r = await repo();
    final latest = latestNameVerdicts(await _answers());
    final wrong = {
      for (final e in latest.entries)
        if (e.value == Verdict.wrong) e.key,
    };
    // Ingredients whose name the user called wrong are left out of the round
    // (their draft name must not be taught back as the right answer).
    return QuizEngine(r).round(
      count: count,
      seed: seed ?? _seeds.nextInt(1 << 31),
      excludeIds: wrong,
      avoidQuestions: avoidQuestions,
    );
  }

  Future<QuizOutcome?> answerQuiz(QuizRound round, int option) async {
    final rec = round.answer(option);
    if (rec == null) return null;
    final gems = rec.correct ? await _foodGems.payQuiz(rec.question.id) : GemResult(const [], null);
    _changed();
    return QuizOutcome(rec, gems);
  }

  Future<void> flag(QuizQuestion q, {String? note}) async {
    final base = 'Flagged in quiz: ${quizKindCode(q.kind)}';
    final extra = cleanText(note, reviewMaxNote - base.length - 2);
    await store.add(
      ReviewAnswer(
        clientId: newClientId(),
        ingredientId: q.ingredientId,
        field: q.isNameQuestion ? reviewFieldName : reviewFieldFact,
        verdict: Verdict.unsure,
        at: clock().toUtc(),
        note: extra == null ? base : '$base - $extra',
      ),
      clock(),
    );
    _changed();
    await _autoSend();
  }

  // ---- sending ----

  Future<int> unsentCount() => sender.unsentCount();

  Future<SendOutcome> send() async {
    final o = await sender.send();
    _changed();
    return o;
  }

  Future<bool> autoSend() => sender.autoSend();
  Future<void> setAutoSend(bool on) => sender.setAutoSend(on);

  Future<SendOutcome?> sendIfAuto() async {
    final o = await sender.sendIfAuto();
    if (o != null) _changed();
    return o;
  }

  Future<SendOutcome?> _autoSend() async {
    try {
      return await sendIfAuto();
    } catch (_) {
      return null;
    }
  }

  Future<({int checks, int quiz})> gemsLeftToday() => _foodGems.remainingToday();
}
