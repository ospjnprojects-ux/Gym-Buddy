/// Strength and cardio presets (ADDENDUM L): const data with short how-to
/// notes. Yoga lives in yoga_presets.dart.
library;

import '../workout_model.dart';

class ExercisePreset {
  const ExercisePreset(
    this.name,
    this.category,
    this.equipment,
    this.description, {
    this.reps = 10,
    this.sets = 3,
    this.activity,
  });

  final String name;

  /// weight_training | bodyweight | cardio
  final String category;
  final String equipment;

  /// Short how-to.
  final String description;
  final int reps, sets;

  /// Cardio activity ("Running" ...); null for strength.
  final String? activity;

  bool get isCardio => category == 'cardio';

  /// A fresh item for a session / workout (own id, nothing done).
  Exercise toExercise() => isCardio
      ? Exercise(
          name: name,
          type: typeCardio,
          category: 'cardio',
          description: description,
          cardio: Cardio(activity: activity ?? 'Other'),
        )
      : Exercise(
          name: name,
          category: category,
          equipment: equipment,
          description: description,
          reps: reps,
          sets: sets,
        );
}

const exercisePresets = <ExercisePreset>[
  ExercisePreset(
    'Bench Press',
    'weight_training',
    'Barbell',
    'Lie flat, feet planted. Lower the bar to mid chest, elbows about 45 degrees, press up without bouncing.',
    reps: 8,
  ),
  ExercisePreset(
    'Incline Dumbbell Press',
    'weight_training',
    'Dumbbell',
    'Bench at 30 degrees. Press the dumbbells up and slightly together, lower slowly to chest level.',
  ),
  ExercisePreset(
    'Chest Fly',
    'weight_training',
    'Cable',
    'Soft elbows, arc the handles together in front of the chest, squeeze, return with control.',
    reps: 12,
  ),
  ExercisePreset(
    'Push-up',
    'bodyweight',
    'Bodyweight',
    'Hands under shoulders, body in one line. Lower the chest to the floor, push back up.',
    reps: 15,
  ),
  ExercisePreset(
    'Overhead Press',
    'weight_training',
    'Barbell',
    'Bar at collarbone, squeeze glutes, press straight overhead and lock out, head through at the top.',
    reps: 8,
  ),
  ExercisePreset(
    'Lateral Raise',
    'weight_training',
    'Dumbbell',
    'Slight bend in the elbows, raise the arms to shoulder height, lead with the elbows, lower slowly.',
    reps: 12,
  ),
  ExercisePreset(
    'Face Pull',
    'weight_training',
    'Cable',
    'Rope at head height. Pull to the face, elbows high, squeeze the rear shoulders.',
    reps: 15,
  ),
  ExercisePreset(
    'Pull-up',
    'bodyweight',
    'Bodyweight',
    'Hang with an overhand grip, pull the chest to the bar, lower to a full hang.',
    reps: 6,
  ),
  ExercisePreset(
    'Lat Pulldown',
    'weight_training',
    'Machine',
    'Pull the bar to the upper chest, shoulders down and back, control the way up.',
  ),
  ExercisePreset(
    'Barbell Row',
    'weight_training',
    'Barbell',
    'Hinge to about 45 degrees, flat back. Row the bar to the lower ribs, lower under control.',
    reps: 8,
  ),
  ExercisePreset(
    'Seated Cable Row',
    'weight_training',
    'Cable',
    'Sit tall, pull the handle to the belly, squeeze the shoulder blades, return slowly.',
  ),
  ExercisePreset(
    'Deadlift',
    'weight_training',
    'Barbell',
    'Bar over mid-foot, flat back. Push the floor away, lock hips and knees together, lower along the legs.',
    reps: 5,
  ),
  ExercisePreset(
    'Romanian Deadlift',
    'weight_training',
    'Barbell',
    'Soft knees, push the hips back with a flat back until the hamstrings stretch, then drive hips forward.',
    reps: 8,
  ),
  ExercisePreset(
    'Back Squat',
    'weight_training',
    'Barbell',
    'Bar on the upper back. Sit down between the hips to at least parallel, knees track the toes, stand up.',
    reps: 6,
  ),
  ExercisePreset(
    'Front Squat',
    'weight_training',
    'Barbell',
    'Bar on the front shoulders, elbows high. Squat deep keeping the torso upright.',
    reps: 6,
  ),
  ExercisePreset(
    'Goblet Squat',
    'weight_training',
    'Dumbbell',
    'Hold one dumbbell at the chest, squat deep with an upright torso, drive up through the heels.',
    reps: 12,
  ),
  ExercisePreset(
    'Leg Press',
    'weight_training',
    'Machine',
    'Feet shoulder width, lower until the knees reach about 90 degrees, press without locking the knees.',
    reps: 12,
  ),
  ExercisePreset(
    'Walking Lunge',
    'weight_training',
    'Dumbbell',
    'Long step forward, lower the back knee toward the floor, push through the front heel into the next step.',
    reps: 12,
  ),
  ExercisePreset(
    'Bulgarian Split Squat',
    'weight_training',
    'Dumbbell',
    'Rear foot on a bench. Lower straight down on the front leg, drive up through the heel.',
  ),
  ExercisePreset(
    'Leg Curl',
    'weight_training',
    'Machine',
    'Curl the pad toward the glutes, pause, lower slowly.',
    reps: 12,
  ),
  ExercisePreset(
    'Leg Extension',
    'weight_training',
    'Machine',
    'Extend the knees until straight, squeeze the quads, lower under control.',
    reps: 12,
  ),
  ExercisePreset(
    'Calf Raise',
    'weight_training',
    'Machine',
    'Rise as high as possible on the toes, pause at the top, lower to a full stretch.',
    reps: 15,
  ),
  ExercisePreset(
    'Hip Thrust',
    'weight_training',
    'Barbell',
    'Upper back on a bench, drive the hips up until the body is flat, squeeze the glutes, lower.',
  ),
  ExercisePreset(
    'Biceps Curl',
    'weight_training',
    'Dumbbell',
    'Elbows by the sides, curl up and slightly turn the palms up, lower slowly.',
    reps: 12,
  ),
  ExercisePreset(
    'Hammer Curl',
    'weight_training',
    'Dumbbell',
    'Neutral grip (thumbs up), curl without swinging, lower under control.',
    reps: 12,
  ),
  ExercisePreset(
    'Triceps Pushdown',
    'weight_training',
    'Cable',
    'Elbows pinned to the sides, push the bar down to full extension, return slowly.',
    reps: 12,
  ),
  ExercisePreset(
    'Skull Crusher',
    'weight_training',
    'Barbell',
    'Lying down, lower the bar toward the forehead by bending only the elbows, extend back up.',
  ),
  ExercisePreset(
    'Dips',
    'bodyweight',
    'Bodyweight',
    'Lower until the upper arms are parallel to the floor, press back up, shoulders away from the ears.',
    reps: 8,
  ),
  ExercisePreset(
    'Crunch',
    'bodyweight',
    'Bodyweight',
    'Knees bent, curl the ribs toward the pelvis, lower slowly. Do not pull on the neck.',
    reps: 20,
  ),
  ExercisePreset(
    'Hanging Leg Raise',
    'bodyweight',
    'Bodyweight',
    'Hang from a bar, raise straight legs to hip height without swinging, lower slowly.',
  ),
  ExercisePreset(
    'Russian Twist',
    'bodyweight',
    'Bodyweight',
    'Lean back with feet up, rotate the torso side to side touching the floor beside the hips.',
    reps: 20,
  ),
  ExercisePreset(
    'Burpee',
    'bodyweight',
    'Bodyweight',
    'Squat, jump the feet back, push-up, jump the feet in and leap up with the arms overhead.',
  ),
  ExercisePreset(
    'Kettlebell Swing',
    'weight_training',
    'Kettlebell',
    'Hinge, snap the hips forward and let the bell float to chest height, hinge back.',
    reps: 15,
  ),
  ExercisePreset(
    'Running',
    'cardio',
    'Bodyweight',
    'Easy pace you can talk at, relaxed shoulders, land under the hips.',
    activity: 'Running',
  ),
  ExercisePreset(
    'Cycling',
    'cardio',
    'Machine',
    'Saddle at hip height, steady cadence of 80 to 100 rpm.',
    activity: 'Cycling',
  ),
  ExercisePreset(
    'Brisk Walk',
    'cardio',
    'Bodyweight',
    'Tall posture, swing the arms, a pace that raises your breathing.',
    activity: 'Walking',
  ),
  ExercisePreset(
    'Rowing Machine',
    'cardio',
    'Machine',
    'Legs, then back, then arms on the drive; arms, back, legs on the return.',
    activity: 'Rowing',
  ),
  ExercisePreset(
    'Elliptical',
    'cardio',
    'Machine',
    'Stand tall, push and pull the handles in rhythm, keep the heels down.',
    activity: 'Elliptical',
  ),
  ExercisePreset(
    'Swimming',
    'cardio',
    'Bodyweight',
    'Smooth strokes, breathe out under water, count laps rather than minutes.',
    activity: 'Swimming',
  ),
  ExercisePreset(
    'Stair Climber',
    'cardio',
    'Machine',
    'Light hands on the rails, full steps, upright torso.',
    activity: 'Stair climber',
  ),
  ExercisePreset(
    'Jump Rope',
    'cardio',
    'Bodyweight',
    'Small hops on the balls of the feet, wrists turn the rope, stay relaxed.',
    activity: 'Other',
  ),
];

/// Presets whose name or equipment contains [query] (case-insensitive).
List<ExercisePreset> searchExercisePresets(String query) {
  final q = query.trim().toLowerCase();
  if (q.isEmpty) return exercisePresets;
  return [
    for (final p in exercisePresets)
      if (p.name.toLowerCase().contains(q) || p.equipment.toLowerCase().contains(q)) p,
  ];
}
