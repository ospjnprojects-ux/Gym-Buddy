import 'dart:math' as math;

import 'lines.dart';
import 'model.dart';
import 'ocr_box.dart';

// Port of parse_ingredients / split_top / additives_of / allergens_of in
// tools/label_bench/parse_label.py, plus cheap OCR clean-ups.

final _ingredHead = RegExp(r'ingred[il1]ents?\s*[:;.]?', caseSensitive: false);
final _ingredStrip = RegExp(
  r'^.*?ingred[il1]ents?\s*[:;.]?',
  caseSensitive: false,
);
final _stopIng = RegExp(
  r'malt based|allergen|made from|nutrition|best before|store in|for suggestions|'
  r'marketed|serve chilled|contains no alcohol|net quantity|fssai|may contain|'
  r'manufactured by|packed by|storage|directions|use by|'
  r'(?:^|\.\s*)contains(?!\s*no)',
  caseSensitive: false,
);

class IngredientsParse {
  IngredientsParse(this.text, this.items);
  final ReadField<String> text;
  final List<Ingredient> items;
}

/// Splits on commas outside brackets; " & " also separates two ingredients.
List<String> splitTopLevel(String s) {
  s = s.replaceAll(RegExp(r'\s&\s'), ',');
  final parts = <String>[];
  var depth = 0;
  final cur = StringBuffer();
  for (var i = 0; i < s.length; i++) {
    final ch = s[i];
    if (ch == '(' || ch == '[') {
      depth++;
    } else if (ch == ')' || ch == ']') {
      depth = math.max(0, depth - 1);
    }
    if (ch == ',' && depth == 0) {
      parts.add(cur.toString());
      cur.clear();
    } else {
      cur.write(ch);
    }
  }
  parts.add(cur.toString());
  return [
    for (final p in parts)
      if (_stripPunct(p).isNotEmpty) _stripPunct(p),
  ];
}

String _stripPunct(String p) {
  const chars = ' .;:-';
  var a = 0, b = p.length;
  while (a < b && chars.contains(p[a])) {
    a++;
  }
  while (b > a && chars.contains(p[b - 1])) {
    b--;
  }
  return p.substring(a, b);
}

/// Cheap, generic OCR clean-ups of ingredient text: a zero between letters
/// is the letter O ("FO0D"), and the INS sub-number in brackets is a roman
/// numeral ("INS 999(1)" -> "INS 999(i)").
String cleanIngredientText(String s) {
  s = s.replaceAllMapped(RegExp(r'(?<=[A-Za-z])0+(?=[A-Za-z])'), (m) {
    final prev = s[m.start - 1];
    final o = prev.toLowerCase() == prev ? 'o' : 'O';
    return o * m.group(0)!.length;
  });
  s = s.replaceAllMapped(
    RegExp(
      r'((?:INS|E)\s?\d{3,4}[a-zA-Z]?)\s?\(([ivxIVX1l]{1,4})\)',
      caseSensitive: false,
    ),
    (m) {
      final roman = m.group(2)!.toLowerCase().replaceAll(RegExp('[1l]'), 'i');
      return '${m.group(1)}($roman)';
    },
  );
  return s;
}

final _additive = RegExp(
  r'(?<![A-Za-z0-9])(INS|E)\s?(\d{3,4})([a-z])?(?:\s?\(([ivx]+)\))?',
  caseSensitive: false,
);

/// INS / E numbers in [s], normalised ('INS 150d', 'INS 999(i)', 'E330'),
/// unique, in order of appearance.
List<String> additivesIn(String? s) {
  if (s == null || s.isEmpty) return const [];
  final out = <String>[];
  for (final m in _additive.allMatches(s)) {
    final pre = m.group(1)!.toUpperCase();
    final suf = (m.group(3) ?? '').toLowerCase();
    final roman = m.group(4) == null ? '' : '(${m.group(4)!.toLowerCase()})';
    final code = pre == 'INS'
        ? 'INS ${m.group(2)}$suf$roman'
        : 'E${m.group(2)}$suf$roman';
    if (!out.contains(code)) out.add(code);
  }
  return out;
}

/// Finds the ingredient list (port of `parse_ingredients`).
IngredientsParse parseIngredients(List<TextLine> lines) {
  int? i0;
  for (var i = 0; i < lines.length; i++) {
    if (_ingredHead.hasMatch(normKeepCase(lines[i].text))) {
      i0 = i;
      break;
    }
  }
  if (i0 == null) return IngredientsParse(const ReadField.empty(), const []);
  final first = lines[i0].boxes;
  final kb = first.firstWhere(
    (b) =>
        RegExp('ingred', caseSensitive: false).hasMatch(normKeepCase(b.text)),
    orElse: () => first.first,
  );
  final leftX = kb.lx, h = kb.h;
  final block = <List<BoxGeom>>[first.sublist(first.indexOf(kb))];
  for (var j = i0 + 1; j < lines.length && j < i0 + 16; j++) {
    final b0 = lines[j].boxes.first;
    if (b0.ly < kb.ly || (b0.lx - leftX).abs() > 4 * h) continue;
    if (_stopIng.hasMatch(normKeepCase(b0.text))) break;
    block.add(lines[j].boxes);
  }
  // column boundary: >= 2 lines with a NON-first box starting at about the
  // same x, well right of the list's left edge
  final starts = <(double, int)>[
    for (var li = 0; li < block.length; li++)
      for (final b in block[li].skip(1)) (b.lx, li),
  ]..sort((a, b) => a.$1.compareTo(b.$1));
  double? boundary;
  for (final s in starts) {
    final same = {
      for (final o in starts)
        if ((o.$1 - s.$1).abs() < 1.0 * h) o.$2,
    };
    if (same.length >= 2 && s.$1 > leftX + 6 * h) {
      boundary = boundary == null ? s.$1 : math.min(boundary, s.$1);
    }
  }
  final chunks = <String>[];
  final kept = <BoxGeom>[];
  for (final bl in block) {
    final keep = [
      for (final b in bl)
        if (boundary == null || b.lx < boundary - 0.5 * h) b,
    ];
    kept.addAll(keep);
    chunks.add(normKeepCase(keep.map((b) => b.text).join(' ')));
  }
  chunks[0] = chunks[0].replaceFirst(_ingredStrip, '');
  var raw = chunks.join(' ');
  final stop = _stopIng.firstMatch(raw);
  if (stop != null) raw = raw.substring(0, stop.start);
  raw = raw.replaceAll(RegExp(r'\s+'), ' ').trim();
  raw = cleanIngredientText(raw);
  if (raw.isEmpty) return IngredientsParse(const ReadField.empty(), const []);
  var conf = 1.0;
  for (final b in kept) {
    conf = math.min(conf, b.box.effectiveConfidence);
  }
  final seen = <int>{};
  final field = ReadField<String>(
    value: raw,
    confidence: conf,
    flags: conf < 0.8 ? {FieldFlag.lowOcrConfidence} : const {},
    sources: <OcrBox>[
      for (final b in kept)
        if (seen.add(b.box.id)) b.box,
    ],
    rawText: raw,
  );
  return IngredientsParse(field, [
    for (final p in splitTopLevel(raw))
      Ingredient(p, additives: additivesIn(p)),
  ]);
}

const allergenVocab = [
  'wheat',
  'barley',
  'rye',
  'oats',
  'gluten',
  'milk',
  'egg',
  'fish',
  'crustacean',
  'shellfish',
  'peanut',
  'nut',
  'soy',
  'soya',
  'sesame',
  'mustard',
  'celery',
  'sulphite',
  'lupin',
  'mollusc',
  'almond',
  'cashew',
  'walnut',
  'pistachio',
  'hazelnut',
];

int _editDistance(String a, String b) {
  var prev = List<int>.generate(b.length + 1, (i) => i);
  for (var i = 1; i <= a.length; i++) {
    final cur = List<int>.filled(b.length + 1, 0);
    cur[0] = i;
    for (var j = 1; j <= b.length; j++) {
      cur[j] = [
        prev[j] + 1,
        cur[j - 1] + 1,
        prev[j - 1] + (a[i - 1] == b[j - 1] ? 0 : 1),
      ].reduce(math.min);
    }
    prev = cur;
  }
  return prev[b.length];
}

String? _allergenOf(String word) {
  for (final v in allergenVocab) {
    if (word == v ||
        word == '${v}s' ||
        (v == 'sulphite' && word == 'sulfites')) {
      return v == 'soya' ? 'soy' : v;
    }
  }
  // OCR slips on longer words only ("baley" -> barley); the first two
  // letters must match so "custard" never becomes mustard
  if (word.length >= 5) {
    for (final v in allergenVocab) {
      if (v.length >= 6 &&
          word.substring(0, 2) == v.substring(0, 2) &&
          _editDistance(word, v) <= 1) {
        return v;
      }
    }
  }
  return null;
}

final _contains = RegExp(r'conta[il]?ns?\s*:?\s*');
final _allergenDecl = RegExp(
  r'allerg[a-z]*\s*(?:information|declaration|advice|info)?\s*:\s*',
);

List<String> _allergensInWindow(String window) {
  window = window.split(RegExp(r'[.|;]|  ')).first;
  final out = <String>[];
  final words = RegExp(r'[a-z]+').allMatches(window).toList();
  for (var i = 0; i < words.length; i++) {
    final a = _allergenOf(words[i].group(0)!);
    if (a == null) continue;
    if (a == 'sulphite') {
      // "sulphite content less than 10 ppm" is not an allergen declaration
      final after = window.substring(words[i].end);
      if (RegExp(r'^\s*cont').hasMatch(after) &&
          !RegExp(r'more|above|>').hasMatch(after)) {
        continue;
      }
    }
    if (!out.contains(a)) out.add(a);
  }
  return out;
}

/// "Contains ..." allergens and "May contain ..." traces from all lines.
(List<String>, List<String>) parseAllergens(List<TextLine> lines) {
  final contains = <String>{};
  final may = <String>{};
  for (final l in lines) {
    final t = normLower(l.text);
    var sawContains = false;
    for (final m in _contains.allMatches(t)) {
      final window = t.substring(m.end, math.min(t.length, m.end + 40));
      if (window.startsWith('no ')) continue;
      sawContains = true;
      final pre = t.substring(math.max(0, m.start - 6), m.start);
      (pre.contains('may') ? may : contains).addAll(_allergensInWindow(window));
    }
    if (!sawContains) {
      for (final m in _allergenDecl.allMatches(t)) {
        final window = t.substring(m.end, math.min(t.length, m.end + 40));
        if (window.startsWith('no ') || window.startsWith('none')) continue;
        contains.addAll(_allergensInWindow(window));
      }
    }
  }
  final c = contains.toList()..sort();
  final mc = may.difference(contains).toList()..sort();
  return (c, mc);
}
