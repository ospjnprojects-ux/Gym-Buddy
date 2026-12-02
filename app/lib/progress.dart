import 'workout_model.dart';

/// Volume of one logged exercise: sum of reps * weight over its sets.
double exerciseVolume(Exercise e) => e.volume;

/// One logged instance of an exercise, with the session it came from.
class ProgressEntry {
  const ProgressEntry(this.session, this.exercise);
  final Workout session;
  final Exercise exercise;
}

class ExerciseProgress {
  ExerciseProgress(this.name, {this.cardio = false});
  final String name; // cardio: the activity
  final bool cardio;
  final entries = <ProgressEntry>[]; // oldest first
  double? bestWeight; // top weight of any set
  SetEntry? bestSet; // heaviest set, ties -> more reps
  double totalVolume = 0;

  // Cardio (per activity).
  double totalKm = 0;
  int totalSeconds = 0;
  double? longestKm;
  double? bestPace; // seconds per km, lower is better

  String get lastDone => entries.isEmpty ? '' : entries.last.session.date;

  bool get weighted => bestWeight != null;

  /// Per session (oldest first), folding its entries of this exercise.
  List<double> _perSession(double Function(double acc, Exercise e) f) {
    final by = <String, double>{};
    for (final p in entries) {
      by[p.session.id] = f(by[p.session.id] ?? 0, p.exercise);
    }
    return by.values.toList();
  }

  /// One point per session: volume when weights were logged, otherwise
  /// total reps - so bodyweight work still shows a trend. Cardio: distance
  /// (or minutes when no distance was logged).
  List<double> get series => cardio
      ? _perSession(
          (a, e) => a + (totalKm > 0 ? e.cardio.distanceKm ?? 0 : (e.cardio.durationS ?? 0) / 60),
        )
      : _perSession((a, e) => a + (weighted ? e.volume : e.totalReps.toDouble()));

  /// Pace per session (s/km, sessions without a pace skipped).
  List<double> get paceSeries => cardio
      ? [
          for (final p in entries)
            if (p.exercise.cardio.paceSPerKm != null) p.exercise.cardio.paceSPerKm!,
        ]
      : [];

  /// Top set weight per session (empty when nothing was weighted).
  List<double> get topWeightSeries => weighted
      ? _perSession((a, e) => e.weightKg != null && e.weightKg! > a ? e.weightKg! : a)
      : [];
}

/// Started/finished, non-deleted sessions: planned ones never count.
bool _counts(Workout w) => !w.deleted && !w.isPlanned && w.startAt != null;

/// Per-exercise stats across [sessions] (any order), most recently done first.
List<ExerciseProgress> computeProgress(List<Workout> sessions) {
  final sorted = sessions.where(_counts).toList()..sort((a, b) => a.startAt!.compareTo(b.startAt!));
  final byName = <String, ExerciseProgress>{};
  for (final w in sorted) {
    for (final e in w.exercises) {
      if (e.isYoga) continue; // yoga holds have no per-set weights or distance
      if (e.isCardio) {
        final c = e.cardio;
        final p = byName.putIfAbsent(
          'cardio:${c.activity.toLowerCase()}',
          () => ExerciseProgress(c.activity, cardio: true),
        );
        p.entries.add(ProgressEntry(w, e));
        p.totalKm += c.distanceKm ?? 0;
        p.totalSeconds += c.durationS ?? 0;
        if (c.distanceKm != null && (p.longestKm == null || c.distanceKm! > p.longestKm!)) {
          p.longestKm = c.distanceKm;
        }
        final pace = c.paceSPerKm;
        if (pace != null && (p.bestPace == null || pace < p.bestPace!)) p.bestPace = pace;
        continue;
      }
      final key = e.name.trim().toLowerCase();
      if (key.isEmpty) continue;
      final p = byName.putIfAbsent(key, () => ExerciseProgress(e.name.trim()));
      p.entries.add(ProgressEntry(w, e));
      p.totalVolume += e.volume;
      final kg = e.weightKg;
      if (kg != null && (p.bestWeight == null || kg > p.bestWeight!)) p.bestWeight = kg;
      final b = e.bestSet;
      if (p.bestSet == null || b.compareTo(p.bestSet!) > 0) p.bestSet = b;
    }
  }
  final out = byName.values.toList()
    ..sort((a, b) => b.entries.last.session.startAt!.compareTo(a.entries.last.session.startAt!));
  return out;
}

/// Sessions and minutes in the week (Monday start, local) containing [now].
({int sessions, int minutes}) weeklySummary(List<Workout> sessions, [DateTime? now]) {
  final t = (now ?? DateTime.now()).toLocal();
  final d = t.day - (t.weekday - 1);
  final from = localDate(DateTime(t.year, t.month, d)),
      to = localDate(DateTime(t.year, t.month, d + 7));
  var count = 0, minutes = 0;
  for (final w in sessions) {
    if (!_counts(w) || w.date.compareTo(from) < 0 || w.date.compareTo(to) >= 0) continue;
    count++;
    if (w.isDone) minutes += w.elapsed().inMinutes;
  }
  return (sessions: count, minutes: minutes);
}

/// Sessions with a finished time span (calendar, hours, totals).
bool _finished(Workout w) => !w.deleted && w.isDone && w.startAt != null;

/// Done sessions per local date ("YYYY-MM-DD"), newest first per day.
Map<String, List<Workout>> sessionsByDay(Iterable<Workout> sessions) {
  final m = <String, List<Workout>>{};
  for (final w in sessions.where(_finished)) {
    (m[w.date] ??= []).add(w);
  }
  for (final l in m.values) {
    l.sort((a, b) => b.startAt!.compareTo(a.startAt!));
  }
  return m;
}

/// Month grid, Monday first: leading nulls up to the 1st, then every day,
/// padded with nulls to whole weeks (28..42 cells).
List<DateTime?> monthGrid(int year, int month) {
  final first = DateTime(year, month);
  final days = DateTime(year, month + 1, 0).day;
  final cells = <DateTime?>[
    ...List.filled(first.weekday - 1, null),
    for (var d = 1; d <= days; d++) DateTime(year, month, d),
  ];
  while (cells.length % 7 != 0) {
    cells.add(null);
  }
  return cells;
}

/// Month [offset] months from the month of [now] (negative = earlier).
DateTime monthAt(int offset, [DateTime? now]) {
  final t = now ?? DateTime.now();
  return DateTime(t.year, t.month + offset);
}

typedef ProgressTotals = ({
  Duration all,
  Duration month,
  Duration week,
  int sessions,
  int activeDays,
  double volume,
  double cardioKm,
});

/// Workout hours (sum of end - start of done sessions) overall / this
/// month / this week (Monday start), counts, strength volume (per set) and
/// cardio distance.
ProgressTotals computeTotals(Iterable<Workout> sessions, [DateTime? now]) {
  final t = (now ?? DateTime.now()).toLocal();
  final monthKey = localDate(DateTime(t.year, t.month)).substring(0, 7);
  final wk = DateTime(t.year, t.month, t.day - (t.weekday - 1));
  final from = localDate(wk), to = localDate(DateTime(wk.year, wk.month, wk.day + 7));
  var all = Duration.zero, month = Duration.zero, week = Duration.zero;
  var n = 0, volume = 0.0, km = 0.0;
  final days = <String>{};
  for (final w in sessions.where(_finished)) {
    final d = w.elapsed();
    n++;
    days.add(w.date);
    all += d;
    if (w.date.startsWith(monthKey)) month += d;
    if (w.date.compareTo(from) >= 0 && w.date.compareTo(to) < 0) week += d;
    for (final e in w.exercises) {
      volume += e.volume;
      if (e.isCardio) km += e.cardio.distanceKm ?? 0;
    }
  }
  return (
    all: all,
    month: month,
    week: week,
    sessions: n,
    activeDays: days.length,
    volume: volume,
    cardioKm: km,
  );
}

/// 90 min -> "1.5 h", 20 min -> "0.3 h", 0 -> "0 h".
String formatHours(Duration d) {
  final h = d.inMinutes / 60;
  return '${h == h.roundToDouble() ? h.toInt() : h.toStringAsFixed(1)} h';
}
