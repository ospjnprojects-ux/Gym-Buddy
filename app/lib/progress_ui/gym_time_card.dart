/// GYM TIME graph (0.11.0, ADDENDUM V): how close each workout started to the
/// user's target time. One bar per scored workout around the TARGET line
/// (late above, early below; on time in brand violet, late warm, early cool),
/// the SCORE (0..100) as a smooth line over the same slots, the learned
/// "usual" start as a dashed marker, the weekly and all-time average scores.
/// Touch to scrub. Sized by its amount of data like every Progress graph.
library;

import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../progress/chart_math.dart';
import '../progress/progress_model.dart' show GymTimeData;
import '../progress/richness.dart';
import '../reminders/gym_score.dart';
import '../reminders/time_math.dart' as tm;
import '../theme.dart';
import 'graph_card.dart';
import 'graph_chart.dart' show GraphColors, GraphPainter;

/// At most this many (the most recent) workouts are drawn.
const gymTimeMaxBars = 40;

/// Late starts (above the target line).
const gymLateColor = Color(0xFFF07B3F);

/// Early starts (below the target line).
const gymEarlyColor = Color(0xFF2FA4D8);

/// Graph height from the number of scored workouts, capped by the section's
/// [emphasis] (a richer section above stays bigger).
double gymChartHeight(int count, [double emphasis = 1]) => emphasisSize(
  math.min(richness(count, full: 30), emphasis),
  compact: 150,
  large: 250,
);

Color gymBarColor(DeviationEntry e) => switch (e.band) {
  ScoreBand.onTime => brandViolet,
  ScoreBand.close => (e.deviationMin > 0 ? gymLateColor : gymEarlyColor).withValues(alpha: 0.72),
  ScoreBand.late => gymLateColor,
  ScoreBand.early => gymEarlyColor,
};

const _days = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];

/// "Tue 6 Oct".
String gymDayText(DateTime t) {
  final l = t.toLocal();
  return '${_days[l.weekday - 1]} ${l.day} ${shortMonths[l.month - 1]}';
}

String _avg(double? v) => v == null ? '-' : '${v.round()}';

class GymTimeCard extends StatelessWidget {
  const GymTimeCard({super.key, required this.data, this.emphasis = 0.5, this.initialSelected});

  final GymTimeData data;

  /// Section richness 0..1 (card frame, graph height).
  final double emphasis;

  /// Preselected slot (goldens of the tooltip).
  final int? initialSelected;

  @override
  Widget build(BuildContext context) {
    final r = data.report;
    return GraphCard(
      key: const ValueKey('graph-gym-time'),
      icon: Icons.alarm_on_rounded,
      title: 'Gym time',
      emphasis: emphasis,
      trailing: r.isEmpty ? null : _ScoreBadge(score: r.weeklyAverage ?? r.allTimeAverage),
      child: r.isEmpty
          ? GraphEmpty(
              Icons.alarm_add_rounded,
              data.hasTarget
                  ? 'Your score appears after a workout on a target day'
                  : 'Set a target gym time to see your score',
              key: const ValueKey('gym-time-empty'),
            )
          : Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    _Stat(key: const ValueKey('gym-week'), label: 'This week', value: _avg(r.weeklyAverage)),
                    const SizedBox(width: 18),
                    _Stat(key: const ValueKey('gym-all'), label: 'All time', value: _avg(r.allTimeAverage)),
                    const Spacer(),
                    if (data.targetMinutes != null)
                      _Stat(label: 'Target', value: tm.minutesText(data.targetMinutes!), small: true),
                    if (data.learnedMinutes != null) ...[
                      const SizedBox(width: 14),
                      _Stat(label: 'Usual', value: tm.minutesText(data.learnedMinutes!), small: true),
                    ],
                  ],
                ),
                const SizedBox(height: 10),
                GymTimeChart(
                  key: const ValueKey('chart-gym-time'),
                  data: data,
                  height: gymChartHeight(r.entries.length, emphasis),
                  initialSelected: initialSelected,
                ),
                const SizedBox(height: 8),
                const ColorKey([
                  (color: gymLateColor, label: 'late'),
                  (color: brandViolet, label: 'on time'),
                  (color: gymEarlyColor, label: 'early'),
                ]),
              ],
            ),
    );
  }
}

class _ScoreBadge extends StatelessWidget {
  const _ScoreBadge({required this.score});
  final double? score;

  @override
  Widget build(BuildContext context) => Container(
    key: const ValueKey('gym-score-badge'),
    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
    decoration: BoxDecoration(gradient: brandGradient, borderRadius: BorderRadius.circular(14)),
    child: Text(
      score == null ? '-' : '${score!.round()}',
      style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w900, fontSize: 15),
    ),
  );
}

class _Stat extends StatelessWidget {
  const _Stat({super.key, required this.label, required this.value, this.small = false});
  final String label, value;
  final bool small;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          value,
          style: TextStyle(
            fontSize: small ? 15 : 24,
            fontWeight: FontWeight.w900,
            height: 1.1,
            color: small ? scheme.onSurfaceVariant : scheme.onSurface,
          ),
        ),
        Text(label, style: TextStyle(fontSize: 11, color: scheme.onSurfaceVariant)),
      ],
    );
  }
}

/// The interactive chart (bars around the target line + the score line).
class GymTimeChart extends StatefulWidget {
  const GymTimeChart({super.key, required this.data, this.height = 180, this.initialSelected});
  final GymTimeData data;
  final double height;
  final int? initialSelected;

  @override
  State<GymTimeChart> createState() => GymTimeChartState();
}

class GymTimeChartState extends State<GymTimeChart> with SingleTickerProviderStateMixin {
  late final AnimationController _anim = AnimationController(vsync: this, duration: const Duration(milliseconds: 560))
    ..forward();
  late int? _selected = widget.initialSelected;

  int? get selected => _selected;

  List<DeviationEntry> get _entries {
    final e = widget.data.report.entries;
    return e.length <= gymTimeMaxBars ? e : e.sublist(e.length - gymTimeMaxBars);
  }

  @override
  void dispose() {
    _anim.dispose();
    super.dispose();
  }

  void _select(Offset local, double width, {bool toggle = false}) {
    final n = _entries.length;
    final i = slotAt(local.dx, width - GraphPainter.rightInset, n);
    final next = i < 0 || (toggle && i == _selected) ? null : i;
    if (next != _selected) setState(() => _selected = next);
  }

  @override
  Widget build(BuildContext context) {
    final entries = _entries;
    final colors = GraphColors.of(context);
    final base = Theme.of(context).textTheme.labelSmall ?? const TextStyle(fontSize: 11);
    final reduce = MediaQuery.maybeDisableAnimationsOf(context) ?? false;
    final sel = _selected != null && _selected! < entries.length ? _selected : null;
    final r = widget.data.report;
    return Semantics(
      container: true,
      label:
          'Gym time graph. ${r.entries.length} workouts with a target, '
          'weekly score ${_avg(r.weeklyAverage)}, all-time score ${_avg(r.allTimeAverage)}',
      value: sel == null ? null : tipLines(entries[sel]).join(', '),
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
                  painter: GymTimePainter(
                    entries: entries,
                    learnedDeviation: _learnedDev(),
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

  /// The learned usual start relative to the target (minutes), if both exist.
  int? _learnedDev() {
    final d = widget.data;
    if (d.learnedMinutes == null || d.targetMinutes == null) return null;
    return tm.circularDiff(d.learnedMinutes!, d.targetMinutes!);
  }
}

/// The tooltip text of one workout.
List<String> tipLines(DeviationEntry e) => [
  '${e.source == ActualSource.arrival ? 'Arrived' : 'Started'} ${tm.hhmm(e.actual)}, target ${tm.minutesText(e.targetMinutes)}',
  '${deviationText(e.deviationMin)}, ${e.band.label}',
  'Score ${e.score}',
];

/// Paints the gym-time graph. Public for tests.
class GymTimePainter extends CustomPainter {
  GymTimePainter({
    required this.entries,
    required this.colors,
    required this.text,
    required this.t,
    this.learnedDeviation,
    this.selected,
  });

  final List<DeviationEntry> entries;
  final GraphColors colors;
  final TextStyle text;
  final double t;
  final int? learnedDeviation;
  final int? selected;

  static const _top = 12.0, _bottom = 20.0;

  /// Deviation range +-[range] minutes (15-minute steps, at least 30).
  late final double range = () {
    var m = 15;
    for (final e in entries) {
      m = math.max(m, e.deviationMin.abs());
    }
    if (learnedDeviation != null) m = math.max(m, learnedDeviation!.abs());
    return math.max(30.0, (m * 1.15 / 15).ceil() * 15.0);
  }();

  /// The whole drawing area (labels sit right of it and below it).
  Rect _plot(Size s) => Rect.fromLTRB(0, _top, s.width - GraphPainter.rightInset, s.height - _bottom);

  /// Share of the plot height for the score line (top band).
  static const scoreShare = 0.34;
  static const _bandGap = 12.0;

  /// The score band (0 at its bottom, 100 at its top).
  Rect scoreBand(Rect p) => Rect.fromLTRB(p.left, p.top, p.right, p.top + p.height * scoreShare);

  /// The deviation band: the target line in the middle, late up, early down.
  Rect devBand(Rect p) => Rect.fromLTRB(p.left, p.top + p.height * scoreShare + _bandGap, p.right, p.bottom);

  double _y(Rect p, double dev) {
    final b = devBand(p);
    return b.center.dy - (dev / range).clamp(-1.0, 1.0) * b.height / 2;
  }

  double _scoreY(Rect p, int score) {
    final b = scoreBand(p);
    return b.bottom - score.clamp(0, 100) / 100 * b.height;
  }

  TextPainter _tp(String s, TextStyle st) =>
      TextPainter(text: TextSpan(text: s, style: st), textDirection: TextDirection.ltr, maxLines: 1)..layout();

  @override
  void paint(Canvas canvas, Size size) {
    final n = entries.length;
    if (n == 0) return;
    final p = _plot(size);
    final label = text.copyWith(color: colors.label, fontSize: 10, height: 1);

    // Faint range lines + labels on the right.
    final grid = Paint()
      ..color = colors.grid
      ..strokeWidth = 1;
    for (final v in [range, -range]) {
      final y = _y(p, v);
      _dash(canvas, Offset(p.left, y), Offset(p.right, y), grid, dash: 2, gap: 4);
      final tp = _tp('${v > 0 ? '+' : '-'}${range.round()}m', label);
      tp.paint(canvas, Offset(p.right + 6, y - tp.height / 2));
    }
    // The score band: a faint 100 line, its label.
    final sb = scoreBand(p);
    _dash(canvas, Offset(sb.left, sb.top), Offset(sb.right, sb.top), grid, dash: 2, gap: 4);
    final s100 = _tp('100', label);
    s100.paint(canvas, Offset(p.right + 6, sb.top - s100.height / 2));
    final sLab = _tp('score', label);
    sLab.paint(canvas, Offset(p.right + 6, sb.bottom - sLab.height));

    // Bars from the target line: late up, early down.
    final mid = devBand(p).center.dy;
    final slot = p.width / n;
    final bw = math.min(slot * (n > 30 ? 0.78 : 0.6), 22.0).clamp(1.5, 22.0);
    for (var i = 0; i < n; i++) {
      final e = entries[i];
      final k = ((t - 0.3 * i / math.max(1, n - 1)) / 0.7).clamp(0.0, 1.0);
      final cx = slotCenter(i, p.width, n);
      var y = mid + (_y(p, e.deviationMin.toDouble()) - mid) * k;
      if ((y - mid).abs() < 2) y = mid + (e.deviationMin >= 0 ? -2 : 2); // on target: a visible sliver
      final rect = Rect.fromLTRB(cx - bw / 2, math.min(y, mid), cx + bw / 2, math.max(y, mid));
      final rad = Radius.circular(math.min(6, bw / 2));
      final rr = e.deviationMin >= 0
          ? RRect.fromRectAndCorners(rect, topLeft: rad, topRight: rad)
          : RRect.fromRectAndCorners(rect, bottomLeft: rad, bottomRight: rad);
      final c = gymBarColor(e);
      final dim = selected != null && selected != i;
      canvas.drawRRect(rr, Paint()..color = dim ? c.withValues(alpha: c.a * 0.35) : c);
    }

    // The target line (the zero) and the learned "usual" marker.
    final fade = ((t - 0.4) / 0.6).clamp(0.0, 1.0);
    _ref(canvas, p, 0, colors.average, 'target', fade, solid: true);
    final ld = learnedDeviation;
    if (ld != null && ld.abs() >= 3) {
      // Labels never sit on top of each other: "usual" moves away from "target".
      final dy = _y(p, ld.toDouble()) - mid;
      final shift = dy.abs() >= 12 ? 0.0 : (dy < 0 ? -(12 - dy.abs()) : 12 - dy.abs());
      _ref(canvas, p, ld.toDouble(), colors.goal, 'usual', fade, labelShift: shift);
    }

    // The score line (0 at the bottom, 100 at the top).
    final pts = [for (var i = 0; i < n; i++) Offset(slotCenter(i, p.width, n), _scoreY(p, entries[i].score))];
    canvas.save();
    canvas.clipRect(Rect.fromLTRB(-4, 0, p.left + (p.width + 8) * t, size.height));
    final stroke = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2.4
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round
      ..shader = brandGradient.createShader(sb);
    if (pts.length > 1) {
      final path = GraphPainter.smoothPath(pts);
      // A soft area under the score line inside its band.
      final area = Path.from(path)
        ..lineTo(pts.last.dx, sb.bottom)
        ..lineTo(pts.first.dx, sb.bottom)
        ..close();
      canvas.save();
      canvas.clipRect(sb.inflate(2));
      canvas.drawPath(
        area,
        Paint()
          ..shader = LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [brandPurple.withValues(alpha: 0.22), brandBlue.withValues(alpha: 0.0)],
          ).createShader(sb),
      );
      canvas.restore();
      canvas.drawPath(path, stroke);
    }
    final dots = n <= 24;
    for (var i = 0; i < n; i++) {
      final last = i == n - 1;
      if (!dots && !last) continue;
      final r = last ? 4.0 : 2.6;
      canvas.drawCircle(pts[i], r + 1.6, Paint()..color = colors.surface);
      canvas.drawCircle(pts[i], r, Paint()..color = brandPurple);
    }
    canvas.restore();
    if (fade > 0) {
      final last = pts.last;
      final tp = _tp('${entries.last.score}', text.copyWith(color: brandViolet, fontSize: 10.5, fontWeight: FontWeight.w900, height: 1));
      final x = (last.dx - tp.width / 2).clamp(0.0, p.right - tp.width);
      final y = last.dy - tp.height - 7 < p.top - 6 ? last.dy + 7 : last.dy - tp.height - 7;
      tp.paint(canvas, Offset(x, y));
    }

    // First / last date.
    final a = _tp(gymDayText(entries.first.actual), label);
    a.paint(canvas, Offset(0, p.bottom + 6));
    if (n > 1) {
      final b = _tp(gymDayText(entries.last.actual), label);
      final bx = p.right - b.width;
      if (bx > a.width + 8) b.paint(canvas, Offset(bx, p.bottom + 6));
    }

    if (selected != null && selected! < n) _tooltip(canvas, size, p, selected!);
  }

  void _ref(Canvas canvas, Rect p, double v, Color c, String label, double fade, {bool solid = false, double labelShift = 0}) {
    if (fade <= 0) return;
    final line = _y(p, v);
    final paint = Paint()
      ..color = c.withValues(alpha: c.a * fade)
      ..strokeWidth = solid ? 1.4 : 1.6;
    if (solid) {
      canvas.drawLine(Offset(p.left, line), Offset(p.right, line), paint);
    } else {
      _dash(canvas, Offset(p.left, line), Offset(p.right, line), paint, dash: 6, gap: 4);
    }
    final y = line + labelShift;
    final tp = _tp(label, text.copyWith(fontSize: 9.5, fontWeight: FontWeight.w700, height: 1, color: c.withValues(alpha: c.a * fade)));
    final bg = RRect.fromRectAndRadius(
      Rect.fromLTWH(p.right + 2, y - tp.height / 2 - 2, tp.width + 6, tp.height + 4),
      const Radius.circular(4),
    );
    canvas.drawRRect(bg, Paint()..color = colors.surface.withValues(alpha: 0.92 * fade));
    tp.paint(canvas, Offset(p.right + 5, y - tp.height / 2));
  }

  void _tooltip(Canvas canvas, Size size, Rect p, int i) {
    final e = entries[i];
    final x = slotCenter(i, p.width, entries.length);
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
    final title = _tp(gymDayText(e.actual), text.copyWith(color: colors.tipFg, fontWeight: FontWeight.w800, fontSize: 12, height: 1.2));
    final rows = [
      for (final l in tipLines(e)) _tp(l, text.copyWith(color: colors.tipFg, fontSize: 12, fontWeight: FontWeight.w500, height: 1.2)),
    ];
    const padH = 10.0, padV = 7.0, gap = 3.0;
    var w = title.width, h = title.height;
    for (final r in rows) {
      w = math.max(w, r.width + 14);
      h += r.height + gap;
    }
    w += padH * 2;
    h += padV * 2;
    final side = x < p.width / 2 ? x + 12 : x - w - 12;
    final left = side.clamp(0.0, math.max(0.0, size.width - w)).toDouble();
    final box = RRect.fromRectAndRadius(Rect.fromLTWH(left, p.top - 4, w, h), const Radius.circular(10));
    canvas.drawShadow(Path()..addRRect(box), Colors.black, 3, false);
    canvas.drawRRect(box, Paint()..color = colors.tipBg);
    var y = p.top - 4 + padV;
    title.paint(canvas, Offset(left + padH, y));
    y += title.height + gap;
    final dotColors = [null, gymBarColor(e), brandViolet];
    for (var k = 0; k < rows.length; k++) {
      final dot = dotColors[k];
      if (dot != null) canvas.drawCircle(Offset(left + padH + 4, y + rows[k].height / 2), 4, Paint()..color = dot);
      rows[k].paint(canvas, Offset(left + padH + 14, y));
      y += rows[k].height + gap;
    }
  }

  static void _dash(Canvas canvas, Offset a, Offset b, Paint paint, {double dash = 5, double gap = 4}) {
    final len = (b - a).distance;
    if (len <= 0) return;
    final dir = (b - a) / len;
    for (var s = 0.0; s < len; s += dash + gap) {
      canvas.drawLine(a + dir * s, a + dir * math.min(s + dash, len), paint);
    }
  }

  @override
  bool shouldRepaint(GymTimePainter old) =>
      old.t != t || old.selected != selected || old.entries != entries || old.colors.tipBg != colors.tipBg;
}
