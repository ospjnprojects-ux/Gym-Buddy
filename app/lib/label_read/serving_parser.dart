import 'dart:math' as math;

import 'lines.dart';
import 'model.dart';
import 'ocr_box.dart';

final _sizeLabel = RegExp(r'serv(?:ing|e)?\s*size');
final _amountUnit = RegExp(
  r'(?<![\d.,])(\d{1,4}(?:[.,]\d{1,2})?)\s*(grams?|gm|g|ml|m1|mi|ltr|litres?|liters?|l)(?![a-z])',
);

bool _isLitre(String u) => u == 'l' || u.startsWith('lit') || u == 'ltr';
final _perServingSize = RegExp(
  r'per\s*serv(?:e|ing)\s*\(?\s*(?:of\s*)?(\d{1,4}(?:[.,]\d{1,2})?)\s*(grams?|gm|g|ml)(?![a-z])'
  r'|per\s*(\d{1,3}(?:[.,]\d{1,2})?)\s*(g|gm|ml)\s*serv',
);
const _packWords =
    r'(?:pack|container|package|packet|bottle|pouch|bag|box|can|jar|tin)';
final _countBefore = RegExp(
  r'(?<![\d.,])(\d{1,3}(?:[.,]\d)?)\s*(?:approx\.?\s*)?servings?\s*per\s*' +
      _packWords,
);
final _countAfter = RegExp(
  r'servings?\s*per\s*' + _packWords + r'\s*[:\-]?\s*(?:approx\.?\s*|about\s*|approximately\s*)?(\d{1,3}(?:[.,]\d)?)(?![\d])',
);

String _unit(String u) => u.startsWith('g') ? 'g' : 'ml';
String _fmt(double v) =>
    v == v.roundToDouble() ? v.toInt().toString() : v.toString();
double _num(String s) => double.parse(s.replaceAll(',', '.'));

ReadField<double> _field(
  double v,
  TextLine line,
  int start,
  int end,
  String raw,
) {
  final boxes = line.boxesIn(start, end);
  var conf = 1.0;
  for (final b in boxes) {
    conf = math.min(conf, b.box.effectiveConfidence);
  }
  final seen = <int>{};
  return ReadField<double>(
    value: v,
    confidence: conf,
    flags: conf < 0.8 ? {FieldFlag.lowOcrConfidence} : const {},
    sources: <OcrBox>[
      for (final b in boxes)
        if (seen.add(b.box.id)) b.box,
    ],
    rawText: raw,
  );
}

/// Serving size and servings per pack.
///
/// [strict] (D2-C 1): a serving printed in litres is plausibility-checked:
/// "330 l" is a misread "330 ml" (taken as ml, flagged unitRepaired), a
/// small litre amount ("0.25 l") is converted to ml (flagged unitConverted).
/// [notes] receives a plain note for each such repair.
ServingInfo parseServing(
  List<TextLine> lines, {
  bool strict = true,
  List<String>? notes,
}) {
  ReadField<double>? size;
  String? sizeUnit;
  ReadField<double>? perPack;
  ReadField<double>? headerSize;
  String? headerUnit;
  for (final line in lines) {
    final low = normLower(line.text);
    if (size == null) {
      final m = _sizeLabel.firstMatch(low);
      if (m != null) {
        final window = low.substring(m.end, math.min(low.length, m.end + 30));
        RegExpMatch? a;
        for (final x in _amountUnit.allMatches(window)) {
          if (!strict && _isLitre(x.group(2)!)) continue; // F1.1: no litres
          a = x;
          break;
        }
        if (a != null && _num(a.group(1)!) > 0) {
          var v = _num(a.group(1)!);
          final u = a.group(2)!;
          var f = _field(v, line, m.start, m.end + a.end, a.group(0)!);
          if (_isLitre(u)) {
            if (v >= 5) {
              // nobody serves 5 litres or more: the 'm' of 'ml' was lost
              f = f.copyWith(
                flags: {...f.flags, FieldFlag.unitRepaired},
                printedUnit: 'l',
              );
              notes?.add(
                'serving size: read "${a.group(0)}"; ${_fmt(v)} litres is not '
                'a serving, taken as ${_fmt(v)} ml',
              );
            } else {
              v = double.parse((v * 1000).toStringAsFixed(3));
              f = ReadField<double>(
                value: v,
                confidence: f.confidence,
                flags: {...f.flags, FieldFlag.unitConverted},
                sources: f.sources,
                rawText: f.rawText,
                printedUnit: 'l',
              );
            }
            sizeUnit = 'ml';
          } else {
            sizeUnit = _unit(u);
          }
          size = f;
        }
      }
    }
    if (headerSize == null) {
      final h = _perServingSize.firstMatch(low);
      if (h != null) {
        final n = h.group(1) ?? h.group(3);
        final u = h.group(2) ?? h.group(4);
        if (n != null && u != null && _num(n) > 0) {
          headerSize = _field(_num(n), line, h.start, h.end, h.group(0)!);
          headerUnit = _unit(u);
        }
      }
    }
    if (perPack == null) {
      final b = _countBefore.firstMatch(low);
      final a = b == null ? _countAfter.firstMatch(low) : null;
      final m = b ?? a;
      if (m != null && _num(m.group(1)!) > 0) {
        perPack = _field(_num(m.group(1)!), line, m.start, m.end, m.group(0)!);
      }
    }
  }
  if (size == null && headerSize != null) {
    size = headerSize;
    sizeUnit = headerUnit;
  }
  return ServingInfo(
    size: size ?? const ReadField.empty(),
    sizeUnit: size == null ? null : sizeUnit,
    perPack: perPack ?? const ReadField.empty(),
  );
}
