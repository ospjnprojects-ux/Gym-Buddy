// 0.11.0 (ADDENDUM V Phase 2) integration + screens, all against the native
// Fakes (test_support.dart) and in-memory stores. Time is injected; nothing
// sleeps; widget tests pump until the UI is ready.
import 'dart:convert';

import 'package:flutter/gestures.dart' show kLongPressTimeout;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gymbuddy/pickers.dart' show DayMarkSheet;
import 'package:gymbuddy/checkin_flow.dart' show CheckinPart;
import 'package:gymbuddy/day_marks.dart';
import 'package:gymbuddy/native/background_entry.dart';
import 'package:gymbuddy/native/native.dart';
import 'package:gymbuddy/progress_screen.dart';
import 'package:gymbuddy/progress_ui/gym_time_card.dart';
import 'package:gymbuddy/reminders/gym_score.dart';
import 'package:gymbuddy/reminders/reminder_models.dart';
import 'package:gymbuddy/reminders/reminder_scheduler.dart';
import 'package:gymbuddy/reminders/target_times.dart';
import 'package:gymbuddy/reminders_ui/reminder_hub.dart';
import 'package:gymbuddy/reminders_ui/reminder_routes.dart';
import 'package:gymbuddy/reminders_ui/reminders_screen.dart';
import 'package:gymbuddy/screens.dart' show SettingsScreen;
import 'package:gymbuddy/streaks.dart';
import 'package:gymbuddy/travel/travel_models.dart';
import 'package:gymbuddy/workout_model.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'reminder_fakes.dart';
import 'settings_scroll.dart';
import 'today_fakes.dart';

/// Thursday 8 October 2026, 12:00.
final now = DateTime(2026, 10, 8, 12);

FakeNativeWidgets get fWidgets => NativeWidgets.current as FakeNativeWidgets;
FakeNativeNotifications get fNotif => NativeNotifications.current as FakeNativeNotifications;
FakeNativeScheduler get fSched => NativeScheduler.current as FakeNativeScheduler;
FakeNativePresence get fPresence => NativePresence.current as FakeNativePresence;

/// Usual Thursday / Monday workouts at 18:40 and a gym with coordinates.
List<Workout> history(DateTime at) => [
  ...weekly(at, DateTime.thursday, 18, 40, weeks: 5, name: 'Push Day', routineId: 'push', color: '#7C6CFF'),
  ...weekly(at, DateTime.monday, 18, 30, weeks: 5, name: 'Leg Day', routineId: 'legs', color: '#2FA4D8'),
];

ReminderHub rig({List<Workout>? workouts, DateTime Function()? clock, List<DayMark>? marks}) => ReminderHub.memory(
  source: MemoryReminderDataSource(
    workoutList: workouts ?? history(now),
    gymList: [ironTemple()],
    markList: marks ?? const [],
  ),
  clock: clock ?? () => now,
);

Future<void> on(ReminderHub h, {int? target = 19 * 60, ReminderSettings? s}) async {
  await h.scheduler.saveSettings(s ?? const ReminderSettings(weighIn: WeighInFrequency.off, dailyLogEnabled: false, enabled: true));
  if (target != null) await h.scheduler.saveTargets(TargetTimes(global: target));
}

/// Tall enough for every section of the Reminders page.
void tall(WidgetTester t, [Size logical = const Size(432, 5600)]) {

  t.view.physicalSize = logical * 2;
  t.view.devicePixelRatio = 2;
  addTearDown(t.view.reset);
}

Future<void> openReminders(WidgetTester t, ReminderHub hub) async {
  await t.pumpWidget(MaterialApp(home: RemindersScreen(key: ObjectKey(hub), hub: hub)));
  await t.pumpAndSettle();
}

/// Taps [f] after scrolling it into view (chip rows scroll sideways).
Future<void> tapIn(WidgetTester t, Finder f) async {
  await t.ensureVisible(f);
  await t.pumpAndSettle();
  await t.tap(f);
  await t.pumpAndSettle();
}

/// A few frames (a running workout pulses forever: no pumpAndSettle).
Future<void> frames(WidgetTester t, [int n = 10]) async {
  for (var i = 0; i < n; i++) {
    await t.pump(const Duration(milliseconds: 100));
  }
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  // ------------------------------------------------------------ pure parts

  group('mapping', () {
    test('hero line: leave in / leave now / gym time; null when far or another day', () {
      final at = DateTime(2026, 10, 8, 19);
      expect(heroLine(DateTime(2026, 10, 8, 18, 20), at, 22, TravelMode.driving), 'Leave in 18 min, 22 min drive');
      expect(heroLine(DateTime(2026, 10, 8, 18, 45), at, 22, TravelMode.walking), 'Leave now, 22 min walk');
      expect(heroLine(DateTime(2026, 10, 8, 19, 10), at, 22, TravelMode.cycling), 'Gym time 19:00, 22 min ride');
      expect(heroLine(DateTime(2026, 10, 8, 17, 0), at, 20, TravelMode.driving, traffic: true), 'Leave at 18:40, 20 min drive with traffic');
      expect(heroLine(DateTime(2026, 10, 8, 15, 0), at, 20, TravelMode.driving), isNull); // > 3 h away
      expect(heroLine(DateTime(2026, 10, 8, 19, 31), at, 20, TravelMode.driving), isNull); // past
      expect(heroLine(DateTime(2026, 10, 7, 23), at, 20, TravelMode.driving), isNull); // other day
      expect(heroLine(now, null, 20, TravelMode.driving), isNull);
    });

    test('a reminder becomes a notification: buttons, channel, route, key, payload', () {
      final prep = ReminderEvent(
        key: 'prepare:2026-10-08:1140',
        type: ReminderType.prepare,
        at: DateTime(2026, 10, 8, 18, 15),
        title: 'Get ready',
        body: 'Water bottle',
        payload: const {'action': 'open_app'},
      );
      final n = notificationFor(prep);
      expect(n.buttons, [NotificationButton.start, NotificationButton.snooze, NotificationButton.skip]);
      expect(n.channel, NotificationChannelId.reminders);
      expect(n.route, NotificationRoute.timeline);
      expect(n.key, prep.key);
      expect(n.id, prep.notificationId);
      expect(jsonDecode(n.payload!)['type'], 'prepare');
      final weigh = ReminderEvent(
        key: 'weigh:2026-10-08',
        type: ReminderType.weighIn,
        at: DateTime(2026, 10, 8, 7, 30),
        title: 'Weigh-in',
        body: '',
        payload: const {'action': 'open_checkin_weight'},
      );
      final w = notificationFor(weigh);
      expect(w.buttons, [NotificationButton.snooze]);
      expect(w.channel, NotificationChannelId.measurements);
      expect(w.route, NotificationRoute.checkinWeight);
      final s = scheduledFor(weigh);
      expect(s.expiresAt, DateTime(2026, 10, 8, 19, 30)); // 0.12.3: weigh-ins stay useful 12 h
      expect(s.type, 'weigh_in');
    });

    test('the widget snapshot is converted to the flat keys Kotlin reads', () async {
      final h = rig();
      await on(h);
      final snap = (await h.scheduler.widgetSnapshot(now)).data;
      final m = nativeWidgetMap(snap, gym: 'Iron Temple');
      expect(m['streakDays'], snap['streak']['days']);
      expect(m['restBudget'], 6);
      final week = m['week'] as List;
      expect(week, hasLength(7));
      expect(week.first['label'], 'M');
      expect(week.where((d) => (d as Map)['today'] == true), hasLength(1));
      expect(m['weekGoal'], snap['goal']);
      final next = m['next'] as Map;
      expect(next['title'], 'Push Day');
      expect(next['targetTime'], '19:00');
      expect(next['uses'], 'target');
      expect(next['atMs'], DateTime(2026, 10, 8, 19).millisecondsSinceEpoch);
      expect(next['gym'], 'Iron Temple');
      expect(jsonDecode(jsonEncode(m)), isA<Map>()); // plain JSON
    });

    test('check-in target: today first, else the latest done workout of 3 days', () {
      final today = doneAt(DateTime(2026, 10, 8, 7));
      final old = doneAt(DateTime(2026, 10, 6, 18));
      final ancient = doneAt(DateTime(2026, 10, 1, 18));
      expect(checkinTarget([old, today], now)!.id, today.id);
      expect(checkinTarget([old, ancient], now)!.id, old.id);
      expect(checkinTarget([ancient], now), isNull);
    });
  });

  // -------------------------------------------------------------- the hub

  group('hub integration', () {
    test('master off: widgets updated, schedule cancelled', () async {
      final h = rig();
      // 0.12.3: on by default; a deliberate off.
      await h.scheduler.saveSettings(const ReminderSettings(enabled: false, explicit: true));
      await h.refresh('start');
      expect(fWidgets.last!['streakDays'], isA<int>());
      expect(fWidgets.last!['week'], hasLength(7));
      expect(fSched.cancelled, isTrue);
      expect(fSched.schedule, isEmpty);
      expect(fSched.headless, isFalse);
    });

    test('master on: 14-day schedule, headless ticks, next wake-up, widget next time', () async {
      final h = rig();
      await on(h);
      await h.refresh('settings');
      expect(fSched.schedule, isNotEmpty);
      expect(fSched.schedule.first.at, DateTime(2026, 10, 8, 18, 15)); // prepare, 45 min before 19:00
      expect(fSched.schedule.first.notification.buttons, contains(NotificationButton.skip));
      expect(fSched.schedule.every((e) => e.expiresAt!.isAfter(e.at)), isTrue);
      expect(fSched.headless, isTrue);
      expect(fSched.ensures, 1);
      expect(fSched.plannedNext, DateTime(2026, 10, 8, 18, 15));
      expect(fSched.arrival!.enabled, isFalse); // presence is opt-in
      expect((fWidgets.last!['next'] as Map)['targetTime'], '19:00');
      // Turning it off cancels everything again.
      await h.scheduler.saveSettings(const ReminderSettings(enabled: false, weighIn: WeighInFrequency.off, dailyLogEnabled: false));
      await h.refresh();
      expect(fSched.cancelled, isTrue);
    });

    test('data changes coalesce into one more refresh', () async {
      final h = rig();
      final before = fWidgets.snapshots.length;
      h.changed();
      h.changed();
      h.changed();
      await pumpEventQueue();
      await h.refresh(); // waits for the running pass
      expect(fWidgets.snapshots.length - before, inInclusiveRange(1, 2));
    });

    test('tick: due reminders become notifications once; the sent-log dedupes', () async {
      var t = DateTime(2026, 10, 8, 18, 16);
      final h = rig(clock: () => t);
      await on(h);
      fNotif.permission = NativePermission.granted;
      final r = await h.tick('periodic');
      expect(r.handled, isTrue);
      expect(r.posted, 1);
      expect(fNotif.shown.single.key, startsWith('prepare:'));
      expect(fNotif.shown.single.buttons, contains(NotificationButton.start));
      expect(r.nextDueAt, DateTime(2026, 10, 8, 18, 35));
      expect((await h.tick('periodic')).posted, 0);
      t = DateTime(2026, 10, 8, 18, 36);
      expect((await h.tick('periodic')).posted, 1);
      expect(fNotif.shown.last.key, startsWith('ttg:'));
      expect(fNotif.shown.last.body, contains('Iron Temple'));
    });

    test('tick: blocked notifications are not logged; master off = handled, nothing posted', () async {
      final h = rig(clock: () => DateTime(2026, 10, 8, 18, 16));
      await on(h);
      fNotif.permission = NativePermission.blocked;
      expect((await h.tick('periodic')).posted, 0);
      expect(await h.scheduler.log.since('2026-10-01'), isEmpty);
      await h.scheduler.saveSettings(const ReminderSettings(enabled: false, weighIn: WeighInFrequency.off, dailyLogEnabled: false));
      final r = await h.tick('periodic');
      expect((r.handled, r.posted), (true, 0));
    });

    test('tick without a signed-in user is left to the native fallback', () async {
      final h = ReminderHub.memory(uid: '');
      expect((await h.tick('periodic')).handled, isFalse);
    });

    test('installBackgroundHandlers wires the tick to the hub (live and headless)', () async {
      final h = rig(clock: () => DateTime(2026, 10, 8, 18, 16));
      ReminderHub.current = h;
      await on(h);
      fNotif.permission = NativePermission.granted;
      expect(BackgroundTick.handler, isNull);
      installBackgroundHandlers();
      final r = await runTick('periodic');
      expect((r.handled, r.posted), (true, 1));
    });

    test('reminders the native fallback posted enter the sent-log', () async {
      final h = rig(clock: () => DateTime(2026, 10, 8, 18, 16));
      await on(h);
      fNotif.permission = NativePermission.granted;
      final key = (await h.scheduler.computeDue(DateTime(2026, 10, 8, 18, 16))).single.key;
      fSched.fired.add(FiredReminder(key: key, at: DateTime(2026, 10, 8, 18, 15), type: 'prepare'));
      expect((await h.tick('periodic')).posted, 0); // already shown natively
      expect(fNotif.shown, isEmpty);
    });

    test('actions: start -> intent with the suggested session; tap routes; recordAction', () async {
      final h = rig();
      await h.handleAction(const NotificationAction(origin: 'notification', action: 'start', key: 'prepare:2026-10-08:1140'));
      expect(ReminderHub.intents.value!.kind, ReminderIntentKind.start);
      expect(ReminderHub.intents.value!.routineId, 'push'); // Thursdays: Push Day
      final log = await h.scheduler.log.since('2026-10-01');
      expect(log.single.status, LogStatus.acted);
      await h.handleAction(const NotificationAction(origin: 'notification', action: 'tap', route: NotificationRoute.checkinWeight));
      expect(ReminderHub.intents.value!.kind, ReminderIntentKind.checkinWeight);
      await h.handleAction(const NotificationAction(origin: 'notification', action: 'tap', route: NotificationRoute.checkinPhoto));
      expect(ReminderHub.intents.value!.kind, ReminderIntentKind.checkinPhoto);
      await h.handleAction(const NotificationAction(origin: 'widget', action: 'tap', route: NotificationRoute.start));
      expect(ReminderHub.intents.value!.kind, ReminderIntentKind.start);
      await h.handleAction(const NotificationAction(origin: 'notification', action: 'tap', route: NotificationRoute.timeline));
      expect(ReminderHub.intents.value!.kind, ReminderIntentKind.timeline);
    });

    test('skip today: the day is silenced, the schedule rewritten, the reason sheet asked for', () async {
      final h = rig();
      await on(h);
      await h.refresh();
      expect(fSched.schedule.where((e) => e.at.day == 8), isNotEmpty);
      await h.handleAction(const NotificationAction(origin: 'notification', action: 'skip', key: 'prepare:2026-10-08:1140'));
      expect(ReminderHub.intents.value!.kind, ReminderIntentKind.skip);
      final log = await h.scheduler.log.since('2026-10-08');
      expect(log.map((e) => e.status), containsAll([LogStatus.acted, LogStatus.skipped]));
      expect(fSched.schedule.where((e) => e.at.day == 8), isEmpty);
    });

    test('snooze: logged, and the native re-post is not sent twice by Dart', () async {
      var t = DateTime(2026, 10, 8, 18, 16);
      final h = rig(clock: () => t);
      await on(h, s: const ReminderSettings(weighIn: WeighInFrequency.off, dailyLogEnabled: false, enabled: true, timeToGoEnabled: false));
      fNotif.permission = NativePermission.granted;
      await h.tick('periodic');
      final key = fNotif.shown.single.key!;
      await h.handleAction(NotificationAction(origin: 'notification', action: 'snooze', key: key));
      final log = await h.scheduler.log.since('2026-10-08');
      expect(log.where((e) => e.status == LogStatus.snoozed).single.key, key);
      t = DateTime(2026, 10, 8, 18, 47);
      expect((await h.tick('periodic')).posted, 0); // Kotlin re-posts it
    });

    test('attach: cold-start actions are taken, live ones handled; detach stops listening', () async {
      final h = rig();
      ReminderHub.current = h;
      fNotif.deliver(const NotificationAction(origin: 'notification', action: 'tap', route: NotificationRoute.checkinPhoto));
      h.attach();
      await pumpEventQueue();
      expect(ReminderHub.intents.value!.kind, ReminderIntentKind.checkinPhoto);
      expect(BackgroundTick.handler, isNotNull);
      fNotif.deliver(const NotificationAction(origin: 'notification', action: 'tap', route: NotificationRoute.timeline));
      await pumpEventQueue();
      expect(ReminderHub.intents.value!.kind, ReminderIntentKind.timeline);
      h.detach();
      ReminderHub.intents.value = null;
      fNotif.deliver(const NotificationAction(origin: 'notification', action: 'tap', route: NotificationRoute.checkinPhoto));
      await pumpEventQueue();
      expect(ReminderHub.intents.value, isNull);
    });

    test('presence: fences only after the opt-in; events drained into the store', () async {
      final h = rig();
      await h.refresh();
      expect(fPresence.registered, isEmpty);
      fPresence.emit(PresenceEvent(gymId: 'g1', type: PresenceEventType.enter, at: DateTime(2026, 10, 8, 11)));
      expect(await h.drainPresence(), 0); // not opted in: dropped
      await h.scheduler.saveSettings(const ReminderSettings(weighIn: WeighInFrequency.off, dailyLogEnabled: false, presenceEnabled: true, enabled: true, atGymEnabled: true));
      await h.refresh();
      expect(fPresence.registered.single.id, 'g1');
      expect(fPresence.registered.single.name, 'Iron Temple');
      expect(fSched.arrival!.enabled, isTrue);
      fPresence.emit(PresenceEvent(gymId: 'g1', type: PresenceEventType.enter, at: DateTime(2026, 10, 8, 11, 30)));
      expect(await h.drainPresence(), 1);
      expect((await h.scheduler.presenceModel(now)).atGymNow(), isTrue);
      // Opting out clears the fences.
      await h.scheduler.saveSettings(const ReminderSettings(weighIn: WeighInFrequency.off, dailyLogEnabled: false, enabled: true));
      await h.refresh();
      expect(fPresence.registered, isEmpty);
      await h.forgetPresence();
      expect(await h.scheduler.presenceStore.events(), isEmpty);
    });

    test('glance: chips for done workouts with a target and the hero line near the time', () async {
      final h = rig(clock: () => DateTime(2026, 10, 8, 18, 20));
      await h.scheduler.saveTargets(const TargetTimes(global: 18 * 60 + 30));
      final g = await h.glance(DateTime(2026, 10, 8, 18, 20));
      // Thursdays at 18:40 against an 18:30 target; Mondays on time.
      final late = g.entries.values.firstWhere((e) => e.actual.minute == 40);
      expect(late.chip, '+10 min, 83');
      expect(g.chipFor(late.workoutId), '+10 min, 83');
      expect(g.chipFor('nope'), isNull);
      // 10 minutes to go with a 20 minute trip.
      expect(g.heroLine, 'Leave now, 20 min drive');
      expect((await h.glance(DateTime(2026, 10, 8, 16, 0))).heroLine, 'Leave at 18:10, 20 min drive');
    });
  });

  // ---------------------------------------------------- Settings -> Reminders

  group('reminders screen', () {
    // 0.17.0 (G1-A): Reminders sits in Training, after Streak and the weekly goal.
    testWidgets('Settings: Reminders is in Training after Streak and opens the page', (t) async {
      phoneView(t);
      ReminderHub.current = rig();
      await t.pumpWidget(const MaterialApp(home: SettingsScreen()));
      await t.pumpAndSettle();
      final y = await settingsY(t, 'settings-reminders');
      expect(y, greaterThan(await settingsY(t, 'settings-streak')));
      expect(y, greaterThan(await settingsY(t, 'settings-section-training')));
      expect(y, greaterThan(await settingsY(t, 'settings-privacy')));
      await scrollToSetting(t, 'settings-reminders');
      await t.tap(find.byKey(const ValueKey('settings-reminders')));
      await t.pumpAndSettle();
      expect(find.byType(RemindersScreen), findsOneWidget);
    });

    testWidgets('0.12.3: on by default (presence still off); off, then on asks with the permission sheet', (t) async {
      tall(t);
      final h = rig();
      await openReminders(t, h);
      expect(t.widget<Switch>(find.byKey(const ValueKey('rem-master-switch'))).value, isTrue);
      expect(t.widget<Switch>(find.byKey(const ValueKey('presence-switch'))).value, isFalse);
      await t.tap(find.byKey(const ValueKey('rem-master-switch')));
      await t.pumpAndSettle();
      expect(find.textContaining('Off - '), findsOneWidget);
      expect((await h.scheduler.settings()).enabled, isFalse);
      // On again: saved at once; Not now on the sheet asks nothing, keeps it on.
      await t.tap(find.byKey(const ValueKey('rem-master-switch')));
      await t.pumpAndSettle();
      expect(find.byKey(const ValueKey('perm-sheet')), findsOneWidget);
      await t.tap(find.byKey(const ValueKey('perm-notnow')));
      await t.pumpAndSettle();
      expect(fNotif.permissionRequests, 0);
      expect((await h.scheduler.settings()).enabled, isTrue);
      expect(find.byKey(const ValueKey('rem-banner')), findsOneWidget);
      // Turn on: Android's dialog (granted) -> the banner goes, scheduled.
      await t.tap(find.byKey(const ValueKey('rem-allow')));
      await t.pumpAndSettle();
      await t.tap(find.byKey(const ValueKey('perm-allow')));
      await t.pumpAndSettle();
      expect(fNotif.permissionRequests, 1);
      expect(fSched.headless, isTrue);
      expect(find.byKey(const ValueKey('rem-banner')), findsNothing);
      expect(find.byKey(const ValueKey('rem-summary')), findsOneWidget);
    });

    testWidgets('master switch: a refused or blocked permission keeps them on with the banner', (t) async {
      tall(t);
      final h = rig();
      fNotif.afterRequest = NativePermission.denied;
      await openReminders(t, h);
      await t.tap(find.byKey(const ValueKey('rem-allow')));
      await t.pumpAndSettle();
      await t.tap(find.byKey(const ValueKey('perm-allow')));
      await t.pumpAndSettle();
      expect(fNotif.permissionRequests, 1);
      expect((await h.scheduler.settings()).enabled, isTrue);
      expect(find.byKey(const ValueKey('rem-banner')), findsOneWidget);
      fNotif.permission = NativePermission.blocked;
      await t.tap(find.byKey(const ValueKey('rem-allow')));
      await t.pumpAndSettle();
      expect(find.text('Open settings'), findsOneWidget);
      await t.tap(find.byKey(const ValueKey('perm-allow')));
      await t.pumpAndSettle();
      expect(fNotif.settingsOpened, 1);
      expect(find.byKey(const ValueKey('rem-banner')), findsOneWidget);
    });

    testWidgets('your gym time: needs 3 workouts hint, then learned time, target via the clock', (t) async {
      tall(t);
      final few = rig(workouts: [doneAt(DateTime(2026, 10, 5, 18, 30))]);
      await openReminders(t, few);
      expect(find.byKey(const ValueKey('gym-needs')), findsOneWidget);
      expect(find.textContaining('Needs 3 workouts (1 so far)'), findsOneWidget);

      final h = rig();
      await openReminders(t, h);
      expect(find.byKey(const ValueKey('gym-needs')), findsNothing);
      expect(find.descendant(of: find.byKey(const ValueKey('gym-learned')), matching: find.textContaining('workouts')), findsOneWidget);
      // Thursday's own usual time (5 samples) in the table.
      expect(find.descendant(of: find.byKey(const ValueKey('gym-day-4')), matching: find.textContaining('18:40')), findsOneWidget);
      // Set the target with the clock picker (OK keeps the suggested time).
      await t.tap(find.byKey(const ValueKey('gym-target')));
      await t.pumpAndSettle();
      expect(find.byType(TimePickerDialog), findsOneWidget);
      await t.tap(find.text('OK'));
      await t.pumpAndSettle();
      final tt = await h.scheduler.targets();
      expect(tt.global, isNotNull);
      expect(find.descendant(of: find.byKey(const ValueKey('gym-day-4')), matching: find.text('target')), findsOneWidget);
      // A weekday of its own, then cleared again.
      await t.tap(find.byKey(const ValueKey('gym-day-2')));
      await t.pumpAndSettle();
      await t.tap(find.text('OK'));
      await t.pumpAndSettle();
      expect((await h.scheduler.targets()).hasOwn(2), isTrue);
      await t.tap(find.byKey(const ValueKey('gym-day-clear-2')));
      await t.pumpAndSettle();
      expect((await h.scheduler.targets()).hasOwn(2), isFalse);
      await t.tap(find.byKey(const ValueKey('gym-target-clear')));
      await t.pumpAndSettle();
      expect((await h.scheduler.targets()).isEmpty, isTrue);
    });

    testWidgets('lead times, quiet hours, measurements, goal and streak are saved', (t) async {
      tall(t);
      final h = rig();
      await on(h);
      fNotif.permission = NativePermission.granted;
      await openReminders(t, h);
      await t.tap(find.descendant(of: find.byKey(const ValueKey('rem-prepare-lead')), matching: find.byIcon(Icons.add)));
      await t.pumpAndSettle();
      expect((await h.scheduler.settings()).prepareLeadMin, 50);
      await t.tap(find.byKey(const ValueKey('rem-quiet-from')));
      await t.pumpAndSettle();
      await t.tap(find.text('OK'));
      await t.pumpAndSettle();
      expect((await h.scheduler.settings()).quietStartMin, 22 * 60);
      await t.tap(find.text('Weekly'));
      await t.pumpAndSettle();
      await tapIn(t, find.byKey(const ValueKey('weigh-day-3')));
      var s = await h.scheduler.settings();
      expect((s.weighIn, s.weighInWeekday), (WeighInFrequency.weekly, 3));
      await t.tap(find.byKey(const ValueKey('rem-photo')));
      await t.pumpAndSettle();
      await t.tap(find.byKey(const ValueKey('rem-streak')));
      await t.pumpAndSettle();
      s = await h.scheduler.settings();
      expect((s.photoEnabled, s.streakEnabled), (true, false));
    });

    testWidgets('checklist: add an item; hold-drag to the bin deletes it (Undo)', (t) async {
      tall(t);
      final h = rig();
      await openReminders(t, h);
      await t.enterText(find.byKey(const ValueKey('check-new')), 'Towel');
      await t.tap(find.byKey(const ValueKey('check-add')));
      await t.pumpAndSettle();
      expect((await h.scheduler.settings()).checklist.last, 'Towel');
      final g = await t.startGesture(t.getCenter(find.text('Towel')));
      await t.pump(kLongPressTimeout + const Duration(milliseconds: 100));
      await g.moveBy(const Offset(0, -20));
      await t.pump(const Duration(milliseconds: 300));
      await g.moveTo(t.getCenter(find.byKey(const ValueKey('dustbin'))));
      await t.pump();
      await g.up();
      await t.pumpAndSettle();
      expect((await h.scheduler.settings()).checklist, isNot(contains('Towel')));
      await t.tap(find.text('UNDO'));
      await t.pumpAndSettle();
      expect((await h.scheduler.settings()).checklist, contains('Towel'));
    });

    testWidgets('presence: disclosure, opt-in, the two location steps, status', (t) async {
      tall(t);
      final h = rig();
      await openReminders(t, h);
      expect(find.byKey(const ValueKey('presence-about')), findsOneWidget);
      await t.tap(find.byKey(const ValueKey('presence-switch')));
      await t.pumpAndSettle();
      expect(find.byKey(const ValueKey('presence-disclosure')), findsOneWidget);
      await t.tap(find.byKey(const ValueKey('presence-no')));
      await t.pumpAndSettle();
      expect((await h.scheduler.settings()).presenceEnabled, isFalse);
      await t.tap(find.byKey(const ValueKey('presence-switch')));
      await t.pumpAndSettle();
      await t.tap(find.byKey(const ValueKey('presence-agree')));
      await t.pumpAndSettle();
      expect((await h.scheduler.settings()).presenceEnabled, isTrue);
      expect(fPresence.foregroundRequests, 1);
      expect(fPresence.registered.single.id, 'g1');
      // Step 2: "Allow all the time" through the settings page.
      await t.tap(find.descendant(of: find.byKey(const ValueKey('presence-step-2')), matching: find.text('Open')));
      await t.pumpAndSettle();
      expect(fPresence.backgroundRequests, 1);
      expect(find.descendant(of: find.byKey(const ValueKey('presence-step-2')), matching: find.byIcon(Icons.check)), findsOneWidget);
      // An arrival shows as "at the gym now".
      fPresence.emit(PresenceEvent(gymId: 'g1', type: PresenceEventType.enter, at: DateTime(2026, 10, 8, 11, 40)));
      await h.drainPresence();
      await t.pumpAndSettle();
      expect(find.text('At Iron Temple since 11:40'), findsOneWidget);
      // Off again: offers to forget the visits.
      await t.tap(find.byKey(const ValueKey('presence-switch')));
      await t.pumpAndSettle();
      expect(find.byKey(const ValueKey('presence-forget')), findsOneWidget);
      await t.tap(find.byKey(const ValueKey('presence-forget')));
      await t.pumpAndSettle();
      expect(await h.scheduler.presenceStore.events(), isEmpty);
    });

    testWidgets('travel: fixed minutes test; a provider needs the OK and a key (stored obscured)', (t) async {
      tall(t);
      final h = rig();
      await openReminders(t, h);
      await t.tap(find.byKey(const ValueKey('travel-test')));
      await t.pumpAndSettle();
      expect(find.byKey(const ValueKey('travel-result')), findsOneWidget);
      expect(find.textContaining('Leaving now: 20 min, fixed'), findsOneWidget);
      expect(find.textContaining('If I leave in 10 minutes: 20 min, fixed'), findsOneWidget);
      await tapIn(t, find.byKey(const ValueKey('travel-provider-tomtom')));
      expect(find.byKey(const ValueKey('travel-disclosure')), findsOneWidget);
      expect(find.textContaining('to TomTom only'), findsOneWidget);
      expect(find.textContaining('developer.tomtom.com'), findsOneWidget);
      expect(t.widget<TextField>(find.byKey(const ValueKey('travel-key'))).obscureText, isTrue);
      await t.enterText(find.byKey(const ValueKey('travel-key')), '  secret-key ');
      await t.tap(find.byKey(const ValueKey('travel-key-save')));
      await t.pumpAndSettle();
      expect(await h.keys.read('u1', TravelProviderId.tomtom), 'secret-key');
      expect(find.byKey(const ValueKey('travel-key-saved')), findsOneWidget);
      expect(find.text('secret-key'), findsNothing);
      // Without the OK nothing is sent: the test falls back and says why.
      await t.tap(find.byKey(const ValueKey('travel-test')));
      await t.pumpAndSettle();
      expect(find.textContaining('provider not allowed yet'), findsWidgets);
      await t.tap(find.byKey(const ValueKey('travel-consent')));
      await t.pumpAndSettle();
      expect((await h.travelSettings.load('u1')).consent, isTrue);
      // Another provider needs its own OK again.
      await tapIn(t, find.byKey(const ValueKey('travel-provider-google')));
      expect((await h.travelSettings.load('u1')).consent, isFalse);
    });

    testWidgets('widgets help pins; test notification; status panel', (t) async {
      tall(t);
      final h = rig();
      fNotif.permission = NativePermission.granted;
      await openReminders(t, h);
      await t.tap(find.byKey(const ValueKey('pin-next')));
      await t.pumpAndSettle();
      expect(fWidgets.pinRequests, [WidgetKind.next]);
      await t.tap(find.byKey(const ValueKey('rem-test')));
      await t.pumpAndSettle();
      expect(fNotif.shown.single.title, 'Gym Buddy reminders work');
      expect(find.descendant(of: find.byKey(const ValueKey('status-notifications')), matching: find.text('Allowed')), findsOneWidget);
    });
  });

  // ------------------------------------------------------------- progress

  group('progress gym time', () {
    GymTimeData data({bool target = true, int n = 8}) {
      final ws = [
        for (var i = 0; i < n; i++) doneAt(DateTime(2026, 9, 10 + i * 3, 18, 30 + (i * 7) % 40 - 10)),
      ];
      final report = buildGymReport(workouts: ws, targets: TargetTimes(global: target ? 18 * 60 + 40 : null), now: now);
      return GymTimeData(report: report, hasTarget: target, targetMinutes: target ? 18 * 60 + 40 : null, learnedMinutes: 18 * 60 + 30);
    }

    testWidgets('the card: weekly + all-time scores, bars around the target, scrub tooltip', (t) async {
      await t.pumpWidget(MaterialApp(home: Scaffold(body: SingleChildScrollView(child: GymTimeCard(data: data())))));
      await t.pumpAndSettle();
      expect(find.byKey(const ValueKey('chart-gym-time')), findsOneWidget);
      expect(find.byKey(const ValueKey('gym-all')), findsOneWidget);
      final chart = t.state<GymTimeChartState>(find.byType(GymTimeChart));
      await t.tapAt(t.getTopLeft(find.byType(GymTimeChart)) + const Offset(10, 40));
      await t.pump();
      expect(chart.selected, 0);
      expect(tipLines(data().report.entries.first).last, startsWith('Score '));
    });

    testWidgets('empty: the set-a-target hint', (t) async {
      await t.pumpWidget(MaterialApp(home: Scaffold(body: GymTimeCard(data: data(target: false)))));
      await t.pumpAndSettle();
      expect(find.text('Set a target gym time to see your score'), findsOneWidget);
    });

    testWidgets('Progress tab: ranked like every section; hint row without a target', (t) async {
      t.view.physicalSize = const Size(1080, 7000);
      t.view.devicePixelRatio = 2.5;
      addTearDown(t.view.reset);
      final ws = history(now);
      await t.pumpWidget(
        MaterialApp(
          home: ProgressScreen(
            now: now,
            loader: () async => ProgressData(sessions: ws, rules: const StreakRules(), gymTime: data()),
            gameLoader: () async => null,
          ),
        ),
      );
      await t.pumpAndSettle();
      expect(find.byKey(const ValueKey('section-gymTime')), findsOneWidget);
      await t.pumpWidget(
        MaterialApp(
          home: ProgressScreen(
            key: const ValueKey('again'),
            now: now,
            loader: () async => ProgressData(sessions: ws, rules: const StreakRules(), gymTime: data(target: false, n: 0)),
            gameLoader: () async => null,
          ),
        ),
      );
      await t.pumpAndSettle();
      expect(find.byKey(const ValueKey('hint-gymTime')), findsOneWidget);
      expect(find.text('Set a target gym time to see your score'), findsOneWidget);
    });

    test('loadGymTime reads targets, the learned time and the report', () async {
      final h = rig();
      await h.scheduler.saveTargets(const TargetTimes(global: 19 * 60));
      final d = await loadGymTime(h, now);
      expect(d.hasTarget, isTrue);
      expect(d.targetMinutes, 19 * 60);
      expect(d.learnedMinutes, 18 * 60 + 40);
      expect(d.count, greaterThan(0));
    });
  });

  // ------------------------------------------------------------- timeline

  group('timeline', () {
    testWidgets('chips on done workouts and the ETA line on today\'s planned card', (t) async {
      t.view.physicalSize = const Size(412, 860) * 2;
      t.view.devicePixelRatio = 2;
      addTearDown(t.view.reset);
      final src = GlanceSource.demo();
      await t.pumpWidget(todayHarness(src));
      await t.pumpAndSettle();
      expect(find.byKey(const ValueKey('hero-eta')), findsOneWidget);
      expect(find.text('Leave in 18 min, 22 min drive'), findsOneWidget);
      expect(find.byKey(ValueKey('gym-chip-${src.doneId}')), findsOneWidget);
      expect(find.text('+12 min, 88'), findsOneWidget);
    });

    testWidgets('360x640 at text scale 1.3: no overflow with chips and the ETA line', (t) async {
      t.view.physicalSize = const Size(360, 640) * 2;
      t.view.devicePixelRatio = 2;
      addTearDown(t.view.reset);
      await t.pumpWidget(todayHarness(GlanceSource.demo(), textScale: 1.3));
      await t.pumpAndSettle();
      expect(t.takeException(), isNull);
      await t.pumpWidget(todayHarness(GlanceSource.demo(empty: true), textScale: 1.3, key: const ValueKey('e')));
      await t.pumpAndSettle();
      expect(t.takeException(), isNull);
      expect(find.byKey(const ValueKey('hero-eta')), findsOneWidget);
    });

    testWidgets('Start workout: a planned workout today starts', (t) async {
      final src = demoSource();
      ReminderHub.intents.value = const ReminderIntent(ReminderIntentKind.start, routineId: 'push');
      await t.pumpWidget(todayHarness(src));
      await frames(t);
      expect(src.calls, contains('begin Push Day'));
      expect(ReminderHub.intents.value, isNull);
    });

    testWidgets('Start workout: nothing planned -> the suggested session\'s start sheet', (t) async {
      final src = demoSource(todayEmpty: true);
      final push = src.routines.first;
      await t.pumpWidget(todayHarness(src));
      await t.pumpAndSettle();
      ReminderHub.intents.value = ReminderIntent(ReminderIntentKind.start, routineId: push.id);
      await t.pumpAndSettle();
      expect(find.text(push.name), findsWidgets);
      expect(find.textContaining('Start now'), findsOneWidget);
    });

    testWidgets('Skip today opens the day-reason sheet', (t) async {
      final src = demoSource(todayEmpty: true);
      await t.pumpWidget(todayHarness(src));
      await t.pumpAndSettle();
      ReminderHub.intents.value = const ReminderIntent(ReminderIntentKind.skip);
      await t.pumpAndSettle();
      expect(find.byType(DayMarkSheet), findsOneWidget);
      expect(ReminderHub.intents.value, isNull);
    });

    testWidgets('the weigh-in deep link opens the check-in weight part of today\'s workout', (t) async {
      final today = doneAt(DateTime(2026, 10, 8, 7));
      CheckinPart? got;
      String? gotId;
      await t.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (c) => TextButton(
              onPressed: () => openReminderCheckin(
                c,
                CheckinPart.weight,
                load: () async => [today],
                clock: () => now,
                edit: (c, w, p) async {
                  got = p;
                  gotId = w.id;
                  return true;
                },
              ),
              child: const Text('go'),
            ),
          ),
        ),
      );
      await t.tap(find.text('go'));
      await t.pumpAndSettle();
      expect((got, gotId), (CheckinPart.weight, today.id));
    });
  });
}

/// The demo timeline with a gym-time glance: a chip on a done workout and
/// the ETA line on today's card.
class GlanceSource extends MemorySource {
  GlanceSource({super.workouts, super.routines, super.marks});

  factory GlanceSource.demo({bool empty = false}) {
    final d = demoSource(todayEmpty: empty);
    return GlanceSource(workouts: d.workouts, routines: d.routines, marks: d.marks);
  }

  String get doneId => live.where((w) => w.isDone).last.id;

  @override
  Future<GymGlance?> gymGlance(DateTime now) async {
    final done = live.where((w) => w.isDone).toList();
    DeviationEntry e(Workout w, int dev, int score) => DeviationEntry(
      workoutId: w.id,
      day: w.date,
      name: w.title,
      actual: DateTime.parse(w.startAt!).toLocal(),
      source: ActualSource.workoutStart,
      targetMinutes: 7 * 60,
      deviationMin: dev,
      score: score,
      band: const GymTolerances().bandOf(dev),
    );
    return GymGlance(
      entries: {
        for (final (i, w) in done.indexed)
          w.id: i == done.length - 1 ? e(w, 12, 88) : e(w, (i * 9) % 25 - 8, 90 - i),
      },
      heroLine: 'Leave in 18 min, 22 min drive',
    );
  }
}
