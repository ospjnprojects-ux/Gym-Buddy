import 'package:flutter/material.dart';

/// Optional multi-line "Description / how-to" field used by every editor
/// (sessions, exercises, poses, flows).
class DescriptionField extends StatelessWidget {
  const DescriptionField({
    super.key,
    required this.controller,
    this.label = 'Description / how-to (optional)',
    this.hint,
    this.onChanged,
  });
  final TextEditingController controller;
  final String label;
  final String? hint;
  final ValueChanged<String>? onChanged;

  @override
  Widget build(BuildContext context) => TextField(
    key: const ValueKey('description-field'),
    controller: controller,
    minLines: 1,
    maxLines: 5,
    textCapitalization: TextCapitalization.sentences,
    decoration: InputDecoration(
      labelText: label,
      hintText: hint,
      prefixIcon: const Icon(Icons.notes),
      border: const OutlineInputBorder(),
    ),
    onChanged: onChanged,
  );
}

/// A description shown on a card: one line (ellipsis) with a small chevron;
/// a tap expands it smoothly to the full text and back. Nothing when empty.
class CollapsibleDescription extends StatefulWidget {
  const CollapsibleDescription(
    this.text, {
    super.key,
    this.collapsedLines = 1,
    this.color,
    this.initiallyExpanded = false,
  });
  final String text;
  final int collapsedLines;
  final Color? color;
  final bool initiallyExpanded;

  @override
  State<CollapsibleDescription> createState() => _CollapsibleDescriptionState();
}

class _CollapsibleDescriptionState extends State<CollapsibleDescription> {
  late bool _open = widget.initiallyExpanded;

  @override
  Widget build(BuildContext context) {
    final t = widget.text.trim();
    if (t.isEmpty) return const SizedBox.shrink();
    final scheme = Theme.of(context).colorScheme;
    final color = widget.color ?? scheme.onSurfaceVariant;
    final style = Theme.of(context).textTheme.bodyMedium?.copyWith(color: color);
    return Semantics(
      button: true,
      label: _open ? 'Collapse description' : 'Expand description',
      child: InkWell(
        key: const ValueKey('collapsible-description'),
        borderRadius: BorderRadius.circular(8),
        onTap: () => setState(() => _open = !_open),
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 4),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: AnimatedSize(
                  duration: const Duration(milliseconds: 220),
                  curve: Curves.easeOutCubic,
                  alignment: Alignment.topLeft,
                  child: Text(
                    t,
                    maxLines: _open ? null : widget.collapsedLines,
                    overflow: _open ? TextOverflow.visible : TextOverflow.ellipsis,
                    style: style,
                  ),
                ),
              ),
              AnimatedRotation(
                turns: _open ? 0.5 : 0,
                duration: const Duration(milliseconds: 220),
                child: Icon(Icons.expand_more, size: 20, color: color),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
