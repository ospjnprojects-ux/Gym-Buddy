/// BODY WEIGHT and NUTRITION graphs (ADDENDUM R items 3 and 4).
library;

import 'package:flutter/material.dart';

import '../progress/body_data.dart';
import '../progress/chart_math.dart';
import '../progress/richness.dart' show emphasisSize;
import '../theme.dart';
import '../units.dart';
import 'graph_card.dart';
import 'graph_chart.dart';

// ------------------------------------------------------------ body weight

class BodyWeightCard extends StatelessWidget {
  const BodyWeightCard({super.key, required this.points, this.emphasis = 0.5});
  final List<WeightPoint> points;

  /// Section richness 0..1: card frame and graph height.
  final double emphasis;

  @override
  Widget build(BuildContext context) => ValueListenableBuilder<WeightUnit>(
    valueListenable: UnitSetting.unit,
    builder: (context, u, _) {
      final t = Theme.of(context).textTheme;
      final v = [for (final p in points) u == WeightUnit.kg ? p.kg : kgToLb(p.kg)];
      String w(double x) => '${x.toStringAsFixed(1)} ${unitLabel(u)}';
      final last = v.isEmpty ? null : v.last;
      final diff = v.length < 2 ? null : v.last - v.first;
      return GraphCard(
        key: const ValueKey('graph-weight'),
        icon: Icons.monitor_weight_outlined,
        title: 'Body weight',
        emphasis: emphasis,
        trailing: last == null
            ? null
            : Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (diff != null && diff.abs() >= 0.05)
                    Padding(
                      padding: const EdgeInsets.only(right: 8),
                      child: Text(
                        '${diff > 0 ? '+' : '-'}${diff.abs().toStringAsFixed(1)}',
                        style: t.labelMedium?.copyWith(color: Theme.of(context).colorScheme.onSurfaceVariant, fontWeight: FontWeight.w700),
                      ),
                    ),
                  Text(w(last), style: t.titleMedium?.copyWith(fontWeight: FontWeight.w900)),
                ],
              ),
        child: points.isEmpty
            ? const GraphEmpty(Icons.monitor_weight_outlined, 'Add your weight in a check-in')
            : GraphChart(
                key: const ValueKey('chart-weight'),
                animationKey: u,
                height: emphasisSize(emphasis, compact: 100, large: 230),
                spec: GraphSpec(
                  mode: GraphMode.line,
                  count: points.length,
                  values: v,
                  range: paddedRange(v, minSpan: u == WeightUnit.kg ? 2 : 4),
                  yLabel: (x) => compactNumber(x),
                  xLabel: (i) => shortDate(points[i].date),
                  semantics:
                      'Body weight graph, ${points.length} check-in${points.length == 1 ? '' : 's'}, '
                      'latest ${w(last!)}${diff == null ? '' : ', ${diff >= 0 ? 'up' : 'down'} ${diff.abs().toStringAsFixed(1)} ${unitLabel(u)} since the first'}',
                  tipTitle: (i) => shortDate(points[i].date),
                  tipRows: (i) => [(color: brandViolet, text: w(v[i]))],
                ),
              ),
      );
    },
  );
}

// -------------------------------------------------------------- nutrition

/// Macro colours (protein, carbs, fat): blue, violet, warm pink - readable
/// on both themes, distinct from the purple-blue calories.
const macroColors = [Color(0xFF2F8FE8), Color(0xFF8E6CF5), Color(0xFFE5679B)];
const macroNames = ['Protein', 'Carbs', 'Fat'];

class NutritionCard extends StatefulWidget {
  const NutritionCard({
    super.key,
    required this.week,
    required this.month,
    this.goal = 0,
    this.initialRange = NutritionRange.week,
    this.emphasis = 0.5,
  });

  final List<NutritionDay> week, month;
  final int goal;
  final NutritionRange initialRange;

  /// Section richness 0..1: card frame and graph heights.
  final double emphasis;

  @override
  State<NutritionCard> createState() => _NutritionCardState();
}

class _NutritionCardState extends State<NutritionCard> {
  late NutritionRange _range = widget.initialRange;

  @override
  Widget build(BuildContext context) {
    final days = _range == NutritionRange.week ? widget.week : widget.month;
    final any = days.any((d) => d.count > 0);
    final avg = averageKcal(days);
    final goal = widget.goal > 0 ? widget.goal.toDouble() : null;
    final dark = Theme.of(context).brightness == Brightness.dark;
    String xl(int i) => _range == NutritionRange.week
        ? const ['M', 'T', 'W', 'T', 'F', 'S', 'S'][days[i].day.weekday - 1]
        : shortDate(days[i].date);
    final hasMacros = days.any((d) => d.macros > 0);
    return GraphCard(
      key: const ValueKey('graph-nutrition'),
      icon: Icons.restaurant_outlined,
      title: 'Nutrition',
      emphasis: widget.emphasis,
      trailing: MiniToggle<NutritionRange>(
        values: NutritionRange.values,
        value: _range,
        label: (r) => r == NutritionRange.week ? 'Week' : 'Month',
        onChanged: (r) => setState(() => _range = r),
      ),
      child: !any
          ? const GraphEmpty(Icons.restaurant_outlined, 'Log food in Diet to see it here')
          : Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                GraphChart(
                  key: const ValueKey('chart-kcal'),
                  animationKey: 'kcal/${_range.name}',
                  height: emphasisSize(widget.emphasis, compact: 100, large: 220),
                  spec: GraphSpec(
                    mode: GraphMode.bars,
                    count: days.length,
                    values: [for (final d in days) d.count == 0 ? null : d.kcal],
                    gradient: true,
                    goal: goal,
                    overGoal: dark ? const Color(0xFFFFB74D) : const Color(0xFFF29A1F),
                    dimEmpty: true,
                    xLabel: xl,
                    semantics:
                        'Calories per day, last ${days.length} days, average ${avg.round()} kcal'
                        '${goal == null ? '' : ', goal ${goal.round()} kcal, ${days.where((d) => d.count > 0 && d.kcal > goal).length} days over'}',
                    tipTitle: (i) => shortDate(days[i].date),
                    tipRows: (i) => [
                      (color: brandViolet, text: '${days[i].kcal.round()} kcal'),
                      if (goal != null) (color: null, text: 'goal ${goal.round()}'),
                    ],
                  ),
                ),
                if (hasMacros) ...[
                  const SizedBox(height: 14),
                  GraphChart(
                    key: const ValueKey('chart-macros'),
                    animationKey: 'macros/${_range.name}',
                    height: emphasisSize(widget.emphasis, compact: 80, large: 150),
                    spec: GraphSpec(
                      mode: GraphMode.stacked,
                      count: days.length,
                      stacks: [
                        for (final d in days) [d.protein, d.carbs, d.fat],
                      ],
                      stackColors: macroColors,
                      dimEmpty: true,
                      yLabel: (v) => '${compactNumber(v)}g',
                      xLabel: xl,
                      semantics:
                          'Macros per day in grams. Average protein ${_avg(days, (d) => d.protein)} g, '
                          'carbs ${_avg(days, (d) => d.carbs)} g, fat ${_avg(days, (d) => d.fat)} g',
                      tipTitle: (i) => shortDate(days[i].date),
                      tipRows: (i) => [
                        (color: macroColors[0], text: 'P ${days[i].protein.round()} g'),
                        (color: macroColors[1], text: 'C ${days[i].carbs.round()} g'),
                        (color: macroColors[2], text: 'F ${days[i].fat.round()} g'),
                      ],
                    ),
                  ),
                  const SizedBox(height: 8),
                  ColorKey([for (var i = 0; i < 3; i++) (color: macroColors[i], label: macroNames[i])]),
                ],
              ],
            ),
    );
  }

  static int _avg(List<NutritionDay> days, double Function(NutritionDay) f) {
    final l = days.where((d) => d.count > 0).toList();
    return l.isEmpty ? 0 : (l.fold(0.0, (a, d) => a + f(d)) / l.length).round();
  }
}
