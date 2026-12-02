/// STREAK CALENDAR card (ADDENDUM R item 1): the streak flame count and the
/// current week as one row; swiping DOWN on it (or tapping the handle)
/// expands it into the month calendar (each week row joins its own runs,
/// months page sideways); swiping UP (or the handle) folds it back.
library;

import 'package:flutter/material.dart';

import '../progress/calendar_data.dart';
import '../theme.dart';
import 'frost.dart';
import 'graph_card.dart' show shortMonths;
import 'week_row.dart';

const _monthNames = [
  'January', 'February', 'March', 'April', 'May', 'June', //
  'July', 'August', 'September', 'October', 'November', 'December',
];

/// Clips to the child's height; sideways it lets [overscan] dp through.
class _VerticalClip extends CustomClipper<Rect> {
  const _VerticalClip({required this.overscan});
  final double overscan;

  @override
  Rect getClip(Size size) => Rect.fromLTRB(-overscan, 0, size.width + overscan, size.height);

  @override
  bool shouldReclip(_VerticalClip oldClipper) => oldClipper.overscan != overscan;
}

class StreakCalendarCard extends StatefulWidget {
  const StreakCalendarCard({super.key, required this.model, this.onDayTap, this.initiallyExpanded = false});

  final StreakCalendarModel model;
  final ValueChanged<CalendarDay>? onDayTap;
  final bool initiallyExpanded;

  /// A vertical swipe longer than this (dp) toggles the card.
  static const swipeDistance = 28.0;

  @override
  State<StreakCalendarCard> createState() => StreakCalendarCardState();
}

class StreakCalendarCardState extends State<StreakCalendarCard> {
  static const _pages = 600; // the last page = the current month
  static const _cell = 46.0;
  late bool _expanded = widget.initiallyExpanded;
  PageController? _pc;
  int _offset = 0;

  // Raw pointer tracking (a Listener does not fight the page's scrolling).
  Offset? _down;
  bool _fired = false;

  bool get expanded => _expanded;

  @override
  void dispose() {
    _pc?.dispose();
    super.dispose();
  }

  void toggle([bool? to]) {
    final next = to ?? !_expanded;
    if (next == _expanded) return;
    setState(() {
      _expanded = next;
      // The controller is kept (disposed with the card): the outgoing month
      // still fades out with its PageView attached. A newly mounted month
      // starts on the current month (initialPage); one re-expanded while it
      // was still fading out is jumped back to it.
      _offset = 0;
    });
    final pc = _pc;
    if (next && pc != null && pc.hasClients) pc.jumpToPage(_pages - 1);
  }

  void _move(PointerMoveEvent e) {
    final d = _down;
    if (d == null || _fired) return;
    final delta = e.position - d;
    if (delta.dy.abs() < StreakCalendarCard.swipeDistance || delta.dy.abs() < delta.dx.abs() * 1.4) return;
    _fired = true;
    toggle(delta.dy > 0);
  }

  DateTime _month(int offset) => DateTime(widget.model.today.year, widget.model.today.month + offset);

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final dark = Theme.of(context).brightness == Brightness.dark;
    final m = widget.model;
    final shown = _month(_offset);
    final rows = m.month(shown.year, shown.month).length;
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 6, 12, 6),
      child: Listener(
        onPointerDown: (e) {
          _down = e.position;
          _fired = false;
        },
        onPointerMove: _move,
        onPointerUp: (_) => _down = null,
        onPointerCancel: (_) => _down = null,
        // 0.12.2: the card MASKS its content (Clip.antiAlias on its rounded
        // rect). The week wheel's 3D-turned edge days and the outgoing month
        // used to paint past the card's edge (the wheel's Stack clip only
        // acts on layout overflow, not on transformed children). The border
        // is a foreground decoration so content never covers it.
        child: Container(
          key: const ValueKey('streak-calendar'),
          clipBehavior: Clip.antiAlias,
          decoration: BoxDecoration(
            color: dark ? scheme.surfaceContainer : scheme.surfaceContainerLowest,
            borderRadius: BorderRadius.circular(24),
            boxShadow: dark
                ? null
                : [BoxShadow(color: brandPurple.withValues(alpha: 0.06), blurRadius: 18, offset: const Offset(0, 6))],
          ),
          foregroundDecoration: BoxDecoration(
            borderRadius: BorderRadius.circular(24),
            border: Border.all(color: scheme.outlineVariant.withValues(alpha: dark ? 0.35 : 0.55)),
          ),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(14, 10, 14, 0),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                _header(context, shown),
                const SizedBox(height: 8),
                // The animated boundary clips too: AnimatedSize only clips
                // while GROWING, so a shrinking (collapsing) card would let
                // the outgoing month spill over the handle below. It clips
                // the HEIGHT only: sideways the week wheel's turned edge days
                // may use the card's padding and are masked by the card.
                ClipRect(
                  clipper: const _VerticalClip(overscan: 14),
                  child: AnimatedSize(
                    clipBehavior: Clip.none,
                    duration: const Duration(milliseconds: 280),
                    curve: Curves.easeOutCubic,
                    alignment: Alignment.topCenter,
                    child: AnimatedSwitcher(
                      duration: const Duration(milliseconds: 220),
                      switchInCurve: Curves.easeOut,
                      switchOutCurve: Curves.easeIn,
                      transitionBuilder: (child, a) => FadeTransition(opacity: a, child: child),
                      // Top-aligned, and only the INCOMING view sizes the
                      // switcher: the outgoing view is pinned to the top and
                      // fades while the boundary animates to the new height
                      // (the default centred Stack kept the tall month alive
                      // and floated the week row into its middle). Both are
                      // wrapped in a keyed Positioned (the current one with no
                      // offsets = not positioned) so a view keeps its state
                      // when it turns from incoming to outgoing.
                      layoutBuilder: (current, previous) => Stack(
                        alignment: Alignment.topCenter,
                        clipBehavior: Clip.none,
                        children: [
                          for (final p in previous) Positioned(key: p.key, top: 0, left: 0, right: 0, child: p),
                          if (current != null) Positioned(key: current.key, child: current),
                        ],
                      ),
                      child: _expanded
                          ? KeyedSubtree(key: const ValueKey('month'), child: _monthView(rows))
                          : KeyedSubtree(
                              key: const ValueKey('week'),
                              child: StreakWeekRow(model: m, onTap: widget.onDayTap),
                            ),
                    ),
                  ),
                ),
                _handle(scheme),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _header(BuildContext context, DateTime shown) {
    final m = widget.model;
    final scheme = Theme.of(context).colorScheme;
    final t = Theme.of(context).textTheme;
    final alive = m.streak > 0;
    return Row(
      children: [
        Semantics(
          label: '${m.streak} day streak',
          excludeSemantics: true,
          child: Row(
            key: const ValueKey('calendar-flame'),
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                alive ? Icons.local_fire_department : Icons.local_fire_department_outlined,
                color: alive ? const Color(0xFFFF8A00) : scheme.outline,
                size: 26,
              ),
              const SizedBox(width: 2),
              Text('${m.streak}', style: t.titleLarge?.copyWith(fontWeight: FontWeight.w900, height: 1)),
            ],
          ),
        ),
        const SizedBox(width: 10),
        FrostBadge(used: m.restUsed, budget: m.restPerMonth),
        const Spacer(),
        AnimatedOpacity(
          opacity: _expanded ? 1 : 0,
          duration: const Duration(milliseconds: 200),
          child: Text(
            _expanded
                ? (shown.year == m.today.year
                      ? _monthNames[shown.month - 1]
                      : '${_monthNames[shown.month - 1]} ${shown.year}')
                : '',
            key: const ValueKey('calendar-month'),
            style: t.titleSmall?.copyWith(fontWeight: FontWeight.w800),
          ),
        ),
        if (!_expanded)
          Text(
            '${shortMonths[m.today.month - 1]} ${m.today.year}',
            style: t.labelMedium?.copyWith(color: scheme.onSurfaceVariant, fontWeight: FontWeight.w600),
          ),
      ],
    );
  }

  Widget _handle(ColorScheme scheme) => Semantics(
    button: true,
    label: _expanded ? 'Show this week only' : 'Show the whole month',
    excludeSemantics: true,
    child: InkWell(
      key: const ValueKey('calendar-handle'),
      onTap: toggle,
      enableFeedback: false,
      borderRadius: BorderRadius.circular(12),
      child: SizedBox(
        height: 26,
        width: double.infinity,
        child: Center(
          child: AnimatedRotation(
            turns: _expanded ? 0.5 : 0,
            duration: const Duration(milliseconds: 250),
            child: Icon(Icons.keyboard_arrow_down_rounded, color: scheme.onSurfaceVariant, size: 22),
          ),
        ),
      ),
    ),
  );

  Widget _monthView(int rows) {
    final m = widget.model;
    _pc ??= PageController(initialPage: _pages - 1);
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        WeekdayHeader(today: _offset == 0 ? m.today.weekday : null),
        const SizedBox(height: 4),
        AnimatedContainer(
          duration: const Duration(milliseconds: 220),
          curve: Curves.easeOutCubic,
          height: _cell * rows,
          child: PageView.builder(
            controller: _pc,
            itemCount: _pages,
            onPageChanged: (p) => setState(() => _offset = p - (_pages - 1)),
            itemBuilder: (context, p) {
              final mm = _month(p - (_pages - 1));
              final weeks = m.month(mm.year, mm.month);
              return ClipRect(
                child: OverflowBox(
                  alignment: Alignment.topCenter,
                  minHeight: 0,
                  maxHeight: _cell * 6,
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [for (final w in weeks) CalendarRow(cells: w, height: _cell, onTap: widget.onDayTap)],
                  ),
                ),
              );
            },
          ),
        ),
      ],
    );
  }
}
