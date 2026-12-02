import 'dart:math' as math;

import 'model.dart';

const double kjPerKcal = 4.184;

/// Salt = sodium x 2.5 (EU 1169/2011 Annex I).
const double saltPerSodium = 2.5;

/// Plausible maximum per 100 g/ml (prototype ranges + kJ).
const Map<Nutrient, double> per100Max = {
  Nutrient.energyKcal: 900,
  Nutrient.energyKj: 3800,
  Nutrient.fat: 100,
  Nutrient.carbohydrate: 100,
  Nutrient.protein: 100,
  Nutrient.totalSugars: 100,
  Nutrient.addedSugars: 100,
  Nutrient.saturatedFat: 100,
  Nutrient.transFat: 100,
  Nutrient.sodium: 40000,
  Nutrient.cholesterol: 3000,
  Nutrient.calcium: 3000,
  Nutrient.fibre: 100,
  Nutrient.salt: 100,
};

String _f(double v) {
  final s = v.toStringAsFixed(2);
  return s.contains('.') ? s.replaceFirst(RegExp(r'\.?0+$'), '') : s;
}

/// Self-checks on one column of plain values (port of `self_checks`, plus
/// the D2-C physics: fibre <= carbohydrate, salt = sodium x 2.5, salt in the
/// macro sum).
///
/// [kcalDerived]: kcal was computed from kJ, so the kJ/kcal check is skipped.
/// [sodiumDerived]: sodium was computed from salt, so salt/sodium is skipped.
/// [strict]: false = only the F1.1 checks (for measuring).
List<CheckResult> checkValues(
  Map<Nutrient, double> n,
  NutrientColumn col, {
  bool kcalDerived = false,
  bool sodiumDerived = false,
  bool strict = true,
}) {
  final res = <CheckResult>[];
  final p = n[Nutrient.protein];
  final c = n[Nutrient.carbohydrate];
  final f = n[Nutrient.fat];
  final kj = n[Nutrient.energyKj];
  final e = n[Nutrient.energyKcal] ?? (kj == null ? null : kj / kjPerKcal);
  final eKey = n[Nutrient.energyKcal] != null
      ? Nutrient.energyKcal
      : Nutrient.energyKj;
  if (p != null && c != null && f != null && e != null) {
    final calc = 4 * p + 4 * c + 9 * f;
    final tol = math.max(0.15 * math.max(e, calc), 8.0);
    res.add(
      CheckResult(
        'energy_vs_macros',
        col,
        (calc - e).abs() <= tol,
        'energy ${_f(e)} vs 4P+4C+9F=${_f(calc)}',
        [eKey, Nutrient.protein, Nutrient.carbohydrate, Nutrient.fat],
      ),
    );
  } else {
    res.add(
      CheckResult('energy_vs_macros', col, null, 'missing input', const []),
    );
  }
  void le(String id, Nutrient a, Nutrient b) {
    final va = n[a], vb = n[b];
    if (va == null || vb == null) return;
    res.add(
      CheckResult(id, col, va <= vb + 0.05, '${_f(va)} <= ${_f(vb)}', [a, b]),
    );
  }

  le('sugars<=carb', Nutrient.totalSugars, Nutrient.carbohydrate);
  le('added<=total', Nutrient.addedSugars, Nutrient.totalSugars);
  le('sat<=fat', Nutrient.saturatedFat, Nutrient.fat);
  le('trans<=fat', Nutrient.transFat, Nutrient.fat);
  if (strict) le('fibre<=carb', Nutrient.fibre, Nutrient.carbohydrate);
  final kc = n[Nutrient.energyKcal];
  if (kj != null && kc != null && !kcalDerived) {
    final tol = math.max(0.06 * kj, 4.0);
    res.add(
      CheckResult(
        'kj_vs_kcal',
        col,
        (kj - kc * kjPerKcal).abs() <= tol,
        '${_f(kj)} kJ vs ${_f(kc)} kcal x 4.184',
        [Nutrient.energyKj, Nutrient.energyKcal],
      ),
    );
  }
  final salt = n[Nutrient.salt];
  final na = n[Nutrient.sodium];
  if (strict && salt != null && na != null && !sodiumDerived) {
    final exp = na * saltPerSodium / 1000;
    final tol = math.max(0.15 * math.max(salt, exp), 0.06);
    res.add(
      CheckResult(
        'salt_vs_sodium',
        col,
        (salt - exp).abs() <= tol,
        'salt ${_f(salt)} g vs sodium ${_f(na)} mg x 2.5 = ${_f(exp)} g',
        [Nutrient.salt, Nutrient.sodium],
      ),
    );
  }
  if (col == NutrientColumn.per100) {
    for (final e in per100Max.entries) {
      final v = n[e.key];
      if (v != null && !(v >= 0 && v <= e.value)) {
        res.add(
          CheckResult(
            'range_${e.key.key}',
            col,
            false,
            '${_f(v)} outside 0..${_f(e.value)}',
            [e.key],
          ),
        );
      }
    }
    final macros = [
      Nutrient.fat,
      Nutrient.carbohydrate,
      Nutrient.protein,
      if (strict) Nutrient.salt,
    ].where((m) => n[m] != null).toList();
    if (macros.length >= 2) {
      final sum = macros.fold<double>(0, (s, m) => s + n[m]!);
      res.add(
        CheckResult(
          'macros_sum<=100',
          col,
          sum <= 102,
          '${macros.map((m) => m.key.replaceAll('_g', '')).join('+')}='
              '${_f(sum)} per 100',
          macros,
        ),
      );
    }
  }
  return res;
}

/// Per-serving value vs per-100 value scaled by the serving size; and (D2-C)
/// the macros of one serving cannot weigh more than the serving.
List<CheckResult> servingScaleChecks(
  NutritionTable t,
  ServingInfo s, {
  bool strict = true,
}) {
  final size = s.size.value;
  if (size == null || size <= 0) return const [];
  final res = <CheckResult>[];
  if (strict && s.sizeUnit == 'g') {
    final macros = [
      Nutrient.fat,
      Nutrient.carbohydrate,
      Nutrient.protein,
    ].where((m) => t.perServing[m]?.value != null).toList();
    if (macros.isNotEmpty) {
      final sum = macros.fold<double>(0, (a, m) => a + t.perServing[m]!.value!);
      res.add(
        CheckResult(
          'serving_macros<=size',
          NutrientColumn.perServing,
          sum <= size * 1.02 + 0.5,
          'fat+carb+protein per serving ${_f(sum)} g vs serving ${_f(size)} g',
          macros,
        ),
      );
    }
  }
  final u100 = t.per100Unit;
  if (u100 != null && s.sizeUnit != null && u100 != s.sizeUnit) {
    return res;
  }
  for (final n in Nutrient.values) {
    final a = t.per100[n]?.value;
    final b = t.perServing[n]?.value;
    if (a == null || b == null) continue;
    final exp = a * size / 100;
    final absTol = switch (n.canonicalUnit) {
      'kcal' || 'kJ' => 5.0,
      'mg' => 5.0,
      _ => 0.6,
    };
    final ok = (b - exp).abs() <= math.max(0.15 * exp, absTol);
    res.add(
      CheckResult(
        'serving_scale_${n.key}',
        NutrientColumn.perServing,
        ok,
        'per serving ${_f(b)} vs per 100 ${_f(a)} x ${_f(size)}/100 = ${_f(exp)}',
        [n],
      ),
    );
  }
  return res;
}

/// Result of [finalizeNutrition].
class FinalNutrition {
  FinalNutrition(this.table, this.checks, this.readPassedChecks, this.notes);
  final NutritionTable table;
  final List<CheckResult> checks;
  final bool readPassedChecks;
  final List<String> notes;
}

/// Flags set by [finalizeNutrition] itself (cleared when it runs again).
const _checkFlags = {
  FieldFlag.failsCheck,
  FieldFlag.outOfRange,
  FieldFlag.possibleDigitConfusion,
  FieldFlag.possibleMisread,
};

Map<Nutrient, double> _values(Map<Nutrient, ReadField<double>> m) => {
  for (final e in m.entries)
    if (e.value.value != null) e.key: e.value.value!,
};

bool _kcalDerived(Map<Nutrient, ReadField<double>> m) =>
    m[Nutrient.energyKcal]?.flags.contains(FieldFlag.derivedFromKj) ?? false;

bool _sodiumDerived(Map<Nutrient, ReadField<double>> m) =>
    m[Nutrient.sodium]?.flags.contains(FieldFlag.derivedFromSalt) ?? false;

List<CheckResult> _colChecks(
  Map<Nutrient, ReadField<double>> m,
  Map<Nutrient, double> vals,
  NutrientColumn col,
  bool strict,
) => checkValues(
  vals,
  col,
  kcalDerived: _kcalDerived(m),
  sodiumDerived: _sodiumDerived(m),
  strict: strict,
);

List<CheckResult> _allChecks(NutritionTable t, ServingInfo s, bool strict) => [
  for (final col in NutrientColumn.values)
    if (t.column(col).isNotEmpty)
      ..._colChecks(t.column(col), _values(t.column(col)), col, strict),
  ...servingScaleChecks(t, s, strict: strict),
];

/// Derives kcal from kJ where only kJ was printed (flagged derivedFromKj).
void deriveKcal(NutritionTable t) {
  for (final col in NutrientColumn.values) {
    final m = t.column(col);
    final kj = m[Nutrient.energyKj];
    if (kj?.value == null || m[Nutrient.energyKcal]?.value != null) continue;
    m[Nutrient.energyKcal] = ReadField<double>(
      value: double.parse((kj!.value! / kjPerKcal).toStringAsFixed(1)),
      confidence: kj.confidence,
      flags: {...kj.flags.difference(_checkFlags), FieldFlag.derivedFromKj},
      sources: kj.sources,
      rawText: kj.rawText,
      photo: kj.photo,
    );
  }
}

/// Derives sodium (mg) from the printed salt (g) where only salt was printed
/// (salt / 2.5 x 1000, flagged derivedFromSalt + unitConverted).
void deriveSodium(NutritionTable t) {
  for (final col in NutrientColumn.values) {
    final m = t.column(col);
    final salt = m[Nutrient.salt];
    if (salt?.value == null || m[Nutrient.sodium]?.value != null) continue;
    m[Nutrient.sodium] = ReadField<double>(
      value: double.parse(
        (salt!.value! / saltPerSodium * 1000).toStringAsFixed(1),
      ),
      confidence: salt.confidence,
      flags: {
        ...salt.flags.difference(_checkFlags),
        FieldFlag.derivedFromSalt,
        FieldFlag.unitConverted,
      },
      sources: salt.sources,
      rawText: salt.rawText,
      photo: salt.photo,
    );
  }
}

ReadField<double> _rebuild(
  ReadField<double> f, {
  double? suggestion,
  List<ValueCandidate<double>> candidates = const [],
  Set<FieldFlag>? flags,
  double? confidence,
}) => ReadField<double>(
  value: f.value,
  readValue: f.readValue,
  suggestion: suggestion,
  alternatives: f.alternatives,
  confidence: confidence ?? f.confidence,
  flags: flags ?? f.flags,
  sources: f.sources,
  rawText: f.rawText,
  photo: f.photo,
  candidates: candidates,
  printedUnit: f.printedUnit,
);

/// Runs the self-checks, applies the only repair the prototype allows (a lost
/// decimal point, flagged, original kept in readValue), offers ranked
/// look-alike-digit / decimal / unit suggestions (never applied), and flags
/// every field that takes part in a failing check.
///
/// [strict] = the D2-C safeguards; false = the F1.1 behaviour (6/9 only).
FinalNutrition finalizeNutrition(
  NutritionTable t,
  ServingInfo serving, {
  bool strict = true,
}) {
  // start from clean check flags (also used again after a merge / vote)
  for (final col in NutrientColumn.values) {
    final m = t.column(col);
    for (final k in m.keys.toList()) {
      final f = m[k]!;
      if (f.flags.intersection(_checkFlags).isEmpty &&
          f.suggestion == null &&
          f.candidates.isEmpty) {
        continue;
      }
      m[k] = _rebuild(f, flags: f.flags.difference(_checkFlags));
    }
  }
  final notes = <String>[];
  final initial = _allChecks(t, serving, strict);
  final readPassed = initial.every((c) => c.passed != false);

  for (final col in NutrientColumn.values) {
    final m = t.column(col);
    if (m.isEmpty) continue;
    final derived = _kcalDerived(m);
    final vals = _values(m);
    final before = _colChecks(m, vals, col, strict);
    final failing = before.where((c) => c.passed == false).toList();
    if (failing.isEmpty) {
      if (strict) _energyNearMiss(m, col, notes);
      continue;
    }

    // 1. lost decimal point: integer read >= 10, /10 makes every failing
    //    check it is part of pass and breaks nothing; must be the only one.
    final repairs = <Nutrient, double>{};
    final involved = {for (final c in failing) ...c.involved};
    for (final n in involved) {
      final f = m[n];
      if (f == null || f.value == null || f.readValue != null) continue;
      if (_isDerived(f)) continue;
      // printed in another unit ("Sodium 50 g"): a g/mg mix-up is likelier
      // than a lost decimal point; offered as a suggestion instead
      if (strict && f.flags.contains(FieldFlag.unitConverted)) continue;
      final raw = f.rawText ?? '';
      if (!RegExp(r'^\d{2,4}$').hasMatch(raw) || f.value! < 10) continue;
      final trial = {...vals, n: f.value! / 10};
      if (!_fixes(before, _colChecks(m, trial, col, strict), n)) {
        continue;
      }
      if (n == Nutrient.energyKcal || n == Nutrient.energyKj) {
        final p = vals[Nutrient.protein];
        final c = vals[Nutrient.carbohydrate];
        final fa = vals[Nutrient.fat];
        if (p != null && c != null && fa != null) {
          final calc = 4 * p + 4 * c + 9 * fa;
          final e = n == Nutrient.energyKcal
              ? f.value! / 10
              : f.value! / 10 / kjPerKcal;
          if ((calc - e).abs() > math.max(0.05 * calc, 1)) continue;
        }
      }
      repairs[n] = f.value! / 10;
    }
    if (repairs.length == 1) {
      final n = repairs.keys.first;
      final f = m[n]!;
      m[n] = ReadField<double>(
        value: repairs[n],
        readValue: f.value,
        confidence: math.min(f.confidence, 0.4),
        flags: {...f.flags, FieldFlag.decimalRepaired},
        sources: f.sources,
        rawText: f.rawText,
        photo: f.photo,
        printedUnit: f.printedUnit,
      );
      notes.add(
        '${n.key} (${col.name}): read ${_f(f.value!)}, failed '
        '${failing.where((c) => c.involved.contains(n)).map((c) => c.id).join(', ')}; '
        'taken as ${_f(repairs[n]!)} (decimal point lost?)',
      );
    } else if (repairs.length > 1) {
      notes.add(
        '${col.name}: several values could have lost a decimal point '
        '(${repairs.keys.map((n) => n.key).join(', ')}); nothing repaired',
      );
    }

    // 2. suggestions: never applied.
    if (strict) {
      _suggest(m, col, notes);
    } else {
      _legacySixNine(m, col, derived, notes);
    }
  }

  // final checks and flags
  final checks = _allChecks(t, serving, strict);
  for (final c in checks) {
    if (c.passed != false) continue;
    final isRange = c.id.startsWith('range_');
    final cols = c.id.startsWith('serving_scale_')
        ? NutrientColumn.values
        : [c.column];
    for (final col in cols) {
      final m = t.column(col);
      for (final n in c.involved) {
        final f = m[n];
        if (f == null || f.value == null) continue;
        m[n] = f.withFlag(
          isRange ? FieldFlag.outOfRange : FieldFlag.failsCheck,
          maxConfidence: isRange ? 0.2 : 0.3,
        );
      }
    }
  }
  if (strict) _charConfidence(t);
  return FinalNutrition(t, checks, readPassed, notes);
}

bool _isDerived(ReadField<double> f) =>
    f.flags.contains(FieldFlag.derivedFromKj) ||
    f.flags.contains(FieldFlag.derivedFromSalt);

/// The F1.1 rule: a lone 6 <-> 9 swap that makes the checks pass.
void _legacySixNine(
  Map<Nutrient, ReadField<double>> m,
  NutrientColumn col,
  bool derived,
  List<String> notes,
) {
  final vals2 = _values(m);
  final before2 = checkValues(vals2, col, kcalDerived: derived, strict: false);
  final failing2 = before2.where((c) => c.passed == false).toList();
  for (final n in {for (final c in failing2) ...c.involved}) {
    final f = m[n];
    if (f == null || f.value == null || f.readValue != null) continue;
    final raw = f.rawText ?? '';
    final works = <double>{};
    for (var i = 0; i < raw.length; i++) {
      final ch = raw[i];
      if (ch != '6' && ch != '9') continue;
      final swapped =
          raw.substring(0, i) + (ch == '6' ? '9' : '6') + raw.substring(i + 1);
      final v = double.tryParse(swapped.replaceAll(',', '.'));
      if (v == null || f.value! == 0) continue;
      final scaled =
          v *
          (f.value! / (double.tryParse(raw.replaceAll(',', '.')) ?? f.value!));
      final trial = {...vals2, n: scaled};
      if (_fixes(
        before2,
        checkValues(trial, col, kcalDerived: derived, strict: false),
        n,
      )) {
        works.add(double.parse(scaled.toStringAsFixed(6)));
      }
    }
    if (works.length == 1) {
      m[n] = _rebuild(
        f,
        suggestion: works.first,
        confidence: math.min(f.confidence, 0.3),
        flags: {...f.flags, FieldFlag.possibleDigitConfusion},
      );
      notes.add(
        '${n.key} (${col.name}): read ${_f(f.value!)}; '
        '${_f(works.first)} (6/9 swap) would pass the checks',
      );
    }
  }
}

// ---------------------------------------------------------------------------
// D2-C digit-level doubt
// ---------------------------------------------------------------------------

/// Look-alike digits (OCR confusions seen on labels) and how likely each
/// swap is (higher = more likely; used to break ties between candidates
/// that fix the same number of checks).
const Map<String, List<(String, int)>> confusableDigits = {
  '6': [('9', 5), ('5', 3)],
  '9': [('6', 5)],
  '1': [('7', 4)],
  '7': [('1', 4)],
  '0': [('8', 3)],
  '8': [('0', 3), ('3', 2)],
  '5': [('6', 3)],
  '3': [('8', 2)],
};

/// A lost decimal point is the likeliest slip; a g/mg mix-up on a value
/// printed in the other unit is likelier still (it is why the value is
/// implausible); kJ read as kcal is rare.
const _wDecimal = 6, _wUnitSwap = 7, _wKcalKj = 2;

class _Cand {
  _Cand(this.n, this.value, this.kind, this.reason, this.weight, this.conf);
  final Nutrient n;
  final double value;
  final String kind, reason;
  final int weight;

  /// OCR confidence of the changed character (1 when unknown).
  final double conf;
  int fixes = 0;

  bool sameRank(_Cand o) => fixes == o.fixes && weight == o.weight;

  int compareTo(_Cand o) {
    var c = o.fixes.compareTo(fixes);
    if (c != 0) return c;
    c = o.weight.compareTo(weight);
    if (c != 0) return c;
    return conf.compareTo(o.conf);
  }
}

double _round6(double v) => double.parse(v.toStringAsFixed(6));

/// Unit factor printed -> canonical (1 when unknown).
double _unitFactor(String? printed, Nutrient n) {
  const mass = {'g': 1.0, 'mg': 1e-3, 'mcg': 1e-6};
  final from = mass[printed];
  final to = mass[n.canonicalUnit];
  if (from == null || to == null) return 1;
  return from / to;
}

/// Parses a raw number the same way it was parsed first (thousands comma or
/// decimal comma), times [factor].
double? _parseLike(String raw, String original, double readValue, double k) {
  final i = original.indexOf(',');
  if (i >= 0) {
    final thousands = double.tryParse(original.replaceAll(',', ''));
    final useThousands =
        thousands != null && (_round6(thousands * k) - readValue).abs() < 1e-6;
    final v = double.tryParse(
      useThousands ? raw.replaceAll(',', '') : raw.replaceAll(',', '.'),
    );
    return v == null ? null : _round6(v * k);
  }
  final v = double.tryParse(raw);
  return v == null ? null : _round6(v * k);
}

/// Character confidences of [f]'s raw number (null = not known).
List<double>? _rawCharConf(ReadField<double> f) {
  final raw = f.rawText;
  if (raw == null || raw.isEmpty) return null;
  for (final b in f.sources) {
    final cc = b.charConfidences;
    if (cc == null) continue;
    final i = b.text.indexOf(raw);
    if (i >= 0) return cc.sublist(i, i + raw.length);
  }
  return null;
}

List<_Cand> _candidatesFor(
  Nutrient n,
  ReadField<double> f, {
  bool digits = true,
  bool decimal = true,
  bool units = true,
}) {
  final out = <_Cand>[];
  final v = f.value;
  final raw = f.rawText;
  if (v == null || raw == null || raw.isEmpty || _isDerived(f)) return out;
  if (f.readValue != null) return out; // already repaired: one change only
  final k = _unitFactor(f.printedUnit, n);
  final cc = _rawCharConf(f);
  if (digits) {
    for (var i = 0; i < raw.length; i++) {
      final alts = confusableDigits[raw[i]];
      if (alts == null) continue;
      for (final (to, w) in alts) {
        final s = raw.substring(0, i) + to + raw.substring(i + 1);
        final nv = _parseLike(s, raw, v, k);
        if (nv == null || nv == v) continue;
        final low = cc != null && cc[i] < 0.6;
        out.add(
          _Cand(
            n,
            nv,
            'digit',
            '${raw[i]} and $to look alike',
            w + (low ? 3 : 0),
            cc?[i] ?? 1,
          ),
        );
      }
    }
  }
  if (decimal && RegExp(r'^\d{2,4}$').hasMatch(raw) && v >= 10) {
    out.add(
      _Cand(
        n,
        _round6(v / 10),
        'decimal',
        'the decimal point may have been lost',
        _wDecimal,
        1,
      ),
    );
    if (raw.length >= 3) {
      out.add(
        _Cand(
          n,
          _round6(v / 100),
          'decimal',
          'the decimal point may have been lost',
          _wDecimal - 1,
          1,
        ),
      );
    }
  }
  if (units) {
    final pu = f.printedUnit;
    if (n.canonicalUnit == 'mg' && pu == 'g') {
      out.add(
        _Cand(n, _round6(v / 1000), 'unit', 'g and mg mixed up', _wUnitSwap, 1),
      );
    } else if (n.canonicalUnit == 'g' && pu == 'mg') {
      out.add(
        _Cand(n, _round6(v * 1000), 'unit', 'mg and g mixed up', _wUnitSwap, 1),
      );
    } else if (n == Nutrient.energyKcal && (pu == null || pu == 'kcal')) {
      out.add(
        _Cand(
          n,
          _round6(v / kjPerKcal),
          'unit',
          'kJ printed where kcal was read',
          _wKcalKj,
          1,
        ),
      );
    }
  }
  return out;
}

/// Checks fixed by [after] compared with [before]; -1 when something that
/// passed now fails (or a new check fails).
int _fixCount(List<CheckResult> before, List<CheckResult> after) {
  final a = {for (final c in after) c.id: c.passed};
  var fixed = 0;
  for (final c in before) {
    // a range check is only listed when it fails: absent = now passes
    final now = a.containsKey(c.id)
        ? a[c.id]
        : (c.id.startsWith('range_') ? true : null);
    if (c.passed == false && now == true) fixed++;
    if (c.passed == true && now == false) return -1;
  }
  for (final c in after) {
    if (c.passed == false && !before.any((b) => b.id == c.id)) return -1;
  }
  return fixed;
}

/// Ranks look-alike-digit, decimal and unit candidates by how many failing
/// checks each would make pass (breaking none). The single best candidate on
/// the column becomes [ReadField.suggestion] (flag possibleDigitConfusion for
/// a 6/9 swap, possibleMisread otherwise); a tie means no suggestion (the
/// candidates are still listed). Repeats for the failures left, up to 3.
void _suggest(
  Map<Nutrient, ReadField<double>> m,
  NutrientColumn col,
  List<String> notes,
) {
  final assumed = <Nutrient, double>{};
  final done = <Nutrient>{};
  final listed = <Nutrient, List<_Cand>>{};
  for (var round = 0; round < 3; round++) {
    final vals = {..._values(m), ...assumed};
    final before = _colChecks(m, vals, col, true);
    final failing = before.where((c) => c.passed == false).toList();
    if (failing.isEmpty) break;
    final cands = <_Cand>[];
    for (final n in {for (final c in failing) ...c.involved}) {
      if (done.contains(n)) continue;
      final f = m[n];
      if (f == null) continue;
      for (final c in _candidatesFor(n, f)) {
        final fx = _fixCount(
          before,
          _colChecks(m, {...vals, n: c.value}, col, true),
        );
        if (fx < 1) continue;
        c.fixes = fx;
        cands.add(c);
      }
    }
    if (cands.isEmpty) break;
    cands.sort((a, b) => a.compareTo(b));
    for (final c in cands) {
      if (round == 0) (listed[c.n] ??= []).add(c);
    }
    final best = cands.first;
    final tie = cands.skip(1).any((c) => c.sameRank(best) && c.n != best.n);
    final sameField = cands
        .skip(1)
        .any((c) => c.n == best.n && c.sameRank(best) && c.value != best.value);
    if (tie || sameField) {
      notes.add(
        '${col.name}: several corrections would pass the checks equally '
        '(${cands.where((c) => c.sameRank(best)).map((c) => '${c.n.key} ${_f(c.value)}').join(', ')}); '
        'no suggestion',
      );
      // every field that may hold the slip is marked; none is preferred
      for (final n in {
        for (final c in cands)
          if (c.sameRank(best)) c.n,
      }) {
        final f = m[n]!;
        m[n] = _rebuild(
          f,
          candidates: _toCandidates(listed[n] ?? const [], null),
          confidence: math.min(f.confidence, 0.3),
          flags: {...f.flags, FieldFlag.possibleMisread},
        );
        done.add(n);
      }
      break;
    }
    final f = m[best.n]!;
    final six9 =
        best.kind == 'digit' &&
        best.reason.contains('6') &&
        best.reason.contains('9');
    m[best.n] = _rebuild(
      f,
      suggestion: best.value,
      candidates: _toCandidates(listed[best.n] ?? [best], best),
      confidence: math.min(f.confidence, 0.3),
      flags: {
        ...f.flags,
        six9 ? FieldFlag.possibleDigitConfusion : FieldFlag.possibleMisread,
      },
    );
    notes.add(
      '${best.n.key} (${col.name}): read ${_f(f.value!)}; ${_f(best.value)} '
      '(${best.reason}) would pass ${best.fixes} failing check(s)',
    );
    assumed[best.n] = best.value;
    done.add(best.n);
  }
  // fields with candidates but no suggestion: list them for the user
  for (final e in listed.entries) {
    if (done.contains(e.key)) continue;
    final f = m[e.key]!;
    m[e.key] = _rebuild(f, candidates: _toCandidates(e.value, null));
  }
}

List<ValueCandidate<double>> _toCandidates(List<_Cand> cs, _Cand? first) {
  final seen = <double>{};
  final ordered = [?first, ...cs];
  return [
    for (final c in ordered)
      if (seen.add(c.value))
        ValueCandidate<double>(c.value, c.kind, c.reason, c.fixes),
  ];
}

/// Energy near-miss: all checks pass, but the energy is more than 5 % away
/// from 4P+4C+9F while ONE look-alike-digit / decimal change of energy,
/// protein, carbohydrate or fat makes it match within 1 %. Offered as a
/// suggestion (amber), never applied. Catches 36.8 read as 39.8 that the
/// wide energy tolerance lets through.
void _energyNearMiss(
  Map<Nutrient, ReadField<double>> m,
  NutrientColumn col,
  List<String> notes,
) {
  final vals = _values(m);
  final p = vals[Nutrient.protein];
  final c = vals[Nutrient.carbohydrate];
  final fa = vals[Nutrient.fat];
  final kc = vals[Nutrient.energyKcal];
  if (p == null || c == null || fa == null || kc == null) return;
  if (_kcalDerived(m)) return;
  double rel(Map<Nutrient, double> v) {
    final calc =
        4 * v[Nutrient.protein]! +
        4 * v[Nutrient.carbohydrate]! +
        9 * v[Nutrient.fat]!;
    final e = v[Nutrient.energyKcal]!;
    final d = (calc - e).abs();
    if (d <= 0.5) return 0;
    return d / math.max(math.max(calc, e), 1);
  }

  if (rel(vals) <= 0.05) return;
  final before = _colChecks(m, vals, col, true);
  final cands = <_Cand>[];
  for (final n in [
    Nutrient.energyKcal,
    Nutrient.protein,
    Nutrient.carbohydrate,
    Nutrient.fat,
  ]) {
    final f = m[n]!;
    for (final cand in _candidatesFor(n, f, units: false)) {
      final trial = {...vals, n: cand.value};
      if (rel(trial) > 0.01) continue;
      if (_fixCount(before, _colChecks(m, trial, col, true)) < 0) continue;
      cands.add(cand);
    }
  }
  if (cands.isEmpty) return;
  cands.sort((a, b) => a.compareTo(b));
  final best = cands.first;
  final fields = {for (final c in cands) c.n};
  final tied = cands
      .skip(1)
      .any((x) => x.sameRank(best) && x.value != best.value);
  // other fields that could hold the slip are marked too (no suggestion)
  for (final n in fields) {
    if (!tied && n == best.n) continue;
    final f = m[n]!;
    m[n] = _rebuild(
      f,
      candidates: _toCandidates([
        for (final c in cands)
          if (c.n == n) c,
      ], null),
      confidence: math.min(f.confidence, 0.4),
      flags: {...f.flags, FieldFlag.possibleMisread},
    );
  }
  if (tied) {
    notes.add(
      '${col.name}: energy is ${(rel(vals) * 100).toStringAsFixed(0)} % off '
      '4P+4C+9F; a look-alike digit in '
      '${fields.map((n) => n.key).join(' or ')} may be misread',
    );
    return;
  }
  final f = m[best.n]!;
  final six9 = best.reason.contains('6') && best.reason.contains('9');
  m[best.n] = _rebuild(
    f,
    suggestion: best.value,
    candidates: _toCandidates([best], best),
    confidence: math.min(f.confidence, 0.4),
    flags: {
      ...f.flags,
      six9 ? FieldFlag.possibleDigitConfusion : FieldFlag.possibleMisread,
    },
  );
  notes.add(
    '${best.n.key} (${col.name}): read ${_f(f.value!)}; energy is '
    '${(rel(vals) * 100).toStringAsFixed(0)} % off 4P+4C+9F, ${_f(best.value)} '
    '(${best.reason}) would match it',
  );
}

// ---------------------------------------------------------------------------
// %RDA cross-check: the "% of daily allowance" column is a second printing of
// every value. value x serving / 100 / RDA x 100 = % for every row with the
// same serving, so pct x RDA / value is one number for the whole column (=
// serving / 100). A row off that number holds a misread value (or a misread
// %). Only printed numbers are used.
// ---------------------------------------------------------------------------

/// Per-day reference values behind Indian %RDA columns (FSSAI Labelling and
/// Display Regulations 2020; protein and calcium as ICMR-NIN). A nutrient
/// missing here is simply not cross-checked.
const Map<Nutrient, double> rdaReference = {
  Nutrient.energyKcal: 2000,
  Nutrient.energyKj: 8368,
  Nutrient.fat: 67,
  Nutrient.saturatedFat: 22,
  Nutrient.addedSugars: 50,
  Nutrient.sodium: 2000,
  Nutrient.protein: 54,
  Nutrient.calcium: 1000,
};

final _numberIn = RegExp(r'\d+(?:[.,]\d+)?');

double _roundTol(String printed, double v) {
  if (v <= 0) return 1;
  final m = _numberIn.firstMatch(printed);
  final s = m?.group(0) ?? printed;
  final i = s.indexOf(RegExp('[.,]'));
  final dec = i < 0 ? 0 : s.length - i - 1;
  return 0.5 * math.pow(10, -dec) / v;
}

double? _numberOf(String? s) {
  if (s == null) return null;
  final m = _numberIn.firstMatch(s);
  return m == null ? null : double.tryParse(m.group(0)!.replaceAll(',', '.'));
}

class _RdaRow {
  _RdaRow(this.n, this.pct, this.pctText, this.value, this.raw);
  final Nutrient? n; // null = the serving size row
  final double pct;
  final String pctText;
  final double value;
  final String raw;

  double sFor(double v) =>
      n == null ? v / 100 : pct * rdaReference[n]! / (100 * v);
  double get s => sFor(value);
  double tolFor(double v) =>
      (n == null ? 0 : _roundTol(pctText, pct)) +
      _roundTol(raw, _numberOf(raw) ?? v) +
      0.005;
  double get tol => tolFor(value);
}

bool _rdaConsistent(List<(double, double)> st) {
  for (var i = 0; i < st.length; i++) {
    for (var j = i + 1; j < st.length; j++) {
      final a = st[i], b = st[j];
      final mean = (a.$1 + b.$1) / 2;
      if (mean <= 0) return false;
      if ((a.$1 - b.$1).abs() / mean > a.$2 + b.$2) return false;
    }
  }
  return true;
}

/// Result of [rdaConsistency].
class RdaResult {
  RdaResult(this.checks, this.serving, this.notes);
  final List<CheckResult> checks;
  final ServingInfo serving;
  final List<String> notes;
}

/// Cross-checks every value that has a %RDA printed beside it (and, when the
/// label says the % is per serve, the serving size). Flags the row(s) that
/// disagree (failsCheck) and offers the single look-alike-digit / decimal /
/// unit change that makes every row agree as [ReadField.suggestion].
RdaResult rdaConsistency(
  NutritionTable t,
  ServingInfo serving,
  Map<(NutrientColumn, Nutrient), String> pct, {
  bool perServe = false,
}) {
  final checks = <CheckResult>[];
  final notes = <String>[];
  var sv = serving;
  for (final col in NutrientColumn.values) {
    final m = t.column(col);
    final rows = <_RdaRow>[];
    final zeros = <(Nutrient, double, String)>[]; // value or % printed as 0
    for (final e in pct.entries) {
      if (e.key.$1 != col) continue;
      final n = e.key.$2;
      final f = m[n];
      final p = double.tryParse(e.value.replaceAll(',', '.'));
      if (f?.value == null || p == null) continue;
      if (!rdaReference.containsKey(n) || f!.rawText == null) continue;
      if (f.flags.contains(FieldFlag.derivedFromKj) ||
          f.flags.contains(FieldFlag.derivedFromSalt)) {
        continue;
      }
      if (p <= 0 || f.value! <= 0) {
        if (p > 0 || f.value! > 0) zeros.add((n, p, e.value));
        continue;
      }
      rows.add(_RdaRow(n, p, e.value, f.value!, f.rawText!));
    }
    if (rows.isEmpty) continue;
    final size = sv.size.value;
    if (perServe &&
        col == NutrientColumn.per100 &&
        size != null &&
        size > 0 &&
        (t.per100Unit == null ||
            sv.sizeUnit == null ||
            t.per100Unit == sv.sizeUnit)) {
      rows.add(_RdaRow(null, 0, '', size, sv.size.rawText ?? '$size'));
    }
    if (rows.length < 2) continue;
    final st = [for (final r in rows) (r.s, r.tol)];
    String desc() => rows
        .map(
          (r) => r.n == null
              ? 'serving ${_f(r.value)} -> ${(r.s).toStringAsFixed(3)}'
              : '${r.n!.key} ${_f(r.value)} @ ${r.pctText}% -> '
                    '${r.s.toStringAsFixed(3)}',
        )
        .join(', ');
    if (_rdaConsistent(st)) {
      checks.add(
        CheckResult('rda_consistency', col, true, desc(), [
          for (final r in rows) ?r.n,
        ]),
      );
      _rdaZeroRows(m, col, rows, zeros, checks, notes);
      continue;
    }
    // candidates: one change of one row that makes every row agree
    final colVals = _values(m);
    final before = _colChecks(m, colVals, col, true);
    final cands = <(_RdaRow, _Cand)>[];
    for (var i = 0; i < rows.length; i++) {
      final r = rows[i];
      final List<_Cand> cs;
      if (r.n == null) {
        cs = _servingCandidates(sv.size);
      } else {
        cs = _candidatesFor(r.n!, m[r.n!]!);
      }
      for (final c in cs) {
        if (c.value <= 0) continue;
        final st2 = [...st];
        st2[i] = (r.sFor(c.value), r.tolFor(c.value));
        if (!_rdaConsistent(st2)) continue;
        if (r.n != null &&
            _fixCount(
                  before,
                  _colChecks(m, {...colVals, r.n!: c.value}, col, true),
                ) <
                0) {
          continue;
        }
        c.fixes = 1;
        cands.add((r, c));
      }
    }
    cands.sort((a, b) => a.$2.compareTo(b.$2));
    final flagged = <_RdaRow>{};
    if (cands.isNotEmpty) {
      final best = cands.first;
      final tied = cands
          .skip(1)
          .any(
            (x) =>
                x.$2.sameRank(best.$2) &&
                (x.$1 != best.$1 || x.$2.value != best.$2.value),
          );
      if (!tied) {
        flagged.add(best.$1);
        final r = best.$1, c = best.$2;
        if (r.n == null) {
          sv = ServingInfo(
            size: _rebuild(
              sv.size,
              suggestion: c.value,
              candidates: _toCandidates([c], c),
              flags: {...sv.size.flags, FieldFlag.possibleMisread},
            ),
            sizeUnit: sv.sizeUnit,
            perPack: sv.perPack,
          );
        } else if (m[r.n!]!.suggestion == null) {
          final f = m[r.n!]!;
          final six9 = c.reason.contains('6') && c.reason.contains('9');
          m[r.n!] = _rebuild(
            f,
            suggestion: c.value,
            candidates: _toCandidates([c], c),
            flags: {
              ...f.flags,
              six9
                  ? FieldFlag.possibleDigitConfusion
                  : FieldFlag.possibleMisread,
            },
          );
        }
        notes.add(
          '${r.n?.key ?? 'serving size'} (${col.name}): read ${_f(r.value)}; '
          'it disagrees with the printed %RDA column; ${_f(c.value)} '
          '(${c.reason}) would make every row agree',
        );
      } else {
        for (final x in cands) {
          if (x.$2.sameRank(best.$2)) flagged.add(x.$1);
        }
        notes.add(
          '${col.name}: the %RDA column disagrees with '
          '${flagged.map((r) => r.n?.key ?? 'serving size').join(' or ')}; '
          'no single fix',
        );
      }
    } else {
      // the largest group of rows that agree; the others are off
      List<int>? bestSet;
      var unique = false;
      final k = rows.length;
      if (k <= 12) {
        for (var mask = 1; mask < (1 << k); mask++) {
          final idx = [
            for (var i = 0; i < k; i++)
              if (mask & (1 << i) != 0) i,
          ];
          if (idx.length < 2) continue;
          if (!_rdaConsistent([for (final i in idx) st[i]])) continue;
          if (bestSet == null || idx.length > bestSet.length) {
            bestSet = idx;
            unique = true;
          } else if (idx.length == bestSet.length) {
            unique = false;
          }
        }
      }
      if (bestSet != null && unique && bestSet.length * 2 > k) {
        for (var i = 0; i < k; i++) {
          if (!bestSet.contains(i)) flagged.add(rows[i]);
        }
      } else {
        flagged.addAll(rows);
      }
      notes.add(
        '${col.name}: ${flagged.map((r) => r.n?.key ?? 'serving size').join(', ')} '
        'disagree(s) with the printed %RDA column',
      );
    }
    checks.add(
      CheckResult('rda_consistency', col, false, desc(), [
        for (final r in flagged) ?r.n,
      ]),
    );
    for (final r in flagged) {
      if (r.n == null) {
        sv = ServingInfo(
          size: sv.size.withFlag(FieldFlag.failsCheck, maxConfidence: 0.3),
          sizeUnit: sv.sizeUnit,
          perPack: sv.perPack,
        );
      } else {
        m[r.n!] = m[r.n!]!.withFlag(FieldFlag.failsCheck, maxConfidence: 0.3);
      }
    }
  }
  return RdaResult(checks, sv, notes);
}

/// Rows where the value or its % was printed as 0 ("Total Fat 0.00 0.00%"):
/// with the serving known from the other rows, a value of 0.08 g cannot sit
/// beside 0.00 %, nor 0 g beside 6.73 %. Flagged; a look-alike change of the
/// value that makes them agree is offered.
void _rdaZeroRows(
  Map<Nutrient, ReadField<double>> m,
  NutrientColumn col,
  List<_RdaRow> rows,
  List<(Nutrient, double, String)> zeros,
  List<CheckResult> checks,
  List<String> notes,
) {
  if (zeros.isEmpty) return;
  // the serving factor, weighted by how precisely each row gives it
  var ws = 0.0, w = 0.0;
  for (final r in rows) {
    final wi = 1 / (r.tol * r.tol);
    ws += wi * r.s;
    w += wi;
  }
  final s = ws / w;
  for (final (n, p, pText) in zeros) {
    final f = m[n]!;
    final v = f.value!;
    final rda = rdaReference[n]!;
    double predicted(double val) => val * s * 100 / rda;
    final allowed = _roundTol(pText, 1) + 0.02 * p + 0.005;
    bool agrees(double val) => (predicted(val) - p).abs() <= allowed;
    if (agrees(v)) continue;
    final cs = [
      for (final c in _candidatesFor(n, f, units: false))
        if (agrees(c.value)) c,
    ]..sort((a, b) => a.compareTo(b));
    final best = cs.isEmpty ? null : cs.first;
    final unique =
        best != null &&
        !cs.skip(1).any((c) => c.sameRank(best) && c.value != best.value);
    m[n] = _rebuild(
      f,
      suggestion: unique && f.suggestion == null ? best.value : f.suggestion,
      candidates: unique ? _toCandidates([best], best) : f.candidates,
      flags: {
        ...f.flags,
        FieldFlag.failsCheck,
        if (unique) FieldFlag.possibleMisread,
      },
      confidence: math.min(f.confidence, 0.3),
    );
    checks.add(
      CheckResult(
        'rda_consistency',
        col,
        false,
        '${n.key} ${_f(v)} beside $pText %: with the serving of the other rows '
            'it would be ${predicted(v).toStringAsFixed(2)} %',
        [n],
      ),
    );
    notes.add(
      '${n.key} (${col.name}): read ${_f(v)} beside $pText % RDA; they cannot '
      'both be right${unique ? '; ${_f(best.value)} (${best.reason}) would agree' : ''}',
    );
  }
}

List<_Cand> _servingCandidates(ReadField<double> size) {
  final raw = _numberIn.firstMatch(size.rawText ?? '')?.group(0);
  final v = size.value;
  if (raw == null || v == null || size.readValue != null) return const [];
  final k = (_numberOf(raw) ?? 0) == 0 ? 1.0 : v / _numberOf(raw)!;
  final out = <_Cand>[];
  for (var i = 0; i < raw.length; i++) {
    final alts = confusableDigits[raw[i]];
    if (alts == null) continue;
    for (final (to, w) in alts) {
      final s = raw.substring(0, i) + to + raw.substring(i + 1);
      final nv = double.tryParse(s.replaceAll(',', '.'));
      if (nv == null) continue;
      final val = _round6(nv * k);
      if (val == v) continue;
      out.add(
        _Cand(
          Nutrient.energyKcal,
          val,
          'digit',
          '${raw[i]} and $to look alike',
          w,
          1,
        ),
      );
    }
  }
  return out;
}

/// A digit the OCR engine was unsure about (per-character confidence < 0.6,
/// when the engine gives it) marks the field lowOcrConfidence.
void _charConfidence(NutritionTable t) {
  for (final col in NutrientColumn.values) {
    final m = t.column(col);
    for (final k in m.keys.toList()) {
      final f = m[k]!;
      final cc = _rawCharConf(f);
      if (cc == null || cc.isEmpty) continue;
      if (cc.reduce(math.min) < 0.6 &&
          !f.flags.contains(FieldFlag.lowOcrConfidence)) {
        m[k] = f.withFlag(FieldFlag.lowOcrConfidence, maxConfidence: 0.5);
      }
    }
  }
}

/// True when every check that failed in [before] and involves [n] now passes,
/// and no check that passed before fails now.
bool _fixes(List<CheckResult> before, List<CheckResult> after, Nutrient n) {
  final a = {for (final c in after) c.id: c.passed};
  var fixedAny = false;
  for (final c in before) {
    final now = a[c.id];
    if (c.passed == false && c.involved.contains(n)) {
      if (now != true) return false;
      fixedAny = true;
    }
    if (c.passed == true && now == false) return false;
  }
  for (final c in after) {
    if (c.passed == false && !before.any((b) => b.id == c.id)) return false;
  }
  return fixedAny;
}
