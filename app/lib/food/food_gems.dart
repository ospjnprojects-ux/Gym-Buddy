/// Gem (ruby) awards of the food name check and quiz (ADDENDUM Q1), through
/// the existing gem ledger. All amounts and daily caps are in
/// lib/gems/gem_config.dart. Keys are idempotent:
/// ```text
///   foodcheck:<ingredientId>:name_te            once per ingredient, ever
///   quiz:<questionId>:<yyyy-mm-dd>              once per question and day
/// ```
/// Nothing is subtracted, and nothing here ever throws into the UI.
library;

import 'package:flutter/foundation.dart';

import '../gems/gem_engine.dart';
import '../gems/gem_store.dart';
import 'food_models.dart';

String foodCheckKey(String ingredientId, [String field = reviewFieldName]) => 'foodcheck:$ingredientId:$field';
String quizGemKey(String questionId, String day) => 'quiz:$questionId:$day';

/// Local "yyyy-mm-dd" of [t].
String foodDay(DateTime t) {
  final d = t.toLocal();
  String two(int n) => n.toString().padLeft(2, '0');
  return '${d.year.toString().padLeft(4, '0')}-${two(d.month)}-${two(d.day)}';
}

class FoodGems {
  FoodGems(this.gems, {DateTime Function()? clock}) : clock = clock ?? DateTime.now;
  final Gems gems;
  final DateTime Function() clock;

  Future<int> _paidToday(String reason) async {
    final today = foodDay(clock());
    final entries = await gems.store.entries();
    return entries.where((e) => e.reason == reason && foodDay(e.at) == today).length;
  }

  /// How many more name checks / quiz answers still pay today.
  Future<({int checks, int quiz})> remainingToday() async {
    try {
      return (
        checks: (GemConfig.foodCheckMaxPerDay - await _paidToday(gemReasonFoodCheck)).clamp(0, 1 << 30),
        quiz: (GemConfig.foodQuizMaxPerDay - await _paidToday(gemReasonFoodQuiz)).clamp(0, 1 << 30),
      );
    } catch (_) {
      return (checks: 0, quiz: 0);
    }
  }

  /// +[GemConfig.foodCheck] for a checked name (any verdict), once per
  /// ingredient, up to the daily cap.
  Future<GemResult> payCheck(String ingredientId) async {
    return _pay(
      GemAward(foodCheckKey(ingredientId), GemConfig.foodCheck, gemReasonFoodCheck),
      GemConfig.foodCheckMaxPerDay,
    );
  }

  /// +[GemConfig.foodQuiz] for a correct answer, once per question and day,
  /// up to the daily cap.
  Future<GemResult> payQuiz(String questionId) async {
    return _pay(
      GemAward(quizGemKey(questionId, foodDay(clock())), GemConfig.foodQuiz, gemReasonFoodQuiz),
      GemConfig.foodQuizMaxPerDay,
    );
  }

  Future<GemResult> _pay(GemAward award, int cap) async {
    try {
      final paid = await _paidToday(award.reason);
      if (paid >= cap) return GemResult(const [], gems.balance.value);
      final added = await gems.store.add([award], clock());
      final b = await gems.refresh();
      if (added.isNotEmpty) gems.changes.value++;
      return GemResult(added, b);
    } catch (e) {
      debugPrint('food gems: ${e.runtimeType}');
      return GemResult.none;
    }
  }
}
