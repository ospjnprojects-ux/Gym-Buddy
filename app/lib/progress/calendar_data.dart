/// STREAK CALENDAR data (ADDENDUM R item 1): what each day of the week row
/// and of the month calendar shows, and which consecutive workout days are
/// JOINED into one pill (runs of two or more, broken at week-row edges).
/// Pure Dart; the clock is injected ([now]).
library;

import '../day_marks.dart';
import '../streaks.dart';
import '../workout_model.dart';

/// How one calendar day looks.
enum DayKind {
  /// At least one finished workout.
  workout,

  /// A valid rest day (uses the monthly budget): ice style.
  rest,

  /// Sick / travel (a free freeze): ice style too, lighter.
  excused,

  /// Counted as missed by the streak engine (marked or unmarked): muted.
  missed,

  /// A past day the streak engine never looked at (before the first
  /// workout / mark): muted.
  untracked,

  /// Today, nothing done yet.
  today,

  /// After today.
  future,
}

/// Ice style days (streak freeze).
bool isFrozen(DayKind k) => k == DayKind.rest || k == DayKind.excused;

/// One cell.
class CalendarDay {
  const CalendarDay(this.date, this.kind, {this.isToday = false, this.workouts = 0});

  /// Local midnight.
  final DateTime date;
  final DayKind kind;
  final bool isToday;

  /// Finished workouts on the day.
  final int workouts;

  String get iso => localDate(date);
  bool get active => kind == DayKind.workout;
}

/// A joined run inside one row: cell indexes [start]..[end] inclusive.
typedef RunSpan = ({int start, int end});

/// Runs of at least [minLength] consecutive true cells (a row of a week:
/// nulls / false break a run).
List<RunSpan> joinRuns(List<bool> active, {int minLength = 2}) {
  final out = <RunSpan>[];
  var start = -1;
  for (var i = 0; i <= active.length; i++) {
    final on = i < active.length && active[i];
    if (on && start < 0) start = i;
    if (!on && start >= 0) {
      if (i - start >= minLength) out.add((start: start, end: i - 1));
      start = -1;
    }
  }
  return out;
}

/// Runs of one calendar row ([CalendarDay] or null = a blank cell).
List<RunSpan> rowRuns(List<CalendarDay?> row) => joinRuns([for (final d in row) d?.active ?? false]);

/// Monday of the week containing [d] (local midnight).
DateTime mondayOf(DateTime d) => DateTime(d.year, d.month, d.day - (d.weekday - 1));

/// Everything the week row and the month calendar need, computed once.
class StreakCalendarModel {
  StreakCalendarModel({
    required this.today,
    required this.workoutsByDay,
    required this.offKinds,
    required this.streak,
    required this.best,
    required this.restUsed,
    required this.restPerMonth,
  });

  /// Local midnight of today.
  final DateTime today;

  /// Finished workouts per "YYYY-MM-DD".
  final Map<String, int> workoutsByDay;

  /// The streak engine's verdict on every off day it walked.
  final Map<String, OffKind> offKinds;

  final int streak, best;

  /// Rest days used this month / allowed per month.
  final int restUsed, restPerMonth;

  DayKind kindOf(DateTime d) {
    final day = DateTime(d.year, d.month, d.day);
    final iso = localDate(day);
    if ((workoutsByDay[iso] ?? 0) > 0) return DayKind.workout;
    final off = offKinds[iso];
    if (off != null) {
      return switch (off) {
        OffKind.rest => DayKind.rest,
        OffKind.excused => DayKind.excused,
        OffKind.missed => DayKind.missed,
      };
    }
    if (day == today) return DayKind.today;
    if (day.isAfter(today)) return DayKind.future;
    return DayKind.untracked;
  }

  CalendarDay day(DateTime d) {
    final day = DateTime(d.year, d.month, d.day);
    return CalendarDay(
      day,
      kindOf(day),
      isToday: day == today,
      workouts: workoutsByDay[localDate(day)] ?? 0,
    );
  }

  /// The 7 days (Monday first) of the week containing [anyDay] (default today).
  List<CalendarDay> week([DateTime? anyDay]) {
    final m = mondayOf(anyDay ?? today);
    return [for (var i = 0; i < 7; i++) day(DateTime(m.year, m.month, m.day + i))];
  }

  /// The month of [year]/[month] as week rows (Monday first); cells outside
  /// the month are null, so runs never cross into another month either.
  List<List<CalendarDay?>> month(int year, int month) {
    final first = DateTime(year, month);
    final days = DateTime(year, month + 1, 0).day;
    final cells = <CalendarDay?>[
      ...List<CalendarDay?>.filled(first.weekday - 1, null),
      for (var d = 1; d <= days; d++) day(DateTime(year, month, d)),
    ];
    while (cells.length % 7 != 0) {
      cells.add(null);
    }
    return [for (var r = 0; r < cells.length ~/ 7; r++) cells.sublist(r * 7, r * 7 + 7)];
  }

  /// Screen-reader summary of a row: "Monday 5 workout, Tuesday 6 rest ...".
  static String describeRow(List<CalendarDay?> row) {
    String kind(DayKind k) => switch (k) {
      DayKind.workout => 'workout',
      DayKind.rest => 'rest day',
      DayKind.excused => 'excused',
      DayKind.missed => 'missed',
      DayKind.untracked => 'untracked',
      DayKind.today => 'today',
      DayKind.future => 'upcoming',
    };
    return [
      for (final d in row)
        if (d != null) '${weekdays[d.date.weekday - 1]} ${d.date.day} ${kind(d.kind)}${d.isToday && d.kind != DayKind.today ? ', today' : ''}',
    ].join('; ');
  }
}

bool _finished(Workout w) => !w.deleted && w.isDone && w.startAt != null;

/// Builds the calendar model as of [now] (local).
StreakCalendarModel buildStreakCalendar({
  required Iterable<Workout> sessions,
  required StreakRules rules,
  Iterable<DayMark> marks = const [],
  required DateTime now,
}) {
  final t = now.toLocal();
  final byDay = <String, int>{};
  for (final w in sessions) {
    if (_finished(w)) byDay[w.date] = (byDay[w.date] ?? 0) + 1;
  }
  final p = streakPreview(sessions, rules, today: t, marks: marks);
  // The engine keys off days as UTC "YYYY-MM-DD"; same strings as local dates.
  return StreakCalendarModel(
    today: DateTime(t.year, t.month, t.day),
    workoutsByDay: byDay,
    offKinds: p.offKinds,
    streak: p.current,
    best: p.best,
    restUsed: p.restUsedThisMonth,
    restPerMonth: p.restPerMonth,
  );
}
