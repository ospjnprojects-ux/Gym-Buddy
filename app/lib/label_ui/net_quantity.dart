/// NET QUANTITY of a pack (ADDENDUM G1-B): "Net Qty 200 g", "NET WT. 1 kg",
/// "Net Quantity: 500 ml", "Net content 1 L", from the recognised text boxes
/// of a label photo (the label_read output boxes; label_read itself is NOT
/// changed) or from a free-text quantity such as Open Food Facts' "200 g".
/// Pure Dart. A value that is not clearly printed stays null (never guessed).
/// kg -> g and l -> ml; ml is kept as ml (the portion step counts 1 ml as
/// 1 g and marks it approximate).
library;

import '../label_read/ocr_box.dart';

class NetQuantity {
  const NetQuantity(this.amount, this.unit, {this.sources = const [], this.rawText = ''});

  /// In g, or in ml when [unit] is 'ml'.
  final double amount;

  /// 'g' or 'ml'.
  final String unit;

  /// The boxes the value was read from (for highlighting).
  final List<OcrBox> sources;
  final String rawText;

  bool get isLiquid => unit == 'ml';

  @override
  String toString() => 'NetQuantity($amount $unit)';
}

/// Smallest and largest believable pack (g or ml).
const netMin = 1.0, netMax = 25000.0;

final _label = RegExp(
  r'\bnet+\.?\s*(?:qty|quantity|quantlty|wt|weight|wieght|vol|volume|content|contents|cont|mass)\b\.?',
  caseSensitive: false,
);

// "6 x 35 g" (multipack) or "200 g" / "1.5kg" / "500 ml" / "1 L"
final _amount = RegExp(
  r'(?:(\d{1,3})\s*[x×]\s*)?(\d{1,5}(?:[.,]\d{1,3})?)\s*(kgs?|kilograms?|grams?|gms?|gm|g|millilit(?:er|re)s?|ml|ltrs?|lit(?:er|re)s?|l)\b',
  caseSensitive: false,
);

/// Parses an amount like "200 g", "1 L", "6 x 35 g" (-> 210 g). Null when
/// there is no clear amount or it is not believable.
NetQuantity? parseNetAmount(String text, {List<OcrBox> sources = const []}) {
  final m = _amount.firstMatch(text);
  if (m == null) return null;
  final count = m.group(1) == null ? 1 : int.parse(m.group(1)!);
  final v = double.tryParse(m.group(2)!.replaceAll(',', '.'));
  if (v == null || v <= 0) return null;
  final u = m.group(3)!.toLowerCase();
  final (factor, unit) = switch (u) {
    _ when u.startsWith('k') => (1000.0, 'g'),
    _ when u.startsWith('m') => (1.0, 'ml'),
    _ when u.startsWith('l') => (1000.0, 'ml'),
    _ => (1.0, 'g'),
  };
  final amount = double.parse((v * factor * count).toStringAsFixed(2));
  if (amount < netMin || amount > netMax) return null;
  return NetQuantity(amount, unit, sources: sources, rawText: m.group(0)!);
}

/// The net quantity printed on the label, read from the OCR [boxes]: the
/// amount after a "Net Qty / Net Wt / Net content" label in the same box, or
/// in the nearest box to its right on the same line, or just below it.
NetQuantity? netQuantityFromBoxes(List<OcrBox> boxes) {
  for (final b in boxes) {
    final m = _label.firstMatch(b.text);
    if (m == null) continue;
    final same = parseNetAmount(b.text.substring(m.end), sources: [b]);
    if (same != null) return same;
    for (final n in _neighbours(b, boxes)) {
      final r = parseNetAmount(n.text, sources: [b, n]);
      if (r != null) return r;
    }
  }
  return null;
}

/// Boxes to the right on the same line (nearest first), then the box right
/// below (some labels print the amount under the words).
List<OcrBox> _neighbours(OcrBox b, List<OcrBox> all) {
  final bb = b.bounds;
  final h = (bb[3] - bb[1]).abs().clamp(1.0, double.infinity);
  final cy = (bb[1] + bb[3]) / 2;
  final right = <(double, OcrBox)>[];
  final below = <(double, OcrBox)>[];
  for (final o in all) {
    if (identical(o, b) || o.id == b.id) continue;
    final ob = o.bounds;
    final ocy = (ob[1] + ob[3]) / 2;
    if ((ocy - cy).abs() <= h * 0.7 && ob[0] >= bb[0] + (bb[2] - bb[0]) * 0.5) {
      right.add((ob[0] - bb[2], o));
    } else if (ob[1] >= bb[1] + h * 0.5 && ob[1] - bb[3] <= h * 1.6 && ob[0] < bb[2] && ob[2] > bb[0]) {
      below.add((ob[1] - bb[3], o));
    }
  }
  right.sort((a, b) => a.$1.compareTo(b.$1));
  below.sort((a, b) => a.$1.compareTo(b.$1));
  return [for (final r in right.take(2)) r.$2, for (final r in below.take(1)) r.$2];
}
