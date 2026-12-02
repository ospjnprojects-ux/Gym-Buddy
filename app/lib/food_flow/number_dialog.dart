/// A number dialog that owns its text controller (disposed with the dialog,
/// after the closing animation): returns the typed number, null when the
/// field was cleared, or [current] when cancelled.
library;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../food_model.dart' show fmtNum;

Future<double?> askNumber(BuildContext context, String title, double? current, {String? suffix}) async {
  final r = await showDialog<_Answer>(
    context: context,
    builder: (_) => _NumberDialog(title: title, current: current, suffix: suffix),
  );
  if (r == null) return current;
  return r.value;
}

class _Answer {
  const _Answer(this.value);
  final double? value;
}

class _NumberDialog extends StatefulWidget {
  const _NumberDialog({required this.title, this.current, this.suffix});
  final String title;
  final double? current;
  final String? suffix;

  @override
  State<_NumberDialog> createState() => _NumberDialogState();
}

class _NumberDialogState extends State<_NumberDialog> {
  late final _c = TextEditingController(text: widget.current == null ? '' : fmtNum(widget.current!, 2));

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  void _ok() {
    final t = _c.text.trim().replaceAll(',', '.');
    final v = t.isEmpty ? null : double.tryParse(t);
    Navigator.of(context).pop(_Answer(v == null || !v.isFinite || v < 0 ? null : v));
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(widget.title),
    content: TextField(
      key: const ValueKey('number-input'),
      controller: _c,
      autofocus: true,
      keyboardType: const TextInputType.numberWithOptions(decimal: true),
      inputFormatters: [FilteringTextInputFormatter.allow(RegExp(r'[0-9.,]'))],
      decoration: InputDecoration(suffixText: widget.suffix),
      onSubmitted: (_) => _ok(),
    ),
    actions: [
      TextButton(onPressed: () => Navigator.of(context).pop(), child: const Text('Cancel')),
      FilledButton(key: const ValueKey('number-ok'), onPressed: _ok, child: const Text('OK')),
    ],
  );
}
