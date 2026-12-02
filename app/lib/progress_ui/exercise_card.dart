/// EXERCISE graphs (ADDENDUM R item 3, data priority 0.9.2). X = session
/// number each time the exercise was done (1, 2, 3 ...); Y toggles top
/// weight / volume (strength), distance / pace / time (cardio) or hold time
/// (yoga). Every bar (or line segment) is tinted with the colour of the
/// SESSION it came from, with a small colour key. Weights show in the
/// Settings unit.
///
/// The section is ranked by how often each exercise was done: the richest
/// one is the large HERO card (search + chips with counts), exercises with a
/// fair amount of data get smaller standard cards, and the sparse ones (1-3
/// entries) are one-line sparkline rows under "Just getting started".
library;

import 'package:flutter/material.dart';

import '../cardio.dart' show formatPace, trimNum;
import '../h_chips.dart';
import '../progress/chart_math.dart';
import '../progress/exercise_data.dart';
import '../progress/richness.dart';
import '../theme.dart' show brandViolet;
import '../units.dart';
import 'graph_card.dart';
import 'graph_chart.dart';
import 'session_time_card.dart' show barLimit;

/// Short toggle label of a metric.
String metricLabel(ExerciseMetric m) => switch (m) {
  ExerciseMetric.topWeight => 'Top',
  ExerciseMetric.volume => 'Volume',
  ExerciseMetric.reps => 'Reps',
  ExerciseMetric.distance => 'Distance',
  ExerciseMetric.pace => 'Pace',
  ExerciseMetric.duration => 'Time',
  ExerciseMetric.hold => 'Hold',
};

IconData kindIcon(ExerciseKind k) => switch (k) {
  ExerciseKind.strength => Icons.fitness_center,
  ExerciseKind.cardio => Icons.directions_run,
  ExerciseKind.yoga => Icons.self_improvement,
};

/// A stored value of [m] in display units (kg -> the Settings unit).
double displayValue(ExerciseMetric m, double v, WeightUnit u) => switch (m) {
  ExerciseMetric.topWeight => displayWeight(v, u),
  ExerciseMetric.volume => u == WeightUnit.kg ? v : kgToLb(v),
  _ => v,
};

/// Tooltip / axis text of a display value.
String metricText(ExerciseMetric m, double v, WeightUnit u, {bool axis = false}) => switch (m) {
  ExerciseMetric.topWeight => axis ? trimNumber(v.roundToDouble()) : '${trimNumber(v)} ${unitLabel(u)}',
  ExerciseMetric.volume => axis ? compactNumber(v) : '${compactNumber(v)} ${unitLabel(u)}',
  ExerciseMetric.reps => axis ? '${v.round()}' : '${v.round()} reps',
  ExerciseMetric.distance => axis ? trimNum(v, 1) : '${trimNum(v)} km',
  ExerciseMetric.pace => axis ? clockText(v) : formatPace(v),
  ExerciseMetric.duration || ExerciseMetric.hold => clockText(v),
};

/// How much an exercise's data weighs (1 at 40 entries).
double exerciseRichness(ExerciseSeries s) => richness(s.points.length, full: 40);

/// The graph of one exercise and metric.
GraphSpec exerciseSpec(ExerciseSeries s, ExerciseMetric m, WeightUnit u) {
  final raw = s.valuesFor(m);
  final values = [for (final v in raw) v == null ? null : displayValue(m, v, u)];
  final colors = [for (final p in s.points) graphColor(p.session.color)];
  final bars = s.points.length <= barLimit;
  final best = s.best(m);
  final last = raw.lastWhere((v) => v != null, orElse: () => null);
  return GraphSpec(
    mode: bars ? GraphMode.bars : GraphMode.line,
    count: s.points.length,
    values: values,
    colors: colors,
    range: m == ExerciseMetric.topWeight || m == ExerciseMetric.pace ? floatingRange(values.nonNulls) : null,
    yLabel: (v) => metricText(m, v, u, axis: true),
    semantics:
        '${s.name}, ${metricLabel(m).toLowerCase()} over ${s.points.length} session${s.points.length == 1 ? '' : 's'}'
        '${best == null ? '' : ', best ${metricText(m, displayValue(m, best, u), u)}'}'
        '${last == null ? '' : ', last ${metricText(m, displayValue(m, last, u), u)}'}',
    tipTitle: (i) => 'Session ${s.points[i].n}  ${shortDate(s.points[i].date)}',
    tipRows: (i) => [
      (color: colors[i], text: values[i] == null ? '-' : metricText(m, values[i]!, u)),
      (color: null, text: s.points[i].session.name),
    ],
  );
}

/// The metric toggle of [s] (only when there is a choice).
Widget? _metricToggle(ExerciseSeries s, ExerciseMetric m, ValueChanged<ExerciseMetric> onChanged) =>
    s.metrics.length < 2
        ? null
        : MiniToggle<ExerciseMetric>(values: s.metrics, value: m, label: metricLabel, onChanged: onChanged);

// ------------------------------------------------------------------ hero

/// The HERO exercise card: search, chips (ranked, with counts) and a large
/// graph whose height follows the selected exercise's data.
class ExerciseCard extends StatefulWidget {
  const ExerciseCard({
    super.key,
    required this.series,
    this.initialKey,
    this.initialMetric,
    this.selectedKey,
    this.onSelected,
    this.emphasis = 0.9,
  });

  /// Ranked by data (most entries first).
  final List<ExerciseSeries> series;
  final String? initialKey;
  final ExerciseMetric? initialMetric;

  /// Controlled selection (the section selects from its rows); null = own.
  final String? selectedKey;
  final ValueChanged<String>? onSelected;
  final double emphasis;

  @override
  State<ExerciseCard> createState() => _ExerciseCardState();
}

class _ExerciseCardState extends State<ExerciseCard> {
  late String? _key = widget.initialKey;
  late ExerciseMetric? _metric = widget.initialMetric;
  final _search = TextEditingController();
  String _query = '';
  bool _searching = false;

  @override
  void didUpdateWidget(ExerciseCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.selectedKey != null && widget.selectedKey != oldWidget.selectedKey) _key = widget.selectedKey;
  }

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  ExerciseSeries? get _current {
    final k = _key ?? widget.selectedKey;
    return widget.series.where((s) => s.key == k).firstOrNull ?? widget.series.firstOrNull;
  }

  void _select(String k) {
    setState(() => _key = k);
    widget.onSelected?.call(k);
  }

  @override
  Widget build(BuildContext context) {
    final cur = _current;
    return GraphCard(
      key: const ValueKey('graph-exercise'),
      icon: Icons.fitness_center,
      title: 'Exercises',
      emphasis: widget.emphasis,
      trailing: widget.series.length > 3
          ? IconButton(
              key: const ValueKey('exercise-search-toggle'),
              tooltip: _searching ? 'Close search' : 'Search exercises',
              visualDensity: VisualDensity.compact,
              onPressed: () => setState(() {
                _searching = !_searching;
                if (!_searching) {
                  _search.clear();
                  _query = '';
                }
              }),
              icon: Icon(_searching ? Icons.close : Icons.search),
            )
          : null,
      child: cur == null
          ? const GraphEmpty(Icons.fitness_center, 'Log exercises to see them grow')
          : ValueListenableBuilder<WeightUnit>(
              valueListenable: UnitSetting.unit,
              builder: (context, unit, _) => _body(cur, unit),
            ),
    );
  }

  Widget _body(ExerciseSeries cur, WeightUnit unit) {
    final shown = searchExercises(widget.series, _query);
    final metric = cur.metrics.contains(_metric) ? _metric! : cur.defaultMetric;
    final toggle = _metricToggle(cur, metric, (m) => setState(() => _metric = m));
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        AnimatedSize(
          duration: const Duration(milliseconds: 200),
          child: _searching
              ? Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: TextField(
                    key: const ValueKey('exercise-search'),
                    controller: _search,
                    autofocus: true,
                    onChanged: (v) => setState(() => _query = v),
                    decoration: InputDecoration(
                      isDense: true,
                      prefixIcon: const Icon(Icons.search, size: 20),
                      hintText: 'Exercise',
                      filled: true,
                      border: OutlineInputBorder(borderRadius: BorderRadius.circular(20), borderSide: BorderSide.none),
                    ),
                  ),
                )
              : const SizedBox(width: double.infinity),
        ),
        HChips(
          children: [
            for (final s in shown)
              () {
                final chip = DotChip(
                  key: ValueKey('exercise-chip-${s.key}'),
                  label: s.name,
                  icon: kindIcon(s.kind),
                  color: brandViolet,
                  count: s.points.length,
                  selected: s.key == cur.key,
                  onTap: () => _select(s.key),
                );
                return s.key == cur.key ? RevealOnce(child: chip) : chip;
              }(),
          ],
        ),
        if (toggle != null) ...[
          const SizedBox(height: 10),
          Align(alignment: Alignment.centerLeft, child: toggle),
        ],
        const SizedBox(height: 10),
        GraphChart(
          key: const ValueKey('chart-exercise'),
          animationKey: '${cur.key}/${metric.name}/${unit.name}',
          // Its own data, but never louder than the section allows.
          height: emphasisSize(
            exerciseRichness(cur) < widget.emphasis ? exerciseRichness(cur) : widget.emphasis,
            compact: 130,
            large: 250,
          ),
          spec: exerciseSpec(cur, metric, unit),
        ),
        if (cur.legend.isNotEmpty) ...[
          const SizedBox(height: 8),
          ColorKey([for (final t in cur.legend) (color: graphColor(t.color), label: t.name)]),
        ],
      ],
    );
  }
}

// -------------------------------------------------------------- standard

/// A smaller card for an exercise with a fair amount of data: its name, a
/// count badge, the metric toggle and a graph sized by its data.
class ExerciseMiniCard extends StatefulWidget {
  const ExerciseMiniCard({super.key, required this.series});
  final ExerciseSeries series;

  @override
  State<ExerciseMiniCard> createState() => _ExerciseMiniCardState();
}

class _ExerciseMiniCardState extends State<ExerciseMiniCard> {
  ExerciseMetric? _metric;

  @override
  Widget build(BuildContext context) {
    final s = widget.series;
    final m = s.metrics.contains(_metric) ? _metric! : s.defaultMetric;
    final r = exerciseRichness(s);
    return ValueListenableBuilder<WeightUnit>(
      valueListenable: UnitSetting.unit,
      builder: (context, u, _) => GraphCard(
        key: ValueKey('exercise-card-${s.key}'),
        icon: kindIcon(s.kind),
        title: s.name,
        emphasis: r * 0.7, // never as loud as the hero
        padding: const EdgeInsets.fromLTRB(14, 10, 14, 10),
        trailing: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            ?_metricToggle(s, m, (x) => setState(() => _metric = x)),
            const SizedBox(width: 6),
            CountBadge(s.points.length),
          ],
        ),
        child: GraphChart(
          key: ValueKey('chart-exercise-${s.key}'),
          animationKey: '${s.key}/${m.name}/${u.name}',
          height: emphasisSize(r, compact: 80, large: 150),
          spec: exerciseSpec(s, m, u),
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------- sparse

/// Tiny bars of [values] (one per entry), each in its session colour.
class MiniBars extends StatelessWidget {
  const MiniBars({super.key, required this.values, required this.colors, this.width = 56, this.height = 22});
  final List<double?> values;
  final List<Color> colors;
  final double width, height;

  @override
  Widget build(BuildContext context) => ExcludeSemantics(
    child: CustomPaint(
      size: Size(width, height),
      painter: _MiniBarsPainter(values, colors, Theme.of(context).colorScheme.outlineVariant),
    ),
  );
}

class _MiniBarsPainter extends CustomPainter {
  _MiniBarsPainter(this.values, this.colors, this.base);
  final List<double?> values;
  final List<Color> colors;
  final Color base;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.drawLine(Offset(0, size.height - 0.5), Offset(size.width, size.height - 0.5), Paint()..color = base);
    final present = values.nonNulls;
    if (present.isEmpty) return;
    final hi = present.reduce((a, b) => a > b ? a : b);
    final n = values.length;
    const maxSlot = 14.0;
    final slot = (size.width / n).clamp(0.0, maxSlot);
    for (var i = 0; i < n; i++) {
      final v = values[i];
      if (v == null || hi <= 0) continue;
      final h = (v / hi * (size.height - 2)).clamp(3.0, size.height - 1);
      final x = size.width - (n - i) * slot;
      canvas.drawRRect(
        RRect.fromRectAndCorners(
          Rect.fromLTWH(x + slot * 0.2, size.height - 1 - h, slot * 0.6, h),
          topLeft: const Radius.circular(2),
          topRight: const Radius.circular(2),
        ),
        Paint()..color = i < colors.length ? colors[i] : brandViolet,
      );
    }
  }

  @override
  bool shouldRepaint(_MiniBarsPainter old) => old.values != values || old.colors != colors;
}

/// One compact row: kind icon, name, mini bars, count.
class ExerciseSparkRow extends StatelessWidget {
  const ExerciseSparkRow({super.key, required this.series, this.onTap});
  final ExerciseSeries series;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final s = series;
    final scheme = Theme.of(context).colorScheme;
    final m = s.defaultMetric;
    return Semantics(
      button: onTap != null,
      label: '${s.name}, ${s.points.length} session${s.points.length == 1 ? '' : 's'}',
      excludeSemantics: true,
      child: InkWell(
        key: ValueKey('exercise-row-${s.key}'),
        onTap: onTap,
        enableFeedback: false,
        borderRadius: BorderRadius.circular(12),
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 40),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 4),
            child: Row(
              children: [
                Icon(kindIcon(s.kind), size: 18, color: brandViolet),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    s.name,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(color: scheme.onSurface, fontWeight: FontWeight.w600, fontSize: 13),
                  ),
                ),
                MiniBars(
                  values: s.valuesFor(m),
                  colors: [for (final p in s.points) graphColor(p.session.color)],
                ),
                const SizedBox(width: 10),
                CountBadge(s.points.length),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// A compact card of one-line rows ("Just getting started", "More").
class ExerciseRowsCard extends StatelessWidget {
  const ExerciseRowsCard({super.key, required this.title, required this.icon, required this.series, this.onOpen});
  final String title;
  final IconData icon;
  final List<ExerciseSeries> series;
  final ValueChanged<ExerciseSeries>? onOpen;

  @override
  Widget build(BuildContext context) => GraphCard(
    icon: icon,
    title: title,
    emphasis: 0.1,
    padding: const EdgeInsets.fromLTRB(14, 10, 14, 8),
    trailing: CountBadge(series.length),
    child: Column(
      children: [
        for (final s in series) ExerciseSparkRow(series: s, onTap: onOpen == null ? null : () => onOpen!(s)),
      ],
    ),
  );
}

// --------------------------------------------------------------- section

/// Standard cards shown under the hero (the rest go to the compact rows).
const maxStandardCards = 3;

/// The whole exercise section, laid out by data: hero, standard cards,
/// "More" rows, "Just getting started" rows.
class ExerciseSection extends StatefulWidget {
  const ExerciseSection({super.key, required this.series, this.emphasis = 0.9});

  /// Ranked by data (most entries first).
  final List<ExerciseSeries> series;
  final double emphasis;

  @override
  State<ExerciseSection> createState() => _ExerciseSectionState();
}

class _ExerciseSectionState extends State<ExerciseSection> {
  String? _hero;

  void _open(ExerciseSeries s) => setState(() => _hero = s.key);

  @override
  Widget build(BuildContext context) {
    final all = widget.series;
    if (all.isEmpty) return ExerciseCard(series: all);
    final richest = all.first;
    final rest = all.skip(1).toList();
    final standard = rest.where((s) => !isSparse(s.points.length)).toList();
    final shownStandard = standard.take(maxStandardCards).toList();
    final more = standard.skip(maxStandardCards).toList();
    final sparse = rest.where((s) => isSparse(s.points.length)).toList();
    return Column(
      key: const ValueKey('exercise-section'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ExerciseCard(
          series: all,
          selectedKey: _hero ?? richest.key,
          onSelected: (k) => _hero = k,
          emphasis: isSparse(richest.points.length) ? widget.emphasis * 0.6 : widget.emphasis,
        ),
        for (final s in shownStandard) ExerciseMiniCard(series: s),
        if (more.isNotEmpty)
          ExerciseRowsCard(
            key: const ValueKey('exercise-more'),
            title: 'More exercises',
            icon: Icons.format_list_bulleted,
            series: more,
            onOpen: _open,
          ),
        if (sparse.isNotEmpty)
          ExerciseRowsCard(
            key: const ValueKey('exercise-sparse'),
            title: 'Just getting started',
            icon: Icons.eco_outlined,
            series: sparse,
            onOpen: _open,
          ),
      ],
    );
  }
}
