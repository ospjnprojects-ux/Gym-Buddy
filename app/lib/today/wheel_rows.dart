/// The ROWS of the Timeline wheel (ADDENDUM Q). Every workout is its own
/// row (two workouts on a day are two rows, scrolled through vertically);
/// the first row of a day carries the date header; a day mark, the grey
/// "No workout logged" bar and an empty day are rows too. Today's workouts
/// are large rows (cards pinned open) under the TODAY header; an empty today
/// is one large card. Heights are known up front (no measuring): a bar row
/// grows by (large - bar) * t while it expands.
library;

import 'package:flutter/material.dart';

import '../day_marks.dart';
import '../timeline/day_timeline.dart';
import '../session_style.dart' show sessionColor;
import '../wheel/wheel_math.dart';
import '../workout_model.dart';
import 'day_bars.dart';
import 'hero.dart';
import 'lanes.dart';
import 'timeline_physics.dart' show RowFeel;

enum RowKind {
  /// a workout (today's: a large card)
  workout,

  /// today with no workout: the large empty card
  emptyToday,

  /// a day mark (rest, sick, ...)
  mark,

  /// a past day with nothing logged: "No workout logged" / Why?
  untracked,

  /// a day with nothing on it: just its date
  quiet,

  /// above the oldest loaded day: loading / "The start of your history"
  start,

  /// after the last day: "Plan up to 90 days ahead"
  end,
}

/// Fixed heights of the rows that are not cards.
const startRowHeight = 64.0, endRowHeight = 132.0, quietGap = 6.0;

class TimelineRow {
  const TimelineRow({
    required this.key,
    required this.kind,
    this.date,
    this.header = false,
    this.w,
    this.mark,
    this.piece = 0,
    this.today = false,
    this.todayIndex = 0,
    this.todayCount = 0,
    this.gap = 0,
    this.lanes,
  });

  /// Stable identity (`w:ID`, `mark:DATE`, `day:DATE`, ...).
  final String key;
  final RowKind kind;
  final String? date;

  /// Shows the date (or TODAY) header above its body.
  final bool header;
  final Workout? w;
  final DayMark? mark;

  /// Index of the row among its day's rows (lanes).
  final int piece;

  /// One of today's rows.
  final bool today;
  final int todayIndex, todayCount;

  /// Space after the row.
  final double gap;
  final DayLanes? lanes;

  double get headerHeight => header ? dayHeaderHeight : 0;

  /// A bar that can expand into the large card.
  bool get expands => kind == RowKind.workout && !today;

  /// Extent with the card expanded by [t] (0 bar, 1 large).
  double extent(double large, double t) => switch (kind) {
    RowKind.workout => headerHeight + (today ? large : barHeight + (large - barHeight) * t) + gap,
    RowKind.emptyToday => headerHeight + large + gap,
    RowKind.mark => headerHeight + markRowHeight + gap,
    RowKind.untracked => headerHeight + untrackedHeight + gap,
    RowKind.quiet => headerHeight + gap,
    RowKind.start => startRowHeight,
    RowKind.end => endRowHeight,
  };

  /// What reaching the centre line means for the haptics policy.
  RowFeel get feel => today && (kind == RowKind.workout || kind == RowKind.emptyToday)
      ? RowFeel.today
      : kind == RowKind.workout
      ? RowFeel.workout
      : RowFeel.quiet;
}

/// The rows of [days] (oldest first, consecutive) for today [today].
/// [days] maps a date to its entry; missing dates are empty days.
List<TimelineRow> buildRows({
  required String from,
  required String to,
  required String today,
  required DayEntry Function(String date) entry,
  required bool Function(DayEntry e) untracked,
  required DayLanes Function(String date, List<String?> sessions) lanesFor,
  bool startRow = true,
  bool endRow = true,
}) {
  final rows = <TimelineRow>[];
  if (startRow) rows.add(const TimelineRow(key: 'start', kind: RowKind.start));
  final n = daysBetween(from, to);
  for (var i = 0; i <= n; i++) {
    final date = addDays(from, i);
    final e = entry(date);
    final ws = e.workouts;
    final isToday = date == today;
    final pieces = <({RowKind kind, Workout? w, DayMark? mark})>[];
    if (isToday && ws.isEmpty) {
      pieces.add((kind: RowKind.emptyToday, w: null, mark: e.mark));
    } else {
      for (final w in ws) {
        pieces.add((kind: RowKind.workout, w: w, mark: null));
      }
      if (e.mark != null) {
        pieces.add((kind: RowKind.mark, w: null, mark: e.mark));
      } else if (ws.isEmpty && untracked(e)) {
        pieces.add((kind: RowKind.untracked, w: null, mark: null));
      } else if (ws.isEmpty) {
        pieces.add((kind: RowKind.quiet, w: null, mark: null));
      }
    }
    final lanes = lanesFor(date, [for (final p in pieces) p.w?.routineId]);
    for (var k = 0; k < pieces.length; k++) {
      final p = pieces[k];
      final last = k == pieces.length - 1;
      final todayCard = isToday && (p.kind == RowKind.workout || p.kind == RowKind.emptyToday);
      rows.add(
        TimelineRow(
          key: switch (p.kind) {
            RowKind.workout => 'w:${p.w!.id}',
            RowKind.emptyToday => 'today-empty',
            RowKind.mark => 'mark:$date',
            RowKind.untracked => 'untracked:$date',
            _ => 'day:$date',
          },
          kind: p.kind,
          date: date,
          // The first row of a day shows its date; each of today's cards
          // its TODAY header.
          header: k == 0 || todayCard,
          w: p.w,
          mark: p.mark ?? (p.kind == RowKind.emptyToday ? e.mark : null),
          piece: k,
          today: isToday,
          todayIndex: isToday && p.kind == RowKind.workout ? k : 0,
          todayCount: isToday ? ws.length : 0,
          gap: p.kind == RowKind.quiet ? quietGap : (last ? dayGap : pieceGap),
          lanes: lanes,
        ),
      );
    }
  }
  if (endRow) rows.add(const TimelineRow(key: 'end', kind: RowKind.end));
  return rows;
}

/// The strip of [rows] with [large] cards and expansion [t] per workout id;
/// today's first row (or [origin]) starts at 0.
WheelStrip buildStrip(List<TimelineRow> rows, {required double large, required double Function(String id) t, int origin = 0}) =>
    WheelStrip(
      keys: [for (final r in rows) r.key],
      extents: [for (final r in rows) r.extent(large, r.w == null ? 0 : t(r.w!.id))],
      gaps: [for (final r in rows) r.kind == RowKind.start || r.kind == RowKind.end ? 0.0 : r.gap],
      originIndex: origin,
    );

/// Lane node of a row (local y): its card's middle, else the row's middle.
double laneNode(TimelineRow r, double extent) {
  final body = extent - r.headerHeight - (r.kind == RowKind.start || r.kind == RowKind.end ? 0 : r.gap);
  if (r.kind == RowKind.quiet || r.kind == RowKind.start || r.kind == RowKind.end) return extent / 2;
  return r.headerHeight + body / 2;
}

/// What row [r] contributes to the gutter ([edge] = the row next to the
/// start / end row, whose rails continue off the loaded window).
RowLanes? rowLanes(TimelineRow r, TimelineCtx ctx, {TimelineRow? edge}) {
  if (r.kind == RowKind.start || r.kind == RowKind.end) {
    final e = edge;
    if (e == null || e.lanes == null) return null;
    return _EdgeLanes(e, r.kind == RowKind.start);
  }
  final lanes = r.lanes;
  if (lanes == null) return null;
  final w = r.w;
  return RowLanes(
    lanes: lanes,
    piece: r.piece,
    session: w?.routineId,
    connector: w == null
        ? null
        : Connector(
            color: sessionColor(w.color),
            slot: ctx.slotOf(w.routineId),
            node: w.isPlanned ? NodeStyle.hollow : NodeStyle.filled,
          ),
  );
}

/// The start / end row: a rail runs through it when it leaves the edge row
/// towards it (it continues off the loaded window).
class _EdgeLanes extends RowLanes {
  _EdgeLanes(this.edge, this.top) : super(lanes: edge.lanes!, piece: edge.piece);
  final TimelineRow edge;
  final bool top;

  @override
  ({bool above, bool below}) rail(int slot) {
    final r = edge.lanes!.railAt(slot, edge.piece);
    final on = top ? r.above : r.below;
    return (above: on, below: on);
  }
}

/// One row of the wheel.
class TimelineRowView extends StatelessWidget {
  const TimelineRowView({
    super.key,
    required this.row,
    required this.ctx,
    required this.empty,
    this.moreAbove = false,
    this.historyStarted = false,
  });
  final TimelineRow row;
  final TimelineCtx ctx;
  final HeroEmptyActions empty;

  /// Start row: older days are still loading.
  final bool moreAbove;

  /// Start row: the user has workouts (else "Your timeline starts here").
  final bool historyStarted;

  @override
  Widget build(BuildContext context) {
    final r = row;
    final scheme = Theme.of(context).colorScheme;
    switch (r.kind) {
      case RowKind.start:
        return SizedBox(
          height: startRowHeight,
          child: Center(
            child: moreAbove
                ? const SizedBox.square(dimension: 22, child: CircularProgressIndicator(strokeWidth: 2))
                : Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(Icons.flag_outlined, size: 18, color: scheme.outline),
                      const SizedBox(width: 6),
                      Flexible(
                        child: Text(
                          historyStarted ? 'The start of your history' : 'Your timeline starts here',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(color: scheme.outline),
                        ),
                      ),
                    ],
                  ),
          ),
        );
      case RowKind.end:
        return Padding(
          padding: const EdgeInsets.fromLTRB(24, 16, 24, 0),
          child: Text(
            'Plan up to 90 days ahead',
            textAlign: TextAlign.center,
            style: TextStyle(color: scheme.outline),
          ),
        );
      default:
    }
    final date = r.date!;
    final body = switch (r.kind) {
      RowKind.workout => WorkoutBar(key: ValueKey('bar-${r.w!.id}'), w: r.w!, ctx: ctx, hero: r.today),
      RowKind.emptyToday => EmptyTodayCard(mark: r.mark, actions: empty, ctx: ctx),
      RowKind.mark => MarkChip(mark: r.mark!, ctx: ctx),
      RowKind.untracked => UntrackedBar(date: date, ctx: ctx),
      _ => null,
    };
    final quiet = r.kind == RowKind.quiet;
    Widget? header;
    if (r.header) {
      header = r.today
          ? TodayHeader(date: date, ctx: ctx, index: r.todayIndex, count: r.todayCount)
          : DayHeader(date: date, ctx: ctx, dim: quiet && date.compareTo(ctx.today) < 0);
    }
    final column = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ?header,
        if (body != null) Expanded(child: body),
      ],
    );
    return Padding(
      key: r.header && r.piece == 0 ? ValueKey('day-$date') : null,
      padding: EdgeInsets.fromLTRB(ctx.layout.contentLeft, 0, LaneLayout.margin, r.gap),
      child: column,
    );
  }
}
