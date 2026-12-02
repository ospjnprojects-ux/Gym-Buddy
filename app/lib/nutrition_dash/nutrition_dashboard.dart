/// ADDENDUM G1-C: the nutrition dashboard at the top of the Diet tab. It
/// replaces the old summary card (kcal ring + three text lines).
///
/// Day view: logged kcal (and what is left of the goal), the composition pie
/// by energy share (protein 4, carbs 4, fat 9 kcal per g) with one bar per
/// macro, sugars / fibre / saturated fat / salt (greyed 'not recorded' when no
/// food knows them), then a detailed list in time order.
/// Week view (Monday first, the week of [day]): kcal per day, the week's
/// composition, averages per logged day and one row per day.
///
/// Unknown values are never shown as zero (see nutrition_adapter.dart).
library;

import 'package:flutter/material.dart';

import '../food_model.dart';
import 'composition_pie.dart';
import 'nutrition_adapter.dart';
import 'nutrition_math.dart';

/// Loads the entries of the dates [from]..[to] (inclusive, yyyy-MM-dd).
typedef WeekLoader = Future<List<FoodEntry>> Function(String from, String to);

/// Optional daily macro goals in grams (null = no goal, bars show energy share).
typedef MacroGoals = ({double? protein, double? carbs, double? fat});

Future<List<FoodEntry>> _dbWeek(String from, String to) async {
  final out = <FoodEntry>[];
  final a = DateTime.parse(from), b = DateTime.parse(to);
  for (var d = a; !d.isAfter(b); d = DateTime(d.year, d.month, d.day + 1)) {
    try {
      out.addAll(await FoodDb.instance.onDate(ymd(d)));
    } catch (_) {
      // no database (tests) or a locked file: that day stays empty
    }
  }
  return out;
}

const _weekdayShort = ['M', 'T', 'W', 'T', 'F', 'S', 'S'];
const _weekdays = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
const _months = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];

String _dayName(DateTime d) => '${_weekdays[d.weekday - 1]} ${d.day} ${_months[d.month - 1]}';

/// Grams: whole numbers from 10 g, one decimal below (salt 1.2 g).
String gramsText(double v) => v >= 10 ? fmtNum(v, 0) : fmtNum(v, 1);

class NutritionDashboard extends StatefulWidget {
  const NutritionDashboard({
    super.key,
    required this.day,
    required this.entries,
    this.kcalGoal = 0,
    this.goals,
    this.loadWeek,
    this.onPickDay,
    this.initialWeek = false,
  });

  /// The day shown by the Diet tab (its date strip stays the navigation).
  final DateTime day;

  /// That day's entries (deleted ones are ignored).
  final List<FoodEntry> entries;

  /// Daily kcal goal (0 = none).
  final int kcalGoal;
  final MacroGoals? goals;

  /// Week data; default: the local food database.
  final WeekLoader? loadWeek;

  /// Week view: tapping a day row (e.g. to show that day). Optional.
  final ValueChanged<DateTime>? onPickDay;

  /// Start on the week view (tests, goldens).
  final bool initialWeek;

  @override
  State<NutritionDashboard> createState() => _NutritionDashboardState();
}

class _NutritionDashboardState extends State<NutritionDashboard> {
  late bool _week = widget.initialWeek;
  WeekNutrition? _weekData;
  int _loadSeq = 0;

  @override
  void initState() {
    super.initState();
    if (_week) _loadWeek();
  }

  @override
  void didUpdateWidget(NutritionDashboard old) {
    super.didUpdateWidget(old);
    final changed = ymd(old.day) != ymd(widget.day) || !identical(old.entries, widget.entries);
    if (changed && _week) _loadWeek();
  }

  Future<void> _loadWeek() async {
    final days = weekDays(widget.day);
    final seq = ++_loadSeq;
    List<FoodEntry> l;
    try {
      l = await (widget.loadWeek ?? _dbWeek)(ymd(days.first), ymd(days.last));
    } catch (_) {
      l = const [];
    }
    // The shown day's list is the freshest copy of that day.
    final today = ymd(widget.day);
    l = [...l.where((e) => e.date != today), ...widget.entries];
    if (!mounted || seq != _loadSeq) return;
    setState(() => _weekData = WeekNutrition(days, l));
  }

  void _setWeek(bool w) {
    if (w == _week) return;
    setState(() => _week = w);
    if (w) _loadWeek();
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return KeyedSubtree(
      key: const ValueKey('diet-summary'),
      child: Card(
        margin: const EdgeInsets.fromLTRB(16, 4, 16, 8),
        elevation: 0,
        color: cs.surfaceContainerLow,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _header(context),
              const SizedBox(height: 8),
              if (!_week) ..._dayView(context, NutritionSummary.of(widget.entries)),
              if (_week)
                if (_weekData == null)
                  const Padding(
                    padding: EdgeInsets.all(24),
                    child: Center(child: CircularProgressIndicator()),
                  )
                else
                  ..._weekView(context, _weekData!),
            ],
          ),
        ),
      ),
    );
  }

  Widget _header(BuildContext context) => Row(
    children: [
      Expanded(child: Text('Nutrition', style: Theme.of(context).textTheme.titleMedium)),
      SegmentedButton<bool>(
        key: const ValueKey('nd-mode'),
        showSelectedIcon: false,
        style: const ButtonStyle(visualDensity: VisualDensity.compact, tapTargetSize: MaterialTapTargetSize.padded),
        segments: const [
          ButtonSegment(value: false, label: Text('Day'), tooltip: 'One day'),
          ButtonSegment(value: true, label: Text('Week'), tooltip: 'The week of this day'),
        ],
        selected: {_week},
        onSelectionChanged: (s) => _setWeek(s.first),
      ),
    ],
  );

  // ------------------------------------------------------------------- day

  List<Widget> _dayView(BuildContext context, NutritionSummary s) {
    final t = Theme.of(context).textTheme;
    final cs = Theme.of(context).colorScheme;
    final goal = widget.kcalGoal;
    final kcalLine = goal > 0
        ? (s.kcal <= goal ? '${fmtNum(goal - s.kcal, 0)} kcal left of $goal' : '${fmtNum(s.kcal - goal, 0)} kcal over $goal')
        : '${s.count} ${s.count == 1 ? 'food' : 'foods'} logged';
    final head = <Widget>[
      Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            fmtNum(s.kcal, 0),
            key: const ValueKey('diet-total'),
            style: t.headlineMedium?.copyWith(fontWeight: FontWeight.w800),
          ),
          Padding(
            padding: const EdgeInsets.only(left: 4, top: 10),
            child: Text('kcal', style: t.titleSmall?.copyWith(color: cs.onSurfaceVariant)),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Padding(
              padding: const EdgeInsets.only(top: 10),
              child: Text(kcalLine, key: const ValueKey('nd-kcal-line'), textAlign: TextAlign.end, style: t.bodyMedium),
            ),
          ),
        ],
      ),
      if (goal > 0)
        Padding(
          padding: const EdgeInsets.only(top: 6, bottom: 4),
          child: Semantics(
            container: true,
            label: 'Goal progress ${(s.kcal / goal * 100).round()} percent',
            excludeSemantics: true,
            child: ClipRRect(
              borderRadius: BorderRadius.circular(4),
              child: LinearProgressIndicator(
                value: (s.kcal / goal).clamp(0.0, 1.0),
                minHeight: 6,
                color: s.kcal > goal ? cs.error : cs.primary,
                backgroundColor: cs.surfaceContainerHighest,
              ),
            ),
          ),
        ),
    ];
    // An empty day stays small: the Diet tab's own empty state sits below.
    if (s.isEmpty) {
      return [
        ...head,
        Padding(
          key: const ValueKey('nd-empty'),
          padding: const EdgeInsets.only(top: 6),
          child: Text(
            'Nothing logged yet. Protein, carbs, fat, sugars, fibre and salt show here once you log food.',
            style: t.bodyMedium?.copyWith(color: cs.onSurfaceVariant),
          ),
        ),
      ];
    }
    return [
      ...head,
      const SizedBox(height: 10),
      _composition(context, s, perDay: false, caption: 'kcal'),
      const SizedBox(height: 6),
      ..._extras(context, s, divisor: 1),
      ..._footnotes(context, s),
      const Divider(height: 24),
      Text('Details', style: t.titleSmall),
      const SizedBox(height: 4),
      for (final f in s.facts) _EntryRow(f),
    ];
  }

  /// Pie on the left, one bar per macro on the right (the legend).
  Widget _composition(BuildContext context, NutritionSummary s, {required bool perDay, required String caption, double divisor = 1}) {
    final c = MacroColors.of(context);
    final sh = s.shares;
    final pct = sh?.percents;
    final g = widget.goals;
    return Row(
      children: [
        CompositionPie(key: const ValueKey('nd-pie'), shares: sh, kcal: s.kcal, caption: caption),
        const SizedBox(width: 16),
        Expanded(
          child: Column(
            children: [
              _MacroBar('Protein', s.protein, c.protein, sh?.protein, pct?[0], g?.protein, divisor, perDay),
              _MacroBar('Carbs', s.carbs, c.carbs, sh?.carbs, pct?[1], g?.carbs, divisor, perDay),
              _MacroBar('Fat', s.fat, c.fat, sh?.fat, pct?[2], g?.fat, divisor, perDay),
            ],
          ),
        ),
      ],
    );
  }

  List<Widget> _extras(BuildContext context, NutritionSummary s, {required double divisor}) => [
    _ExtraRow('Sugars', s.sugars, divisor, indent: true),
    _ExtraRow('Fibre', s.fiber, divisor),
    _ExtraRow('Saturated fat', s.satFat, divisor, indent: true),
    _ExtraRow('Salt', s.salt, divisor),
  ];

  List<Widget> _footnotes(BuildContext context, NutritionSummary s) {
    final t = Theme.of(context).textTheme.bodySmall?.copyWith(color: Theme.of(context).colorScheme.onSurfaceVariant);
    final lines = <String>[
      if (s.withoutMacros > 0)
        '* ${s.withoutMacros} of ${s.count} ${s.count == 1 ? 'food' : 'foods'} ${s.withoutMacros == 1 ? 'has' : 'have'} '
            'no protein, carbs or fat recorded (kcal only).',
      if (s.withoutMacros == 0 && (s.protein.isPartial || s.carbs.isPartial || s.fat.isPartial))
        '* not every food recorded it.',
      if (s.approxCount > 0) '${s.approxCount} ${s.approxCount == 1 ? 'amount is' : 'amounts are'} approximate (marked ~).',
    ];
    return [
      for (final l in lines)
        Padding(padding: const EdgeInsets.only(top: 4), child: Text(l, style: t)),
    ];
  }

  // ------------------------------------------------------------------ week

  List<Widget> _weekView(BuildContext context, WeekNutrition w) {
    final t = Theme.of(context).textTheme;
    final cs = Theme.of(context).colorScheme;
    final sel = w.days.indexWhere((d) => ymd(d) == ymd(widget.day));
    final n = w.loggedDays;
    final avg = w.avgKcal;
    return [
      Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            avg == null ? '-' : fmtNum(avg, 0),
            key: const ValueKey('nd-week-avg'),
            style: t.headlineMedium?.copyWith(fontWeight: FontWeight.w800),
          ),
          Padding(
            padding: const EdgeInsets.only(left: 4, top: 10),
            child: Text('kcal a day', style: t.titleSmall?.copyWith(color: cs.onSurfaceVariant)),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Padding(
              padding: const EdgeInsets.only(top: 10),
              child: Text(
                n == 0 ? 'Nothing logged this week' : 'average of $n logged ${n == 1 ? 'day' : 'days'}',
                textAlign: TextAlign.end,
                style: t.bodyMedium,
              ),
            ),
          ),
        ],
      ),
      const SizedBox(height: 10),
      WeekBars(
        key: const ValueKey('nd-week-bars'),
        kcal: [for (final d in w.perDay) d.kcal],
        labels: _weekdayShort,
        highlight: sel < 0 ? null : sel,
        goal: widget.kcalGoal,
      ),
      const SizedBox(height: 12),
      Text('Averages per logged day', style: t.labelMedium?.copyWith(color: cs.onSurfaceVariant)),
      const SizedBox(height: 6),
      _composition(context, w.total, perDay: true, caption: 'kcal week', divisor: n == 0 ? 1 : n.toDouble()),
      const SizedBox(height: 6),
      ..._extras(context, w.total, divisor: n == 0 ? 1 : n.toDouble()),
      ..._footnotes(context, w.total),
      const Divider(height: 24),
      Text('Days', style: t.titleSmall),
      const SizedBox(height: 4),
      for (var i = 0; i < 7; i++) _DayRow(w.days[i], w.perDay[i], selected: i == sel, onTap: widget.onPickDay),
    ];
  }
}

/// One macro: name, grams, a bar (energy share, or grams of the goal) and %.
class _MacroBar extends StatelessWidget {
  const _MacroBar(this.name, this.sum, this.color, this.share, this.percent, this.goal, this.divisor, this.perDay);

  final String name;
  final NutrientSum sum;
  final Color color;
  final double? share;
  final int? percent;
  final double? goal;
  final double divisor;
  final bool perDay;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final cs = Theme.of(context).colorScheme;
    final v = sum.value == null ? null : sum.value! / divisor;
    final unknown = v == null;
    final fill = unknown ? 0.0 : (goal != null && goal! > 0 ? (v / goal!).clamp(0.0, 1.0) : (share ?? 0));
    final grams = unknown ? 'not recorded' : '${gramsText(v)} g${goal != null && goal! > 0 ? ' of ${gramsText(goal!)}' : ''}';
    final spoken = unknown
        ? '$name not recorded'
        : '$name ${gramsText(v)} grams${perDay ? ' a day' : ''}${percent != null ? ', $percent percent of energy' : ''}'
              '${sum.isPartial ? ', from ${sum.known} of ${sum.total} foods' : ''}';
    return Semantics(
      container: true,
      label: spoken,
      excludeSemantics: true,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 4),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Container(
                  width: 10,
                  height: 10,
                  decoration: BoxDecoration(color: unknown ? cs.outlineVariant : color, shape: BoxShape.circle),
                ),
                const SizedBox(width: 6),
                Expanded(
                  child: Text.rich(
                    TextSpan(
                      text: name,
                      style: t.bodyMedium?.copyWith(fontWeight: FontWeight.w600),
                      children: [
                        if (percent != null && !unknown)
                          TextSpan(text: '  $percent%', style: t.bodySmall?.copyWith(color: cs.onSurfaceVariant)),
                        // Unknown: the greyed words share the line and may shorten.
                        if (unknown)
                          TextSpan(
                            text: '  not recorded',
                            style: t.bodySmall?.copyWith(color: cs.outline, fontStyle: FontStyle.italic, fontWeight: FontWeight.w400),
                          ),
                      ],
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                if (!unknown) ...[
                  const SizedBox(width: 6),
                  Text(
                    grams + (sum.isPartial ? '*' : ''),
                    maxLines: 1,
                    style: t.bodyMedium?.copyWith(color: cs.onSurface, fontWeight: FontWeight.w600),
                  ),
                ],
              ],
            ),
            const SizedBox(height: 4),
            ClipRRect(
              borderRadius: BorderRadius.circular(4),
              child: SizedBox(
                height: 7,
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    ColoredBox(color: cs.surfaceContainerHighest),
                    FractionallySizedBox(
                      alignment: Alignment.centerLeft,
                      widthFactor: fill.toDouble(),
                      child: ColoredBox(color: color),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Sugars / fibre / saturated fat / salt: value, partial note or 'not recorded'.
class _ExtraRow extends StatelessWidget {
  const _ExtraRow(this.name, this.sum, this.divisor, {this.indent = false});
  final String name;
  final NutrientSum sum;
  final double divisor;
  final bool indent;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final cs = Theme.of(context).colorScheme;
    final v = sum.value == null ? null : sum.value! / divisor;
    final grey = cs.onSurface.withValues(alpha: 0.42);
    final label = indent ? (name == 'Sugars' ? 'of which sugars' : 'of which saturated') : name;
    return Semantics(
      container: true,
      label: v == null
          ? '$name not recorded'
          : '$name ${gramsText(v)} grams${sum.isPartial ? ', from ${sum.known} of ${sum.total} foods' : ''}',
      excludeSemantics: true,
      child: Padding(
        key: ValueKey('nd-extra-$name'),
        padding: EdgeInsets.only(left: indent ? 16 : 0, top: 3, bottom: 3),
        child: Row(
          children: [
            Expanded(
              child: Text(label, style: t.bodyMedium?.copyWith(color: v == null ? grey : cs.onSurface)),
            ),
            if (v != null && sum.isPartial)
              Padding(
                padding: const EdgeInsets.only(right: 8),
                child: Text('${sum.known} of ${sum.total} foods', style: t.bodySmall?.copyWith(color: cs.onSurfaceVariant)),
              ),
            Text(
              v == null ? 'not recorded' : '${gramsText(v)} g',
              style: v == null
                  ? t.bodyMedium?.copyWith(color: grey, fontStyle: FontStyle.italic)
                  : t.bodyMedium?.copyWith(fontWeight: FontWeight.w600),
            ),
          ],
        ),
      ),
    );
  }
}

/// One food in the detailed list: time + meal, name, P/C/F, note; kcal right.
class _EntryRow extends StatelessWidget {
  const _EntryRow(this.f);
  final NutritionFacts f;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final cs = Theme.of(context).colorScheme;
    final e = f.entry;
    final macros = [
      if (f.protein != null) 'P ${gramsText(f.protein!)}',
      if (f.carbs != null) 'C ${gramsText(f.carbs!)}',
      if (f.fat != null) 'F ${gramsText(f.fat!)}',
    ];
    final note = f.note;
    return MergeSemantics(
      child: Padding(
        key: ValueKey('nd-row-${e.id}'),
        padding: const EdgeInsets.symmetric(vertical: 6),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SizedBox(
              width: 72,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(e.time, style: t.bodyMedium?.copyWith(fontWeight: FontWeight.w700, fontFeatures: const [FontFeature.tabularFigures()])),
                  Text(mealLabels[e.meal] ?? e.meal, style: t.bodySmall?.copyWith(color: cs.onSurfaceVariant)),
                ],
              ),
            ),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    (f.approx ? '~ ' : '') + (e.name.isEmpty ? 'Food' : e.name),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: t.bodyLarge,
                  ),
                  Text(
                    macros.isEmpty ? 'no protein, carbs or fat recorded' : '${macros.join('  ')} g',
                    style: t.bodySmall?.copyWith(
                      color: macros.isEmpty ? cs.outline : cs.onSurfaceVariant,
                      fontStyle: macros.isEmpty ? FontStyle.italic : null,
                    ),
                  ),
                  if (note != null && note.isNotEmpty)
                    Text(note, style: t.bodySmall?.copyWith(color: f.approx ? cs.tertiary : cs.onSurfaceVariant)),
                ],
              ),
            ),
            const SizedBox(width: 8),
            Text('${fmtNum(e.calories, 0)} kcal', style: t.bodyMedium?.copyWith(fontWeight: FontWeight.w600, color: cs.primary)),
          ],
        ),
      ),
    );
  }
}

/// One day of the week view.
class _DayRow extends StatelessWidget {
  const _DayRow(this.day, this.s, {required this.selected, this.onTap});
  final DateTime day;
  final NutritionSummary s;
  final bool selected;
  final ValueChanged<DateTime>? onTap;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final cs = Theme.of(context).colorScheme;
    final macros = [
      if (s.protein.value != null) 'P ${gramsText(s.protein.value!)}',
      if (s.carbs.value != null) 'C ${gramsText(s.carbs.value!)}',
      if (s.fat.value != null) 'F ${gramsText(s.fat.value!)}',
    ];
    final row = Padding(
      key: ValueKey('nd-day-${ymd(day)}'),
      padding: const EdgeInsets.symmetric(vertical: 5),
      child: Row(
        children: [
          SizedBox(
            width: 88,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  _dayName(day),
                  style: t.bodyMedium?.copyWith(fontWeight: selected ? FontWeight.w800 : FontWeight.w500),
                ),
                Text(
                  s.isEmpty ? 'nothing logged' : '${s.count} ${s.count == 1 ? 'food' : 'foods'}',
                  style: t.bodySmall?.copyWith(color: s.isEmpty ? cs.outline : cs.onSurfaceVariant),
                ),
              ],
            ),
          ),
          Expanded(
            child: Text(
              macros.isEmpty ? '' : '${macros.join('  ')} g',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: t.bodySmall?.copyWith(color: cs.onSurfaceVariant),
            ),
          ),
          const SizedBox(width: 6),
          Text(
            s.isEmpty ? '-' : '${fmtNum(s.kcal, 0)} kcal',
            style: t.bodyMedium?.copyWith(fontWeight: FontWeight.w600, color: s.isEmpty ? cs.outline : cs.primary),
          ),
        ],
      ),
    );
    if (onTap == null) return row;
    return InkWell(borderRadius: BorderRadius.circular(8), onTap: () => onTap!(day), child: row);
  }
}
