import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

/// Number dialog; returns [current] when cancelled, null when cleared.
Future<num?> typeNumber(
  BuildContext context,
  String label,
  num? current, {
  bool decimal = false,
}) async {
  final c = TextEditingController(text: current == null ? '' : '$current');
  final r = await showDialog<String>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: Text(label),
      content: TextField(
        controller: c,
        autofocus: true,
        keyboardType: TextInputType.numberWithOptions(decimal: decimal),
        inputFormatters: [
          FilteringTextInputFormatter.allow(RegExp(decimal ? r'[0-9.,]' : r'[0-9]')),
        ],
        onSubmitted: (v) => Navigator.pop(ctx, v),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
        FilledButton(onPressed: () => Navigator.pop(ctx, c.text), child: const Text('OK')),
      ],
    ),
  );
  c.dispose();
  if (r == null) return current; // cancelled
  final t = r.replaceAll(',', '.').trim();
  return t.isEmpty ? null : num.tryParse(t);
}

/// "-  value  +" with big touch targets; holding -/+ repeats; tap value to type.
class StepperRow extends StatelessWidget {
  const StepperRow({
    super.key,
    required this.label,
    required this.value,
    required this.onDec,
    required this.onInc,
    required this.onTap,
  });
  final String label, value;
  final VoidCallback onDec, onInc, onTap;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 4),
    child: Row(
      children: [
        SizedBox(width: 64, child: Text(label)),
        RepeatButton(icon: Icons.remove, onStep: onDec),
        Expanded(
          child: InkWell(
            onTap: onTap,
            borderRadius: BorderRadius.circular(8),
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 8),
              child: Text(
                value,
                textAlign: TextAlign.center,
                style: Theme.of(context).textTheme.headlineSmall,
              ),
            ),
          ),
        ),
        RepeatButton(icon: Icons.add, onStep: onInc),
      ],
    ),
  );
}

/// A tonal icon button; holding it repeats [onStep] (silent: haptics policy).
class RepeatButton extends StatefulWidget {
  const RepeatButton({super.key, required this.icon, required this.onStep});
  final IconData icon;
  final VoidCallback onStep;

  @override
  State<RepeatButton> createState() => _RepeatButtonState();
}

class _RepeatButtonState extends State<RepeatButton> {
  Timer? _timer;

  void _stop() {
    _timer?.cancel();
    _timer = null;
  }

  @override
  void dispose() {
    _stop();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => GestureDetector(
    onLongPressStart: (_) =>
        _timer = Timer.periodic(const Duration(milliseconds: 90), (_) => widget.onStep()),
    onLongPressEnd: (_) => _stop(),
    onLongPressCancel: _stop,
    child: IconButton.filledTonal(
      iconSize: 28,
      padding: const EdgeInsets.all(12),
      onPressed: widget.onStep,
      icon: Icon(widget.icon),
    ),
  );
}
