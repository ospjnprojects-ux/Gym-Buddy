// 0.11.0 (ADDENDUM V) ReminderScheduler facade and WidgetSnapshot builder,
// all against in-memory stores and a fake HTTP client. Time is passed in.
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:gymbuddy/day_marks.dart';
import 'package:gymbuddy/reminders/presence.dart';
import 'package:gymbuddy/reminders/reminder_models.dart';
import 'package:gymbuddy/reminders/reminder_rules.dart';
import 'package:gymbuddy/reminders/reminder_scheduler.dart';
import 'package:gymbuddy/reminders/target_times.dart';
import 'package:gymbuddy/reminders/widget_snapshot.dart';
import 'package:gymbuddy/travel/travel_models.dart';
import 'package:gymbuddy/travel/travel_service.dart';
import 'package:gymbuddy/workout_model.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'reminder_fakes.dart';

DateTime d(int day, int h, [int m = 0]) => DateTime(2026, 10, day, h, m);

class Rig {
  Rig({ReminderSettings? settings, List<Workout>? workouts}) {
    source = MemoryReminderDataSource(
      workoutList: workouts ?? weekly(thursdayNoon, DateTime.thursday, 19, 0),
      gymList: [ironTemple()],
      goal: 1,
    );
    settingsStore.byUser['u'] = settings ?? const ReminderSettings(weighIn: WeighInFrequency.off, dailyLogEnabled: false, enabled: true);
  }

  late final MemoryReminderDataSource source;
  final settingsStore = MemoryReminderSettingsStore();
  final targets = MemoryTargetTimesStore();
  final log = MemoryReminderLogStore();
  final presence = MemoryPresenceStore();
  TravelService? travel;
  DateTime clock = thursdayNoon;

  ReminderScheduler get s => ReminderScheduler(
    source: source,
    settingsStore: settingsStore,
    targetsStore: targets,
    log: log,
    presence: presence,
    travel: travel,
    origin: () async => (lat: 28.60, lon: 77.20),
    uid: () => 'u',
    clock: () => clock,
  );
}

void main() {
  group('ReminderScheduler', () {
    test('computeDue -> recordSent -> not due again', () async {
      final rig = Rig();
      final s = rig.s;
      expect(await s.computeDue(d(8, 18, 14)), isEmpty);
      final due = await s.computeDue(d(8, 18, 15));
      expect(due.map((e) => e.type), [ReminderType.prepare]);
      await s.recordSent(due.single, d(8, 18, 15));
      expect(await s.computeDue(d(8, 18, 16)), isEmpty);
      expect(rig.log.all.single.status, LogStatus.sent);
      expect(rig.log.all.single.key, due.single.key);
    });

    test('nextDueAt tells the next wake-up', () async {
      final rig = Rig();
      final s = rig.s;
      expect(await s.nextDueAt(thursdayNoon), d(8, 18, 15));
      await s.recordSent((await s.computeDue(d(8, 18, 15))).single, d(8, 18, 15));
      expect(await s.nextDueAt(d(8, 18, 16)), d(8, 18, 35)); // 19:00 - 20 min default - 5
    });

    test('skipToday silences the day; tomorrow is planned', () async {
      final rig = Rig();
      final s = rig.s;
      await s.skipToday(d(8, 9));
      expect(rig.log.all.single.status, LogStatus.skipped);
      expect(await s.computeDue(d(8, 18, 40)), isEmpty);
      expect((await s.nextDueAt(d(8, 9)))!.day, 9);
    });

    test('snooze brings the reminder back after 30 minutes (once)', () async {
      final rig = Rig(settings: const ReminderSettings(weighIn: WeighInFrequency.off, dailyLogEnabled: false, enabled: true, timeToGoEnabled: false));
      final s = rig.s;
      final e = (await s.computeDue(d(8, 18, 15))).single;
      await s.recordSent(e, d(8, 18, 15));
      final until = await s.snooze(e.key, d(8, 18, 16));
      expect(until, d(8, 18, 46));
      expect(await s.computeDue(d(8, 18, 45)), isEmpty);
      final back = (await s.computeDue(d(8, 18, 46))).single;
      expect(back.snoozed, isTrue);
      expect(back.key, '${e.key}~s1');
      await s.recordSent(back, d(8, 18, 46));
      expect(await s.computeDue(d(8, 18, 50)), isEmpty);
      // Snoozing the re-delivery snoozes the original again.
      final until2 = await s.snooze(back.key, d(8, 18, 47));
      expect(until2, d(8, 19, 17));
      expect(rig.log.all.where((x) => x.status == LogStatus.snoozed).every((x) => x.key == e.key), isTrue);
      expect((await s.computeDue(d(8, 19, 17))).single.key, '${e.key}~s2');
    });

    test('the snooze length comes from the settings', () async {
      final rig = Rig(settings: const ReminderSettings(weighIn: WeighInFrequency.off, dailyLogEnabled: false, enabled: true, snoozeMin: 10));
      expect(await rig.s.snooze('prepare:2026-10-08:1140', d(8, 18, 16)), d(8, 18, 26));
    });

    test('recordAction logs a tap and ends a back-off', () async {
      final rig = Rig();
      final s = rig.s;
      for (final day in [5, 6, 7]) {
        await s.recordSent(
          ReminderEvent(key: 'k$day', type: ReminderType.prepare, at: d(day, 18), title: '', body: ''),
          d(day, 18),
        );
      }
      expect((await s.rulesAt(d(8, 12))).backedOff, isTrue);
      await s.recordAction('k6~s1', d(7, 19));
      expect(rig.log.all.last.status, LogStatus.acted);
      expect(rig.log.all.last.key, 'k6');
      expect((await s.rulesAt(d(8, 12))).ignoredDays, 0);
    });

    test('learned, target and expected time are used (both when far apart)', () async {
      final rig = Rig();
      final s = rig.s;
      await s.saveTargets(TargetTimes.none.withWeekday(DateTime.thursday, 17 * 60));
      final up = (await s.rulesAt(d(8, 8))).plan(d(8, 8));
      expect(up.where((e) => e.type == ReminderType.timeToGo), hasLength(2));
    });

    test('schedule14Days is a JSON schedule a native layer can run', () async {
      final rig = Rig();
      final sched = await rig.s.schedule14Days(thursdayNoon);
      expect(sched['v'], 1);
      expect(sched['days'], 14);
      final events = (sched['events'] as List).cast<Map<String, dynamic>>();
      expect(events, isNotEmpty);
      final back = [for (final j in events) ReminderEvent.fromJson(jsonDecode(jsonEncode(j)))!];
      expect(back.map((e) => e.at).toList(), ([...back.map((e) => e.at)]..sort()));
      expect(back.map((e) => e.key).toSet(), hasLength(back.length));
      expect(back.any((e) => e.type == ReminderType.goal || e.type == ReminderType.streakRisk || e.type == ReminderType.atGym), isFalse);
      expect(back.first.at, d(8, 18, 15));
      expect(back.every((e) => e.at.isBefore(thursdayNoon.add(const Duration(days: 15)))), isTrue);
      expect(events.first.keys, containsAll(['key', 'id', 'type', 'channel', 'at', 'title', 'body', 'payload']));
      // Days the user does not train (the weekly rest day) have nothing.
      expect(back.any((e) => e.day == '2026-10-11'), isFalse);
    });

    test('schedule14Days honours the master switch and the cap', () async {
      final off = Rig(settings: const ReminderSettings(enabled: false, weighIn: WeighInFrequency.off, dailyLogEnabled: false));
      expect((await off.s.schedule14Days(thursdayNoon))['events'], isEmpty);
      final rig = Rig();
      await rig.s.saveTargets(TargetTimes.none.withWeekday(DateTime.thursday, 17 * 60));
      final events = ((await rig.s.schedule14Days(thursdayNoon))['events'] as List).cast<Map<String, dynamic>>();
      final today = events.where((e) => (e['key'] as String).contains('2026-10-08'));
      expect(today.length, lessThanOrEqualTo(3));
    });
  });

  group('presence through the facade', () {
    test('events are stored only after the opt-in', () async {
      final rig = Rig();
      expect(await rig.s.recordPresence(enter(d(8, 18, 50))), isFalse);
      expect(await rig.presence.events(), isEmpty);
      rig.settingsStore.byUser['u'] = const ReminderSettings(weighIn: WeighInFrequency.off, dailyLogEnabled: false, enabled: true, presenceEnabled: true);
      expect(await rig.s.recordPresence(enter(d(8, 18, 50))), isTrue);
      expect(await rig.presence.events(), hasLength(1));
    });

    test('arriving at the gym triggers the at-gym reminder, once', () async {
      final rig = Rig(settings: const ReminderSettings(weighIn: WeighInFrequency.off, dailyLogEnabled: false, enabled: true, presenceEnabled: true));
      final s = rig.s;
      await s.recordPresence(enter(d(8, 18, 50)));
      final due = await s.computeDue(d(8, 18, 52));
      expect(due.single.type, ReminderType.atGym);
      expect(due.single.body, 'You are at Iron Temple: start your workout?');
      await s.recordSent(due.single, d(8, 18, 52));
      expect(await s.computeDue(d(8, 18, 53)), isEmpty);
      expect((await s.presenceModel(d(8, 18, 53))).atGymNow(), isTrue);
    });

    test('old events are pruned after 90 days', () async {
      final rig = Rig(settings: const ReminderSettings(weighIn: WeighInFrequency.off, dailyLogEnabled: false, enabled: true, presenceEnabled: true));
      rig.clock = d(8, 12);
      await rig.presence.add(enter(d(8, 12).subtract(const Duration(days: 120))));
      await rig.s.recordPresence(enter(d(8, 11)));
      expect(await rig.presence.events(), hasLength(1));
    });

    test('the score report uses the arrival time', () async {
      final rig = Rig(settings: const ReminderSettings(weighIn: WeighInFrequency.off, dailyLogEnabled: false, enabled: true, presenceEnabled: true));
      await rig.s.saveTargets(TargetTimes.none.withGlobal(19 * 60));
      rig.source.workoutList = [doneAt(d(6, 19, 20))];
      await rig.presence.add(enter(d(6, 18, 55)));
      final r = await rig.s.gymTimeReport(thursdayNoon);
      expect(r.entries.single.deviationMin, -5);
      expect(r.entries.single.source.name, 'arrival');
    });
  });

  group('travel inside the scheduler', () {
    final ok = {'code': 'Ok', 'routes': [{'duration': 1500}]}; // 25 min
    late Rig rig;
    late List<http.Request> calls;

    setUp(() async {
      rig = Rig();
      calls = [];
      final settings = MemoryTravelSettingsStore()
        ..byUser['u'] = const TravelSettings(provider: TravelProviderId.mapbox, consent: true);
      final keys = MemoryApiKeyStore()..keys['u/mapbox'] = 'KEY';
      rig.travel = TravelService(
        uid: () => 'u',
        settingsStore: settings,
        keys: keys,
        budget: TravelCallBudget(MemoryCallBudgetStore()),
        client: MockClient((r) async {
          calls.add(r);
          return http.Response(jsonEncode(ok), 200);
        }),
        clock: () => rig.clock,
      );
    });

    test('an imminent time-to-go refreshes the ETA once (with traffic)', () async {
      rig.clock = d(8, 17, 40);
      final s = rig.s;
      expect(await s.computeDue(d(8, 17, 40)), isEmpty);
      expect(calls, isEmpty); // too early: no provider call
      rig.clock = d(8, 18, 20);
      await s.computeDue(d(8, 18, 20)); // time to go is ~13 minutes away
      expect(calls, hasLength(1));
      // 19:00 - 25 min = 18:35 leave-by, fires 18:30 (5 min before).
      rig.clock = d(8, 18, 30);
      final due = await s.computeDue(d(8, 18, 30));
      final ttg = due.firstWhere((e) => e.type == ReminderType.timeToGo);
      expect(ttg.body, 'Leave by 18:35 to be at Iron Temple by 19:00 (about 25 min with traffic)');
      expect(calls, hasLength(1)); // the answer is fresh for 20 minutes
    });

    test('a stale answer is refreshed, but never beyond 3 scheduled calls a day', () async {
      final s = rig.s;
      for (var i = 0; i < 12; i++) {
        final t = d(8, 18, 0).add(Duration(minutes: i * 3));
        rig.clock = t;
        await s.computeDue(t);
      }
      expect(calls.length, inInclusiveRange(1, 3));
      // On demand still works.
      final est = await s.estimateTrip(d(8, 18, 40));
      expect(est!.minutes, 25);
      expect(calls.length, greaterThan(1));
    });

    test('a failing provider falls back to the fixed minutes in the text', () async {
      final settings = MemoryTravelSettingsStore()
        ..byUser['u'] = const TravelSettings(provider: TravelProviderId.mapbox, consent: true, fixedMinutes: 20);
      final keys = MemoryApiKeyStore()..keys['u/mapbox'] = 'KEY';
      rig.travel = TravelService(
        uid: () => 'u',
        settingsStore: settings,
        keys: keys,
        budget: TravelCallBudget(MemoryCallBudgetStore()),
        client: MockClient((_) async => http.Response('{}', 401)),
        clock: () => rig.clock,
      );
      rig.clock = d(8, 18, 36);
      final ttg = (await rig.s.computeDue(d(8, 18, 36))).firstWhere((e) => e.type == ReminderType.timeToGo);
      expect(ttg.body, contains('(about 20 min)'));
      expect(ttg.body, isNot(contains('traffic')));
    });

    test('without consent no coordinates are sent', () async {
      final settings = MemoryTravelSettingsStore()
        ..byUser['u'] = const TravelSettings(provider: TravelProviderId.mapbox, consent: false);
      rig.travel = TravelService(
        uid: () => 'u',
        settingsStore: settings,
        keys: MemoryApiKeyStore()..keys['u/mapbox'] = 'KEY',
        budget: TravelCallBudget(MemoryCallBudgetStore()),
        client: MockClient((_) async => fail('must not call')),
        clock: () => rig.clock,
      );
      rig.clock = d(8, 18, 33);
      expect(await rig.s.computeDue(d(8, 18, 33)), isNotEmpty);
    });
  });

  group('WidgetSnapshot', () {
    // Mon 5 and Tue 6 done (different colours), Wed 7 marked rest, Thu = today.
    final push = weekly(thursdayNoon, DateTime.thursday, 19, 0, name: 'Thursday Legs', color: '#D2481F', routineId: 'r-legs');
    final week = [
      doneAt(d(5, 18), color: '#4F5BD5', name: 'Push Day'),
      doneAt(d(6, 18, 30), color: '#0E8A7A', name: 'Pull Day'),
      ...push,
    ];
    final marks = [mark('2026-10-07', markRest)];
    NextExpected next({int? target}) => NextExpected(
      at: d(8, 19),
      usedMinutes: 19 * 60,
      used: 'learned',
      targetMinutes: target,
      learnedMinutes: 19 * 60,
    );

    Map<String, dynamic> build({TravelEstimate? travel, NextExpected? n, NextSession? session, DateTime? now}) =>
        buildWidgetSnapshot(
          now: now ?? thursdayNoon,
          workouts: week,
          marks: marks,
          weeklyGoal: 3,
          next: n ?? next(),
          travel: travel,
          nextSession: session,
        ).toJson();

    test('streak, rest budget, goal', () {
      final j = build();
      expect(j['v'], 1);
      expect(j['streak'], isA<Map>().having((m) => m['days'], 'days', 2));
      expect((j['rest'] as Map)['total'], 6);
      expect((j['rest'] as Map)['used'], 2); // Wed (marked) and last Sunday (weekly rest)
      expect(j['goal'], {'done': 2, 'target': 3});
      expect(j['generated_at'], thursdayNoon.toUtc().toIso8601String());
    });

    test('seven week entries with kinds, colours and joined runs', () {
      final w = (build()['week'] as Map);
      final days = (w['days'] as List).cast<Map<String, dynamic>>();
      expect(days, hasLength(7));
      expect(days.map((x) => x['kind']), ['workout', 'workout', 'rest', 'today', 'none', 'none', 'none']);
      expect(days.map((x) => x['label']).first, 'Mon');
      expect(days[0]['color'], '#4F5BD5');
      expect(days[1]['color'], '#0E8A7A');
      expect(days[2]['color'], isNull);
      expect(days.map((x) => x['join_next']).take(3), [true, false, false]);
      expect(days.map((x) => x['join_prev']).take(3), [false, true, false]);
      expect(days[3]['is_today'], isTrue);
      expect(days.where((x) => x['is_today'] == true), hasLength(1));
      expect(w['runs'], [
        {'start': 0, 'end': 1},
      ]);
    });

    test('today with a workout shows as a workout', () {
      final w2 = [...week, doneAt(d(8, 9), color: '#6A4BC4')];
      final j = buildWidgetSnapshot(now: thursdayNoon, workouts: w2, marks: marks).toJson();
      final days = ((j['week'] as Map)['days'] as List).cast<Map<String, dynamic>>();
      expect(days[3]['kind'], 'workout');
      expect(days[3]['is_today'], isTrue);
      expect(days[3]['color'], '#6A4BC4');
      expect((j['goal'] as Map)['done'], 3);
    });

    test('next gym: target, learned, used, countdown and ETA', () {
      final j = build(
        n: next(target: 18 * 60 + 45),
        travel: const TravelEstimate(minutes: 22, trafficAware: true, source: 'mapbox'),
      );
      final n = j['next'] as Map;
      expect(n['at_text'], '19:00');
      expect(n['day_label'], 'Today');
      expect(n['used'], 'learned');
      expect(n['used_text'], '19:00');
      expect(n['target_text'], '18:45');
      expect(n['learned_text'], '19:00');
      expect(n['countdown'], 'in 7 h');
      expect(n['eta_text'], 'Leave by 18:38, about 22 min with traffic');
      expect(n['leave_by'], d(8, 18, 38).toUtc().toIso8601String());
      expect(n['travel_min'], 22);
    });

    test('next gym session is suggested from the weekday history, or given', () {
      final sug = (build()['next'] as Map)['session'] as Map;
      expect(sug['name'], 'Thursday Legs');
      expect(sug['color'], '#D2481F');
      final given = (build(session: const NextSession(name: 'Upper', color: '#9C2FB5', icon: 'fitness_center'))['next'] as Map)['session'] as Map;
      expect(given['name'], 'Upper');
      expect(suggestSession(const [], 4, thursdayNoon), isNull);
    });

    test('no next time -> null; no travel -> empty ETA', () {
      final j = buildWidgetSnapshot(now: thursdayNoon, workouts: const []).toJson();
      expect(j['next'], isNull);
      expect(j['streak'], {'days': 0, 'best': 0});
      expect(((j['next'] ?? {'x': 1}) as Map).containsKey('x'), isTrue);
      expect((build()['next'] as Map)['eta_text'], '');
    });

    test('the snapshot is plain JSON with the theme colours', () {
      final s = buildWidgetSnapshot(now: thursdayNoon, workouts: week, marks: marks, next: next());
      final back = jsonDecode(s.toJsonString()) as Map<String, dynamic>;
      expect(back['theme'], isA<Map>());
      expect((back['theme'] as Map)['accent'], '#5B4BFF');
      expect(((back['theme'] as Map)['light'] as Map).keys, containsAll(['bg', 'text']));
      expect(((back['theme'] as Map)['dark'] as Map).keys, containsAll(['bg', 'text']));
    });

    test('countdown and ETA wording', () {
      final now = d(8, 18, 0);
      expect(countdownText(now, d(8, 18, 25)), 'in 25 min');
      expect(countdownText(now, d(8, 19, 20)), 'in 1 h 20 min');
      expect(countdownText(now, d(8, 18, 3)), 'Now');
      expect(countdownText(d(8, 18, 10), d(8, 18, 0)), 'Started 10 min ago');
      expect(countdownText(now, d(9, 19)), 'Tomorrow at 19:00');
      expect(countdownText(now, d(12, 19)), 'Mon at 19:00');
      const t = TravelEstimate(minutes: 22, trafficAware: true, source: 'google');
      expect(etaText(now, d(8, 19), t), 'Leave by 18:38, about 22 min with traffic');
      expect(etaText(d(8, 18, 45), d(8, 19), t), 'Leave now, about 22 min with traffic');
      expect(etaText(d(8, 19, 5), d(8, 19), t), '');
      expect(etaText(now, d(9, 19), t), '');
      expect(etaText(now, d(8, 19), const TravelEstimate(minutes: 10, trafficAware: false, source: 'fixed')), 'Leave by 18:50, about 10 min');
      expect(etaText(now, d(8, 19), null), '');
    });

    test('the facade builds the snapshot from its data', () async {
      final rig = Rig();
      final snap = (await rig.s.widgetSnapshot(thursdayNoon)).toJson();
      final n = snap['next'] as Map;
      expect(n['at_text'], '19:00');
      expect(n['used'], 'learned');
      expect(n['countdown'], 'in 7 h');
      expect(n['eta_text'], 'Leave by 18:40, about 20 min'); // no provider: the 20 min default
    });
  });
}
