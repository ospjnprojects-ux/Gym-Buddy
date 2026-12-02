/// ALL health-gem tuning lives in this file (ADDENDUM G1): the display name,
/// every amount and the reason labels. Pure Dart, no Flutter.
library;

/// What the currency is called on screen. The art is a PINK stone (a health
/// symbol); the user calls them rubies, so this ONE constant holds the
/// name and can be renamed without touching anything else.
const gemName = 'Rubies';

/// Reason codes stored in gem_ledger.reason.
const gemReasonWorkout = 'workout',
    gemReasonPhoto = 'photo',
    gemReasonPr = 'pr',
    gemReasonWeeklyGoal = 'weekly_goal',
    gemReasonStreak = 'streak',
    // ADDENDUM Q1 (food name check and quiz)
    gemReasonFoodCheck = 'food_check',
    gemReasonFoodQuiz = 'food_quiz';

class GemConfig {
  const GemConfig._();

  /// A finished session (done, at least [minWorkoutMinutes] long).
  static const int workout = 10;

  /// A check-in photo saved right after finishing (once per workout).
  static const int photo = 5;

  /// Each new personal record of the finished session...
  static const int pr = 3;

  /// ...at most this many per workout.
  static const int prMaxPerWorkout = 3;

  /// The workout that completes the weekly goal (once per ISO week).
  static const int weeklyGoal = 15;

  /// A day that counts for the streak (once per day).
  static const int streakDay = 2;

  /// Shorter sessions earn nothing (same rule as the game engine).
  static const int minWorkoutMinutes = 5;

  // ---- ADDENDUM Q1: food name check and quiz ----

  /// One ingredient name checked (once per ingredient, ever).
  static const int foodCheck = 1;

  /// At most this many name checks pay per day.
  static const int foodCheckMaxPerDay = 30;

  /// One correct quiz answer (once per question and day).
  static const int foodQuiz = 2;

  /// At most this many correct quiz answers pay per day.
  static const int foodQuizMaxPerDay = 20;
}

/// Short words for a ledger reason (unknown codes from a newer app: as is).
String gemReasonLabel(String reason) => switch (reason) {
  gemReasonWorkout => 'Session finished',
  gemReasonPhoto => 'Check-in photo',
  gemReasonPr => 'New personal record',
  gemReasonWeeklyGoal => 'Weekly goal reached',
  gemReasonStreak => 'Streak day',
  gemReasonFoodCheck => 'Food name checked',
  gemReasonFoodQuiz => 'Food quiz answer',
  _ => reason,
};

/// The 'how you earn' list of the Gems screen, in this order.
const gemEarnRules = <({String label, int amount, String note})>[
  (label: 'Finish a session', amount: GemConfig.workout, note: 'At least ${GemConfig.minWorkoutMinutes} minutes'),
  (label: 'Check-in photo', amount: GemConfig.photo, note: 'Right after you finish'),
  (label: 'New personal record', amount: GemConfig.pr, note: 'Up to ${GemConfig.prMaxPerWorkout} per session'),
  (label: 'Weekly goal reached', amount: GemConfig.weeklyGoal, note: 'Once a week'),
  (label: 'Streak day', amount: GemConfig.streakDay, note: 'Once a day'),
];

/// The food part of the 'how you earn' list (ADDENDUM Q1), kept apart from
/// [gemEarnRules] so the Gems screen shows it only when the UI adds it.
const foodEarnRules = <({String label, int amount, String note})>[
  (label: 'Check a food name', amount: GemConfig.foodCheck, note: 'Up to ${GemConfig.foodCheckMaxPerDay} a day'),
  (label: 'Right quiz answer', amount: GemConfig.foodQuiz, note: 'Up to ${GemConfig.foodQuizMaxPerDay} a day'),
];
