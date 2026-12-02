/// ReminderHub (0.11.0, ADDENDUM V Phase 2): the ONE place that connects the
/// reminder engine (lib/reminders/, lib/travel/) with the Android layer
/// (lib/native/) and the screens.
///
///  - [refresh] (app start / resume, every relevant data change, settings):
///    the widget snapshot -> [NativeWidgets.updateSnapshot]; with the master
///    switch on, the 14-day schedule -> [NativeScheduler.updateSchedule] and
///    the next wake-up; the gym fences when presence is opted in.
///  - [tick] is the Dart reminder tick (live app and the headless
///    `reminderTick` entrypoint): due reminders -> notifications -> sent-log.
///  - notification / widget interactions ([handleAction]): Start workout,
///    Snooze 30 min, Skip today, deep links; the UI part is published on
///    [intents] (HomeShell / the Timeline consume it).
///  - presence events are drained from [NativePresence] into the PresenceStore.
///
/// Nothing here throws: every native or database failure is swallowed (the
/// next refresh tries again). No timers: work is coalesced with microtasks.
library;

import 'dart:async';
import 'dart:convert';

import 'package:flutter/widgets.dart';
import 'package:geolocator/geolocator.dart';
import 'package:http/http.dart' as http;

import '../auth.dart';
import '../day_marks.dart';
import '../db.dart' show Scope;
import '../game/game_service.dart' show Game;
import '../gym.dart';
import '../native/background_entry.dart' show installBackgroundHandlers;
import '../native/native.dart';
import '../gems/gem_config.dart' show GemConfig, gemName;
import '../gems/gem_store.dart' show Gems;
import '../reminders/gym_score.dart';
import '../reminders/motivation.dart';
import '../reminders/motivation_asset.dart';
import '../reminders/presence.dart' as rp;
import '../reminders/reminder_models.dart';
import '../food_model.dart' show FoodDb;
import '../nutrition_dash/food_scan_router.dart' show FoodScanRouter;
import '../nutrition_dash/food_widget_sync.dart' show FoodWidgetSync;
import '../reminders/reminder_rules.dart' show TodayLine, nudgeSuggestedMinutes, reminderLabel, staleAfter;
import '../reminders/tick_log.dart';

import '../reminders/reminder_scheduler.dart';
import '../reminders/target_times.dart';
import '../reminders/time_math.dart';
import '../reminders/widget_snapshot.dart';
import '../travel/travel_models.dart';
import '../travel/travel_service.dart';
import '../workout_db.dart';

// ------------------------------------------------------------------ intents

/// What the UI should open after a notification / widget interaction.
enum ReminderIntentKind { start, skip, timeline, checkinWeight, checkinPhoto, dietAdd }

class ReminderIntent {
  const ReminderIntent(this.kind, {this.routineId, this.key});
  final ReminderIntentKind kind;

  /// Start workout: the suggested session (null = let the user pick).
  final String? routineId;

  /// The reminder it came from.
  final String? key;

  @override
  String toString() => 'ReminderIntent(${kind.name}, $routineId)';
}

// ------------------------------------------------------------------ glance

/// What the Timeline shows from the gym-time engine: the deviation chips of
/// done workouts and the countdown / ETA line on today's hero.
class GymGlance {
  const GymGlance({this.entries = const {}, this.heroLine});

  /// Workout id -> its scored deviation (only workouts with a target).
  final Map<String, DeviationEntry> entries;

  /// "Leave in 18 min, 22 min drive" when the next expected time is near.
  final String? heroLine;

  /// "+12 min, 88" for workout [id], null without a target.
  String? chipFor(String id) => entries[id]?.chip;

  static const empty = GymGlance();
}

/// The hero line shows from this long before the expected time ...
const heroLeadMinutes = 180;

/// ... until this long after it.
const heroLagMinutes = 30;

String travelWord(TravelMode m) => switch (m) {
  TravelMode.driving => 'drive',
  TravelMode.walking => 'walk',
  TravelMode.cycling => 'ride',
};

/// "Leave in 18 min, 22 min drive" / "Leave now, 22 min drive" /
/// "Gym time 19:00, 22 min drive" (just after it); null when the expected
/// time [at] is not near [now] (another day, more than 3 h away, past).
String? heroLine(DateTime now, DateTime? at, int travelMinutes, TravelMode mode, {bool traffic = false}) {
  if (at == null || localDay(now) != localDay(at)) return null;
  final until = at.difference(now).inMinutes;
  if (until > heroLeadMinutes || until < -heroLagMinutes) return null;
  final trip = '$travelMinutes min ${travelWord(mode)}${traffic ? ' with traffic' : ''}';
  final leave = until - travelMinutes;
  if (leave >= 60) return 'Leave at ${hhmm(at.subtract(Duration(minutes: travelMinutes)))}, $trip';
  if (leave >= 1) return 'Leave in $leave min, $trip';
  if (until > 0) return 'Leave now, $trip';
  return 'Gym time ${hhmm(at)}, $trip';
}

// ---------------------------------------------------------------- mapping

NotificationChannelId _channel(String c) => switch (c) {
  'measurements' => NotificationChannelId.measurements,
  'goals' => NotificationChannelId.goals,
  'nudges' => NotificationChannelId.nudges,
  _ => NotificationChannelId.reminders,
};

NotificationRoute _route(Object? action) => switch (action) {
  'open_checkin_weight' => NotificationRoute.checkinWeight,
  'open_checkin_photo' => NotificationRoute.checkinPhoto,
  'start_workout' => NotificationRoute.start,
  'open_diet_add' => NotificationRoute.dietAdd,
  _ => NotificationRoute.timeline, // also 'open_today'
};

/// "Later" on a motivation notification snoozes this long.
const laterMinutes = 120;

/// The notification of reminder [e] (buttons by type, tap route by payload).
/// 0.13.3: a reminder with a bank text carries the colourful `style`;
/// motivation ones get "Let's go" / "Later" (none on a rest-day note or a
/// milestone).
NotificationSpec notificationFor(ReminderEvent e) {
  // Log nudges get Snooze only: "Start workout / Skip today" belong to the gym.
  final measure = e.type == ReminderType.weighIn || e.type == ReminderType.photo || e.type == ReminderType.dailyLog;
  final nudge = e.payload['nudge'] is Map ? Map<String, Object?>.from(e.payload['nudge'] as Map) : null;
  final List<NotificationButton> buttons;
  if (e.type.isMotivation) {
    buttons = nudge?['buttons'] == false ? const [] : const [NotificationButton.go, NotificationButton.later];
  } else if (measure) {
    buttons = const [NotificationButton.snooze];
  } else {
    buttons = const [NotificationButton.start, NotificationButton.snooze, NotificationButton.skip];
  }
  final payload = {'type': e.type.wire, ...e.payload}..remove('nudge');
  return NotificationSpec(
    id: e.notificationId,
    title: e.title,
    body: e.body,
    channel: _channel(e.channel),
    buttons: buttons,
    route: _route(e.payload['action']),
    key: e.key,
    payload: jsonEncode(payload),
    style: nudge == null ? null : ({...nudge}..remove('buttons')),
    laterMinutes: laterMinutes,
  );
}

/// One entry of the native fallback schedule. It expires when it is no
/// longer useful ([staleAfter]) and, with [settings], no later than the
/// start of the next quiet hours (the native fallback does not know them).
ScheduledReminder scheduledFor(ReminderEvent e, [ReminderSettings? settings]) {
  var expires = e.at.add(staleAfter(e.type));
  final s = settings;
  if (s != null && s.quietStartMin != s.quietEndMin) {
    var quiet = atMinute(e.at, s.quietStartMin);
    if (!quiet.isAfter(e.at)) quiet = atMinute(addDays(e.at, 1), s.quietStartMin);
    if (quiet.isBefore(expires)) expires = quiet;
  }
  return ScheduledReminder(at: e.at, notification: notificationFor(e), expiresAt: expires, type: e.type.wire);
}

/// The Dart [WidgetSnapshot] in the shape the Kotlin widgets read (flat
/// camelCase keys, see android/NATIVE_NOTES.md). [gym] = the expected gym.
Map<String, Object?> nativeWidgetMap(Map<String, dynamic> d, {String? gym}) {
  final streak = d['streak'] is Map ? d['streak'] as Map : const {};
  final rest = d['rest'] is Map ? d['rest'] as Map : const {};
  final week = d['week'] is Map ? d['week'] as Map : const {};
  final days = week['days'] is List ? week['days'] as List : const [];
  final runs = week['runs'] is List ? week['runs'] as List : const [];
  final next = d['next'] is Map ? d['next'] as Map : null;
  final session = next?['session'] is Map ? next!['session'] as Map : null;
  final at = parseIso(next?['at'] as String?);
  final eta = (next?['eta_text'] as String?) ?? '';
  return {
    'v': d['v'],
    'generatedAt': d['generated_at'],
    'streakDays': streak['days'] ?? 0,
    'streakBest': streak['best'] ?? 0,
    'restUsed': rest['used'] ?? 0,
    'restBudget': rest['total'] ?? 6,
    'week': [
      for (final x in days)
        if (x is Map)
          {
            'date': x['date'],
            'label': '${x['label'] ?? ''}'.isEmpty ? '' : '${x['label']}'.substring(0, 1),
            'state': x['kind'] == 'none' && x['is_today'] == true ? 'today' : x['kind'],
            'color': x['color'],
            'today': x['is_today'] == true,
            'workouts': x['workouts'],
          },
    ],
    'joinedRuns': [
      for (final r in runs)
        if (r is Map) {'from': r['start'], 'to': r['end']},
    ],
    'weekGoal': d['goal'],
    'next': next == null
        ? null
        : {
            'title': session?['name'] ?? 'Workout',
            'color': session?['color'],
            'icon': session?['icon'],
            'targetTime': next['target_text'],
            'learnedTime': next['learned_text'],
            'uses': next['used'],
            'atMs': at?.millisecondsSinceEpoch,
            'dayLabel': next['day_label'],
            'countdown': next['countdown'],
            'eta': eta.isEmpty ? null : eta,
            'gym': gym,
          },
    'theme': d['theme'],
  };
}

/// Reminders on for this long without a single background tick: the phone
/// probably stops the app in the background (battery saver).
const batteryHintAfter = Duration(hours: 24);

/// True when the Reminders page should show the battery-setting hint: the
/// master switch is on and the background tick has not run for 24 hours
/// (or never ran although reminders were scheduled more than 24 hours ago).
bool needsBatteryHint({
  required bool enabled,
  required DateTime now,
  DateTime? lastTick,
  DateTime? scheduledSince,
}) {
  if (!enabled) return false;
  if (lastTick != null) return now.difference(lastTick) >= batteryHintAfter;
  return scheduledSince != null && now.difference(scheduledSince) >= batteryHintAfter;
}

/// Mark names in the [TickLogStore].
const markScheduledSince = 'scheduled_since';
const markPromptedAt = 'prompted_at';

// ---------------------------------------------------------------- the hub

class ReminderHub with WidgetsBindingObserver {
  ReminderHub({
    ReminderDataSource? source,
    ReminderSettingsStore? settingsStore,
    TargetTimesStore? targets,
    ReminderLogStore? log,
    rp.PresenceStore? presence,
    TravelSettingsStore? travelSettings,
    ApiKeyStore? keys,
    CallBudgetStore? budget,
    http.Client? client,
    DateTime Function()? clock,
    Future<LatLon?> Function()? origin,
    String Function()? uid,
    TickLogStore? tickLog,
    MessageBank? Function()? bank,
    this.loadBank,
    MotivationHistoryStore? history,
    Future<int?> Function()? gems,
  }) : source = source ?? DbReminderDataSource(),
       clock = clock ?? DateTime.now,
       uid = uid ?? (() => Scope.uid),
       travelSettings = travelSettings ?? PrefsTravelSettingsStore(),
       keys = keys ?? SecureApiKeyStore() {
    this.tickLog = tickLog ?? PrefsTickLogStore(this.uid);
    travel = TravelService(
      uid: this.uid,
      settingsStore: this.travelSettings,
      keys: this.keys,
      budget: TravelCallBudget(budget ?? PrefsCallBudgetStore()),
      client: client,
      clock: this.clock,
    );
    scheduler = ReminderScheduler(
      source: this.source,
      settingsStore: settingsStore,
      targetsStore: targets,
      log: log,
      presence: presence,
      travel: travel,
      origin: origin ?? _deviceOrigin,
      uid: this.uid,
      clock: this.clock,
      bank: bank,
      history: history,
      gems: gems,
    );
  }

  /// The app: the message bank from the asset, the Prefs history, the
  /// wallet's balance (0.13.3 motivation).
  factory ReminderHub.app() => ReminderHub(
    bank: () => MessageBank.loaded,
    loadBank: ensureMessageBank,
    gems: () async {
      await Gems.instance.ensureLoaded();
      return Gems.instance.balance.value;
    },
  )..foodWidget = true;

  /// 0.17.0 (G1-C): the app hub also keeps the home-screen food widget fresh.
  bool foodWidget = false;

  /// Everything in memory (tests, previews): no database, no network.
  factory ReminderHub.memory({
    MemoryReminderDataSource? source,
    DateTime Function()? clock,
    Future<LatLon?> Function()? origin,
    http.Client? client,
    String uid = 'u1',
    MessageBank? bank,
    int? gems,
  }) => ReminderHub(
    source: source ?? MemoryReminderDataSource(),
    settingsStore: MemoryReminderSettingsStore(),
    targets: MemoryTargetTimesStore(),
    log: MemoryReminderLogStore(),
    presence: rp.MemoryPresenceStore(),
    travelSettings: MemoryTravelSettingsStore(),
    keys: MemoryApiKeyStore(),
    budget: MemoryCallBudgetStore(),
    client: client,
    clock: clock,
    origin: origin ?? () async => null,
    uid: () => uid,
    tickLog: MemoryTickLogStore(),
    bank: bank == null ? null : () => bank,
    history: MemoryMotivationHistoryStore(),
    gems: () async => gems,
  );

  static ReminderHub? _current;

  /// The hub of this process (the headless isolate gets its own fresh one).
  static ReminderHub get current => _current ??= ReminderHub.app();
  static set current(ReminderHub h) => _current = h;
  static ReminderHub? get peek => _current;

  /// Pending UI work from a notification / widget interaction.
  static final intents = ValueNotifier<ReminderIntent?>(null);

  /// Tests: forget the hub and any pending intent.
  static void resetForTests() {
    _current?.detach();
    _current = null;
    intents.value = null;
  }

  final ReminderDataSource source;

  /// Reads the message bank before a refresh / tick (null: nothing to load).
  final Future<MessageBank?> Function()? loadBank;
  final DateTime Function() clock;
  final String Function() uid;
  final TravelSettingsStore travelSettings;
  final ApiKeyStore keys;
  late final TravelService travel;
  late final ReminderScheduler scheduler;

  /// Breadcrumbs of the ticks (7 days) and two small marks (0.12.3).
  late final TickLogStore tickLog;

  /// Bumps after every refresh / handled event (screens listen to it).
  final revision = ValueNotifier<int>(0);

  /// Last presence registration problem (null = fine / not registered).
  PresenceError? presenceError;
  DateTime? lastRefresh;

  // -------------------------------------------------------------- attach

  bool _attached = false;
  StreamSubscription<NotificationAction>? _actionsSub;
  StreamSubscription<void>? _presenceSub;
  Listenable? _data;

  /// Live app start (HomeShell): installs the tick handler, listens to data
  /// changes, the app lifecycle, notification actions and presence events,
  /// then refreshes once. Idempotent.
  void attach() {
    if (_attached) return;
    _attached = true;
    installBackgroundHandlers();
    NativeScheduler.current; // answers live 'tick' calls from now on
    try {
      WidgetsBinding.instance.addObserver(this);
    } catch (_) {}
    _data = Listenable.merge([
      WorkoutDb.instance.changes,
      DayMarkDb.instance.changes,
      GymDb.instance.changes,
      Game.instance.prefs,
      FoodDb.instance.changes, // 0.12.3 daily check: "a meal" is missing
    ])..addListener(changed);
    try {
      _actionsSub = NativeNotifications.current.actions.listen((a) => handleAction(a));
    } catch (_) {}
    try {
      _presenceSub = NativePresence.current.eventsAvailable.listen((_) => drainPresence());
    } catch (_) {}
    unawaited(takePendingActions());
    unawaited(refresh('start'));
    if (foodWidget) FoodWidgetSync.instance.attach(); // 0.17.0 food widget
  }

  void detach() {
    if (!_attached) return;
    _attached = false;
    try {
      WidgetsBinding.instance.removeObserver(this);
    } catch (_) {}
    _data?.removeListener(changed);
    _data = null;
    _actionsSub?.cancel();
    _actionsSub = null;
    _presenceSub?.cancel();
    _presenceSub = null;
    if (foodWidget) FoodWidgetSync.peek?.detach();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) return;
    unawaited(takePendingActions());
    unawaited(refresh('resume'));
  }

  bool _queued = false;

  /// Something shown on a widget / in the schedule may have changed: one
  /// refresh after the current burst of changes.
  void changed() {
    if (_queued) return;
    _queued = true;
    scheduleMicrotask(() {
      _queued = false;
      unawaited(refresh('data'));
    });
  }

  // ------------------------------------------------------------- refresh

  Future<void>? _running;
  bool _again = false;

  /// Rewrites the widget snapshot and (master switch on) the schedule; keeps
  /// the gym fences in line with the presence opt-in. Calls during a running
  /// refresh are coalesced into one more pass.
  Future<void> refresh([String reason = 'change']) {
    final r = _running;
    if (r != null) {
      _again = true;
      return r;
    }
    final f = _loop().whenComplete(() => _running = null);
    _running = f;
    return f;
  }

  Future<void> _loop() async {
    do {
      _again = false;
      await _refreshOnce();
    } while (_again);
  }

  Future<void> _bank() async {
    try {
      await loadBank?.call();
    } catch (_) {}
  }

  Future<void> _refreshOnce() async {
    final now = clock();
    await _bank();
    await updateWidgets(now);
    ReminderSettings s;
    try {
      s = await scheduler.settings();
    } catch (_) {
      return;
    }
    await _syncFired();
    try {
      if (!s.enabled) {
        await NativeScheduler.current.cancelAll();
      } else {
        await _writeSchedule(s, now);
        if (await tickLog.getMark(markScheduledSince) == null) {
          await tickLog.setMark(markScheduledSince, now.millisecondsSinceEpoch);
        }
      }
    } catch (_) {}
    if (s.enabled) await cancelResolved(now);
    if (s.enabled && s.motivation.enabled && s.motivation.milestoneEnabled) await postInstant(now);
    await _syncPresence(s);
    lastRefresh = now;
    revision.value++;
  }

  /// The 14-day schedule -> the native fallback; headless ticks on; the
  /// periodic tick and the next wake-up planned.
  Future<void> _writeSchedule(ReminderSettings s, DateTime now) async {
    final json = await scheduler.schedule14Days(now);
    final events = [
      for (final j in (json['events'] as List? ?? const [])) ?ReminderEvent.fromJson(j),
    ];
    await NativeScheduler.current.updateSchedule(
      [for (final e in events) scheduledFor(e, s)],

      arrival: await _arrival(s, now),
    );
    await NativeScheduler.current.setHeadless(true);
    await NativeScheduler.current.ensure();
    await NativeScheduler.current.planNext(await scheduler.nextDueAt(now));
  }

  /// Keys whose notification was already removed in this process.
  final _cleared = <String>{};

  /// Removes today's weigh-in once the weight is logged and the daily check
  /// once nothing is missing (also their snoozed re-deliveries and the
  /// native snooze re-post). Returns the keys cleared now.
  Future<List<String>> cancelResolved(DateTime now) async {
    final out = <String>[];
    try {
      final rules = await scheduler.rulesAt(now);
      for (final key in rules.resolvedToday()) {
        if (!_cleared.add(key)) continue;
        for (final k in [key, for (var i = 1; i <= 3; i++) '$key~s$i']) {
          await NativeNotifications.current.cancel(_idOf(k));
        }
        out.add(key);
      }
    } catch (_) {}
    if (out.isNotEmpty) {
      await _crumbs(now, 'data', [
        for (final k in out) TickCrumb(at: now, reason: 'data', decision: 'skip', detail: 'cleared $k: done'),
      ]);
    }
    return out;
  }

  /// A streak milestone reached by the session just finished is posted at
  /// once (not at the next tick). Returns how many were posted.
  Future<int> postInstant(DateTime now) async {
    var n = 0;
    try {
      for (final e in await scheduler.computeDue(now)) {
        if (e.type != ReminderType.milestone) continue;
        if (await NativeNotifications.current.show(notificationFor(e))) {
          await scheduler.recordSent(e, now);
          n++;
          await _crumbs(now, 'data', [
            TickCrumb(at: now, reason: 'data', decision: 'sent', detail: '${reminderLabel(e.type)} (${e.key})'),
          ]);
        }
      }
    } catch (_) {}
    return n;
  }

  static int _idOf(String key) =>
      ReminderEvent(key: key, type: ReminderType.weighIn, at: DateTime(2000), title: '', body: '').notificationId;

  Future<void> _crumbs(DateTime now, String reason, List<TickCrumb> c) async {
    try {
      await addCrumbs(tickLog, c, now);
    } catch (_) {}
  }

  /// What fires today and why (Reminders page).
  Future<List<TodayLine>> todayOverview(DateTime now) async {
    try {
      return (await scheduler.rulesAt(now)).todayOverview();
    } catch (_) {
      return const [];
    }
  }

  /// The widget snapshot as of [now] -> the native widgets.
  Future<void> updateWidgets(DateTime now) async {
    try {
      final snap = await scheduler.widgetSnapshot(now);
      String? gym;
      try {
        gym = primaryGym(await source.gyms(), await source.workouts(), now)?.title;
      } catch (_) {}
      await NativeWidgets.current.updateSnapshot(nativeWidgetMap(snap.data, gym: gym));
    } catch (_) {}
  }

  /// The native AT THE GYM fallback: on when presence and the at-gym
  /// reminder are on; quiet on days with a workout or a rest / sick / travel mark.
  Future<ArrivalTemplate> _arrival(ReminderSettings s, DateTime now) async {
    final days = <String>{};
    try {
      final from = localDay(now);
      for (final m in await source.marks()) {
        if (m.deleted || m.date.compareTo(from) < 0) continue;
        if (m.kind == markRest || m.kind == markSick || m.kind == markTravel) days.add(m.date);
      }
      for (final w in await source.workouts()) {
        if (!w.deleted && (w.isDone || w.isRunning) && w.date == from) days.add(w.date);
      }
    } catch (_) {}
    return ArrivalTemplate(
      enabled: s.presenceEnabled && s.atGymEnabled,
      suppressDays: days.toList()..sort(),
    );
  }

  /// Reminders the native fallback posted go into the sent-log (dedupe, cap).
  Future<void> _syncFired() async {
    try {
      for (final f in await NativeScheduler.current.drainFired()) {
        if (f.key.isEmpty) continue;
        await scheduler.log.add(
          LogEntry(key: f.key, type: f.type ?? '', day: localDay(f.at), at: f.at, status: LogStatus.sent),
        );
        await scheduler.recordMessage(f.msg);
      }
    } catch (_) {}
  }

  String? _fences;

  Future<void> _syncPresence(ReminderSettings s) async {
    try {
      if (!s.presenceEnabled) {
        if (_fences != '') await NativePresence.current.clear();
        _fences = '';
        presenceError = null;
        return;
      }
      final gyms = [
        for (final g in await source.gyms())
          if (!g.deleted && !g.isHome && !(g.lat == 0 && g.lon == 0))
            GymFence(id: g.id, lat: g.lat, lon: g.lon, radiusM: g.radiusM, name: g.title),
      ];
      final fp = [for (final g in gyms) '${g.id}@${g.lat},${g.lon},${g.radiusM}'].join(';');
      if (fp != _fences || presenceError != null) {
        presenceError = gyms.isEmpty ? null : await NativePresence.current.registerGyms(gyms);
        if (gyms.isEmpty) await NativePresence.current.clear();
        _fences = fp;
      }
      await drainPresence();
    } catch (_) {}
  }

  /// Moves queued geofence events into the PresenceStore (ignored unless
  /// presence is opted in). Returns how many were stored.
  Future<int> drainPresence() async {
    var n = 0;
    try {
      for (final e in await NativePresence.current.drainEvents()) {
        final ok = await scheduler.recordPresence(
          rp.PresenceEvent(
            gymId: e.gymId,
            kind: e.type == PresenceEventType.enter ? rp.PresenceKind.enter : rp.PresenceKind.exit,
            at: e.at,
          ),
        );
        if (ok) n++;
      }
    } catch (_) {}
    if (n > 0) revision.value++;
    return n;
  }

  /// Forget the stored visits (presence turned off and "forget" chosen).
  Future<void> forgetPresence() async {
    try {
      await scheduler.presenceStore.clear();
    } catch (_) {}
    revision.value++;
  }

  // ---------------------------------------------------------------- tick

  /// The Dart reminder tick (live and headless): due reminders become
  /// notifications and enter the sent-log. Not handled (native fallback)
  /// without a signed-in user.
  Future<TickResult> tick(String reason) async {
    await _ensureUser();
    if (uid().isEmpty) return const TickResult.notHandled();
    await _bank();
    final now = clock();
    final s = await scheduler.settings();
    await updateWidgets(now);
    if (!s.enabled) {
      await _crumbs(now, reason, [TickCrumb(at: now, reason: reason, decision: 'off', detail: 'reminders are off')]);
      return const TickResult(handled: true);
    }
    await _syncFired();
    if (s.presenceEnabled) await drainPresence();
    var posted = 0;
    final crumbs = <TickCrumb>[];
    for (final e in await scheduler.computeDue(now)) {
      final label = '${reminderLabel(e.type)} (${e.key})';
      if (await NativeNotifications.current.show(notificationFor(e))) {
        await scheduler.recordSent(e, now);
        posted++;
        crumbs.add(TickCrumb(at: now, reason: reason, decision: 'sent', detail: label));
      } else {
        crumbs.add(TickCrumb(at: now, reason: reason, decision: 'skip', detail: '$label: notifications are blocked'));
      }
    }
    final next = await scheduler.nextDueAt(now);
    if (crumbs.isEmpty) {
      crumbs.add(
        TickCrumb(
          at: now,
          reason: reason,
          decision: 'none',
          detail: next == null ? 'nothing due, nothing planned' : 'nothing due, next ${localDay(next) == localDay(now) ? hhmm(next) : '${localDay(next)} ${hhmm(next)}'}',
        ),
      );
    }
    await _crumbs(now, reason, crumbs);
    await cancelResolved(now);
    if (posted > 0) {
      // The native fallback must not post what Dart just sent.
      try {
        await _writeSchedule(s, now);
      } catch (_) {}
      revision.value++;
    }
    return TickResult(handled: true, posted: posted, nextDueAt: next);
  }

  /// A headless isolate starts without a session: read the signed-in user
  /// (no token, no network) so the per-user stores open the right data.
  Future<void> _ensureUser() async {
    if (uid().isNotEmpty) return;
    try {
      await Session.restoreUserOnly();
    } catch (_) {}
  }

  // ------------------------------------------------------------- actions

  /// Interactions queued natively (also the one that cold-started the app).
  Future<void> takePendingActions() async {
    try {
      for (final a in await NativeNotifications.current.takePendingActions()) {
        await handleAction(a);
      }
    } catch (_) {}
  }

  Map<String, Object?> _payload(String? raw) {
    if (raw == null || raw.isEmpty) return const {};
    try {
      final j = jsonDecode(raw);
      return j is Map ? {for (final e in j.entries) '${e.key}': e.value} : const {};
    } catch (_) {
      return const {};
    }
  }

  /// One tap / button of a notification or widget.
  Future<void> handleAction(NotificationAction a) async {
    final key = a.key;
    final now = clock();
    // 0.17.0 food widget camera button -> the scan flow (G1-C).
    if (a.action == FoodScanRouter.action) {
      try {
        await FoodScanRouter.instance.request(at: a.at);
      } catch (_) {}
      return;
    }
    try {
      if (a.isSnooze) {
        if (key != null && key.isNotEmpty) await _snoozed(key, now, a.snoozeMinutes);
        revision.value++;
        return;
      }
      if (key != null && key.isNotEmpty) await scheduler.recordAction(key, now);
      if (a.isSkip) {
        await scheduler.skipToday(now);
        intents.value = ReminderIntent(ReminderIntentKind.skip, key: key);
        await refresh('skip');
        return;
      }
      if (a.isStart) {
        final p = _payload(a.payload);
        final rid = p['routine_id'] as String? ?? await suggestedRoutine(now);
        intents.value = ReminderIntent(ReminderIntentKind.start, routineId: rid, key: key);
        return;
      }
      intents.value = ReminderIntent(switch (a.route) {
        NotificationRoute.checkinWeight => ReminderIntentKind.checkinWeight,
        NotificationRoute.checkinPhoto => ReminderIntentKind.checkinPhoto,
        NotificationRoute.dietAdd => ReminderIntentKind.dietAdd,
        _ => ReminderIntentKind.timeline,
      }, key: key);
    } catch (_) {}
  }

  /// Native code re-posts a snoozed notification itself after 30 minutes;
  /// the log records the snooze and marks that re-delivery as sent so the
  /// Dart tick does not post it a second time.
  Future<void> _snoozed(String key, DateTime now, [int? minutes]) async {
    final base = key.split('~s').first;
    await scheduler.snooze(base, now, minutes);
    final n = (await scheduler.log.since(localDay(now))).where((e) => e.status == LogStatus.snoozed && e.key == base).length;
    final until = now.add(Duration(minutes: minutes ?? (await scheduler.settings()).snoozeMin));
    await scheduler.log.add(
      LogEntry(key: '$base~s$n', type: '', day: localDay(until), at: until, status: LogStatus.sent),
    );
  }

  /// The session the user usually does today (for Start workout).
  Future<String?> suggestedRoutine(DateTime now) async {
    try {
      return suggestSession(await source.workouts(), now.weekday, now)?.routineId;
    } catch (_) {
      return null;
    }
  }

  // --------------------------------------------------------------- views

  /// The Timeline's chips and hero line as of [now].
  Future<GymGlance> glance(DateTime now) async {
    final report = await scheduler.gymTimeReport(now);
    final next = (await scheduler.rulesAt(now)).nextExpected();
    final ts = await travel.settings();
    final est = travel.cachedToday();
    final minutes = est?.minutes ?? (ts.provider == TravelProviderId.fixed ? ts.fixedMinutes : ts.learnedMinutes ?? ts.fixedMinutes);
    return GymGlance(
      entries: {for (final e in report.entries) e.workoutId: e},
      heroLine: heroLine(now, next?.at, minutes, ts.mode, traffic: est?.trafficAware ?? false),
    );
  }

  /// "Send a test notification" (Settings). False when notifications are
  /// blocked. Leaves a breadcrumb either way.
  Future<bool> sendTest() async {
    final ok = await NativeNotifications.current.show(
      const NotificationSpec(
        id: 4242,
        title: 'Gym Buddy reminders work',
        body: 'This is how a reminder looks. Tap it to open the Timeline.',
        route: NotificationRoute.timeline,
        key: 'test',
      ),
    );
    final now = clock();
    await _crumbs(now, 'test', [
      TickCrumb(at: now, reason: 'test', decision: ok ? 'sent' : 'skip', detail: ok ? 'test notification' : 'test: notifications are blocked'),
    ]);
    return ok;
  }

  /// The message [previewMotivation] shows for [style]: a streak nudge
  /// (Cheeky), a no-workout nudge (Gentle) or a morning quote (Quotes), with
  /// the user's real streak / gems where known. Null without a bank.
  Future<MotivationPreview?> previewMessage(MotivationStyle style, {int? salt}) async {
    await _bank();
    MessageBank? bank;
    try {
      bank = scheduler.bank?.call();
    } catch (_) {}
    if (bank == null) return null;
    final now = clock();
    var streak = 0;
    int? gems;
    try {
      streak = (await scheduler.rulesAt(now)).currentStreak;
    } catch (_) {}
    try {
      gems = await scheduler.gems?.call();
    } catch (_) {}
    final values = {
      'streak': '${streak < 1 ? 7 : streak}',
      'gems': '${gems == null || gems < 1 ? 25 : gems}',
      'days': '2',
      'minutes': '$nudgeSuggestedMinutes',
      'time': '18:30',
    };
    final category = switch (style) {
      MotivationStyle.cheeky => catStreakRisk,
      MotivationStyle.gentle => catNoWorkout,
      MotivationStyle.quotes => catMorningQuote,
    };
    List<String> recent = const [];
    try {
      recent = await scheduler.history.recent(uid());
    } catch (_) {}
    final m = pickMessage(
      bank,
      category,
      style: style,
      recent: recent,
      seed: salt ?? now.millisecondsSinceEpoch,
      day: dayNumber(localDay(now)),
      values: values,
    );
    if (m == null) return null;
    var gemsOn = true;
    try {
      gemsOn = (await scheduler.settings()).motivation.gemsEnabled;
    } catch (_) {}
    return MotivationPreview(
      message: m,
      title: fillPlaceholders(m.title, values),
      body: fillPlaceholders(m.body, values),
      gemLine: gemsOn && style != MotivationStyle.quotes ? '+${GemConfig.workout} $gemName for today\'s session' : null,
    );
  }

  /// "Preview" in Reminders > Motivation: a REAL notification right now in
  /// the colourful look of [style] (so the user can judge it on the phone).
  /// False when notifications are blocked or there is no bank.
  Future<bool> previewMotivation(MotivationStyle style, {int? salt}) async {
    final p = await previewMessage(style, salt: salt);
    final now = clock();
    if (p == null) {
      await _crumbs(now, 'preview', [TickCrumb(at: now, reason: 'preview', decision: 'skip', detail: 'no message bank')]);
      return false;
    }
    final ok = await NativeNotifications.current.show(p.spec(style));
    await _crumbs(now, 'preview', [
      TickCrumb(
        at: now,
        reason: 'preview',
        decision: ok ? 'sent' : 'skip',
        detail: ok ? 'preview ${style.name} (${p.message.id}, ${p.message.theme.name})' : 'preview: notifications are blocked',
      ),
    ]);
    return ok;
  }

  /// The phone's position for a traffic estimate: only with a real provider,
  /// the user's consent and location already granted (never asks).
  Future<LatLon?> _deviceOrigin() async {
    try {
      final s = await travel.settings();
      if (s.provider == TravelProviderId.fixed || !s.consent) return null;
      final p = await Geolocator.checkPermission();
      if (p != LocationPermission.always && p != LocationPermission.whileInUse) return null;
      Position? pos;
      try {
        pos = await Geolocator.getCurrentPosition(
          locationSettings: const LocationSettings(accuracy: LocationAccuracy.medium, timeLimit: Duration(seconds: 8)),
        );
      } catch (_) {
        pos = await Geolocator.getLastKnownPosition();
      }
      return pos == null ? null : (lat: pos.latitude, lon: pos.longitude);
    } catch (_) {
      return null;
    }
  }
}

/// One motivation message ready to show (Preview button, in-app card).
class MotivationPreview {
  const MotivationPreview({required this.message, required this.title, required this.body, this.gemLine});
  final MotivationMessage message;
  final String title, body;
  final String? gemLine;

  /// The real notification of this preview.
  NotificationSpec spec(MotivationStyle style) => NotificationSpec(
    id: 4243 + style.index,
    title: title,
    body: body,
    channel: NotificationChannelId.nudges,
    buttons: const [NotificationButton.go, NotificationButton.later],
    route: style == MotivationStyle.quotes ? NotificationRoute.timeline : NotificationRoute.start,
    key: 'preview:${style.name}',
    payload: jsonEncode({'type': 'preview', 'msg_id': message.id}),
    laterMinutes: laterMinutes,
    style: {
      'theme': message.theme.name,
      'emoji': message.emoji,
      'cta': message.cta,
      'msg_id': message.id,
      'category': message.category,
      if (gemLine != null) 'gem_line': gemLine,
      if (message.source != null) 'source': message.source,
    },
  );
}
