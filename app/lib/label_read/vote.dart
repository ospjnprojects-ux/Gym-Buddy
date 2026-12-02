import 'checks.dart';
import 'ingredients_parser.dart';
import 'model.dart';

// D2-C 4: multi-frame voting. Several live camera frames of the same label
// are read one by one (readLabel); each field takes the value a strict
// majority of the frames that read it agree on. Disagreement is never
// hidden: a split majority is flagged voteSplit (amber, the other values in
// alternatives), no majority leaves the field EMPTY with conflict.

/// The vote on one field.
class FieldVote {
  const FieldVote({
    required this.value,
    required this.agree,
    required this.voters,
    required this.frames,
    required this.counts,
  });

  /// The majority value (null = nobody read it, or no strict majority).
  final double? value;

  /// Frames that read [value].
  final int agree;

  /// Frames that read any value for this field.
  final int voters;

  /// All frames.
  final int frames;

  /// Value -> how many frames read it.
  final Map<double, int> counts;

  /// The frames did not all read the same value.
  bool get split => counts.length > 1;

  /// Values were read but no value has a strict majority (field left empty).
  bool get conflict => voters > 0 && value == null;

  @override
  String toString() =>
      'FieldVote($value $agree/$voters of $frames${conflict ? ' CONFLICT' : ''})';
}

/// Result of [voteReadings].
class VoteResult {
  VoteResult({
    required this.reading,
    required this.per100,
    required this.perServing,
    required this.servingSize,
    required this.servingsPerPack,
    required this.frames,
  });

  /// The voted reading (self-checks re-run on the voted values).
  final LabelReading reading;
  final Map<Nutrient, FieldVote> per100;
  final Map<Nutrient, FieldVote> perServing;
  final FieldVote servingSize;
  final FieldVote servingsPerPack;
  final int frames;

  Map<Nutrient, FieldVote> column(NutrientColumn c) =>
      c == NutrientColumn.per100 ? per100 : perServing;

  /// Fields the frames could not agree on (left empty).
  List<(NutrientColumn, Nutrient)> get conflicts => [
    for (final col in NutrientColumn.values)
      for (final e in column(col).entries)
        if (e.value.conflict) (col, e.key),
  ];
}

double _key(double v) => double.parse(v.toStringAsFixed(6));

const _keepIfAll = [
  FieldFlag.decimalRepaired,
  FieldFlag.unitRepaired,
  FieldFlag.unitDoubt,
];

(ReadField<double>?, FieldVote) _vote(
  List<ReadField<double>?> fs,
  List<String> notes,
  String what,
) {
  final counts = <double, int>{};
  for (final f in fs) {
    final v = f?.value;
    if (v == null) continue;
    counts.update(_key(v), (c) => c + 1, ifAbsent: () => 1);
  }
  final voters = counts.values.fold<int>(0, (a, b) => a + b);
  if (voters == 0) {
    return (
      null,
      FieldVote(
        value: null,
        agree: 0,
        voters: 0,
        frames: fs.length,
        counts: const {},
      ),
    );
  }
  final ranked = counts.entries.toList()
    ..sort((a, b) => b.value.compareTo(a.value));
  final top = ranked.first;
  final majority = top.value * 2 > voters;
  final alts = [for (final e in ranked) e.key];
  if (!majority) {
    notes.add(
      '$what: frames read ${ranked.map((e) => '${_fmt(e.key)} (${e.value}x)').join(', ')}; '
      'no majority, left empty for the user',
    );
    return (
      ReadField<double>.empty(
        flags: const {FieldFlag.conflict},
        alternatives: alts,
      ),
      FieldVote(
        value: null,
        agree: top.value,
        voters: voters,
        frames: fs.length,
        counts: counts,
      ),
    );
  }
  // the agreeing frames; the first clean one gives sources and raw text
  final agreeing = <(int, ReadField<double>)>[
    for (var i = 0; i < fs.length; i++)
      if (fs[i]?.value != null && _key(fs[i]!.value!) == top.key) (i, fs[i]!),
  ];
  final pick = agreeing.firstWhere(
    (x) => !x.$2.isSuspect,
    orElse: () => agreeing.first,
  );
  final p = pick.$2;
  final flags = {...p.flags}..removeAll(suspectFlags);
  flags.removeAll(const {FieldFlag.agreed, FieldFlag.fromOnePhoto});
  for (final k in _keepIfAll) {
    if (agreeing.every((x) => x.$2.flags.contains(k))) flags.add(k);
  }
  var miss = 1.0;
  for (final x in agreeing) {
    miss *= 1 - x.$2.confidence;
  }
  var conf = 1 - miss;
  if (counts.length > 1) {
    flags.add(FieldFlag.voteSplit);
    conf *= top.value / voters;
    notes.add(
      '$what: frames read ${ranked.map((e) => '${_fmt(e.key)} (${e.value}x)').join(', ')}; '
      'took ${_fmt(top.key)}',
    );
  } else if (voters >= 2) {
    flags.add(FieldFlag.agreed);
  } else {
    flags.add(FieldFlag.fromOnePhoto);
  }
  return (
    ReadField<double>(
      value: p.value,
      readValue: flags.contains(FieldFlag.decimalRepaired) ? p.readValue : null,
      alternatives: counts.length > 1 ? alts : const [],
      confidence: double.parse(conf.toStringAsFixed(6)),
      flags: flags,
      sources: p.sources,
      rawText: p.rawText,
      photo: pick.$1,
      printedUnit: p.printedUnit,
    ),
    FieldVote(
      value: top.key,
      agree: top.value,
      voters: voters,
      frames: fs.length,
      counts: counts,
    ),
  );
}

String _fmt(double v) =>
    v == v.roundToDouble() ? v.toInt().toString() : v.toString();

/// Votes field by field over several readings of the SAME label (live
/// frames, or photos). [ReadField.photo] of a voted field is the index of
/// the frame its sources come from. With one frame the reading is returned
/// re-checked, every field marked fromOnePhoto. An empty list gives an empty
/// reading.
VoteResult voteReadings(List<LabelReading> frames, {bool strict = true}) {
  final notes = <String>[];
  final table = NutritionTable(
    per100Unit: _majority([for (final f in frames) f.nutrition.per100Unit]),
    columnsFound: {for (final f in frames) ...f.nutrition.columnsFound},
  );
  final votes = {
    for (final c in NutrientColumn.values) c: <Nutrient, FieldVote>{},
  };
  for (final col in NutrientColumn.values) {
    for (final n in Nutrient.values) {
      final fs = [for (final f in frames) f.nutrition.column(col)[n]];
      if (fs.every((f) => f == null)) continue;
      final (field, vote) = _vote(fs, notes, '${n.key} (${col.name})');
      votes[col]![n] = vote;
      if (field != null) table.column(col)[n] = field;
    }
  }
  final (size, sizeVote) = _vote(
    [for (final f in frames) f.serving.size],
    notes,
    'serving size',
  );
  final (pack, packVote) = _vote(
    [for (final f in frames) f.serving.perPack],
    notes,
    'servings per pack',
  );
  final serving = ServingInfo(
    size: size ?? const ReadField.empty(),
    sizeUnit: size?.value == null
        ? null
        : frames[size!.photo ?? 0].serving.sizeUnit,
    perPack: pack ?? const ReadField.empty(),
  );
  final fin = finalizeNutrition(table, serving, strict: strict);

  // ingredients: the text most frames agree on; else the longest list
  LabelReading? ing;
  final texts = <String, List<int>>{};
  for (var i = 0; i < frames.length; i++) {
    final t = frames[i].ingredientsText.value;
    if (t == null) continue;
    final k = t.toLowerCase().replaceAll(RegExp(r'\s+'), ' ').trim();
    (texts[k] ??= []).add(i);
  }
  if (texts.isNotEmpty) {
    final best = texts.values.reduce((a, b) => b.length > a.length ? b : a);
    if (best.length * 2 > texts.values.fold<int>(0, (s, l) => s + l.length)) {
      ing = frames[best.first];
    } else {
      ing = frames.reduce(
        (a, b) => b.ingredients.length > a.ingredients.length ? b : a,
      );
      notes.add('ingredients: frames read different lists; took the longest');
    }
  }
  final ingIndex = ing == null ? null : frames.indexOf(ing);
  final ingText = ing == null
      ? const ReadField<String>.empty()
      : ing.ingredientsText.copyWith(photo: ingIndex);
  final allergens = {for (final f in frames) ...f.allergens}.toList()..sort();
  final may = {
    for (final f in frames) ...f.mayContain,
  }.where((x) => !allergens.contains(x)).toList()..sort();
  final seenRepairs = <String>{};
  return VoteResult(
    reading: LabelReading(
      nutrition: fin.table,
      serving: serving,
      ingredientsText: ingText,
      ingredients: ing?.ingredients ?? const [],
      additives: additivesIn(ingText.value),
      allergens: allergens,
      mayContain: may,
      checks: fin.checks,
      readPassedChecks: fin.readPassedChecks,
      notes: [...notes, ...fin.notes],
      lines: [for (final f in frames) ...f.lines],
      repairs: [
        for (final f in frames)
          for (final r in f.repairs)
            if (seenRepairs.add('${r.boxId}|${r.from}|${r.to}')) r,
      ],
    ),
    per100: votes[NutrientColumn.per100]!,
    perServing: votes[NutrientColumn.perServing]!,
    servingSize: sizeVote,
    servingsPerPack: packVote,
    frames: frames.length,
  );
}

String? _majority(List<String?> xs) {
  final counts = <String, int>{};
  for (final x in xs) {
    if (x != null) counts.update(x, (c) => c + 1, ifAbsent: () => 1);
  }
  if (counts.isEmpty) return null;
  final best = counts.entries.reduce((a, b) => b.value > a.value ? b : a);
  return best.key;
}
