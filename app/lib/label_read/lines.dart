import 'dart:math' as math;

import 'ocr_box.dart';

/// Geometry of one OCR box (port of `_geom` in tools/label_bench/parse_label.py).
class BoxGeom {
  BoxGeom(this.box, this.order) : text = box.text {
    final c = box.corners;
    final x0 = c[0].x, y0 = c[0].y, x1 = c[1].x, y1 = c[1].y;
    final x2 = c[2].x, y2 = c[2].y, x3 = c[3].x, y3 = c[3].y;
    ang = math.atan2(y1 - y0, x1 - x0);
    final hh = (_hyp(x3 - x0, y3 - y0) + _hyp(x2 - x1, y2 - y1)) / 2;
    h = math.max(hh, 1.0);
    lx = (x0 + x3) / 2;
    ly = (y0 + y3) / 2;
    rx = (x1 + x2) / 2;
    ry = (y1 + y2) / 2;
    cx = (x0 + x1 + x2 + x3) / 4;
    cy = (y0 + y1 + y2 + y3) / 4;
  }

  final OcrBox box;

  /// Position in the input list (tie-breaker so sorting is deterministic).
  final int order;
  final String text;
  late final double lx, ly, rx, ry, cx, cy, ang, h;

  static double _hyp(double a, double b) => math.sqrt(a * a + b * b);
}

/// A rebuilt text line: boxes joined left to right with single spaces.
class TextLine {
  TextLine(this.boxes)
    : text = boxes.map((b) => b.text).join(' '),
      starts = _starts(boxes);

  final List<BoxGeom> boxes;
  final String text;

  /// Character offset of each box in [text].
  final List<int> starts;

  static List<int> _starts(List<BoxGeom> boxes) {
    final out = <int>[];
    var o = 0;
    for (final b in boxes) {
      out.add(o);
      o += b.text.length + 1;
    }
    return out;
  }

  int _boxIndexAt(int offset) {
    var i = 0;
    while (i + 1 < starts.length && starts[i + 1] <= offset) {
      i++;
    }
    return i;
  }

  /// The box that holds character [offset] of [text].
  BoxGeom boxAt(int offset) => boxes[_boxIndexAt(offset)];

  /// Approximate image position of character [offset] (interpolated along the
  /// box's centre line by character count).
  math.Point<double> pointAt(int offset) {
    final i = _boxIndexAt(offset);
    final b = boxes[i];
    final len = math.max(b.text.length, 1);
    final f = ((offset - starts[i] + 0.5) / len).clamp(0.0, 1.0);
    return math.Point(b.lx + (b.rx - b.lx) * f, b.ly + (b.ry - b.ly) * f);
  }

  /// Boxes overlapping the character range [start, end).
  List<BoxGeom> boxesIn(int start, int end) {
    final a = _boxIndexAt(start);
    final b = _boxIndexAt(math.max(start, end - 1));
    return boxes.sublist(a, b + 1);
  }
}

/// Rebuilds text lines from boxes, angle-aware (port of `build_lines`).
///
/// A box B continues the line of box A when B starts to the right of A and
/// B's left edge lies close to A's centre line extended along A's own angle.
/// Works for tilted and gently curved labels where plain y-sorting mixes rows.
List<TextLine> buildLines(
  List<OcrBox> items, {
  double maxGapH = 6.0,
  double wideGapH = 25.0,
}) {
  final g = <BoxGeom>[];
  for (final it in items) {
    if (it.text.trim().isEmpty) continue;
    g.add(BoxGeom(it, g.length));
  }
  final n = g.length;
  final bestNext = List<int?>.filled(n, null);
  final bestCost = List<double>.filled(n, 0);
  for (var i = 0; i < n; i++) {
    final a = g[i];
    int? best;
    var bc = 1e9;
    for (var j = 0; j < n; j++) {
      if (i == j) continue;
      final b = g[j];
      final dx = b.lx - a.rx;
      if (dx < -0.6 * a.h || dx > maxGapH * a.h) continue;
      final ey = a.ry + math.tan(a.ang) * (b.lx - a.rx);
      final dy = (b.ly - ey).abs();
      final tol = 0.55 * math.max(a.h, b.h);
      if (dy > tol) continue;
      if ((b.h - a.h).abs() > 1.2 * math.max(a.h, b.h)) continue;
      final cost = math.max(dx, 0) / a.h + 2.5 * dy / tol;
      if (cost < bc) {
        best = j;
        bc = cost;
      }
    }
    bestNext[i] = best;
    bestCost[i] = bc;
  }
  // each box gets at most one predecessor: keep the cheapest link
  final pred = <int, int>{};
  for (var i = 0; i < n; i++) {
    final j = bestNext[i];
    if (j == null) continue;
    final p = pred[j];
    if (p == null || bestCost[i] < bestCost[p]) pred[j] = i;
  }
  final nxt = <int, int>{for (final e in pred.entries) e.value: e.key};
  final chains = <List<BoxGeom>>[];
  final used = <int>{};
  for (var i = 0; i < n; i++) {
    if (pred.containsKey(i)) continue;
    final chain = <BoxGeom>[];
    int? k = i;
    final seen = <int>{};
    while (k != null && !seen.contains(k)) {
      seen.add(k);
      used.add(k);
      chain.add(g[k]);
      k = nxt[k];
    }
    chains.add(chain);
  }
  // leftovers caught in cycles
  for (var i = 0; i < n; i++) {
    if (!used.contains(i)) chains.add([g[i]]);
  }
  _linkFarValueCells(chains, wideGapH);
  // order lines top -> bottom by first box (stable: creation order breaks ties)
  final indexed = [for (var i = 0; i < chains.length; i++) (i, chains[i])];
  indexed.sort((p, q) {
    final a = p.$2.first, b = q.$2.first;
    var c = a.ly.compareTo(b.ly);
    if (c != 0) return c;
    c = a.lx.compareTo(b.lx);
    if (c != 0) return c;
    return p.$1.compareTo(q.$1);
  });
  return [for (final e in indexed) TextLine(e.$2)];
}

final _numericStart = RegExp(r'^\s*[<]?\s*\d');

/// Second pass (not in the prototype): table cells far to the right of their
/// label (wide tables; ML Kit returns each cell as its own line). A line
/// that starts with a number joins the line ending to its left when it sits
/// tightly on that line's centre line, up to [wideGapH] text heights away.
void _linkFarValueCells(List<List<BoxGeom>> chains, double wideGapH) {
  for (var pass = 0; pass < 6; pass++) {
    // target chain -> (source chain, cost)
    final best = <int, (int, double)>{};
    for (var i = 0; i < chains.length; i++) {
      final ch = chains[i];
      if (ch.isEmpty) continue;
      final a = ch.last;
      int? bj;
      var bc = 1e9;
      for (var j = 0; j < chains.length; j++) {
        if (i == j || chains[j].isEmpty) continue;
        final b = chains[j].first;
        if (!_numericStart.hasMatch(b.text)) continue;
        final dx = b.lx - a.rx;
        if (dx < -0.6 * a.h || dx > wideGapH * a.h) continue;
        final ey = a.ry + math.tan(a.ang) * (b.lx - a.rx);
        final dy = (b.ly - ey).abs();
        final tol = 0.35 * math.max(a.h, b.h);
        if (dy > tol) continue;
        if ((b.h - a.h).abs() > 0.6 * math.max(a.h, b.h)) continue;
        final cost = math.max(dx, 0) / a.h + 2.5 * dy / tol;
        if (cost < bc) {
          bj = j;
          bc = cost;
        }
      }
      if (bj == null) continue;
      final cur = best[bj];
      if (cur == null || bc < cur.$2) best[bj] = (i, bc);
    }
    if (best.isEmpty) return;
    var changed = false;
    final takenSrc = <int>{};
    for (final e in best.entries) {
      final src = e.value.$1, dst = e.key;
      if (chains[src].isEmpty || chains[dst].isEmpty) continue;
      if (takenSrc.contains(src) || takenSrc.contains(dst)) continue;
      if (chains[dst].contains(chains[src].first)) continue; // no cycles
      takenSrc
        ..add(src)
        ..add(dst);
      chains[src].addAll(chains[dst]);
      chains[dst] = [];
      changed = true;
    }
    chains.removeWhere((c) => c.isEmpty);
    if (!changed) return;
  }
}

/// Median text angle (radians) of all boxes; 0 when there are none. Used to
/// measure positions along the reading direction on tilted photos.
double dominantAngle(List<TextLine> lines) {
  final angs = <double>[
    for (final l in lines)
      for (final b in l.boxes)
        if (b.text.trim().length >= 2) b.ang,
  ]..sort();
  if (angs.isEmpty) return 0;
  return angs[angs.length ~/ 2];
}

/// Position of [p] along the reading direction [angle].
double alongReading(math.Point<double> p, double angle) =>
    p.x * math.cos(angle) + p.y * math.sin(angle);

const _swap = {
  '（': '(',
  '）': ')',
  '，': ',',
  '：': ':',
  '|': ' ',
  ' ': ' ',
  '–': '-',
  '—': '-',
  '−': '-',
  'µ': 'u', // micro sign (as in µg)
};

/// Normalises OCR text WITHOUT changing its length, so character offsets stay
/// valid for [TextLine.pointAt]: full-width punctuation to ASCII, '|' to a
/// space, dashes to '-', and lower case where lower-casing keeps one unit.
String normLower(String s) {
  final sb = StringBuffer();
  for (var i = 0; i < s.length; i++) {
    final ch = s[i];
    final sw = _swap[ch];
    if (sw != null) {
      sb.write(sw);
      continue;
    }
    final lo = ch.toLowerCase();
    sb.write(lo.length == 1 ? lo : ch);
  }
  return sb.toString();
}

/// Same as [normLower] but keeps the case (for ingredient text shown to users).
String normKeepCase(String s) {
  final sb = StringBuffer();
  for (var i = 0; i < s.length; i++) {
    sb.write(_swap[s[i]] ?? s[i]);
  }
  return sb.toString();
}
