/// ReminderScheduler (ADDENDUM V): the facade the Android layer and the UI
/// call. It loads the state through injectable stores, runs the pure
/// [ReminderRules] and keeps the sent-log. Every method takes the time as an
/// argument (or uses the injected clock): no sleeps, no real network in tests.
library;

import 'package:shared_preferences/shared_preferences.dart';

import '../day_marks.dart';
import '../db.dart' show Scope;
import '../food_model.dart' show FoodDb;

import '../game/game_config.dart';
import '../game/game_service.dart' show Game;
import '../gym.dart';
import '../streaks.dart';
import '../travel/travel_models.dart';
import '../travel/travel_service.dart';
import '../workout_db.dart';
import '../workout_model.dart';
import 'gym_score.dart';
import 'gym_time_model.dart';
import 'motivation.dart';
import 'presence.dart';
import 'reminder_models.dart';
import 'reminder_rules.dart';
import 'target_times.dart';
import 'time_math.dart';
import 'widget_snapshot.dart';

/// Where the app data comes from (replaced by a fake in tests).
abstract class ReminderDataSource {
  Future<List<Workout>> workouts();
  Future<List<DayMark>> marks();
  Future<StreakRules> streakRules();
  Future<int> weeklyGoal();
  Future<List<Gym>> gyms();

  /// Local days ("YYYY-MM-DD") from [fromDay] with a food-diary entry.
  Future<Set<String>> mealDays(String fromDay);

  /// Local days from [fromDay] with a planned (not yet started) workout.
  Future<Set<String>> plannedDays(String fromDay);
}

/// The real app data (SQLite + preferences).
class DbReminderDataSource implements ReminderDataSource {
  @override
  Future<List<Workout>> workouts() => WorkoutDb.instance.logged();

  @override
  Future<List<DayMark>> marks() => DayMarkDb.instance.live();

  @override
  Future<StreakRules> streakRules() => StreakRules.load();

  @override
  Future<int> weeklyGoal() async {
    try {
      final p = await SharedPreferences.getInstance();
      return (p.getInt(Game.kWeeklyGoal(Scope.uid)) ?? GameConfig.defaultWeeklyGoal).clamp(
        GameConfig.minWeeklyGoal,
        GameConfig.maxWeeklyGoal,
      );
    } catch (_) {
      return GameConfig.defaultWeeklyGoal;
    }
  }

  @override
  Future<List<Gym>> gyms() => GymDb.instance.all();

  @override
  Future<Set<String>> mealDays(String fromDay) async => {
    for (final f in await FoodDb.instance.live())
      if (f.date.compareTo(fromDay) >= 0) f.date,
  };

  @override
  Future<Set<String>> plannedDays(String fromDay) async => {
    for (final w in await WorkoutDb.instance.plannedAfter(localDay(addDays(DateTime.parse(fromDay), -1))))
      if (!w.deleted && w.isPlanned) w.date,
  };
}

/// A plain in-memory source (tests, previews).
class MemoryReminderDataSource implements ReminderDataSource {
  MemoryReminderDataSource({
    this.workoutList = const [],
    this.markList = const [],
    this.rules = const StreakRules(),
    this.goal = 3,
    this.gymList = const [],
    this.meals = const {},
    this.planned = const {},
  });

  List<Workout> workoutList;
  List<DayMark> markList;
  StreakRules rules;
  int goal;
  List<Gym> gymList;

  /// Days with a food entry / a planned workout.
  Set<String> meals, planned;

  @override
  Future<List<Workout>> workouts() async => workoutList;

  @override
  Future<List<DayMark>> marks() async => markList;

  @override
  Future<StreakRules> streakRules() async => rules;

  @override
  Future<int> weeklyGoal() async => goal;

  @override
  Future<List<Gym>> gyms() async => gymList;

  @override
  Future<Set<String>> mealDays(String fromDay) async => {
    for (final d in meals)
      if (d.compareTo(fromDay) >= 0) d,
  };

  @override
  Future<Set<String>> plannedDays(String fromDay) async => {
    for (final d in planned)
      if (d.compareTo(fromDay) >= 0) d,
  };
}

/// The gym the user is expected at: the most used one among the done workouts
/// of the last 8 weeks, else the first saved gym (never Home / deleted).
Gym? primaryGym(Iterable<Gym> gyms, Iterable<Workout> workouts, DateTime now) {
  final real = [
    for (final g in gyms)
      if (!g.deleted && !g.isHome) g,
  ];
  if (real.isEmpty) return null;
  final from = now.subtract(const Duration(days: 56));
  final counts = <String, int>{};
  for (final w in workouts) {
    final s = parseIso(w.startAt);
    if (w.deleted || !w.isDone || w.gymId == null || s == null || s.isBefore(from)) continue;
    counts[w.gymId!] = (counts[w.gymId!] ?? 0) + 1;
  }
  real.sort((a, b) {
    final c = (counts[b.id] ?? 0).compareTo(counts[a.id] ?? 0);
    return c != 0 ? c : a.name.toLowerCase().compareTo(b.name.toLowerCase());
  });
  return real.first;
}

class ReminderScheduler {
  ReminderScheduler({
    required this.source,
    ReminderSettingsStore? settingsStore,
    TargetTimesStore? targetsStore,
    ReminderLogStore? log,
    PresenceStore? presence,
    this.travel,
    this.origin,
    String Function()? uid,
    DateTime Function()? clock,
    this.bank,
    MotivationHistoryStore? history,
    this.gems,
  }) : history = history ?? PrefsMotivationHistoryStore(),
       settingsStore = settingsStore ?? PrefsReminderSettingsStore(),
       targetsStore = targetsStore ?? TargetTimesStores.current,
       log = log ?? DbReminderLogStore(),
       presenceStore = presence ?? DbPresenceStore(),
       uid = uid ?? (() => Scope.uid),
       clock = clock ?? DateTime.now;

  final ReminderDataSource source;
  final ReminderSettingsStore settingsStore;
  final TargetTimesStore targetsStore;
  final ReminderLogStore log;
  final PresenceStore presenceStore;

  /// Null = no travel estimate (reminders use 20 minutes, not traffic aware).
  final TravelService? travel;

  /// The phone's current position for the trip start (null = unknown).
  final Future<LatLon?> Function()? origin;
  final String Function() uid;
  final DateTime Function() clock;

  /// The motivation message bank (0.13.3); null or returning null = no
  /// motivation reminders (the classic ones only, with their own texts).
  final MessageBank? Function()? bank;

  /// The last sent message ids (never reused within 14 sends).
  final MotivationHistoryStore history;

  /// The gem balance for gem lines and {gems} (null = unknown).
  final Future<int?> Function()? gems;

  /// How far back the log is read.
  static const logDays = 14;

  // ---------------------------------------------------------------- state

  Future<ReminderSettings> settings() => settingsStore.load(uid());
  Future<void> saveSettings(ReminderSettings s) => settingsStore.save(uid(), s);
  Future<TargetTimes> targets() => targetsStore.load(uid());
  Future<void> saveTargets(TargetTimes t) => targetsStore.save(uid(), t);

  /// The data every call below works on.
  Future<_Loaded> _load(DateTime now) async {
    final workouts = await source.workouts();
    final gyms = await source.gyms();
    final s = await settings();
    final tt = await targets();
    final entries = await log.since(localDay(addDays(now, -logDays)));
    final events = await presenceStore.events();
    final from = localDay(addDays(now, -foodDiaryActiveDays));
    Set<String> meals = const {}, planned = const {};
    // The food diary and the plan only shape the daily check: a failure
    // there must not stop the other reminders.
    try {
      meals = await source.mealDays(from);
    } catch (_) {}
    try {
      planned = await source.plannedDays(localDay(now));
    } catch (_) {}
    MotivationContext? motivation;
    final b = bank?.call();
    if (b != null && s.enabled && s.motivation.enabled) {
      int? balance;
      try {
        balance = await gems?.call();
      } catch (_) {}
      List<String> recent = const [];
      try {
        recent = await history.recent(uid());
      } catch (_) {}
      motivation = MotivationContext(bank: b, recent: recent, gems: balance, seed: stableHash(uid()));
    }
    return _Loaded(
      motivation: motivation,
      mealDays: meals,
      plannedDays: planned,
      settings: s,
      targets: tt,
      workouts: workouts,
      marks: await source.marks(),
      rules: await source.streakRules(),
      goal: await source.weeklyGoal(),
      gyms: gyms,
      log: entries,
      presence: PresenceModel(events, now: now),
    );
  }

  ReminderInput _input(DateTime now, _Loaded d, {TravelEstimate? estimate}) {
    final gym = primaryGym(d.gyms, d.workouts, now);
    final cached = estimate ?? travel?.cachedToday();
    final tm = cached?.minutes ?? 20;
    return ReminderInput(
      now: now,
      settings: d.settings,
      targets: d.targets,
      learned: GymTimeModel.fromWorkouts(d.workouts, now: now),
      workouts: d.workouts,
      marks: d.marks,
      streakRules: d.rules,
      weeklyGoal: d.goal,
      presence: d.presence,
      log: d.log,
      gymName: gym?.title,
      gymNames: {for (final g in d.gyms) g.id: g.title},
      travelMinutes: tm,
      travelTrafficAware: cached?.trafficAware ?? false,
      weighInDays: {
        for (final w in d.workouts)
          if (!w.deleted && w.checkin?.bodyWeightKg != null) localDay(parseIso(w.checkin!.at) ?? DateTime.parse(w.date)),
      },
      photoDays: {
        for (final w in d.workouts)
          if (!w.deleted && (w.checkin?.photos.isNotEmpty ?? false)) localDay(parseIso(w.checkin!.at) ?? DateTime.parse(w.date)),
      },
      mealDays: d.mealDays,
      plannedDays: d.plannedDays,
      motivation: d.motivation,
    );
  }

  /// The rules for [now] with the best travel number available (no provider call).
  Future<ReminderRules> rulesAt(DateTime now) async => ReminderRules(_input(now, await _load(now)));

  // -------------------------------------------------------------- due etc.

  /// Reminders due at [now] (highest priority first). When a TIME TO GO is
  /// about to fire and a travel provider is configured, the ETA is refreshed
  /// first (counted against the 3 scheduled calls a day).
  Future<List<ReminderEvent>> computeDue(DateTime now) async {
    final d = await _load(now);
    var input = _input(now, d);
    var rules = ReminderRules(input);
    final svc = travel;
    final gym = primaryGym(d.gyms, d.workouts, now);
    if (svc != null && gym != null && d.settings.enabled) {
      final soon = rules
          .plan(now)
          .where((e) => e.type == ReminderType.timeToGo)
          .where((e) => e.at.isBefore(now.add(const Duration(minutes: 45))) && e.at.isAfter(now.subtract(const Duration(minutes: 30))))
          .toList();
      final at = svc.cachedAt;
      final stale = at == null || now.difference(at) >= const Duration(minutes: 20);
      if (soon.isNotEmpty && stale) {
        final from = await origin?.call();
        final est = await svc.estimate(
          from: from,
          to: (lat: gym.lat, lon: gym.lon),
          departAt: soon.first.at,
        );
        input = _input(now, d, estimate: est);
        rules = ReminderRules(input);
      }
    }
    return rules.due();
  }

  /// Records that [e] was delivered (dedupe + daily cap + back-off).
  Future<void> recordSent(ReminderEvent e, [DateTime? now]) async {
    final t = now ?? clock();
    await log.add(LogEntry(key: e.key, type: e.type.wire, day: e.day, at: t, status: LogStatus.sent));
    await log.prune(t);
    await recordMessage(e.payload['msg_id']);
  }

  /// Remembers a sent motivation message id (no repeat within 14 sends).
  Future<void> recordMessage(Object? id) async {
    if (id is! String || id.isEmpty) return;
    try {
      await history.add(uid(), id);
    } catch (_) {}
  }

  /// The user tapped the notification or one of its actions (ends a back-off).
  Future<void> recordAction(String key, [DateTime? now]) async {
    final t = now ?? clock();
    await log.add(LogEntry(key: _baseKey(key), day: localDay(t), at: t, status: LogStatus.acted));
  }

  static String _baseKey(String key) => key.split('~s').first;

  /// Snooze: the reminder returns after [ReminderSettings.snoozeMin] minutes.
  /// Returns when it will return.
  /// [minutes] overrides it (the motivation "Later" button: 2 hours).
  Future<DateTime> snooze(String key, [DateTime? now, int? minutes]) async {
    final t = now ?? clock();
    final until = t.add(Duration(minutes: minutes ?? (await settings()).snoozeMin));
    await log.add(
      LogEntry(key: _baseKey(key), day: localDay(t), at: t, status: LogStatus.snoozed, until: until),
    );
    return until;
  }

  /// "Skip today": silences every remaining reminder of the day. The UI
  /// opens the day-reason sheet around this call.
  Future<void> skipToday([DateTime? now]) async {
    final t = now ?? clock();
    final day = localDay(t);
    await log.add(LogEntry(key: skipKey(day), day: day, at: t, status: LogStatus.skipped));
  }

  /// When the next reminder is due after [now]; null = none planned. Use it
  /// for the next wake-up.
  Future<DateTime?> nextDueAt(DateTime now) async => (await rulesAt(now)).nextDueAt();

  /// The planned reminders of the next 14 days, as the JSON a native
  /// scheduler can run without Dart:
  /// `{"v":1,"generated_at":ISO,"days":14,"events":[ReminderEvent.toJson...]}`.
  /// Goal / streak / at-gym reminders are not pre-computed (they depend on
  /// what happens); the app recomputes and rewrites this on open.
  Future<Map<String, dynamic>> schedule14Days(DateTime now) async {
    final rules = await rulesAt(now);
    // A milestone is posted at once by the live app (never pre-computed).
    final events = rules.upcoming(days: 14).where(
      (e) =>
          e.type != ReminderType.goal &&
          e.type != ReminderType.streakRisk &&
          e.type != ReminderType.atGym &&
          e.type != ReminderType.milestone,
    );
    return {
      'v': 1,
      'generated_at': now.toUtc().toIso8601String(),
      'days': 14,
      'snooze_min': rules.input.settings.snoozeMin,
      'events': [for (final e in events) e.toJson()],
    };
  }

  // ------------------------------------------------------------- presence

  /// Stores a geofence event (ignored when presence is not opted in).
  Future<bool> recordPresence(PresenceEvent e) async {
    if (!(await settings()).presenceEnabled) return false;
    await presenceStore.add(e);
    await presenceStore.prune(clock());
    return true;
  }

  Future<PresenceModel> presenceModel(DateTime now) async =>
      PresenceModel(await presenceStore.events(), now: now);

  // ---------------------------------------------------------------- scores

  /// Deviation and scores of every workout with a target.
  Future<GymTimeReport> gymTimeReport(DateTime now, {bool includeManual = false}) async {
    final d = await _load(now);
    return buildGymReport(
      workouts: d.workouts,
      targets: d.targets,
      now: now,
      arrivals: d.presence.firstArrivalByDay,
      tolerances: GymTolerances(onTimeMin: d.settings.onTimeMin, closeMin: d.settings.closeMin),
      includeManual: includeManual,
    );
  }

  Future<GymTimeModel> gymTimeModel(DateTime now) async =>
      GymTimeModel.fromWorkouts(await source.workouts(), now: now);

  // --------------------------------------------------------------- widgets

  /// The JSON for the home-screen widgets as of [now].
  Future<WidgetSnapshot> widgetSnapshot(DateTime now) async {
    final d = await _load(now);
    final input = _input(now, d);
    final rules = ReminderRules(input);
    final est = travel?.cachedToday() ??
        (d.settings.enabled
            ? TravelEstimate(minutes: input.travelMinutes ?? 20, trafficAware: false, source: 'fixed')
            : null);
    return buildWidgetSnapshot(
      now: now,
      workouts: d.workouts,
      marks: d.marks,
      rules: d.rules,
      weeklyGoal: d.goal,
      next: rules.nextExpected(),
      travel: est,
    );
  }

  /// "If I leave in [leaveIn] minutes, how long will it take?" (on demand,
  /// not counted against the 3 scheduled calls). Null without a saved gym.
  Future<TravelEstimate?> estimateTrip(DateTime now, {Duration leaveIn = Duration.zero}) async {
    final svc = travel;
    if (svc == null) return null;
    final workouts = await source.workouts();
    final gym = primaryGym(await source.gyms(), workouts, now);
    if (gym == null) return null;
    return svc.estimate(
      from: await origin?.call(),
      to: (lat: gym.lat, lon: gym.lon),
      departAt: now.add(leaveIn),
      onDemand: true,
    );
  }
}

class _Loaded {
  _Loaded({
    this.mealDays = const {},
    this.plannedDays = const {},
    required this.settings,
    required this.targets,
    required this.workouts,
    required this.marks,
    required this.rules,
    required this.goal,
    required this.gyms,
    required this.log,
    required this.presence,
    this.motivation,
  });

  final MotivationContext? motivation;
  final ReminderSettings settings;
  final TargetTimes targets;
  final List<Workout> workouts;
  final List<DayMark> marks;
  final StreakRules rules;
  final int goal;
  final List<Gym> gyms;
  final List<LogEntry> log;
  final PresenceModel presence;
  final Set<String> mealDays, plannedDays;
}
