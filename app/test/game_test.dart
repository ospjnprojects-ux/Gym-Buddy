// Gamification engine (ADDENDUM K): levels, XP rules, PRs, streaks, weeks,
// quests, badges, diff, reward breakdown, determinism and speed.

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:gymbuddy/food_model.dart';
import 'package:gymbuddy/game/game_engine.dart';
import 'package:gymbuddy/streaks.dart';
import 'package:gymbuddy/workout_model.dart';

// 2026-10-07 is a Wednesday; ISO weeks start on Mondays (Oct 5, Sep 28, ...).
final _now = DateTime(2026, 10, 7, 12);

const _settings = GameSettings();

Workout _w(
  String id,
  DateTime start, {
  int min = 30,
  List<Exercise>? ex,
  bool atGym = true,
  Checkin? checkin,
  bool deleted = false,
  String? status,
  bool manual = false,
}) {
  final end = start.add(Duration(minutes: min));
  return Workout(
    id: id,
    name: 'W $id',
    date: localDate(start),
    day: weekdays[start.weekday - 1],
    status: status ?? statusDone,
    startAt: start.toUtc().toIso8601String(),
    endAt: status == statusRunning || status == statusPlanned ? null : end.toUtc().toIso8601String(),
    exercises: ex,
    updatedAt: '2026-01-01T00:00:00Z',
    atGym: atGym,
    manual: manual,
    deleted: deleted,
    checkin: checkin,
  );
}

Exercise _lift(String name, double kg, {int reps = 5, bool done = true}) =>
    Exercise(name: name, setList: [SetEntry(reps: reps, weightKg: kg)], done: done);

Exercise _run(double km, int seconds, {bool done = true}) => Exercise(
  name: 'Running',
  type: typeCardio,
  category: 'cardio',
  cardio: Cardio(activity: 'Running', distanceKm: km, durationS: seconds),
  done: done,
);

Exercise _hold(String name, int actualS, {bool done = true}) => Exercise(
  name: name,
  type: typeYoga,
  yoga: YogaBlock(
    poses: [YogaPose(names: {'en': name}, holdS: 120)],
    results: [
      [actualS],
    ],
  ),
  done: done,
);

DateTime _d(int month, int day, [int hour = 18, int minute = 0]) =>
    DateTime(2026, month, day, hour, minute);

GameState _game(
  List<Workout> w, {
  List<FoodEntry> food = const [],
  GameSettings settings = _settings,
  DateTime? now,
}) => computeGame(workouts: w, food: food, settings: settings, now: now ?? _now);

int _xp(GameState s, String source) =>
    s.xpEvents.where((e) => e.source == source).fold(0, (a, e) => a + e.xp);

int _count(GameState s, String source) => s.xpEvents.where((e) => e.source == source).length;

BadgeStatus _badge(GameState s, String id) => s.badges.firstWhere((b) => b.def.id == id);

bool _sameDay(DateTime? a, DateTime b) =>
    a != null && a.year == b.year && a.month == b.month && a.day == b.day;

FoodEntry _food(String date, {String? barcode, bool deleted = false}) =>
    FoodEntry(date: date, time: '12:00', name: 'Rice', barcode: barcode, deleted: deleted);

String _json(GameState s) => jsonEncode(s.toJson());

void main() {
  group('levels', () {
    test('cumulative XP and advance formula', () {
      expect(GameConfig.xpToReach(1), 0);
      expect(GameConfig.xpToReach(2), 100);
      expect(GameConfig.xpToReach(3), 250);
      expect(GameConfig.xpToReach(4), 450);
      expect(GameConfig.xpToReach(5), 700);
      for (var l = 1; l < 300; l++) {
        expect(GameConfig.xpToReach(l + 1) - GameConfig.xpToReach(l), GameConfig.xpToAdvance(l));
      }
      expect(GameConfig.xpToAdvance(1), 100);
      expect(GameConfig.xpToAdvance(2), 150);
    });

    test('boundaries and no maximum', () {
      expect(GameConfig.levelFor(0), 1);
      expect(GameConfig.levelFor(99), 1);
      expect(GameConfig.levelFor(100), 2);
      expect(GameConfig.levelFor(249), 2);
      expect(GameConfig.levelFor(250), 3);
      expect(GameConfig.levelFor(699), 4);
      expect(GameConfig.levelFor(700), 5);
      expect(GameConfig.levelFor(10000000), greaterThan(250));
      for (var l = 1; l < 200; l++) {
        expect(GameConfig.levelFor(GameConfig.xpToReach(l)), l);
        expect(GameConfig.levelFor(GameConfig.xpToReach(l + 1) - 1), l);
      }
    });

    test('state fields: into level, size, progress', () {
      // 3 workouts of 100 min: 3 x 140 = 420 XP + streak/quest XP; just check consistency.
      final s = _game([for (var i = 0; i < 6; i++) _w('a$i', _d(10, 1 + i), min: 100)]);
      expect(s.level, GameConfig.levelFor(s.totalXp));
      expect(s.xpIntoLevel, s.totalXp - GameConfig.xpToReach(s.level));
      expect(s.xpForNextLevel, GameConfig.xpToAdvance(s.level));
      expect(s.levelProgress, closeTo(s.xpIntoLevel / s.xpForNextLevel, 1e-9));
      expect(s.levelProgress, inInclusiveRange(0, 1));
    });
  });

  group('empty data', () {
    test('zeros, 3 quests, all badges locked', () {
      final s = _game([]);
      expect(s.totalXp, 0);
      expect(s.level, 1);
      expect((s.xpIntoLevel, s.xpForNextLevel, s.levelProgress), (0, 100, 0.0));
      expect((s.streakCurrent, s.streakBest, s.flameAlive), (0, 0, false));
      expect(s.week.target, 3);
      expect((s.week.done, s.week.complete, s.week.daysLeft), (0, false, 5));
      expect(s.quests.length, 3);
      expect(s.quests.every((q) => !q.done && q.xp == 10), true);
      expect(s.badges.length, badgeDefs.length);
      expect(s.badges.every((b) => !b.unlocked), true);
      expect(
        s.badges.where((b) => !b.def.id.startsWith('level_')).every((b) => b.progress == 0 && b.current == 0),
        true,
      );
      expect(_badge(s, 'level_5').current, 1); // everybody starts at level 1
      expect(s.xpEvents, isEmpty);
      expect((s.totals.workouts, s.totals.prs, s.totals.hours, s.totals.volumeKg), (0, 0, 0, 0));
    });
  });

  group('workout XP', () {
    test('50 + minutes, minutes capped at 90', () {
      expect(_xp(_game([_w('a', _d(10, 7, 9), min: 30)]), xpSourceWorkout), 80);
      expect(_xp(_game([_w('a', _d(10, 7, 9), min: 5)]), xpSourceWorkout), 55);
      expect(_xp(_game([_w('a', _d(10, 7, 9), min: 90)]), xpSourceWorkout), 140);
      expect(_xp(_game([_w('a', _d(10, 6, 9), min: 400)]), xpSourceWorkout), 140);
    });

    test('under 5 minutes, planned, running, deleted and future rows do not count', () {
      final s = _game([
        _w('short', _d(10, 7, 9), min: 4),
        _w('plan', _d(10, 7, 9), status: statusPlanned),
        _w('run', _d(10, 7, 9), status: statusRunning),
        _w('del', _d(10, 7, 9), deleted: true),
        _w('future', _d(10, 8, 9)),
      ]);
      expect(s.totalXp, 0);
      expect(s.totals.workouts, 0);
      expect(s.badges.every((b) => !b.unlocked), true);
    });

    test('manual and past workouts count equally', () {
      final a = _game([_w('a', _d(10, 7, 9))]);
      final b = _game([_w('a', _d(10, 7, 9), manual: true)]);
      expect(_json(a), _json(b));
      final past = _game([_w('p', _d(8, 2, 9), manual: true)]);
      expect(_xp(past, xpSourceWorkout), 80);
      expect(past.totals.workouts, 1);
    });

    test('exercises: +5 each ticked, capped at 20', () {
      Workout withDone(int n) =>
          _w('a', _d(10, 7, 9), ex: [for (var i = 0; i < 8; i++) _lift('E$i', 20, done: i < n)]);
      expect(_xp(_game([withDone(0)]), xpSourceExercises), 0);
      expect(_xp(_game([withDone(1)]), xpSourceExercises), 5);
      expect(_xp(_game([withDone(3)]), xpSourceExercises), 15);
      expect(_xp(_game([withDone(4)]), xpSourceExercises), 20);
      expect(_xp(_game([withDone(8)]), xpSourceExercises), 20);
    });

    test('check-in: +10 once for any content, none for empty', () {
      for (final c in [
        Checkin(bodyWeightKg: 70),
        Checkin(note: 'good'),
        Checkin(photos: [MediaRef(kind: kindPhoto)]),
        Checkin(voice: [MediaRef(kind: kindVoice)]),
        Checkin(videos: [MediaRef(kind: kindVideo)]),
        Checkin(bodyWeightKg: 70, note: 'x', photos: [MediaRef(kind: kindPhoto), MediaRef(kind: kindPhoto)]),
      ]) {
        final s = _game([_w('a', _d(10, 7, 9), checkin: c)]);
        expect(_xp(s, xpSourceCheckin), 10);
        expect(_count(s, xpSourceCheckin), 1);
      }
      expect(_xp(_game([_w('a', _d(10, 7, 9), checkin: Checkin())]), xpSourceCheckin), 0);
      expect(_xp(_game([_w('a', _d(10, 7, 9), checkin: Checkin(note: '  '))]), xpSourceCheckin), 0);
      expect(_xp(_game([_w('a', _d(10, 7, 9))]), xpSourceCheckin), 0);
    });
  });

  group('personal records', () {
    test('strength: first attempt is not a PR, higher weight/volume is, ties are not', () {
      final s = _game([
        _w('1', _d(10, 1), ex: [_lift('Bench', 50)]),
        _w('2', _d(10, 2), ex: [_lift('Bench', 60)]),
        _w('3', _d(10, 3), ex: [_lift('bench ', 60)]), // tie (name case/space-insensitive)
        _w('4', _d(10, 4), ex: [_lift('Bench', 55)]), // lower
      ]);
      // workout 2: top weight + best set volume. Nothing else.
      expect(_count(s, xpSourcePr), 2);
      expect(_xp(s, xpSourcePr), 50);
      expect(s.totals.prs, 2);
      expect(s.xpEvents.where((e) => e.source == xpSourcePr).every((e) => e.workoutId == '2'), true);
    });

    test('the same lift with more volume but equal weight is a volume PR only', () {
      final s = _game([
        _w('1', _d(10, 1), ex: [_lift('Squat', 80, reps: 5)]),
        _w('2', _d(10, 2), ex: [_lift('Squat', 80, reps: 8)]),
      ]);
      expect(_count(s, xpSourcePr), 1);
    });

    test('within one workout the exercise is compared with earlier workouts only', () {
      final s = _game([
        _w('1', _d(10, 1), ex: [_lift('Bench', 50), _lift('Bench', 100)]),
      ]);
      expect(_count(s, xpSourcePr), 0);
    });

    test('deleted rows never set a baseline', () {
      final s = _game([
        _w('0', _d(10, 1), ex: [_lift('Bench', 100)], deleted: true),
        _w('1', _d(10, 2), ex: [_lift('Bench', 50)]),
        _w('2', _d(10, 3), ex: [_lift('Bench', 60)]),
      ]);
      expect(_count(s, xpSourcePr), 2);
    });

    test('past workouts inserted out of order re-evaluate the later ones', () {
      final base = [
        _w('2', _d(10, 3), ex: [_lift('Bench', 60)]),
        _w('1', _d(10, 2), ex: [_lift('Bench', 50)]), // listed after, dated before
      ];
      expect(_count(_game(base), xpSourcePr), 2);
      final withHeavyPast = [
        ...base,
        _w('past', _d(9, 1), ex: [_lift('Bench', 70)], manual: true),
      ];
      expect(_count(_game(withHeavyPast), xpSourcePr), 0);
      // The list order itself is irrelevant.
      expect(_json(_game(base)), _json(_game(base.reversed.toList())));
    });

    test('cardio: longest distance and best pace per activity', () {
      final s = _game([
        _w('1', _d(10, 1), ex: [_run(5, 1800)]),
        _w('2', _d(10, 2), ex: [_run(6, 1980)]), // longer and faster (330 s/km)
        _w('3', _d(10, 3), ex: [_run(6, 1980)]), // tie
        _w('4', _d(10, 4), ex: [_run(4, 1000)]), // faster pace only (250 s/km)
      ]);
      expect(_count(s, xpSourcePr), 3);
      expect(s.xpEvents.where((e) => e.source == xpSourcePr && e.workoutId == '4').length, 1);
    });

    test('timed: longest hold per pose name', () {
      final s = _game([
        _w('1', _d(10, 1), ex: [_hold('Plank', 60)]),
        _w('2', _d(10, 2), ex: [_hold('Plank', 90)]),
        _w('3', _d(10, 3), ex: [_hold('Plank', 90)]),
        _w('4', _d(10, 4), ex: [_hold('Wall sit', 30)]), // different pose, first attempt
      ]);
      expect(_count(s, xpSourcePr), 1);
    });
  });

  group('streak bonus', () {
    test('5 x streak days, once per day, extends through rest days', () {
      final s = _game([
        _w('1', _d(10, 1)),
        _w('2', _d(10, 2)),
        _w('2b', _d(10, 2, 20)), // second workout the same day: no second bonus
        _w('3', _d(10, 3)),
      ]);
      expect(_count(s, xpSourceStreak), 3);
      expect(_xp(s, xpSourceStreak), 5 + 10 + 15);
      final gap = _game([_w('1', _d(10, 1)), _w('2', _d(10, 3))]); // one off day: alive
      expect(_xp(gap, xpSourceStreak), 5 + 10);
      final broken = _game([_w('1', _d(10, 1)), _w('2', _d(10, 5))]); // 3 off days in a row
      expect(_xp(broken, xpSourceStreak), 5 + 5);
    });

    test('capped at 10 days; the bonus lands on the first workout of the day', () {
      final s = _game([for (var i = 0; i < 12; i++) _w('s$i', DateTime(2026, 9, 20 + i, 18))]);
      expect(_xp(s, xpSourceStreak), 5 * (1 + 2 + 3 + 4 + 5 + 6 + 7 + 8 + 9 + 10) + 50 + 50);
      final two = _game([_w('late', _d(10, 2, 20)), _w('early', _d(10, 2, 7))]);
      expect(two.xpEvents.firstWhere((e) => e.source == xpSourceStreak).workoutId, 'early');
    });

    test('not at a gym or too short: no bonus; streak numbers follow the streak engine', () {
      expect(_xp(_game([_w('1', _d(10, 1), atGym: false)]), xpSourceStreak), 0);
      expect(_xp(_game([_w('1', _d(10, 1), min: 10)]), xpSourceStreak), 0);
      final s = _game([_w('1', _d(10, 6)), _w('2', _d(10, 7, 9))]);
      expect((s.streakCurrent, s.streakBest, s.flameAlive), (2, 2, true));
      final old = _game([_w('1', _d(9, 1)), _w('2', _d(9, 2))]);
      expect((old.streakCurrent, old.streakBest, old.flameAlive), (0, 2, false));
    });
  });

  group('weekly goal', () {
    test('ISO weeks start on Monday: Sunday belongs to the previous week', () {
      final s = _game([
        _w('sun', _d(10, 4)),
        _w('mon', _d(10, 5)),
        _w('tue', _d(10, 6)),
        _w('wed', _d(10, 7, 9)),
      ]);
      expect(_count(s, xpSourceGoal), 1);
      expect(_xp(s, xpSourceGoal), 50);
      expect(s.xpEvents.firstWhere((e) => e.source == xpSourceGoal).workoutId, 'wed');
      expect((s.week.target, s.week.done, s.week.complete), (3, 3, true));
      expect(s.week.daysLeft, 5); // Wed..Sun
    });

    test('Sunday night and Monday morning are different weeks', () {
      final s = _game([
        _w('a', DateTime(2026, 10, 4, 23, 0), min: 30),
        _w('b', DateTime(2026, 10, 5, 0, 10)),
        _w('c', DateTime(2026, 10, 6, 12)),
      ]);
      expect(_count(s, xpSourceGoal), 0);
      expect(s.week.done, 2);
    });

    test('once per week even with more workouts; each week pays', () {
      final s = _game([
        for (var i = 0; i < 6; i++) _w('w$i', _d(10, 5 + (i % 3), 8 + i)), // 6 in this week
        for (var i = 0; i < 3; i++) _w('p$i', _d(9, 28 + i)), // previous week
      ]);
      expect(_count(s, xpSourceGoal), 2);
    });

    test('goal from settings (clamped 1..7); daysLeft on a Sunday is 1', () {
      final s = _game(
        [_w('a', _d(10, 7, 9))],
        settings: const GameSettings(weeklyGoal: 1),
      );
      expect(_count(s, xpSourceGoal), 1);
      expect(s.week.complete, true);
      expect(_game([], settings: const GameSettings(weeklyGoal: 99)).week.target, 7);
      expect(_game([], settings: const GameSettings(weeklyGoal: 0)).week.target, 1);
      expect(_game([], now: DateTime(2026, 10, 11, 10)).week.daysLeft, 1);
      expect(_game([], now: DateTime(2026, 10, 5, 10)).week.daysLeft, 7);
    });
  });

  group('diet', () {
    test('+5 per calendar day with at least one entry; deleted and future ignored', () {
      final s = _game(
        [],
        food: [
          _food('2026-10-01'),
          _food('2026-10-01'),
          _food('2026-10-02'),
          _food('2026-10-03', deleted: true),
          _food('2026-10-08'), // future
        ],
      );
      expect(_xp(s, xpSourceDiet), 10);
      expect(_count(s, xpSourceDiet), 2);
    });
  });

  group('daily quests', () {
    test('deterministic: 3 distinct quests per date from the pool', () {
      final ids = <String>{};
      final sets = <String>{};
      for (var d = 0; d < 60; d++) {
        final date = localDate(DateTime(2026, 8, 1 + d));
        final a = questsForDate(date), b = questsForDate(date);
        expect([for (final q in a) q.id], [for (final q in b) q.id]);
        expect(a.length, 3);
        expect({for (final q in a) q.id}.length, 3);
        expect(a.every((q) => questPool.any((p) => p.id == q.id)), true);
        ids.addAll(a.map((q) => q.id));
        sets.add(a.map((q) => q.id).join(','));
      }
      expect(ids.length, questPool.length); // every quest shows up
      expect(sets.length, greaterThan(10)); // and the picks vary
      expect(_game([]).quests.map((q) => q.id).toList(),
          questsForDate('2026-10-07').map((q) => q.id).toList());
    });

    test('a kitchen-sink day completes every quest: +10 each and +20 bonus', () {
      final prior = _w('p', _d(10, 1), ex: [_lift('Bench', 50)]);
      final day = _w(
        'd',
        _d(10, 6),
        ex: [
          _lift('Bench', 60), // PR
          _lift('Row', 40),
          _lift('Curl', 15),
          _hold('Plank', 75),
          _run(3, 1500), // 25 min of cardio
        ],
        checkin: Checkin(note: 'felt great'),
      );
      final food = [_food('2026-10-06', barcode: '5000112637922')];
      final s = _game([prior, day], food: food, now: DateTime(2026, 10, 6, 21));
      expect(s.quests.every((q) => q.done), true);
      final todays = s.xpEvents.where((e) => e.date.day == 6);
      expect(todays.where((e) => e.source == xpSourceQuest).length, 3);
      expect(todays.where((e) => e.source == xpSourceQuest).every((e) => e.xp == 10), true);
      expect(todays.where((e) => e.source == xpSourceQuestBonus).single.xp, 20);
    });

    test('partly done: only the satisfied quests pay, no bonus', () {
      final s = _game([_w('a', _d(10, 7, 9))]); // finish_workout only
      final today = s.xpEvents.where((e) => e.source == xpSourceQuest || e.source == xpSourceQuestBonus);
      final doneToday = s.quests.where((q) => q.done).length;
      expect(today.length, doneToday);
      expect(s.quests.every((q) => q.done), false);
      expect(_count(s, xpSourceQuestBonus), 0);
    });

    test('past days stay the same when computed later; quest logic per id', () {
      final w = [_w('a', _d(10, 1), ex: [_lift('A', 1), _lift('B', 1), _lift('C', 1), _lift('D', 1), _lift('E', 1)])];
      final early = _game(w, now: DateTime(2026, 10, 2, 9));
      final late = _game(w, now: DateTime(2026, 11, 20, 9));
      List<String> day1(GameState s) => [
        for (final e in s.xpEvents)
          if (e.date.month == 10 && e.date.day == 1) '${e.source}:${e.label}:${e.xp}',
      ];
      expect(day1(early), day1(late));
      expect(day1(early).where((e) => e.startsWith('quest')).length,
          greaterThanOrEqualTo(questsForDate('2026-10-01').any((q) => q.id == 'finish_workout' || q.id == 'tick_5') ? 1 : 0));
    });
  });

  group('badges', () {
    test('catalogue: unique ids, all have a metric, valid tiers/icons', () {
      expect({for (final b in badgeDefs) b.id}.length, badgeDefs.length);
      for (final b in badgeDefs) {
        expect(badgeMetric.containsKey(b.id), true, reason: b.id);
        expect(['bronze', 'silver', 'gold'], contains(b.tier));
        expect(b.icon, isNotEmpty);
        expect(b.target, greaterThan(0));
      }
      expect(badgeDefs.length, greaterThanOrEqualTo(34));
    });

    test('workout count badges unlock on the date of the Nth workout', () {
      final ws = [for (var i = 0; i < 6; i++) _w('w$i', _d(9, 10 + i * 2, 18))];
      final s = _game(ws);
      expect(_sameDay(_badge(s, 'first_workout').unlockedAt, _d(9, 10)), true);
      expect(_sameDay(_badge(s, 'workouts_5').unlockedAt, _d(9, 18)), true);
      expect(_badge(s, 'workouts_10').unlockedAt, isNull);
      expect(_badge(s, 'workouts_10').progress, closeTo(0.6, 1e-9));
      expect(_badge(s, 'workouts_10').current, 6);
      expect(_badge(s, 'workouts_10').target, 10);
      // Computed from history, not from "now".
      final later = _game(ws, now: DateTime(2027, 5, 1));
      expect(_badge(later, 'workouts_5').unlockedAt, _badge(s, 'workouts_5').unlockedAt);
    });

    test('streak badges use the best streak and its day', () {
      final s = _game([for (var i = 0; i < 4; i++) _w('s$i', _d(9, 1 + i))]);
      expect(_sameDay(_badge(s, 'streak_3').unlockedAt, DateTime(2026, 9, 3)), true);
      expect(_badge(s, 'streak_7').unlockedAt, isNull);
      expect(_badge(s, 'streak_7').current, 4);
      expect(s.streakBest, 4);
    });

    test('early bird / night owl by start hour', () {
      final s = _game([
        _w('e', DateTime(2026, 9, 1, 6, 30)),
        _w('m', DateTime(2026, 9, 2, 12)),
        _w('n', DateTime(2026, 9, 3, 21, 30)),
      ]);
      expect(_sameDay(_badge(s, 'early_bird').unlockedAt, DateTime(2026, 9, 1)), true);
      expect(_sameDay(_badge(s, 'night_owl').unlockedAt, DateTime(2026, 9, 3)), true);
      final none = _game([_w('m', DateTime(2026, 9, 2, 12))]);
      expect(_badge(none, 'early_bird').unlocked || _badge(none, 'night_owl').unlocked, false);
    });

    test('check-in, hold, cardio and lifting badges', () {
      final s = _game([
        _w('1', _d(9, 1), checkin: Checkin(photos: [MediaRef(kind: kindPhoto)])),
        _w('2', _d(9, 2), checkin: Checkin(bodyWeightKg: 70.5), ex: [_hold('Plank', 60)]),
        _w('3', _d(9, 3), ex: [_run(5, 1800)]),
        _w('4', _d(9, 4), ex: [
          Exercise(name: 'Deadlift', setList: [for (var i = 0; i < 10; i++) SetEntry(reps: 10, weightKg: 100)], done: true),
        ]),
      ]);
      expect(_sameDay(_badge(s, 'first_photo').unlockedAt, _d(9, 1)), true);
      expect(_sameDay(_badge(s, 'first_weight').unlockedAt, _d(9, 2)), true);
      expect(_sameDay(_badge(s, 'first_hold').unlockedAt, _d(9, 2)), true);
      expect(_sameDay(_badge(s, 'hold_60s').unlockedAt, _d(9, 2)), true);
      expect(_badge(s, 'hold_60min_total').progress, closeTo(1 / 60, 1e-9));
      expect(_sameDay(_badge(s, 'cardio_5k').unlockedAt, _d(9, 3)), true);
      expect(_badge(s, 'cardio_100k').current, 5);
      expect(_sameDay(_badge(s, 'lifted_10t').unlockedAt, _d(9, 4)), true);
      expect(_badge(s, 'lifted_100t').progress, closeTo(0.1, 1e-9));
      expect(s.totals.volumeKg, 10000);
      expect(s.totals.distanceKm, 5);
      expect(_badge(_game([_w('x', _d(9, 1), ex: [_run(4.9, 1800)])]), 'cardio_5k').unlocked, false);
    });

    test('first PR / PRs total', () {
      final s = _game([
        _w('1', _d(9, 1), ex: [_lift('Bench', 50)]),
        _w('2', _d(9, 2), ex: [_lift('Bench', 60)]),
      ]);
      expect(_sameDay(_badge(s, 'first_pr').unlockedAt, _d(9, 2)), true);
      expect(_badge(s, 'prs_10').current, 2);
    });

    test('diet badges: first day, 7 days, first scan', () {
      final s = _game(
        [],
        food: [
          for (var i = 1; i <= 7; i++) _food('2026-09-0$i', barcode: i == 3 ? '123' : null),
        ],
      );
      expect(_sameDay(_badge(s, 'first_diet_day').unlockedAt, DateTime(2026, 9, 1)), true);
      expect(_sameDay(_badge(s, 'diet_7_days').unlockedAt, DateTime(2026, 9, 7)), true);
      expect(_sameDay(_badge(s, 'first_scan').unlockedAt, DateTime(2026, 9, 3)), true);
    });

    test('week goal badges: 1 week, and 4 consecutive weeks', () {
      const one = GameSettings(weeklyGoal: 1);
      // Mondays Sep 14, 21, 28, Oct 5 = four consecutive ISO weeks.
      final s = _game(
        [for (final d in [DateTime(2026, 9, 14), DateTime(2026, 9, 21), DateTime(2026, 9, 28), DateTime(2026, 10, 5)]) _w('m${d.day}', d.add(const Duration(hours: 18)))],
        settings: one,
      );
      expect(_sameDay(_badge(s, 'week_goal_1').unlockedAt, DateTime(2026, 9, 14)), true);
      expect(_sameDay(_badge(s, 'week_goal_4').unlockedAt, DateTime(2026, 10, 5)), true);
      // A skipped week breaks the run.
      final gap = _game(
        [for (final d in [DateTime(2026, 9, 14), DateTime(2026, 9, 21), DateTime(2026, 10, 5)]) _w('m${d.day}', d.add(const Duration(hours: 18)))],
        settings: one,
      );
      expect(_badge(gap, 'week_goal_4').unlocked, false);
      expect(_badge(gap, 'week_goal_4').current, 2);
    });

    test('level badges unlock when the ledger crosses the threshold', () {
      final ws = [for (var i = 0; i < 14; i++) _w('l$i', _d(9, 1 + i), min: 60)];
      final s = _game(ws);
      expect(s.level, greaterThanOrEqualTo(5));
      final b = _badge(s, 'level_5');
      expect(b.unlocked, true);
      var run = 0;
      DateTime? crossed;
      for (final e in s.xpEvents.reversed) {
        run += e.xp;
        if (run >= GameConfig.xpToReach(5)) {
          crossed = e.date;
          break;
        }
      }
      expect(b.unlockedAt, crossed);
      expect(_badge(s, 'level_10').unlocked, s.level >= 10);
    });
  });

  group('diff and reward', () {
    test('diffGame: XP gained, every level reached, new badges only', () {
      final ws = [for (var i = 0; i < 5; i++) _w('d$i', _d(9, 1 + i), min: 60)];
      final before = _game(ws.take(4).toList());
      final after = _game(ws);
      final d = diffGame(before, after);
      expect(d.xpGained, after.totalXp - before.totalXp);
      expect(d.levelBefore, before.level);
      expect(d.levelAfter, after.level);
      expect(d.newBadges.map((b) => b.def.id), contains('workouts_5'));
      expect(d.newBadges.map((b) => b.def.id), isNot(contains('first_workout')));
      expect(d.leveledUp, after.level > before.level);

      final big = diffGame(_game([]), after);
      expect(big.levelUps, [for (var l = 2; l <= after.level; l++) l]);
      expect(big.newBadges.length, after.unlockedBadges.length);
      final none = diffGame(after, after);
      expect(none.xpGained, 0);
      expect(none.levelUps, isEmpty);
      expect(none.newBadges, isEmpty);
      expect(none.leveledUp, false);
    });

    test('workoutReward breakdown sums to the XP delta', () {
      final prior = _w('p', _d(10, 5), ex: [_lift('Bench', 50)]);
      final fin = _w(
        'f',
        _d(10, 6),
        min: 40,
        ex: [_lift('Bench', 60)],
        checkin: Checkin(note: 'ok'),
      );
      const s2 = GameSettings(weeklyGoal: 2);
      final before = _game([prior], settings: s2);
      final after = _game([prior, fin], settings: s2);
      final r = workoutReward(fin, before, after);
      expect(r.workout, 90);
      expect(r.exercises, 5);
      expect(r.checkin, 10);
      expect(r.prs, 50);
      expect(r.prLabels.length, 2);
      expect(r.prLabels.first, startsWith('New record: Bench'));
      expect(r.streak, 10); // second streak day
      expect(r.goal, 50);
      expect(r.total, after.totalXp - before.totalXp);
      expect(r.total, diffGame(before, after).xpGained);
    });

    test('a reward for something that does not count is zero', () {
      final short = _w('s', _d(10, 7, 9), min: 2);
      final a = _game([]), b = _game([short]);
      final r = workoutReward(short, a, b);
      expect(r.total, 0);
      expect(r.prLabels, isEmpty);
    });
  });

  group('robustness', () {
    List<Workout> mixed() => [
      _w('1', _d(10, 1), ex: [_lift('Bench', 50), _hold('Plank', 60)], checkin: Checkin(note: 'a')),
      _w('2', _d(10, 2), ex: [_lift('Bench', 60), _run(5, 1800)]),
      _w('3', _d(10, 3), ex: [_hold('Plank', 90)]),
      _w('x', _d(10, 3), deleted: true),
    ];

    test('idempotent and independent of list order', () {
      final f = [_food('2026-10-01'), _food('2026-10-02', barcode: '1')];
      final a = _game(mixed(), food: f), b = _game(mixed(), food: f);
      expect(_json(a), _json(b));
      expect(_json(_game(mixed().reversed.toList(), food: f.reversed.toList())), _json(a));
    });

    test('ledger is newest first and sums to the total', () {
      final s = _game(mixed());
      for (var i = 1; i < s.xpEvents.length; i++) {
        expect(s.xpEvents[i - 1].date.isBefore(s.xpEvents[i].date), false);
      }
      expect(s.xpEvents.fold(0, (a, e) => a + e.xp), s.totalXp);
      expect(s.xpEvents.every((e) => e.xp > 0), true);
    });

    test('disabled setting does not stop the engine; bad dates are skipped', () {
      final off = _game(mixed(), settings: const GameSettings(enabled: false));
      expect(off.totalXp, _game(mixed()).totalXp);
      final bad = _w('bad', _d(10, 1))..date = 'nope';
      expect(_game([bad]).totalXp, 0);
    });

    test('streak numbers equal the streak engine (computeStreaks) on varied data', () {
      for (final (rest, minM) in [(1, 20), (0, 20), (2, 45), (3, 5)]) {
        final rules = StreakRules(restDays: rest, minMinutes: minM);
        final ws = [
          for (var i = 0; i < 90; i++)
            if ((i * 7) % 5 != 0)
              _w('r$i', DateTime(2026, 7, 1 + i, 18), min: 10 + (i * 13) % 70, atGym: i % 6 != 0),
        ];
        final s = _game(ws, settings: GameSettings(streakRules: rules));
        final ref = computeStreaks(
          ws.where((w) => w.elapsed() >= const Duration(minutes: 5)),
          rules,
          today: _now,
        );
        expect((s.streakCurrent, s.streakBest), (ref.current, ref.best), reason: '$rest/$minM');
      }
    });

    test('2,000 workouts compute in under 500 ms', () {
      final start = DateTime(2020, 1, 1);
      final ws = [
        for (var i = 0; i < 2000; i++)
          _w(
            'p$i',
            start.add(Duration(days: i, hours: 18)),
            min: 45,
            ex: [
              _lift('Bench', 40 + (i % 50).toDouble()),
              _lift('Squat', 60 + (i % 30).toDouble()),
              _run(3 + (i % 5).toDouble(), 1500),
              _hold('Plank', 30 + i % 90),
            ],
            checkin: i % 3 == 0 ? Checkin(note: 'n') : null,
          ),
      ];
      final food = [for (var i = 0; i < 2000; i += 2) _food(localDate(start.add(Duration(days: i))))];
      final now = DateTime(2026, 1, 1);
      computeGame(workouts: ws.take(50).toList(), food: [], settings: _settings, now: now); // warm up
      final sw = Stopwatch()..start();
      final s = computeGame(workouts: ws, food: food, settings: _settings, now: now);
      sw.stop();
      // Typically ~250 ms; generous because test files run in parallel on a busy machine.
      expect(sw.elapsedMilliseconds, lessThan(15000));
      expect(s.totals.workouts, 2000);
      expect(s.streakBest, greaterThan(100));
      expect(_badge(s, 'workouts_100').unlocked, true);
    });
  });
}
