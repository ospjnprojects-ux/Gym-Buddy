import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'cardio.dart';
import 'h_chips.dart';
import 'steppers.dart' show StepperRow, typeNumber;

/// Cardio part of the exercise sheet: activity chips (most used first),
/// incline, speed, distance and total time. Speed / distance / time are
/// linked through [link]: any two compute the third. No weights.
class CardioForm extends StatefulWidget {
  const CardioForm({
    super.key,
    required this.cardio,
    required this.link,
    required this.activities,
    required this.onChanged,
    this.speedStep = 0.5,
    this.inclineStep = 0.5,
  });
  final Cardio cardio;
  final CardioLink link;
  final List<String> activities;
  final ValueChanged<String?> onChanged; // new activity when it changed

  /// -/+ steps (a cardio machine's own steps when one is chosen).
  final double speedStep, inclineStep;

  @override
  State<CardioForm> createState() => _CardioFormState();
}

class _CardioFormState extends State<CardioForm> {
  Cardio get c => widget.cardio;

  void _set(CardioField f, num? v) {
    setState(() => widget.link.set(c, f, v));
    widget.onChanged(null);
  }

  void _incline(double? v) {
    setState(() => c.incline = v == null || v <= 0 ? null : double.parse(v.toStringAsFixed(1)));
    widget.onChanged(null);
  }

  double _step(double? v, double d) => double.parse(((v ?? 0) + d).toStringAsFixed(2));

  Future<void> _typeTime() async {
    final r = await showDialog<int>(
      context: context,
      builder: (_) => _TimeDialog(c.durationS ?? 0),
    );
    if (r != null) _set(CardioField.time, r);
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final pace = c.paceSPerKm;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        HChips(
          key: const ValueKey('cardio-activities'),
          children: [
            for (final a in widget.activities)
              ChoiceChip(
                key: ValueKey('activity-$a'),
                label: Text(a),
                selected: a == c.activity,
                onSelected: (_) {
                  setState(() => c.activity = a);
                  widget.onChanged(a);
                },
              ),
          ],
        ),
        const Divider(height: 24),
        StepperRow(
          label: 'Incline',
          value: c.incline == null ? '0%' : '${trimNum(c.incline!, 1)}%',
          onDec: () => _incline(_step(c.incline, -widget.inclineStep)),
          onInc: () => _incline(_step(c.incline, widget.inclineStep)),
          onTap: () async {
            final v = await typeNumber(context, 'Incline (%)', c.incline, decimal: true);
            _incline(v?.toDouble());
          },
        ),
        StepperRow(
          label: 'Speed',
          value: c.speedKmh == null ? '- km/h' : '${trimNum(c.speedKmh!, 1)} km/h',
          onDec: () => _set(CardioField.speed, _step(c.speedKmh, -widget.speedStep)),
          onInc: () => _set(CardioField.speed, _step(c.speedKmh, widget.speedStep)),
          onTap: () async {
            final v = await typeNumber(context, 'Speed (km/h)', c.speedKmh, decimal: true);
            _set(CardioField.speed, v);
          },
        ),
        StepperRow(
          label: 'Distance',
          value: c.distanceKm == null ? '- km' : '${trimNum(c.distanceKm!)} km',
          onDec: () => _set(CardioField.distance, _step(c.distanceKm, -0.1)),
          onInc: () => _set(CardioField.distance, _step(c.distanceKm, 0.1)),
          onTap: () async {
            final v = await typeNumber(context, 'Distance (km)', c.distanceKm, decimal: true);
            _set(CardioField.distance, v);
          },
        ),
        StepperRow(
          label: 'Time',
          value: c.durationS == null ? '-:--' : formatClock(c.durationS!),
          onDec: () => _set(CardioField.time, (c.durationS ?? 0) - 60),
          onInc: () => _set(CardioField.time, (c.durationS ?? 0) + 60),
          onTap: _typeTime,
        ),
        Padding(
          padding: const EdgeInsets.only(top: 4),
          child: Text(
            pace == null
                ? 'Enter any two of speed, distance and time - the third is calculated.'
                : 'Pace ${formatPace(pace)}',
            textAlign: TextAlign.center,
            style: t.bodySmall,
          ),
        ),
      ],
    );
  }
}

/// h : m : s entry; returns total seconds.
class _TimeDialog extends StatefulWidget {
  const _TimeDialog(this.seconds);
  final int seconds;

  @override
  State<_TimeDialog> createState() => _TimeDialogState();
}

class _TimeDialogState extends State<_TimeDialog> {
  late final _c = [
    widget.seconds ~/ 3600,
    widget.seconds % 3600 ~/ 60,
    widget.seconds % 60,
  ].map((v) => TextEditingController(text: v == 0 ? '' : '$v')).toList();

  @override
  void dispose() {
    for (final c in _c) {
      c.dispose();
    }
    super.dispose();
  }

  int _v(int i) => int.tryParse(_c[i].text) ?? 0;

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('Total time'),
    content: Row(
      children: [
        for (final (i, l) in ['h', 'min', 's'].indexed) ...[
          if (i > 0) const SizedBox(width: 8),
          Expanded(
            child: TextField(
              controller: _c[i],
              autofocus: i == 1,
              keyboardType: TextInputType.number,
              inputFormatters: [
                FilteringTextInputFormatter.digitsOnly,
                LengthLimitingTextInputFormatter(3),
              ],
              decoration: InputDecoration(labelText: l, border: const OutlineInputBorder()),
            ),
          ),
        ],
      ],
    ),
    actions: [
      TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
      FilledButton(
        onPressed: () => Navigator.pop(context, _v(0) * 3600 + _v(1) * 60 + _v(2)),
        child: const Text('OK'),
      ),
    ],
  );
}
