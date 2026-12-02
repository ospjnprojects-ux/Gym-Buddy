/// ALL gamification tuning lives in this file: XP numbers, the level
/// formula, the daily quest pool and the badge catalogue (ADDENDUM K).
/// Pure Dart, no Flutter.
library;

import 'game_models.dart';

/// XP numbers and thresholds.
class GameConfig {
  const GameConfig._();

  // ---- Workout XP ----
  /// A done workout shorter than this earns nothing and counts nowhere.
  static const int minWorkoutMinutes = 5;
  static const int workoutBaseXp = 50;

  /// + minutes of the workout, capped here (so base is 50..140).
  static const int workoutMinutesCap = 90;
  static const int exerciseXp = 5; // per exercise/pose with done == true
  static const int exerciseXpCap = 20; // max per workout
  static const int checkinXp = 10; // once per workout with any check-in content
  static const int prXp = 25; // per new personal record (each metric)
  static const int streakBonusPerDay = 5; // x min(streakDays, streakBonusCap)
  static const int streakBonusCap = 10;

  // ---- Other XP ----
  static const int dietDayXp = 5; // per calendar day with >= 1 food entry
  static const int weeklyGoalXp = 50; // once per ISO week
  static const int questXp = 10; // per completed daily quest
  static const int questAllBonusXp = 20; // extra when all of the day's quests are done
  static const int questsPerDay = 3;

  // ---- Settings ----
  static const int defaultWeeklyGoal = 3;
  static const int minWeeklyGoal = 1, maxWeeklyGoal = 7;

  // ---- Levels ----
  /// XP needed to go from level [l] to l + 1: 100 + 50 * (l - 1).
  static int xpToAdvance(int l) => 100 + 50 * (l - 1);

  /// Total XP needed to REACH level [l] (level 1 = 0 XP):
  /// 100 * (l - 1) + 25 * (l - 1) * (l - 2).
  static int xpToReach(int l) => l <= 1 ? 0 : 100 * (l - 1) + 25 * (l - 1) * (l - 2);

  /// Level for [xp] (no maximum).
  static int levelFor(int xp) {
    var l = 1;
    while (xpToReach(l + 1) <= xp) {
      l++;
    }
    return l;
  }

  // ---- Timing badges ----
  static const int earlyBirdBeforeHour = 7; // start hour < 7
  static const int nightOwlFromHour = 21; // start hour >= 21
}

/// Daily quest pool. A quest is done when that day's data satisfies it
/// (see the checks in game_engine.dart). The three of a day are the first
/// three of a date-seeded shuffle of this list.
const List<QuestDef> questPool = [
  QuestDef('finish_workout', 'Finish a workout'),
  QuestDef('tick_5', 'Tick 5 exercises'),
  QuestDef('log_meal', 'Log a meal'),
  QuestDef('checkin', 'Add a check-in (photo, weight or note)'),
  QuestDef('hold_60', 'Hold a pose for 60 seconds'),
  QuestDef('cardio_20', 'Do 20 minutes of cardio'),
  QuestDef('beat_pr', 'Beat a personal record'),
  QuestDef('scan_barcode', 'Scan a barcode'),
];

/// Quest thresholds.
const int questTickTarget = 5, questHoldSeconds = 60, questCardioSeconds = 20 * 60;

/// Badge catalogue. The metric of each badge is in [badgeMetric]; its
/// target is the def's target. unlockedAt = date of the data event that
/// reached the target.
const List<BadgeDef> badgeDefs = [
  // workouts
  BadgeDef('first_workout', 'First Step', 'Finish your first workout', 'directions_run', 'bronze', 1),
  BadgeDef('workouts_5', 'Getting Going', 'Finish 5 workouts', 'fitness_center', 'bronze', 5),
  BadgeDef('workouts_10', 'Regular', 'Finish 10 workouts', 'fitness_center', 'bronze', 10),
  BadgeDef('workouts_25', 'Committed', 'Finish 25 workouts', 'fitness_center', 'silver', 25),
  BadgeDef('workouts_50', 'Dedicated', 'Finish 50 workouts', 'fitness_center', 'silver', 50),
  BadgeDef('workouts_100', 'Centurion', 'Finish 100 workouts', 'fitness_center', 'gold', 100),
  // streak (best streak, in streak days)
  BadgeDef('streak_3', 'On a Roll', 'Reach a 3 day streak', 'local_fire_department', 'bronze', 3),
  BadgeDef('streak_7', 'Week of Fire', 'Reach a 7 day streak', 'local_fire_department', 'silver', 7),
  BadgeDef('streak_14', 'Fortnight Flame', 'Reach a 14 day streak', 'local_fire_department', 'silver', 14),
  BadgeDef('streak_30', 'Unstoppable', 'Reach a 30 day streak', 'local_fire_department', 'gold', 30),
  BadgeDef('streak_100', 'Eternal Flame', 'Reach a 100 day streak', 'local_fire_department', 'gold', 100),
  // hours
  BadgeDef('hours_10', 'Ten Hours In', 'Train for 10 hours in total', 'schedule', 'bronze', 10),
  BadgeDef('hours_50', 'Fifty Hours In', 'Train for 50 hours in total', 'schedule', 'silver', 50),
  BadgeDef('hours_100', 'Hundred Hours In', 'Train for 100 hours in total', 'schedule', 'gold', 100),
  // strength
  BadgeDef('first_pr', 'Record Breaker', 'Set your first personal record', 'emoji_events', 'bronze', 1),
  BadgeDef('prs_10', 'Record Hunter', 'Set 10 personal records', 'emoji_events', 'silver', 10),
  BadgeDef('lifted_10t', 'Ten Tonnes', 'Lift 10 tonnes in total', 'scale', 'silver', 10000),
  BadgeDef('lifted_100t', 'Hundred Tonnes', 'Lift 100 tonnes in total', 'scale', 'gold', 100000),
  // cardio
  BadgeDef('cardio_5k', '5K Day', 'Cover 5 km in a single workout', 'directions_run', 'bronze', 5),
  BadgeDef('cardio_100k', '100 km Club', 'Cover 100 km of cardio in total', 'route', 'gold', 100),
  // poses / countdowns
  BadgeDef('first_hold', 'Steady', 'Complete your first yoga hold', 'self_improvement', 'bronze', 1),
  BadgeDef('hold_60s', 'Iron Core', 'Hold one pose for 60 seconds', 'self_improvement', 'silver', 60),
  BadgeDef('hold_60min_total', 'Zen Hour', 'Hold poses for 60 minutes in total', 'self_improvement', 'gold', 60),
  // check-in
  BadgeDef('first_photo', 'Say Cheese', 'Add your first check-in photo', 'photo_camera', 'bronze', 1),
  BadgeDef('first_weight', 'On the Scale', 'Log your body weight in a check-in', 'monitor_weight', 'bronze', 1),
  // diet
  BadgeDef('first_diet_day', 'Fuel Up', 'Log food on a day', 'restaurant', 'bronze', 1),
  BadgeDef('diet_7_days', 'Food Diary', 'Log food on 7 different days', 'restaurant', 'silver', 7),
  BadgeDef('first_scan', 'Scanner', 'Log a food by barcode', 'qr_code_scanner', 'bronze', 1),
  // timing
  BadgeDef('early_bird', 'Early Bird', 'Start a workout before 7:00', 'wb_twilight', 'bronze', 1),
  BadgeDef('night_owl', 'Night Owl', 'Start a workout after 21:00', 'bedtime', 'bronze', 1),
  // goals / levels
  BadgeDef('week_goal_1', 'Goal Getter', 'Reach your weekly goal', 'flag', 'bronze', 1),
  BadgeDef('week_goal_4', 'Month of Goals', 'Reach your weekly goal 4 weeks in a row', 'flag', 'gold', 4),
  BadgeDef('level_5', 'Level 5', 'Reach level 5', 'military_tech', 'silver', 5),
  BadgeDef('level_10', 'Level 10', 'Reach level 10', 'military_tech', 'gold', 10),
];

/// Badge id -> the engine metric whose value must reach the target.
/// Metrics (all non-decreasing): workouts, streakBest, hours, prs, volumeKg,
/// bestWorkoutKm, totalKm, holds (timed sets with a recorded time),
/// longestHoldS, holdMinutes, photos, weights, dietDays, scans, early,
/// night, goalWeeks, goalRun, level.
const Map<String, String> badgeMetric = {
  'first_workout': 'workouts',
  'workouts_5': 'workouts',
  'workouts_10': 'workouts',
  'workouts_25': 'workouts',
  'workouts_50': 'workouts',
  'workouts_100': 'workouts',
  'streak_3': 'streakBest',
  'streak_7': 'streakBest',
  'streak_14': 'streakBest',
  'streak_30': 'streakBest',
  'streak_100': 'streakBest',
  'hours_10': 'hours',
  'hours_50': 'hours',
  'hours_100': 'hours',
  'first_pr': 'prs',
  'prs_10': 'prs',
  'lifted_10t': 'volumeKg',
  'lifted_100t': 'volumeKg',
  'cardio_5k': 'bestWorkoutKm',
  'cardio_100k': 'totalKm',
  'first_hold': 'holds',
  'hold_60s': 'longestHoldS',
  'hold_60min_total': 'holdMinutes',
  'first_photo': 'photos',
  'first_weight': 'weights',
  'first_diet_day': 'dietDays',
  'diet_7_days': 'dietDays',
  'first_scan': 'scans',
  'early_bird': 'early',
  'night_owl': 'night',
  'week_goal_1': 'goalWeeks',
  'week_goal_4': 'goalRun',
  'level_5': 'level',
  'level_10': 'level',
};
