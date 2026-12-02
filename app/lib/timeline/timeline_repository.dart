/// Data helpers the Today timeline needs (ADDENDUM L). No UI.
library;

import '../day_marks.dart';
import '../db.dart' show Scope;
import '../location_prefs.dart' show applyDefaultLocation;
import '../streaks.dart' show dayOf;
import '../workout_db.dart';
import '../workout_model.dart';
import 'day_timeline.dart';
import 'lane_engine.dart';

class TimelineRepository {
  TimelineRepository._();
  static final TimelineRepository instance = TimelineRepository._();

  WorkoutDb get _w => WorkoutDb.instance;
  RoutineDb get _r => RoutineDb.instance;
  DayMarkDb get _m => DayMarkDb.instance;

  /// Live workouts (any status) of [date] in time order.
  Future<List<Workout>> workoutsForDay(String date) async =>
      (await _w.onDate(date))..sort(dayOrder);

  /// One [DayEntry] per day from [from] to [to] inclusive (oldest first).
  /// [today] defaults to the phone's local date.
  Future<List<DayEntry>> dayTimeline(String from, String to, {String? today}) async {
    final ws = await _w.rows(
      where: 'deleted = 0 AND date >= ? AND date <= ?',
      args: [from, to],
    );
    return buildDayTimeline(
      from,
      to,
      ws.map(Workout.fromRow),
      await _m.between(from, to),
      today: today ?? localDate(DateTime.now()),
    );
  }

  /// Lane index of ALL workouts (lines continue far beyond the loaded
  /// window). Cheap: only session id, date and colour are read.
  Future<LaneEngine> laneEngine({String? today}) async {
    final rows = await _w.rows(
      where: 'deleted = 0 AND routine_id IS NOT NULL',
      orderBy: 'date ASC',
    );
    final colors = {
      for (final r in await _r.all())
        if (r.color != null) r.id: r.color!,
    };
    return LaneEngine.build(
      rows.map(Workout.fromRow),
      today: today ?? localDate(DateTime.now()),
      sessionColors: colors,
    );
  }

  /// Earliest workout date (live), or null when there are none.
  Future<String?> earliestWorkoutDate() async {
    final l = await _w.rows(where: 'deleted = 0', orderBy: 'date ASC', limit: 1);
    return l.isEmpty ? null : l.first['date'] as String;
  }

  /// A PLANNED copy of session [sessionId] on [date]: fresh items, the
  /// session's name, description, colour, icon and estimate. Null when the
  /// session does not exist (or was deleted). [variantId]: start a variant
  /// of the session (its sets; unknown = main).
  Future<Workout?> scheduleSession(String sessionId, String date, {String? variantId}) async {
    final s = (await _r.all()).where((r) => r.id == sessionId).firstOrNull;
    final day = dayOf(date);
    if (s == null || day == null) return null;
    final w = Workout.plan(
      name: s.name,
      routine: s,
      variantId: variantId,
      day: DateTime(day.year, day.month, day.day),
    );
    await applyDefaultLocation(w); // a yoga-only session -> Home (setting)
    await _w.save(w);
    return w;
  }

  /// A new PLANNED copy of workout [workoutId] on [date] (fresh items, same
  /// name/description/colour/icon/session/estimate/gym). Null when unknown.
  Future<Workout?> repeatWorkout(String workoutId, String date) async {
    final src = await _w.byId(workoutId);
    final day = dayOf(date);
    if (src == null || src.deleted || day == null) return null;
    final w = Workout.plan(name: src.name, day: DateTime(day.year, day.month, day.day), kind: src.kind)
      ..yoga = src.yoga?.freshCopy()
      ..routineId = src.routineId
      ..variantId = src.variantId
      ..variantName = src.variantName
      ..description = src.description
      ..color = src.color
      ..icon = src.icon
      ..estimatedMin = src.estimatedMin
      ..exercises = [for (final e in src.exercises) e.fresh()]
      ..gymId = src.gymId
      ..gymName = src.gymName
      ..gymLat = src.gymLat
      ..gymLon = src.gymLon;
    await _w.save(w);
    return w;
  }

  /// Adds [item] to the day: to the running workout of that day, else to a
  /// planned one, else to the latest done one; creates a planned workout
  /// when the day has none. Returns the workout it went into.
  Future<Workout> addItemToDay(String date, Exercise item) async {
    final ws = await workoutsForDay(date);
    Workout? target = ws.where((w) => w.isRunning).firstOrNull ??
        ws.where((w) => w.isPlanned).firstOrNull ??
        ws.where((w) => w.isDone).lastOrNull;
    final fresh = target == null;
    if (target == null) {
      final day = dayOf(date)!;
      target = Workout.plan(day: DateTime(day.year, day.month, day.day))
        ..color = neutralColor
        ..icon = defaultIcon;
    }
    target.exercises.add(item);
    if (fresh) await applyDefaultLocation(target); // a lone yoga item -> Home
    await _w.save(target);
    return target;
  }

  /// Marks [date] (replaces an existing mark).
  Future<DayMark> setDayMark(String date, String kind, {String reason = '', String note = ''}) =>
      _m.set(date, kind, reason: reason, note: note);

  /// Removes the mark of [date] (tombstone); false when there was none.
  Future<bool> clearDayMark(String date) => _m.clear(date);

  /// Marks of the signed-in user for the streak engines.
  Future<List<DayMark>> allMarks() => _m.live();

  /// The profile the repository currently reads.
  String get userId => Scope.uid;
}
