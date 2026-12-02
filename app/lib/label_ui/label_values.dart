/// Label reading -> editable values -> confirmed product facts (ADDENDUM F2).
/// Pure Dart (no Flutter): what the review screen shows, which values are
/// suspicious and why, and how the user's confirmed values land on the
/// product. Unreadable fields stay EMPTY; nothing is guessed.
library;

import '../food_model.dart';
import '../label_read/label_read.dart';
import 'net_quantity.dart';

/// One editable row of the review screen.
class LabelFieldSpec {
  const LabelFieldSpec(this.nutrient, this.label, this.unit, [this.productKey]);
  final Nutrient nutrient;
  final String label, unit;

  /// Key in [nutrientKeys] the value feeds (sodium feeds 'salt' converted).
  final String? productKey;
}

const labelFields = [
  LabelFieldSpec(Nutrient.energyKcal, 'Energy', 'kcal', 'kcal'),
  LabelFieldSpec(Nutrient.protein, 'Protein', 'g', 'protein'),
  LabelFieldSpec(Nutrient.carbohydrate, 'Carbohydrate', 'g', 'carbs'),
  LabelFieldSpec(Nutrient.totalSugars, 'Total sugars', 'g', 'sugars'),
  LabelFieldSpec(Nutrient.addedSugars, 'Added sugars', 'g'),
  LabelFieldSpec(Nutrient.fibre, 'Fibre', 'g', 'fiber'),
  LabelFieldSpec(Nutrient.fat, 'Fat', 'g', 'fat'),
  LabelFieldSpec(Nutrient.saturatedFat, 'Saturated fat', 'g', 'sat_fat'),
  LabelFieldSpec(Nutrient.transFat, 'Trans fat', 'g'),
  LabelFieldSpec(Nutrient.cholesterol, 'Cholesterol', 'mg'),
  LabelFieldSpec(Nutrient.sodium, 'Sodium', 'mg', 'salt'),
  LabelFieldSpec(Nutrient.calcium, 'Calcium', 'mg'),
];

/// Salt (g) from sodium (mg): salt = sodium x 2.5.
double saltFromSodiumMg(double mg) => double.parse((mg * 2.5 / 1000).toStringAsFixed(2));

/// Sodium (mg) from salt (g), for showing a product's saved salt.
double sodiumMgFromSalt(double g) => double.parse((g / 2.5 * 1000).toStringAsFixed(0));

/// Plain number text: 5.0 -> "5", 0.25 -> "0.25".
String fmtValue(double v) {
  final s = v.toStringAsFixed(2);
  return s.contains('.') ? s.replaceFirst(RegExp(r'\.?0+$'), '') : s;
}

double? parseValue(String s) {
  final t = s.trim().replaceAll(',', '.');
  if (t.isEmpty) return null;
  final v = double.tryParse(t);
  return v == null || !v.isFinite || v < 0 ? null : v;
}

/// Extra reason for a value the screen computed (not a parser flag).
enum DraftNote {
  /// per 100 g computed from the per-serving column and the serving size.
  fromServing,
}

/// One field as the review screen starts it.
class DraftField {
  DraftField(this.spec, {this.read, this.value, this.notes = const {}, this.saved});
  final LabelFieldSpec spec;

  /// What the parser gave (flags, highlighted boxes); null = not on the label.
  final ReadField<double>? read;

  /// The prefilled value (null = empty; never guessed).
  final double? value;
  final Set<DraftNote> notes;

  /// The product's current value in this field's unit (shown as a hint).
  final double? saved;
}

/// What the review screen shows for one photo set.
class LabelDraft {
  LabelDraft({
    required this.reading,
    required this.fields,
    this.servingG,
    this.servingUnit,
    this.perPack,
    this.ingredientsText = '',
    this.printedMismatch,
    this.netQuantity,
  });

  final LabelReading reading;

  /// G1-B: the pack's net quantity printed on the label (null = not read).
  final NetQuantity? netQuantity;
  final List<DraftField> fields;
  final double? servingG, perPack;
  final String? servingUnit;
  final String ingredientsText;

  /// A product number printed on the label that is NOT the scanned one.
  final String? printedMismatch;

  bool get hasNutrition => fields.any((f) => f.value != null);
  bool get hasIngredients => ingredientsText.trim().isNotEmpty;
  bool get isEmpty => !hasNutrition && !hasIngredients && servingG == null;

  DraftField field(Nutrient n) => fields.firstWhere((f) => f.spec.nutrient == n);
}

double? _savedFor(LabelFieldSpec s, OffProduct? p) {
  if (p == null || s.productKey == null) return null;
  final v = p.nutrient(s.productKey!);
  if (v == null) return null;
  return s.nutrient == Nutrient.sodium ? sodiumMgFromSalt(v) : v;
}

/// Builds the review draft. [mismatch] is the printed-number check result.
LabelDraft draftFrom(LabelReading r, {OffProduct? product, String? mismatch, NetQuantity? net}) {
  final size = r.serving.size.value;
  final unit = r.serving.sizeUnit;
  final fields = <DraftField>[];
  // A number inside the ingredient list is not a nutrient value (the parser
  // can take "sugar, ... INS 330" for total sugars 330): such a field stays
  // empty instead of showing a wrong prefill.
  final ing = r.ingredientsText;
  final ingIds = {for (final b in ing.sources) b.id};
  bool fromIngredients(ReadField<double>? f) =>
      f != null &&
      f.sources.isNotEmpty &&
      f.photo == ing.photo &&
      f.sources.every((b) => ingIds.contains(b.id));
  ReadField<double>? usable(ReadField<double>? f) => fromIngredients(f) ? null : f;
  for (final s in labelFields) {
    final f100 = usable(r.nutrition.field(s.nutrient));
    var value = f100?.value;
    ReadField<double>? read = f100;
    final notes = <DraftNote>{};
    if (value == null && size != null && size > 0) {
      final fs = usable(r.nutrition.field(s.nutrient, NutrientColumn.perServing));
      if (fs?.value != null) {
        value = double.parse((fs!.value! * 100 / size).toStringAsFixed(2));
        read = fs;
        notes.add(DraftNote.fromServing);
      }
    }
    fields.add(DraftField(s, read: read, value: value, notes: notes, saved: _savedFor(s, product)));
  }
  // The self-checks again on exactly what is shown (per 100, after the
  // filters above and the per-serving conversion), so an amber "does not add
  // up" always refers to the numbers on the screen.
  final fails = liveCheckFailures({
    for (final f in fields) f.spec.nutrient: f.value,
    Nutrient.energyKj: usable(r.nutrition.field(Nutrient.energyKj))?.value,
  });
  final checked = [
    for (final f in fields)
      f.read == null || f.value == null
          ? f
          : DraftField(
              f.spec,
              read: f.read!.copyWith(
                flags: {
                  ...f.read!.flags.where((x) => x != FieldFlag.failsCheck),
                  if (fails.contains(f.spec.nutrient)) FieldFlag.failsCheck,
                },
              ),
              value: f.value,
              notes: f.notes,
              saved: f.saved,
            ),
  ];
  return LabelDraft(
    reading: r,
    fields: checked,
    servingG: size,
    servingUnit: unit,
    perPack: r.serving.perPack.value,
    ingredientsText: r.ingredientsText.value ?? '',
    printedMismatch: mismatch,
    netQuantity: net,
  );
}

/// Why a field deserves a look, in plain words (empty = nothing to say).
List<String> fieldReasons(DraftField f) {
  final out = <String>[];
  final r = f.read;
  if (r != null) {
    final fl = r.flags;
    if (fl.contains(FieldFlag.failsCheck)) out.add('Does not add up with the other values');
    if (fl.contains(FieldFlag.outOfRange)) out.add('Unusually high for 100 g');
    if (fl.contains(FieldFlag.decimalRepaired) && r.readValue != null) {
      out.add('Read as ${fmtValue(r.readValue!)}; a lost decimal point was put back');
    }
    if (fl.contains(FieldFlag.possibleDigitConfusion) && r.suggestion != null) {
      out.add('Could be ${fmtValue(r.suggestion!)} (6 and 9 look alike)');
    }
    if (fl.contains(FieldFlag.conflict)) {
      out.add('The photos disagree (${r.alternatives.map(fmtValue).join(' or ')}); left empty');
    } else if (fl.contains(FieldFlag.conflictResolved)) {
      out.add('The photos disagree (${r.alternatives.map(fmtValue).join(' or ')})');
    }
    if (fl.contains(FieldFlag.lowOcrConfidence)) out.add('Hard to read on the photo');
    if (fl.contains(FieldFlag.derivedFromKj)) out.add('Worked out from kJ');
    if (fl.contains(FieldFlag.unitConverted)) out.add('Converted from another unit');
    if (fl.contains(FieldFlag.upperBound)) out.add('Printed as "less than"');
  }
  if (f.notes.contains(DraftNote.fromServing)) out.add('Worked out from the per-serving column');
  return out;
}

/// A field that should be checked before saving (amber on the screen).
bool fieldSuspect(DraftField f) =>
    (f.read?.isSuspect ?? false) || (f.read?.flags.contains(FieldFlag.lowOcrConfidence) ?? false);

/// Self-checks on the values as the user has them NOW (live, while typing):
/// returns the nutrients taking part in a failing check.
Set<Nutrient> liveCheckFailures(Map<Nutrient, double?> values) {
  final plain = <Nutrient, double>{
    for (final e in values.entries)
      if (e.value != null) e.key: e.value!,
  };
  return {
    for (final c in checkValues(plain, NutrientColumn.per100))
      if (c.passed == false) ...c.involved,
  };
}

/// The user's answer on the review screen. The confirmed values are the truth.
class LabelConfirmation {
  LabelConfirmation({
    required this.values,
    this.servingG,
    this.servingUnit,
    this.ingredientsText = '',
    this.barcodeChoice,
    this.corrections = const [],
    this.packG,
    this.packUnit,
  });

  /// G1-B: the pack's net quantity as confirmed (g, or ml when [packUnit]
  /// is 'ml'); null = not known / left empty.
  final double? packG;
  final String? packUnit;

  /// Per 100 g, by nutrient; null = left empty.
  final Map<Nutrient, double?> values;
  final double? servingG;

  /// 'g' or 'ml' as printed (null = g).
  final String? servingUnit;
  final String ingredientsText;

  /// When the label showed another number: the one the user picked.
  final String? barcodeChoice;

  /// Fields the user changed: (key, read, confirmed).
  final List<({String key, double? read, double? confirmed})> corrections;

  bool get isEmpty =>
      values.values.every((v) => v == null) && servingG == null && ingredientsText.trim().isEmpty;
}

/// Changed fields between the draft and the confirmed values.
List<({String key, double? read, double? confirmed})> correctionsOf(
  LabelDraft d,
  Map<Nutrient, double?> confirmed,
) => [
  for (final f in d.fields)
    if (!_same(f.value, confirmed[f.spec.nutrient]))
      (key: f.spec.nutrient.key, read: f.value, confirmed: confirmed[f.spec.nutrient]),
];

bool _same(double? a, double? b) => a == null || b == null ? a == b : (a - b).abs() < 1e-9;

/// Puts the confirmed values on [p]: every non-empty value replaces the
/// product's (the user's word is the truth); empty fields leave the product
/// alone. Returns true when something changed.
bool applyConfirmation(OffProduct p, LabelConfirmation c) {
  var changed = false;
  for (final s in labelFields) {
    final k = s.productKey;
    final v = c.values[s.nutrient];
    if (k == null || v == null) continue;
    final nv = s.nutrient == Nutrient.sodium ? saltFromSodiumMg(v) : v;
    if (p.nutrient(k) != nv) {
      p.setNutrient(k, nv);
      changed = true;
    }
  }
  final sg = c.servingG;
  if (sg != null && sg > 0 && p.servingG != sg) {
    p.servingG = sg;
    p.servingSize = '${fmtValue(sg)} ${c.servingUnit ?? 'g'}';
    changed = true;
  }
  final pack = c.packG;
  if (pack != null && pack > 0 && (p.packG != pack || p.packUnit != (c.packUnit ?? 'g'))) {
    p.packG = pack;
    p.packUnit = c.packUnit ?? 'g';
    changed = true;
  }
  final ing = c.ingredientsText.trim();
  if (ing.isNotEmpty && ing != p.ingredientsText) {
    p.ingredientsText = ing;
    changed = true;
  }
  return changed;
}
