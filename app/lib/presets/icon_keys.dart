/// Icon keys for sessions and workouts (ADDENDUM L-2): a curated set of
/// built-in Material icons addressed by a stable key (the wire value).
library;

import 'package:flutter/material.dart';

/// Default icon of a session / workout.
const defaultIconKey = 'fitness_center';

/// Key -> icon, in picker order (most useful first).
const Map<String, IconData> iconKeys = {
  'fitness_center': Icons.fitness_center,
  'self_improvement': Icons.self_improvement,
  'directions_run': Icons.directions_run,
  'directions_bike': Icons.directions_bike,
  'pool': Icons.pool,
  'wb_sunny': Icons.wb_sunny,
  'nightlight': Icons.nightlight,
  'sports_gymnastics': Icons.sports_gymnastics,
  'sports_martial_arts': Icons.sports_martial_arts,
  'hiking': Icons.hiking,
  'rowing': Icons.rowing,
  'spa': Icons.spa,
  'local_fire_department': Icons.local_fire_department,
  'bolt': Icons.bolt,
  'favorite': Icons.favorite,
  'monitor_heart': Icons.monitor_heart,
  'timer': Icons.timer,
  'accessibility_new': Icons.accessibility_new,
  'kayaking': Icons.kayaking,
  'snowboarding': Icons.snowboarding,
  'sports_handball': Icons.sports_handball,
  'sports_tennis': Icons.sports_tennis,
  'sports_basketball': Icons.sports_basketball,
  'sports_soccer': Icons.sports_soccer,
  'sports_volleyball': Icons.sports_volleyball,
  'sports_cricket': Icons.sports_cricket,
  'sports_golf': Icons.sports_golf,
  'sports_kabaddi': Icons.sports_kabaddi,
  'sports_mma': Icons.sports_mma,
  'sports_baseball': Icons.sports_baseball,
  'sports_football': Icons.sports_football,
  'sports_hockey': Icons.sports_hockey,
  'sports_rugby': Icons.sports_rugby,
  'skateboarding': Icons.skateboarding,
  'surfing': Icons.surfing,
  'downhill_skiing': Icons.downhill_skiing,
  'ice_skating': Icons.ice_skating,
  'sailing': Icons.sailing,
  'directions_walk': Icons.directions_walk,
  'nordic_walking': Icons.nordic_walking,
  'paragliding': Icons.paragliding,
  'terrain': Icons.terrain,
  'park': Icons.park,
  'emoji_events': Icons.emoji_events,
  'air': Icons.air,
  'water_drop': Icons.water_drop,
  'bedtime': Icons.bedtime,
  'wb_twilight': Icons.wb_twilight,
  'health_and_safety': Icons.health_and_safety,
  'sports': Icons.sports,
};

/// The icon for [key]; unknown / null keys give the default icon.
IconData iconFor(String? key) => iconKeys[key] ?? iconKeys[defaultIconKey]!;

/// Is [key] one of the curated keys?
bool isKnownIconKey(String? key) => iconKeys.containsKey(key);
