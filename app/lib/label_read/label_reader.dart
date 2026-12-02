import 'checks.dart';
import 'ingredients_parser.dart';
import 'lines.dart';
import 'model.dart';
import 'nutrition_parser.dart';
import 'ocr_box.dart';
import 'serving_parser.dart';
import 'spelling.dart';

/// How [readLabel] works.
class LabelReadOptions {
  const LabelReadOptions({this.safeguards = true, this.vocabulary});

  /// The F1.1 parser without the D2-C number safeguards (for measuring what
  /// the safeguards add; not for the app).
  static const legacy = LabelReadOptions(safeguards: false);

  /// D2-C number safeguards: ingredient-list numbers never become nutrient
  /// values, unit sanity ('l'/'ml' never a nutrient unit, "330 l" serving ->
  /// ml), extra physics checks (fibre, salt/sodium), ranked look-alike-digit
  /// / decimal / unit suggestions, energy near-miss, spelling repair.
  final bool safeguards;

  /// Words for the spelling repair; null = [builtInVocabulary]. Build one
  /// with [LabelVocabulary.withIngredientsJson] to add the app's ingredient
  /// names and aliases.
  final LabelVocabulary? vocabulary;
}

/// Reads one label photo's OCR output: nutrition (both columns), serving,
/// ingredients, additives, allergens, self-checks.
///
/// Pure Dart and synchronous; never throws on odd input (empty, garbage,
/// other scripts). Unreadable fields stay empty, never guessed. No language
/// model: every number shown is a number that was printed; corrections are
/// only offered ([ReadField.suggestion]), except the flagged lost-decimal
/// repair and the flagged "330 l" serving.
LabelReading readLabel(
  List<OcrBox> boxes, {
  LabelReadOptions options = const LabelReadOptions(),
}) {
  final strict = options.safeguards;
  final vocab = options.vocabulary ?? builtInVocabulary;
  final notes = <String>[];
  var work = boxes;
  final repairs = <WordRepair>[];
  final original = Map<OcrBox, OcrBox>.identity();
  if (strict) {
    final (fixed, rs) = repairNutrientBoxes(boxes, vocab);
    for (var i = 0; i < fixed.length; i++) {
      if (!identical(fixed[i], boxes[i])) original[fixed[i]] = boxes[i];
    }
    work = fixed;
    repairs.addAll(rs);
  }
  final lines = buildLines(work);
  final angle = dominantAngle(lines);
  final ing = parseIngredients(lines);
  final nut = parseNutritionLines(
    lines,
    angle,
    excludeBoxIds: strict
        ? {for (final b in ing.text.sources) b.id}
        : const <int>{},
    strict: strict,
  );
  if (nut.per100UnitRepaired) {
    notes.add('"per 100 l" read; taken as per 100 ml');
  }
  final serving = parseServing(lines, strict: strict, notes: notes);
  deriveKcal(nut.table);
  if (strict) deriveSodium(nut.table);
  final fin = finalizeNutrition(nut.table, serving, strict: strict);
  var checks = fin.checks;
  var readPassed = fin.readPassedChecks;
  var servingChecked = serving;
  final finNotes = [...fin.notes];
  if (strict) {
    final rda = rdaConsistency(
      fin.table,
      serving,
      nut.rdaPercent,
      perServe: nut.rdaPerServe,
    );
    checks = [...checks, ...rda.checks];
    servingChecked = rda.serving;
    finNotes.addAll(rda.notes);
    if (rda.checks.any((c) => c.passed == false)) readPassed = false;
  }

  // ingredient words: spelling repair against the vocabulary
  var ingText = ing.text;
  var items = ing.items;
  if (strict && ingText.value != null) {
    final (t, rs) = repairText(ingText.value!, vocab.ingredient, vocab);
    if (rs.isNotEmpty) {
      repairs.addAll(rs);
      ingText = ReadField<String>(
        value: t,
        confidence: ingText.confidence,
        flags: {...ingText.flags, FieldFlag.spellingRepaired},
        sources: ingText.sources,
        rawText: ingText.rawText,
      );
      items = [
        for (final p in splitTopLevel(t))
          Ingredient(p, additives: additivesIn(p)),
      ];
      notes.add(
        'ingredients: repaired ${rs.map((r) => '"${r.from}" -> "${r.to}"').join(', ')}',
      );
    }
  }
  final repairedBoxes = {
    for (final r in repairs)
      if (r.boxId >= 0) r.boxId,
  };
  for (final r in repairs.where((r) => r.boxId >= 0)) {
    notes.add('label word "${r.from}" read as "${r.to}" (${r.reason})');
  }

  // sources point at the boxes as recognised (not the repaired copies), and
  // fields whose label word was repaired say so
  List<OcrBox> orig(List<OcrBox> bs) =>
      original.isEmpty ? bs : [for (final b in bs) original[b] ?? b];
  for (final col in NutrientColumn.values) {
    final m = fin.table.column(col);
    for (final k in m.keys.toList()) {
      final f = m[k]!;
      final rep = f.sources.any((b) => repairedBoxes.contains(b.id));
      if (original.isEmpty && !rep) continue;
      m[k] = f.copyWith(
        sources: orig(f.sources),
        flags: rep ? {...f.flags, FieldFlag.spellingRepaired} : f.flags,
      );
    }
  }
  final servingOut = original.isEmpty
      ? servingChecked
      : ServingInfo(
          size: servingChecked.size.copyWith(
            sources: orig(servingChecked.size.sources),
          ),
          sizeUnit: servingChecked.sizeUnit,
          perPack: servingChecked.perPack.copyWith(
            sources: orig(servingChecked.perPack.sources),
          ),
        );
  if (original.isNotEmpty && ingText.value != null) {
    ingText = ingText.copyWith(sources: orig(ingText.sources));
  }

  final (allergens, mayContain) = parseAllergens(lines);
  notes.insertAll(0, finNotes);
  if (nut.table.columnsFound.isEmpty && !nut.table.isEmpty) {
    notes.add('no "per 100" / "per serving" header found; per 100 assumed');
  }
  return LabelReading(
    nutrition: fin.table,
    serving: servingOut,
    ingredientsText: ingText,
    ingredients: items,
    additives: additivesIn(ingText.value),
    allergens: allergens,
    mayContain: mayContain,
    checks: checks,
    readPassedChecks: readPassed,
    notes: notes,
    lines: [for (final l in lines) l.text],
    repairs: repairs,
  );
}
