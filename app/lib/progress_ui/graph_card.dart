/// Shared pieces of the Progress graphs: the card shell (icon + one word +
/// an optional toggle), colour-dot chips, the small colour key and a compact
/// two/three-way toggle. Purple-blue, light and dark.
library;

import 'package:flutter/material.dart';

import '../session_style.dart' show sessionColor;
import '../theme.dart';
import '../workout_model.dart' show neutralColor;

/// A session colour for the graphs: ad-hoc workouts (neutral grey) use the
/// brand violet instead so a graph never looks greyed out.
Color graphColor(String? hex) =>
    hex == null || hex.toUpperCase() == neutralColor ? brandViolet : sessionColor(hex);

class GraphCard extends StatelessWidget {
  const GraphCard({
    super.key,
    required this.icon,
    required this.title,
    required this.child,
    this.trailing,
    this.padding = const EdgeInsets.fromLTRB(16, 12, 16, 14),
    this.emphasis = 0.5,
  });

  final IconData icon;
  final String title;
  final Widget child;
  final Widget? trailing;
  final EdgeInsets padding;

  /// 0..1: how much data stands behind the card (0.9.2 data priority). A
  /// rich card gets a bigger badge, a stronger title and a purple frame.
  final double emphasis;

  /// At or above this the card is a HERO (the richest data).
  static const heroEmphasis = 0.75;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final dark = Theme.of(context).brightness == Brightness.dark;
    final t = Theme.of(context).textTheme;
    final e = emphasis.clamp(0.0, 1.0);
    final hero = e >= heroEmphasis;
    final badge = 26 + 10 * e;
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 6, 12, 6),
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: dark ? scheme.surfaceContainer : scheme.surfaceContainerLowest,
          borderRadius: BorderRadius.circular(24),
          border: hero
              ? Border.all(color: brandViolet.withValues(alpha: dark ? 0.75 : 0.55), width: 1.6)
              : Border.all(color: scheme.outlineVariant.withValues(alpha: dark ? 0.35 : 0.55)),
          boxShadow: dark
              ? (hero ? [BoxShadow(color: brandPurple.withValues(alpha: 0.25), blurRadius: 22)] : null)
              : [
                  BoxShadow(
                    color: brandPurple.withValues(alpha: 0.04 + 0.10 * e),
                    blurRadius: 14 + 12 * e,
                    offset: const Offset(0, 6),
                  ),
                ],
        ),
        child: Padding(
          padding: padding,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                children: [
                  Container(
                    width: badge,
                    height: badge,
                    decoration: const BoxDecoration(shape: BoxShape.circle, gradient: brandGradient),
                    child: Icon(icon, size: badge * 0.56, color: Colors.white),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      title,
                      style: (hero ? t.titleMedium : t.titleSmall)?.copyWith(
                        fontWeight: FontWeight.w800,
                        letterSpacing: 0.1,
                      ),
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  ?trailing,
                ],
              ),
              const SizedBox(height: 10),
              child,
            ],
          ),
        ),
      ),
    );
  }
}

/// A choice chip with a colour dot (session / exercise pickers).
class DotChip extends StatelessWidget {
  const DotChip({
    super.key,
    required this.label,
    required this.selected,
    required this.onTap,
    this.color,
    this.icon,
    this.count,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;
  final Color? color;
  final IconData? icon;

  /// Small count badge (how much data is behind the chip).
  final int? count;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final c = color ?? brandViolet;
    final fg = selected ? Colors.white : scheme.onSurface;
    return Semantics(
      selected: selected,
      button: true,
      label: count == null ? label : '$label, $count',
      excludeSemantics: true,
      child: Material(
        color: selected ? c : scheme.surfaceContainerHigh,
        shape: const StadiumBorder(),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          enableFeedback: false,
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 36),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (icon != null)
                    Icon(icon, size: 16, color: selected ? Colors.white : c)
                  else
                    Container(
                      width: 10,
                      height: 10,
                      decoration: BoxDecoration(
                        color: selected ? Colors.white : c,
                        shape: BoxShape.circle,
                      ),
                    ),
                  const SizedBox(width: 7),
                  ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 160),
                    child: Text(
                      label,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(color: fg, fontWeight: FontWeight.w700, fontSize: 13),
                    ),
                  ),
                  if (count != null) ...[
                    const SizedBox(width: 6),
                    CountBadge(count!, onColor: selected),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// A small number pill ("12"): how many entries are behind a chip / row.
class CountBadge extends StatelessWidget {
  const CountBadge(this.count, {super.key, this.onColor = false});
  final int count;

  /// On a filled (selected) chip: white translucent.
  final bool onColor;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      constraints: const BoxConstraints(minWidth: 20),
      padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
      decoration: BoxDecoration(
        color: onColor ? Colors.white.withValues(alpha: 0.25) : scheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(9),
      ),
      child: Text(
        count > 999 ? '999+' : '$count',
        textAlign: TextAlign.center,
        style: TextStyle(
          fontSize: 11,
          fontWeight: FontWeight.w800,
          height: 1.3,
          color: onColor ? Colors.white : scheme.onSurfaceVariant,
        ),
      ),
    );
  }
}

/// A section without data: ONE small hint row instead of an empty graph.
class HintRow extends StatelessWidget {
  const HintRow({super.key, required this.icon, required this.text});
  final IconData icon;
  final String text;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 3, 12, 3),
      child: Container(
        constraints: const BoxConstraints(minHeight: 44),
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: scheme.outlineVariant.withValues(alpha: 0.6)),
        ),
        child: Row(
          children: [
            Icon(icon, size: 18, color: scheme.outline),
            const SizedBox(width: 10),
            Expanded(
              child: Text(text, style: TextStyle(color: scheme.onSurfaceVariant, fontSize: 13)),
            ),
          ],
        ),
      ),
    );
  }
}

/// Scrolls its child into view (centred) in the enclosing horizontal chip
/// row once it appears: the selected chip is never hidden off-screen.
class RevealOnce extends StatefulWidget {
  const RevealOnce({super.key, required this.child});
  final Widget child;

  @override
  State<RevealOnce> createState() => _RevealOnceState();
}

class _RevealOnceState extends State<RevealOnce> {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      // Only the chip row scrolls (never the page around it).
      final s = Scrollable.maybeOf(context);
      final ro = context.findRenderObject();
      if (s == null || ro == null || s.position.axis != Axis.horizontal) return;
      s.position.ensureVisible(
        ro,
        alignment: 0.5,
        duration: const Duration(milliseconds: 220),
        curve: Curves.easeOutCubic,
      );
    });
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

/// A small colour key: dots with names, wrapped.
class ColorKey extends StatelessWidget {
  const ColorKey(this.items, {super.key});
  final List<({Color color, String label})> items;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final st = Theme.of(context).textTheme.labelSmall?.copyWith(color: scheme.onSurfaceVariant);
    return Wrap(
      spacing: 12,
      runSpacing: 4,
      children: [
        for (final i in items)
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 9,
                height: 9,
                decoration: BoxDecoration(color: i.color, borderRadius: BorderRadius.circular(3)),
              ),
              const SizedBox(width: 5),
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 140),
                child: Text(i.label, style: st, overflow: TextOverflow.ellipsis),
              ),
            ],
          ),
      ],
    );
  }
}

/// A compact segmented toggle ("Week | Month", "Top | Volume").
class MiniToggle<T> extends StatelessWidget {
  const MiniToggle({
    super.key,
    required this.values,
    required this.value,
    required this.label,
    required this.onChanged,
  });

  final List<T> values;
  final T value;
  final String Function(T) label;
  final ValueChanged<T> onChanged;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.all(3),
      decoration: BoxDecoration(color: scheme.surfaceContainerHigh, borderRadius: BorderRadius.circular(20)),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (final v in values)
            Semantics(
              selected: v == value,
              button: true,
              child: GestureDetector(
                key: ValueKey('toggle-${label(v)}'),
                onTap: () => onChanged(v),
                behavior: HitTestBehavior.opaque,
                child: AnimatedContainer(
                  duration: const Duration(milliseconds: 200),
                  curve: Curves.easeOut,
                  constraints: const BoxConstraints(minHeight: 30, minWidth: 44),
                  alignment: Alignment.center,
                  padding: const EdgeInsets.symmetric(horizontal: 10),
                  decoration: BoxDecoration(
                    gradient: v == value ? brandGradient : null,
                    borderRadius: BorderRadius.circular(16),
                  ),
                  child: Text(
                    label(v),
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w700,
                      color: v == value ? Colors.white : scheme.onSurfaceVariant,
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// A calm empty state inside a graph card (icon + a few words).
class GraphEmpty extends StatelessWidget {
  const GraphEmpty(this.icon, this.text, {super.key, this.height = 120});
  final IconData icon;
  final String text;
  final double height;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return SizedBox(
      height: height,
      child: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, color: scheme.outline, size: 30),
            const SizedBox(height: 6),
            Text(text, style: TextStyle(color: scheme.onSurfaceVariant), textAlign: TextAlign.center),
          ],
        ),
      ),
    );
  }
}

const shortMonths = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];

/// "2026-10-03" -> "3 Oct".
String shortDate(String iso) {
  final d = DateTime.tryParse(iso);
  return d == null ? iso : '${d.day} ${shortMonths[d.month - 1]}';
}
