/// SESSION TIME graph data (ADDENDUM R item 2): one series per SESSION, the
/// X axis is the occurrence number of that session (1..n: a session done 10
/// times is numbered 1..10), Y = minutes. Pure Dart.
library;

import '../workout_model.dart';

/// One finished workout of a session.
class SessionPoint {
  const SessionPoint({
    required this.n,
    required this.date,
    required this.minutes,
    required this.workoutId,
  });

  /// 1-based occurrence number.
  final int n;

  /// "YYYY-MM-DD".
  final String date;
  final double minutes;
  final String workoutId;
}

class SessionSeries {
  SessionSeries({
    required this.key,
    required this.name,
    required this.color,
    required this.points,
    required this.lastStart,
  });

  /// Session id, or "name:" + the lower-case name for ad-hoc workouts.
  final String key;
  final String name;

  /// "#RRGGBB" (the latest workout's colour; neutral when none).
  final String color;

  /// Oldest first; points[i].n == i + 1.
  final List<SessionPoint> points;

  /// Start of the newest workout (ordering the chips).
  final DateTime lastStart;

  late final double average =
      points.isEmpty ? 0 : points.fold(0.0, (a, p) => a + p.minutes) / points.length;

  late final double maxMinutes = points.fold(0.0, (a, p) => p.minutes > a ? p.minutes : a);

  List<double> get minutes => [for (final p in points) p.minutes];

  /// "Push Day, 12 workouts, average 54 minutes, last 61 minutes".
  String get summary => points.isEmpty
      ? '$name, no workouts'
      : '$name, ${points.length} workout${points.length == 1 ? '' : 's'}, '
            'average ${average.round()} minutes, last ${points.last.minutes.round()} minutes';
}

/// Finished workouts that have a real span (planned / running never count).
bool _timed(Workout w) => !w.deleted && w.isDone && w.startAt != null && w.endAt != null;

String sessionKeyOf(Workout w) {
  final id = w.routineId?.trim() ?? '';
  return id.isNotEmpty ? id : 'name:${w.title.trim().toLowerCase()}';
}

/// One series per session, the most recently done first.
List<SessionSeries> buildSessionSeries(Iterable<Workout> sessions) {
  final done = <({Workout w, DateTime start, double minutes})>[];
  for (final w in sessions) {
    if (!_timed(w)) continue;
    final s = DateTime.tryParse(w.startAt!);
    if (s == null) continue;
    final m = w.elapsed().inSeconds / 60;
    if (m <= 0) continue;
    done.add((w: w, start: s, minutes: m));
  }
  done.sort((a, b) => a.start.compareTo(b.start));
  final groups = <String, List<({Workout w, DateTime start, double minutes})>>{};
  for (final d in done) {
    (groups[sessionKeyOf(d.w)] ??= []).add(d);
  }
  final out = [
    for (final e in groups.entries)
      SessionSeries(
        key: e.key,
        name: e.value.last.w.title,
        color: _lastColor(e.value.map((d) => d.w)),
        lastStart: e.value.last.start,
        points: [
          for (var i = 0; i < e.value.length; i++)
            SessionPoint(
              n: i + 1,
              date: e.value[i].w.date,
              minutes: e.value[i].minutes,
              workoutId: e.value[i].w.id,
            ),
        ],
      ),
  ]..sort((a, b) => b.lastStart.compareTo(a.lastStart));
  return out;
}

String _lastColor(Iterable<Workout> ws) {
  String? c;
  for (final w in ws) {
    c = cleanColor(w.color) ?? c;
  }
  return c ?? neutralColor;
}
