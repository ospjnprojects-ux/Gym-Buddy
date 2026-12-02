import 'checks.dart';
import 'ingredients_parser.dart';
import 'model.dart';

// Port of tools/label_bench/combine.py: two photos of one product.
// agree -> keep; one missing -> take the other; disagree -> take the photo
// whose self-checks pass, else leave EMPTY and mark the conflict.

const _suspect = suspectFlags;

bool _same(double a, double b) => (a - b).abs() <= 1e-6;

ReadField<double>? _mergeNum(
  ReadField<double>? fa,
  ReadField<double>? fb,
  bool passA,
  bool passB,
  List<String> notes,
  String what,
) {
  final va = fa?.value, vb = fb?.value;
  if (va == null && vb == null) return null;
  if (va == null || vb == null) {
    final f = va != null ? fa! : fb!;
    return f.copyWith(
      flags: {...f.flags, FieldFlag.fromOnePhoto},
      photo: va != null ? 0 : 1,
    );
  }
  if (_same(va, vb)) {
    final aClean = fa!.flags.intersection(_suspect).isEmpty;
    final bClean = fb!.flags.intersection(_suspect).isEmpty;
    final pickA = aClean || !bClean;
    final p = pickA ? fa : fb;
    final other = pickA ? fb : fa;
    // a repair confirmed by an independent clean read is no longer a repair
    final flags = {...p.flags}..removeAll(_suspect);
    for (final kept in const [
      FieldFlag.decimalRepaired,
      FieldFlag.unitRepaired,
      FieldFlag.unitDoubt,
    ]) {
      if (p.flags.contains(kept) && other.flags.contains(kept)) {
        flags.add(kept);
      }
    }
    flags.add(FieldFlag.agreed);
    return ReadField<double>(
      value: p.value,
      readValue: flags.contains(FieldFlag.decimalRepaired) ? p.readValue : null,
      confidence: 1 - (1 - fa.confidence) * (1 - fb.confidence),
      flags: flags,
      sources: p.sources,
      rawText: p.rawText,
      photo: pickA ? 0 : 1,
      printedUnit: p.printedUnit,
    );
  }
  final okA = fa!.flags.intersection(_suspect).isEmpty;
  final okB = fb!.flags.intersection(_suspect).isEmpty;
  int? pick;
  if (okA != okB) {
    pick = okA ? 0 : 1;
  } else if (passA != passB) {
    pick = passA ? 0 : 1;
  }
  if (pick == null) {
    notes.add('$what: photos read $va and $vb; left empty for the user');
    return ReadField<double>.empty(
      flags: const {FieldFlag.conflict},
      alternatives: [va, vb],
    );
  }
  final p = pick == 0 ? fa : fb;
  notes.add(
    '$what: photos read $va and $vb; took ${p.value} (photo ${pick + 1}, '
    'its checks pass)',
  );
  return ReadField<double>(
    value: p.value,
    readValue: p.readValue,
    alternatives: [va, vb],
    confidence: p.confidence * 0.7,
    flags: {...p.flags, FieldFlag.conflictResolved},
    sources: p.sources,
    rawText: p.rawText,
    photo: pick,
    printedUnit: p.printedUnit,
  );
}

/// Merges the readings of two photos of the same product, then re-runs the
/// self-checks on the merged values.
LabelReading mergeReadings(
  LabelReading a,
  LabelReading b, {
  bool strict = true,
}) {
  final notes = <String>[];
  final table = NutritionTable(
    per100Unit: a.nutrition.per100Unit ?? b.nutrition.per100Unit,
    columnsFound: {...a.nutrition.columnsFound, ...b.nutrition.columnsFound},
  );
  for (final col in NutrientColumn.values) {
    for (final n in Nutrient.values) {
      final m = _mergeNum(
        a.nutrition.column(col)[n],
        b.nutrition.column(col)[n],
        a.readPassedChecks,
        b.readPassedChecks,
        notes,
        '${n.key} (${col.name})',
      );
      if (m != null) table.column(col)[n] = m;
    }
  }
  // serving: no checks apply, so a disagreement stays a conflict
  final size = _mergeNum(
    a.serving.size,
    b.serving.size,
    true,
    true,
    notes,
    'serving size',
  );
  final perPack = _mergeNum(
    a.serving.perPack,
    b.serving.perPack,
    true,
    true,
    notes,
    'servings per pack',
  );
  final serving = ServingInfo(
    size: size ?? const ReadField.empty(),
    sizeUnit: size?.value == null
        ? null
        : (size!.photo == 1 ? b.serving.sizeUnit : a.serving.sizeUnit),
    perPack: perPack ?? const ReadField.empty(),
  );
  final fin = finalizeNutrition(table, serving, strict: strict);

  // ingredients: the photo whose list has more items (tie: first photo)
  final useB = b.ingredients.length > a.ingredients.length;
  final ing = useB ? b : a;
  final ingText = ing.ingredientsText.value == null
      ? ing.ingredientsText
      : ing.ingredientsText.copyWith(photo: useB ? 1 : 0);
  final allergens = {...a.allergens, ...b.allergens}.toList()..sort();
  final may = {
    ...a.mayContain,
    ...b.mayContain,
  }.where((x) => !allergens.contains(x)).toList()..sort();

  return LabelReading(
    nutrition: fin.table,
    serving: serving,
    ingredientsText: ingText,
    ingredients: ing.ingredients,
    additives: additivesIn(ing.ingredientsText.value),
    allergens: allergens,
    mayContain: may,
    checks: fin.checks,
    readPassedChecks: fin.readPassedChecks,
    notes: [
      for (final x in a.notes) 'photo 1: $x',
      for (final x in b.notes) 'photo 2: $x',
      ...notes,
      ...fin.notes,
    ],
    lines: [...a.lines, ...b.lines],
    repairs: [...a.repairs, ...b.repairs],
  );
}
