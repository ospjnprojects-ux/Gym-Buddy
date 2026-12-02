/// Built-in exercise LIBRARY entries (ADDENDUM O): ~130 exercises mapped to
/// muscles and a machine preset (so also to a machine kind). Never stored;
/// a user def can be created from one. Searched by [searchExerciseLibrary].
library;

import '../cardio.dart' show typeCardio, typeStrength;
import '../machine.dart' show MachineKind;
import 'machine_presets.dart';

class LibraryPreset {
  const LibraryPreset(
    this.name,
    this.type,
    this.machineKey,
    this.muscles, {
    this.aliases = const [],
    this.description = '',
  });

  final String name;

  /// "strength" | "cardio".
  final String type;

  /// [MachinePreset.key] of the usual equipment; null = none needed.
  final String? machineKey;
  final List<String> muscles;
  final List<String> aliases;
  final String description;

  bool get isCardio => type == typeCardio;

  /// Stable key for ids and lookups: lower-case name.
  String get key => name.toLowerCase();

  MachinePreset? get machine => machinePresetByKey(machineKey);

  /// The kind of equipment this exercise normally uses.
  MachineKind get machineKind => machine?.kind ?? MachineKind.none;
}

List<String> _m(String csv) => csv.split(',').map((s) => s.trim()).toList();

LibraryPreset _s(String name, String? machine, String muscles, [String aliases = '', String description = '']) =>
    LibraryPreset(name, typeStrength, machine, _m(muscles), aliases: aliases.isEmpty ? const [] : _m(aliases), description: description);

LibraryPreset _c(String name, String? machine, String muscles, [String aliases = '']) =>
    LibraryPreset(name, typeCardio, machine, _m(muscles), aliases: aliases.isEmpty ? const [] : _m(aliases));

final List<LibraryPreset> libraryPresets = [
  // ----------------------------------------------------------- barbell
  _s('Barbell Bench Press', 'barbell', 'chest_mid,chest_lower,triceps,delts_front', 'bench press,flat bench,bench'),
  _s('Incline Barbell Bench Press', 'barbell', 'chest_upper,delts_front,triceps', 'incline bench'),
  _s('Decline Barbell Bench Press', 'barbell', 'chest_lower,triceps', 'decline bench'),
  _s('Close-Grip Bench Press', 'barbell', 'triceps,chest_mid,delts_front', 'cgbp'),
  _s('Barbell Back Squat', 'barbell', 'quads,glutes,hamstrings,lower_back', 'squat,back squat'),
  _s('Barbell Front Squat', 'barbell', 'quads,glutes,abs', 'front squat'),
  _s('Deadlift', 'barbell', 'hamstrings,glutes,lower_back,traps,forearms', 'conventional deadlift,dead lift'),
  _s('Romanian Deadlift', 'barbell', 'hamstrings,glutes,lower_back', 'rdl,stiff leg deadlift'),
  _s('Sumo Deadlift', 'barbell', 'glutes,adductors,hamstrings,lower_back', 'sumo'),
  _s('Barbell Row', 'barbell', 'lats,rhomboids,traps,biceps,lower_back', 'bent over row,bent-over row'),
  _s('Pendlay Row', 'barbell', 'lats,rhomboids,traps,lower_back'),
  _s('Overhead Press', 'barbell', 'delts_front,delts_side,triceps', 'military press,shoulder press,ohp,standing press'),
  _s('Barbell Curl', 'barbell', 'biceps,forearms', 'bicep curl,biceps curl'),
  _s('Barbell Shrug', 'barbell', 'traps,forearms', 'shrugs'),
  _s('Barbell Hip Thrust', 'barbell', 'glutes,hamstrings', 'hip thrust,glute bridge barbell'),
  _s('Barbell Lunge', 'barbell', 'quads,glutes,hamstrings', 'walking lunge barbell'),
  _s('Good Morning', 'barbell', 'hamstrings,lower_back,glutes'),
  _s('Barbell Upright Row', 'barbell', 'delts_side,traps,biceps', 'upright row'),
  _s('Barbell Calf Raise', 'barbell', 'calves'),
  _s('Barbell Wrist Curl', 'barbell', 'forearms', 'wrist curl'),
  // --------------------------------------------------------- EZ bar
  _s('EZ-Bar Curl', 'ez_bar', 'biceps,forearms', 'ez curl,curl'),
  _s('Skull Crusher', 'ez_bar', 'triceps', 'lying triceps extension,french press'),
  _s('Reverse Curl', 'ez_bar', 'forearms,biceps', 'reverse grip curl'),
  _s('EZ-Bar Preacher Curl', 'ez_bar', 'biceps', 'preacher curl barbell'),
  // -------------------------------------------------------- dumbbells
  _s('Dumbbell Bench Press', 'dumbbells', 'chest_mid,chest_lower,triceps,delts_front', 'db bench,db press'),
  _s('Incline Dumbbell Press', 'dumbbells', 'chest_upper,delts_front,triceps', 'incline db press'),
  _s('Dumbbell Fly', 'dumbbells', 'chest_mid,chest_upper', 'chest fly,db fly,flyes'),
  _s('Dumbbell Shoulder Press', 'dumbbells', 'delts_front,delts_side,triceps', 'seated dumbbell press,db shoulder press'),
  _s('Arnold Press', 'dumbbells', 'delts_front,delts_side,triceps'),
  _s('Lateral Raise', 'dumbbells', 'delts_side', 'side raise,side lateral raise'),
  _s('Front Raise', 'dumbbells', 'delts_front'),
  _s('Rear Delt Fly', 'dumbbells', 'delts_rear,rhomboids,traps', 'reverse fly,bent over lateral raise'),
  _s('Dumbbell Curl', 'dumbbells', 'biceps,forearms', 'bicep curl,biceps curl,db curl'),
  _s('Hammer Curl', 'dumbbells', 'biceps,forearms', 'hammer'),
  _s('Concentration Curl', 'dumbbells', 'biceps'),
  _s('Incline Dumbbell Curl', 'dumbbells', 'biceps', 'incline curl'),
  _s('One-Arm Dumbbell Row', 'dumbbells', 'lats,rhomboids,biceps', 'dumbbell row,single arm row'),
  _s('Dumbbell Pullover', 'dumbbells', 'lats,chest_mid,triceps', 'pullover'),
  _s('Goblet Squat', 'dumbbells', 'quads,glutes,abs'),
  _s('Dumbbell Lunge', 'dumbbells', 'quads,glutes,hamstrings', 'lunges,walking lunge'),
  _s('Bulgarian Split Squat', 'dumbbells', 'quads,glutes,hamstrings', 'split squat,rear foot elevated split squat'),
  _s('Dumbbell Romanian Deadlift', 'dumbbells', 'hamstrings,glutes,lower_back', 'db rdl'),
  _s('Dumbbell Shrug', 'dumbbells', 'traps,forearms'),
  _s('Triceps Kickback', 'dumbbells', 'triceps', 'kickback'),
  _s('Overhead Triceps Extension', 'dumbbells', 'triceps', 'french press,dumbbell triceps extension'),
  _s('Dumbbell Step-Up', 'dumbbells', 'quads,glutes', 'step up'),
  _s("Farmer's Carry", 'dumbbells', 'forearms,traps,abs,full_body', 'farmers walk,farmer walk'),
  _s('Dumbbell Wrist Curl', 'dumbbells', 'forearms'),
  _s('Incline Dumbbell Fly', 'dumbbells', 'chest_upper,delts_front', 'incline fly'),
  _s('Dumbbell Hip Thrust', 'dumbbells', 'glutes,hamstrings'),
  _s('Dumbbell External Rotation', 'dumbbells', 'rotator_cuff,delts_rear', 'shoulder rotation'),
  // --------------------------------------------- kettlebell, trap bar, plate
  _s('Kettlebell Swing', 'kettlebells', 'glutes,hamstrings,lower_back,delts_front', 'kb swing'),
  _s('Turkish Get-Up', 'kettlebells', 'full_body,delts_front,abs,glutes', 'tgu'),
  _s('Kettlebell Goblet Squat', 'kettlebells', 'quads,glutes,abs'),
  _s('Kettlebell Clean and Press', 'kettlebells', 'full_body,delts_front,triceps,glutes', 'kb clean press'),
  _s('Trap Bar Deadlift', 'trap_bar', 'quads,glutes,hamstrings,traps,lower_back', 'hex bar deadlift'),
  _s('Trap Bar Shrug', 'trap_bar', 'traps,forearms'),
  _s('Plate Twist', 'plates', 'obliques,abs', 'weighted russian twist'),
  _s('Plate Front Raise', 'plates', 'delts_front,traps'),
  // ------------------------------------------------ chest / back machines
  _s('Machine Chest Press', 'chest_press', 'chest_mid,triceps,delts_front', 'chest press'),
  _s('Incline Machine Press', 'incline_press_machine', 'chest_upper,delts_front,triceps', 'incline chest press'),
  _s('Decline Machine Press', 'decline_press_machine', 'chest_lower,triceps', 'decline chest press'),
  _s('Pec Deck Fly', 'pec_deck', 'chest_mid,delts_front', 'pec fly,butterfly,machine fly,chest fly'),
  _s('Cable Crossover', 'cable_crossover', 'chest_mid,chest_lower,chest_upper', 'cable fly,high cable fly'),
  _s('Low Cable Fly', 'cable_crossover', 'chest_upper,delts_front', 'low to high fly'),
  _s('Lat Pulldown', 'lat_pulldown', 'lats,biceps,rhomboids', 'pulldown,wide grip pulldown'),
  _s('Close-Grip Lat Pulldown', 'lat_pulldown', 'lats,biceps', 'v-bar pulldown,narrow pulldown'),
  _s('Seated Cable Row', 'seated_row', 'lats,rhomboids,traps,biceps', 'cable row,low row,seated row'),
  _s('Chest-Supported Row', 'chest_supported_row', 'rhomboids,lats,delts_rear', 'machine row'),
  _s('T-Bar Row', 't_bar_row', 'lats,rhomboids,traps,lower_back'),
  _s('Plate-Loaded Row', 'low_row', 'lats,rhomboids,traps', 'hammer strength row'),
  _s('Assisted Pull-Up', 'assisted_pullup', 'lats,biceps,rhomboids', 'assisted chin up'),
  _s('Assisted Dip', 'assisted_pullup', 'triceps,chest_lower,delts_front'),
  _s('Back Extension', 'back_extension', 'lower_back,glutes,hamstrings', 'hyperextension,hyper'),
  _s('Reverse Hyperextension', 'reverse_hyper', 'lower_back,glutes,hamstrings', 'reverse hyper'),
  _s('Straight-Arm Pulldown', 'functional_trainer', 'lats,triceps', 'straight arm pushdown'),
  _s('Machine Pullover', 'pullover_machine', 'lats,chest_mid,triceps'),
  _s('Machine Shrug', 'shrug_machine', 'traps'),
  // ------------------------------------------------ shoulders and arms
  _s('Machine Shoulder Press', 'shoulder_press_machine', 'delts_front,delts_side,triceps', 'shoulder press machine'),
  _s('Machine Lateral Raise', 'lateral_raise_machine', 'delts_side', 'side raise machine'),
  _s('Reverse Pec Deck', 'rear_delt_machine', 'delts_rear,rhomboids,traps', 'rear delt machine,reverse fly machine'),
  _s('Face Pull', 'functional_trainer', 'delts_rear,rotator_cuff,traps', 'rope face pull'),
  _s('Cable Lateral Raise', 'functional_trainer', 'delts_side'),
  _s('Cable External Rotation', 'functional_trainer', 'rotator_cuff,delts_rear'),
  _s('Machine Preacher Curl', 'preacher_curl_machine', 'biceps', 'preacher curl'),
  _s('Machine Biceps Curl', 'biceps_curl_machine', 'biceps,forearms', 'bicep curl machine'),
  _s('Cable Biceps Curl', 'functional_trainer', 'biceps', 'cable curl'),
  _s('Machine Triceps Extension', 'triceps_extension_machine', 'triceps', 'triceps machine'),
  _s('Triceps Pushdown', 'triceps_pushdown', 'triceps', 'pushdown,tricep pushdown,pressdown'),
  _s('Rope Triceps Pushdown', 'triceps_pushdown', 'triceps', 'rope pushdown'),
  _s('Overhead Cable Triceps Extension', 'functional_trainer', 'triceps', 'cable overhead extension'),
  _s('Machine Dip', 'dip_machine', 'triceps,chest_lower,delts_front', 'seated dip'),
  _s('Neck Flexion', 'neck_machine', 'neck'),
  _s('Neck Extension', 'neck_machine', 'neck,traps'),
  // ----------------------------------------------------------------- legs
  _s('Leg Press', 'leg_press', 'quads,glutes,hamstrings', 'sled press,45 degree leg press'),
  _s('Hack Squat', 'hack_squat', 'quads,glutes', 'hack squat machine'),
  _s('Leg Extension', 'leg_extension', 'quads', 'quad extension'),
  _s('Seated Leg Curl', 'seated_leg_curl', 'hamstrings', 'hamstring curl'),
  _s('Lying Leg Curl', 'lying_leg_curl', 'hamstrings,calves', 'prone leg curl'),
  _s('Standing Leg Curl', 'standing_leg_curl', 'hamstrings'),
  _s('Hip Adductor', 'hip_adductor', 'adductors', 'inner thigh machine,adduction'),
  _s('Hip Abductor', 'hip_abductor', 'abductors,glutes', 'outer thigh machine,abduction'),
  _s('Glute Kickback Machine', 'glute_kickback_machine', 'glutes,hamstrings', 'kickback machine'),
  _s('Hip Thrust Machine', 'hip_thrust_machine', 'glutes,hamstrings', 'glute drive'),
  _s('Standing Calf Raise', 'standing_calf_raise', 'calves', 'calf raise'),
  _s('Seated Calf Raise', 'seated_calf_raise', 'calves', 'soleus raise'),
  _s('Smith Machine Squat', 'smith_machine', 'quads,glutes,hamstrings', 'smith squat'),
  _s('Smith Machine Bench Press', 'smith_machine', 'chest_mid,triceps,delts_front', 'smith bench'),
  _s('Smith Machine Shoulder Press', 'smith_machine', 'delts_front,delts_side,triceps'),
  _s('Cable Pull-Through', 'functional_trainer', 'glutes,hamstrings,lower_back'),
  _s('Cable Glute Kickback', 'functional_trainer', 'glutes', 'cable kickback'),
  _s('Hip Flexor Cable Raise', 'functional_trainer', 'hip_flexors,abs', 'cable knee raise'),
  _s('Multi-Hip Machine', 'multi_hip', 'glutes,abductors,adductors,hip_flexors'),
  // ------------------------------------------------------------- core
  _s('Ab Crunch Machine', 'ab_crunch_machine', 'abs', 'machine crunch'),
  _s('Torso Rotation Machine', 'torso_rotation', 'obliques,abs', 'rotary torso'),
  _s('Cable Crunch', 'functional_trainer', 'abs', 'kneeling cable crunch'),
  _s('Cable Woodchopper', 'functional_trainer', 'obliques,abs', 'wood chop,woodchop'),
  _s('Pallof Press', 'functional_trainer', 'obliques,abs'),
  _s('Hanging Leg Raise', 'pull_up_bar', 'abs,hip_flexors', 'leg raise'),
  _s('Hanging Knee Raise', 'captains_chair', 'abs,hip_flexors', "captain's chair,knee raise"),
  _s('Ab Wheel Rollout', 'ab_wheel', 'abs,lats,delts_front', 'ab rollout,rollout'),
  // ------------------------------------------------------- bodyweight
  _s('Push-Up', 'bodyweight', 'chest_mid,triceps,delts_front,abs', 'pushup,press up'),
  _s('Pull-Up', 'pull_up_bar', 'lats,biceps,rhomboids,forearms', 'pullup,wide pull up'),
  _s('Chin-Up', 'pull_up_bar', 'biceps,lats', 'chinup,underhand pull up'),
  _s('Dip', 'dip_station', 'triceps,chest_lower,delts_front', 'parallel bar dip,dips'),
  _s('Bench Dip', 'flat_bench', 'triceps,delts_front', 'triceps dip'),
  _s('Bodyweight Squat', 'bodyweight', 'quads,glutes,hamstrings', 'air squat'),
  _s('Jump Squat', 'bodyweight', 'quads,glutes,calves'),
  _s('Lunge', 'bodyweight', 'quads,glutes,hamstrings', 'walking lunge,bodyweight lunge'),
  _s('Wall Sit', 'bodyweight', 'quads,glutes'),
  _s('Glute Bridge', 'bodyweight', 'glutes,hamstrings', 'hip bridge'),
  _s('Plank', 'bodyweight', 'abs,obliques,delts_front,lower_back', 'front plank'),
  _s('Side Plank', 'bodyweight', 'obliques,abs,delts_side'),
  _s('Crunch', 'bodyweight', 'abs', 'sit-up crunch'),
  _s('Sit-Up', 'bodyweight', 'abs,hip_flexors', 'situp'),
  _s('Russian Twist', 'bodyweight', 'obliques,abs'),
  _s('Bicycle Crunch', 'bodyweight', 'abs,obliques'),
  _s('Mountain Climber', 'bodyweight', 'abs,hip_flexors,delts_front,quads'),
  _s('Dead Bug', 'bodyweight', 'abs,hip_flexors'),
  _s('Superman', 'bodyweight', 'lower_back,glutes'),
  _s('Burpee', 'bodyweight', 'full_body,chest_mid,quads'),
  _s('Pike Push-Up', 'bodyweight', 'delts_front,triceps,delts_side', 'pike pushup'),
  _s('Inverted Row', 'squat_rack', 'lats,rhomboids,biceps', 'australian pull up,body row'),
  _s('Bodyweight Calf Raise', 'bodyweight', 'calves', 'calf raise bodyweight'),
  _s('TRX Row', 'suspension_trainer', 'lats,rhomboids,biceps', 'suspension row'),
  _s('Band Pull-Apart', 'resistance_bands', 'delts_rear,rhomboids,traps', 'pull apart'),
  _s('Band Face Pull', 'resistance_bands', 'delts_rear,rotator_cuff,traps'),
  _s('Medicine Ball Slam', 'medicine_ball', 'full_body,abs,lats', 'ball slam'),
  // -------------------------------------------------------------- cardio
  _c('Running', 'treadmill', 'cardio,quads,calves,hamstrings', 'treadmill run,jog,jogging,run'),
  _c('Walking', 'treadmill', 'cardio,calves,quads', 'treadmill walk,walk'),
  _c('Incline Walk', 'treadmill', 'cardio,glutes,calves,hamstrings', 'incline treadmill,12-3-30'),
  _c('Cycling', 'stationary_bike', 'cardio,quads,glutes', 'stationary bike,exercise bike,bike'),
  _c('Upright Bike', 'upright_bike', 'cardio,quads,glutes'),
  _c('Recumbent Bike', 'recumbent_bike', 'cardio,quads,glutes'),
  _c('Spin Class', 'spin_bike', 'cardio,quads,glutes,calves', 'spinning,indoor cycling'),
  _c('Air Bike Intervals', 'air_bike', 'cardio,full_body', 'assault bike,fan bike'),
  _c('Elliptical', 'elliptical', 'cardio,quads,glutes', 'cross trainer,x-trainer'),
  _c('Rowing', 'rowing_machine', 'cardio,lats,quads,biceps', 'rower,erg,row machine'),
  _c('Stair climber', 'stair_climber', 'cardio,glutes,quads,calves', 'stairmaster,stair master,step mill'),
  _c('Ski Erg', 'ski_erg', 'cardio,lats,triceps,abs', 'skierg'),
  _c('Arc Trainer', 'arc_trainer', 'cardio,quads,glutes'),
  _c('Swimming', null, 'cardio,full_body,lats', 'swim,laps'),
  _c('Jump Rope', 'jump_rope', 'cardio,calves', 'skipping,rope'),
  _c('Outdoor Run', null, 'cardio,quads,calves', 'road run,trail run'),
  _c('Outdoor Walk', null, 'cardio,calves', 'hike,hiking,stroll'),
  _c('Outdoor Cycling', null, 'cardio,quads,glutes', 'road bike,mountain bike'),
  _c('HIIT', null, 'cardio,full_body', 'intervals,interval training'),
];

final Map<String, LibraryPreset> _byKey = {for (final p in libraryPresets) p.key: p};

/// The preset named [name] (case-insensitive), or null.
LibraryPreset? libraryPresetByName(String name) => _byKey[name.trim().toLowerCase()];
