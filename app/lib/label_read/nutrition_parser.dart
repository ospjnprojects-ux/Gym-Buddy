import 'dart:math' as math;

import 'lines.dart';
import 'model.dart';
import 'ocr_box.dart';

// Port of parse_nutrition / parse_nutrition_text in
// tools/label_bench/parse_label.py, extended with: per-100 / per-serving
// columns, units (g/mg/mcg, kcal/kJ), decimal commas, "<" bounds and "nil".

/// Nutrient keyword patterns (lower case, tolerant to typical OCR slips).
/// Order matters: on equal start and length the earlier entry wins.
final List<(Nutrient, RegExp)> _fields = [
  for (final (n, rx) in <(Nutrient, String)>[
    (Nutrient.addedSugars, r'add[a-z]{0,2}\s*sug[a-z]{0,3}'),
    (Nutrient.totalSugars, r'(?:t[a-z]{1,3}\s*)?sug[ae]?r?s?'),
    (
      Nutrient.saturatedFat,
      r's[a-z]{0,2}t?ur[a-z]{0,4}\s*(?:f?at)?|sat[a-z]{0,6}\s*f?at|saturates',
    ),
    (Nutrient.transFat, r'tr[ae]ns\s*f?at'),
    (Nutrient.fat, r'(?:t[a-z]{1,3}l\s*)?fat'),
    (Nutrient.cholesterol, r'ch[a-z]{0,3}st[a-z]{0,4}'),
    (Nutrient.sodium, r's[oa]d[a-z]{0,2}um'),
    (Nutrient.salt, r'salt(?![a-z])'),
    (Nutrient.carbohydrate, r'carb[a-z]{0,10}'),
    (Nutrient.protein, r'pr[a-z]?t[eo][a-z]?in'),
    (Nutrient.fibre, r'(?:dietary\s*)?fib(?:re|er)'),
    (Nutrient.calcium, r'c?a[a-z]?l?c?ium'),
    (Nutrient.energyKcal, r'en[a-z]?rgy|calories(?!\s*from)'),
  ])
    (n, RegExp('(?<![a-z])(?:$rx)')),
];

/// RDA / footnote lines: "2,000 kcal a day", "contribution", "recommended".
final _footnote = RegExp(
  r'2[,.]?000\s*k?cal|contribution|recommended|daily value',
);
final _num = RegExp(r'(\d{1,4}(?:[.,]\d{1,3})?|(?<![a-z])nil(?![a-z]))\s*(%?)');
final _onlyNum = RegExp(
  r'^\s*(\d{1,4}(?:[.,]\d{1,3})?)\s*(?:g|mg|kcal|kj)?\s*$',
  caseSensitive: false,
);

/// A box that is one table cell: a single value, optional unit or %.
final _cell = RegExp(
  r'^\s*<?\s*(?:\d{1,4}(?:[.,]\d{1,3})?|nil)\s*(?:g|gm|mg|mcg|ug|kcal|kj|%)?\s*$',
);
final _unitSuffix = RegExp(
  r'^\s*(?:(mcg|ug|mg|kcal|kcai|kal|cal|kj|ml|gm)(?![a-z])|(g)|(l)(?![a-z]))',
);

/// A number that is an additive code ("INS 330", "E330"), never a value.
final _additivePrefix = RegExp(r'(?:(?<![a-z])ins\s?-?|(?<![a-z])e\s?-?)$');

/// A number that is the basis of the column ("per 100 ml"), never a value.
final _basisPrefix = RegExp(r'(?:(?<![a-z])per|/)\s*$');

/// Between a nutrient word and its number: ", palm oil, " = a list, not a
/// table row ("sugar, palm oil, INS 330").
final _listGap = RegExp(r',\s*[a-z]{3,}');
final _unitBracket = RegExp(r'\(\s*(mcg|ug|mg|gm|g|kcal|kj)\s*\)');
final _unitBareEnergy = RegExp(r'(?<![a-z])(kj|kcal|kcai|kal)(?![a-z])');
final _unitBareMass = RegExp(r'(?<![a-z])(mg|mcg|ug)(?![a-z])');

final _per100 = RegExp(
  r'(?:per|/)\s*100\s*(g|gm|grams?|ml|m1|mi|l(?![a-z]))?(?![0-9])',
);
final _perServing = RegExp(
  r'per\s*(?:serv(?:e|ing|ings)?|portion|piece|bar|cup|biscuit|sachet|slice)(?![a-z])'
  r'|per\s*(\d{1,3}(?:[.,]\d)?)\s*(?:g|gm|ml)(?![a-z])',
);
final _rdaCol = RegExp(
  r'%\s*\)?\s*\*?\s*(?:rda|gda|dv|ri|ada|daily)|\(\s*%\s*\)|(?:rda|gda)\s*\(?\s*%',
);
final _rdaContext = RegExp(r'%|(?<![a-z])(?:rda|gda|dv|ri|ada)(?![a-z])');
final _headerSkip = RegExp(
  r'contribution|percentage|recommended|calculated|daily diet',
);

class _Hit {
  _Hit(this.start, this.end, this.n, this.order);
  final int start, end, order;
  final Nutrient n;
}

List<_Hit> _lineHits(String low) {
  final hits = <_Hit>[];
  for (var i = 0; i < _fields.length; i++) {
    for (final m in _fields[i].$2.allMatches(low)) {
      if (m.end > m.start) hits.add(_Hit(m.start, m.end, _fields[i].$1, i));
    }
  }
  hits.sort((a, b) {
    var c = a.start.compareTo(b.start);
    if (c != 0) return c;
    c = (b.end - b.start).compareTo(a.end - a.start);
    if (c != 0) return c;
    return a.order.compareTo(b.order);
  });
  final clean = <_Hit>[];
  for (final h in hits) {
    if (clean.isNotEmpty && h.start < clean.last.end) continue;
    clean.add(h);
  }
  return clean;
}

class _Header {
  _Header(this.u, this.line, this.offset, this.box, [this.unit]);
  final double u;
  final int line, offset;
  final BoxGeom box;
  final String? unit;
  bool before(_Header o) =>
      line < o.line || (line == o.line && offset < o.offset);
}

class _Layout {
  _Header? per100, perServing;
  final List<double> rdaU = [];
  double h = 20;
  bool per100UnitRepaired = false;

  bool get twoCol => per100 != null && perServing != null;
  bool get basisAssumed => per100 == null && perServing == null;
  NutrientColumn get defaultColumn => per100 == null && perServing != null
      ? NutrientColumn.perServing
      : NutrientColumn.per100;

  /// Positions can tell the columns apart only when the two headers are
  /// separate boxes clearly apart (one long box = interpolated positions).
  bool get geometryUsable =>
      twoCol &&
      per100!.box != perServing!.box &&
      (per100!.u - perServing!.u).abs() > 1.0 * h;

  /// Columns in reading order.
  List<NutrientColumn> get order => !twoCol
      ? [defaultColumn]
      : (per100!.before(perServing!)
            ? [NutrientColumn.per100, NutrientColumn.perServing]
            : [NutrientColumn.perServing, NutrientColumn.per100]);

  /// Column for a value at reading position [u]; null = %RDA column or too
  /// far from any column header.
  NutrientColumn? columnAt(double u) {
    if (!geometryUsable) return null;
    final gap = (per100!.u - perServing!.u).abs();
    final cands = <(NutrientColumn?, double)>[
      (NutrientColumn.per100, (u - per100!.u).abs()),
      (NutrientColumn.perServing, (u - perServing!.u).abs()),
      for (final r in rdaU) (null, (u - r).abs()),
    ]..sort((a, b) => a.$2.compareTo(b.$2));
    final best = cands.first;
    if (best.$2 > math.max(0.75 * gap, 3 * h)) return null;
    return best.$1;
  }
}

_Layout _findLayout(List<TextLine> lines, double angle, bool strict) {
  final lay = _Layout();
  final hs = <double>[for (final l in lines) ...l.boxes.map((b) => b.h)]
    ..sort();
  if (hs.isNotEmpty) lay.h = hs[hs.length ~/ 2];
  for (var li = 0; li < lines.length; li++) {
    final line = lines[li];
    final low = normLower(line.text);
    if (_headerSkip.hasMatch(low)) continue;
    double uOf(int a, int b) => alongReading(line.pointAt((a + b) ~/ 2), angle);
    if (lay.per100 == null) {
      final m = _per100.firstMatch(low);
      if (m != null) {
        var unit = m.group(1);
        if (unit == 'l') {
          // "per 100 l" is never a basis: 'ml' read as 'l' (D2-C 1)
          if (strict) {
            lay.per100UnitRepaired = true;
          } else {
            unit = null;
          }
        }
        if (unit != null) unit = unit.startsWith('g') ? 'g' : 'ml';
        lay.per100 = _Header(
          uOf(m.start, m.end),
          li,
          m.start,
          line.boxAt(m.start),
          unit,
        );
      }
    }
    if (lay.perServing == null) {
      for (final m in _perServing.allMatches(low)) {
        final g1 = m.group(1);
        if (g1 != null && _toDouble(g1) == 100) continue;
        final pre = low.substring(math.max(0, m.start - 14), m.start);
        if (_rdaContext.hasMatch(pre)) continue; // "% RDA per serve"
        lay.perServing = _Header(
          uOf(m.start, m.end),
          li,
          m.start,
          line.boxAt(m.start),
        );
        break;
      }
    }
    for (final m in _rdaCol.allMatches(low)) {
      lay.rdaU.add(uOf(m.start, m.end));
    }
  }
  return lay;
}

double _toDouble(String s) => double.tryParse(s.replaceAll(',', '.')) ?? 0;

/// Parses a printed number. A comma followed by exactly 3 digits after a
/// non-zero integer part is a thousands separator for energy and mg values
/// ("1,046 kJ", "1,200 mg"); otherwise a comma is a decimal comma.
double _parseNumber(String raw, Nutrient n) {
  if (raw == 'nil') return 0;
  final i = raw.indexOf(',');
  if (i >= 0) {
    final intPart = raw.substring(0, i);
    final frac = raw.substring(i + 1);
    final bigUnit =
        n == Nutrient.energyKcal ||
        n == Nutrient.energyKj ||
        n.canonicalUnit == 'mg';
    if (frac.length == 3 && intPart != '0' && bigUnit) {
      return double.parse(intPart + frac);
    }
    return double.parse('$intPart.$frac');
  }
  return double.parse(raw);
}

double _clean(double v) => double.parse(v.toStringAsFixed(6));

/// Converts [v] printed in [unit] to the nutrient's canonical unit.
/// Returns null when the unit cannot apply to the nutrient.
double? _toCanonical(double v, String? unit, Nutrient n) {
  if (unit == null) return v;
  final cu = n.canonicalUnit;
  if (cu == 'kcal' || cu == 'kJ') return v;
  const factor = {'g': 1.0, 'mg': 1e-3, 'mcg': 1e-6};
  final from = factor[unit];
  final to = factor[cu];
  if (from == null || to == null) return null;
  return _clean(v * from / to);
}

String? _massUnit(String u) => switch (u) {
  'g' || 'gm' => 'g',
  'mg' => 'mg',
  'mcg' || 'ug' => 'mcg',
  _ => null,
};

bool _isKj(String u) => u == 'kj';
bool _isKcal(String u) =>
    u == 'kcal' || u == 'kcai' || u == 'kal' || u == 'cal';

class _Token {
  _Token(this.start, this.end, this.raw, this.lessThan);
  final int start, end;
  final String raw;
  final bool lessThan;
  String? unit; // normalised: g, mg, mcg, kj, kcal
  String? printed; // as printed (normalised spelling): g, mg, ..., ml, l
  String? pct; // the %RDA printed right after this value ("6.73")
  bool explicitUnit = false;
}

String? _printedUnit(String u) => switch (u) {
  'g' || 'gm' => 'g',
  'mg' => 'mg',
  'mcg' || 'ug' => 'mcg',
  'kj' => 'kj',
  'kcal' || 'kcai' || 'kal' || 'cal' => 'kcal',
  'ml' => 'ml',
  'l' => 'l',
  _ => null,
};

/// One value found on the label (internal, becomes a [ReadField]).
class Found {
  Found({
    required this.n,
    required this.col,
    required this.value,
    required this.raw,
    required this.sources,
    required this.confidence,
    required this.flags,
    this.printedUnit,
  });
  final Nutrient n;
  final NutrientColumn col;
  final double value;
  final String raw;
  final List<BoxGeom> sources;
  final double confidence;
  final Set<FieldFlag> flags;
  final String? printedUnit;

  ReadField<double> toField() => ReadField<double>(
    value: value,
    confidence: confidence,
    flags: flags,
    sources: _dedupe(sources),
    rawText: raw,
    printedUnit: printedUnit,
  );
}

List<OcrBox> _dedupe(List<BoxGeom> bs) {
  final seen = <int>{};
  return [
    for (final b in bs)
      if (seen.add(b.box.id)) b.box,
  ];
}

/// Result of [parseNutritionLines].
class NutritionParse {
  NutritionParse(
    this.table,
    this.found, {
    this.per100UnitRepaired = false,
    this.rdaPercent = const {},
    this.rdaPerServe = false,
  });
  final NutritionTable table;
  final List<Found> found;

  /// "per 100 l" was read and taken as "per 100 ml".
  final bool per100UnitRepaired;

  /// The %RDA printed right after a value, as printed ("6.73").
  final Map<(NutrientColumn, Nutrient), String> rdaPercent;

  /// The label says the %RDA is per serve ("% RDA per serve").
  final bool rdaPerServe;
}

final _rdaPerServe = RegExp(
  r'(?:rda|gda|dv|ri)\s*\)?\s*\*?\s*(?:perr?|/)\s*serv|%\s*\)?\s*(?:perr?|/)\s*serv',
);

/// Reads the nutrition table / paragraph from rebuilt [lines].
///
/// [excludeBoxIds]: boxes of the ingredient list; a nutrient word or a
/// number in them is never a nutrient value (D2-C 7, "sugar, ... INS 330").
/// [strict] = the D2-C safeguards (additive codes, "per 100 ml" basis and
/// list-like gaps never become values; 'l'/'ml' units recorded). False =
/// the F1.1 behaviour, kept for measuring.
NutritionParse parseNutritionLines(
  List<TextLine> lines,
  double angle, {
  Set<int> excludeBoxIds = const {},
  bool strict = true,
}) {
  final lay = _findLayout(lines, angle, strict);
  final out = <(NutrientColumn, Nutrient), Found>{};
  final pct = <(NutrientColumn, Nutrient), String>{};
  final srcLines = <int>{};

  void put(Found f, int li) {
    final k = (f.col, f.n);
    if (out.containsKey(k)) return; // first occurrence wins (prototype)
    out[k] = f;
    srcLines.add(li);
  }

  for (var li = 0; li < lines.length; li++) {
    final line = lines[li];
    final low = normLower(line.text);
    if (_footnote.hasMatch(low)) continue;
    final hits = _lineHits(low);
    for (var k = 0; k < hits.length; k++) {
      final hit = hits[k];
      final stop = k + 1 < hits.length ? hits[k + 1].start : low.length;
      final isEnergy = hit.n == Nutrient.energyKcal;
      if (excludeBoxIds.contains(line.boxAt(hit.start).box.id)) continue;
      final tokens = _scanTokens(
        low,
        hit.end,
        stop,
        lay.twoCol,
        isEnergy,
        strict: strict,
      );
      if (excludeBoxIds.isNotEmpty) {
        tokens.removeWhere(
          (t) => excludeBoxIds.contains(line.boxAt(t.start).box.id),
        );
      }
      if (tokens.isEmpty) continue;
      // Units. Two styles: unit before the numbers ("Energy (kJ) 1046 523",
      // "Fat (g) 3.5") or after each number ("1046 kJ / 250 kcal",
      // "Sodium50mg"). The first token decides the style of the row.
      var prevEnd = hit.start;
      var prefixStyle = false;
      String? inherited;
      for (var ti = 0; ti < tokens.length; ti++) {
        final t = tokens[ti];
        final pre = low.substring(prevEnd, t.start);
        final post = low.substring(t.end);
        String? unit;
        var consumed = 0;
        final sm = _unitSuffix.firstMatch(post);
        var suffix = sm == null
            ? null
            : (sm.group(1) ?? sm.group(2) ?? sm.group(3));
        if (!strict && suffix == 'l') suffix = null;
        final preUnit = _unitIn(pre, isEnergy);
        if (ti == 0) prefixStyle = preUnit != null;
        if (prefixStyle) {
          unit = preUnit ?? inherited;
          inherited = unit;
          t.explicitUnit = ti > 0 && preUnit != null;
        } else {
          unit = suffix ?? preUnit;
          if (suffix != null) consumed = sm!.end;
          t.explicitUnit = suffix != null || (ti > 0 && preUnit != null);
        }
        if (unit != null) {
          t.printed = _printedUnit(unit);
          if (isEnergy) {
            t.unit = _isKj(unit) ? 'kj' : (_isKcal(unit) ? 'kcal' : null);
          } else {
            t.unit = _massUnit(unit);
          }
        }
        prevEnd = t.end + consumed;
      }
      // group tokens by nutrient (energy splits into kcal and kJ)
      final groups = <Nutrient, List<_Token>>{};
      for (var i = 0; i < tokens.length; i++) {
        final t = tokens[i];
        var n = hit.n;
        if (isEnergy) {
          n = t.unit == 'kj' ? Nutrient.energyKj : Nutrient.energyKcal;
        }
        if (!lay.twoCol && i > 0) {
          // single column: a second value is only taken for energy, with an
          // explicit unit different from the first ("1046 kJ / 250 kcal")
          if (!isEnergy || !t.explicitUnit || groups.containsKey(n)) continue;
        }
        (groups[n] ??= []).add(t);
      }
      final labelBoxes = line.boxesIn(hit.start, hit.end);
      for (final e in groups.entries) {
        final assigned = _assignColumns(e.value, lay, line, angle, hit.start);
        for (final (t, col) in assigned) {
          final f = _makeFound(
            e.key,
            col,
            t,
            [...labelBoxes, ...line.boxesIn(t.start, t.end)],
            lay,
            geometric: false,
            strict: strict,
          );
          if (f != null) {
            put(f, li);
            if (t.pct != null && identical(out[(col, e.key)], f)) {
              pct[(col, e.key)] = t.pct!;
            }
          }
        }
      }
    }
  }

  _geometricFallback(
    lines,
    angle,
    lay,
    out,
    srcLines,
    put,
    excludeBoxIds,
    strict,
  );

  final table = NutritionTable(
    per100Unit: lay.per100?.unit,
    columnsFound: {
      if (lay.per100 != null) NutrientColumn.per100,
      if (lay.perServing != null) NutrientColumn.perServing,
    },
  );
  for (final f in out.values) {
    table.column(f.col)[f.n] = f.toField();
  }
  return NutritionParse(
    table,
    out.values.toList(),
    per100UnitRepaired: lay.per100UnitRepaired,
    rdaPercent: pct,
    rdaPerServe: lines.any((l) => _rdaPerServe.hasMatch(normLower(l.text))),
  );
}

String? _unitIn(String pre, bool energy) {
  final b = _unitBracket.firstMatch(pre);
  if (b != null) {
    final u = b.group(1)!;
    if (energy == (_isKj(u) || _isKcal(u))) return u;
  }
  final m = (energy ? _unitBareEnergy : _unitBareMass).firstMatch(pre);
  return m?.group(1);
}

List<_Token> _scanTokens(
  String low,
  int segStart,
  int stop,
  bool twoCol,
  bool isEnergy, {
  bool strict = true,
}) {
  final seg = low.substring(segStart, stop);
  final maxTokens = twoCol ? 4 : (isEnergy ? 3 : 1);
  final tokens = <_Token>[];
  var full = false;
  for (final m in _num.allMatches(seg)) {
    if (tokens.isEmpty) {
      if (m.start > 22) break; // value must sit close to its label
    } else if (m.start - (tokens.last.end - segStart) > 40) {
      break;
    }
    if (m.group(2) == '%') {
      // %RDA column: not a value, but kept beside the value before it as a
      // second printed reading of it (D2-C %RDA cross-check)
      final g = m.group(1)!;
      if (tokens.isNotEmpty &&
          tokens.last.pct == null &&
          g != 'nil' &&
          m.start - (tokens.last.end - segStart) <= 25) {
        tokens.last.pct = g;
      }
      if (full) break;
      continue;
    }
    if (full) break;
    final before = seg.substring(0, m.start);
    // an additive code ("INS 330") or a word list between the nutrient word
    // and the number ("sugar, palm oil, 330"): the rest is not this row
    if (strict && _additivePrefix.hasMatch(before)) break;
    if (strict && tokens.isEmpty && _listGap.hasMatch(before)) break;
    if ('('.allMatches(before).length > ')'.allMatches(before).length) {
      continue; // inside an RDA bracket "(1.3%)"
    }
    final g1 = m.group(1)!;
    // the "per 100 ml" basis is not a value
    if (strict && g1 == '100' && _basisPrefix.hasMatch(before)) continue;
    final s = segStart + m.start;
    var p = m.start - 1;
    while (p >= 0 && seg[p] == ' ') {
      p--;
    }
    final lessThan = p >= 0 && seg[p] == '<';
    tokens.add(_Token(s, s + g1.length, g1, lessThan));
    if (tokens.length >= maxTokens) {
      if (!strict) break;
      full = true; // look one step further for its %RDA
    }
  }
  return tokens;
}

List<(_Token, NutrientColumn)> _assignColumns(
  List<_Token> toks,
  _Layout lay,
  TextLine line,
  double angle,
  int hitStart,
) {
  if (!lay.twoCol) return [(toks.first, lay.defaultColumn)];
  // Geometry only for values that are their own box (table cells); text
  // boxes with several numbers (a lot number, a whole row) fall back to the
  // header order.
  final label = line.boxAt(hitStart);
  final cellToks = [
    for (final t in toks)
      if (line.boxAt(t.start) != label &&
          _cell.hasMatch(normLower(line.boxAt(t.start).text)))
        t,
  ];
  if (lay.geometryUsable && cellToks.isNotEmpty) {
    final best = <NutrientColumn, (_Token, double)>{};
    for (final t in cellToks) {
      final u = alongReading(line.pointAt((t.start + t.end) ~/ 2), angle);
      final col = lay.columnAt(u);
      if (col == null) continue;
      final ref = col == NutrientColumn.per100
          ? lay.per100!.u
          : lay.perServing!.u;
      final d = (u - ref).abs();
      final cur = best[col];
      if (cur == null || d < cur.$2) best[col] = (t, d);
    }
    return [for (final e in best.entries) (e.value.$1, e.key)];
  }
  final order = lay.order;
  return [
    for (var i = 0; i < toks.length && i < order.length; i++)
      (toks[i], order[i]),
  ];
}

Found? _makeFound(
  Nutrient n,
  NutrientColumn col,
  _Token t,
  List<BoxGeom> boxes,
  _Layout lay, {
  required bool geometric,
  bool strict = true,
}) {
  final printed = _parseNumber(t.raw, n);
  final flags = <FieldFlag>{};
  final canon = _toCanonical(printed, t.unit, n);
  if (canon == null) return null; // unit cannot apply
  final energyUnit = t.unit == 'kcal' || t.unit == 'kj';
  if (t.unit != null && !energyUnit && t.unit != n.canonicalUnit) {
    flags.add(FieldFlag.unitConverted);
  }
  // D2-C unit sanity: per-100 nutrient units are only g, mg, mcg, kcal, kJ.
  // 'l' / 'ml' beside a nutrient (or a mass unit beside energy) cannot be
  // right: the number is kept as read, the field is flagged.
  if (strict && t.printed != null) {
    final isEnergyN = n == Nutrient.energyKcal || n == Nutrient.energyKj;
    final volume = t.printed == 'ml' || t.printed == 'l';
    final mass = t.printed == 'g' || t.printed == 'mg' || t.printed == 'mcg';
    if (volume || (isEnergyN && mass)) flags.add(FieldFlag.unitDoubt);
  }
  if (t.lessThan) flags.add(FieldFlag.upperBound);
  if (geometric) flags.add(FieldFlag.geometricMatch);
  if (lay.basisAssumed) flags.add(FieldFlag.basisAssumed);
  var conf = 1.0;
  for (final b in boxes) {
    conf = math.min(conf, b.box.effectiveConfidence);
  }
  if (conf < 0.8) flags.add(FieldFlag.lowOcrConfidence);
  if (geometric) conf *= 0.85;
  return Found(
    n: n,
    col: col,
    value: canon,
    raw: t.raw,
    sources: boxes,
    confidence: _clean(conf),
    flags: flags,
    printedUnit: t.printed,
  );
}

/// Geometric fallback for table rows bent by bottle curvature: a label line
/// with no value gets the closest orphan number box in the value column
/// (vertical distance up to 2 line heights). Port of the prototype.
void _geometricFallback(
  List<TextLine> lines,
  double angle,
  _Layout lay,
  Map<(NutrientColumn, Nutrient), Found> out,
  Set<int> srcLines,
  void Function(Found, int) put,
  Set<int> excludeBoxIds,
  bool strict,
) {
  final used = <BoxGeom>{
    for (final ln in lines)
      for (final b in ln.boxes)
        if (excludeBoxIds.contains(b.box.id)) b,
  };
  final valueX = <double>[];
  for (final li in srcLines.toList()..sort()) {
    final bs = lines[li].boxes;
    for (var i = 0; i < bs.length; i++) {
      if (_onlyNum.hasMatch(normLower(bs[i].text))) {
        used.add(bs[i]);
        if (i > 0) valueX.add(bs[i].lx);
      }
    }
  }
  if (valueX.isEmpty) return;
  valueX.sort();
  final vx = valueX[valueX.length ~/ 2];
  final orphans = <BoxGeom>[
    for (final ln in lines)
      for (final b in ln.boxes)
        if (!used.contains(b) &&
            _onlyNum.hasMatch(normLower(b.text)) &&
            (b.lx - vx).abs() < 2.5 * b.h)
          b,
  ];
  for (var li = 0; li < lines.length; li++) {
    final ln = lines[li];
    final low = normLower(ln.text);
    if (RegExp(r'\d').hasMatch(low) || low.length > 30) continue;
    final hits = _lineHits(low);
    if (hits.length != 1) continue;
    final lab = ln.boxes.last;
    if (excludeBoxIds.contains(lab.box.id)) continue;
    final cands = [
      for (final b in orphans)
        if (!used.contains(b) &&
            b.lx > lab.rx - lab.h &&
            (b.cy - lab.cy).abs() < 2.0 * lab.h)
          b,
    ];
    if (cands.isEmpty) continue;
    cands.sort(
      (a, b) => (a.cy - lab.cy).abs().compareTo((b.cy - lab.cy).abs()),
    );
    final b = cands.first;
    var n = hits.first.n;
    final unitPre = _unitIn(low, n == Nutrient.energyKcal);
    final numText = normLower(b.text);
    final m = _onlyNum.firstMatch(numText)!;
    final sfx = numText
        .substring(m.group(1)!.length + numText.indexOf(m.group(1)!))
        .trim();
    String? unit = unitPre ?? (sfx.isEmpty ? null : sfx);
    if (n == Nutrient.energyKcal && unit != null && _isKj(unit)) {
      n = Nutrient.energyKj;
    }
    var col = lay.defaultColumn;
    if (lay.geometryUsable) {
      final u = alongReading(math.Point(b.cx, b.cy), angle);
      final c = lay.columnAt(u);
      if (c == null) continue;
      col = c;
    }
    if (out.containsKey((col, n))) continue;
    final t = _Token(0, 0, m.group(1)!, false);
    if (unit != null) {
      t.printed = _printedUnit(unit);
      t.unit = n == Nutrient.energyKcal || n == Nutrient.energyKj
          ? (_isKj(unit) ? 'kj' : 'kcal')
          : _massUnit(unit);
    }
    final f = _makeFound(
      n,
      col,
      t,
      [...ln.boxes, b],
      lay,
      geometric: true,
      strict: strict,
    );
    if (f == null) continue;
    used.add(b);
    put(f, li);
  }
}
