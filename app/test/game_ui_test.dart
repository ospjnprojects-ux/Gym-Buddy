// Gamification UI (ADDENDUM K, v0.6.3): header, quests, achievements,
// celebration (engine widgets, unwired), record callouts, absence of the game UI.

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gymbuddy/db.dart' show Scope;
import 'package:gymbuddy/food_model.dart' show FoodEntry;
import 'package:gymbuddy/game/celebration.dart';
import 'package:gymbuddy/game/game_engine.dart';
import 'package:gymbuddy/game/game_service.dart';
import 'package:gymbuddy/game/game_widgets.dart';
import 'package:gymbuddy/home_shell.dart' show MoreScreen;
import 'package:gymbuddy/progress_screen.dart';
import 'package:gymbuddy/streaks.dart';
import 'package:gymbuddy/workout_model.dart';
import 'package:shared_preferences/shared_preferences.dart';

// 2026-10-07 is a Wednesday.
final _now = DateTime(2026, 10, 7, 12);

Workout _w(String id, DateTime start, {int min = 60, List<Exercise>? ex, Checkin? checkin}) {
  final end = start.add(Duration(minutes: min));
  return Workout(
    id: id,
    name: 'W $id',
    date: localDate(start),
    day: weekdays[start.weekday - 1],
    status: statusDone,
    startAt: start.toUtc().toIso8601String(),
    endAt: end.toUtc().toIso8601String(),
    exercises: ex,
    updatedAt: '2026-01-01T00:00:00Z',
    atGym: true,
    checkin: checkin,
  );
}

Exercise _lift(String name, double kg) =>
    Exercise(name: name, setList: [SetEntry(reps: 5, weightKg: kg)], done: true);

GameState _game(List<Workout> w) =>
    computeGame(workouts: w, food: const [], settings: const GameSettings(), now: _now);

final _w1 = _w('a', DateTime(2026, 10, 5, 18), ex: [_lift('Bench', 60)]);
final _w2 = _w(
  'b',
  DateTime(2026, 10, 7, 10),
  ex: [_lift('Bench', 62.5)],
  checkin: Checkin(bodyWeightKg: 80),
);

void _tall(WidgetTester tester) {
  tester.view.physicalSize = const Size(1080, 2600);
  tester.view.devicePixelRatio = 2.5;
  addTearDown(tester.view.reset);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    Game.instance.resetForTest();
  });

  group('recordsAgainst (live callouts)', () {
    test('beats earlier, ties and first attempts do not count', () {
      expect(recordsAgainst([_lift('Bench', 62.5)], [_w1]), contains('New record: Bench 62.5kg'));
      expect(recordsAgainst([_lift('Bench', 60)], [_w1]), isEmpty); // tie
      expect(recordsAgainst([_lift('Squat', 100)], [_w1]), isEmpty); // first attempt
      expect(recordsAgainst([_lift('Bench', 62.5)], [_w1], excludeId: 'a'), isEmpty);
      // Only workouts that started before the cut-off are "earlier".
      expect(
        recordsAgainst([_lift('Bench', 62.5)], [_w1], before: DateTime(2026, 10, 5, 12)),
        isEmpty,
      );
      // Same labels as the ledger awards.
      final after = _game([_w1, _w2]);
      expect(workoutReward(_w2, _game([_w1]), after).prLabels, contains('New record: Bench 62.5kg'));
    });
  });

  group('widgets', () {
    testWidgets('header renders level, XP, streak and weekly goal', (tester) async {
      final s = _game([_w1, _w2]);
      await tester.pumpWidget(MaterialApp(home: Scaffold(body: GameHeader(state: s))));
      await tester.pumpAndSettle();
      expect(find.text('Level ${s.level}'), findsOneWidget);
      expect(find.text('${s.level}'), findsOneWidget); // inside the ring
      expect(find.text('${s.xpIntoLevel} / ${s.xpForNextLevel} XP'), findsOneWidget);
      expect(find.text('${s.streakCurrent} days'), findsOneWidget);
      expect(find.text('${s.week.done}/${s.week.target} this week'), findsOneWidget);
      expect(s.week.done, 2);
    });

    testWidgets('quests card: ticks, count and XP', (tester) async {
      const quests = [
        Quest(id: 'finish_workout', title: 'Finish a workout', done: true, xp: 10),
        Quest(id: 'log_meal', title: 'Log a meal', done: false, xp: 10),
        Quest(id: 'tick_5', title: 'Tick 5 exercises', done: false, xp: 10),
      ];
      await tester.pumpWidget(
        const MaterialApp(home: Scaffold(body: DailyQuestsCard(quests: quests))),
      );
      expect(find.text('Daily quests'), findsOneWidget);
      expect(find.text('1/3'), findsOneWidget);
      expect(find.text('+10 XP'), findsNWidgets(3));
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('quest-finish_workout')),
          matching: find.byIcon(Icons.check_circle),
        ),
        findsOneWidget,
      );
      expect(find.byIcon(Icons.radio_button_unchecked), findsNWidgets(2));
    });

    testWidgets('achievements: unlocked vs locked, details with date / progress', (tester) async {
      _tall(tester);
      final s = _game([_w1]);
      await tester.pumpWidget(MaterialApp(home: AchievementsScreen(state: s)));
      await tester.pumpAndSettle();
      expect(find.text('${s.unlockedBadges.length} of ${s.badges.length} unlocked'), findsOneWidget);
      final first = find.byKey(const ValueKey('badge-first_workout'));
      final five = find.byKey(const ValueKey('badge-workouts_5'));
      expect(find.descendant(of: first, matching: find.byIcon(Icons.lock_outline)), findsNothing);
      expect(find.descendant(of: first, matching: find.byType(LinearProgressIndicator)), findsNothing);
      expect(find.descendant(of: five, matching: find.byIcon(Icons.lock_outline)), findsOneWidget);
      expect(find.descendant(of: five, matching: find.byType(LinearProgressIndicator)), findsOneWidget);

      await tester.tap(first);
      await tester.pumpAndSettle();
      expect(find.text('Unlocked on 2026-10-05'), findsOneWidget);
      await tester.tap(find.text('Close'));
      await tester.pumpAndSettle();

      await tester.tap(five);
      await tester.pumpAndSettle();
      expect(find.text('Finish 5 workouts'), findsOneWidget);
      expect(find.text('1 / 5'), findsOneWidget);
    });

    testWidgets('XP history lists the ledger grouped by day', (tester) async {
      final s = _game([_w1, _w2]);
      await tester.pumpWidget(MaterialApp(home: XpHistoryScreen(events: s.xpEvents)));
      expect(find.text('2026-10-07'), findsOneWidget);
      expect(find.textContaining('New record: Bench 62.5kg'), findsOneWidget);
    });

    testWidgets('celebration: breakdown, level, new badges; tap skips', (tester) async {
      _tall(tester);
      final before = _game([_w1]);
      final after = _game([_w1, _w2]);
      final diff = diffGame(before, after);
      final reward = workoutReward(_w2, before, after);
      expect(reward.total, after.totalXp - before.totalXp);
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => Scaffold(
              body: TextButton(
                onPressed: () => showCelebration(
                  context,
                  reward: reward,
                  diff: diff,
                  before: before,
                  after: after,
                  sound: false,
                ),
                child: const Text('go'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('go'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('Workout complete!'), findsOneWidget);
      // Skippable by a tap anywhere, mid-animation.
      await tester.tap(find.text('Workout complete!'));
      await tester.pumpAndSettle();
      expect(find.text('Workout complete!'), findsNothing);

      // Run it to the end and check the content.
      await tester.tap(find.text('go'));
      await tester.pump();
      await tester.pump(const Duration(seconds: 5));
      expect(find.text('+${reward.total} XP'), findsWidgets);
      expect(find.byKey(const ValueKey('reward-Workout')), findsOneWidget);
      expect(find.byKey(const ValueKey('reward-Check-in')), findsOneWidget);
      expect(find.byKey(const ValueKey('reward-Personal records')), findsOneWidget);
      expect(find.text('New record: Bench 62.5kg'), findsOneWidget);
      expect(find.byKey(const ValueKey('new-badge-first_pr')), findsOneWidget);
      expect(find.byKey(const ValueKey('new-badge-first_weight')), findsOneWidget);
      expect(find.byKey(const ValueKey('celebration-levelup')), diff.leveledUp ? findsOneWidget : findsNothing);
      expect(find.textContaining('Level ${after.level}'), findsWidgets);
      await tester.tap(find.byKey(const ValueKey('celebration-continue')));
      await tester.pumpAndSettle();
      expect(find.text('Workout complete!'), findsNothing);
    });

    testWidgets('record toast shows and hides by itself', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => Scaffold(
              body: TextButton(
                onPressed: () => showRecordToast(context, ['New record: Bench 62.5kg']),
                child: const Text('go'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('go'));
      await tester.pump(const Duration(milliseconds: 500));
      expect(find.text('New record: Bench 62.5kg'), findsOneWidget);
      await tester.pump(RecordToast.duration);
      await tester.pumpAndSettle();
      await tester.pump();
      expect(find.text('New record: Bench 62.5kg'), findsNothing);
    });
  });

  group('game UI absent (ADDENDUM M)', () {
    testWidgets('progress tab: flame + weekly ring only, no XP/quests/achievements', (tester) async {
      _tall(tester);
      final s = _game([_w1, _w2]);
      await tester.pumpWidget(
        MaterialApp(
          home: ProgressScreen(
            now: DateTime(2026, 10, 7, 12),
            loader: () async => ProgressData(sessions: [_w1], rules: const StreakRules(), gyms: 1),
            gameLoader: () async => s,
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('strip-streak')), findsOneWidget);
      expect(find.byKey(const ValueKey('strip-week')), findsOneWidget);
      expect(find.byKey(const ValueKey('strip-level')), findsNothing);
      for (final k in ['game-header', 'game-quests', 'game-section', 'open-achievements', 'open-xp-history']) {
        expect(find.byKey(ValueKey(k)), findsNothing, reason: k);
      }
      expect(find.textContaining('XP'), findsNothing);
      expect(find.text('Achievements'), findsNothing);
      expect(find.text('XP history'), findsNothing);
      expect(find.byKey(const ValueKey('streak-calendar')), findsOneWidget); // the rest stays
    });

    testWidgets('More has no Achievements entry', (tester) async {
      await tester.pumpWidget(const MaterialApp(home: MoreScreen()));
      expect(find.text('Achievements'), findsNothing);
      expect(find.text('Settings'), findsOneWidget);
    });
  });

  group('settings', () {
    test('weekly goal persists per user, clamped 1..7; the game is always on', () async {
      Scope.uid = 'u1';
      expect((await Game.instance.loadPrefs()).enabled, isTrue);
      expect(Game.instance.prefs.value.weeklyGoal, 3);
      await Game.instance.setWeeklyGoal(9);
      expect(Game.instance.prefs.value.weeklyGoal, 7);
      await Game.instance.setWeeklyGoal(0);
      expect(Game.instance.prefs.value.weeklyGoal, 1);
      await Game.instance.setWeeklyGoal(5);

      Game.instance.resetForTest(); // "restart"
      final p = await Game.instance.loadPrefs();
      expect((p.enabled, p.weeklyGoal), (true, 5));

      Scope.uid = 'u2'; // another user keeps the defaults
      final q = await Game.instance.loadPrefs();
      expect((q.enabled, q.weeklyGoal), (true, 3));
      Scope.uid = '';
    });

    test('state is cached until the data version changes', () async {
      var loads = 0;
      Game.instance.loader = () async {
        loads++;
        return (workouts: [_w1], food: <FoodEntry>[], rules: const StreakRules());
      };
      final a = await Game.instance.current(now: _now);
      final b = await Game.instance.current(now: _now);
      expect(identical(a, b), isTrue);
      expect(loads, 1);
      await Game.instance.setWeeklyGoal(1); // settings change -> recompute
      final c = await Game.instance.current(now: _now);
      expect(loads, 2);
      expect(c!.week.target, 1);
    });
  });
}
