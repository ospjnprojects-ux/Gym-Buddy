/// Colour LANES of the Today timeline (ADDENDUM L-3). One colour = one
/// session; a session with >= 2 workouts gets a vertical line from its first
/// to its last workout (past done + planned future, all data). Lines are
/// allocated to gutter slots like a git graph: spans that do not overlap in
/// time share a slot, overlapping spans get different slots; the allocation
/// is computed once from the full index and is stable while scrolling.
/// Pure Dart.
library;

import '../streaks.dart' show dayOf;
import '../workout_model.dart' show Workout, cleanColor, neutralColor;

/// Most slots (lines side by side) the gutter shows.
const maxLaneSlots = 6;

/// Widest gutter, in dp.
const maxGutterWidth = 72.0;

/// Days around the viewport that decide the gutter width.
const gutterWindowDays = 60;

/// What a slot shows on one row.
enum LaneKind {
  /// nothing in this slot
  none,

  /// the line passes through this row
  passes,

  /// the line starts here (first workout of the session; round cap)
  starts,

  /// the line ends here (last workout; round cap)
  ends,

  /// start and end on the same day (>= 2 workouts that day)
  startsEnds,

  /// a session with a single workout: only a connector dot
  dot,
}

class LaneCell {
  const LaneCell(this.kind, [this.sessionId, this.color]);
  static const none = LaneCell(LaneKind.none);
  final LaneKind kind;
  final String? sessionId;

  /// "#RRGGBB"
  final String? color;

  bool get isEmpty => kind == LaneKind.none;
  bool get hasLine => kind == LaneKind.passes || kind == LaneKind.starts || kind == LaneKind.ends;
}

/// One session's extent in the timeline.
class LaneSpan {
  LaneSpan({
    required this.sessionId,
    required this.color,
    required this.firstDay,
    required this.lastDay,
    required this.count,
  });

  final String sessionId;
  final String color;

  /// Epoch days (UTC) of the first / last workout.
  final int firstDay, lastDay;

  /// Live workouts of the session.
  final int count;

  /// Gutter slot, or -1 when the session gets no lane here (overflow).
  int slot = -1;

  /// A line is drawn (>= 2 workouts); otherwise only a dot.
  bool get hasLine => count >= 2;

  String get firstDate => _dateOf(firstDay);
  String get lastDate => _dateOf(lastDay);

  bool overlaps(int a, int b) => firstDay <= b && a <= lastDay;
}

const _msDay = 86400000;

int? _dayNo(String date) {
  final d = dayOf(date);
  return d == null ? null : d.millisecondsSinceEpoch ~/ _msDay;
}

String _dateOf(int day) {
  final d = DateTime.fromMillisecondsSinceEpoch(day * _msDay, isUtc: true);
  return '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-'
      '${d.day.toString().padLeft(2, '0')}';
}

/// Width of one lane step for [n] slots: min(12 dp, 72 / n).
double laneSpacing(int n) => n <= 0 ? 0 : (12.0 < maxGutterWidth / n ? 12.0 : maxGutterWidth / n);

/// Gutter width for [n] slots (<= 72 dp).
double gutterWidth(int n) => laneSpacing(n) * n;

class LaneEngine {
  LaneEngine._(this.spans, this.slotCount, this.overflowed);

  /// Builds the index from ALL workouts (deleted rows and workouts without a
  /// session are ignored). [sessionColors] (session id -> "#RRGGBB") wins
  /// over the colour stored on the workouts. [today] ("YYYY-MM-DD") ranks
  /// spans when more than [maxLaneSlots] overlap (the closest keep lines).
  factory LaneEngine.build(
    Iterable<Workout> workouts, {
    String? today,
    Map<String, String>? sessionColors,
    List<String> rows = const [],
  }) {
    final first = <String, int>{}, last = <String, int>{}, count = <String, int>{};
    final colorDay = <String, int>{}, color = <String, String>{};
    for (final w in workouts) {
      final id = w.routineId;
      if (w.deleted || id == null || id.isEmpty) continue;
      final d = _dayNo(w.date);
      if (d == null) continue;
      count[id] = (count[id] ?? 0) + 1;
      if (!first.containsKey(id) || d < first[id]!) first[id] = d;
      if (!last.containsKey(id) || d > last[id]!) last[id] = d;
      final c = cleanColor(w.color);
      if (c != null && (!colorDay.containsKey(id) || d >= colorDay[id]!)) {
        colorDay[id] = d;
        color[id] = c;
      }
    }
    final all = [
      for (final id in count.keys)
        LaneSpan(
          sessionId: id,
          color: cleanColor(sessionColors?[id]) ?? color[id] ?? neutralColor,
          firstDay: first[id]!,
          lastDay: last[id]!,
          count: count[id]!,
        ),
    ];
    final lines = all.where((s) => s.hasLine).toList()
      ..sort((a, b) {
        var c = a.firstDay.compareTo(b.firstDay);
        if (c == 0) c = a.lastDay.compareTo(b.lastDay);
        return c != 0 ? c : a.sessionId.compareTo(b.sessionId);
      });
    final dots = all.where((s) => !s.hasLine).toList()
      ..sort((a, b) {
        final c = a.firstDay.compareTo(b.firstDay);
        return c != 0 ? c : a.sessionId.compareTo(b.sessionId);
      });

    // 1) git-graph sweep: lowest free slot (optimal number of slots).
    final slotEnd = <int>[];
    for (final s in lines) {
      var i = slotEnd.indexWhere((e) => e < s.firstDay);
      if (i < 0) {
        slotEnd.add(s.lastDay);
        i = slotEnd.length - 1;
      } else {
        slotEnd[i] = s.lastDay;
      }
      s.slot = i;
    }
    var overflowed = false;
    final taken = List.generate(maxLaneSlots, (_) => <LaneSpan>[]);
    if (slotEnd.length <= maxLaneSlots) {
      for (final s in lines) {
        taken[s.slot].add(s);
      }
    } else {
      // 2) more than 6 overlap somewhere: the 6 closest to today keep lines.
      overflowed = true;
      final t = (today == null ? null : _dayNo(today)) ??
          DateTime.now().toUtc().millisecondsSinceEpoch ~/ _msDay;
      int dist(LaneSpan s) => t < s.firstDay
          ? s.firstDay - t
          : t > s.lastDay
          ? t - s.lastDay
          : 0;
      final order = [...lines]
        ..sort((a, b) {
          var c = dist(a).compareTo(dist(b));
          if (c == 0) c = a.firstDay.compareTo(b.firstDay);
          return c != 0 ? c : a.sessionId.compareTo(b.sessionId);
        });
      for (final s in order) {
        s.slot = _firstFree(taken, s);
        if (s.slot >= 0) taken[s.slot].add(s);
      }
    }
    // 3) single-workout sessions: a dot in any slot free on that day.
    for (final s in dots) {
      s.slot = _firstFree(taken, s);
      if (s.slot >= 0) taken[s.slot].add(s);
    }

    final used = all.where((s) => s.slot >= 0).map((s) => s.slot + 1);
    final slots = used.isEmpty ? 0 : used.reduce((a, b) => a > b ? a : b);
    return LaneEngine._([...lines, ...dots], slots, overflowed)..rows = rows;
  }

  static int _firstFree(List<List<LaneSpan>> taken, LaneSpan s) {
    for (var i = 0; i < taken.length; i++) {
      if (!taken[i].any((o) => o.overlaps(s.firstDay, s.lastDay))) return i;
    }
    return -1;
  }

  /// Lines first (by first day), then single-workout dots.
  final List<LaneSpan> spans;

  /// Slots in use over ALL time (<= 6).
  final int slotCount;

  /// More than 6 spans overlap somewhere (some sessions have no lane there).
  final bool overflowed;

  /// The dates of the timeline rows, so [lanesForRow] can answer by index.
  List<String> rows = const [];

  LaneSpan? spanOf(String sessionId) {
    for (final s in spans) {
      if (s.sessionId == sessionId) return s;
    }
    return null;
  }

  /// The gutter slot of a session's connector (-1 = no lane / unknown).
  int slotOf(String sessionId) => spanOf(sessionId)?.slot ?? -1;

  /// For each slot (length [slotCount]): does a line pass, start or end on
  /// [date]? Dots show the single-workout sessions of that day.
  List<LaneCell> laneStateForDate(String date) {
    final cells = List<LaneCell>.filled(slotCount, LaneCell.none);
    final d = _dayNo(date);
    if (d == null) return cells;
    for (final s in spans) {
      if (s.slot < 0 || d < s.firstDay || d > s.lastDay) continue;
      final kind = !s.hasLine
          ? LaneKind.dot
          : s.firstDay == s.lastDay
          ? LaneKind.startsEnds
          : d == s.firstDay
          ? LaneKind.starts
          : d == s.lastDay
          ? LaneKind.ends
          : LaneKind.passes;
      cells[s.slot] = LaneCell(kind, s.sessionId, s.color);
    }
    return cells;
  }

  /// [laneStateForDate] of the row at [index] (see [rows]).
  List<LaneCell> lanesForRow(int index) {
    if (index < 0 || index >= rows.length) {
      throw RangeError.index(index, rows, 'index', null, rows.length);
    }
    return laneStateForDate(rows[index]);
  }

  /// Lanes for consecutive days [from]..[to] inclusive (painters: one call).
  List<List<LaneCell>> lanesForRange(String from, String to) {
    final a = _dayNo(from), b = _dayNo(to);
    if (a == null || b == null || b < a) return const [];
    return [for (var d = a; d <= b; d++) laneStateForDate(_dateOf(d))];
  }

  /// Slots shown at [center] ("YYYY-MM-DD", the viewport): highest slot in
  /// use by a span within +-[days] days, plus one; at most 6.
  int gutterSlots(String center, {int days = gutterWindowDays}) {
    final c = _dayNo(center);
    if (c == null) return 0;
    var n = 0;
    for (final s in spans) {
      if (s.slot >= 0 && s.overlaps(c - days, c + days) && s.slot + 1 > n) n = s.slot + 1;
    }
    return n > maxLaneSlots ? maxLaneSlots : n;
  }

  /// Gutter width (dp) at [center].
  double gutterWidthAt(String center) => gutterWidth(gutterSlots(center));
}
