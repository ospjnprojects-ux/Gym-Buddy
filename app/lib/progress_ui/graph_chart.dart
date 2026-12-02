/// THE GRAPH (ADDENDUM R): one CustomPainter chart for every Progress graph
/// (no chart dependency). Bars (one colour, a colour per bar, or the brand
/// gradient), a smooth line with an area, several overlaid lines, or stacked
/// bars; dashed average / goal lines; a short entrance animation; touch (tap
/// or drag sideways) to scrub with a tooltip. Text is minimal: two faint y
/// labels, the first / last x label, and the tooltip while scrubbing.
library;

import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../progress/chart_math.dart';
import '../theme.dart';

enum GraphMode { bars, line, lines, stacked }

/// One overlaid series ([GraphMode.lines]).
class GraphLine {
  const GraphLine(this.values, this.color, {this.width = 2.4});
  final List<double?> values;
  final Color color;

  /// Stroke width (richer series draw thicker).
  final double width;
}

/// One tooltip row: an optional colour dot and its text.
typedef TipRow = ({Color? color, String text});

/// What to draw. [count] slots along X; values are already in display units.
class GraphSpec {
  const GraphSpec({
    required this.mode,
    required this.count,
    required this.semantics,
    required this.tipTitle,
    required this.tipRows,
    this.values = const [],
    this.colors,
    this.color = brandPurple,
    this.gradient = false,
    this.lines = const [],
    this.stacks = const [],
    this.stackColors = const [],
    this.average,
    this.goal,
    this.overGoal,
    this.range,
    this.yLabel = compactNumber,
    this.xLabel,
    this.dimEmpty = false,
  });

  final GraphMode mode;
  final int count;

  /// bars / line: one value per slot (null = nothing that time).
  final List<double?> values;

  /// A colour per slot (bars: the bar, line: the segment ending there).
  final List<Color>? colors;
  final Color color;

  /// Bars filled with the purple-blue brand gradient.
  final bool gradient;
  final List<GraphLine> lines;

  /// stacked: per slot, the segment values bottom to top.
  final List<List<double>> stacks;
  final List<Color> stackColors;

  /// Dashed reference lines.
  final double? average, goal;

  /// Bars above [goal] in this colour.
  final Color? overGoal;

  /// Fixed y range (line charts); null = 0 .. a nice max.
  final ({double lo, double hi})? range;
  final String Function(double) yLabel;

  /// Label of slot i on the x axis (first / last only); null = "1".."n".
  final String Function(int)? xLabel;

  /// Screen-reader summary of the whole graph.
  final String semantics;

  /// Tooltip of slot i.
  final String Function(int) tipTitle;
  final List<TipRow> Function(int) tipRows;

  /// Empty slots (count 0) show a faint stub so the time axis reads.
  final bool dimEmpty;
}

/// Theme colours for the painter.
class GraphColors {
  const GraphColors({
    required this.grid,
    required this.label,
    required this.tipBg,
    required this.tipFg,
    required this.guide,
    required this.average,
    required this.goal,
    required this.surface,
  });

  factory GraphColors.of(BuildContext context) {
    final s = Theme.of(context).colorScheme;
    final dark = Theme.of(context).brightness == Brightness.dark;
    return GraphColors(
      grid: s.outlineVariant.withValues(alpha: dark ? 0.45 : 0.7),
      label: s.onSurfaceVariant,
      tipBg: s.inverseSurface,
      tipFg: s.onInverseSurface,
      guide: s.onSurface.withValues(alpha: 0.35),
      average: s.onSurface.withValues(alpha: 0.55),
      goal: dark ? const Color(0xFFFFB74D) : const Color(0xFFE08A00),
      surface: s.surface,
    );
  }

  final Color grid, label, tipBg, tipFg, guide, average, goal, surface;
}

/// The interactive chart. [animationKey] restarts the entrance animation
/// when it changes (another session / exercise / metric).
class GraphChart extends StatefulWidget {
  const GraphChart({
    super.key,
    required this.spec,
    this.height = 180,
    this.animationKey,
    this.onSelect,
  });

  final GraphSpec spec;
  final double height;
  final Object? animationKey;

  /// Called with the scrubbed slot (null when cleared).
  final ValueChanged<int?>? onSelect;

  /// The entrance animation (short).
  static const entrance = Duration(milliseconds: 560);

  @override
  State<GraphChart> createState() => GraphChartState();
}

class GraphChartState extends State<GraphChart> with SingleTickerProviderStateMixin {
  late final AnimationController _anim = AnimationController(vsync: this, duration: GraphChart.entrance)
    ..forward();
  int? _selected;

  int? get selected => _selected;

  @override
  void didUpdateWidget(GraphChart oldWidget) {
    super.didUpdateWidget(oldWidget);
    final old = oldWidget;
    if (old.animationKey != widget.animationKey) {
      _selected = null;
      _anim.forward(from: 0);
    } else if (_selected != null && _selected! >= widget.spec.count) {
      _selected = null;
    }
  }

  @override
  void dispose() {
    _anim.dispose();
    super.dispose();
  }

  void _select(Offset local, double width, {bool toggle = false}) {
    // Slots live in the plot (the y labels sit to its right).
    final i = slotAt(local.dx, width - GraphPainter.rightInset, widget.spec.count);
    final next = i < 0 || (toggle && i == _selected) ? null : i;
    if (next == _selected) return;
    setState(() => _selected = next);
    widget.onSelect?.call(next);
  }

  @override
  Widget build(BuildContext context) {
    final spec = widget.spec;
    final colors = GraphColors.of(context);
    final base = Theme.of(context).textTheme.labelSmall ?? const TextStyle(fontSize: 11);
    final sel = _selected;
    final reduce = MediaQuery.maybeDisableAnimationsOf(context) ?? false;
    return Semantics(
      container: true,
      label: spec.semantics,
      value: sel == null
          ? null
          : [spec.tipTitle(sel), for (final r in spec.tipRows(sel)) r.text].join(', '),
      hint: 'Drag sideways to read values',
      child: LayoutBuilder(
        builder: (context, c) {
          final w = c.maxWidth;
          return GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTapDown: (d) => _select(d.localPosition, w, toggle: true),
            onHorizontalDragStart: (d) => _select(d.localPosition, w),
            onHorizontalDragUpdate: (d) => _select(d.localPosition, w),
            child: RepaintBoundary(
              child: AnimatedBuilder(
                animation: _anim,
                builder: (context, _) => CustomPaint(
                  size: Size(w, widget.height),
                  painter: GraphPainter(
                    spec: spec,
                    colors: colors,
                    text: base,
                    t: reduce ? 1 : Curves.easeOutCubic.transform(_anim.value),
                    selected: sel,
                  ),
                ),
              ),
            ),
          );
        },
      ),
    );
  }
}

/// Paints a [GraphSpec]. Public for tests.
class GraphPainter extends CustomPainter {
  GraphPainter({
    required this.spec,
    required this.colors,
    required this.text,
    required this.t,
    required this.selected,
  });

  final GraphSpec spec;
  final GraphColors colors;
  final TextStyle text;

  /// Entrance progress 0..1 (eased).
  final double t;
  final int? selected;

  static const _top = 10.0, _bottom = 20.0, _right = rightInset;

  /// Width of the y-label column right of the plot.
  static const rightInset = 34.0;

  late final ({double lo, double hi}) _range = () {
    if (spec.range != null) return spec.range!;
    var hi = 0.0;
    switch (spec.mode) {
      case GraphMode.bars:
      case GraphMode.line:
        for (final v in spec.values) {
          if (v != null && v > hi) hi = v;
        }
      case GraphMode.lines:
        for (final l in spec.lines) {
          for (final v in l.values) {
            if (v != null && v > hi) hi = v;
          }
        }
      case GraphMode.stacked:
        for (final s in spec.stacks) {
          final sum = s.fold(0.0, (a, b) => a + b);
          if (sum > hi) hi = sum;
        }
    }
    hi = math.max(hi, math.max(spec.average ?? 0, spec.goal ?? 0));
    return (lo: 0.0, hi: niceCeil(hi * 1.08, floor: hi > 0 && hi < 1 ? 0.1 : 1));
  }();

  Rect _plot(Size s) => Rect.fromLTRB(0, _top, s.width - _right, s.height - _bottom);

  double _y(Rect p, double v) {
    final r = _range;
    final f = r.hi == r.lo ? 0.5 : (v - r.lo) / (r.hi - r.lo);
    return p.bottom - f.clamp(0.0, 1.0) * p.height;
  }

  TextPainter _tp(String s, TextStyle st) =>
      TextPainter(text: TextSpan(text: s, style: st), textDirection: TextDirection.ltr, maxLines: 1)
        ..layout();

  @override
  void paint(Canvas canvas, Size size) {
    if (spec.count <= 0) return;
    final p = _plot(size);
    _grid(canvas, size, p);
    switch (spec.mode) {
      case GraphMode.bars:
        _bars(canvas, p);
      case GraphMode.stacked:
        _stacked(canvas, p);
      case GraphMode.line:
        _line(canvas, p, spec.values, spec.color, spec.colors, area: true);
      case GraphMode.lines:
        for (final l in spec.lines) {
          _line(canvas, p, l.values, l.color, null, area: false, width: l.width);
        }
    }
    _refLines(canvas, p);
    _xLabels(canvas, size, p);
    if (selected != null && selected! < spec.count) _tooltip(canvas, size, p, selected!);
  }

  // ----------------------------------------------------------------- grid

  void _grid(Canvas canvas, Size size, Rect p) {
    final g = Paint()
      ..color = colors.grid
      ..strokeWidth = 1;
    final r = _range;
    final st = text.copyWith(color: colors.label, fontSize: 10, height: 1);
    for (var k = 0; k <= 2; k++) {
      final v = r.lo + (r.hi - r.lo) * k / 2;
      final y = _y(p, v);
      if (k == 0) {
        canvas.drawLine(Offset(p.left, y), Offset(p.right, y), g);
      } else {
        _dash(canvas, Offset(p.left, y), Offset(p.right, y), g, dash: 2, gap: 4);
      }
      if (k == 1) continue; // two labels only: the base and the top
      final tp = _tp(spec.yLabel(v), st);
      tp.paint(canvas, Offset(p.right + 6, y - tp.height / 2));
    }
  }

  void _xLabels(Canvas canvas, Size size, Rect p) {
    final st = text.copyWith(color: colors.label, fontSize: 10, height: 1);
    String lab(int i) => spec.xLabel?.call(i) ?? '${i + 1}';
    final n = spec.count;
    final y = p.bottom + 6;
    if (n <= 8 && spec.xLabel != null) {
      // A week: every day gets its letter (today's the strongest).
      for (var i = 0; i < n; i++) {
        final tp = _tp(lab(i), i == n - 1 ? st.copyWith(fontWeight: FontWeight.w800) : st);
        final x = slotCenter(i, p.width, n);
        tp.paint(canvas, Offset(x - tp.width / 2, y));
      }
      return;
    }
    final a = _tp(lab(0), st);
    final x0 = slotCenter(0, p.width, n);
    a.paint(canvas, Offset((x0 - a.width / 2).clamp(0, p.right - a.width), y));
    if (n > 1) {
      final b = _tp(lab(n - 1), st);
      final x1 = slotCenter(n - 1, p.width, n);
      final bx = (x1 - b.width / 2).clamp(0.0, p.right - b.width);
      if (bx > a.width + 8) b.paint(canvas, Offset(bx, y));
    }
  }

  // ----------------------------------------------------------------- bars

  double _barWidth(Rect p) {
    final slot = p.width / spec.count;
    return math.min(slot * (spec.count > 40 ? 0.8 : 0.62), 26.0).clamp(1.2, 26.0);
  }

  double _barT(int i) {
    // Staggered growth: the bars rise left to right within the animation.
    final n = spec.count;
    final start = n <= 1 ? 0.0 : 0.35 * i / (n - 1);
    return ((t - start) / (1 - start)).clamp(0.0, 1.0);
  }

  void _bars(Canvas canvas, Rect p) {
    final bw = _barWidth(p);
    final radius = Radius.circular(math.min(7, bw / 2));
    final shader = brandGradient.createShader(Rect.fromLTRB(p.left, p.top, p.right, p.bottom));
    final vertical = const LinearGradient(
      begin: Alignment.topCenter,
      end: Alignment.bottomCenter,
      colors: [brandPurple, brandBlue],
    ).createShader(p);
    for (var i = 0; i < spec.count; i++) {
      final v = i < spec.values.length ? spec.values[i] : null;
      final cx = slotCenter(i, p.width, spec.count);
      if (v == null || v <= 0) {
        if (spec.dimEmpty) {
          canvas.drawRRect(
            RRect.fromRectAndRadius(Rect.fromCenter(center: Offset(cx, p.bottom - 1.5), width: bw, height: 3), radius),
            Paint()..color = colors.grid,
          );
        }
        continue;
      }
      final top = p.bottom - (p.bottom - _y(p, v)) * _barT(i);
      final rect = RRect.fromRectAndCorners(
        Rect.fromLTRB(cx - bw / 2, math.min(top, p.bottom - 2), cx + bw / 2, p.bottom),
        topLeft: radius,
        topRight: radius,
      );
      final over = spec.goal != null && spec.overGoal != null && v > spec.goal!;
      final paint = Paint();
      if (over) {
        paint.color = spec.overGoal!;
      } else if (spec.gradient) {
        paint.shader = spec.count > 1 ? shader : vertical;
      } else {
        paint.color = spec.colors != null && i < spec.colors!.length ? spec.colors![i] : spec.color;
      }
      if (selected != null && selected != i) {
        canvas.saveLayer(rect.outerRect.inflate(1), Paint()..color = const Color(0x70000000));
        canvas.drawRRect(rect, paint);
        canvas.restore();
      } else {
        canvas.drawRRect(rect, paint);
      }
    }
  }

  void _stacked(Canvas canvas, Rect p) {
    final bw = _barWidth(p);
    final radius = Radius.circular(math.min(7, bw / 2));
    for (var i = 0; i < spec.count; i++) {
      final segs = i < spec.stacks.length ? spec.stacks[i] : const <double>[];
      final cx = slotCenter(i, p.width, spec.count);
      final total = segs.fold(0.0, (a, b) => a + b);
      if (total <= 0) {
        if (spec.dimEmpty) {
          canvas.drawRRect(
            RRect.fromRectAndRadius(Rect.fromCenter(center: Offset(cx, p.bottom - 1.5), width: bw, height: 3), radius),
            Paint()..color = colors.grid,
          );
        }
        continue;
      }
      final k = _barT(i);
      final dim = selected != null && selected != i;
      var acc = 0.0;
      final lastIdx = segs.lastIndexWhere((s) => s > 0);
      for (var j = 0; j < segs.length; j++) {
        if (segs[j] <= 0) continue;
        final y0 = p.bottom - (p.bottom - _y(p, acc)) * k;
        acc += segs[j];
        final y1 = p.bottom - (p.bottom - _y(p, acc)) * k;
        final gap = j == 0 ? 0.0 : 1.2;
        final r = Rect.fromLTRB(cx - bw / 2, y1, cx + bw / 2, y0 - gap);
        if (r.height <= 0) continue;
        final c = j < spec.stackColors.length ? spec.stackColors[j] : spec.color;
        canvas.drawRRect(
          RRect.fromRectAndCorners(r, topLeft: j == lastIdx ? radius : Radius.zero, topRight: j == lastIdx ? radius : Radius.zero),
          Paint()..color = dim ? c.withValues(alpha: c.a * 0.35) : c,
        );
      }
    }
  }

  // ----------------------------------------------------------------- lines

  List<Offset?> _points(Rect p, List<double?> values) => [
    for (var i = 0; i < spec.count; i++)
      i < values.length && values[i] != null ? Offset(slotCenter(i, p.width, spec.count), _y(p, values[i]!)) : null,
  ];

  /// Smooth path (monotone cubic: never overshoots the data) through the
  /// non-null runs of [pts].
  static Path smoothPath(List<Offset> pts) {
    final path = Path();
    if (pts.isEmpty) return path;
    path.moveTo(pts.first.dx, pts.first.dy);
    if (pts.length == 1) return path;
    final m = _tangents(pts);
    for (var i = 0; i < pts.length - 1; i++) {
      _cubic(path, pts, m, i);
    }
    return path;
  }

  static void _cubic(Path path, List<Offset> pts, List<double> m, int i) {
    final h = pts[i + 1].dx - pts[i].dx;
    path.cubicTo(
      pts[i].dx + h / 3,
      pts[i].dy + m[i] * h / 3,
      pts[i + 1].dx - h / 3,
      pts[i + 1].dy - m[i + 1] * h / 3,
      pts[i + 1].dx,
      pts[i + 1].dy,
    );
  }

  /// Fritsch-Carlson tangents of a monotone cubic through [pts].
  static List<double> _tangents(List<Offset> pts) {
    final n = pts.length;
    if (n < 2) return List<double>.filled(n, 0);
    final d = [for (var i = 0; i < n - 1; i++) (pts[i + 1].dy - pts[i].dy) / (pts[i + 1].dx - pts[i].dx)];
    final m = List<double>.filled(n, 0);
    m[0] = d[0];
    m[n - 1] = d[n - 2];
    for (var i = 1; i < n - 1; i++) {
      m[i] = d[i - 1] * d[i] <= 0 ? 0 : (d[i - 1] + d[i]) / 2;
    }
    for (var i = 0; i < n - 1; i++) {
      if (d[i] == 0) {
        m[i] = 0;
        m[i + 1] = 0;
        continue;
      }
      final a = m[i] / d[i], b = m[i + 1] / d[i];
      final s = a * a + b * b;
      if (s > 9) {
        final tau = 3 / math.sqrt(s);
        m[i] = tau * a * d[i];
        m[i + 1] = tau * b * d[i];
      }
    }
    return m;
  }

  void _line(
    Canvas canvas,
    Rect p,
    List<double?> values,
    Color color,
    List<Color>? segColors, {
    required bool area,
    double width = 3,
  }) {
    final pts = _points(p, values);
    final present = pts.nonNulls.toList();
    if (present.isEmpty) return;
    canvas.save();
    canvas.clipRect(Rect.fromLTRB(-4, 0, p.left + (p.width + 8) * t, p.bottom + 8));
    final stroke = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = width
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;
    final path = smoothPath(present);
    if (area && present.length > 1) {
      final fill = Path.from(path)
        ..lineTo(present.last.dx, p.bottom)
        ..lineTo(present.first.dx, p.bottom)
        ..close();
      final top = present.map((o) => o.dy).reduce(math.min);
      canvas.drawPath(
        fill,
        Paint()
          ..shader = LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [
              (segColors == null ? brandPurple : color).withValues(alpha: 0.30),
              (segColors == null ? brandBlue : color).withValues(alpha: 0.0),
            ],
          ).createShader(Rect.fromLTRB(p.left, top, p.right, p.bottom)),
      );
    }
    // Slot index of every present point (colours are per slot).
    final slots = [
      for (var i = 0; i < pts.length; i++)
        if (pts[i] != null) i,
    ];
    if (segColors != null && present.length > 1) {
      // One segment per step, tinted with the colour of the point it ends on.
      final m = _tangents(present);
      for (var i = 0; i < present.length - 1; i++) {
        final idx = slots[i + 1];
        stroke.color = idx < segColors.length ? segColors[idx] : color;
        final seg = Path()..moveTo(present[i].dx, present[i].dy);
        _cubic(seg, present, m, i);
        canvas.drawPath(seg, stroke);
      }
    } else if (area) {
      stroke.shader = brandGradient.createShader(p);
      canvas.drawPath(path, stroke);
    } else {
      stroke.color = color;
      canvas.drawPath(path, stroke);
    }
    final dots = present.length <= 24;
    for (var i = 0; i < present.length; i++) {
      final last = i == present.length - 1;
      if (!dots && !last) continue;
      final idx = slots[i];
      final c = segColors != null && idx < segColors.length ? segColors[idx] : (area ? brandViolet : color);
      final r = last ? 4.5 : 3.0;
      canvas.drawCircle(present[i], r + 1.8, Paint()..color = colors.surface);
      canvas.drawCircle(present[i], r, Paint()..color = c);
    }
    canvas.restore();
  }

  // ------------------------------------------------------------- reference

  void _refLines(Canvas canvas, Rect p) {
    final fade = ((t - 0.55) / 0.45).clamp(0.0, 1.0);
    if (fade <= 0) return;
    final st = text.copyWith(fontSize: 9.5, fontWeight: FontWeight.w700, height: 1);
    void ref(double v, Color c, String label) {
      final y = _y(p, v);
      final paint = Paint()
        ..color = c.withValues(alpha: c.a * fade)
        ..strokeWidth = 1.6;
      _dash(canvas, Offset(p.left, y), Offset(p.right, y), paint, dash: 6, gap: 4);
      final tp = _tp(label, st.copyWith(color: c.withValues(alpha: c.a * fade)));
      final bg = RRect.fromRectAndRadius(
        Rect.fromLTWH(p.right + 3, y - tp.height / 2 - 2, tp.width + 6, tp.height + 4),
        const Radius.circular(4),
      );
      canvas.drawRRect(bg, Paint()..color = colors.surface.withValues(alpha: 0.92 * fade));
      tp.paint(canvas, Offset(p.right + 6, y - tp.height / 2));
    }

    if (spec.goal != null && spec.goal! > 0) ref(spec.goal!, colors.goal, 'goal');
    if (spec.average != null && spec.average! > 0) ref(spec.average!, colors.average, 'avg');
  }

  static void _dash(Canvas canvas, Offset a, Offset b, Paint paint, {double dash = 5, double gap = 4}) {
    final len = (b - a).distance;
    if (len <= 0) return;
    final dir = (b - a) / len;
    for (var s = 0.0; s < len; s += dash + gap) {
      canvas.drawLine(a + dir * s, a + dir * math.min(s + dash, len), paint);
    }
  }

  // --------------------------------------------------------------- tooltip

  void _tooltip(Canvas canvas, Size size, Rect p, int i) {
    final x = slotCenter(i, p.width, spec.count);
    _dash(
      canvas,
      Offset(x, p.top),
      Offset(x, p.bottom),
      Paint()
        ..color = colors.guide
        ..strokeWidth = 1.2,
      dash: 3,
      gap: 3,
    );
    // Highlight the point(s) of a line.
    void ring(double? v, Color c) {
      if (v == null) return;
      final o = Offset(x, _y(p, v));
      canvas.drawCircle(o, 7.5, Paint()..color = c.withValues(alpha: 0.25));
      canvas.drawCircle(o, 4.5, Paint()..color = c);
    }

    if (spec.mode == GraphMode.line) {
      ring(i < spec.values.length ? spec.values[i] : null, spec.colors?.elementAtOrNull(i) ?? brandViolet);
    } else if (spec.mode == GraphMode.lines) {
      for (final l in spec.lines) {
        ring(i < l.values.length ? l.values[i] : null, l.color);
      }
    }
    final title = _tp(spec.tipTitle(i), text.copyWith(color: colors.tipFg, fontWeight: FontWeight.w800, fontSize: 12, height: 1.2));
    final rows = [
      for (final r in spec.tipRows(i).take(5))
        (dot: r.color, tp: _tp(r.text, text.copyWith(color: colors.tipFg, fontSize: 12, fontWeight: FontWeight.w500, height: 1.2))),
    ];
    const padH = 10.0, padV = 7.0, dotW = 14.0, rowGap = 3.0;
    var w = title.width;
    var h = title.height;
    for (final r in rows) {
      w = math.max(w, r.tp.width + (r.dot != null ? dotW : 0));
      h += r.tp.height + rowGap;
    }
    w += padH * 2;
    h += padV * 2;
    // Beside the guide line (never over the scrubbed bar / point).
    final side = x < p.width / 2 ? x + 12 : x - w - 12;
    final double left = side.clamp(0.0, math.max(0.0, size.width - w)).toDouble();
    final top = p.top - 4;
    final box = RRect.fromRectAndRadius(Rect.fromLTWH(left, top, w, h), const Radius.circular(10));
    canvas.drawShadow(Path()..addRRect(box), Colors.black, 3, false);
    canvas.drawRRect(box, Paint()..color = colors.tipBg);
    var y = top + padV;
    title.paint(canvas, Offset(left + padH, y));
    y += title.height + rowGap;
    for (final r in rows) {
      var dx = left + padH;
      if (r.dot != null) {
        canvas.drawCircle(Offset(dx + 4, y + r.tp.height / 2), 4, Paint()..color = r.dot!);
        dx += dotW;
      }
      r.tp.paint(canvas, Offset(dx, y));
      y += r.tp.height + rowGap;
    }
  }

  @override
  bool shouldRepaint(GraphPainter old) =>
      old.t != t || old.selected != selected || old.spec != spec || old.colors.tipBg != colors.tipBg;
}
