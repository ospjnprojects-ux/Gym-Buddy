// Shared builders for the 0.11.0 reminder / travel tests. Everything hangs off
// explicit DateTimes: no test reads the wall clock.
import 'package:gymbuddy/day_marks.dart';
import 'package:gymbuddy/reminders/presence.dart';
import 'package:gymbuddy/workout_model.dart';

/// Thursday 8 October 2026, 12:00 local.
final thursdayNoon = DateTime(2026, 10, 8, 12);

int _n = 0;

/// A finished, non-manual workout that started at [start] (local).
Workout doneAt(
  DateTime start, {
  int minutes = 60,
  bool manual = false,
  String? gymId,
  String? color,
  String? routineId,
  String name = 'Push Day',
  bool atGym = true,
  String status = statusDone,
  bool deleted = false,
  Checkin? checkin,
}) {
  final end = start.add(Duration(minutes: minutes));
  return Workout(
    id: 'w${_n++}',
    name: name,
    routineId: routineId,
    date: localDate(start),
    day: weekdays[start.weekday - 1],
    status: status,
    startAt: start.toUtc().toIso8601String(),
    endAt: status == statusDone ? end.toUtc().toIso8601String() : null,
    updatedAt: start.toUtc().toIso8601String(),
    manual: manual,
    atGym: atGym,
    gymId: gymId,
    color: color,
    deleted: deleted,
    checkin: checkin,
  );
}

/// Workouts every [weekday] (1 = Monday) at [hour]:[minute] for the last
/// [weeks] weeks before [now] (the most recent one at most a week ago).
List<Workout> weekly(
  DateTime now,
  int weekday,
  int hour,
  int minute, {
  int weeks = 4,
  List<int> minuteJitter = const [0],
  String name = 'Push Day',
  String? color,
  String? routineId,
}) {
  final out = <Workout>[];
  var d = DateTime(now.year, now.month, now.day);
  while (d.weekday != weekday || !d.isBefore(DateTime(now.year, now.month, now.day))) {
    d = DateTime(d.year, d.month, d.day - 1);
  }
  for (var i = 0; i < weeks; i++) {
    final day = DateTime(d.year, d.month, d.day - 7 * i);
    final j = minuteJitter[i % minuteJitter.length];
    out.add(doneAt(DateTime(day.year, day.month, day.day, hour, minute + j), name: name, color: color, routineId: routineId));
  }
  return out;
}

Gym ironTemple() => Gym(id: 'g1', name: 'Iron Temple', lat: 28.6139, lon: 77.2090);

PresenceEvent enter(DateTime at, {String gym = 'g1'}) =>
    PresenceEvent(gymId: gym, kind: PresenceKind.enter, at: at);

PresenceEvent exitAt(DateTime at, {String gym = 'g1'}) =>
    PresenceEvent(gymId: gym, kind: PresenceKind.exit, at: at);

DayMark mark(String date, String kind) => DayMark(date: date, kind: kind);
