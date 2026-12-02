/// Everything the Progress tab draws, built in ONE pass from the local data
/// (ADDENDUM R). Pure Dart; [buildProgressModel] may run in a background
/// isolate for big histories ([buildProgressModelAsync]).
library;

import 'dart:isolate';

import '../day_marks.dart';
import '../food_model.dart';
import '../reminders/gym_score.dart' show GymTimeReport;
import '../streaks.dart';
import '../workout_model.dart';
import 'body_data.dart';
import 'calendar_data.dart';
import 'exercise_data.dart';
import 'richness.dart';
import 'session_time_data.dart';

/// The raw local data of the Progress tab.
class ProgressData {
  const ProgressData({
    required this.sessions,
    this.rules = const StreakRules(),
    this.gyms = 0,
    this.marks = const [],
    this.food = const [],
    this.kcalGoal = 0,
    this.gymTime,
  });

  final List<Workout> sessions;
  final StreakRules rules;
  final int gyms;
  final List<DayMark> marks;
  final List<FoodEntry> food;

  /// Daily calorie goal (0 = none).
  final int kcalGoal;

  /// Gym-time deviation and score (0.11.0); null = the section is not shown.
  final GymTimeData? gymTime;

  static const empty = ProgressData(sessions: []);
}

/// What the Gym time card draws (0.11.0): the scored workouts plus the
/// target and the learned start for the markers.
class GymTimeData {
  const GymTimeData({required this.report, this.hasTarget = false, this.targetMinutes, this.learnedMinutes, this.learnedSamples = 0});

  final GymTimeReport report;

  /// Any target set (global or per weekday).
  final bool hasTarget;

  /// The target of today's weekday (else the global one), minutes since midnight.
  final int? targetMinutes;

  /// The learned usual start (minutes since midnight) and its sample count.
  final int? learnedMinutes;
  final int learnedSamples;

  int get count => report.entries.length;
}

class ProgressModel {
  const ProgressModel({
    required this.calendar,
    required this.sessions,
    required this.exercises,
    required this.weight,
    required this.photos,
    required this.nutritionWeek,
    required this.nutritionMonth,
    required this.kcalGoal,
    this.gymTime,
  });

  /// Null: no gym-time data source (the section stays hidden).
  final GymTimeData? gymTime;

  final StreakCalendarModel calendar;
  final List<SessionSeries> sessions;
  final List<ExerciseSeries> exercises;
  final List<WeightPoint> weight;
  final List<PhotoDay> photos;
  final List<NutritionDay> nutritionWeek, nutritionMonth;
  final int kcalGoal;

  List<NutritionDay> nutrition(NutritionRange r) => r == NutritionRange.week ? nutritionWeek : nutritionMonth;

  bool get hasNutrition => nutritionMonth.any((d) => d.count > 0);

  /// How much data each movable section has (0.9.2 data priority).
  Map<ProgressSection, int> get sectionCounts => {
    ProgressSection.sessionTime: sessions.fold(0, (a, s) => a + s.points.length),
    ProgressSection.bodyWeight: weight.length,
    ProgressSection.exercises: exercises.fold(0, (a, s) => a + s.points.length),
    ProgressSection.nutrition: nutritionMonth.where((d) => d.count > 0).length,
    ProgressSection.photos: photos.length,
    ProgressSection.gymTime: gymTime?.count ?? 0,
  };

  /// The sections, the richest first (the streak row is always on top).
  List<({ProgressSection section, double richness, int count})> get sections => rankSections(sectionCounts);
}

/// Sessions ranked by their number of workouts (most first; ties: the most
/// recently done first).
List<SessionSeries> rankSessions(List<SessionSeries> s) =>
    rankByData(s, (x) => x.points.length, tie: (x) => x.lastStart);

/// Exercises ranked by how many times they were done (ties: the most
/// recently done first).
List<ExerciseSeries> rankExercises(List<ExerciseSeries> s) =>
    rankByData(s, (x) => x.points.length, tie: (x) => x.lastDate);

ProgressModel buildProgressModel(ProgressData d, DateTime now) => ProgressModel(
  calendar: buildStreakCalendar(sessions: d.sessions, rules: d.rules, marks: d.marks, now: now),
  sessions: rankSessions(buildSessionSeries(d.sessions)),
  exercises: rankExercises(buildExerciseSeries(d.sessions)),
  weight: buildWeightSeries(d.sessions),
  photos: buildPhotoDays(d.sessions),
  nutritionWeek: buildNutrition(d.food, now: now, range: NutritionRange.week),
  nutritionMonth: buildNutrition(d.food, now: now, range: NutritionRange.month),
  kcalGoal: d.kcalGoal,
  gymTime: d.gymTime,
);

/// Histories above this size are built in a background isolate so the UI
/// thread keeps its frame budget.
const isolateThreshold = 400;

Future<ProgressModel> buildProgressModelAsync(ProgressData d, DateTime now) async {
  if (d.sessions.length + d.food.length < isolateThreshold) return buildProgressModel(d, now);
  try {
    return await Isolate.run(() => buildProgressModel(d, now));
  } catch (_) {
    return buildProgressModel(d, now); // e.g. a platform without isolates
  }
}
