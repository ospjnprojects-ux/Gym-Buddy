// D2-C 7: injected-error harness. Takes the 6 recorded label photos (RapidOCR
// boxes of F1.0), injects synthetic OCR slips into the recorded text, reads
// the label again and measures, per injected error, whether it was CAUGHT
// (the field ends up right - repaired or tolerated - or is flagged amber)
// or SILENTLY ACCEPTED (a wrong value with no flag). Run with the D2-C
// safeguards and with the F1.1 parser (LabelReadOptions.legacy) so the gain
// is measured, not claimed.
//
// Injected slips:
//   6<->9      one digit of a value (both ways: F1.0 saw a 9 read as 6)
//   1<->7, 0<->8, 5<->6, 3<->8   other look-alike digits
//   decimal    the decimal point of a value lost (5.8 -> 58, 1.2 -> 12)
//   ml->l      'ml' read as 'l' ("Serving Size 330l", "Per 100l")
//   l->1       every letter l/L in a table box read as the digit 1
//              ("Tota1 Fat", "Cho1estero1", "330m1")
// ignore_for_file: avoid_print

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:gymbuddy/label_read/label_read.dart';

const _dir = 'test/fixtures/label_ocr';
const _photos = [
  '034340570480_ingredients',
  '034340570480_nutrition',
  '8904089996464_ingredients',
  '8904089996464_nutrition',
  '8906144570510_ingredients',
  '8906144570510_nutrition',
];

List<OcrBox> _load(String p) => OcrBox.fromRapidOcrJson(
  jsonDecode(File('$_dir/$p.json').readAsStringSync()),
);

enum Outcome {
  /// The reading is exactly as without the slip, and a repair was shown
  /// (decimalRepaired, unitRepaired, spellingRepaired).
  repaired,

  /// The reading is exactly as without the slip (the parser tolerated it).
  tolerated,

  /// A changed value is flagged amber (with the right value offered, or not).
  flagged,

  /// The value was lost (left empty): not wrong, but the user must type it.
  dropped,

  /// A wrong value with no flag: the failure the safeguards exist for.
  silent,
}

class _Injection {
  _Injection(this.photo, this.kind, this.boxIndex, this.from, this.to);
  final String photo, kind;
  final int boxIndex;
  final String from, to;
  Outcome? outcome;
  bool rightSuggestion = false;
  String detail = '';
  @override
  String toString() =>
      '$photo [$kind] "$from" -> "$to": ${outcome?.name} $detail';
}

const _pairs = {
  '6<->9': {'6': '9', '9': '6'},
  '1<->7': {'1': '7', '7': '1'},
  '0<->8': {'0': '8', '8': '0'},
  '5<->6': {'5': '6', '6': '5'},
  '3<->8': {'3': '8', '8': '3'},
};

final _numRx = RegExp(r'\d+(?:[.,]\d+)?');

/// Boxes that hold a value the clean reading got right (nutrition per 100,
/// serving size): only slips in those can make a right value wrong.
Set<int> _usedBoxes(LabelReading r) => {
  for (final col in NutrientColumn.values)
    for (final f in r.nutrition.column(col).values)
      ...f.sources.map((b) => b.id),
  ...r.serving.size.sources.map((b) => b.id),
  ...r.serving.perPack.sources.map((b) => b.id),
};

List<_Injection> _injections(String photo, List<OcrBox> boxes, Set<int> used) {
  final out = <_Injection>[];
  for (var i = 0; i < boxes.length; i++) {
    final b = boxes[i];
    if (!used.contains(b.id)) continue;
    final t = b.text;
    for (final m in _numRx.allMatches(t)) {
      final after = m.end < t.length ? t[m.end] : '';
      if (after == '%') continue; // %RDA: ignored by design
      final tok = m.group(0)!;
      final v0 = double.tryParse(tok.replaceAll(',', '.'));
      for (final e in _pairs.entries) {
        for (var k = 0; k < tok.length; k++) {
          final to = e.value[tok[k]];
          if (to == null) continue;
          final nt = tok.substring(0, k) + to + tok.substring(k + 1);
          if (double.tryParse(nt.replaceAll(',', '.')) == v0) continue;
          out.add(
            _Injection(
              photo,
              e.key,
              i,
              t,
              t.substring(0, m.start) + nt + t.substring(m.end),
            ),
          );
        }
      }
      final dot = tok.indexOf('.');
      if (dot > 0) {
        final nt = tok.replaceFirst('.', '');
        if (double.tryParse(nt) != v0) {
          out.add(
            _Injection(
              photo,
              'decimal',
              i,
              t,
              t.substring(0, m.start) + nt + t.substring(m.end),
            ),
          );
        }
      }
    }
    if (RegExp('ml', caseSensitive: false).hasMatch(t)) {
      out.add(
        _Injection(
          photo,
          'ml->l',
          i,
          t,
          t.replaceAllMapped(
            RegExp('(m)(l)', caseSensitive: false),
            (m) => m.group(2)!,
          ),
        ),
      );
    }
    if (RegExp('[lL]').hasMatch(t)) {
      out.add(
        _Injection(photo, 'l->1', i, t, t.replaceAll(RegExp('[lL]'), '1')),
      );
    }
  }
  return out;
}

bool _same(double? a, double? b) =>
    (a == null && b == null) ||
    (a != null && b != null && (a - b).abs() < 1e-6);

const _repairFlags = {
  FieldFlag.decimalRepaired,
  FieldFlag.unitRepaired,
  FieldFlag.spellingRepaired,
};

void _classify(_Injection inj, LabelReading clean, LabelReading got) {
  final diffs = <Outcome>[];
  final details = <String>[];
  var repairShown = false;
  void field(String name, ReadField<double>? c, ReadField<double>? g) {
    final cv = c?.value, gv = g?.value;
    final newRepair =
        g != null &&
        g.flags
            .intersection(_repairFlags)
            .difference(c?.flags ?? {})
            .isNotEmpty;
    if (_same(cv, gv)) {
      if (newRepair) repairShown = true;
      return;
    }
    if (cv == null) return; // a value appeared where none was read: see below
    if (gv == null) {
      diffs.add(Outcome.dropped);
      details.add('$name lost');
    } else if (g!.isSuspect) {
      diffs.add(Outcome.flagged);
      if (_same(g.suggestion, cv)) inj.rightSuggestion = true;
      details.add(
        '$name $gv flagged${g.suggestion == null ? '' : ' (suggests ${g.suggestion})'}',
      );
    } else {
      diffs.add(Outcome.silent);
      details.add('$name $gv SILENT (was $cv)');
    }
  }

  for (final col in NutrientColumn.values) {
    for (final n in Nutrient.values) {
      final c = clean.nutrition.column(col)[n];
      final g = got.nutrition.column(col)[n];
      field('${n.key}${col == NutrientColumn.perServing ? '/serv' : ''}', c, g);
      // a value read now where the clean reading had none is also a change
      if (c?.value == null && g?.value != null) {
        if (g!.isSuspect) {
          diffs.add(Outcome.flagged);
        } else {
          diffs.add(Outcome.silent);
          details.add('${n.key} NEW ${g.value} SILENT');
        }
      }
    }
  }
  field('serving', clean.serving.size, got.serving.size);
  if (clean.serving.sizeUnit != null &&
      got.serving.size.value != null &&
      got.serving.sizeUnit != clean.serving.sizeUnit) {
    final flagged = got.serving.size.isSuspect;
    diffs.add(flagged ? Outcome.flagged : Outcome.silent);
    details.add('serving unit ${got.serving.sizeUnit}');
  }
  field('per pack', clean.serving.perPack, got.serving.perPack);
  if (clean.nutrition.per100Unit != got.nutrition.per100Unit) {
    diffs.add(
      got.nutrition.per100Unit == null ? Outcome.dropped : Outcome.silent,
    );
    details.add('per 100 unit ${got.nutrition.per100Unit}');
  }
  if (diffs.isEmpty) {
    inj.outcome = repairShown ? Outcome.repaired : Outcome.tolerated;
  } else {
    // the worst change decides
    inj.outcome = diffs.reduce((a, b) => a.index > b.index ? a : b);
  }
  inj.detail = details.join('; ');
}

class _Tally {
  final counts = {for (final o in Outcome.values) o: 0};
  int rightSuggestion = 0;
  int get total => counts.values.fold(0, (a, b) => a + b);
  int get caught =>
      counts[Outcome.repaired]! +
      counts[Outcome.tolerated]! +
      counts[Outcome.flagged]!;
  String pct(int x) => total == 0 ? '-' : '${(100 * x / total).round()}%';
  String row(String name) =>
      '${name.padRight(8)} n=${total.toString().padLeft(3)}  caught ${caught.toString().padLeft(3)} (${pct(caught)})'
      '  [repaired ${counts[Outcome.repaired]}, tolerated ${counts[Outcome.tolerated]}, '
      'flagged ${counts[Outcome.flagged]} (right suggestion $rightSuggestion)]'
      '  dropped ${counts[Outcome.dropped]}  SILENT ${counts[Outcome.silent]} (${pct(counts[Outcome.silent]!)})';
}

Map<String, _Tally> _run(LabelReadOptions o, List<_Injection> sink) {
  final byKind = <String, _Tally>{};
  final all = _Tally();
  for (final p in _photos) {
    final boxes = _load(p);
    final clean = readLabel(boxes, options: o);
    // injections are generated from the SAME (safeguarded) clean reading's
    // boxes for both modes, so both runs face the identical error set
    final base = readLabel(boxes);
    for (final inj in _injections(p, boxes, _usedBoxes(base))) {
      final mutated = [
        for (var i = 0; i < boxes.length; i++)
          i == inj.boxIndex ? boxes[i].withText(inj.to) : boxes[i],
      ];
      _classify(inj, clean, readLabel(mutated, options: o));
      for (final t in [byKind[inj.kind] ??= _Tally(), all]) {
        t.counts[inj.outcome!] = t.counts[inj.outcome!]! + 1;
        if (inj.rightSuggestion) t.rightSuggestion++;
      }
      sink.add(inj);
    }
  }
  byKind['ALL'] = all;
  return byKind;
}

void main() {
  test('injected OCR errors: caught vs silently accepted (F1.1 vs D2-C)', () {
    final legacyList = <_Injection>[];
    final safeList = <_Injection>[];
    final legacy = _run(LabelReadOptions.legacy, legacyList);
    final safe = _run(const LabelReadOptions(), safeList);
    print('=== F1.1 parser (no safeguards) ===');
    for (final e in legacy.entries) {
      print(e.value.row(e.key));
    }
    print('=== D2-C safeguards ===');
    for (final e in safe.entries) {
      print(e.value.row(e.key));
    }
    print('=== still SILENT with the safeguards (what cannot be caught) ===');
    for (final i in safeList.where((i) => i.outcome == Outcome.silent)) {
      print('  $i');
    }
    print('=== dropped with the safeguards ===');
    for (final i in safeList.where((i) => i.outcome == Outcome.dropped)) {
      print('  $i');
    }
    final l = legacy['ALL']!, s = safe['ALL']!;
    expect(s.total, l.total);
    expect(s.total, greaterThan(100), reason: 'enough injected errors');
    // the safeguards never make things worse, and catch clearly more
    expect(s.counts[Outcome.silent]!, lessThan(l.counts[Outcome.silent]!));
    expect(s.caught, greaterThan(l.caught));
    for (final k in ['ml->l', 'l->1', 'decimal', '6<->9']) {
      expect(
        safe[k]!.counts[Outcome.silent]!,
        lessThanOrEqualTo(legacy[k]!.counts[Outcome.silent]!),
        reason: k,
      );
    }
  });
}
