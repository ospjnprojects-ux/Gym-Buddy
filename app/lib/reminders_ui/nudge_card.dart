/// The in-app look-alike of a motivation notification (0.13.3, ADDENDUM R2):
/// the same theme gradient, big emoji, bold white title, body, the small
/// pink gem line and the "Let's go" / "Later" buttons as the Android custom
/// layout (res/layout/notif_nudge_expanded.xml). Used in Reminders >
/// Motivation and in the goldens of every theme.
library;

import 'package:flutter/material.dart';

import '../reminders/motivation.dart';

/// Colour emoji fonts (Android's own; Windows' for the goldens).
const emojiFonts = ['Noto Color Emoji', 'Segoe UI Emoji'];

class NudgeCard extends StatelessWidget {
  const NudgeCard({
    super.key,
    required this.theme,
    required this.title,
    required this.body,
    this.emoji = '',
    this.gemLine,
    this.source,
    this.buttons = true,
    this.when = 'now',
  });

  final NudgeTheme theme;
  final String title, body, emoji;
  final String? gemLine, source;
  final bool buttons;

  /// The header time text ("now").
  final String when;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final dark = Theme.of(context).brightness == Brightness.dark;
    // Readable on the shade: the deep gradient stop on white, the bright accent on dark.
    final accent = dark ? Color(theme.accent) : Color(theme.start);
    // The notification shade's own surface (light / dark), like Android draws it.
    final shade = dark ? const Color(0xFF202124) : Colors.white;
    final onShade = dark ? const Color(0xFFE8EAED) : const Color(0xFF3C4043);
    return Semantics(
      container: true,
      label: 'Notification preview: $title. $body',
      child: Container(
        decoration: BoxDecoration(
          color: shade,
          borderRadius: BorderRadius.circular(22),
          border: Border.all(color: scheme.outlineVariant.withValues(alpha: 0.5)),
          boxShadow: [BoxShadow(color: Colors.black.withValues(alpha: dark ? 0.4 : 0.08), blurRadius: 12, offset: const Offset(0, 3))],
        ),
        padding: const EdgeInsets.fromLTRB(12, 10, 12, 6),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            ExcludeSemantics(
              child: Row(
                children: [
                  Container(
                    width: 20,
                    height: 20,
                    decoration: BoxDecoration(color: accent, shape: BoxShape.circle),
                    child: const Icon(Icons.fitness_center_rounded, size: 12, color: Colors.white),
                  ),
                  const SizedBox(width: 8),
                  Text('Gym Buddy', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: accent)),
                  Text('  •  $when', style: TextStyle(fontSize: 12, color: onShade.withValues(alpha: 0.8))),
                  const Spacer(),
                  Icon(Icons.expand_less_rounded, size: 18, color: onShade.withValues(alpha: 0.7)),
                ],
              ),
            ),
            const SizedBox(height: 8),
            Container(
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(16),
                gradient: LinearGradient(
                  begin: Alignment.topLeft,
                  end: Alignment.bottomRight,
                  colors: [Color(theme.start), Color(theme.end)],
                ),
              ),
              padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (emoji.isNotEmpty) ...[
                    Text(emoji, style: const TextStyle(fontSize: 34, height: 1.1, fontFamilyFallback: emojiFonts)),
                    const SizedBox(width: 12),
                  ],
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          title,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(color: Colors.white, fontSize: 16.5, fontWeight: FontWeight.w800, height: 1.2),
                        ),
                        const SizedBox(height: 3),
                        Text(
                          body,
                          maxLines: 4,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(color: Colors.white, fontSize: 14, height: 1.3),
                        ),
                        if (gemLine != null) ...[
                          const SizedBox(height: 7),
                          Container(
                            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                            decoration: BoxDecoration(
                              color: Colors.white.withValues(alpha: 0.95),
                              borderRadius: BorderRadius.circular(10),
                            ),
                            child: Text(
                              '\u{1F48E} $gemLine',
                              style: const TextStyle(color: Color(0xFFAD1457), fontSize: 12, fontWeight: FontWeight.w800, fontFamilyFallback: emojiFonts),
                            ),
                          ),
                        ],
                        if (source != null) ...[
                          const SizedBox(height: 5),
                          Text(
                            source!,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(color: Colors.white, fontSize: 11, fontStyle: FontStyle.italic),
                          ),
                        ],
                      ],
                    ),
                  ),
                ],
              ),
            ),
            if (buttons)
              ExcludeSemantics(
                child: Padding(
                  padding: const EdgeInsets.only(top: 2),
                  child: Row(
                    children: [
                      _Action("Let's go", accent),
                      const SizedBox(width: 6),
                      _Action('Later', accent),
                    ],
                  ),
                ),
              )
            else
              const SizedBox(height: 6),
          ],
        ),
      ),
    );
  }
}

class _Action extends StatelessWidget {
  const _Action(this.label, this.color);
  final String label;
  final Color color;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 10),
    child: Text(label, style: TextStyle(color: color, fontWeight: FontWeight.w700, fontSize: 13.5)),
  );
}
