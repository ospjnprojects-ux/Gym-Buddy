/// Gamification data types (ADDENDUM K). Pure Dart, no Flutter.
library;

import '../streaks.dart' show StreakRules;

class GameSettings {
  const GameSettings({
    this.enabled = true,
    this.weeklyGoal = 3,
    this.streakRules = const StreakRules(),
  });

  /// UI switch only; the engine computes either way.
  final bool enabled;

  /// Workouts per ISO week (clamped 1..7 by the engine).
  final int weeklyGoal;
  final StreakRules streakRules;
}

class QuestDef {
  const QuestDef(this.id, this.title);
  final String id, title;
}

class Quest {
  const Quest({required this.id, required this.title, required this.done, required this.xp});
  final String id, title;
  final bool done;
  final int xp;
}

class BadgeDef {
  const BadgeDef(this.id, this.title, this.description, this.icon, this.tier, this.target);
  final String id, title, description;

  /// Material icon name, e.g. "fitness_center".
  final String icon;

  /// bronze | silver | gold
  final String tier;
  final double target;
}

class BadgeStatus {
  const BadgeStatus({
    required this.def,
    required this.unlockedAt,
    required this.progress,
    required this.current,
    required this.target,
  });
  final BadgeDef def;

  /// Date of the data event that satisfied it (null while locked).
  final DateTime? unlockedAt;

  /// 0..1
  final double progress;
  final double current, target;
  bool get unlocked => unlockedAt != null;
}

class XpEvent {
  XpEvent({
    required DateTime date,
    required this.source,
    required this.label,
    required this.xp,
    this.workoutId,
  }) : epochMs = date.millisecondsSinceEpoch;

  /// The engine's fast path (no DateTime built per event).
  const XpEvent.atMs(
    this.epochMs, {
    required this.source,
    required this.label,
    required this.xp,
    this.workoutId,
  });

  /// The instant, in milliseconds since the epoch.
  final int epochMs;

  /// The instant as a (local) DateTime; built on access.
  DateTime get date => DateTime.fromMillisecondsSinceEpoch(epochMs);

  /// One of the xpSource* constants.
  final String source;
  final String label;
  final int xp;
  final String? workoutId;
}

const xpSourceWorkout = 'workout',
    xpSourceExercises = 'exercises',
    xpSourceCheckin = 'checkin',
    xpSourcePr = 'pr',
    xpSourceStreak = 'streak',
    xpSourceDiet = 'diet',
    xpSourceGoal = 'weekly_goal',
    xpSourceQuest = 'quest',
    xpSourceQuestBonus = 'quest_bonus';

class WeekProgress {
  const WeekProgress({
    required this.target,
    required this.done,
    required this.complete,
    required this.daysLeft,
  });
  final int target, done;
  final bool complete;

  /// Days left in this ISO week including today (Mon 7 .. Sun 1).
  final int daysLeft;
}

class GameTotals {
  const GameTotals({
    required this.workouts,
    required this.hours,
    required this.volumeKg,
    required this.distanceKm,
    required this.prs,
  });
  final int workouts, prs;
  final double hours, volumeKg, distanceKm;
}

class GameState {
  const GameState({
    required this.totalXp,
    required this.level,
    required this.xpIntoLevel,
    required this.xpForNextLevel,
    required this.levelProgress,
    required this.streakCurrent,
    required this.streakBest,
    required this.flameAlive,
    required this.week,
    required this.quests,
    required this.badges,
    required this.xpEvents,
    required this.totals,
  });
  final int totalXp, level;

  /// XP gained inside the current level, and the size of that level
  /// ("420 / 700 XP").
  final int xpIntoLevel, xpForNextLevel;
  final double levelProgress; // 0..1
  final int streakCurrent, streakBest;
  final bool flameAlive;
  final WeekProgress week;

  /// Today's quests.
  final List<Quest> quests;
  final List<BadgeStatus> badges;

  /// Full ledger, newest first.
  final List<XpEvent> xpEvents;
  final GameTotals totals;

  List<BadgeStatus> get unlockedBadges => [
    for (final b in badges)
      if (b.unlocked) b,
  ];

  /// Stable, comparable form (tests, debugging).
  Map<String, dynamic> toJson() => {
    'totalXp': totalXp,
    'level': level,
    'xpIntoLevel': xpIntoLevel,
    'xpForNextLevel': xpForNextLevel,
    'levelProgress': levelProgress,
    'streakCurrent': streakCurrent,
    'streakBest': streakBest,
    'flameAlive': flameAlive,
    'week': [week.target, week.done, week.complete, week.daysLeft],
    'quests': [
      for (final q in quests) [q.id, q.done, q.xp],
    ],
    'badges': [
      for (final b in badges) [b.def.id, b.unlockedAt?.toIso8601String(), b.progress, b.current],
    ],
    'xpEvents': [
      for (final e in xpEvents) [e.date.toIso8601String(), e.source, e.label, e.xp, e.workoutId],
    ],
    'totals': [totals.workouts, totals.hours, totals.volumeKg, totals.distanceKm, totals.prs],
  };
}

class GameDiff {
  const GameDiff({
    required this.xpGained,
    required this.levelBefore,
    required this.levelAfter,
    required this.levelUps,
    required this.newBadges,
  });
  final int xpGained, levelBefore, levelAfter;

  /// Every level reached (e.g. [3, 4]); empty if none.
  final List<int> levelUps;

  /// Unlocked in `after`, not in `before`.
  final List<BadgeStatus> newBadges;
  bool get leveledUp => levelAfter > levelBefore;
}

/// Where the XP of one finished workout came from. [total] is exactly
/// after.totalXp - before.totalXp (per-source ledger deltas, so a quest
/// completed by the workout shows up under [quests], etc.).
class XpBreakdown {
  const XpBreakdown({
    required this.workout,
    required this.exercises,
    required this.checkin,
    required this.prs,
    required this.streak,
    required this.goal,
    required this.quests,
    required this.diet,
    required this.prLabels,
  });
  final int workout, exercises, checkin, prs, streak, goal, quests, diet;

  /// New records set by this workout (empty if none).
  final List<String> prLabels;

  int get total => workout + exercises + checkin + prs + streak + goal + quests + diet;
}
