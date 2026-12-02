/// WidgetSnapshot (ADDENDUM V): the small JSON the Android home-screen
/// widgets read from SharedPreferences. Built on every relevant data change.
/// Pure Dart, clock-injected; the native side only draws what is in here.
///
/// Shape (version 1):
/// ```
/// { "v": 1, "generated_at": ISO-UTC,
///   "streak": {"days": 9, "best": 12},
///   "rest": {"used": 2, "total": 6},
///   "week": {"days": [ {"date","label","kind","is_today","workouts",
///                       "color","join_prev","join_next"} x7 ],
///            "runs": [ {"start":0,"end":2} ] },
///   "goal": {"done": 2, "target": 3},
///   "next": null | {"at","at_text","day_label","used","used_text",
///                   "target_text","learned_text","both","countdown",
///                   "eta_text","leave_by","session":{"name","color","icon"}},
///   "theme": {...} }
/// ```
/// kind: none | workout | rest | missed | today. color: "#RRGGBB" of the
/// session done that day (null when none).
library;

import 'dart:convert';

import '../day_marks.dart';
import '../progress/calendar_data.dart';
import '../streaks.dart';
import '../travel/travel_models.dart';
import '../workout_model.dart';
import 'reminder_rules.dart';
import 'time_math.dart';

/// The next session suggestion shown on the NEXT GYM widget.
class NextSession {
  const NextSession({required this.name, this.color, this.icon, this.routineId});
  final String name;
  final String? color, icon;
  final String? routineId;
}

/// The session the user usually does on [weekday] (1..7): the most frequent
/// one (by session id, else name) among done workouts of the last 8 weeks on
/// that weekday, the most recent winning ties; else null.
NextSession? suggestSession(Iterable<Workout> workouts, int weekday, DateTime now) {
  final from = now.subtract(const Duration(days: 56));
  final counts = <String, ({int n, DateTime last, Workout w})>{};
  for (final w in workouts) {
    if (w.deleted || !w.isDone) continue;
    final s = parseIso(w.startAt)?.toLocal();
    if (s == null || s.isBefore(from) || s.isAfter(now) || s.weekday != weekday) continue;
    final k = (w.routineId?.isNotEmpty ?? false) ? w.routineId! : 'name:${w.title.toLowerCase()}';
    final old = counts[k];
    counts[k] = (n: (old?.n ?? 0) + 1, last: old != null && old.last.isAfter(s) ? old.last : s, w: old != null && old.last.isAfter(s) ? old.w : w);
  }
  if (counts.isEmpty) return null;
  final best = counts.values.reduce((a, b) {
    if (a.n != b.n) return a.n > b.n ? a : b;
    return a.last.isAfter(b.last) ? a : b;
  });
  return NextSession(
    name: best.w.title,
    color: best.w.color,
    icon: best.w.icon,
    routineId: best.w.routineId,
  );
}

/// Brand colours the native drawing code uses (purple-blue, light / dark).
const widgetTheme = <String, Object?>{
  'accent': '#5B4BFF',
  'accent2': '#2F6FE8',
  'flame': '#FF7A1A',
  'ice': '#6FC7F2',
  'neutral': neutralColor,
  'light': {
    'bg': '#FFFFFF',
    'surface': '#F1EFFF',
    'text': '#1B1B24',
    'subtle': '#5E5E6E',
    'none': '#D9D8E6',
  },
  'dark': {
    'bg': '#16161D',
    'surface': '#23232E',
    'text': '#F2F1FA',
    'subtle': '#A5A4B5',
    'none': '#3A3A48',
  },
};

class WidgetSnapshot {
  const WidgetSnapshot(this.data);
  final Map<String, dynamic> data;

  Map<String, dynamic> toJson() => data;

  /// The compact string written to SharedPreferences.
  String toJsonString() => jsonEncode(data);

  static const version = 1;
  static const prefsKey = 'widget_snapshot';
}

const _dayLabels = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];

String _kindName(DayKind k, bool hasWorkout) {
  if (hasWorkout) return 'workout';
  return switch (k) {
    DayKind.workout => 'workout',
    DayKind.rest || DayKind.excused => 'rest',
    DayKind.missed => 'missed',
    DayKind.today => 'today',
    DayKind.untracked || DayKind.future => 'none',
  };
}

/// "in 25 min", "in 1 h 20 min", "now", "started 10 min ago", "tomorrow at
/// 19:00", "Mon at 19:00".
String countdownText(DateTime now, DateTime at) {
  final delta = at.difference(now).inMinutes;
  final sameDay = localDay(now) == localDay(at);
  if (!sameDay) {
    final tomorrow = localDay(addDays(now, 1)) == localDay(at);
    return '${tomorrow ? 'Tomorrow' : _dayLabels[at.weekday - 1]} at ${hhmm(at)}';
  }
  if (delta <= -5) return 'Started ${-delta} min ago';
  if (delta < 5) return 'Now';
  if (delta < 60) return 'in $delta min';
  final h = delta ~/ 60, m = delta % 60;
  return m == 0 ? 'in $h h' : 'in $h h $m min';
}

/// "Leave by 18:38, about 22 min with traffic" / "Leave now, ..." (empty
/// when there is no estimate or the start is on another day).
String etaText(DateTime now, DateTime at, TravelEstimate? t) {
  if (t == null || localDay(now) != localDay(at)) return '';
  final leaveBy = at.subtract(Duration(minutes: t.minutes));
  final how = 'about ${t.minutes} min${t.trafficAware ? ' with traffic' : ''}';
  if (leaveBy.isAfter(now)) return 'Leave by ${hhmm(leaveBy)}, $how';
  return at.isAfter(now) ? 'Leave now, $how' : '';
}

/// Builds the snapshot as of [now]. [next] comes from
/// `ReminderRules.nextExpected()`; [travel] is the current ETA estimate.
WidgetSnapshot buildWidgetSnapshot({
  required DateTime now,
  required Iterable<Workout> workouts,
  Iterable<DayMark> marks = const [],
  StreakRules rules = const StreakRules(),
  int weeklyGoal = 3,
  NextExpected? next,
  TravelEstimate? travel,
  NextSession? nextSession,
}) {
  final t = now.toLocal();
  final list = workouts.toList();
  final cal = buildStreakCalendar(sessions: list, rules: rules, marks: marks, now: t);
  final week = cal.week();

  // The session colour of each day: the first finished workout's colour.
  final colorOf = <String, String>{};
  final firstStart = <String, DateTime>{};
  for (final w in list) {
    if (w.deleted || !w.isDone) continue;
    final s = parseIso(w.startAt)?.toLocal();
    if (s == null) continue;
    final old = firstStart[w.date];
    if (old == null || s.isBefore(old)) {
      firstStart[w.date] = s;
      colorOf[w.date] = w.color ?? neutralColor;
    }
  }
  final active = [for (final d in week) d.kind == DayKind.workout];
  final runs = joinRuns(active);
  bool joined(int i, int step) {
    final j = i + step;
    return j >= 0 && j < 7 && active[i] && active[j];
  }

  final days = [
    for (var i = 0; i < 7; i++)
      {
        'date': week[i].iso,
        'label': _dayLabels[i],
        'kind': _kindName(week[i].kind, false),
        'is_today': week[i].isToday,
        'workouts': week[i].workouts,
        'color': week[i].kind == DayKind.workout ? colorOf[week[i].iso] ?? neutralColor : null,
        'join_prev': joined(i, -1),
        'join_next': joined(i, 1),
      },
  ];
  final monday = week.first.iso, sunday = week.last.iso;
  final done = list.where((w) => !w.deleted && w.isDone && w.date.compareTo(monday) >= 0 && w.date.compareTo(sunday) <= 0).length;

  Map<String, dynamic>? nextJson;
  if (next != null) {
    final session = nextSession ?? suggestSession(list, next.at.weekday, now);
    final leaveBy = travel == null ? null : next.at.subtract(Duration(minutes: travel.minutes));
    nextJson = {
      'at': next.at.toUtc().toIso8601String(),
      'at_text': hhmm(next.at),
      'day_label': localDay(next.at) == localDay(t)
          ? 'Today'
          : localDay(addDays(t, 1)) == localDay(next.at)
          ? 'Tomorrow'
          : _dayLabels[next.at.weekday - 1],
      'used': next.used,
      'used_text': minutesText(next.usedMinutes),
      'target_text': next.targetMinutes == null ? null : minutesText(next.targetMinutes!),
      'learned_text': next.learnedMinutes == null ? null : minutesText(next.learnedMinutes!),
      'both': next.slotCount > 1,
      'countdown': countdownText(t, next.at),
      'eta_text': etaText(t, next.at, travel),
      'leave_by': leaveBy?.toUtc().toIso8601String(),
      'travel_min': travel?.minutes,
      'session': session == null
          ? null
          : {'name': session.name, 'color': session.color ?? neutralColor, 'icon': session.icon ?? defaultIcon},
    };
  }

  return WidgetSnapshot({
    'v': WidgetSnapshot.version,
    'generated_at': now.toUtc().toIso8601String(),
    'streak': {'days': cal.streak, 'best': cal.best},
    'rest': {'used': cal.restUsed, 'total': cal.restPerMonth},
    'week': {
      'days': days,
      'runs': [
        for (final r in runs) {'start': r.start, 'end': r.end},
      ],
    },
    'goal': {'done': done, 'target': weeklyGoal},
    'next': nextJson,
    'theme': widgetTheme,
  });
}
