/// Shared UI pieces for machines, muscles and locations (ADDENDUM O, UI-A):
/// icons, plain-language summaries in the user's unit, the small machine /
/// muscle chips on cards, and the grouped muscle multi-select.
library;

import 'package:flutter/material.dart';

import 'gym.dart';
import 'h_chips.dart';
import 'machine.dart';
import 'muscles.dart';
import 'presets/icon_keys.dart';
import 'set_bars.dart' show WeightRules;
import 'units.dart';
import 'weight_steps.dart';
import 'workout_model.dart' show Exercise;

// ------------------------------------------------------------------ icons

IconData machineKindIcon(MachineKind k) => switch (k) {
  MachineKind.cardio => Icons.directions_run,
  MachineKind.bodyMachine => Icons.precision_manufacturing_outlined,
  MachineKind.freeWeights => Icons.fitness_center,
  MachineKind.none => Icons.accessibility_new,
};

/// The machine's own icon key when it is a known one, else its kind's icon.
IconData machineIcon(Machine m) => isKnownIconKey(m.icon) ? iconFor(m.icon) : machineKindIcon(m.kind);

/// Icon keys offered in the machine editor (a curated subset).
const machineIconKeys = [
  'fitness_center', 'directions_run', 'directions_bike', 'rowing', 'terrain', //
  'downhill_skiing', 'accessibility_new', 'sports_gymnastics', 'sports_martial_arts',
  'self_improvement', 'timer', 'bolt', 'monitor_heart', 'directions_walk', 'pool',
];

IconData locationIcon(Gym g) => switch (g.kind) {
  gymKindHome => Icons.home_outlined,
  gymKindOther => Icons.place_outlined,
  _ => Icons.fitness_center,
};

String locationKindLabel(String kind) => switch (kind) {
  gymKindHome => 'Home',
  gymKindOther => 'Other',
  _ => 'Gym',
};

// -------------------------------------------------------------- summaries

/// "5 kg" / "11 lb": a weight in [unit] with its suffix and a space.
String weightText(double kg, WeightUnit unit) => '${weightNumber(kg, unit)} ${unitLabel(unit)}';

/// One line about a machine's weights in [unit]: "Stack - step 5 kg - 5 to 100 kg",
/// "7 set weights 5 to 64 kg", cardio "Speed step 0.1 - incline 0.5 %".
String machineWeightSummary(Machine m, WeightUnit unit) {
  if (m.kind == MachineKind.cardio) {
    final c = m.cardio ?? CardioSteps();
    return 'Speed step ${trimNumber(c.speedStep)} km/h - incline step ${trimNumber(c.inclineStep)} %';
  }
  if (m.kind == MachineKind.none) return 'No weights';
  final w = m.weight;
  final parts = <String>[w.type.label];
  final custom = w.customKg;
  if (custom != null && custom.isNotEmpty) {
    parts.add('${custom.length} set weights ${weightNumber(custom.first, unit)} to ${weightText(custom.last, unit)}');
  } else {
    parts.add('step ${weightText(w.stepKg, unit)}');
    if (w.minKg != null || w.maxKg != null) {
      final lo = w.minKg == null ? '' : weightNumber(w.minKg!, unit);
      final hi = w.maxKg == null ? '' : weightNumber(w.maxKg!, unit);
      parts.add(lo.isEmpty ? 'up to $hi ${unitLabel(unit)}' : hi.isEmpty ? 'from $lo ${unitLabel(unit)}' : '$lo to $hi ${unitLabel(unit)}');
    }
  }
  return parts.join(' - ');
}

/// The first few selectable weights, e.g. "5, 10, 15, 20 ... 100 kg".
String weightChoicesPreview(WeightRules rules, WeightUnit unit, {int show = 5}) {
  final all = weightChoices(rules, maxCount: 400);
  if (all.isEmpty) return '';
  final head = all.take(show).map((k) => weightNumber(k, unit)).join(', ');
  if (all.length <= show) return '$head ${unitLabel(unit)}';
  final more = rules.maxKg != null || (rules.customKg?.isNotEmpty ?? false);
  return more ? '$head ... ${weightNumber(all.last, unit)} ${unitLabel(unit)}' : '$head ... ${unitLabel(unit)}';
}

/// Default set-bar rules for a kind when no machine is chosen.
WeightRules defaultRulesFor(MachineKind? k) => switch (k) {
  MachineKind.bodyMachine => const WeightRules(stepKg: 5),
  _ => const WeightRules(stepKg: 2.5),
};

// ------------------------------------------------------------ small chips

/// Compact read-only pill (cards, timeline details).
class TagPill extends StatelessWidget {
  const TagPill({super.key, required this.label, this.icon, this.strong = false, this.color, this.maxLabelWidth = 160});
  final String label;

  /// Longer labels end in an ellipsis.
  final double maxLabelWidth;
  final IconData? icon;

  /// Filled (machine) vs outlined (muscle).
  final bool strong;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final fg = color ?? (strong ? scheme.onSecondaryContainer : scheme.onSurfaceVariant);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: strong ? (color?.withValues(alpha: 0.16) ?? scheme.secondaryContainer) : null,
        border: strong ? null : Border.all(color: (color ?? scheme.outline).withValues(alpha: 0.5)),
        borderRadius: BorderRadius.circular(10),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (icon != null) ...[Icon(icon, size: 13, color: fg), const SizedBox(width: 3)],
          // Bounded (not Flexible): pills also live in scrolling rows.
          ConstrainedBox(
            constraints: BoxConstraints(maxWidth: maxLabelWidth),
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 12, height: 1.2, fontWeight: strong ? FontWeight.w700 : FontWeight.w500, color: fg),
            ),
          ),
        ],
      ),
    );
  }
}

/// The machine chip + muscle chips of an exercise (cards, the expanded
/// Timeline details, the session screen). Nothing when it has neither.
class ExerciseTags extends StatelessWidget {
  const ExerciseTags({super.key, required this.exercise, this.color, this.maxMuscles = 4, this.showMachine = true});
  final Exercise exercise;
  final Color? color;
  final int maxMuscles;

  /// False when the caller shows the machine chip itself (inline).
  final bool showMachine;

  static bool has(Exercise e) => !e.isYoga && (e.equipment.trim().isNotEmpty || e.muscles.isNotEmpty);

  @override
  Widget build(BuildContext context) {
    final e = exercise;
    if (!has(e)) return const SizedBox.shrink();
    final shown = e.muscles.take(maxMuscles).toList();
    final more = e.muscles.length - shown.length;
    return Padding(
      key: ValueKey('tags-${e.id}'),
      padding: const EdgeInsets.only(top: 4),
      // Not scrollable: cards swipe sideways to edit / duplicate and the
      // Timeline hero pages sideways; extra chips fade out at the edge.
      child: HChips(
        spacing: 4,
        fade: 16,
        scrollable: false,
        children: [
          if (showMachine && e.equipment.trim().isNotEmpty)
            TagPill(
              key: ValueKey('machine-chip-${e.id}'),
              label: e.equipment.trim(),
              icon: e.isCardio ? Icons.directions_run : Icons.fitness_center,
              strong: true,
              color: color,
            ),
          for (final m in shown) TagPill(label: muscleName(m), color: color),
          if (more > 0) TagPill(label: '+$more', color: color),
        ],
      ),
    );
  }
}

// --------------------------------------------------------- muscle picker

/// Grouped multi-select: one horizontally scrolling row per group (Chest,
/// Back, Shoulders, Arms, Core, Legs, Other). Tapping the group name selects
/// the whole group (or clears it when all were selected). Unknown keys in
/// [selected] are kept and shown in 'Other'.
class MusclePicker extends StatelessWidget {
  const MusclePicker({super.key, required this.selected, required this.onChanged, this.sidePadding = 0});
  final Set<String> selected;
  final ValueChanged<Set<String>> onChanged;
  final double sidePadding;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final t = Theme.of(context).textTheme;
    final unknown = [
      for (final k in selected)
        if (!isKnownMuscle(k)) k,
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final g in muscleGroups)
          Padding(
            padding: const EdgeInsets.only(bottom: 6),
            child: Row(
              children: [
                SizedBox(width: sidePadding),
                InkWell(
                  key: ValueKey('muscle-group-${g.key}'),
                  borderRadius: BorderRadius.circular(8),
                  onTap: () {
                    final keys = musclesInGroup(g.key);
                    final all = keys.every(selected.contains);
                    onChanged(all ? ({...selected}..removeAll(keys)) : {...selected, ...keys});
                  },
                  child: SizedBox(
                    width: 76,
                    height: 40,
                    child: Align(
                      alignment: Alignment.centerLeft,
                      child: Text(
                        g.name,
                        style: t.labelLarge?.copyWith(
                          color: musclesInGroup(g.key).any(selected.contains) ? scheme.primary : scheme.onSurfaceVariant,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                  ),
                ),
                Expanded(
                  child: HChips(
                    spacing: 6,
                    padding: EdgeInsets.only(right: sidePadding),
                    children: [
                      for (final k in musclesInGroup(g.key))
                        FilterChip(
                          key: ValueKey('muscle-$k'),
                          label: Text(muscleName(k)),
                          selected: selected.contains(k),
                          showCheckmark: false,
                          onSelected: (on) => onChanged(on ? {...selected, k} : ({...selected}..remove(k))),
                        ),
                      if (g.key == 'other')
                        for (final k in unknown)
                          FilterChip(
                            key: ValueKey('muscle-$k'),
                            label: Text(muscleName(k)),
                            selected: true,
                            showCheckmark: false,
                            onSelected: (_) => onChanged({...selected}..remove(k)),
                          ),
                    ],
                  ),
                ),
              ],
            ),
          ),
      ],
    );
  }
}

/// A section title used by the editors and flow steps.
class SectionLabel extends StatelessWidget {
  const SectionLabel(this.text, {super.key, this.top = 16, this.trailing});
  final String text;
  final double top;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) => Padding(
    padding: EdgeInsets.only(top: top, bottom: 8),
    child: Row(
      children: [
        Expanded(
          child: Text(
            text,
            style: Theme.of(context).textTheme.titleSmall?.copyWith(
              color: Theme.of(context).colorScheme.primary,
              fontWeight: FontWeight.w700,
            ),
          ),
        ),
        ?trailing,
      ],
    ),
  );
}
