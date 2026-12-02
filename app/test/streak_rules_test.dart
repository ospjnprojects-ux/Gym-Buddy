// 0.7.3 (ADDENDUM M): streak rules - off days, rest freezes with a monthly
// budget, excused days, weekly rest day, settings model + JSON migration, and
// a randomized cross-check against an independent reference. Clock-free:
// every "now" is injected.
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:gymbuddy/day_marks.dart';
import 'package:gymbuddy/db.dart';
import 'package:gymbuddy/game/game_engine.dart';
import 'package:gymbuddy/streaks.dart';
import 'package:gymbuddy/workout_model.dart';
import 'package:shared_preferences/shared_preferences.dart';

// October 2026: Thu 1st, so Sundays are the 4th, 11th, 18th, 25th.
DateTime _d(int day, [int month = 10]) => DateTime(2026, month, day);
DateTime _noon(int day, [int month = 10]) => DateTime(2026, month, day, 12);

Workout _w(DateTime day, {int min = 30, bool gym = true}) {
  final start = DateTime(day.year, day.month, day.day, 18);
  return Workout(
    id: 'w${isoDay(DateTime.utc(day.year, day.month, day.day))}',
    name: 'W',
    date: localDate(start),
    day: weekdays[start.weekday - 1],
    status: statusDone,
    startAt: start.toUtc().toIso8601String(),
    endAt: start.add(Duration(minutes: min)).toUtc().toIso8601String(),
    updatedAt: '2026-01-01T00:00:00Z',
    atGym: gym,
  );
}

DayMark _m(DateTime day, String kind) => DayMark(date: localDate(day), kind: kind);

/// No weekly rest day, so tests only see what they mark.
const _none = StreakRules(weeklyRestWeekday: null);

({int cur, int best}) _s(List<DateTime> days, List<DayMark> marks, StreakRules r, DateTime today) {
  final s = computeStreaks([for (final d in days) _w(d)], r, today: today, marks: marks);
  return (cur: s.current, best: s.best);
}

StreakPreview _p(List<DateTime> days, List<DayMark> marks, StreakRules r, DateTime today) =>
    streakPreview([for (final d in days) _w(d)], r, today: today, marks: marks);

List<DateTime> _range(int from, int to, [int month = 10]) => [for (var i = from; i <= to; i++) _d(i, month)];

void main() {
  group('defaults and off-day counting', () {
    test('defaults', () {
      const d = StreakRules();
      expect(
        (d.breakAfterOffDays, d.maxRestInARow, d.restPerMonth, d.weeklyRestWeekday, d.minMinutes, d.gymRequired),
        (3, 2, 6, DateTime.sunday, 20, true),
      );
      expect(d.excusedKinds, {markSick, markTravel});
    });

    test('one or two off days in a row keep the streak alive', () {
      expect(_s([_d(1), _d(3)], [], _none, _noon(3)).cur, 2); // 1 untracked
      expect(_s([_d(1), _d(4)], [], _none, _noon(4)).cur, 2); // 2 untracked
      expect(_s([_d(1), _d(5)], [], _none, _noon(5)).cur, 1); // 3 untracked break
    });

    test('untracked = missed (nothing marked counts as an off day)', () {
      final marked = [_m(_d(2), markMissed), _m(_d(3), markMissed), _m(_d(4), markMissed)];
      expect(_s([_d(1), _d(5)], marked, _none, _noon(5)), _s([_d(1), _d(5)], [], _none, _noon(5)));
      expect(_s([_d(1), _d(4)], [_m(_d(2), markMissed)], _none, _noon(4)).cur, 2);
    });

    test('three rests in a row break the streak, two do not', () {
      final rests = [_m(_d(2), markRest), _m(_d(3), markRest), _m(_d(4), markRest)];
      expect(_s([_d(1), _d(5)], rests, _none, _noon(5)), (cur: 1, best: 1));
      expect(_s([_d(1), _d(4)], rests.take(2).toList(), _none, _noon(4)), (cur: 2, best: 2));
    });

    test('rest + 2 missed breaks; rest + 1 missed does not', () {
      final a = [_m(_d(2), markRest), _m(_d(3), markMissed), _m(_d(4), markMissed)];
      expect(_s([_d(1), _d(5)], a, _none, _noon(5)), (cur: 1, best: 1));
      expect(_s([_d(1), _d(4)], a.take(2).toList(), _none, _noon(4)).cur, 2);
      // missed, rest, missed in any order
      final b = [_m(_d(2), markMissed), _m(_d(3), markRest), _m(_d(4), markMissed)];
      expect(_s([_d(1), _d(5)], b, _none, _noon(5)).cur, 1);
    });

    test('an off day that is not in a row does not accumulate', () {
      // off, work, off, work, off, work ...
      expect(_s([_d(1), _d(3), _d(5), _d(7)], [], _none, _noon(7)), (cur: 4, best: 4));
    });

    test('a break only costs the streak, the next workout starts again at 1', () {
      final r = _s([_d(1), _d(2), _d(6), _d(7)], [], _none, _noon(7));
      expect(r, (cur: 2, best: 2));
      expect(_s([_d(1), _d(2), _d(3), _d(7)], [], _none, _noon(7)), (cur: 1, best: 3));
    });

    test('breakAfterOffDays is configurable', () {
      const strict = StreakRules(weeklyRestWeekday: null, breakAfterOffDays: 1);
      expect(_s([_d(1), _d(3)], [], strict, _noon(3)).cur, 1);
      const lax = StreakRules(weeklyRestWeekday: null, breakAfterOffDays: 5);
      expect(_s([_d(1), _d(5)], [], lax, _noon(5)).cur, 2);
      expect(_s([_d(1), _d(7)], [], lax, _noon(7)).cur, 1);
      // legacy ctor: restDays N = break after N+1
      expect(const StreakRules(restDays: 0).breakAfterOffDays, 1);
      expect(const StreakRules(restDays: 2).restDays, 2);
    });

    test('current streak: today open, still-alive gap, breaking off day count', () {
      // last workout day 1, today day 3 unmarked: off days 2 only (today pending)
      expect(_s([_d(1)], [], _none, _noon(3)).cur, 1);
      // today day 4: days 2 and 3 are off (2 in a row) -> alive; day 5 -> broken
      expect(_s([_d(1)], [], _none, _noon(4)).cur, 1);
      expect(_s([_d(1)], [], _none, _noon(5)).cur, 0);
      // a mark today counts as an off day (missed today, 2 before -> broken)
      expect(_s([_d(1)], [_m(_d(4), markMissed)], _none, _noon(4)).cur, 0);
      // rest marked today is an off day too; it can be the one that breaks
      expect(_s([_d(1)], [_m(_d(4), markRest)], _none, _noon(4)).cur, 0);
      expect(_s([_d(1)], [_m(_d(3), markRest)], _none, _noon(3)).cur, 1);
      // a workout today beats a mark today
      expect(_s([_d(1), _d(4)], [_m(_d(4), markMissed)], _none, _noon(4)).cur, 2);
    });

    test('preview exposes off-days-in-a-row and how many are left', () {
      final p = _p([_d(1)], [], _none, _noon(3));
      expect((p.current, p.offDaysInARow, p.offDaysLeft), (1, 1, 2));
      final broken = _p([_d(1)], [], _none, _noon(6));
      expect((broken.current, broken.offDaysLeft), (0, 0));
    });
  });

  group('rest budget', () {
    test('rest freezes: max 2 in a row, third is classified as missed', () {
      const r = StreakRules(weeklyRestWeekday: null, breakAfterOffDays: 6);
      final marks = [for (var i = 2; i <= 4; i++) _m(_d(i), markRest)];
      final p = _p([_d(1), _d(5)], marks, r, _noon(5));
      expect(p.offKinds[localDate(_d(2))], OffKind.rest);
      expect(p.offKinds[localDate(_d(3))], OffKind.rest);
      expect(p.offKinds[localDate(_d(4))], OffKind.missed);
      expect(p.restUsedThisMonth, 2);
      expect(p.current, 2); // not enough off days to break with break=6
    });

    test('a rest day between workouts resets the in-a-row count', () {
      const r = StreakRules(weeklyRestWeekday: null, breakAfterOffDays: 9);
      final marks = [_m(_d(2), markRest), _m(_d(3), markRest), _m(_d(5), markRest), _m(_d(6), markRest)];
      final p = _p([_d(1), _d(4), _d(7)], marks, r, _noon(7));
      expect(p.offKinds.values.where((k) => k == OffKind.rest).length, 4);
      expect(p.current, 3);
    });

    test('7th rest day in a month is treated as missed', () {
      // work on odd days 1..13, rest on even days 2..14 (7 rests)
      final days = [for (var i = 1; i <= 15; i += 2) _d(i)];
      final marks = [for (var i = 2; i <= 14; i += 2) _m(_d(i), markRest)];
      final p = _p(days, marks, _none, _noon(15));
      for (var i = 2; i <= 12; i += 2) {
        expect(p.offKinds[localDate(_d(i))], OffKind.rest, reason: 'day $i');
      }
      expect(p.offKinds[localDate(_d(14))], OffKind.missed);
      expect(p.restUsedThisMonth, 6);
      expect(p.current, 8); // a single off day never breaks
      // and with a bigger budget it is a rest again
      final q = _p(days, marks, _none.copyWith(restPerMonth: 7), _noon(15));
      expect(q.offKinds[localDate(_d(14))], OffKind.rest);
      expect(q.restUsedThisMonth, 7);
    });

    test('month boundary resets only the budget, never the streak', () {
      const r = StreakRules(
        weeklyRestWeekday: null,
        restPerMonth: 2,
        maxRestInARow: 7,
        breakAfterOffDays: 10,
      );
      final days = [_d(28, 9), _d(4)];
      final marks = [
        _m(_d(29, 9), markRest),
        _m(_d(30, 9), markRest),
        _m(_d(1), markRest),
        _m(_d(2), markRest),
        _m(_d(3), markRest),
      ];
      final p = _p(days, marks, r, _noon(4));
      expect(p.offKinds[localDate(_d(30, 9))], OffKind.rest);
      expect(p.offKinds[localDate(_d(1))], OffKind.rest); // fresh budget on the 1st
      expect(p.offKinds[localDate(_d(2))], OffKind.rest);
      expect(p.offKinds[localDate(_d(3))], OffKind.missed); // October budget (2) used up
      expect(p.restUsedThisMonth, 2);
      expect(restBudgetUsed([_w(days[0]), _w(days[1])], r, _d(15, 9), today: _noon(4), marks: marks), 2);
      expect(restBudgetUsed([_w(days[0]), _w(days[1])], r, _d(15), today: _noon(4), marks: marks), 2);
      expect(p.current, 2); // the streak crossed the month untouched
      expect(p.best, 2);
    });

    test('restBudgetUsed of months without rests is 0', () {
      expect(restBudgetUsed([_w(_d(1))], _none, _d(15, 9), today: _noon(2), marks: []), 0);
      expect(restBudgetUsed(const [], _none, _d(1), today: _noon(2), marks: []), 0);
    });

    test('a zero budget turns every rest into a missed day', () {
      final r = _none.copyWith(restPerMonth: 0);
      final p = _p([_d(1), _d(3)], [_m(_d(2), markRest)], r, _noon(3));
      expect(p.offKinds[localDate(_d(2))], OffKind.missed);
      expect(p.restUsedThisMonth, 0);
      expect(p.current, 2);
    });

    test('maxRestInARow 0 forbids rest days', () {
      final p = _p([_d(1), _d(3)], [_m(_d(2), markRest)], _none.copyWith(maxRestInARow: 0), _noon(3));
      expect(p.offKinds[localDate(_d(2))], OffKind.missed);
    });

    test('rest marks before the first workout still count for the budget', () {
      final p = _p([_d(5)], [_m(_d(2), markRest)], _none, _noon(5));
      expect(p.restUsedThisMonth, 1);
      expect(p.current, 1);
    });
  });

  group('weekly rest day (Sunday)', () {
    test('unmarked Sundays are rest days and use the budget', () {
      // work every day except Sundays in October up to the 25th
      final days = [
        for (var i = 1; i <= 31; i++)
          if (_d(i).weekday != DateTime.sunday) _d(i),
      ];
      final p = _p(days, [], const StreakRules(), _noon(31));
      expect(p.restUsedThisMonth, 4);
      expect(p.current, 27);
      expect(p.offKinds.values.every((k) => k == OffKind.rest), isTrue);
      expect(restBudgetUsed([for (final d in days) _w(d)], const StreakRules(), _d(1), today: _noon(31), marks: []), 4);
    });

    test('Sunday + two missed days around it break the streak', () {
      // Sat 3 missed, Sun 4 rest, Mon 5 missed -> 3 in a row
      expect(_s([_d(2), _d(6)], [], const StreakRules(), _noon(6)).cur, 1);
      // Sat worked, Sun rest, Mon missed -> 2: alive
      expect(_s([_d(3), _d(6)], [], const StreakRules(), _noon(6)).cur, 2);
    });

    test('Sunday counts against the budget like any rest day (6th, then missed)', () {
      const r = StreakRules(restPerMonth: 2);
      final days = [for (var i = 1; i <= 19; i++) if (_d(i).weekday != DateTime.sunday) _d(i)];
      final p = _p(days, [], r, _noon(19));
      expect(p.offKinds[localDate(_d(4))], OffKind.rest);
      expect(p.offKinds[localDate(_d(11))], OffKind.rest);
      expect(p.offKinds[localDate(_d(18))], OffKind.missed); // 3rd: over the budget
      expect(p.restUsedThisMonth, 2);
      expect(p.current, 16); // a single missed Sunday keeps the streak
    });

    test('working on Sunday is a normal streak day and uses no budget', () {
      final p = _p(_range(1, 7), [], const StreakRules(), _noon(7));
      expect(p.restUsedThisMonth, 0);
      expect(p.current, 7);
    });

    test('a marked Sunday follows its mark; "None" turns the weekly rest off', () {
      // Sunday marked missed: off day, not a rest, no budget
      final p = _p([_d(3), _d(5)], [_m(_d(4), markMissed)], const StreakRules(), _noon(5));
      expect(p.offKinds[localDate(_d(4))], OffKind.missed);
      expect(p.restUsedThisMonth, 0);
      // sick on Sunday: excused, free
      final q = _p([_d(3), _d(5)], [_m(_d(4), markSick)], const StreakRules(), _noon(5));
      expect(q.offKinds[localDate(_d(4))], OffKind.excused);
      // none: Sunday is just an untracked (missed) day
      final n = _p([_d(3), _d(5)], [], _none, _noon(5));
      expect(n.offKinds[localDate(_d(4))], OffKind.missed);
      // any weekday can be the rest day
      final mon = _p([_d(3), _d(6)], [], _none.copyWith(weeklyRestWeekday: DateTime.monday), _noon(6));
      expect(mon.offKinds[localDate(_d(4))], OffKind.missed);
      expect(mon.offKinds[localDate(_d(5))], OffKind.rest);
    });

    test('today as weekly rest day is still pending until marked', () {
      // Fri 2 worked, Sat 3 missed, Sun 4 is today: not broken (could still train)
      final p = _p([_d(2)], [], const StreakRules(), _noon(4));
      expect(p.current, 1);
      expect(p.offKinds.containsKey(localDate(_d(4))), isFalse);
    });
  });

  group('excused days', () {
    test('sick/travel are free: no budget, no break, any length', () {
      final marks = [for (var i = 2; i <= 9; i++) _m(_d(i), i.isEven ? markSick : markTravel)];
      final p = _p([_d(1), _d(10)], marks, _none, _noon(10));
      expect(p.current, 2);
      expect(p.restUsedThisMonth, 0);
      expect(p.offKinds.values.every((k) => k == OffKind.excused), isTrue);
    });

    test('excused days do not count toward breakAfterOffDays (transparent)', () {
      // missed, sick, missed = 2 counted: alive
      final marks = [_m(_d(2), markMissed), _m(_d(3), markSick), _m(_d(4), markMissed)];
      expect(_s([_d(1), _d(5)], marks, _none, _noon(5)).cur, 2);
      // missed, sick, missed, missed = 3 counted: broken
      final more = [...marks, _m(_d(5), markMissed)];
      expect(_s([_d(1), _d(6)], more, _none, _noon(6)).cur, 1);
    });

    test('excused day in the middle of rests does not reset the rest-in-a-row', () {
      const r = StreakRules(weeklyRestWeekday: null, breakAfterOffDays: 9);
      final marks = [_m(_d(2), markRest), _m(_d(3), markSick), _m(_d(4), markRest), _m(_d(5), markRest)];
      final p = _p([_d(1), _d(6)], marks, r, _noon(6));
      expect(p.offKinds[localDate(_d(5))], OffKind.missed); // 3rd rest in a row
    });

    test('other kinds are missed unless excused in the settings', () {
      for (final k in [markMissed, markOverslept, markBusy, markOther]) {
        final m = [_m(_d(2), k), _m(_d(3), k), _m(_d(4), k)];
        expect(_s([_d(1), _d(5)], m, _none, _noon(5)).cur, 1, reason: k);
      }
      final busyOk = _none.copyWith(excusedKinds: {markSick, markTravel, markBusy});
      final m = [_m(_d(2), markBusy), _m(_d(3), markBusy), _m(_d(4), markBusy)];
      expect(_s([_d(1), _d(5)], m, busyOk, _noon(5)).cur, 2);
      // un-excusing sick makes it a missed day
      final noSick = _none.copyWith(excusedKinds: {markTravel});
      final s3 = [_m(_d(2), markSick), _m(_d(3), markSick), _m(_d(4), markSick)];
      expect(_s([_d(1), _d(5)], s3, noSick, _noon(5)).cur, 1);
    });

    test('"rest" is never excused-for-free, even if it sits in excusedKinds', () {
      final weird = _none.copyWith(excusedKinds: {markRest, markSick});
      final m = [_m(_d(2), markRest), _m(_d(3), markRest), _m(_d(4), markRest)];
      expect(_s([_d(1), _d(5)], m, weird, _noon(5)).cur, 1);
    });

    test('deleted marks are ignored', () {
      final dead = [for (var i = 2; i <= 4; i++) _m(_d(i), markSick)..deleted = true];
      expect(_s([_d(1), _d(5)], dead, _none, _noon(5)).cur, 1);
    });
  });

  group('what makes a streak day', () {
    test('gymRequired and minMinutes', () {
      final home = _w(_d(1), gym: false), short = _w(_d(1), min: 10);
      const r = StreakRules();
      expect(streakSession(home, r), isFalse);
      expect(streakSession(home, r.copyWith(gymRequired: false)), isTrue);
      expect(streakSession(short, r), isFalse);
      expect(streakSession(short, r.copyWith(minMinutes: 10)), isTrue);
      expect(computeStreaks([home], r, today: _noon(1)).current, 0);
      expect(computeStreaks([home], r.copyWith(gymRequired: false), today: _noon(1)).current, 1);
    });

    test('changing rules re-evaluates the same history', () {
      final days = [_d(1), _d(5), _d(6)];
      expect(_s(days, [], _none, _noon(6)), (cur: 2, best: 2)); // 3 untracked days break
      final lax = _none.copyWith(breakAfterOffDays: 4);
      expect(_s(days, [], lax, _noon(6)), (cur: 3, best: 3));
      final sunday = const StreakRules(breakAfterOffDays: 4);
      expect(_s(days, [], sunday, _noon(6)).cur, 3);
      // minutes 40 removes every workout
      expect(_s(days, [], _none.copyWith(minMinutes: 40), _noon(6)).cur, 0);
    });
  });

  group('settings model', () {
    test('JSON round trip and copyWith (incl. clearing the weekly rest day)', () {
      const r = StreakRules(
        breakAfterOffDays: 4,
        maxRestInARow: 3,
        restPerMonth: 8,
        weeklyRestWeekday: DateTime.wednesday,
        minMinutes: 35,
        gymRequired: false,
        excusedKinds: {markBusy},
      );
      expect(r.toJson(), {
        'break_after_off_days': 4,
        'max_rest_in_a_row': 3,
        'rest_per_month': 8,
        'weekly_rest_weekday': 3,
        'min_minutes': 35,
        'gym_required': false,
        'excused_kinds': ['busy'],
      });
      expect(StreakRules.fromJson(r.toJson()), r);
      final none = r.copyWith(weeklyRestWeekday: null);
      expect(none.weeklyRestWeekday, isNull);
      expect(StreakRules.fromJson(none.toJson()).weeklyRestWeekday, isNull);
      expect(r.copyWith(minMinutes: 10).weeklyRestWeekday, 3); // untouched when not passed
      expect(none == r, isFalse);
      expect(const StreakRules() == const StreakRules(), isTrue);
      expect(const StreakRules().hashCode, const StreakRules().hashCode);
    });

    test('junk and clamping', () {
      final junk = StreakRules.fromJson({
        'break_after_off_days': 99,
        'max_rest_in_a_row': -3,
        'rest_per_month': 'x',
        'weekly_rest_weekday': 11,
        'min_minutes': -4,
        'gym_required': 'yes',
        'excused_kinds': ['rest', 'sick', 'nonsense'],
      });
      expect(
        (junk.breakAfterOffDays, junk.maxRestInARow, junk.restPerMonth, junk.weeklyRestWeekday),
        (14, 0, 6, DateTime.sunday),
      );
      expect((junk.minMinutes, junk.gymRequired), (0, true));
      expect(junk.excusedKinds, {markSick});
      expect(StreakRules.fromJson('x'), const StreakRules());
      expect(StreakRules.fromJson(null), const StreakRules());
      expect(StreakRules.fromJson(<String, dynamic>{}), const StreakRules());
    });

    test('migration of rules stored by 0.7.0 - 0.7.2', () {
      // old default (1 rest day, nothing fixed) -> the new defaults
      final oldDefault = StreakRules.fromJson({
        'rest_days_allowed': 1,
        'fixed_rest_weekdays': <int>[],
        'min_minutes': 20,
        'gym_required': true,
        'excused_kinds': ['rest', 'sick', 'travel'],
      });
      expect(oldDefault, const StreakRules());
      // customised: 2 rest days -> break after 3; 0 -> break after 1
      expect(StreakRules.fromJson({'rest_days_allowed': 2}).breakAfterOffDays, 3);
      expect(StreakRules.fromJson({'rest_days_allowed': 0}).breakAfterOffDays, 1);
      expect(StreakRules.fromJson({'rest_days_allowed': 5}).breakAfterOffDays, 6);
      // fixed weekdays: Sunday stays Sunday; otherwise the first one
      expect(StreakRules.fromJson({'fixed_rest_weekdays': [6, 7]}).weeklyRestWeekday, DateTime.sunday);
      expect(StreakRules.fromJson({'fixed_rest_weekdays': [5, 2]}).weeklyRestWeekday, DateTime.tuesday);
      // custom excused kinds keep their own set, minus rest
      final c = StreakRules.fromJson({
        'rest_days_allowed': 3,
        'min_minutes': 45,
        'gym_required': false,
        'excused_kinds': ['rest', 'busy'],
      });
      expect((c.breakAfterOffDays, c.minMinutes, c.gymRequired), (4, 45, false));
      expect(c.excusedKinds, {markBusy});
      // new keys win over old ones
      expect(StreakRules.fromJson({'rest_days_allowed': 5, 'break_after_off_days': 2}).breakAfterOffDays, 2);
    });

    test('per-user in-memory store', () async {
      final old = StreakSettingsStore.current;
      StreakSettingsStore.current = MemoryStreakSettingsStore();
      addTearDown(() => StreakSettingsStore.current = old);
      Scope.uid = 'a';
      addTearDown(() => Scope.uid = '');
      expect(await StreakRules.load(), const StreakRules());
      await const StreakRules(breakAfterOffDays: 5).save();
      Scope.uid = 'b';
      expect((await StreakRules.load()).breakAfterOffDays, 3);
      await const StreakRules(weeklyRestWeekday: null).save();
      Scope.uid = 'a';
      expect((await StreakRules.load()).breakAfterOffDays, 5);
      Scope.uid = 'b';
      expect((await StreakRules.load()).weeklyRestWeekday, isNull);
    });

    test('shared_preferences store: saves new JSON, migrates stored old JSON and legacy keys', () async {
      SharedPreferences.setMockInitialValues({
        'streak_rest_days': 3,
        'streak_min_minutes': 40,
        PrefsStreakSettingsStore.key('old'):
            '{"rest_days_allowed":2,"fixed_rest_weekdays":[3],"min_minutes":25,"gym_required":true,"excused_kinds":["rest","sick"]}',
      });
      final s = PrefsStreakSettingsStore();
      final legacy = await s.load('u1');
      expect((legacy.breakAfterOffDays, legacy.minMinutes), (4, 40));
      final old = await s.load('old');
      expect((old.breakAfterOffDays, old.weeklyRestWeekday, old.minMinutes), (3, 3, 25));
      expect(old.excusedKinds, {markSick});
      const custom = StreakRules(breakAfterOffDays: 2, weeklyRestWeekday: null, restPerMonth: 3);
      await s.save('u1', custom);
      expect(await s.load('u1'), custom);
      expect((await s.load('u2')).breakAfterOffDays, 4); // still the legacy fallback
      SharedPreferences.setMockInitialValues({PrefsStreakSettingsStore.key('u1'): '{not json'});
      expect(await PrefsStreakSettingsStore().load('u1'), const StreakRules());
    });

    test('cacheKey differs for every field', () {
      const b = StreakRules();
      final keys = {
        b.cacheKey,
        b.copyWith(breakAfterOffDays: 4).cacheKey,
        b.copyWith(maxRestInARow: 1).cacheKey,
        b.copyWith(restPerMonth: 5).cacheKey,
        b.copyWith(weeklyRestWeekday: null).cacheKey,
        b.copyWith(weeklyRestWeekday: 2).cacheKey,
        b.copyWith(minMinutes: 21).cacheKey,
        b.copyWith(gymRequired: false).cacheKey,
        b.copyWith(excusedKinds: {markSick}).cacheKey,
      };
      expect(keys.length, 9);
    });
  });

  group('randomized cross-check vs an independent reference', () {
    // Reference: classify every day first, then count runs in a second pass.
    // Written as plain look-backs, sharing no code with StreakCalc.
    ({int cur, int best, Map<int, int> rests}) ref(
      Set<int> work,
      Map<int, String> marks,
      StreakRules r,
      DateTime base,
      int todayOff,
    ) {
      DateTime at(int i) => DateTime(base.year, base.month, base.day + i);
      final firstWork = work.where((d) => d <= todayOff).fold<int?>(null, (a, d) => a == null || d < a ? d : a);
      var start = firstWork;
      for (final k in marks.keys) {
        if (k <= todayOff && (start == null || k < start)) start = k;
      }
      if (start == null) return (cur: 0, best: 0, rests: {});
      // 'W' work, 'X' excused, 'R' valid rest, 'M' missed, '.' pending today
      final st = <int, String>{};
      final cand = <int, bool>{};
      final rests = <int, int>{};
      for (var d = start; d <= todayOff; d++) {
        if (work.contains(d)) {
          st[d] = 'W';
          continue;
        }
        final k = marks[d];
        if (k == null && d == todayOff) {
          st[d] = '.';
          continue;
        }
        if (k != null && k != 'rest' && r.excusedKinds.contains(k)) {
          st[d] = 'X';
          continue;
        }
        final isCand = k == 'rest' || (k == null && at(d).weekday == r.weeklyRestWeekday);
        cand[d] = isCand;
        if (!isCand) {
          st[d] = 'M';
          continue;
        }
        var inRow = 1;
        for (var b = d - 1; b >= start; b--) {
          if (st[b] == 'X') continue;
          if (cand[b] == true) {
            inRow++;
          } else {
            break;
          }
        }
        final month = at(d).year * 12 + at(d).month;
        final used = [
          for (final e in st.entries)
            if (e.value == 'R' && at(e.key).year * 12 + at(e.key).month == month) e.key,
        ].length;
        if (inRow <= r.maxRestInARow && used < r.restPerMonth) {
          st[d] = 'R';
          rests[month] = (rests[month] ?? 0) + 1;
        } else {
          st[d] = 'M';
        }
      }
      var run = 0, best = 0, offs = 0;
      for (var d = start; d <= todayOff; d++) {
        final s = st[d]!;
        if (s == 'W') {
          run++;
          offs = 0;
          if (run > best) best = run;
        } else if (s == 'R' || s == 'M') {
          offs++;
          if (offs >= r.breakAfterOffDays) run = 0;
        }
      }
      return (cur: run, best: best, rests: rests);
    }

    test('600 random histories: streak engine, game engine and reference agree', () {
      final rnd = Random(2026);
      final base = DateTime(2026, 8, 20);
      for (var i = 0; i < 600; i++) {
        final work = {
          for (var d = 0; d < 60; d++)
            if (rnd.nextInt(100) < 20 + rnd.nextInt(60)) d,
        };
        final marks = <int, String>{
          for (var d = 0; d < 60; d++)
            if (rnd.nextInt(100) < 30) d: markKinds[rnd.nextInt(markKinds.length)],
        };
        final rules = StreakRules(
          breakAfterOffDays: 1 + rnd.nextInt(5),
          maxRestInARow: rnd.nextInt(4),
          restPerMonth: rnd.nextInt(8),
          weeklyRestWeekday: rnd.nextInt(4) == 0 ? null : 1 + rnd.nextInt(7),
          excusedKinds: {
            for (final k in markKinds)
              if (k != markRest && rnd.nextBool()) k,
          },
        );
        final todayOff = 40 + rnd.nextInt(20);
        final today = DateTime(base.year, base.month, base.day + todayOff, 12);
        final dayMarks = [for (final e in marks.entries) _m(DateTime(base.year, base.month, base.day + e.key), e.value)];
        final workouts = [for (final d in work) _w(DateTime(base.year, base.month, base.day + d))];
        final want = ref(work, marks, rules, base, todayOff);
        final why = 'run #$i work=${work.toList()..sort()} marks=$marks rules=${rules.toJson()} today=$todayOff';

        final s = computeStreaks(workouts, rules, today: today, marks: dayMarks);
        expect((cur: s.current, best: s.best), (cur: want.cur, best: want.best), reason: why);
        final g = computeGame(
          workouts: workouts,
          food: const [],
          settings: GameSettings(streakRules: rules),
          now: today,
          dayMarks: dayMarks,
        );
        expect((cur: g.streakCurrent, best: g.streakBest), (cur: want.cur, best: want.best), reason: 'game $why');
        final p = streakPreview(workouts, rules, today: today, marks: dayMarks);
        final month = today.year * 12 + today.month;
        expect(p.restUsedThisMonth, want.rests[month] ?? 0, reason: 'budget $why');
        expect(p.restUsedThisMonth <= rules.restPerMonth, isTrue);
        for (final m in [today, DateTime(today.year, today.month - 1, 15)]) {
          expect(
            restBudgetUsed(workouts, rules, m, today: today, marks: dayMarks),
            want.rests[m.year * 12 + m.month] ?? 0,
            reason: 'restBudgetUsed ${m.month} $why',
          );
        }
      }
    });
  });
}
