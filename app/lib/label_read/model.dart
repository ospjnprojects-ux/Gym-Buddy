import 'ocr_box.dart';

/// Nutrients read from a label. Values are stored in [canonicalUnit].
enum Nutrient {
  energyKcal('energy_kcal', 'kcal'),
  energyKj('energy_kj', 'kJ'),
  fat('fat_g', 'g'),
  saturatedFat('saturated_fat_g', 'g'),
  transFat('trans_fat_g', 'g'),
  cholesterol('cholesterol_mg', 'mg'),
  sodium('sodium_mg', 'mg'),
  carbohydrate('carbohydrate_g', 'g'),
  totalSugars('total_sugars_g', 'g'),
  addedSugars('added_sugars_g', 'g'),
  protein('protein_g', 'g'),
  fibre('fibre_g', 'g'),
  calcium('calcium_mg', 'mg'),

  /// Salt as printed (EU style "Salt 1.2 g"); checked against sodium x 2.5.
  salt('salt_g', 'g');

  const Nutrient(this.key, this.canonicalUnit);

  /// Same keys as tools/label_bench (truth.json, parse_label.py).
  final String key;
  final String canonicalUnit;

  static Nutrient? byKey(String key) {
    for (final n in values) {
      if (n.key == key) return n;
    }
    return null;
  }
}

/// Which column of the nutrition table a value belongs to.
enum NutrientColumn { per100, perServing }

/// Why a field deserves attention (shown next to the field in the UI).
enum FieldFlag {
  /// The OCR engine was unsure about the text of a source box (< 0.8).
  lowOcrConfidence,

  /// Label and value were on different text lines and were paired by
  /// position (curved bottle, column layout).
  geometricMatch,

  /// No "per 100" / "per serving" header was found; the column is assumed.
  basisAssumed,

  /// Printed in another unit (e.g. sodium in g) and converted.
  unitConverted,

  /// kcal computed from the printed kJ (kJ / 4.184); nothing was guessed.
  derivedFromKj,

  /// Printed as "< x"; the value is the upper bound.
  upperBound,

  /// A lost decimal point was restored because the self-checks failed and
  /// exactly one /10 fix made them pass. [ReadField.readValue] has the read.
  decimalRepaired,

  /// Takes part in a failing self-check.
  failsCheck,

  /// Outside the plausible per-100 range.
  outOfRange,

  /// A 6<->9 swap would make the checks pass ([ReadField.suggestion]); the
  /// read value is kept.
  possibleDigitConfusion,

  /// Merge: both photos read the same value.
  agreed,

  /// Merge: only one photo had the value.
  fromOnePhoto,

  /// Merge: photos disagreed; the one whose self-checks pass was taken.
  conflictResolved,

  /// Merge: photos disagreed and neither could be trusted; left empty.
  conflict,

  // ---- D2-C number safeguards ----

  /// Another look-alike digit (1/7, 0/8, 5/6, 3/8) or a lost decimal point
  /// would make the checks pass, or match the energy far better
  /// ([ReadField.suggestion], [ReadField.candidates]); the read value is kept.
  possibleMisread,

  /// The printed unit cannot be right for this value ('l'/'ml' beside a
  /// nutrient, g vs mg against the other values); the read value is kept,
  /// a unit-swapped value may be in [ReadField.suggestion].
  unitDoubt,

  /// An impossible unit was read as the only plausible one ("330 l" serving
  /// -> 330 ml). Shown so the user can see it.
  unitRepaired,

  /// The label word next to the value was spelled wrong by the OCR and was
  /// repaired from the vocabulary ("Cho1estero1" -> cholesterol); see
  /// [LabelReading.repairs].
  spellingRepaired,

  /// Sodium worked out from the printed salt (salt / 2.5).
  derivedFromSalt,

  /// Multi-frame vote: frames disagreed but a clear majority read this value.
  voteSplit,
}

/// Flags that make a field amber: the user must look before saving.
const Set<FieldFlag> suspectFlags = {
  FieldFlag.failsCheck,
  FieldFlag.outOfRange,
  FieldFlag.possibleDigitConfusion,
  FieldFlag.decimalRepaired,
  FieldFlag.conflict,
  FieldFlag.possibleMisread,
  FieldFlag.unitDoubt,
  FieldFlag.unitRepaired,
  FieldFlag.voteSplit,
};

/// Plain words for a flag (for a UI that wants them; label_ui has its own).
String flagReason(FieldFlag f) => switch (f) {
  FieldFlag.lowOcrConfidence => 'Hard to read on the photo',
  FieldFlag.geometricMatch => 'Matched to its label by position',
  FieldFlag.basisAssumed => 'No "per 100" header found; per 100 assumed',
  FieldFlag.unitConverted => 'Converted from another unit',
  FieldFlag.derivedFromKj => 'Worked out from kJ',
  FieldFlag.upperBound => 'Printed as "less than"',
  FieldFlag.decimalRepaired => 'A lost decimal point was put back',
  FieldFlag.failsCheck => 'Does not add up with the other values',
  FieldFlag.outOfRange => 'Unusually high for 100 g',
  FieldFlag.possibleDigitConfusion => '6 and 9 look alike',
  FieldFlag.agreed => 'Both photos read the same',
  FieldFlag.fromOnePhoto => 'Read on one photo only',
  FieldFlag.conflictResolved => 'The photos disagree',
  FieldFlag.conflict => 'The photos disagree; left empty',
  FieldFlag.possibleMisread => 'May have been misread; see the suggestion',
  FieldFlag.unitDoubt => 'The unit read cannot be right for this value',
  FieldFlag.unitRepaired => 'The unit was read wrongly and put right',
  FieldFlag.spellingRepaired => 'The label word was misspelt and repaired',
  FieldFlag.derivedFromSalt => 'Worked out from salt (salt / 2.5)',
  FieldFlag.voteSplit => 'Not every frame read the same value',
};

/// One possible correction of a read value. Never applied by itself: it is
/// offered to the user ([ReadField.suggestion] is the best one).
class ValueCandidate<T> {
  const ValueCandidate(this.value, this.kind, this.reason, this.fixes);

  final T value;

  /// 'digit' (look-alike digit), 'decimal' (lost decimal point), 'unit'.
  final String kind;

  /// Plain words, e.g. "8 and 3 look alike".
  final String reason;

  /// How many failing self-checks this value would make pass (0 for an
  /// energy near-miss candidate).
  final int fixes;

  @override
  String toString() => 'ValueCandidate($value, $kind, fixes $fixes)';
}

/// A word of the OCR text that was repaired from a vocabulary.
class WordRepair {
  const WordRepair(this.boxId, this.from, this.to, this.where, this.reason);

  /// The OCR box the word was in (-1 = the ingredient text).
  final int boxId;
  final String from, to;

  /// 'nutrient' (a nutrition-table word) or 'ingredient'.
  final String where;
  final String reason;

  @override
  String toString() => '$from -> $to ($where)';
}

/// One read value with everything the UI needs to show and highlight it.
class ReadField<T> {
  const ReadField({
    required this.value,
    this.readValue,
    this.suggestion,
    this.alternatives = const [],
    this.confidence = 0,
    this.flags = const {},
    this.sources = const [],
    this.rawText,
    this.photo,
    this.candidates = const [],
    this.printedUnit,
  });

  /// Nothing readable. Never filled with a guess.
  const ReadField.empty({this.flags = const {}, this.alternatives = const []})
    : value = null,
      readValue = null,
      suggestion = null,
      confidence = 0,
      sources = const [],
      rawText = null,
      photo = null,
      candidates = const [],
      printedUnit = null;

  /// Possible corrections, best first (D2-C). [suggestion] is the first one
  /// when it is the single best fix on the whole table; NOT applied.
  final List<ValueCandidate<T>> candidates;

  /// The unit printed after/before the number as read ('g', 'mg', 'mcg',
  /// 'kcal', 'kj', 'ml', 'l'), null when none was printed.
  final String? printedUnit;

  /// Why [suggestion] is offered, in plain words (null = no suggestion).
  String? get suggestionReason {
    if (suggestion == null) return null;
    for (final c in candidates) {
      if (c.value == suggestion) return c.reason;
    }
    return null;
  }

  /// After [mergeReadings]: which photo [sources] belong to (0 = first,
  /// 1 = second). Null for a single-photo reading.
  final int? photo;

  /// The value to prefill (null = unreadable / unresolved conflict).
  final T? value;

  /// What the OCR said when [value] was repaired (decimalRepaired).
  final T? readValue;

  /// A possible correction the user may accept; NOT applied.
  final T? suggestion;

  /// Merge conflict: the values the two photos read.
  final List<T> alternatives;

  /// 0..1.
  final double confidence;
  final Set<FieldFlag> flags;

  /// Recognised boxes the value came from (label and value) for highlighting.
  final List<OcrBox> sources;

  /// The text as read (e.g. "5.4mg").
  final String? rawText;

  bool get hasValue => value != null;
  bool get isSuspect => flags.any(suspectFlags.contains);

  ReadField<T> copyWith({
    T? value,
    T? readValue,
    T? suggestion,
    List<T>? alternatives,
    double? confidence,
    Set<FieldFlag>? flags,
    List<OcrBox>? sources,
    int? photo,
    List<ValueCandidate<T>>? candidates,
    String? printedUnit,
  }) => ReadField<T>(
    value: value ?? this.value,
    readValue: readValue ?? this.readValue,
    suggestion: suggestion ?? this.suggestion,
    alternatives: alternatives ?? this.alternatives,
    confidence: confidence ?? this.confidence,
    flags: flags ?? this.flags,
    sources: sources ?? this.sources,
    rawText: rawText,
    photo: photo ?? this.photo,
    candidates: candidates ?? this.candidates,
    printedUnit: printedUnit ?? this.printedUnit,
  );

  ReadField<T> withFlag(FieldFlag f, {double? maxConfidence}) => copyWith(
    flags: {...flags, f},
    confidence: maxConfidence == null
        ? confidence
        : (confidence < maxConfidence ? confidence : maxConfidence),
  );

  @override
  String toString() =>
      'ReadField($value${flags.isEmpty ? '' : ' ${flags.map((f) => f.name).join(',')}'})';
}

/// Both columns of a nutrition table.
class NutritionTable {
  NutritionTable({
    Map<Nutrient, ReadField<double>>? per100,
    Map<Nutrient, ReadField<double>>? perServing,
    this.per100Unit,
    this.columnsFound = const {},
  }) : per100 = per100 ?? {},
       perServing = perServing ?? {};

  final Map<Nutrient, ReadField<double>> per100;
  final Map<Nutrient, ReadField<double>> perServing;

  /// 'g' or 'ml' from the "per 100 g/ml" header, when printed.
  final String? per100Unit;

  /// Columns whose header was seen on the label.
  final Set<NutrientColumn> columnsFound;

  Map<Nutrient, ReadField<double>> column(NutrientColumn c) =>
      c == NutrientColumn.per100 ? per100 : perServing;

  ReadField<double>? field(
    Nutrient n, [
    NutrientColumn c = NutrientColumn.per100,
  ]) => column(c)[n];

  double? value(Nutrient n, [NutrientColumn c = NutrientColumn.per100]) =>
      column(c)[n]?.value;

  bool get isEmpty => per100.isEmpty && perServing.isEmpty;
}

/// Result of one self-check.
class CheckResult {
  const CheckResult(
    this.id,
    this.column,
    this.passed,
    this.detail, [
    this.involved = const [],
  ]);

  /// e.g. 'energy_vs_macros', 'sugars<=carb', 'range_fat_g'.
  final String id;
  final NutrientColumn column;

  /// true = pass, false = FAIL, null = could not run (missing input).
  final bool? passed;
  final String detail;
  final List<Nutrient> involved;

  /// The check in plain words (what must hold), e.g. "Sugars cannot be more
  /// than carbohydrate".
  String get reason => checkReason(id);

  @override
  String toString() =>
      '$id(${column.name})=${passed == null ? '?' : (passed! ? 'ok' : 'FAIL')}';
}

/// Plain words for a self-check id.
String checkReason(String id) {
  if (id.startsWith('range_')) {
    return 'Value per 100 must be within what food can hold';
  }
  if (id.startsWith('serving_scale_')) {
    return 'Per serving must equal per 100 x serving size / 100';
  }
  return switch (id) {
    'energy_vs_macros' =>
      'Energy must be close to 4 x protein + 4 x carbohydrate + 9 x fat',
    'sugars<=carb' => 'Sugars cannot be more than carbohydrate',
    'added<=total' => 'Added sugars cannot be more than total sugars',
    'sat<=fat' => 'Saturated fat cannot be more than total fat',
    'trans<=fat' => 'Trans fat cannot be more than total fat',
    'fibre<=carb' => 'Fibre cannot be more than carbohydrate',
    'kj_vs_kcal' => 'kJ must be kcal x 4.184',
    'salt_vs_sodium' => 'Salt must be sodium x 2.5',
    'macros_sum<=100' =>
      'Fat + carbohydrate + protein + salt cannot pass 100 g',
    'rda_consistency' =>
      'Each value must match the % of daily allowance printed beside it',
    'serving_macros<=size' =>
      'Fat + carbohydrate + protein cannot weigh more than the serving',
    _ => id,
  };
}

/// One ingredient of the list.
class Ingredient {
  const Ingredient(this.text, {this.additives = const []});

  final String text;

  /// INS / E numbers found in this ingredient, normalised ('INS 330', 'E 330').
  final List<String> additives;

  bool get isAdditive => additives.isNotEmpty;

  @override
  String toString() => text;
}

/// Serving information.
class ServingInfo {
  const ServingInfo({
    this.size = const ReadField.empty(),
    this.sizeUnit,
    this.perPack = const ReadField.empty(),
  });

  /// Serving size in [sizeUnit].
  final ReadField<double> size;

  /// 'g' or 'ml'.
  final String? sizeUnit;
  final ReadField<double> perPack;
}

/// Everything read from one label photo (or merged from two).
class LabelReading {
  LabelReading({
    required this.nutrition,
    this.serving = const ServingInfo(),
    this.ingredientsText = const ReadField.empty(),
    this.ingredients = const [],
    this.additives = const [],
    this.allergens = const [],
    this.mayContain = const [],
    this.checks = const [],
    this.readPassedChecks = true,
    this.notes = const [],
    this.lines = const [],
    this.repairs = const [],
  });

  /// Words repaired from a vocabulary (nutrient names, ingredient words).
  final List<WordRepair> repairs;

  final NutritionTable nutrition;
  final ServingInfo serving;

  /// The ingredient list as one text (sources = the boxes of the list).
  final ReadField<String> ingredientsText;
  final List<Ingredient> ingredients;
  final List<String> additives;

  /// From "Contains ..." / allergen declarations.
  final List<String> allergens;

  /// From "May contain ...".
  final List<String> mayContain;
  final List<CheckResult> checks;

  /// True when the values AS READ (before any flagged repair) passed every
  /// self-check that could run. Used by [mergeReadings].
  final bool readPassedChecks;

  /// Human-readable notes about repairs and suspect values.
  final List<String> notes;

  /// Rebuilt text lines (debugging / "show what was read").
  final List<String> lines;

  bool get checksPass => checks.every((c) => c.passed != false);

  List<CheckResult> get failedChecks =>
      checks.where((c) => c.passed == false).toList();
}
