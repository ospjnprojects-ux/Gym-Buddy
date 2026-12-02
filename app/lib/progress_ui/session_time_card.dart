/// SESSION TIME graph (ADDENDUM R item 2): chips pick a session (default
/// the most recent; 'All' overlays every session as coloured lines); X = the
/// occurrence number 1..n of that session, Y = minutes, in the session's
/// colour with a dashed average; touch to scrub.
library;

import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../h_chips.dart';
import '../progress/chart_math.dart';
import '../progress/richness.dart';
import '../progress/session_time_data.dart';
import 'graph_card.dart';
import 'graph_chart.dart';

/// Above this many occurrences a session draws as a line instead of bars.
const barLimit = 36;

/// 'All' shows at most this many sessions (the richest).
const allLimit = 8;

/// Graph height grows with the session's data: a handful of workouts is a
/// compact strip, a long history a tall graph; never taller than the
/// section's own [emphasis] allows (a richer section above stays bigger).
double sessionChartHeight(int workouts, [double emphasis = 1]) => emphasisSize(
  math.min(richness(workouts, full: 30), emphasis),
  compact: 110,
  large: 240,
);

class SessionTimeCard extends StatefulWidget {
  const SessionTimeCard({super.key, required this.series, this.initialKey, this.emphasis = 0.5});

  /// Ranked by data (most workouts first): the first is the default.
  final List<SessionSeries> series;

  /// Section richness 0..1 (card frame).
  final double emphasis;

  /// Preselected chip (tests / goldens); '*' = All.
  final String? initialKey;

  static const allKey = '*';

  @override
  State<SessionTimeCard> createState() => _SessionTimeCardState();
}

class _SessionTimeCardState extends State<SessionTimeCard> {
  late String? _key = widget.initialKey;

  SessionSeries? get _current {
    if (widget.series.isEmpty) return null;
    return widget.series.where((s) => s.key == _key).firstOrNull ?? widget.series.first;
  }

  bool get _all => _key == SessionTimeCard.allKey && widget.series.length > 1;

  @override
  Widget build(BuildContext context) {
    final s = widget.series;
    return GraphCard(
      key: const ValueKey('graph-session-time'),
      icon: Icons.timer_outlined,
      title: 'Session time',
      emphasis: widget.emphasis,
      child: s.isEmpty
          ? const GraphEmpty(Icons.timer_outlined, 'Finish a workout to see its time')
          : Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                HChips(
                  children: [
                    if (s.length > 1)
                      DotChip(
                        key: const ValueKey('session-chip-all'),
                        label: 'All',
                        icon: Icons.stacked_line_chart,
                        selected: _all,
                        onTap: () => setState(() => _key = SessionTimeCard.allKey),
                      ),
                    for (final x in s)
                      () {
                        final sel = !_all && x.key == _current!.key;
                        final chip = DotChip(
                          key: ValueKey('session-chip-${x.key}'),
                          label: x.name,
                          color: graphColor(x.color),
                          count: x.points.length,
                          selected: sel,
                          onTap: () => setState(() => _key = x.key),
                        );
                        return sel ? RevealOnce(child: chip) : chip;
                      }(),
                  ],
                ),
                const SizedBox(height: 12),
                _all ? _allChart(s.take(allLimit).toList()) : _one(_current!),
              ],
            ),
    );
  }

  Widget _one(SessionSeries x) {
    final c = graphColor(x.color);
    final bars = x.points.length <= barLimit;
    return GraphChart(
      key: const ValueKey('chart-session'),
      animationKey: x.key,
      height: sessionChartHeight(x.points.length, widget.emphasis),
      spec: GraphSpec(
        mode: bars ? GraphMode.bars : GraphMode.line,
        count: x.points.length,
        values: x.minutes,
        color: c,
        colors: bars ? null : List.filled(x.points.length, c),
        average: x.average,
        yLabel: (v) => '${v.round()}m',
        semantics: 'Session time graph. ${x.summary}',
        tipTitle: (i) => '#${x.points[i].n}  ${shortDate(x.points[i].date)}',
        tipRows: (i) => [
          (color: c, text: minutesText(x.points[i].minutes)),
          (color: null, text: 'avg ${minutesText(x.average)}'),
        ],
      ),
    );
  }

  Widget _allChart(List<SessionSeries> l) {
    final n = l.fold(0, (a, s) => s.points.length > a ? s.points.length : a);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        GraphChart(
          key: const ValueKey('chart-session-all'),
          animationKey: SessionTimeCard.allKey,
          height: sessionChartHeight(n, widget.emphasis),
          spec: GraphSpec(
            mode: GraphMode.lines,
            count: n,
            // The richest session on top and thickest; thin ones fainter.
            lines: [
              for (final s in l.reversed)
                GraphLine(
                  s.minutes,
                  graphColor(s.color).withValues(alpha: 0.55 + 0.45 * richness(s.points.length, full: 30)),
                  width: 1.4 + 2.6 * richness(s.points.length, full: 30),
                ),
            ],
            yLabel: (v) => '${v.round()}m',
            semantics: 'Session time, all sessions. ${l.map((s) => s.summary).join('. ')}',
            tipTitle: (i) => '#${i + 1}',
            tipRows: (i) => [
              for (final s in l)
                if (i < s.points.length) (color: graphColor(s.color), text: '${s.name}  ${minutesText(s.points[i].minutes)}'),
            ],
          ),
        ),
        const SizedBox(height: 8),
        ColorKey([for (final s in l) (color: graphColor(s.color), label: s.name)]),
      ],
    );
  }
}
