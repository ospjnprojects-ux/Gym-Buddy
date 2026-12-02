/// ADDENDUM G1-C: the composition pie (a donut) in pure CustomPaint. Slices
/// are the share of energy from protein, carbs and fat (4 / 4 / 9 kcal per g);
/// the middle shows the logged kcal. Colours are never the only cue: the
/// legend repeats every slice in words and the whole chart has one spoken label.
library;

import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'nutrition_math.dart';

/// Macro colours, tuned for contrast on light and dark surfaces.
class MacroColors {
  const MacroColors(this.protein, this.carbs, this.fat, this.track);
  final Color protein, carbs, fat, track;

  static MacroColors of(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    final cs = Theme.of(context).colorScheme;
    return dark
        ? MacroColors(const Color(0xFF9C8FFF), const Color(0xFFFFB547), const Color(0xFF3FD0A0), cs.surfaceContainerHighest)
        : MacroColors(const Color(0xFF5B4BFF), const Color(0xFFE08A00), const Color(0xFF138A65), cs.surfaceContainerHighest);
  }
}

/// "Composition by energy: protein 25 percent, carbs 50 percent, fat 25 percent."
String compositionLabel(EnergyShares? s, double kcal) {
  if (s == null) return 'Composition by energy: no protein, carbs or fat recorded. ${kcal.round()} kcal logged.';
  final p = s.percents;
  return 'Composition by energy: protein ${p[0]} percent, carbs ${p[1]} percent, fat ${p[2]} percent. '
      '${kcal.round()} kcal logged.';
}

class CompositionPie extends StatelessWidget {
  const CompositionPie({super.key, required this.shares, required this.kcal, this.size = 120, this.caption = 'kcal'});

  final EnergyShares? shares;
  final double kcal;
  final double size;
  final String caption;

  @override
  Widget build(BuildContext context) {
    final c = MacroColors.of(context);
    final t = Theme.of(context).textTheme;
    final cs = Theme.of(context).colorScheme;
    return Semantics(
      container: true,
      label: compositionLabel(shares, kcal),
      image: true,
      excludeSemantics: true,
      child: SizedBox.square(
        dimension: size,
        child: CustomPaint(
          painter: PiePainter(shares, c),
          child: Center(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  '${kcal.round()}',
                  style: t.headlineSmall?.copyWith(fontWeight: FontWeight.w800, color: cs.onSurface, height: 1.1),
                ),
                Text(caption, style: t.labelMedium?.copyWith(color: cs.onSurfaceVariant)),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class PiePainter extends CustomPainter {
  PiePainter(this.shares, this.colors);
  final EnergyShares? shares;
  final MacroColors colors;

  @override
  void paint(Canvas canvas, Size size) {
    final stroke = size.shortestSide * 0.16;
    final rect = Offset(stroke / 2, stroke / 2) & Size(size.width - stroke, size.height - stroke);
    final track = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = stroke
      ..color = colors.track;
    canvas.drawArc(rect, 0, math.pi * 2, false, track);
    final s = shares;
    if (s == null || s.total <= 0) return;
    final parts = [(s.protein, colors.protein), (s.carbs, colors.carbs), (s.fat, colors.fat)]
        .where((p) => p.$1 > 0)
        .toList();
    // A small gap between slices (none for a single full ring).
    final gap = parts.length > 1 ? 0.035 : 0.0;
    var start = -math.pi / 2;
    for (final (frac, color) in parts) {
      final sweep = frac * math.pi * 2;
      final paint = Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = stroke
        ..strokeCap = StrokeCap.butt
        ..color = color;
      final draw = math.max(0.0, sweep - gap);
      if (draw > 0) canvas.drawArc(rect, start + gap / 2, draw, false, paint);
      start += sweep;
    }
  }

  @override
  bool shouldRepaint(PiePainter old) =>
      old.colors.protein != colors.protein ||
      old.colors.track != colors.track ||
      old.shares?.proteinKcal != shares?.proteinKcal ||
      old.shares?.carbsKcal != shares?.carbsKcal ||
      old.shares?.fatKcal != shares?.fatKcal;
}

/// Seven small kcal bars (week view), today's / the chosen day's bar stronger.
class WeekBars extends StatelessWidget {
  const WeekBars({super.key, required this.kcal, required this.labels, this.highlight, this.goal = 0, this.height = 72});

  final List<double> kcal;
  final List<String> labels;
  final int? highlight;
  final int goal;
  final double height;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final c = MacroColors.of(context);
    final t = Theme.of(context).textTheme;
    return Semantics(
      container: true,
      label: 'Calories per day: ${[for (var i = 0; i < kcal.length; i++) '${labels[i]} ${kcal[i].round()}'].join(', ')}',
      excludeSemantics: true,
      child: Column(
        children: [
          SizedBox(
            height: height,
            width: double.infinity,
            child: CustomPaint(painter: _WeekBarsPainter(kcal, highlight, goal, c.protein, c.track, cs.outline)),
          ),
          const SizedBox(height: 4),
          Row(
            children: [
              for (var i = 0; i < labels.length; i++)
                Expanded(
                  child: Text(
                    labels[i],
                    textAlign: TextAlign.center,
                    style: t.labelSmall?.copyWith(
                      color: i == highlight ? cs.onSurface : cs.onSurfaceVariant,
                      fontWeight: i == highlight ? FontWeight.w700 : FontWeight.w400,
                    ),
                  ),
                ),
            ],
          ),
        ],
      ),
    );
  }
}

class _WeekBarsPainter extends CustomPainter {
  _WeekBarsPainter(this.kcal, this.highlight, this.goal, this.color, this.track, this.line);
  final List<double> kcal;
  final int? highlight;
  final int goal;
  final Color color, track, line;

  @override
  void paint(Canvas canvas, Size size) {
    if (kcal.isEmpty) return;
    final top = [...kcal, goal.toDouble()].reduce(math.max);
    final slot = size.width / kcal.length;
    final w = math.min(22.0, slot * 0.5);
    for (var i = 0; i < kcal.length; i++) {
      final cx = slot * i + slot / 2;
      final bg = RRect.fromRectAndRadius(Rect.fromLTWH(cx - w / 2, 0, w, size.height), Radius.circular(w / 2));
      canvas.drawRRect(bg, Paint()..color = track);
      if (top <= 0 || kcal[i] <= 0) continue;
      final h = math.max(w, size.height * (kcal[i] / top));
      final r = RRect.fromRectAndRadius(Rect.fromLTWH(cx - w / 2, size.height - h, w, h), Radius.circular(w / 2));
      canvas.drawRRect(r, Paint()..color = i == highlight || highlight == null ? color : color.withValues(alpha: 0.55));
    }
    if (goal > 0 && top > 0) {
      final y = size.height - size.height * (goal / top);
      final p = Paint()
        ..color = line
        ..strokeWidth = 1;
      for (var x = 0.0; x < size.width; x += 8) {
        canvas.drawLine(Offset(x, y), Offset(math.min(x + 4, size.width), y), p);
      }
    }
  }

  @override
  bool shouldRepaint(_WeekBarsPainter old) =>
      old.kcal.join(',') != kcal.join(',') || old.highlight != highlight || old.goal != goal || old.color != color;
}
