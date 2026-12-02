// 0.12.3 (ADDENDUM Y): reminders ON by default + the evening "still to log
// today" nudge. Pure rules (clock-injected), the settings migration, the
// hub (breadcrumbs, cancelling a resolved weigh-in, the native schedule),
// the permission sheet flow and the Reminders page (today text, test
// button, banner, battery hint). Native code is faked (test_support.dart).
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gymbuddy/day_marks.dart';
import 'package:gymbuddy/native/native.dart';
import 'package:gymbuddy/nfc_ui.dart' show OpenSession, OpenSessionEntry;
import 'package:gymbuddy/reminders/presence.dart';
import 'package:gymbuddy/reminders/reminder_models.dart';
import 'package:gymbuddy/reminders/reminder_rules.dart';
import 'package:gymbuddy/reminders/reminder_scheduler.dart';
import 'package:gymbuddy/reminders/tick_log.dart';
import 'package:gymbuddy/reminders/time_math.dart';
import 'package:gymbuddy/reminders_ui/reminder_hub.dart';
import 'package:gymbuddy/reminders_ui/reminder_permission.dart';
import 'package:gymbuddy/reminders_ui/reminders_screen.dart';
import 'package:gymbuddy/streaks.dart';
import 'package:gymbuddy/workout_model.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'reminder_fakes.dart';

/// Thursday 8 October 2026.
DateTime at(int h, [int m = 0, int day = 8]) => DateTime(2026, 10, day, h, m);
const today = '2026-10-08';

/// The 0.12.3 defaults, with the gym reminders out of the way (no target,
/// no learned time unless a test adds workouts).
const defaults = ReminderSettings();

ReminderInput mk(
  DateTime now, {
  ReminderSettings s = defaults,
  List<Workout> workouts = const [],
  List<DayMark> marks = const [],
  List<LogEntry> log = const [],
  Set<String> weighIn = const {},
  Set<String> meals = const {},
  Set<String> planned = const {},
  int goal = 3,
  StreakRules rules = const StreakRules(),
}) => ReminderInput(
  now: now,
  settings: s,
  workouts: workouts,
  marks: marks,
  log: log,
  weeklyGoal: goal,
  streakRules: rules,
  presence: PresenceModel(const [], now: now),
  weighInDays: weighIn,
  mealDays: meals,
  plannedDays: planned,
);

/// A done workout this week (Monday 5 Oct) so the weekly goal is on pace
/// (goal 3, Thursday: pace 1).
List<Workout> onPace() => [doneAt(at(18, 0, 5))];

List<ReminderType> types(Iterable<ReminderEvent> e) => [for (final x in e) x.type];

LogEntry sentLog(String key, DateTime t, {String type = ''}) =>
    LogEntry(key: key, type: type, day: localDay(t), at: t, status: LogStatus.sent);

FakeNativeNotifications get fNotif => NativeNotifications.current as FakeNativeNotifications;
FakeNativeScheduler get fSched => NativeScheduler.current as FakeNativeScheduler;

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  // ------------------------------------------------------------ defaults

  group('defaults and migration', () {
    test('new defaults: on, daily weigh-in 07:30, daily check 20:30, goal + streak on, photo + presence off', () {
      const s = ReminderSettings();
      expect(s.enabled, isTrue);
      expect(s.weighIn, WeighInFrequency.daily);
      expect(s.weighInMinutes, 7 * 60 + 30);
      expect(s.dailyLogEnabled, isTrue);
      expect(s.dailyLogMinutes, 20 * 60 + 30);
      expect(s.goalEnabled && s.streakEnabled, isTrue);
      expect(s.photoEnabled, isFalse);
      expect(s.presenceEnabled, isFalse);
      expect(s.quietStartMin, 22 * 60);
      expect(s.quietEndMin, 7 * 60);
      expect(s.maxPerDay, 3);
      expect(s.explicit, isFalse);
    });

    test('an existing install that never saved with 0.12.3 takes the new defaults, keeping its other choices', () {
      // What 0.11 / 0.12.2 stored: off was the default.
      final legacy = ReminderSettings.fromJson({
        'enabled': false,
        'weigh_in': 'off',
        'prepare_lead_min': 60,
        'checklist': ['Shoes'],
      });
      expect(legacy.enabled, isTrue);
      expect(legacy.weighIn, WeighInFrequency.daily);
      expect(legacy.prepareLeadMin, 60);
      expect(legacy.checklist, ['Shoes']);
      expect(legacy.dailyLogEnabled, isTrue);
      expect(legacy.explicit, isFalse);
      // A weekly weigh-in someone picked is not a default: kept.
      expect(ReminderSettings.fromJson({'enabled': true, 'weigh_in': 'weekly'}).weighIn, WeighInFrequency.weekly);
    });

    test('a deliberate off saved with 0.12.3 is respected', () {
      const off = ReminderSettings(enabled: false, weighIn: WeighInFrequency.off, dailyLogEnabled: false, explicit: true);
      final back = ReminderSettings.fromJson(jsonDecode(jsonEncode(off.toJson())));
      expect(back, off);
      expect(back.enabled, isFalse);
      expect(back.weighIn, WeighInFrequency.off);
      expect(back.dailyLogEnabled, isFalse);
      expect(ReminderRules(mk(at(20, 31), s: back)).due(), isEmpty);
    });

    test('the prefs store: nothing stored = on; legacy JSON migrates; explicit off stays off', () async {
      final store = PrefsReminderSettingsStore();
      expect((await store.load('u')).enabled, isTrue);
      SharedPreferences.setMockInitialValues({
        PrefsReminderSettingsStore.key('u'): jsonEncode({'enabled': false, 'weigh_in': 'off'}),
      });
      expect((await store.load('u')).enabled, isTrue);
      await store.save('u', const ReminderSettings(enabled: false, explicit: true));
      expect((await store.load('u')).enabled, isFalse);
    });
  });

  // ----------------------------------------------------------- daily log

  group('DAILY LOG', () {
    test('nothing missing -> no notification', () {
      final r = ReminderRules(
        mk(at(20, 31), workouts: onPace(), weighIn: {today}, meals: {today, '2026-10-01'}),
      );
      expect(r.missingToday(), isEmpty);
      expect(r.due(), isEmpty);
    });

    test('weight missing (daily weigh-in): one 20:30 note that opens the weight check-in', () {
      final e = ReminderRules(mk(at(20, 31), workouts: onPace())).due().single;
      expect(e.type, ReminderType.dailyLog);
      expect(e.key, 'dailylog:$today');
      expect(e.at, at(20, 30));
      expect(e.title, 'Still to log today');
      expect(e.body, 'Not logged yet: your weight.');
      expect(e.payload['action'], 'open_checkin_weight');
      expect(e.payload['missing'], ['weight']);
      expect(ReminderRules(mk(at(20, 29), workouts: onPace())).due(), isEmpty);
    });

    test('weight is only asked with a DAILY weigh-in', () {
      final s = defaults.copyWith(weighIn: WeighInFrequency.weekly);
      expect(ReminderRules(mk(at(20, 31), s: s, workouts: onPace())).missingToday(), isEmpty);
    });

    test('a meal is missing only when the food diary is in use (last 30 days)', () {
      final used = ReminderRules(mk(at(20, 31), workouts: onPace(), weighIn: {today}, meals: {'2026-10-07'}));
      expect(used.missingToday(), [MissingItem.meal]);
      final e = used.due().single;
      expect(e.body, 'Not logged yet: a meal.');
      expect(e.payload['action'], 'open_diet_add');
      // Never used / not for over 30 days: no meal nagging.
      expect(ReminderRules(mk(at(20, 31), workouts: onPace(), weighIn: {today})).missingToday(), isEmpty);
      expect(
        ReminderRules(mk(at(20, 31), workouts: onPace(), weighIn: {today}, meals: {'2026-09-01'})).missingToday(),
        isEmpty,
      );
    });

    test('a workout is missing when one was planned today', () {
      final r = ReminderRules(mk(at(20, 31), workouts: onPace(), weighIn: {today}, planned: {today}));
      expect(r.missingToday(), [MissingItem.workout]);
      expect(r.due().single.payload['action'], 'open_today');
      // A planned workout in the workout list counts too.
      final planned = doneAt(at(18), status: statusPlanned);
      expect(ReminderRules(mk(at(20, 31), workouts: [...onPace(), planned], weighIn: {today})).missingToday(), [
        MissingItem.workout,
      ]);
    });

    test('a workout is missing when the weekly goal is behind its pace', () {
      // Goal 3 on a Thursday: 1 should be done (floor 3 * 4 / 7). None done.
      final r = ReminderRules(mk(at(20, 31), weighIn: {today}));
      expect(r.weekPace, (done: 0, pace: 1));
      expect(r.missingToday(), [MissingItem.workout]);
      // Monday with goal 3: pace 0, nothing asked.
      expect(ReminderRules(mk(at(20, 31, 5), weighIn: {'2026-10-05'})).missingToday(), isEmpty);
    });

    test('no workout asked when one is done / running today or the day is marked off', () {
      final base = mk(at(20, 31), weighIn: {today}, planned: {today});
      expect(ReminderRules(base).missingToday(), [MissingItem.workout]);
      expect(ReminderRules(mk(at(20, 31), weighIn: {today}, planned: {today}, workouts: [doneAt(at(18))])).missingToday(), isEmpty);
      expect(
        ReminderRules(mk(at(20, 31), weighIn: {today}, workouts: [doneAt(at(20), status: statusRunning)])).missingToday(),
        isEmpty,
      );
      for (final k in [markRest, markSick, markTravel]) {
        expect(ReminderRules(mk(at(20, 31), weighIn: {today}, planned: {today}, marks: [mark(today, k)])).missingToday(), isEmpty);
      }
    });

    test('every combination lists only what is missing, in a fixed order', () {
      final all = ReminderRules(mk(at(20, 31), meals: {'2026-10-07'}, planned: {today}));
      expect(all.missingToday(), [MissingItem.weight, MissingItem.meal, MissingItem.workout]);
      expect(all.due().single.body, 'Not logged yet: your weight, a meal and a workout.');
      final two = ReminderRules(mk(at(20, 31), meals: {'2026-10-07'}, workouts: onPace()));
      expect(two.due().single.body, 'Not logged yet: your weight and a meal.');
      final mealWorkout = ReminderRules(mk(at(20, 31), meals: {'2026-10-07'}, planned: {today}, weighIn: {today}));
      expect(mealWorkout.due().single.body, 'Not logged yet: a meal and a workout.');
      expect(mealWorkout.due().single.payload['action'], 'open_diet_add');
    });

    test('switch and time are settings', () {
      final off = defaults.copyWith(dailyLogEnabled: false);
      expect(ReminderRules(mk(at(20, 31), s: off, workouts: onPace())).due(), isEmpty);
      final later = defaults.copyWith(dailyLogMinutes: 21 * 60);
      expect(ReminderRules(mk(at(20, 31), s: later, workouts: onPace())).due(), isEmpty);
      expect(ReminderRules(mk(at(21, 1), s: later, workouts: onPace())).due().single.at, at(21));
    });

    test('quiet hours: an evening time inside them is dropped; nothing is delivered inside them', () {
      final late = defaults.copyWith(dailyLogMinutes: 22 * 60 + 30);
      expect(ReminderRules(mk(at(22, 31), s: late, workouts: onPace())).due(), isEmpty);
      expect(ReminderRules(mk(at(22, 31), s: late, workouts: onPace())).plan(at(22, 31)), isEmpty);
      // A 21:00 note seen by a tick at 22:05 (phone asleep) is not delivered at night.
      final nine = defaults.copyWith(dailyLogMinutes: 21 * 60);
      expect(ReminderRules(mk(at(21, 30), s: nine, workouts: onPace())).due(), hasLength(1));
      expect(ReminderRules(mk(at(22, 5), s: nine, workouts: onPace())).due(), isEmpty);
    });

    test('counts against the cap of 3 a day', () {
      final log = [
        for (final k in ['a', 'b', 'c']) sentLog('$k:$today', at(9)),
      ];
      expect(ReminderRules(mk(at(20, 31), workouts: onPace(), log: log)).due(), isEmpty);
      final two = log.sublist(0, 2);
      expect(types(ReminderRules(mk(at(20, 31), workouts: onPace(), log: two)).due()), [ReminderType.dailyLog]);
    });

    test('priority: below the weigh-in, above the photo', () {
      expect(ReminderType.dailyLog.priority, lessThan(ReminderType.weighIn.priority));
      expect(ReminderType.dailyLog.priority, greaterThan(ReminderType.photo.priority));
      expect(ReminderType.dailyLog.priority, lessThan(ReminderType.prepare.priority));
      expect(ReminderType.dailyLog.priority, lessThan(ReminderType.atGym.priority));
      expect(ReminderType.dailyLog.priority, lessThan(ReminderType.timeToGo.priority));
      // One slot left: a late weigh-in (still deliverable) wins over the daily check.
      final one = defaults.copyWith(maxPerDay: 1, weighInMinutes: 20 * 60 + 15);
      expect(types(ReminderRules(mk(at(20, 31), s: one, workouts: onPace())).due()), [ReminderType.weighIn]);
      // ... and the daily check wins over a Thursday progress photo at the same time.
      final photo = defaults.copyWith(
        maxPerDay: 1,
        photoEnabled: true,
        photoWeekday: DateTime.thursday,
        photoMinutes: 20 * 60 + 30,
      );
      expect(
        types(ReminderRules(mk(at(20, 31), s: photo, workouts: onPace(), weighIn: {today}, meals: {'2026-10-07'})).due()),
        [ReminderType.dailyLog],
      );
    });

    test('snooze returns it once; skip today and a sent one stay quiet', () {
      final key = dailyLogKey(today);
      final snoozed = [
        LogEntry(key: key, day: today, at: at(20, 31), status: LogStatus.snoozed, until: at(21, 1)),
      ];
      expect(ReminderRules(mk(at(20, 45), workouts: onPace(), log: snoozed)).due(), isEmpty);
      final back = ReminderRules(mk(at(21, 2), workouts: onPace(), log: snoozed)).due().single;
      expect(back.key, '$key~s1');
      final skipped = [LogEntry(key: skipKey(today), day: today, at: at(9), status: LogStatus.skipped)];
      expect(ReminderRules(mk(at(20, 31), workouts: onPace(), log: skipped)).due(), isEmpty);
      expect(ReminderRules(mk(at(20, 40), workouts: onPace(), log: [sentLog(key, at(20, 31))])).due(), isEmpty);
    });

    test('only planned for today; tomorrow has none yet', () {
      final r = ReminderRules(mk(at(12), workouts: onPace()));
      expect(types(r.plan(at(12, 0, 9))), isNot(contains(ReminderType.dailyLog)));
      expect(types(r.plan(at(12))), contains(ReminderType.dailyLog));
    });
  });

  // ------------------------------------------------------------ weigh-in

  group('weigh-in today', () {
    test('fires today when the app / phone wakes up after the time and no weight is logged', () {
      expect(types(ReminderRules(mk(at(12), workouts: onPace())).due()), [ReminderType.weighIn]);
      expect(types(ReminderRules(mk(at(19), workouts: onPace())).due()), [ReminderType.weighIn]);
      expect(ReminderRules(mk(at(12), workouts: onPace(), weighIn: {today})).due(), isEmpty);
    });

    test('resolved once the weight is logged (the shown notification is cancelled)', () {
      expect(ReminderRules(mk(at(12), workouts: onPace())).resolvedToday(), isNot(contains(weighInKey(today))));
      expect(ReminderRules(mk(at(12), workouts: onPace(), weighIn: {today})).resolvedToday(), contains(weighInKey(today)));
      expect(
        ReminderRules(mk(at(21), workouts: onPace(), weighIn: {today})).resolvedToday(),
        containsAll([weighInKey(today), dailyLogKey(today)]),
      );
    });
  });

  // --------------------------------------------------------- today text

  group('what fires today', () {
    test('plain lines with time and reason', () {
      final lines = ReminderRules(mk(at(6), workouts: onPace())).todayOverview();
      expect([for (final l in lines) l.text], [
        'Weigh-in 07:30 - no weight yet today',
        'Daily check 20:30 - missing your weight',
      ]);
      expect(lines.every((l) => l.state == TodayState.planned), isTrue);
    });

    test('sent, done and held lines', () {
      final log = [sentLog(weighInKey(today), at(7, 31), type: 'weigh_in')];
      final sent = ReminderRules(mk(at(12), workouts: onPace(), log: log)).todayOverview();
      expect(sent.first.text, 'Weigh-in 07:31 - sent');
      expect(sent.first.state, TodayState.sent);
      final done = ReminderRules(mk(at(12), workouts: onPace(), weighIn: {today})).todayOverview();
      expect([for (final l in done) l.text], [
        'Weigh-in 07:30 - weight logged today, nothing to send',
        'Daily check 20:30 - nothing missing so far, nothing to send',
      ]);
      final late = defaults.copyWith(dailyLogMinutes: 22 * 60 + 30);
      final held = ReminderRules(mk(at(12), s: late, workouts: onPace(), weighIn: {today}, meals: {'2026-10-07'})).todayOverview();
      expect([for (final l in held) l.text], [
        'Weigh-in 07:30 - weight logged today, nothing to send',
        'Daily check 22:30 - in quiet hours',
      ]);
      expect(held.last.state, TodayState.held);
    });

    test('off and skipped days', () {
      expect(ReminderRules(mk(at(12), s: defaults.copyWith(enabled: false))).todayOverview(), isEmpty);
      final skipped = [LogEntry(key: skipKey(today), day: today, at: at(9), status: LogStatus.skipped)];
      expect(ReminderRules(mk(at(12), log: skipped)).todayOverview().first.text, 'Today - skipped today');
    });
  });

  // --------------------------------------------------------------- hub

  group('hub', () {
    ReminderHub rig({Set<String> meals = const {}, List<Workout>? workouts, DateTime? now}) => ReminderHub.memory(
      source: MemoryReminderDataSource(workoutList: workouts ?? onPace(), gymList: [ironTemple()], meals: meals),
      clock: () => now ?? at(20, 31),
    );

    test('a fresh user: reminders are on, scheduled natively with headless ticks', () async {
      final h = rig(now: at(6));
      await h.refresh('start');
      expect(fSched.headless, isTrue);
      expect(fSched.ensures, greaterThan(0));
      expect([for (final s in fSched.schedule) s.type], containsAll(['weigh_in', 'daily_log']));
      expect(await h.tickLog.getMark(markScheduledSince), at(6).millisecondsSinceEpoch);
    });

    test('tick: sends the daily check, leaves a breadcrumb, rewrites the native schedule', () async {
      fNotif.permission = NativePermission.granted;
      final h = rig(now: at(20, 31), workouts: const []); // behind the weekly goal
      await h.scheduler.saveSettings(defaults.copyWith(weighIn: WeighInFrequency.off));
      await h.refresh();
      final r = await h.tick('periodic');
      expect(r.posted, 1);
      final n = fNotif.shown.single;
      expect(n.key, dailyLogKey(today));
      expect(n.buttons, [NotificationButton.snooze]);
      expect(n.route, NotificationRoute.timeline); // a workout is missing first (goal pace)
      final crumbs = await recentCrumbs(h.tickLog, at(20, 31));
      expect(crumbs.first.decision, 'sent');
      expect(crumbs.first.reason, 'periodic');
      expect(crumbs.first.detail, contains('Daily check'));
      // The native fallback no longer holds what Dart sent.
      expect([for (final s in fSched.schedule) s.notification.key], isNot(contains(dailyLogKey(today))));
    });

    test('tick: blocked notifications and nothing-due leave a breadcrumb with the reason', () async {
      final h = rig(now: at(20, 31));
      await h.tick('due');
      var c = await recentCrumbs(h.tickLog, at(20, 31));
      expect(c.first.decision, 'skip');
      expect(c.first.detail, contains('notifications are blocked'));
      fNotif.permission = NativePermission.granted;
      final quiet = rig(now: at(23));
      await quiet.tick('periodic');
      c = await recentCrumbs(quiet.tickLog, at(23));
      expect(c.single.decision, 'none');
      expect(c.single.detail, startsWith('nothing due'));
      await quiet.scheduler.saveSettings(defaults.copyWith(enabled: false, explicit: true));
      await quiet.tick('periodic');
      c = await recentCrumbs(quiet.tickLog, at(23));
      expect(c.first.decision, 'off');
    });

    test('breadcrumbs are kept 7 days', () async {
      final store = MemoryTickLogStore();
      await addCrumbs(store, [TickCrumb(at: at(8, 59, 1), reason: 'periodic', decision: 'none')], at(8, 59, 1));
      await addCrumbs(store, [TickCrumb(at: at(9), reason: 'periodic', decision: 'none')], at(9));
      expect((await recentCrumbs(store, at(9))).length, 1);
      // The PrefsTickLogStore round-trips them.
      final prefs = PrefsTickLogStore(() => 'u');
      await addCrumbs(prefs, [TickCrumb(at: at(9), reason: 'due', decision: 'sent', detail: 'Weigh-in')], at(9));
      expect((await recentCrumbs(prefs, at(9))).single.detail, 'Weigh-in');
    });

    test('logging the weight cancels the shown weigh-in (and its snoozes) once', () async {
      fNotif.permission = NativePermission.granted;
      final ws = onPace();
      final h = rig(workouts: ws, now: at(9));
      await h.tick('periodic');
      expect(fNotif.shown.single.key, weighInKey(today));
      final id = fNotif.shown.single.id;
      ws.add(doneAt(at(8, 30), checkin: Checkin(bodyWeightKg: 80, at: at(8, 40).toUtc().toIso8601String())));
      await h.refresh('data');
      expect(fNotif.cancelled, contains(id));
      final snoozeId = ReminderEvent(key: '${weighInKey(today)}~s1', type: ReminderType.weighIn, at: at(9), title: '', body: '').notificationId;
      expect(fNotif.cancelled, contains(snoozeId));
      final n = fNotif.cancelled.length;
      await h.refresh('data');
      expect(fNotif.cancelled.length, n); // once per key
      expect([for (final c in await recentCrumbs(h.tickLog, at(9))) c.detail], contains('cleared weighin:$today: done'));
    });

    test('notification deep links: diet add route -> intent', () async {
      final h = rig();
      final e = ReminderRules(mk(at(20, 31), workouts: onPace(), weighIn: {today}, meals: {'2026-10-07'})).due().single;
      final spec = notificationFor(e);
      expect(spec.route, NotificationRoute.dietAdd);
      expect(spec.toMap()['route'], 'diet_add');
      await h.handleAction(NotificationAction(origin: 'notification', action: 'tap', route: NotificationRoute.dietAdd, key: e.key));
      expect(ReminderHub.intents.value?.kind, ReminderIntentKind.dietAdd);
    });

    test('the hub reads meals and planned days from its source', () async {
      final h = ReminderHub.memory(
        source: MemoryReminderDataSource(workoutList: onPace(), meals: {'2026-10-07'}, planned: {today}),
        clock: () => at(20, 31),
      );
      final r = await h.scheduler.rulesAt(at(20, 31));
      expect(r.missingToday(), [MissingItem.weight, MissingItem.meal, MissingItem.workout]);
      expect((await h.todayOverview(at(20, 31))).map((l) => l.text), contains(startsWith('Daily check 20:30 - missing')));
    });

    test('the native fallback never posts into quiet hours (expiry clamped to their start)', () {
      final e = ReminderEvent(key: 'dailylog:$today', type: ReminderType.dailyLog, at: at(21, 30), title: 't', body: 'b');
      expect(scheduledFor(e).expiresAt, at(23, 30)); // 2 h without settings
      expect(scheduledFor(e, defaults).expiresAt, at(22)); // quiet hours start at 22:00
      final w = ReminderEvent(key: 'weighin:$today', type: ReminderType.weighIn, at: at(7, 30), title: 't', body: 'b');
      expect(scheduledFor(w, defaults).expiresAt, at(19, 30)); // 12 h, before 22:00
      const noQuiet = ReminderSettings(quietStartMin: 0, quietEndMin: 0);
      expect(scheduledFor(e, noQuiet).expiresAt, at(23, 30));
    });

    test('battery hint after 24 h without a background tick', () {

      final now = at(12);
      expect(needsBatteryHint(enabled: true, now: now, lastTick: now.subtract(const Duration(hours: 2))), isFalse);
      expect(needsBatteryHint(enabled: true, now: now, lastTick: now.subtract(const Duration(hours: 25))), isTrue);
      expect(needsBatteryHint(enabled: false, now: now, lastTick: now.subtract(const Duration(days: 3))), isFalse);
      expect(needsBatteryHint(enabled: true, now: now), isFalse);
      expect(needsBatteryHint(enabled: true, now: now, scheduledSince: now.subtract(const Duration(hours: 30))), isTrue);
      expect(needsBatteryHint(enabled: true, now: now, scheduledSince: now.subtract(const Duration(hours: 3))), isFalse);
    });

    test('automatic prompt rule: on + missing permission + not this week + not in a workout', () {
      final now = at(12);
      expect(shouldAutoPrompt(enabled: true, permission: NativePermission.denied, now: now), isTrue);
      expect(shouldAutoPrompt(enabled: true, permission: NativePermission.blocked, now: now), isTrue);
      expect(shouldAutoPrompt(enabled: true, permission: NativePermission.granted, now: now), isFalse);
      expect(shouldAutoPrompt(enabled: false, permission: NativePermission.denied, now: now), isFalse);
      expect(shouldAutoPrompt(enabled: true, permission: NativePermission.denied, now: now, inWorkout: true), isFalse);
      final sixDays = now.subtract(const Duration(days: 6));
      expect(shouldAutoPrompt(enabled: true, permission: NativePermission.denied, now: now, lastPrompt: sixDays), isFalse);
      final week = now.subtract(const Duration(days: 7));
      expect(shouldAutoPrompt(enabled: true, permission: NativePermission.denied, now: now, lastPrompt: week), isTrue);
    });
  });

  // ------------------------------------------------------------ widgets

  group('permission sheet', () {
    late ReminderHub hub;
    var now = at(12);
    setUp(() {
      AutoPrompt.enabled = true;
      now = at(12);
      hub = ReminderHub.memory(
        source: MemoryReminderDataSource(workoutList: onPace(), gymList: [ironTemple()]),
        clock: () => now,
      );
    });

    Future<void> host(WidgetTester t) async {
      await t.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (c) => Scaffold(
              body: Center(
                child: TextButton(
                  key: const ValueKey('go'),
                  onPressed: () => maybeAutoPrompt(c, hub),
                  child: const Text('go'),
                ),
              ),
            ),
          ),
        ),
      );
    }

    testWidgets('first launch: the sheet, then Allow asks Android', (t) async {
      await host(t);
      await t.tap(find.byKey(const ValueKey('go')));
      await t.pumpAndSettle();
      expect(find.text('Allow reminders?'), findsOneWidget);
      expect(find.text('Weigh-in, gym time, streak'), findsOneWidget);
      await t.tap(find.byKey(const ValueKey('perm-allow')));
      await t.pumpAndSettle();
      expect(fNotif.permissionRequests, 1);
      expect(fNotif.permission, NativePermission.granted);
      expect(find.byKey(const ValueKey('perm-sheet')), findsNothing);
      // Granted: never again.
      await t.tap(find.byKey(const ValueKey('go')));
      await t.pumpAndSettle();
      expect(find.byKey(const ValueKey('perm-sheet')), findsNothing);
    });

    testWidgets('Not now: no Android prompt, not again within a week, again after it', (t) async {
      await host(t);
      await t.tap(find.byKey(const ValueKey('go')));
      await t.pumpAndSettle();
      await t.tap(find.byKey(const ValueKey('perm-notnow')));
      await t.pumpAndSettle();
      expect(fNotif.permissionRequests, 0);
      now = at(12, 0, 14); // six days later
      await t.tap(find.byKey(const ValueKey('go')));
      await t.pumpAndSettle();
      expect(find.byKey(const ValueKey('perm-sheet')), findsNothing);
      now = at(12, 0, 15); // a week later
      await t.tap(find.byKey(const ValueKey('go')));
      await t.pumpAndSettle();
      expect(find.byKey(const ValueKey('perm-sheet')), findsOneWidget);
    });

    testWidgets('permanently denied: Open settings', (t) async {
      fNotif.permission = NativePermission.blocked;
      await host(t);
      await t.tap(find.byKey(const ValueKey('go')));
      await t.pumpAndSettle();
      expect(find.text('Notifications are off'), findsOneWidget);
      expect(find.text('Open settings'), findsOneWidget);
      await t.tap(find.byKey(const ValueKey('perm-allow')));
      await t.pumpAndSettle();
      expect(fNotif.settingsOpened, 1);
      expect(fNotif.permissionRequests, 0);
    });

    testWidgets('never inside a workout, never when reminders are off', (t) async {
      final OpenSessionEntry entry = (workout: doneAt(at(11), status: statusRunning), add: (_) async {}, remove: (_) async {});
      OpenSession.opened(entry);
      await host(t);
      await t.tap(find.byKey(const ValueKey('go')));
      await t.pumpAndSettle();
      expect(find.byKey(const ValueKey('perm-sheet')), findsNothing);
      OpenSession.closed(entry);
      (hub.source as MemoryReminderDataSource).workoutList = [doneAt(at(11, 30), status: statusRunning)];
      await t.tap(find.byKey(const ValueKey('go')));
      await t.pumpAndSettle();
      expect(find.byKey(const ValueKey('perm-sheet')), findsNothing);
      (hub.source as MemoryReminderDataSource).workoutList = onPace();
      await hub.scheduler.saveSettings(defaults.copyWith(enabled: false, explicit: true));
      await t.tap(find.byKey(const ValueKey('go')));
      await t.pumpAndSettle();
      expect(find.byKey(const ValueKey('perm-sheet')), findsNothing);
    });

    testWidgets('switched off for tests by default', (t) async {
      AutoPrompt.enabled = false;
      await host(t);
      await t.tap(find.byKey(const ValueKey('go')));
      await t.pumpAndSettle();
      expect(find.byKey(const ValueKey('perm-sheet')), findsNothing);
    });
  });

  group('Reminders page', () {
    late ReminderHub hub;
    setUp(() {
      hub = ReminderHub.memory(
        source: MemoryReminderDataSource(workoutList: onPace(), gymList: [ironTemple()]),
        clock: () => at(12),
      );
    });

    Future<void> open(WidgetTester t) async {
      t.view.physicalSize = const Size(432, 5200) * 2;
      t.view.devicePixelRatio = 2;
      addTearDown(t.view.reset);
      await t.pumpWidget(MaterialApp(home: RemindersScreen(hub: hub)));
      await t.pumpAndSettle();
    }

    String lines(WidgetTester t) => [
      for (final w in t.widgetList<Text>(
        find.descendant(of: find.byKey(const ValueKey('rem-today')), matching: find.byType(Text)),
      ))
        w.data ?? w.textSpan?.toPlainText() ?? '',
    ].join('\n');

    testWidgets('on by default: the today card says what fires and why; the banner offers Turn on', (t) async {
      await open(t);
      final sw = t.widget<Switch>(find.byKey(const ValueKey('rem-master-switch')));
      expect(sw.value, isTrue);
      expect(lines(t), contains('Weigh-in 07:30 - no weight yet today (due now)'));
      expect(lines(t), contains('Daily check 20:30 - missing your weight'));
      expect(find.byKey(const ValueKey('rem-banner')), findsOneWidget);
      expect(find.text('Turn on'), findsOneWidget);
      await t.tap(find.byKey(const ValueKey('rem-allow')));
      await t.pumpAndSettle();
      expect(find.byKey(const ValueKey('perm-sheet')), findsOneWidget);
      await t.tap(find.byKey(const ValueKey('perm-allow')));
      await t.pumpAndSettle();
      expect(fNotif.permission, NativePermission.granted);
      expect(find.byKey(const ValueKey('rem-banner')), findsNothing);
    });

    testWidgets('Not now keeps the banner; switching off is saved as a deliberate off', (t) async {
      await open(t);
      await t.tap(find.byKey(const ValueKey('rem-allow')));
      await t.pumpAndSettle();
      await t.tap(find.byKey(const ValueKey('perm-notnow')));
      await t.pumpAndSettle();
      expect(find.byKey(const ValueKey('rem-banner')), findsOneWidget);
      await t.tap(find.byKey(const ValueKey('rem-master-switch')));
      await t.pumpAndSettle();
      final s = await hub.scheduler.settings();
      expect(s.enabled, isFalse);
      expect(s.explicit, isTrue);
      expect(find.byKey(const ValueKey('today-off')), findsOneWidget);
    });

    testWidgets('daily check switch and time are saved', (t) async {
      await open(t);
      final sw = find.byKey(const ValueKey('rem-daily'));
      await t.ensureVisible(sw);
      await t.pumpAndSettle();
      await t.tap(sw);
      await t.pumpAndSettle();
      expect((await hub.scheduler.settings()).dailyLogEnabled, isFalse);
      expect(find.byKey(const ValueKey('rem-daily-time')), findsNothing);
    });

    testWidgets('Send a test notification: sends, leaves a breadcrumb in the log', (t) async {
      fNotif.permission = NativePermission.granted;
      await open(t);
      final b = find.byKey(const ValueKey('rem-test'));
      await t.ensureVisible(b);
      await t.pumpAndSettle();
      await t.tap(b);
      await t.pumpAndSettle();
      expect(fNotif.shown.single.title, 'Gym Buddy reminders work');
      expect(find.text('Test notification sent'), findsOneWidget);
      expect(
        find.descendant(of: find.byKey(const ValueKey('rem-crumbs')), matching: find.textContaining('test notification')),
        findsOneWidget,
      );
    });

    testWidgets('test button without permission: the sheet, then Android, then it sends', (t) async {
      await open(t);
      final b = find.byKey(const ValueKey('rem-test'));
      await t.ensureVisible(b);
      await t.pumpAndSettle();
      await t.tap(b);
      await t.pumpAndSettle();
      expect(find.byKey(const ValueKey('perm-sheet')), findsOneWidget);
      await t.tap(find.byKey(const ValueKey('perm-allow')));
      await t.pumpAndSettle();
      expect(fNotif.shown, hasLength(1));
    });

    testWidgets('battery hint when no background tick for 24 h', (t) async {
      fSched.lastTick = at(12).subtract(const Duration(hours: 30));
      await open(t);
      expect(find.byKey(const ValueKey('rem-battery')), findsOneWidget);
      await t.ensureVisible(find.byKey(const ValueKey('rem-battery-open')));
      await t.pumpAndSettle();
      await t.tap(find.byKey(const ValueKey('rem-battery-open')));
      expect((NativePresence.current as FakeNativePresence).settingsOpened, 1);
    });

    testWidgets('no battery hint while ticks run', (t) async {
      fSched.lastTick = at(11, 50);
      await open(t);
      expect(find.byKey(const ValueKey('rem-battery')), findsNothing);
    });
  });
}
