/// THE WEEK ROW (ADDENDUM R item 1): one calendar row of seven days where
/// runs of two or more consecutive workout days are JOINED by one
/// continuous purple-blue pill (Duolingo style), single workout days are a
/// gradient circle, rest / excused days are ice, missed and untracked days
/// muted, today has a ring.
///
/// 0.9.0: [StreakWeekRow] is a HORIZONTAL WHEEL (the Timeline's wheel math
/// turned sideways); the month calendar reuses [CalendarRow] per week.
library;

import 'package:flutter/gestures.dart' show DragStartBehavior;
import 'package:flutter/material.dart';

import '../edge_swipe.dart';
import '../progress/calendar_data.dart';
import '../theme.dart';
import '../timeline/color_engine.dart' show argb, onTintColor, parseHex, tintFor;
import '../today/feel.dart';
import '../today/timeline_physics.dart' show SnapSimulation, flingSteps;
import '../wheel/wheel_math.dart';

const weekdayLetters = ['M', 'T', 'W', 'T', 'F', 'S', 'S'];

/// The Timeline's rest-day (ice) colour (lib/today/day_bars.dart markColor).
const iceHex = '#5BB8E8';

/// Ice (frost) style of a frozen rest day, light / dark: exactly the tint and
/// ink the Timeline's rest mark uses (color_engine tintFor / onTintColor), so
/// the week row, the month calendar, the frost badge and the Timeline match.
class IceStyle {
  const IceStyle(this.fill, this.border, this.ink);
  final Color fill, border, ink;

  static IceStyle of(BuildContext context) {
    final b = Theme.of(context).brightness;
    return IceStyle(Color(tintFor(iceHex, b)), Color(argb(parseHex(iceHex)!)), Color(onTintColor(iceHex, b)));
  }
}

/// One row of up to seven cells (null = blank) with its joined runs.
class CalendarRow extends StatelessWidget {
  const CalendarRow({
    super.key,
    required this.cells,
    this.height = 46,
    this.onTap,
    this.animate = true,
  });

  final List<CalendarDay?> cells;
  final double height;
  final ValueChanged<CalendarDay>? onTap;

  /// The pills grow in from their first day (short entrance).
  final bool animate;

  @override
  Widget build(BuildContext context) {
    final runs = rowRuns(cells);
    final inRun = <int>{
      for (final r in runs)
        for (var i = r.start; i <= r.end; i++) i,
    };
    final d = (height - 8).clamp(24.0, 44.0);
    return Semantics(
      container: true,
      label: StreakCalendarModel.describeRow(cells),
      child: SizedBox(
        height: height,
        child: LayoutBuilder(
          builder: (context, c) {
            final slot = c.maxWidth / cells.length;
            final diameter = d.clamp(0.0, slot - 4).toDouble();
            final inset = (slot - diameter) / 2;
            return Stack(
              children: [
                for (final r in runs)
                  Positioned(
                    left: r.start * slot + inset,
                    top: (height - diameter) / 2,
                    height: diameter,
                    width: (r.end - r.start + 1) * slot - 2 * inset,
                    child: _RunPill(animate: animate, key: ValueKey('run-${cells[r.start]!.iso}')),
                  ),
                Row(
                  children: [
                    for (var i = 0; i < cells.length; i++)
                      SizedBox(
                        width: slot,
                        height: height,
                        child: cells[i] == null
                            ? null
                            : DayCell(
                                day: cells[i]!,
                                diameter: diameter,
                                joined: inRun.contains(i),
                                onTap: onTap == null ? null : () => onTap!(cells[i]!),
                              ),
                      ),
                  ],
                ),
              ],
            );
          },
        ),
      ),
    );
  }
}

class _RunPill extends StatelessWidget {
  const _RunPill({super.key, required this.animate});
  final bool animate;

  @override
  Widget build(BuildContext context) {
    final pill = DecoratedBox(
      decoration: BoxDecoration(
        gradient: const LinearGradient(colors: [brandPurple, brandViolet, brandBlue]),
        borderRadius: BorderRadius.circular(40),
        boxShadow: [BoxShadow(color: brandPurple.withValues(alpha: 0.30), blurRadius: 8, offset: const Offset(0, 3))],
      ),
    );
    if (!animate || (MediaQuery.maybeDisableAnimationsOf(context) ?? false)) return pill;
    return TweenAnimationBuilder<double>(
      tween: Tween(begin: 0.0, end: 1.0),
      duration: const Duration(milliseconds: 480),
      curve: Curves.easeOutCubic,
      builder: (context, v, child) => Align(
        alignment: Alignment.centerLeft,
        child: FractionallySizedBox(widthFactor: 0.25 + 0.75 * v, heightFactor: 1, child: child),
      ),
      child: pill,
    );
  }
}

/// One day: number in a circle styled by its [CalendarDay.kind].
class DayCell extends StatelessWidget {
  const DayCell({
    super.key,
    required this.day,
    required this.diameter,
    this.joined = false,
    this.onTap,
  });

  final CalendarDay day;
  final double diameter;

  /// Part of a joined run: the pill behind it is the fill.
  final bool joined;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final ice = IceStyle.of(context);
    final k = day.kind;
    BoxDecoration? deco;
    Color ink;
    var weight = FontWeight.w600;
    Widget? badge;
    switch (k) {
      case DayKind.workout:
        ink = Colors.white;
        weight = FontWeight.w800;
        if (!joined) {
          deco = BoxDecoration(
            shape: BoxShape.circle,
            gradient: brandGradient,
            boxShadow: [BoxShadow(color: brandPurple.withValues(alpha: 0.28), blurRadius: 6, offset: const Offset(0, 2))],
          );
        }
      case DayKind.rest:
      case DayKind.excused:
        ink = ice.ink;
        weight = FontWeight.w700;
        deco = BoxDecoration(
          shape: BoxShape.circle,
          color: k == DayKind.rest ? ice.fill : ice.fill.withValues(alpha: 0.6),
          border: Border.all(color: ice.border.withValues(alpha: k == DayKind.rest ? 1 : 0.6), width: 1.6),
        );
        badge = Icon(Icons.ac_unit, size: diameter * 0.30, color: ice.border);
      case DayKind.missed:
        ink = scheme.onSurfaceVariant.withValues(alpha: 0.55);
        badge = Container(
          width: 4,
          height: 4,
          decoration: BoxDecoration(color: scheme.outline.withValues(alpha: 0.7), shape: BoxShape.circle),
        );
      case DayKind.untracked:
        ink = scheme.onSurfaceVariant.withValues(alpha: 0.5);
      case DayKind.today:
        ink = scheme.primary;
        weight = FontWeight.w800;
      case DayKind.future:
        ink = scheme.onSurface.withValues(alpha: 0.72);
    }
    if (day.isToday) {
      final ring = Border.all(color: k == DayKind.workout ? scheme.surface : scheme.primary, width: 2.4);
      deco = (deco ?? const BoxDecoration(shape: BoxShape.circle)).copyWith(border: ring);
    }
    final circle = Container(
      width: diameter,
      height: diameter,
      alignment: Alignment.center,
      decoration: deco,
      child: Text(
        '${day.date.day}',
        style: TextStyle(color: ink, fontWeight: weight, fontSize: diameter * 0.36, height: 1),
      ),
    );
    return Semantics(
      excludeSemantics: true,
      button: onTap != null,
      child: InkResponse(
        key: ValueKey('day-${day.iso}'),
        onTap: onTap,
        enableFeedback: false,
        radius: diameter / 2 + 4,
        child: Center(
          child: Stack(
            clipBehavior: Clip.none,
            alignment: Alignment.center,
            children: [
              circle,
              if (badge != null && isFrozen(k))
                Positioned(top: -diameter * 0.10, right: -diameter * 0.10, child: _IceBadge(ice: ice, child: badge)),
              if (badge != null && k == DayKind.missed) Positioned(bottom: diameter * 0.12, child: badge),
            ],
          ),
        ),
      ),
    );
  }
}

class _IceBadge extends StatelessWidget {
  const _IceBadge({required this.ice, required this.child});
  final IceStyle ice;
  final Widget child;

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.all(1.5),
    decoration: BoxDecoration(color: Theme.of(context).colorScheme.surface, shape: BoxShape.circle),
    child: child,
  );
}

/// The weekday letters above a row (Monday first).
class WeekdayHeader extends StatelessWidget {
  const WeekdayHeader({super.key, this.today});

  /// Highlights today's weekday (1..7).
  final int? today;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final st = Theme.of(context).textTheme.labelSmall;
    return ExcludeSemantics(
      child: Row(
        children: [
          for (var i = 0; i < 7; i++)
            Expanded(
              child: Text(
                weekdayLetters[i],
                textAlign: TextAlign.center,
                style: st?.copyWith(
                  color: today == i + 1 ? scheme.primary : scheme.onSurfaceVariant,
                  fontWeight: today == i + 1 ? FontWeight.w900 : FontWeight.w600,
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// Days of the week wheel: [weeksBack] weeks before this one up to Sunday
/// (and at least three days after today, so today can sit in the middle).
List<CalendarDay> weekWheelDays(StreakCalendarModel m, {int weeksBack = 3}) {
  final start = mondayOf(m.today).subtract(Duration(days: 7 * weeksBack));
  final sunday = mondayOf(m.today).add(const Duration(days: 6));
  final min = m.today.add(const Duration(days: 3));
  final end = sunday.isBefore(min) ? min : sunday;
  return [
    for (var d = start; !d.isAfter(end); d = DateTime(d.year, d.month, d.day + 1)) m.day(d),
  ];
}

/// Cells visible across the width: today flat in the middle, three days on
/// each side curving away, a hint of the fourth.
const weekWheelSlots = 5.5;

/// THE WEEK ROW WHEEL (ADDENDUM Q item 5 / R item 1): the days around today
/// as a HORIZONTAL wheel with the Timeline's math ([solveWheel], horizontal
/// axis): today flat in the middle, the days towards the left / right edges
/// turned away in 3D (smaller, squashed, fainter). Swipe sideways to look at
/// the past weeks; a release snaps a day onto the middle (rigid, no bounce;
/// swipes from the Android back-gesture edge are ignored). Runs of two or
/// more workout days are JOINED by one continuous pill, drawn in pieces per
/// day with each day's transform so it bends with the wheel. Tap a day for
/// its details. The card around it still expands to the month on a swipe
/// down (streak_calendar.dart).
class StreakWeekRow extends StatefulWidget {
  const StreakWeekRow({super.key, required this.model, this.onTap, this.height = 48, this.weeksBack = 3});
  final StreakCalendarModel model;
  final ValueChanged<CalendarDay>? onTap;
  final double height;
  final int weeksBack;

  @override
  State<StreakWeekRow> createState() => StreakWeekRowState();
}

class StreakWeekRowState extends State<StreakWeekRow> with SingleTickerProviderStateMixin {
  late List<CalendarDay> _days;
  late List<bool> _joinL, _joinR;
  late Map<int, double> _runPos; // cell -> 0..1 along its run (pill gradient)
  late final AnimationController _c = AnimationController.unbounded(vsync: this);
  double _slot = 0;
  bool _edge = false;

  /// Index (fractional while moving) of the day in the middle.
  double get centre => _slot <= 0 ? _todayIndex.toDouble() : (_c.value - _slot / 2) / _slot;

  int get _todayIndex => _days.indexWhere((d) => d.isToday).clamp(0, _days.length - 1);

  @override
  void initState() {
    super.initState();
    _setDays();
  }

  @override
  void didUpdateWidget(StreakWeekRow oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.model != widget.model || oldWidget.weeksBack != widget.weeksBack) {
      _setDays();
      _slot = 0; // re-centre on today at the next layout
    }
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  void _setDays() {
    _days = weekWheelDays(widget.model, weeksBack: widget.weeksBack);
    final active = [for (final d in _days) d.active];
    _joinL = List.filled(_days.length, false);
    _joinR = List.filled(_days.length, false);
    _runPos = {};
    for (final r in joinRuns(active)) {
      for (var i = r.start; i <= r.end; i++) {
        _joinL[i] = i > r.start;
        _joinR[i] = i < r.end;
        _runPos[i] = r.end == r.start ? 0 : (i - r.start) / (r.end - r.start);
      }
    }
  }

  double _anchor(int i) => (i + 0.5) * _slot;

  void _drag(DragUpdateDetails d) {
    if (_edge || _slot <= 0) return;
    _c.stop();
    _c.value = (_c.value - d.delta.dx).clamp(_anchor(0), _anchor(_days.length - 1));
  }

  void _release(DragEndDetails d) {
    if (_edge || _slot <= 0) return;
    final v = -(d.primaryVelocity ?? 0); // content velocity (px/s)
    final at = centre;
    final steps = flingSteps(v.abs());
    var target = steps == 0 ? at.round() : (v > 0 ? at.floor() + steps : at.ceil() - steps);
    target = target.clamp(0, _days.length - 1);
    final to = _anchor(target);
    if ((to - _c.value).abs() < 0.5) {
      _c.value = to;
      return;
    }
    if (MediaQuery.disableAnimationsOf(context)) {
      _c.value = to;
    } else {
      _c.animateWith(SnapSimulation(from: _c.value, target: to, velocity: v));
    }
  }

  @override
  Widget build(BuildContext context) {
    final style = MediaQuery.disableAnimationsOf(context) ? weekWheel.copyWith(flat: true) : weekWheel;
    final h = widget.height + 18;
    final week = widget.model.week();
    return Semantics(
      container: true,
      label: StreakCalendarModel.describeRow(week),
      child: GestureDetector(
        key: const ValueKey('streak-week-row'),
        behavior: HitTestBehavior.opaque,
        dragStartBehavior: DragStartBehavior.down,
        onHorizontalDragStart: (d) => _edge = dragStartsAtEdge(context, d),
        onHorizontalDragUpdate: _drag,
        onHorizontalDragEnd: _release,
        child: SizedBox(
          height: h,
          child: LayoutBuilder(
            builder: (context, box) {
              final width = box.maxWidth;
              final slot = width / weekWheelSlots;
              if (slot != _slot) {
                final at = _slot <= 0 ? _todayIndex.toDouble() : centre;
                _slot = slot;
                _c.value = (at + 0.5) * slot;
              }
              final strip = WheelStrip(keys: [for (final d in _days) d.iso], extents: List.filled(_days.length, slot));
              return AnimatedBuilder(
                animation: _c,
                builder: (context, _) {
                  final frame = solveWheel(strip: strip, pixels: _c.value, viewport: width, style: style);
                  return Stack(
                    clipBehavior: Clip.hardEdge,
                    children: [
                      for (final it in frame.paintOrder)
                        Positioned(
                          left: 0,
                          top: 0,
                          width: slot,
                          height: h,
                          child: Transform(
                            transform: it.matrix(cross: h, mid: width / 2, axis: WheelAxis.horizontal),
                            child: Opacity(
                              opacity: it.opacity,
                              child: _WheelDay(
                                day: _days[it.index],
                                height: widget.height,
                                joinLeft: _joinL[it.index],
                                joinRight: _joinR[it.index],
                                runPos: _runPos[it.index],
                                runKey: _joinR[it.index] && !_joinL[it.index],
                                onTap: widget.onTap,
                              ),
                            ),
                          ),
                        ),
                    ],
                  );
                },
              );
            },
          ),
        ),
      ),
    );
  }
}

const _runColors = [brandPurple, brandViolet, brandBlue];

Color _runColor(double t) {
  final x = t.clamp(0.0, 1.0) * (_runColors.length - 1);
  final i = x.floor().clamp(0, _runColors.length - 2);
  return Color.lerp(_runColors[i], _runColors[i + 1], x - i)!;
}

/// One day of the wheel: its weekday letter, its piece of a joined run and
/// its circle.
class _WheelDay extends StatelessWidget {
  const _WheelDay({
    required this.day,
    required this.height,
    required this.joinLeft,
    required this.joinRight,
    required this.runPos,
    required this.runKey,
    this.onTap,
  });
  final CalendarDay day;
  final double height;
  final bool joinLeft, joinRight, runKey;
  final double? runPos;
  final ValueChanged<CalendarDay>? onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final st = Theme.of(context).textTheme.labelSmall;
    final today = day.isToday;
    return LayoutBuilder(
      builder: (context, box) {
        final slot = box.maxWidth;
        final diameter = (height - 8).clamp(24.0, 44.0).clamp(0.0, slot - 6).toDouble();
        final joined = joinLeft || joinRight;
        return Column(
          children: [
            SizedBox(
              height: 18,
              child: Text(
                weekdayLetters[day.date.weekday - 1],
                style: st?.copyWith(
                  color: today ? scheme.primary : scheme.onSurfaceVariant,
                  fontWeight: today ? FontWeight.w900 : FontWeight.w600,
                ),
              ),
            ),
            SizedBox(
              height: height,
              child: Stack(
                alignment: Alignment.center,
                children: [
                  if (joined && runPos != null)
                    Positioned(
                      key: runKey ? ValueKey('run-${day.iso}') : null,
                      // Pieces overlap their neighbours: one ribbon, no seams.
                      left: joinLeft ? -2 : (slot - diameter) / 2,
                      right: joinRight ? -2 : (slot - diameter) / 2,
                      top: (height - diameter) / 2,
                      height: diameter,
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          gradient: LinearGradient(
                            colors: [
                              _runColor(runPos! - (joinLeft ? 0.12 : 0)),
                              _runColor(runPos! + (joinRight ? 0.12 : 0)),
                            ],
                          ),
                          borderRadius: BorderRadius.horizontal(
                            left: Radius.circular(joinLeft ? 0 : diameter / 2),
                            right: Radius.circular(joinRight ? 0 : diameter / 2),
                          ),
                        ),
                      ),
                    ),
                  DayCell(
                    day: day,
                    diameter: diameter,
                    joined: joined,
                    onTap: onTap == null ? null : () => onTap!(day),
                  ),
                ],
              ),
            ),
          ],
        );
      },
    );
  }
}
