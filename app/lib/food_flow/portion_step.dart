/// The PORTION STEP (ADDENDUM G1-B): one-tap chips Whole pack, 1/2, 1/4,
/// 1 serving and a custom amount slider, with live kcal and macros; the meal
/// chips and one big Log button in the thumb zone. Starts on the portion
/// remembered for this food. Less typing, more tapping.
library;

import 'package:flutter/material.dart';

import '../food_model.dart';
import '../h_chips.dart';
import '../steppers.dart' show StepperRow;
import 'number_dialog.dart';
import 'portion.dart';
import 'portion_memory.dart';

/// The clock the food flow picks the default meal with (tests fix it).
DateTime Function() foodFlowClock = DateTime.now;

/// Chips + custom slider + live numbers. Reports every change.
class PortionPicker extends StatefulWidget {
  const PortionPicker({
    super.key,
    required this.choice,
    required this.initial,
    required this.onChanged,
    this.kcal,
    this.onKcal,
  });

  final FoodChoice choice;
  final FoodPortion initial;
  final ValueChanged<FoodPortion> onChanged;

  /// Typed calories for a food without nutrition data (null = not typed).
  final double? kcal;
  final ValueChanged<double?>? onKcal;

  @override
  State<PortionPicker> createState() => _PortionPickerState();
}

class _PortionPickerState extends State<PortionPicker> {
  late FoodPortion _p = widget.initial;
  late final List<PortionOption> _opts = portionOptions(widget.choice);
  late bool _custom = _p.kind == 'grams' && !_opts.any((o) => o.portion == _p);

  FoodChoice get c => widget.choice;
  bool get _canGrams => c.per100 != null || c.perUnit == null;

  void _set(FoodPortion p, {bool custom = false}) {
    setState(() {
      _p = p;
      _custom = custom;
    });
    widget.onChanged(p);
  }

  double get _grams => gramsOf(c, _p) ?? 100;

  void _setGrams(double g) => _set(gramsPortion(c, g.clamp(1, 20000).roundToDouble()), custom: true);

  Widget _numbers(TextTheme t, ColorScheme cs) {
    final n = nutrientsOf(c, _p);
    final g = gramsOf(c, _p);
    String v(double? x, [int d = 1]) => x == null ? '-' : fmtNum(x, d);
    final kcal = n?.kcal ?? widget.kcal;
    final extra = [
      if (n?.sugars != null) 'Sugars ${v(n!.sugars)} g',
      if (n?.fiber != null) 'Fibre ${v(n!.fiber)} g',
      if (n?.salt != null) 'Salt ${v(n!.salt, 2)} g',
      if (n?.satFat != null) 'Sat. fat ${v(n!.satFat)} g',
    ];
    return Container(
      key: const ValueKey('portion-numbers'),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(color: cs.secondaryContainer, borderRadius: BorderRadius.circular(16)),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.baseline,
            textBaseline: TextBaseline.alphabetic,
            children: [
              Text(
                kcal == null ? '? kcal' : '${fmtNum(kcal, 0)} kcal',
                key: const ValueKey('portion-kcal'),
                style: t.headlineMedium?.copyWith(fontWeight: FontWeight.bold, color: cs.onSecondaryContainer),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Text(
                  portionLabel(c, _p),
                  key: const ValueKey('portion-label'),
                  textAlign: TextAlign.end,
                  style: t.titleSmall?.copyWith(color: cs.onSecondaryContainer),
                ),
              ),
            ],
          ),
          if (n != null) ...[
            const SizedBox(height: 4),
            Text(
              'Protein ${v(n.protein)} g   Carbs ${v(n.carbs)} g   Fat ${v(n.fat)} g',
              key: const ValueKey('portion-macros'),
              style: t.bodyMedium?.copyWith(color: cs.onSecondaryContainer),
            ),
            if (extra.isNotEmpty)
              Text(extra.join('   '), style: t.bodySmall?.copyWith(color: cs.onSecondaryContainer)),
          ],
          if (_p.approx && g != null)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Text(
                'Approximate: 1 ml counted as 1 g.',
                key: const ValueKey('portion-approx'),
                style: t.bodySmall?.copyWith(color: cs.onSecondaryContainer),
              ),
            ),
          if (!c.hasNutrition)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Text(
                'No nutrition values for this food yet: the amount is noted.',
                key: const ValueKey('portion-no-data'),
                style: t.bodySmall?.copyWith(color: cs.onSecondaryContainer),
              ),
            ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final cs = Theme.of(context).colorScheme;
    final max = sliderMax(c);
    final g = _grams.clamp(0.0, max).toDouble();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        _numbers(t, cs),
        const SizedBox(height: 10),
        HChips(
          children: [
            for (final o in _opts)
              ChoiceChip(
                key: ValueKey('portion-${o.id}'),
                label: Text(o.label),
                selected: !_custom && _p == o.portion,
                onSelected: (_) => _set(o.portion),
              ),
            if (_canGrams)
              ChoiceChip(
                key: const ValueKey('portion-custom'),
                label: Text('Custom ${c.unit}'),
                selected: _custom || (_p.kind == 'grams' && !_opts.any((o) => o.portion == _p)),
                onSelected: (_) => _setGrams(_grams),
              ),
          ],
        ),
        if (_canGrams && (_custom || _opts.isEmpty)) ...[
          const SizedBox(height: 4),
          Slider(
            key: const ValueKey('portion-slider'),
            value: g,
            max: max,
            divisions: (max / 5).round().clamp(1, 2000),
            label: '${fmtNum(g, 0)} ${c.unit}',
            semanticFormatterCallback: (v) => '${fmtNum(v, 0)} ${c.unit}',
            onChanged: (v) => _setGrams(v < 1 ? 1 : v),
          ),
          StepperRow(
            key: const ValueKey('portion-grams'),
            label: c.liquid ? 'ml' : 'Grams',
            value: fmtNum(_grams, 0),
            onDec: () => _setGrams(_grams - 5),
            onInc: () => _setGrams(_grams + 5),
            onTap: () async {
              final v = await askNumber(context, c.liquid ? 'Millilitres' : 'Grams', _grams, suffix: c.unit);
              if (v != null && mounted) _setGrams(v);
            },
          ),
        ],
        if (!c.hasNutrition && widget.onKcal != null)
          StepperRow(
            key: const ValueKey('portion-kcal-stepper'),
            label: 'kcal',
            value: widget.kcal == null ? '-' : fmtNum(widget.kcal!, 0),
            onDec: () => widget.onKcal!(((widget.kcal ?? 0) - 10).clamp(0, 20000).toDouble()),
            onInc: () => widget.onKcal!(((widget.kcal ?? 0) + 10).clamp(0, 20000).toDouble()),
            onTap: () async {
              final v = await askNumber(context, 'Calories', widget.kcal, suffix: 'kcal');
              if (mounted) widget.onKcal!(v);
            },
          ),
      ],
    );
  }
}

/// Meal chips (breakfast, lunch, ...).
class MealChips extends StatelessWidget {
  const MealChips({super.key, required this.meal, required this.onChanged});
  final String meal;
  final ValueChanged<String> onChanged;

  @override
  Widget build(BuildContext context) => HChips(
    children: [
      for (final m in meals)
        ChoiceChip(
          key: ValueKey('meal-$m'),
          label: Text(mealLabels[m]!),
          selected: meal == m,
          onSelected: (_) => onChanged(m),
        ),
    ],
  );
}

/// Opens the portion step for [choice]; returns the entry to log or null.
/// The chosen portion is remembered for this food.
Future<FoodEntry?> showPortionSheet(
  BuildContext context,
  FoodChoice choice, {
  required String date,
  PortionMemory? memory,
}) async {
  final mem = memory ?? PortionMemory.instance;
  final last = await mem.last(choice.memoryKey);
  if (!context.mounted) return null;
  final e = await showModalBottomSheet<FoodEntry>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    useSafeArea: true,
    builder: (_) => PortionSheet(choice: choice, date: date, initial: defaultPortion(choice, remembered: last)),
  );
  if (e?.portion != null) await mem.remember(choice.memoryKey, e!.portion!);
  return e;
}

class PortionSheet extends StatefulWidget {
  const PortionSheet({super.key, required this.choice, required this.date, required this.initial});
  final FoodChoice choice;
  final String date;
  final FoodPortion initial;

  @override
  State<PortionSheet> createState() => _PortionSheetState();
}

class _PortionSheetState extends State<PortionSheet> {
  late FoodPortion _p = widget.initial;
  String _meal = mealForTime(foodFlowClock());
  double? _kcal;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final c = widget.choice;
    return SafeArea(
      top: false,
      minimum: const EdgeInsets.fromLTRB(16, 0, 16, 12),
      child: SingleChildScrollView(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(c.name, key: const ValueKey('portion-title'), style: t.titleLarge, maxLines: 2, overflow: TextOverflow.ellipsis),
            if (c.kindLabel.isNotEmpty) Text(c.kindLabel, style: t.bodySmall),
            const SizedBox(height: 12),
            PortionPicker(
              choice: c,
              initial: _p,
              onChanged: (p) => setState(() => _p = p),
              kcal: _kcal,
              onKcal: (v) => setState(() => _kcal = v),
            ),
            const SizedBox(height: 8),
            MealChips(meal: _meal, onChanged: (m) => setState(() => _meal = m)),
            const SizedBox(height: 12),
            FilledButton.icon(
              key: const ValueKey('portion-log'),
              style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(56)),
              onPressed: () => Navigator.of(context).pop(
                entryFor(c, _p, date: widget.date, meal: _meal, kcalOverride: c.hasNutrition ? null : _kcal),
              ),
              icon: const Icon(Icons.check),
              label: const Text('Log', style: TextStyle(fontSize: 18)),
            ),
          ],
        ),
      ),
    );
  }
}
