/// The per-day view model of the Today timeline (ADDENDUM L). Pure Dart.
library;

import '../day_marks.dart';
import '../streaks.dart' show dayOf, isoDay;
import '../workout_model.dart';

/// What a day card shows.
enum DayStatus {
  /// at least one workout is done (and none running)
  done,

  /// a planned workout and nothing done / running
  planned,

  /// a workout is running
  running,

  /// past day without workout and without mark (derived, never stored)
  untracked,

  /// no workout, but a day mark (rest, sick, ...)
  mark,

  /// today or a future day with nothing on it
  empty,
}

class DayEntry {
  const DayEntry({required this.date, required this.workouts, this.mark, required this.derivedStatus});

  /// "YYYY-MM-DD"
  final String date;

  /// Live workouts of the day, in time order (see [dayOrder]).
  final List<Workout> workouts;
  final DayMark? mark;
  final DayStatus derivedStatus;

  bool get isEmpty => workouts.isEmpty && mark == null;
}

/// Status of a day: running > done > planned > mark > untracked (past) /
/// empty (today and later).
DayStatus deriveDayStatus(List<Workout> workouts, DayMark? mark, String date, String today) {
  if (workouts.any((w) => w.isRunning)) return DayStatus.running;
  if (workouts.any((w) => w.isDone)) return DayStatus.done;
  if (workouts.any((w) => w.isPlanned)) return DayStatus.planned;
  if (mark != null) return DayStatus.mark;
  return date.compareTo(today) < 0 ? DayStatus.untracked : DayStatus.empty;
}

/// Time order inside a day: started time (planned ones last, by creation).
int dayOrder(Workout a, Workout b) {
  final x = a.startAt ?? '￿', y = b.startAt ?? '￿';
  final c = x.compareTo(y);
  return c != 0 ? c : a.updatedAt.compareTo(b.updatedAt);
}

/// One [DayEntry] for every day from [from] to [to] inclusive ("YYYY-MM-DD",
/// oldest first). Deleted workouts and marks are ignored. [today] is the
/// local date deciding "untracked".
List<DayEntry> buildDayTimeline(
  String from,
  String to,
  Iterable<Workout> workouts,
  Iterable<DayMark> marks, {
  required String today,
}) {
  final a = dayOf(from), b = dayOf(to);
  if (a == null || b == null || b.isBefore(a)) return const [];
  final byDay = <String, List<Workout>>{};
  for (final w in workouts) {
    if (!w.deleted && w.date.compareTo(from) >= 0 && w.date.compareTo(to) <= 0) {
      (byDay[w.date] ??= []).add(w);
    }
  }
  final markOf = {
    for (final m in marks)
      if (!m.deleted) m.date: m,
  };
  final out = <DayEntry>[];
  for (var d = a; !d.isAfter(b); d = DateTime.utc(d.year, d.month, d.day + 1)) {
    final date = isoDay(d);
    final ws = [...?byDay[date]]..sort(dayOrder);
    final m = markOf[date];
    out.add(DayEntry(date: date, workouts: ws, mark: m, derivedStatus: deriveDayStatus(ws, m, date, today)));
  }
  return out;
}
