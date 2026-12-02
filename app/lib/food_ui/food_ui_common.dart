/// Shared bits of the FOOD > QUIZ & KNOWLEDGE screens (ADDENDUM Q1): large,
/// legible Telugu text, the 'draft' badge, group labels and the colours of
/// right / wrong answers. The logic lives in lib/food/ (FoodKnowledge).
library;

import 'package:flutter/material.dart';

import '../food/food_facade.dart';

/// Telugu script needs room above and below the line for vowel signs and
/// conjuncts, so every Telugu text uses this line height.
const teluguLineHeight = 1.45;

/// Large Telugu text (script shown big and never clipped).
class TeluguText extends StatelessWidget {
  const TeluguText(this.text, {super.key, this.size = 40, this.weight = FontWeight.w700, this.color, this.align});
  final String text;
  final double size;
  final FontWeight weight;
  final Color? color;
  final TextAlign? align;

  @override
  Widget build(BuildContext context) => Text(
    text,
    textAlign: align,
    locale: const Locale('te', 'IN'),
    style: TextStyle(fontSize: size, height: teluguLineHeight, fontWeight: weight, color: color),
  );
}

/// Food group as shown on screen ("vegetables (kura)" -> "Vegetables (kura)").
String groupLabel(String g) => g.isEmpty ? 'Other' : '${g[0].toUpperCase()}${g.substring(1)}';

/// "verified-by-source" -> "verified by source"; empty -> "draft".
String confidenceLabel(String c) => c.isEmpty ? 'draft' : c.replaceAll('-', ' ');

/// The small amber 'draft' badge (a name or fact not verified yet).
class DraftBadge extends StatelessWidget {
  const DraftBadge({super.key, this.text = 'draft'});
  final String text;

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    final bg = dark ? const Color(0xFF4A3B00) : const Color(0xFFFFF0C2);
    final fg = dark ? const Color(0xFFFFE08A) : const Color(0xFF6B4E00);
    return Semantics(
      label: text,
      excludeSemantics: true,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 3),
        decoration: BoxDecoration(
          color: bg,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: fg.withValues(alpha: 0.35)),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.edit_note, size: 16, color: fg),
            const SizedBox(width: 4),
            Text(text, style: TextStyle(color: fg, fontSize: 13, fontWeight: FontWeight.w700)),
          ],
        ),
      ),
    );
  }
}

/// A neutral pill with the food group.
class GroupPill extends StatelessWidget {
  const GroupPill(this.group, {super.key});
  final String group;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 3),
      decoration: BoxDecoration(color: cs.secondaryContainer, borderRadius: BorderRadius.circular(12)),
      child: Text(
        groupLabel(group),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(color: cs.onSecondaryContainer, fontSize: 13, fontWeight: FontWeight.w600),
      ),
    );
  }
}

/// Green / red of right and wrong answers, readable in light and dark.
({Color fg, Color bg}) rightTone(BuildContext context) => Theme.of(context).brightness == Brightness.dark
    ? (fg: const Color(0xFFA5E8B0), bg: const Color(0xFF173D22))
    : (fg: const Color(0xFF1B5E20), bg: const Color(0xFFDDF3E0));

({Color fg, Color bg}) wrongTone(BuildContext context) => Theme.of(context).brightness == Brightness.dark
    ? (fg: const Color(0xFFFFB4AB), bg: const Color(0xFF4A1A17))
    : (fg: const Color(0xFF8C1D18), bg: const Color(0xFFFBE0DD));

/// Animation length, zero when the system asks for reduced motion.
Duration motion(BuildContext context, Duration d) =>
    (MediaQuery.maybeDisableAnimationsOf(context) ?? false) ? Duration.zero : d;

/// Does [s] contain Telugu script (U+0C00..U+0C7F)?
bool hasTeluguScript(String s) => s.runes.any((r) => r >= 0x0C00 && r <= 0x0C7F);

/// The two lines of an option / name: the main text (Telugu shown big) and a
/// small transliteration under it.
class NameLines extends StatelessWidget {
  const NameLines(this.text, {super.key, this.sub = '', this.size = 22, this.color, this.align = TextAlign.center});
  final String text, sub;
  final double size;
  final Color? color;
  final TextAlign align;

  @override
  Widget build(BuildContext context) {
    final te = hasTeluguScript(text);
    final cross = align == TextAlign.center ? CrossAxisAlignment.center : CrossAxisAlignment.start;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: cross,
      children: [
        te
            ? TeluguText(text, size: size * 1.25, color: color, align: align)
            : Text(
                text,
                textAlign: align,
                style: TextStyle(fontSize: size, fontWeight: FontWeight.w700, color: color),
              ),
        if (sub.isNotEmpty)
          Text(
            sub,
            textAlign: align,
            style: TextStyle(fontSize: 15, fontStyle: FontStyle.italic, color: color?.withValues(alpha: 0.85)),
          ),
      ],
    );
  }
}

/// What a send attempt says to the user.
String sendMessage(SendOutcome o) {
  if (o.busy) return 'Already sending, one moment.';
  if (o.error != null) return o.error!;
  if (o.sent == 0) return 'Nothing to send.';
  return o.sent == 1 ? 'Sent 1 correction. Thank you!' : 'Sent ${o.sent} corrections. Thank you!';
}
