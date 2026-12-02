import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import 'day_marks.dart';
import 'db.dart' show Scope;
import 'workout_model.dart';

const _keep = Object();

/// Streak rules (ADDENDUM M). A streak day has >= 1 DONE workout lasting at
/// least [minMinutes] (and, when [gymRequired], at a saved gym). Every other
/// day up to today is an OFF day, of one of these kinds:
///  - excused: marked with an [excusedKinds] kind (sick, travel): a free
///    freeze, uses no rest budget and does not count towards
///    [breakAfterOffDays] (it is transparent: it neither adds to nor ends a
///    run of off days);
///  - rest: marked "rest", or an unmarked [weeklyRestWeekday]: a freeze that
///    uses the monthly [restPerMonth] budget; at most [maxRestInARow] in a
///    row and only while the month's budget lasts, otherwise it counts as
///    missed;
///  - missed: marked missed/overslept/busy/other (not excused), an invalid
///    rest, or an untracked day (nothing marked).
/// The streak BREAKS when [breakAfterOffDays] counted off days (rest +
/// missed) follow each other. The streak never resets by month, only the
/// rest budget does (on the 1st).
class StreakRules {
  const StreakRules({
    int? restDays,
    int breakAfterOffDays = 3,
    this.maxRestInARow = 2,
    this.restPerMonth = 6,
    this.weeklyRestWeekday = DateTime.sunday,
    this.minMinutes = 20,
    this.gymRequired = true,
    this.excusedKinds = defaultExcusedKinds,
  }) : breakAfterOffDays = restDays == null ? breakAfterOffDays : restDays + 1;

  /// Consecutive off days that break the streak (1..14).
  final int breakAfterOffDays;

  /// Longest run of valid rest days (0..7).
  final int maxRestInARow;

  /// Rest days per calendar month (0..31).
  final int restPerMonth;

  /// Expected weekly rest day (DateTime weekday 1 = Monday .. 7 = Sunday),
  /// null = none. It counts against [restPerMonth].
  final int? weeklyRestWeekday;
  final int minMinutes;
  final bool gymRequired;

  /// Day mark kinds that freeze the streak without using the rest budget.
  /// ("rest" itself is never in this set: it always uses the budget.)
  final Set<String> excusedKinds;

  /// Old name: the off days that may sit between two streak days.
  int get restDays => breakAfterOffDays - 1;
  int get restDaysAllowed => restDays;

  bool get hasWeeklyRest => weeklyRestWeekday != null;

  /// Settings of the signed-in user (see [StreakSettingsStore]).
  static Future<StreakRules> load() => StreakSettingsStore.current.load(Scope.uid);

  Future<void> save() => StreakSettingsStore.current.save(Scope.uid, this);

  StreakRules copyWith({
    int? restDays,
    int? breakAfterOffDays,
    int? maxRestInARow,
    int? restPerMonth,
    Object? weeklyRestWeekday = _keep,
    int? minMinutes,
    bool? gymRequired,
    Set<String>? excusedKinds,
  }) => StreakRules(
    breakAfterOffDays: restDays != null
        ? restDays + 1
        : breakAfterOffDays ?? this.breakAfterOffDays,
    maxRestInARow: maxRestInARow ?? this.maxRestInARow,
    restPerMonth: restPerMonth ?? this.restPerMonth,
    weeklyRestWeekday: identical(weeklyRestWeekday, _keep)
        ? this.weeklyRestWeekday
        : weeklyRestWeekday as int?,
    minMinutes: minMinutes ?? this.minMinutes,
    gymRequired: gymRequired ?? this.gymRequired,
    excusedKinds: excusedKinds ?? this.excusedKinds,
  );

  /// Local JSON (never synced). Keys follow the contract names.
  Map<String, dynamic> toJson() => {
    'break_after_off_days': breakAfterOffDays,
    'max_rest_in_a_row': maxRestInARow,
    'rest_per_month': restPerMonth,
    'weekly_rest_weekday': weeklyRestWeekday,
    'min_minutes': minMinutes,
    'gym_required': gymRequired,
    'excused_kinds': (excusedKinds.toList()..sort()),
  };

  /// Lenient: junk falls back to the defaults, numbers are clamped. Old
  /// (<= 0.7.2) rules migrate: rest_days_allowed N -> break after N+1 off
  /// days (the old default 1 becomes the new default 3), fixed_rest_weekdays
  /// containing Sunday (or empty) -> Sunday, otherwise its first weekday;
  /// "rest" is dropped from the excused kinds.
  factory StreakRules.fromJson(Object? j) {
    if (j is! Map) return const StreakRules();
    int n(Object? v, int d, int lo, int hi) =>
        v is num && v.isFinite ? v.round().clamp(lo, hi) : d;
    final ek = j['excused_kinds'];
    int breakAfter;
    if (j.containsKey('break_after_off_days')) {
      breakAfter = n(j['break_after_off_days'], 3, 1, 14);
    } else if (j['rest_days_allowed'] is num) {
      final old = n(j['rest_days_allowed'], 1, 0, 7);
      breakAfter = old == 1 ? 3 : old + 1;
    } else {
      breakAfter = 3;
    }
    int? weekly = DateTime.sunday;
    if (j.containsKey('weekly_rest_weekday')) {
      final v = j['weekly_rest_weekday'];
      weekly = v is int && v >= 1 && v <= 7 ? v : (v == null ? null : DateTime.sunday);
    } else if (j['fixed_rest_weekdays'] is List) {
      final l = [
        for (final d in j['fixed_rest_weekdays'] as List)
          if (d is int && d >= 1 && d <= 7) d,
      ]..sort();
      if (l.isNotEmpty && !l.contains(DateTime.sunday)) weekly = l.first;
    }
    return StreakRules(
      breakAfterOffDays: breakAfter,
      maxRestInARow: n(j['max_rest_in_a_row'], 2, 0, 7),
      restPerMonth: n(j['rest_per_month'], 6, 0, 31),
      weeklyRestWeekday: weekly,
      minMinutes: n(j['min_minutes'], 20, 0, 600),
      gymRequired: j['gym_required'] is bool ? j['gym_required'] as bool : true,
      excusedKinds: ek is List
          ? {
              for (final k in ek)
                if (k is String && markKinds.contains(k) && k != markRest) k,
            }
          : defaultExcusedKinds,
    );
  }

  /// Everything the streak result depends on, as a short string (cache keys).
  String get cacheKey =>
      '$breakAfterOffDays/$maxRestInARow/$restPerMonth/${weeklyRestWeekday ?? '-'}/'
      '$minMinutes/$gymRequired/${(excusedKinds.toList()..sort()).join(',')}';

  @override
  bool operator ==(Object other) => other is StreakRules && other.cacheKey == cacheKey;

  @override
  int get hashCode => cacheKey.hashCode;
}

/// Where the per-user streak settings live (local only, never synced).
abstract class StreakSettingsStore {
  Future<StreakRules> load(String uid);
  Future<void> save(String uid, StreakRules rules);

  /// Replaceable (tests can use [MemoryStreakSettingsStore]).
  static StreakSettingsStore current = PrefsStreakSettingsStore();
}

/// shared_preferences: "streak_settings_UID" (JSON); falls back to the
/// pre-0.7 shared keys until the user saves once.
class PrefsStreakSettingsStore implements StreakSettingsStore {
  static String key(String uid) => 'streak_settings_$uid';
  static const _kRest = 'streak_rest_days', _kMin = 'streak_min_minutes';

  @override
  Future<StreakRules> load(String uid) async {
    try {
      final p = await SharedPreferences.getInstance();
      final raw = p.getString(key(uid));
      if (raw != null) {
        try {
          return StreakRules.fromJson(jsonDecode(raw));
        } on FormatException {
          return const StreakRules();
        }
      }
      return StreakRules.fromJson({
        if (p.getInt(_kRest) != null) 'rest_days_allowed': p.getInt(_kRest),
        if (p.getInt(_kMin) != null) 'min_minutes': p.getInt(_kMin),
      });
    } catch (_) {
      return const StreakRules();
    }
  }

  @override
  Future<void> save(String uid, StreakRules r) async {
    final p = await SharedPreferences.getInstance();
    await p.setString(key(uid), jsonEncode(r.toJson()));
  }
}

/// In-memory fake for tests.
class MemoryStreakSettingsStore implements StreakSettingsStore {
  final Map<String, StreakRules> byUser = {};

  @override
  Future<StreakRules> load(String uid) async => byUser[uid] ?? const StreakRules();

  @override
  Future<void> save(String uid, StreakRules rules) async => byUser[uid] = rules;
}

/// "YYYY-MM-DD" of a UTC-midnight day.
String isoDay(DateTime d) =>
    '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-'
    '${d.day.toString().padLeft(2, '0')}';

/// How an off day was counted.
enum OffKind { rest, excused, missed }

/// Result of one pass over the calendar.
class StreakRun {
  StreakRun({
    required this.runs,
    required this.best,
    required this.current,
    required this.restUsed,
    required this.offKinds,
    required this.offRunNow,
  });

  /// Streak length reached on each streak day (parallel to the input days).
  final List<int> runs;
  final int best;
  final int current;

  /// Valid rest days used per month, key "YYYY-MM".
  final Map<String, int> restUsed;

  /// How each off day ("YYYY-MM-DD") was counted (today only when marked).
  final Map<String, OffKind> offKinds;

  /// Counted (rest + missed) off days in a row up to today.
  final int offRunNow;
}

/// Applies the streak rules for one set of rules and marks.
class StreakCalc {
  StreakCalc(this.rules, [MarkIndex? marks]) : marks = marks ?? MarkIndex.empty;
  final StreakRules rules;
  final MarkIndex marks;

  static String monthKey(DateTime d) => isoDay(d).substring(0, 7);

  /// Walks every calendar day from the first streak day (or the first mark)
  /// up to [today] (UTC midnights; [days] sorted, distinct, none after
  /// [today]). Today without a workout and without a mark is still pending
  /// and counts as nothing.
  StreakRun simulate(List<DateTime> days, DateTime today) {
    final runs = List<int>.filled(days.length, 0);
    final restUsed = <String, int>{};
    final offKinds = <String, OffKind>{};
    DateTime? start = days.isEmpty ? null : days.first;
    for (final k in marks.kinds.keys) {
      final d = dayOf(k);
      if (d != null && !d.isAfter(today) && (start == null || d.isBefore(start))) start = d;
    }
    if (start == null) {
      return StreakRun(
        runs: runs,
        best: 0,
        current: 0,
        restUsed: restUsed,
        offKinds: offKinds,
        offRunNow: 0,
      );
    }
    var run = 0, best = 0, offRun = 0, restRun = 0, di = 0;
    for (var d = start; !d.isAfter(today); d = DateTime.utc(d.year, d.month, d.day + 1)) {
      if (di < days.length && days[di] == d) {
        run = run + 1;
        runs[di++] = run;
        if (run > best) best = run;
        offRun = 0;
        restRun = 0;
        continue;
      }
      final iso = isoDay(d);
      final kind = marks.kindOn(iso);
      if (kind == null && d == today) continue; // today is not over yet
      if (kind != null && kind != markRest && rules.excusedKinds.contains(kind)) {
        offKinds[iso] = OffKind.excused;
        continue;
      }
      final restCandidate = kind == markRest || (kind == null && d.weekday == rules.weeklyRestWeekday);
      var counted = OffKind.missed;
      if (restCandidate) {
        restRun++;
        final mk = monthKey(d);
        if (restRun <= rules.maxRestInARow && (restUsed[mk] ?? 0) < rules.restPerMonth) {
          restUsed[mk] = (restUsed[mk] ?? 0) + 1;
          counted = OffKind.rest;
        }
      } else {
        restRun = 0;
      }
      offKinds[iso] = counted;
      offRun++;
      if (offRun >= rules.breakAfterOffDays) run = 0;
    }
    return StreakRun(
      runs: runs,
      best: best,
      current: run,
      restUsed: restUsed,
      offKinds: offKinds,
      offRunNow: offRun,
    );
  }

  /// The streak length reached on each of the sorted distinct streak [days],
  /// the best, and the current one (see [simulate]).
  ({List<int> runs, int best, int current}) runs(List<DateTime> days, DateTime today) {
    final r = simulate(days, today);
    return (runs: r.runs, best: r.best, current: r.current);
  }
}

/// "YYYY-MM-DD" -> a UTC midnight (day arithmetic without DST surprises).
DateTime? dayOf(String date) {
  final p = date.split('-');
  if (p.length != 3) return null;
  final y = int.tryParse(p[0]), m = int.tryParse(p[1]), d = int.tryParse(p[2]);
  return y == null || m == null || d == null ? null : DateTime.utc(y, m, d);
}

DateTime _utcDay(DateTime t) => DateTime.utc(t.year, t.month, t.day);

/// Does [w] make its day a streak day? Done, at a saved gym (unless the
/// gym is not required), long enough. The day is the workout's own date
/// (the local day it started; a workout across midnight counts for the
/// day it began).
bool streakSession(Workout w, StreakRules r) =>
    !w.deleted &&
    w.isDone &&
    (w.atGym || !r.gymRequired) &&
    w.elapsed() >= Duration(minutes: r.minMinutes);

/// Why [w] does NOT make its day a streak day under [r], in words for the
/// day details (empty = it counts). Mirrors [streakSession].
List<String> streakMisses(Workout w, StreakRules r) {
  if (w.deleted) return const ['deleted'];
  if (w.isRunning) return const ['still running'];
  if (!w.isDone) return const ['not started'];
  final out = <String>[];
  final span = w.elapsed();
  if (span < Duration(minutes: r.minMinutes)) {
    out.add('lasted ${span.inMinutes} min (needs ${r.minMinutes})');
  }
  if (r.gymRequired && !w.atGym) {
    out.add(
      w.startLat == null || w.startLon == null
          ? 'not verified at a saved gym (no start location, no NFC check-in)'
          : 'started outside every saved gym',
    );
  }
  return out;
}

/// The "why this day did not count" note of a day's [sessions]: null when a
/// session counts or when nothing finished (an empty / still running day
/// explains itself); else one line per finished session with its reasons.
List<String>? dayStreakMisses(Iterable<Workout> sessions, StreakRules r) {
  final done = [
    for (final w in sessions)
      if (!w.deleted && w.isDone) w,
  ];
  if (done.isEmpty || done.any((w) => streakSession(w, r))) return null;
  return [for (final w in done) '${w.title}: ${streakMisses(w, r).join(', ')}'];
}

typedef Streaks = ({int current, int best, DateTime? lastDay});

List<DateTime> _streakDays(Iterable<Workout> sessions, StreakRules r, DateTime t) =>
    {
      for (final w in sessions)
        if (streakSession(w, r)) dayOf(w.date),
    }.nonNulls.where((d) => !d.isAfter(t)).toList()..sort();

/// Current and best streak (in streak days, off days not counted) as of
/// [today] (local). Day [marks] and the weekly rest day are honoured (see
/// [StreakRules]).
Streaks computeStreaks(
  Iterable<Workout> sessions,
  StreakRules r, {
  DateTime? today,
  Iterable<DayMark> marks = const [],
}) {
  final t = _utcDay((today ?? DateTime.now()).toLocal());
  final days = _streakDays(sessions, r, t);
  if (days.isEmpty) return (current: 0, best: 0, lastDay: null);
  final res = StreakCalc(r, MarkIndex(marks)).runs(days, t);
  return (current: res.current, best: res.best, lastDay: days.last);
}

/// Everything the Streak settings page and the Timeline need in one pass.
typedef StreakPreview = ({
  int current,
  int best,
  DateTime? lastDay,

  /// Valid rest days used in the month of [today].
  int restUsedThisMonth,
  int restPerMonth,

  /// Counted off days in a row right now, and how many more break the streak.
  int offDaysInARow,
  int offDaysLeft,
  Map<String, OffKind> offKinds,
});

/// The streak under [r] as of [today], plus the rest budget of this month.
StreakPreview streakPreview(
  Iterable<Workout> sessions,
  StreakRules r, {
  DateTime? today,
  Iterable<DayMark> marks = const [],
}) {
  final t = _utcDay((today ?? DateTime.now()).toLocal());
  final days = _streakDays(sessions, r, t);
  final res = StreakCalc(r, MarkIndex(marks)).simulate(days, t);
  final left = res.current == 0 ? 0 : (r.breakAfterOffDays - res.offRunNow).clamp(0, 99);
  return (
    current: res.current,
    best: res.best,
    lastDay: days.isEmpty ? null : days.last,
    restUsedThisMonth: res.restUsed[StreakCalc.monthKey(t)] ?? 0,
    restPerMonth: r.restPerMonth,
    offDaysInARow: res.offRunNow,
    offDaysLeft: left,
    offKinds: res.offKinds,
  );
}

/// Valid rest days used in [month] (any day of it) as of [today].
int restBudgetUsed(
  Iterable<Workout> sessions,
  StreakRules r,
  DateTime month, {
  DateTime? today,
  Iterable<DayMark> marks = const [],
}) {
  final t = _utcDay((today ?? DateTime.now()).toLocal());
  final res = StreakCalc(r, MarkIndex(marks)).simulate(_streakDays(sessions, r, t), t);
  return res.restUsed[StreakCalc.monthKey(month)] ?? 0;
}
