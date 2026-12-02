/// Machine and equipment presets (ADDENDUM O): ~70 entries per kind / body
/// part, free-weight kits with sensible steps. Pure data (never stored until
/// a user adds one to a location with [MachinePreset.toMachine]).
library;

import '../machine.dart';
import '../muscles.dart';

/// Dumbbell kit: 1 kg steps up to 10 kg, then 2 kg steps up to 50 kg.
final List<double> dumbbellKg = [
  for (var i = 1; i <= 10; i++) i.toDouble(),
  for (var i = 12; i <= 50; i += 2) i.toDouble(),
];

/// Typical kettlebell sizes (kg).
const List<double> kettlebellKg = [4, 6, 8, 10, 12, 14, 16, 20, 24, 28, 32, 40, 48];

class MachinePreset {
  const MachinePreset(
    this.key,
    this.name,
    this.kind,
    this.muscles,
    this.description, {
    this.icon = 'fitness_center',
    this.stepKg = 5,
    this.type = WeightType.stack,
    this.minKg,
    this.maxKg,
    this.customKg,
    this.speedStep,
    this.inclineStep,
  });

  /// Stable id used by exercise presets.
  final String key;
  final String name;
  final MachineKind kind;
  final List<String> muscles;

  /// What it does.
  final String description;
  final String icon;
  final double stepKg;
  final WeightType type;
  final double? minKg, maxKg;
  final List<double>? customKg;
  final double? speedStep, inclineStep;

  /// A new machine at [locationId] with this preset's settings.
  Machine toMachine(String? locationId) => Machine(
    name: name,
    kind: kind,
    locationId: locationId,
    description: description,
    muscles: [...muscles],
    icon: icon,
    weight: MachineWeight(
      stepKg: stepKg,
      minKg: minKg,
      maxKg: maxKg,
      type: type,
      customKg: customKg == null ? null : [...customKg!],
    ),
    cardio: kind == MachineKind.cardio
        ? CardioSteps(speedStep: speedStep ?? 0.1, inclineStep: inclineStep ?? 0.5)
        : null,
  );

  /// Body part group keys this preset works.
  List<String> get groups => groupsOf(muscles);
}

MachinePreset _cardio(String key, String name, List<String> m, String d, String icon, {double speed = 0.1, double incline = 0.5}) =>
    MachinePreset(key, name, MachineKind.cardio, m, d, icon: icon, stepKg: 1, speedStep: speed, inclineStep: incline);

MachinePreset _body(
  String key,
  String name,
  List<String> m,
  String d, {
  double step = 5,
  WeightType type = WeightType.stack,
  double? min,
  double? max,
  String icon = 'fitness_center',
}) => MachinePreset(key, name, MachineKind.bodyMachine, m, d, stepKg: step, type: type, minKg: min, maxKg: max, icon: icon);

MachinePreset _free(
  String key,
  String name,
  List<String> m,
  String d, {
  double step = 2.5,
  WeightType type = WeightType.free,
  double? min,
  List<double>? custom,
  String icon = 'fitness_center',
}) => MachinePreset(key, name, MachineKind.freeWeights, m, d, stepKg: step, type: type, minKg: min, customKg: custom, icon: icon);

MachinePreset _none(String key, String name, List<String> m, String d, {String icon = 'accessibility_new'}) =>
    MachinePreset(key, name, MachineKind.none, m, d, stepKg: 2.5, type: WeightType.free, icon: icon);

/// All presets: cardio, body machines, free-weight kits, no-weight equipment.
final List<MachinePreset> machinePresets = [
  // ---------------------------------------------------------------- cardio
  _cardio('treadmill', 'Treadmill', ['cardio', 'quads', 'calves'], 'Belt for walking and running; set speed and incline.', 'directions_run', speed: 0.1, incline: 0.5),
  _cardio('stationary_bike', 'Stationary bike', ['cardio', 'quads', 'glutes'], 'Indoor bike with adjustable resistance.', 'directions_bike'),
  _cardio('upright_bike', 'Upright bike', ['cardio', 'quads', 'glutes'], 'Upright seated bike like a road bike.', 'directions_bike'),
  _cardio('recumbent_bike', 'Recumbent bike', ['cardio', 'quads', 'glutes'], 'Reclined seat with back support, easy on the back.', 'directions_bike'),
  _cardio('spin_bike', 'Spin bike', ['cardio', 'quads', 'glutes', 'calves'], 'Heavy flywheel bike for intervals.', 'directions_bike'),
  _cardio('air_bike', 'Air bike', ['cardio', 'full_body'], 'Fan bike with moving handles: arms and legs.', 'directions_bike'),
  _cardio('elliptical', 'Elliptical', ['cardio', 'quads', 'glutes'], 'Low impact gliding motion.', 'directions_run'),
  _cardio('rowing_machine', 'Rowing machine', ['cardio', 'lats', 'quads', 'biceps'], 'Full-body pull with a sliding seat.', 'rowing'),
  _cardio('stair_climber', 'Stair climber', ['cardio', 'glutes', 'quads', 'calves'], 'Rotating steps, stair climbing.', 'terrain'),
  _cardio('ski_erg', 'Ski erg', ['cardio', 'lats', 'triceps', 'abs'], 'Pull both handles down like skiing.', 'downhill_skiing'),
  _cardio('arc_trainer', 'Arc trainer', ['cardio', 'quads', 'glutes'], 'Low impact arc motion with adjustable incline.', 'directions_run'),
  _cardio('stepper', 'Mini stepper', ['cardio', 'calves', 'glutes'], 'Compact stepping machine.', 'terrain'),
  // --------------------------------------------------------- body machines
  _body('chest_press', 'Chest press machine', ['chest_mid', 'triceps', 'delts_front'], 'Seated press forward for the chest.'),
  _body('incline_press_machine', 'Incline chest press machine', ['chest_upper', 'delts_front', 'triceps'], 'Seated press at an upward angle for the upper chest.'),
  _body('decline_press_machine', 'Decline chest press machine', ['chest_lower', 'triceps'], 'Press at a downward angle for the lower chest.'),
  _body('pec_deck', 'Pec deck (chest fly)', ['chest_mid', 'delts_front'], 'Bring the arms together in front of the chest.', step: 5),
  _body('cable_crossover', 'Cable crossover', ['chest_mid', 'chest_lower', 'chest_upper'], 'Two high pulleys: pull the handles together.', step: 2.5),
  _body('lat_pulldown', 'Lat pulldown', ['lats', 'biceps', 'rhomboids'], 'Pull the bar down to the upper chest.'),
  _body('seated_row', 'Seated cable row', ['lats', 'rhomboids', 'traps', 'biceps'], 'Pull the handle to the stomach with a straight back.'),
  _body('chest_supported_row', 'Chest-supported row machine', ['rhomboids', 'lats', 'delts_rear'], 'Row with the chest on a pad, spares the lower back.'),
  _body('low_row', 'Plate-loaded low row', ['lats', 'rhomboids', 'traps'], 'Plate-loaded row with independent arms.', step: 5, type: WeightType.plateLoaded),
  _body('t_bar_row', 'T-bar row', ['lats', 'rhomboids', 'traps', 'lower_back'], 'Row a loaded bar pivoting from the floor.', step: 5, type: WeightType.plateLoaded),
  _body('assisted_pullup', 'Assisted pull-up / dip machine', ['lats', 'biceps', 'triceps', 'chest_lower'], 'Counterweight helps you; less weight = harder.', step: 5),
  _body('back_extension', 'Back extension bench', ['lower_back', 'glutes', 'hamstrings'], 'Hinge at the hips on a 45 degree bench.', step: 2.5, type: WeightType.free),
  _body('reverse_hyper', 'Reverse hyper', ['lower_back', 'glutes', 'hamstrings'], 'Swing the legs up behind you while lying on a pad.', step: 5, type: WeightType.plateLoaded),
  _body('rear_delt_machine', 'Rear delt machine (reverse pec deck)', ['delts_rear', 'rhomboids', 'traps'], 'Pull the arms back and out.'),
  _body('shoulder_press_machine', 'Shoulder press machine', ['delts_front', 'delts_side', 'triceps'], 'Seated overhead press.'),
  _body('lateral_raise_machine', 'Lateral raise machine', ['delts_side'], 'Raise the arms out to the sides against pads.', step: 2.5),
  _body('preacher_curl_machine', 'Preacher curl machine', ['biceps'], 'Curl with the arms supported on a slanted pad.', step: 2.5),
  _body('biceps_curl_machine', 'Biceps curl machine', ['biceps', 'forearms'], 'Seated machine curl.', step: 2.5),
  _body('triceps_extension_machine', 'Triceps extension machine', ['triceps'], 'Seated push down or overhead extension.', step: 2.5),
  _body('triceps_pushdown', 'Cable triceps pushdown station', ['triceps'], 'High pulley with a bar or rope; push down.', step: 2.5),
  _body('dip_machine', 'Dip machine', ['triceps', 'chest_lower', 'delts_front'], 'Seated dip with weight stack.'),
  _body('leg_press', 'Leg press', ['quads', 'glutes', 'hamstrings'], 'Push the platform away with your feet.', step: 5, type: WeightType.plateLoaded),
  _body('hack_squat', 'Hack squat machine', ['quads', 'glutes'], 'Back-supported squat on rails.', step: 5, type: WeightType.plateLoaded),
  _body('leg_extension', 'Leg extension', ['quads'], 'Straighten the knees against the pad.'),
  _body('seated_leg_curl', 'Seated leg curl', ['hamstrings'], 'Curl the pad down and back under the seat.'),
  _body('lying_leg_curl', 'Lying leg curl', ['hamstrings', 'calves'], 'Curl the pad towards the glutes lying face down.'),
  _body('standing_leg_curl', 'Standing leg curl', ['hamstrings'], 'Curl one leg back while standing.', step: 2.5),
  _body('hip_adductor', 'Hip adductor machine', ['adductors'], 'Squeeze the legs together (inner thigh).'),
  _body('hip_abductor', 'Hip abductor machine', ['abductors', 'glutes'], 'Press the legs apart (outer thigh).'),
  _body('multi_hip', 'Multi-hip machine', ['glutes', 'abductors', 'adductors', 'hip_flexors'], 'Standing hip movements in all directions.', step: 2.5),
  _body('glute_kickback_machine', 'Glute kickback machine', ['glutes', 'hamstrings'], 'Push one leg back and up.', step: 2.5),
  _body('hip_thrust_machine', 'Hip thrust machine', ['glutes', 'hamstrings'], 'Drive the hips up with a loaded belt or bar.', step: 5, type: WeightType.plateLoaded),
  _body('standing_calf_raise', 'Standing calf raise machine', ['calves'], 'Rise onto the toes with shoulder pads.', step: 5, type: WeightType.plateLoaded),
  _body('seated_calf_raise', 'Seated calf raise machine', ['calves'], 'Raise the heels with weight on the knees.'),
  _body('smith_machine', 'Smith machine', ['quads', 'glutes', 'chest_mid', 'delts_front'], 'Barbell on fixed vertical rails.', step: 2.5, type: WeightType.plateLoaded),
  _body('ab_crunch_machine', 'Ab crunch machine', ['abs'], 'Crunch forward against a weight stack.', step: 2.5),
  _body('torso_rotation', 'Torso rotation machine', ['obliques', 'abs'], 'Twist the torso against resistance.', step: 2.5),
  _body('functional_trainer', 'Cable machine (functional trainer)', ['full_body'], 'Two adjustable pulleys for hundreds of exercises.', step: 2.5),
  _body('pullover_machine', 'Pullover machine', ['lats', 'chest_mid', 'triceps'], 'Swing the arms from overhead to the hips.'),
  _body('shrug_machine', 'Shrug machine', ['traps'], 'Shrug the shoulders with weight in the hands.', step: 5),
  _body('neck_machine', 'Neck machine', ['neck'], 'Flex and extend the neck against a pad.', step: 2.5),
  // ----------------------------------------------------- free-weight kits
  _free('dumbbells', 'Dumbbells', ['full_body'], 'Fixed dumbbells: 1 kg steps up to 10 kg, then 2 kg steps.', step: 1, custom: dumbbellKg),
  _free('barbell', 'Barbell', ['full_body'], 'Olympic barbell with plates in 2.5 kg steps (1.25 kg per side).', step: 2.5, type: WeightType.plateLoaded, min: 20),
  _free('ez_bar', 'EZ curl bar', ['biceps', 'triceps'], 'Short bar with angled grips, in 2.5 kg steps.', step: 2.5, type: WeightType.plateLoaded, min: 7.5),
  _free('kettlebells', 'Kettlebells', ['full_body'], 'Kettlebells in the usual sizes.', step: 2, custom: [...kettlebellKg]),
  _free('plates', 'Weight plates', ['full_body'], 'Loose plates held or loaded.', step: 2.5),
  _free('trap_bar', 'Trap bar (hex bar)', ['quads', 'glutes', 'traps', 'lower_back'], 'Hexagonal bar you stand inside.', step: 2.5, type: WeightType.plateLoaded, min: 25),
  // --------------------------------------------------- no weight / support
  _none('bodyweight', 'Bodyweight', ['full_body'], 'No equipment, only your body.'),
  _none('pull_up_bar', 'Pull-up bar', ['lats', 'biceps'], 'Fixed bar to hang from.'),
  _none('dip_station', 'Dip station', ['triceps', 'chest_lower'], 'Parallel bars for dips and leg raises.'),
  _none('captains_chair', "Captain's chair", ['abs', 'hip_flexors'], 'Forearm pads for knee and leg raises.'),
  _none('flat_bench', 'Flat bench', ['chest_mid'], 'Flat bench for presses and supported exercises.'),
  _none('incline_bench', 'Incline bench', ['chest_upper'], 'Adjustable bench set at an angle.'),
  _none('squat_rack', 'Squat rack', ['quads', 'glutes'], 'Rack with safeties for squats and presses.'),
  _none('resistance_bands', 'Resistance bands', ['full_body'], 'Elastic bands of different strengths.'),
  _none('ab_wheel', 'Ab wheel', ['abs'], 'Roll out from the knees or feet.'),
  _none('suspension_trainer', 'Suspension trainer (TRX)', ['full_body'], 'Straps you lean against.'),
  _none('jump_rope', 'Jump rope', ['cardio', 'calves'], 'Skipping rope.', icon: 'timer'),
  _none('medicine_ball', 'Medicine ball', ['full_body'], 'Weighted ball for throws and twists.'),
];

final Map<String, MachinePreset> _byKey = {for (final p in machinePresets) p.key: p};

/// The preset with [key], or null.
MachinePreset? machinePresetByKey(String? key) => _byKey[key];

/// Presets of one kind.
List<MachinePreset> machinePresetsOfKind(MachineKind kind) => [
  for (final p in machinePresets)
    if (p.kind == kind) p,
];

/// Presets that work [group] (a muscle group key such as 'chest').
List<MachinePreset> machinePresetsForGroup(String group) => [
  for (final p in machinePresets)
    if (p.groups.contains(group)) p,
];
