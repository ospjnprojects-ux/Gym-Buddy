/// TODAY in the wheel (ADDENDUM Q): the "TODAY" header that groups today's
/// rows and the large empty card of a day with nothing planned. Today's
/// workouts themselves are [ExpandingSessionCard]s pinned open (one large
/// row each, consecutive in the wheel; 0.9.0 removed the horizontal pager
/// and the collapsing hero sliver).
library;

import 'package:flutter/material.dart';

import '../day_marks.dart';
import '../nfc_scan.dart' show NfcScanHandler;
import '../nfc_ui.dart' show CheckedInChip;
import '../theme.dart';
import 'day_bars.dart';
import 'feel.dart';

/// Height of the "TODAY" label row above each of today's cards.
const heroHeaderHeight = dayHeaderHeight;

/// What the empty card offers.
class HeroEmptyActions {
  const HeroEmptyActions({required this.pickSession, required this.startEmpty, required this.plan});
  final VoidCallback pickSession, startEmpty, plan;
}

/// "TODAY  Tue 6 Oct" (+ "2 of 3" with several workouts) and, on the first
/// of today's rows, the "+" that adds to today.
class TodayHeader extends StatelessWidget {
  const TodayHeader({super.key, required this.date, required this.ctx, this.index = 0, this.count = 1});
  final String date;
  final TimelineCtx ctx;
  final int index, count;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final t = Theme.of(context).textTheme;
    return HeaderBand(
      child: SizedBox(
        height: heroHeaderHeight,
        child: Row(
          children: [
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 3),
              decoration: BoxDecoration(color: scheme.primary, borderRadius: BorderRadius.circular(10)),
              child: Text(
                'TODAY',
                style: t.labelMedium?.copyWith(color: scheme.onPrimary, fontWeight: FontWeight.w900, letterSpacing: 1.2),
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                index == 0 ? dayLabel(date) : 'Workout ${index + 1}',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: t.labelLarge?.copyWith(color: scheme.onSurfaceVariant, letterSpacing: 0.3),
              ),
            ),
            // ADDENDUM T: "Checked in at <gym>" while an NFC check-in is active.
            if (index == 0) CheckedInChip(onTap: () => NfcScanHandler(context).showCurrent()),
            if (count > 1)
              Padding(
                padding: const EdgeInsets.only(right: 4),
                child: Text(
                  '${index + 1} of $count',
                  key: ValueKey('today-index-$index'),
                  style: t.labelMedium?.copyWith(color: scheme.primary, fontWeight: FontWeight.w800),
                ),
              ),
            if (index == 0)
              IconButton(
                key: const ValueKey('add-today'),
                tooltip: 'Add to today',
                onPressed: () => ctx.add(date),
                visualDensity: VisualDensity.compact,
                iconSize: 22,
                color: scheme.primary,
                icon: const Icon(Icons.add_circle),
              )
            else
              const SizedBox(width: 8),
          ],
        ),
      ),
    );
  }
}

/// The countdown / ETA line near the expected gym time ("Leave in 18 min,
/// 22 min drive") on today's empty card (0.11.0).
class EtaPill extends StatelessWidget {
  const EtaPill({super.key = const ValueKey('hero-eta'), required this.text});
  final String text;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
      decoration: BoxDecoration(
        color: scheme.primary.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: scheme.primary.withValues(alpha: 0.35)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.near_me_rounded, size: 16, color: scheme.primary),
          const SizedBox(width: 6),
          Flexible(
            child: Text(
              text,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(color: scheme.primary, fontWeight: FontWeight.w800, fontSize: 14),
            ),
          ),
        ],
      ),
    );
  }
}

/// Today with nothing planned: the large dashed card with the ways in.
class EmptyTodayCard extends StatelessWidget {
  const EmptyTodayCard({super.key, required this.mark, required this.actions, required this.ctx});
  final DayMark? mark;
  final HeroEmptyActions actions;
  final TimelineCtx ctx;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final dark = Theme.of(context).brightness == Brightness.dark;
    const radius = largeRadius;
    final top = dark
        ? Color.alphaBlend(scheme.primary.withValues(alpha: 0.16), scheme.surface)
        : Color.alphaBlend(scheme.primary.withValues(alpha: 0.08), scheme.surface);
    final bottom = dark
        ? Color.alphaBlend(scheme.tertiary.withValues(alpha: 0.10), scheme.surface)
        : Color.alphaBlend(scheme.tertiary.withValues(alpha: 0.06), scheme.surface);
    return CustomPaint(
      key: const ValueKey('today-empty'),
      foregroundPainter: DashedRRectPainter(color: scheme.primary.withValues(alpha: 0.45), radius: radius, dash: 8, gap: 6),
      child: DecoratedBox(
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(radius),
          gradient: LinearGradient(begin: Alignment.topCenter, end: Alignment.bottomCenter, colors: [top, bottom]),
        ),
        child: _EmptyLarge(mark: mark, actions: actions, ctx: ctx),
      ),
    );
  }
}

class _EmptyLarge extends StatelessWidget {
  const _EmptyLarge({required this.mark, required this.actions, required this.ctx});
  final DayMark? mark;
  final HeroEmptyActions actions;
  final TimelineCtx ctx;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final t = Theme.of(context).textTheme;
    final m = mark;
    final eta = m == null ? ctx.gym?.heroLine : null; // 0.11.0 countdown / ETA
    final title = m == null ? 'Nothing planned yet' : markLabel(m.kind);
    final sub = m == null ? 'Pick a session, start fresh, or plan ahead.' : 'Enjoy it - or change your mind below.';
    return Padding(
      padding: const EdgeInsets.fromLTRB(18, 16, 18, 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Expanded(
            child: LayoutBuilder(
              builder: (context, box) {
                final icon = (box.maxHeight - 110).clamp(44.0, 88.0);
                return SingleChildScrollView(
                  physics: const NeverScrollableScrollPhysics(),
                  child: ConstrainedBox(
                    constraints: BoxConstraints(minHeight: box.maxHeight),
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        if (m != null) ...[
                          MarkPill(mark: m, onTap: () => ctx.mark(m.date, m)),
                          const SizedBox(height: 14),
                        ] else ...[
                          Container(
                            width: icon,
                            height: icon,
                            decoration: BoxDecoration(
                              shape: BoxShape.circle,
                              gradient: brandGradient,
                              boxShadow: [
                                BoxShadow(color: brandPurple.withValues(alpha: 0.35), blurRadius: 18, offset: const Offset(0, 6)),
                              ],
                            ),
                            child: Icon(Icons.bolt_rounded, color: Colors.white, size: icon * 0.55),
                          ),
                          const SizedBox(height: 14),
                        ],
                        Text(
                          title,
                          textAlign: TextAlign.center,
                          style: t.headlineSmall?.copyWith(fontWeight: FontWeight.w800, color: scheme.onSurface),
                        ),
                        const SizedBox(height: 6),
                        Text(sub, textAlign: TextAlign.center, style: t.bodyMedium?.copyWith(color: scheme.onSurfaceVariant)),
                        if (eta != null) ...[const SizedBox(height: 10), EtaPill(text: eta)],
                      ],
                    ),
                  ),
                );
              },
            ),
          ),
          const SizedBox(height: 10),
          FilledButton.icon(
            key: const ValueKey('hero-pick'),
            style: FilledButton.styleFrom(
              minimumSize: const Size.fromHeight(52),
              textStyle: t.labelLarge?.copyWith(fontSize: 17, fontWeight: FontWeight.w700),
            ),
            onPressed: actions.pickSession,
            icon: const Icon(Icons.auto_awesome_motion),
            label: const Text('Pick a session'),
          ),
          const SizedBox(height: 4),
          Wrap(
            alignment: WrapAlignment.center,
            spacing: 4,
            children: [
              TextButton.icon(
                key: const ValueKey('hero-empty-start'),
                onPressed: actions.startEmpty,
                icon: const Icon(Icons.play_arrow_rounded),
                label: const Text('Start empty workout'),
              ),
              TextButton.icon(
                key: const ValueKey('hero-plan'),
                onPressed: actions.plan,
                icon: const Icon(Icons.event_outlined),
                label: const Text('Plan something'),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
