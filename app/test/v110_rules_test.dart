// 0.11.0 (ADDENDUM V) ReminderRules: the five reminder types, quiet hours,
// the daily cap, suppression, dedupe, snooze, skip, back-off, expected-time
// resolution. Pure engine tests: every input is explicit, no clocks.
import 'package:flutter_test/flutter_test.dart';
import 'package:gymbuddy/day_marks.dart';
import 'package:gymbuddy/reminders/gym_time_model.dart';
import 'package:gymbuddy/reminders/presence.dart';
import 'package:gymbuddy/reminders/reminder_models.dart';
import 'package:gymbuddy/reminders/reminder_rules.dart';
import 'package:gymbuddy/reminders/target_times.dart';
import 'package:gymbuddy/reminders/time_math.dart';
import 'package:gymbuddy/streaks.dart';
import 'package:gymbuddy/workout_model.dart';

import 'reminder_fakes.dart';

const on = ReminderSettings(weighIn: WeighInFrequency.off, dailyLogEnabled: false, enabled: true);

DateTime d(int day, int h, [int m = 0]) => DateTime(2026, 10, day, h, m);

/// Four Thursdays at 19:00 (1, 24 Sep ...): learned time on Thursdays = 19:00.
List<Workout> thursdays() => weekly(thursdayNoon, DateTime.thursday, 19, 0);

ReminderInput mk(
  DateTime now, {
  ReminderSettings s = on,
  TargetTimes targets = TargetTimes.none,
  List<Workout>? workouts,
  List<DayMark> marks = const [],
  List<PresenceEvent> presence = const [],
  List<LogEntry> log = const [],
  int? travel = 22,
  bool traffic = true,
  Set<String> weighIn = const {},
  Set<String> photos = const {},
  int goal = 1,
  StreakRules rules = const StreakRules(),
}) {
  final ws = workouts ?? thursdays();
  return ReminderInput(
    now: now,
    settings: s,
    targets: targets,
    workouts: ws,
    marks: marks,
    streakRules: rules,
    weeklyGoal: goal,
    presence: PresenceModel(presence, now: now),
    log: log,
    gymName: 'Iron Temple',
    gymNames: {'g1': 'Iron Temple'},
    travelMinutes: travel,
    travelTrafficAware: traffic,
    weighInDays: weighIn,
    photoDays: photos,
  );
}

LogEntry sent(String key, DateTime at, {String type = ''}) =>
    LogEntry(key: key, type: type, day: localDay(at), at: at, status: LogStatus.sent);

List<ReminderType> types(Iterable<ReminderEvent> e) => [for (final x in e) x.type];

void main() {
  final noon = thursdayNoon; // Thursday 8 Oct 2026

  group('expected time', () {
    test('learned time is used when there is no target', () {
      final r = ReminderRules(mk(noon));
      final s = r.slotsFor(noon);
      expect(s.single.minutes, 19 * 60);
      expect(s.single.source, 'learned');
    });
    test('the weekday target wins when it is within 20 min of the learned time', () {
      final r = ReminderRules(mk(noon, targets: TargetTimes.none.withGlobal(19 * 60 + 15)));
      final s = r.slotsFor(noon);
      expect(s.single.minutes, 19 * 60 + 15);
      expect(s.single.source, 'target');
    });
    test('both times when they differ by more than 20 min, earlier first', () {
      final r = ReminderRules(mk(noon, targets: TargetTimes.none.withWeekday(DateTime.thursday, 17 * 60 + 30)));
      expect(r.slotsFor(noon).map((s) => s.minutes), [17 * 60 + 30, 19 * 60]);
      final r2 = ReminderRules(mk(noon, targets: TargetTimes.none.withWeekday(DateTime.thursday, 19 * 60 + 21)));
      expect(r2.slotsFor(noon).map((s) => s.source), ['learned', 'target']);
      final edge = ReminderRules(mk(noon, targets: TargetTimes.none.withWeekday(DateTime.thursday, 19 * 60 + 20)));
      expect(edge.slotsFor(noon), hasLength(1)); // exactly 20 min: one reminder
    });
    test('a learned time from too few workouts is not used for reminders', () {
      final r = ReminderRules(mk(noon, workouts: [doneAt(d(1, 19))]));
      expect(r.slotsFor(noon), isEmpty);
      expect(r.plan(noon), isEmpty);
    });
    test('nothing known -> no slots', () {
      expect(ReminderRules(mk(noon, workouts: const [])).slotsFor(noon), isEmpty);
    });
  });

  group('PREPARE and TIME TO GO', () {
    test('master switch off -> nothing', () {
      expect(ReminderRules(mk(d(8, 18, 40), s: const ReminderSettings(enabled: false, weighIn: WeighInFrequency.off, dailyLogEnabled: false))).due(), isEmpty);
      expect(ReminderRules(mk(noon, s: const ReminderSettings(enabled: false, weighIn: WeighInFrequency.off, dailyLogEnabled: false))).nextDueAt(), isNull);
    });

    test('prepare fires 45 min before with the checklist', () {
      expect(ReminderRules(mk(d(8, 18, 14))).due(), isEmpty);
      final due = ReminderRules(mk(d(8, 18, 15))).due();
      expect(types(due), [ReminderType.prepare]);
      final e = due.single;
      expect(e.key, 'prepare:2026-10-08:1140');
      expect(e.at, d(8, 18, 15));
      expect(e.body, contains('19:00'));
      expect(e.body, contains('Water bottle'));
      expect(e.body, contains('Pre-workout meal'));
      expect(e.payload['checklist'], ReminderSettings.defaultChecklist);
      expect(e.channel, 'reminders');
    });

    test('lead time and checklist are editable', () {
      final s = on.copyWith(prepareLeadMin: 60, checklist: ['Towel']);
      final e = ReminderRules(mk(d(8, 18, 0), s: s)).due().single;
      expect(e.body, contains('Towel'));
      expect(e.body, isNot(contains('Water')));
    });

    test('time to go: leave-by text with traffic', () {
      final r = ReminderRules(mk(d(8, 18, 33)));
      final due = r.due();
      final ttg = due.firstWhere((e) => e.type == ReminderType.timeToGo);
      expect(ttg.at, d(8, 18, 33)); // 19:00 - 22 min - 5 min
      expect(ttg.body, 'Leave by 18:38 to be at Iron Temple by 19:00 (about 22 min with traffic)');
      expect(ttg.payload['action'], 'start_workout');
    });

    test('time to go without traffic and without an estimate', () {
      final plain = ReminderRules(mk(d(8, 18, 33), traffic: false)).due().first;
      expect(plain.body, 'Leave by 18:38 to be at Iron Temple by 19:00 (about 22 min)');
      final none = ReminderRules(mk(d(8, 18, 55), travel: null));
      final e = none.plan(d(8, 18, 55)).firstWhere((e) => e.type == ReminderType.timeToGo);
      expect(e.body, 'Time to head to Iron Temple for 19:00.');
      expect(e.at, d(8, 18, 55));
    });

    test('once it is time to go, the older prepare is dropped', () {
      final due = ReminderRules(mk(d(8, 18, 40))).due();
      expect(types(due), [ReminderType.timeToGo]);
    });

    test('a reminder is not delivered long after its time', () {
      expect(ReminderRules(mk(d(8, 19, 30))).due(), isEmpty);
      expect(ReminderRules(mk(d(8, 18, 59))).due().map((e) => e.type), [ReminderType.timeToGo]);
    });

    test('settings can switch the two types off', () {
      expect(ReminderRules(mk(d(8, 18, 20), s: on.copyWith(prepareEnabled: false))).due(), isEmpty);
      expect(
        types(ReminderRules(mk(d(8, 18, 36), s: on.copyWith(timeToGoEnabled: false))).due()),
        [ReminderType.prepare],
      );
    });

    test('two expected times send both, spaced', () {
      final t = TargetTimes.none.withWeekday(DateTime.thursday, 17 * 60);
      final r = ReminderRules(mk(noon, targets: t));
      final plan = r.plan(noon);
      // 4 candidates, cap 3: the two time-to-go and the earliest prepare stay.
      expect(plan, hasLength(3));
      expect(types(plan).where((x) => x == ReminderType.timeToGo), hasLength(2));
      expect(plan.map((e) => e.at).toList(), ([...plan.map((e) => e.at)]..sort()));
    });
  });

  group('quiet hours, cap, suppression', () {
    test('a prepare inside the morning quiet period moves to its end', () {
      // Target 07:30: prepare 06:45 -> 07:00; time to go 07:03.
      final t = TargetTimes.none.withWeekday(DateTime.thursday, 7 * 60 + 30);
      final plan = ReminderRules(mk(d(8, 5), targets: t, workouts: const [])).plan(d(8, 5));
      final prep = plan.firstWhere((e) => e.type == ReminderType.prepare);
      expect(prep.at, d(8, 7, 0));
    });
    test('...but is dropped when that would be after the expected time', () {
      final t = TargetTimes.none.withWeekday(DateTime.thursday, 7 * 60);
      final plan = ReminderRules(mk(d(8, 5), targets: t, workouts: const [])).plan(d(8, 5));
      expect(types(plan).contains(ReminderType.prepare), isFalse);
    });
    test('the evening quiet period drops reminders', () {
      final s = on.copyWith(goalMinutes: 23 * 60);
      final ws = [doneAt(d(5, 18)), doneAt(d(6, 18))];
      final r = ReminderRules(mk(d(10, 23, 5), s: s, workouts: ws, goal: 3));
      expect(r.plan(d(10, 23, 5)).where((e) => e.type == ReminderType.goal), isEmpty);
    });
    test('quiet hours can be turned off (start == end)', () {
      final s = on.copyWith(goalMinutes: 23 * 60, quietStartMin: 0, quietEndMin: 0);
      final ws = [doneAt(d(5, 18)), doneAt(d(6, 18))];
      final r = ReminderRules(mk(d(10, 23, 5), s: s, workouts: ws, goal: 3));
      expect(r.plan(d(10, 23, 5)).any((e) => e.type == ReminderType.goal), isTrue);
    });
    test('at most 3 a day, counting what was already sent', () {
      final t = TargetTimes.none.withWeekday(DateTime.thursday, 17 * 60);
      final log = [sent('x1', d(8, 8)), sent('x2', d(8, 9))];
      final plan = ReminderRules(mk(noon, targets: t, log: log)).plan(noon);
      expect(plan, hasLength(1)); // 3 - 2 sent
      expect(plan.single.type, ReminderType.timeToGo);
      final full = [...log, sent('x3', d(8, 10))];
      expect(ReminderRules(mk(noon, targets: t, log: full)).plan(noon), isEmpty);
    });
    test('the cap is configurable and the highest priority wins', () {
      final t = TargetTimes.none.withWeekday(DateTime.thursday, 17 * 60);
      final plan = ReminderRules(mk(noon, targets: t, s: on.copyWith(maxPerDay: 1))).plan(noon);
      expect(plan, hasLength(1));
      expect(plan.single.type, ReminderType.timeToGo);
    });

    for (final kind in [markRest, markSick, markTravel]) {
      test('a "$kind" day gets no workout nudges but still weigh-ins', () {
        final s = on.copyWith(weighIn: WeighInFrequency.daily);
        final r = ReminderRules(mk(d(8, 7, 40), s: s, marks: [mark('2026-10-08', kind)]));
        expect(types(r.plan(noon)), [ReminderType.weighIn]);
        expect(r.nextExpected()!.at.day, isNot(8));
      });
    }
    test('a missed / busy mark does not silence the day', () {
      final r = ReminderRules(mk(noon, marks: [mark('2026-10-08', markBusy)]));
      expect(types(r.plan(noon)), contains(ReminderType.prepare));
    });

    test('a workout already done today silences the nudges', () {
      final ws = [...thursdays(), doneAt(d(8, 11))];
      final r = ReminderRules(mk(d(8, 18, 40), workouts: ws));
      expect(r.plan(d(8, 18, 40)), isEmpty);
      expect(r.due(), isEmpty);
    });
    test('a running workout silences them too', () {
      final ws = [...thursdays(), doneAt(d(8, 18, 30), status: statusRunning)];
      expect(ReminderRules(mk(d(8, 18, 40), workouts: ws)).due(), isEmpty);
    });
    test('a planned workout does not', () {
      final ws = [...thursdays(), doneAt(d(8, 18, 30), status: statusPlanned)];
      expect(ReminderRules(mk(d(8, 18, 40), workouts: ws)).due(), isNotEmpty);
    });

    test('while at the gym nothing nudges (presence)', () {
      final p = [enter(d(8, 18, 20))];
      final s = on.copyWith(presenceEnabled: true, weighIn: WeighInFrequency.daily, weighInMinutes: 18 * 60 + 25);
      final r = ReminderRules(mk(d(8, 18, 40), presence: p, s: s));
      expect(r.atGymNow, isTrue);
      expect(types(r.due()), [ReminderType.atGym]);
    });
    test('presence is ignored unless the user opted in', () {
      final r = ReminderRules(mk(d(8, 18, 40), presence: [enter(d(8, 18, 20))]));
      expect(r.atGymNow, isFalse);
      expect(types(r.due()), [ReminderType.timeToGo]);
    });
    test('the unmarked weekly rest day is quiet unless trained on', () {
      // Sunday 11 Oct: no workouts on Sundays and a global target would
      // normally apply; weekly rest weekday is Sunday by default.
      final noTarget = ReminderRules(mk(d(11, 8)));
      expect(noTarget.plan(d(11, 8)), isEmpty);
      final own = ReminderRules(mk(d(11, 8), targets: TargetTimes.none.withWeekday(DateTime.sunday, 10 * 60)));
      expect(own.plan(d(11, 8)), isNotEmpty);
      final other = ReminderRules(mk(d(11, 8), rules: const StreakRules(weeklyRestWeekday: DateTime.saturday), workouts: [
        ...weekly(noon, DateTime.sunday, 10, 0),
      ]));
      expect(other.plan(d(11, 8)), isNotEmpty);
    });
  });

  group('AT THE GYM', () {
    final s = on.copyWith(presenceEnabled: true);
    test('fires once per visit when no workout is started', () {
      final p = [enter(d(8, 18, 50))];
      final r = ReminderRules(mk(d(8, 18, 52), presence: p, s: s));
      final e = r.due().single;
      expect(e.type, ReminderType.atGym);
      expect(e.body, 'You are at Iron Temple: start your workout?');
      expect(e.key, startsWith('atgym:g1:'));
      final again = ReminderRules(mk(d(8, 18, 53), presence: p, s: s, log: [sent(e.key, d(8, 18, 52))]));
      expect(again.due(), isEmpty);
    });
    test('a new visit gets a new reminder', () {
      final p1 = [enter(d(8, 14, 0)), exitAt(d(8, 15, 0)), enter(d(8, 18, 50))];
      final k1 = atGymKey('g1', d(8, 14, 0));
      final e = ReminderRules(mk(d(8, 18, 55), presence: p1, s: s, log: [sent(k1, d(8, 14, 1))])).due().single;
      expect(e.key, atGymKey('g1', d(8, 18, 50)));
    });
    test('not when a workout is running / done today, or on a rest mark', () {
      final p = [enter(d(8, 18, 50))];
      final ws = [...thursdays(), doneAt(d(8, 18, 51), status: statusRunning)];
      expect(ReminderRules(mk(d(8, 18, 52), presence: p, s: s, workouts: ws)).due(), isEmpty);
      expect(ReminderRules(mk(d(8, 18, 52), presence: p, s: s, marks: [mark('2026-10-08', markSick)])).due(), isEmpty);
    });
    test('not when switched off, in quiet hours or long after arriving', () {
      final p = [enter(d(8, 18, 50))];
      expect(ReminderRules(mk(d(8, 18, 52), presence: p, s: s.copyWith(atGymEnabled: false))).due(), isEmpty);
      expect(ReminderRules(mk(d(8, 19, 30), presence: p, s: s)).due(), isEmpty);
      final night = [enter(d(8, 23, 0))];
      expect(ReminderRules(mk(d(8, 23, 5), presence: night, s: s)).due(), isEmpty);
    });
    test('a different gym name is used', () {
      final p = [enter(d(8, 18, 50), gym: 'g2')];
      final e = ReminderRules(mk(d(8, 18, 52), presence: p, s: s)).due().single;
      expect(e.body, 'You are at the gym: start your workout?');
    });
  });

  group('MEASUREMENTS', () {
    test('daily weigh-in at the chosen time, not when already logged', () {
      final s = on.copyWith(weighIn: WeighInFrequency.daily);
      final e = ReminderRules(mk(d(8, 7, 31), s: s)).due().single;
      expect(e.type, ReminderType.weighIn);
      expect(e.key, 'weighin:2026-10-08');
      expect(e.channel, 'measurements');
      expect(e.payload['action'], 'open_checkin_weight');
      expect(ReminderRules(mk(d(8, 7, 31), s: s, weighIn: {'2026-10-08'})).due(), isEmpty);
      expect(ReminderRules(mk(d(8, 7, 29), s: s)).due(), isEmpty);
    });
    test('weekly weigh-in only on its weekday', () {
      final s = on.copyWith(weighIn: WeighInFrequency.weekly, weighInWeekday: DateTime.monday);
      expect(ReminderRules(mk(d(8, 7, 31), s: s)).due(), isEmpty); // a Thursday
      expect(ReminderRules(mk(d(12, 7, 31), s: s)).due().single.type, ReminderType.weighIn); // Monday
    });
    test('weigh-ins are daily by default since 0.12.3 (off in this file\'s 0.11 baseline)', () {
      expect(ReminderRules(mk(d(8, 7, 31))).due(), isEmpty);
      expect(types(ReminderRules(mk(d(8, 7, 31), s: const ReminderSettings())).due()), [ReminderType.weighIn]);
    });

    test('weekly progress photo, once per week', () {
      final s = on.copyWith(photoEnabled: true);
      final e = ReminderRules(mk(d(11, 9, 5), s: s)).due().single; // Sunday 09:00
      expect(e.type, ReminderType.photo);
      expect(e.payload['action'], 'open_checkin_photo');
      expect(ReminderRules(mk(d(11, 9, 5), s: s, photos: {'2026-10-07'})).due(), isEmpty);
      expect(ReminderRules(mk(d(11, 9, 5), s: s, photos: {'2026-10-05'})).due(), isEmpty); // Monday of the same week
      expect(ReminderRules(mk(d(11, 9, 5), s: s, photos: {'2026-10-04'})).due(), isNotEmpty); // last Sunday
    });
  });

  group('GOAL and STREAK', () {
    test('goal at risk text and timing', () {
      // Saturday 10 Oct 18:05, 2 of 3 done this week, 2 days left (Sat, Sun).
      final ws = [doneAt(d(5, 18)), doneAt(d(6, 18))];
      final due = ReminderRules(mk(d(10, 18, 5), workouts: ws, goal: 3)).due();
      final e = due.firstWhere((e) => e.type == ReminderType.goal);
      expect(e.body, '2 of 3 workouts this week, 2 days left');
      expect(e.channel, 'goals');
      expect(e.key, 'goal:2026-10-10');
      expect(ReminderRules(mk(d(10, 17, 55), workouts: ws, goal: 3)).due().where((e) => e.type == ReminderType.goal), isEmpty);
    });
    test('goal not at risk early in the week or when met', () {
      final ws = [doneAt(d(5, 18)), doneAt(d(6, 18))];
      expect(ReminderRules(mk(d(8, 18, 5), workouts: ws, goal: 3, s: on.copyWith(prepareEnabled: false, timeToGoEnabled: false))).due(), isEmpty);
      final met = [...ws, doneAt(d(7, 18))];
      expect(ReminderRules(mk(d(10, 18, 5), workouts: met, goal: 3)).due().where((e) => e.type == ReminderType.goal), isEmpty);
    });
    test('goal with a workout done today stays quiet', () {
      final ws = [doneAt(d(5, 18)), doneAt(d(10, 10))];
      expect(ReminderRules(mk(d(10, 18, 5), workouts: ws, goal: 3)).due().where((e) => e.type == ReminderType.goal), isEmpty);
    });
    test('goal switch', () {
      final ws = [doneAt(d(5, 18)), doneAt(d(6, 18))];
      final r = ReminderRules(mk(d(10, 18, 5), workouts: ws, goal: 3, s: on.copyWith(goalEnabled: false)));
      expect(r.due().where((e) => e.type == ReminderType.goal), isEmpty);
    });

    // Workouts every day 25 Sep .. 4 Oct (10 days); Mon 5 and Tue 6 were off.
    List<Workout> run() => [for (var day = 25; day <= 34; day++) doneAt(DateTime(2026, 9, day, 18))];

    test('streak at risk after two off days', () {
      final ws = run();
      final wed = DateTime(2026, 10, 7, 20, 5);
      final p = streakPreview(ws, const StreakRules(), today: wed);
      expect(p.offDaysLeft, 1);
      final e = ReminderRules(mk(wed, workouts: ws, s: on.copyWith(goalEnabled: false))).due().single;
      expect(e.type, ReminderType.streakRisk);
      expect(e.body, 'A workout today keeps your ${p.current}-day streak; rest days left ${p.restPerMonth - p.restUsedThisMonth}/${p.restPerMonth}');
    });
    test('no streak reminder while the streak is safe', () {
      final ws = run();
      final mon = DateTime(2026, 10, 5, 20, 5);
      expect(ReminderRules(mk(mon, workouts: ws, s: on.copyWith(goalEnabled: false))).due(), isEmpty);
    });
    test('no streak reminder when a workout was done today', () {
      final ws = [...run(), doneAt(DateTime(2026, 10, 7, 9))];
      final wed = DateTime(2026, 10, 7, 20, 5);
      expect(ReminderRules(mk(wed, workouts: ws, s: on.copyWith(goalEnabled: false))).due(), isEmpty);
    });
  });

  group('snooze, skip, dedupe', () {
    final prepKey = prepareKey('2026-10-08', 1140);
    final sn = on.copyWith(timeToGoEnabled: false);
    test('a sent reminder is never repeated', () {
      final log = [sent(prepKey, d(8, 18, 15))];
      expect(ReminderRules(mk(d(8, 18, 20), log: log)).due(), isEmpty);
    });
    test('a snoozed reminder returns after the snooze time, once', () {
      final snooze = LogEntry(key: prepKey, day: '2026-10-08', at: d(8, 18, 16), status: LogStatus.snoozed, until: d(8, 18, 46));
      final log = [sent(prepKey, d(8, 18, 15)), snooze];
      expect(ReminderRules(mk(d(8, 18, 40), log: log, travel: 5, s: sn)).due(), isEmpty);
      final e = ReminderRules(mk(d(8, 18, 46), log: log, travel: 5, s: sn)).due().single;
      expect(e.key, '$prepKey~s1');
      expect(e.snoozed, isTrue);
      expect(e.type, ReminderType.prepare);
      final again = [...log, sent(e.key, d(8, 18, 46))];
      expect(ReminderRules(mk(d(8, 18, 50), log: again, travel: 5, s: sn)).due(), isEmpty);
    });
    test('a second snooze replaces the first', () {
      final s1 = LogEntry(key: prepKey, day: '2026-10-08', at: d(8, 18, 16), status: LogStatus.snoozed, until: d(8, 18, 46));
      final s2 = LogEntry(key: prepKey, day: '2026-10-08', at: d(8, 18, 47), status: LogStatus.snoozed, until: d(8, 19, 17));
      final log = [sent(prepKey, d(8, 18, 15)), s1, sent('$prepKey~s1', d(8, 18, 46)), s2];
      expect(ReminderRules(mk(d(8, 18, 50), log: log, travel: 5, s: sn)).due(), isEmpty);
      expect(ReminderRules(mk(d(8, 19, 17), log: log, travel: 5, s: sn)).due().single.key, '$prepKey~s2');
    });
    test('a snooze past the workout does not wake the user', () {
      final snooze = LogEntry(key: prepKey, day: '2026-10-08', at: d(8, 18, 16), status: LogStatus.snoozed, until: d(8, 18, 46));
      final ws = [...thursdays(), doneAt(d(8, 18, 30))];
      expect(ReminderRules(mk(d(8, 18, 47), log: [sent(prepKey, d(8, 18, 15)), snooze], workouts: ws, travel: 5, s: sn)).due(), isEmpty);
    });
    test('skip today silences the rest of the day, not tomorrow', () {
      final skip = LogEntry(key: skipKey('2026-10-08'), day: '2026-10-08', at: d(8, 9), status: LogStatus.skipped);
      final r = ReminderRules(mk(d(8, 18, 20), log: [skip]));
      expect(r.due(), isEmpty);
      expect(r.plan(d(8, 12)), isEmpty);
      expect(r.plan(d(9, 12)), isNotEmpty);
    });
  });

  group('back-off after 3 ignored days', () {
    List<LogEntry> ignoredDays(List<int> days) => [for (final x in days) sent('prepare:2026-10-0$x:1140', d(x, 18, 15))];

    test('three ignored days -> at most one a day, none the day after one', () {
      final log = ignoredDays([4, 5, 6]);
      final r = ReminderRules(mk(noon, log: log));
      expect(r.ignoredDays, 3);
      expect(r.backedOff, isTrue);
      // Yesterday (7th) had none, so today may have one.
      expect(r.plan(d(8, 12)), hasLength(1));
      // Tomorrow also gets one (cap 1).
      expect(r.plan(d(9, 12)), hasLength(1));
    });
    test('right after an ignored day nothing is sent', () {
      final log = ignoredDays([5, 6, 7]);
      final r = ReminderRules(mk(noon, log: log));
      expect(r.backedOff, isTrue);
      expect(r.plan(noon), isEmpty);
    });
    test('two ignored days are not enough', () {
      final r = ReminderRules(mk(noon, log: ignoredDays([6, 7])));
      expect(r.backedOff, isFalse);
      expect(r.plan(noon), isNotEmpty);
    });
    test('a tap, a snooze or a workout ends the streak of ignored days', () {
      final acted = [...ignoredDays([5, 6, 7]), LogEntry(key: 'prepare:2026-10-06:1140', day: '2026-10-06', at: d(6, 18, 20), status: LogStatus.acted)];
      expect(ReminderRules(mk(noon, log: acted)).ignoredDays, 1);
      final worked = ReminderRules(mk(noon, log: ignoredDays([4, 5, 6, 7]), workouts: [...thursdays(), doneAt(d(6, 9))]));
      expect(worked.ignoredDays, 1);
    });
    test('the cap returns to normal once the back-off ends', () {
      final t = TargetTimes.none.withWeekday(DateTime.thursday, 17 * 60);
      final ok = ReminderRules(mk(noon, targets: t, log: ignoredDays([6, 7])));
      expect(ok.plan(noon), hasLength(3));
    });
  });

  group('next expected and next due', () {
    test('today until 30 min after the time, then tomorrow', () {
      final r = ReminderRules(mk(noon));
      final n = r.nextExpected()!;
      expect(n.at, d(8, 19));
      expect(n.used, 'learned');
      expect(n.learnedMinutes, 19 * 60);
      expect(n.targetMinutes, isNull);
      final later = ReminderRules(mk(d(8, 19, 20))).nextExpected()!;
      expect(later.at, d(8, 19));
      final tomorrow = ReminderRules(mk(d(8, 19, 40))).nextExpected()!;
      expect(tomorrow.at.day, 9);
    });
    test('the target is reported as used, with the learned time beside it', () {
      final r = ReminderRules(mk(noon, targets: TargetTimes.none.withWeekday(DateTime.thursday, 18 * 60)));
      final n = r.nextExpected()!;
      expect(n.used, 'target');
      expect(n.usedMinutes, 18 * 60);
      expect(n.learnedMinutes, 19 * 60);
      expect(n.slotCount, 2);
    });
    test('a workout done today moves it to tomorrow', () {
      final ws = [...thursdays(), doneAt(d(8, 9))];
      expect(ReminderRules(mk(noon, workouts: ws)).nextExpected()!.at.day, 9);
    });
    test('nextDueAt is the earliest pending reminder after now', () {
      final r = ReminderRules(mk(noon));
      expect(r.nextDueAt(), d(8, 18, 15));
      final log = [sent(prepareKey('2026-10-08', 1140), d(8, 18, 15))];
      expect(ReminderRules(mk(d(8, 18, 16), log: log)).nextDueAt(), d(8, 18, 33));
      final done = [sent(prepareKey('2026-10-08', 1140), d(8, 18, 15)), sent(timeToGoKey('2026-10-08', 1140), d(8, 18, 33))];
      final next = ReminderRules(mk(d(8, 18, 40), log: done)).nextDueAt();
      // Friday: overall learned 19:00 (Thursdays only) -> prepare 18:15.
      expect(next, d(9, 18, 15));
    });
    test('nextDueAt is null when nothing is planned', () {
      expect(ReminderRules(mk(noon, workouts: const [])).nextDueAt(), isNull);
    });
    test('upcoming plans several days and skips the weekly rest day', () {
      final up = ReminderRules(mk(noon)).upcoming(days: 14);
      final days = {for (final e in up) e.day};
      expect(days, contains('2026-10-09'));
      expect(days, isNot(contains('2026-10-11'))); // Sunday
      expect(days, isNot(contains('2026-10-18')));
      expect(up.map((e) => e.key).toSet(), hasLength(up.length));
    });
  });

  group('events', () {
    test('JSON round trip and stable ids', () {
      final e = ReminderRules(mk(d(8, 18, 33))).due().first;
      final back = ReminderEvent.fromJson(e.toJson())!;
      expect(back.key, e.key);
      expect(back.type, e.type);
      expect(back.at, e.at);
      expect(back.body, e.body);
      expect(back.notificationId, e.notificationId);
      expect(e.notificationId, isNonNegative);
      expect(ReminderEvent.fromJson({'type': 'nope'}), isNull);
    });
    test('settings JSON is lenient and clamped', () {
      final s = ReminderSettings.fromJson({'enabled': true, 'prepare_lead_min': 9999, 'max_per_day': -3, 'weigh_in': 'daily', 'checklist': ['a', 3, ' ']});
      expect(s.enabled, isTrue);
      expect(s.prepareLeadMin, 360);
      expect(s.maxPerDay, 1);
      expect(s.weighIn, WeighInFrequency.daily);
      expect(s.checklist, ['a']);
      expect(ReminderSettings.fromJson(s.toJson()), s);
      expect(ReminderSettings.fromJson('x'), const ReminderSettings());
    });
    test('quiet hours logic', () {
      const s = ReminderSettings();
      expect(s.inQuiet(23 * 60), isTrue);
      expect(s.inQuiet(6 * 60), isTrue);
      expect(s.inQuiet(7 * 60), isFalse);
      expect(s.inQuiet(21 * 60 + 59), isFalse);
      const day = ReminderSettings(quietStartMin: 13 * 60, quietEndMin: 15 * 60);
      expect(day.inQuiet(14 * 60), isTrue);
      expect(day.inQuiet(16 * 60), isFalse);
    });
    test('model default: the learned model is built from the workouts', () {
      final i = mk(noon);
      expect(i.learned.learnedFor(noon)!.minutes, GymTimeModel.fromWorkouts(i.workouts, now: noon).learnedFor(noon)!.minutes);
    });
  });
}
