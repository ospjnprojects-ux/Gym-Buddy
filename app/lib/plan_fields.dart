import 'package:flutter/material.dart';

import 'gym.dart';
import 'gyms_screen.dart';
import 'h_chips.dart';
import 'machine_ui.dart' show locationIcon;
import 'steppers.dart' show StepperRow, typeNumber;
import 'workout_model.dart' show formatEstimate;

/// Estimated duration: -/+ 5 min (hold repeats), tap to type minutes.
/// [minutes] null = no estimate (only offered when [optional]).
class EstimatePicker extends StatelessWidget {
  const EstimatePicker({
    super.key,
    required this.minutes,
    required this.onChanged,
    this.optional = false,
  });
  final int? minutes;
  final ValueChanged<int?> onChanged;
  final bool optional;

  void _step(int d) {
    final v = (minutes ?? 60) + d;
    onChanged(v < 5 ? (optional ? null : 5) : v.clamp(5, 600));
  }

  @override
  Widget build(BuildContext context) => StepperRow(
    label: 'Time',
    value: minutes == null ? 'none' : '~${formatEstimate(minutes!)}',
    onDec: () => _step(-5),
    onInc: () => _step(5),
    onTap: () async {
      final v = await typeNumber(context, 'Estimated minutes', minutes);
      onChanged(v == null || v <= 0 ? (optional ? null : minutes) : v.toInt().clamp(5, 600));
    },
  );
}

/// Saved locations (gyms, Home, other) as one scrolling chip row + "No
/// location" + "New location" (name + pasted coordinates).
class GymPicker extends StatelessWidget {
  const GymPicker({super.key, required this.gyms, required this.selected, required this.onChanged});
  final List<Gym> gyms;
  final Gym? selected;

  /// The chosen location (null = none). A new one is passed after it was saved.
  final ValueChanged<Gym?> onChanged;

  @override
  Widget build(BuildContext context) => HChips(
    key: const ValueKey('location-picker'),
    children: [
      ChoiceChip(
        key: const ValueKey('location-none'),
        label: const Text('No location'),
        selected: selected == null,
        onSelected: (_) => onChanged(null),
      ),
      for (final g in [...gyms.where((g) => g.isHome), ...gyms.where((g) => !g.isHome)])
        ChoiceChip(
          key: ValueKey('location-${g.id}'),
          avatar: Icon(locationIcon(g), size: 18),
          label: Text(g.title),
          selected: selected?.id == g.id,
          onSelected: (_) => onChanged(g),
        ),
      ActionChip(
        key: const ValueKey('new-gym'),
        avatar: const Icon(Icons.add_location_alt, size: 18),
        label: const Text('New location'),
        onPressed: () async {
          final g = await showGymEditor(context);
          if (g != null) onChanged(g);
        },
      ),
    ],
  );
}
