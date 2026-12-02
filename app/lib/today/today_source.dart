/// Where the Today timeline reads its data and sends its actions. The app
/// uses [DbTodaySource] (local database + repository); tests and golden
/// images inject an in-memory source.
library;

import 'package:flutter/widgets.dart';

import '../day_marks.dart';
import '../game/game_engine.dart' show GameState;
import '../game/game_service.dart';
import '../nfc_store.dart' show applyNfcAtGym;
import '../reminders_ui/reminder_hub.dart' show GymGlance, ReminderHub;
import '../workout_gps.dart';
import '../streaks.dart' show StreakRules;
import '../timeline/day_timeline.dart';
import '../timeline/lane_engine.dart';
import '../timeline/timeline_repository.dart';
import '../workout_db.dart';
import '../workout_history.dart' show deleteSession;
import '../workout_model.dart';

abstract class TodaySource {
  const TodaySource();

  /// One entry per day, [from]..[to] inclusive, oldest first.
  Future<List<DayEntry>> days(String from, String to, String today);

  /// The lane index of ALL workouts.
  Future<LaneEngine> lanes(String today);

  /// Date of the first live workout (null = none yet).
  Future<String?> earliest();

  /// Streak + weekly goal for the strip (null = unavailable).
  Future<GameState?> game();

  /// The sessions library (session picker).
  Future<List<Routine>> sessions();

  /// Streak rules (the day-mark sheet says whether a reason keeps the streak).
  Future<StreakRules> streakRules();

  Future<Workout?> scheduleSession(String sessionId, String date, {String? variantId});
  Future<Workout> addItem(String date, Exercise item);
  Future<Workout?> repeat(String workoutId, String date);
  Future<DayMark> setMark(String date, String kind, String reason, String note);
  Future<bool> clearMark(String date);

  /// Starts planned [w]; returns another running workout (and leaves [w]
  /// alone) when one is still going.
  Future<Workout?> begin(Workout w);

  Future<void> save(Workout w);

  /// The single delete rule (confirm when running, Undo). True if deleted.
  Future<bool> delete(BuildContext context, Workout w);

  /// Saved gyms (quick log, start fix). Overridable for tests.
  Future<List<Gym>> gyms() => GymDb.instance.all();

  /// Current GPS fix, null when unavailable. Overridable for tests.
  Future<({double lat, double lon})?> fix() => currentFix();

  /// ADDENDUM T: at_gym by an NFC check-in shortly before the start (the
  /// database source reads the check-ins; others have none).
  Future<bool> nfcAtGym(Workout w) async => false;

  /// 0.11.0: the gym-time chips of done workouts and today's countdown / ETA
  /// line (null = none; the database source asks the reminder hub).
  Future<GymGlance?> gymGlance(DateTime now) async => null;

  /// Fires when anything shown may have changed.
  Listenable get changes;
}

/// The real app: local database through [TimelineRepository].
class DbTodaySource extends TodaySource {
  const DbTodaySource();

  TimelineRepository get _repo => TimelineRepository.instance;

  @override
  Future<List<DayEntry>> days(String from, String to, String today) => _repo.dayTimeline(from, to, today: today);

  @override
  Future<LaneEngine> lanes(String today) => _repo.laneEngine(today: today);

  @override
  Future<String?> earliest() => _repo.earliestWorkoutDate();

  @override
  Future<GameState?> game() async {
    await Game.instance.loadPrefs();
    return Game.instance.current();
  }

  @override
  Future<List<Routine>> sessions() => RoutineDb.instance.all();

  @override
  Future<StreakRules> streakRules() => StreakRules.load();

  @override
  Future<Workout?> scheduleSession(String sessionId, String date, {String? variantId}) =>
      _repo.scheduleSession(sessionId, date, variantId: variantId);

  @override
  Future<Workout> addItem(String date, Exercise item) => _repo.addItemToDay(date, item);

  @override
  Future<Workout?> repeat(String workoutId, String date) => _repo.repeatWorkout(workoutId, date);

  @override
  Future<DayMark> setMark(String date, String kind, String reason, String note) =>
      _repo.setDayMark(date, kind, reason: reason, note: note);

  @override
  Future<bool> clearMark(String date) => _repo.clearDayMark(date);

  @override
  Future<Workout?> begin(Workout w) => WorkoutDb.instance.begin(w);

  @override
  Future<void> save(Workout w) => WorkoutDb.instance.save(w);

  @override
  Future<bool> delete(BuildContext context, Workout w) => deleteSession(context, w);

  @override
  Future<bool> nfcAtGym(Workout w) => applyNfcAtGym(w);

  @override
  Future<GymGlance?> gymGlance(DateTime now) => ReminderHub.current.glance(now);

  static final Listenable _changes = Listenable.merge([
    WorkoutDb.instance.changes,
    DayMarkDb.instance.changes,
    Game.instance.prefs,
    ReminderHub.current.revision, // targets, travel, presence (0.11.0)
  ]);

  @override
  Listenable get changes => _changes;
}
