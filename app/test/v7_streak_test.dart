// Game engine: yoga holds (the streak rules tests live in streak_rules_test.dart).
import 'package:flutter_test/flutter_test.dart';
import 'package:gymbuddy/game/game_engine.dart';
import 'package:gymbuddy/workout_model.dart';

Workout _w(int offset, {int min = 30, bool gym = true, List<Exercise>? ex, String? id}) {
  final start = DateTime(2026, 9, 1 + offset, 18);
  return Workout(
    id: id ?? 'w$offset',
    name: 'W',
    date: localDate(start),
    day: weekdays[start.weekday - 1],
    status: statusDone,
    startAt: start.toUtc().toIso8601String(),
    endAt: start.add(Duration(minutes: min)).toUtc().toIso8601String(),
    exercises: ex,
    updatedAt: '2026-01-01T00:00:00Z',
    atGym: gym,
  );
}

void main() {
  group('game engine: yoga holds', () {
    Exercise pose(String name, int target, int? actual, {bool done = true}) => Exercise(
      name: name,
      type: typeYoga,
      yoga: YogaBlock(
        poses: [YogaPose(names: {'en': name}, holdS: target)],
        results: actual == null
            ? null
            : [
                [actual],
              ],
      ),
      done: done,
    );

    GameState g(List<Workout> w) =>
        computeGame(workouts: w, food: const [], settings: const GameSettings(), now: DateTime(2026, 10, 14, 12));

    test('first_hold, hold_60s and hold_60min_total read yoga actual_s', () {
      final s = g([_w(1, ex: [pose('Vrksasana', 90, 45)])]);
      expect(s.badges.firstWhere((b) => b.def.id == 'first_hold').unlocked, isTrue);
      expect(s.badges.firstWhere((b) => b.def.id == 'hold_60s').unlocked, isFalse);
      final s2 = g([_w(1, ex: [pose('Plank', 90, 75)])]);
      expect(s2.badges.firstWhere((b) => b.def.id == 'hold_60s').unlocked, isTrue);
      final tot = g([
        _w(1, ex: [pose('A', 1800, 1800)]),
        _w(2, ex: [pose('B', 1800, 1800)]),
      ]);
      expect(tot.badges.firstWhere((b) => b.def.id == 'hold_60min_total').unlocked, isTrue);
      final none = g([_w(1, ex: [pose('A', 60, null)])]);
      expect(none.badges.firstWhere((b) => b.def.id == 'first_hold').unlocked, isFalse);
    });

    test('legacy timed JSON counts exactly like a yoga pose', () {
      final legacy = Exercise.fromJson({
        'id': 'l',
        'name': 'Plank',
        'type': 'timed',
        'done': true,
        'timed': {
          'sets': [
            {'target_s': 120, 'actual_s': 100},
          ],
        },
      });
      final s = g([_w(1, ex: [legacy])]);
      expect(s.badges.firstWhere((b) => b.def.id == 'hold_60s').unlocked, isTrue);
      final a = g([_w(1, ex: [pose('Plank', 120, 100)])]);
      expect(s.totalXp, a.totalXp);
    });

    test('multi-pose blocks: every held cell counts as a hold, per-pose records', () {
      Exercise block(int a, int b) => Exercise(
        name: 'Block',
        type: typeYoga,
        yoga: YogaBlock(
          poses: [
            YogaPose(names: {'en': 'Tadasana'}, holdS: 90),
            YogaPose(names: {'en': 'Bhujangasana'}, holdS: 90),
          ],
          sets: 2,
          results: [
            [a, b],
            [a, null],
          ],
        ),
        done: true,
      );
      final s = g([_w(1, ex: [block(70, 30)]), _w(3, ex: [block(80, 30)])]);
      expect(s.badges.firstWhere((b) => b.def.id == 'hold_60s').unlocked, isTrue);
      // Only Tadasana improved (70 -> 80); Bhujangasana tied (30 = 30).
      expect(s.xpEvents.where((e) => e.source == xpSourcePr).length, 1);
    });

    test('a yoga SESSION (top-level block) counts holds and records too', () {
      Workout session(int offset, int held) => _w(offset)
        ..kind = kindYoga
        ..yoga = YogaBlock(
          poses: [YogaPose(names: {'en': 'Savasana'}, holdS: 600)],
          results: [
            [held],
          ],
        );
      final s = g([session(1, 300), session(2, 400)]);
      expect(s.badges.firstWhere((b) => b.def.id == 'hold_60s').unlocked, isTrue);
      expect(s.xpEvents.where((e) => e.source == xpSourcePr).length, 1);
    });

    test('yoga pose records: longer hold of the same pose is a PR, a tie is not', () {
      final s = g([
        _w(1, ex: [pose('Plank', 120, 60)]),
        _w(2, ex: [pose('Plank', 120, 90)]),
        _w(3, ex: [pose('Plank', 120, 90)]),
      ]);
      expect(s.xpEvents.where((e) => e.source == xpSourcePr).length, 1);
    });
  });
}
