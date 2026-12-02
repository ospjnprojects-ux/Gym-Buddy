/// Shared yoga UI pieces (ADDENDUM P, 0.8.1): the LANGUAGE BAR (three
/// scripts), the yoga clock, the localised count captions and the compact
/// read-only pose list used by the Timeline / workout cards.
///
/// Only pose names and the terms Set / Pose / Time follow the yoga language;
/// all other chrome stays in the app's default language.
library;

import 'package:flutter/material.dart';

import 'presets/yoga_poses.dart';
import 'timeline/item_count.dart';
import 'yoga_block.dart';
import 'yoga_terms.dart';

/// "00:30", "02:00", "1:05:00": the run screen's countdown (always two
/// minute digits below an hour, calm and fixed width).
String yogaClock(int seconds) {
  final s = seconds < 0 ? 0 : seconds;
  String two(int n) => n.toString().padLeft(2, '0');
  final h = s ~/ 3600, m = s % 3600 ~/ 60, r = s % 60;
  return h > 0 ? '$h:${two(m)}:${two(r)}' : '${two(m)}:${two(r)}';
}

/// "0:30", "1:00", "2:30": a hold time in lists and chips.
String holdLabel(int seconds) {
  final s = seconds < 0 ? 0 : seconds;
  final h = s ~/ 3600, m = s % 3600 ~/ 60, r = s % 60;
  String two(int n) => n.toString().padLeft(2, '0');
  return h > 0 ? '$h:${two(m)}:${two(r)}' : '$m:${two(r)}';
}

/// Quick hold chips of the editor (seconds).
const yogaQuickHolds = [15, 30, 60, 120];

/// "5 poses" / "5 आसन" / "5 ఆసనాలు" for a yoga count, "4 ex" / "6 items"
/// otherwise (those captions are app chrome and stay English).
String countText(ItemCount c, YogaLanguage lang) =>
    c.caption == 'poses' ? YogaTerms.of(lang).posesLabel(c.count) : '${c.count} ${c.caption}';

/// The Latin spelling of a dictionary pose as people say it: its key in
/// title case ("bhujangasana" -> "Bhujangasana", "adho_mukha_svanasana" ->
/// "Adho Mukha Svanasana").
String poseLatin(PoseDef d) =>
    d.key.split('_').where((w) => w.isNotEmpty).map((w) => w[0].toUpperCase() + w.substring(1)).join(' ');

/// The name a yoga screen shows for [p] in [lang]. English shows a
/// dictionary pose by its Sanskrit name in Latin letters (the addendum's
/// "00:30   Bhujangasana"); its English meaning ("Cobra pose") is the
/// secondary text. Custom poses show what was typed (any script fallback).
String yogaName(YogaPose p, YogaLanguage lang) {
  if (lang == YogaLanguage.en) {
    final d = poseDefByKey(p.key);
    if (d != null) return poseLatin(d);
  }
  return poseName(p, lang);
}

/// [yogaName] of a dictionary entry.
String defName(PoseDef d, YogaLanguage lang) => switch (lang) {
  YogaLanguage.sa => d.sa.isEmpty ? poseLatin(d) : d.sa,
  YogaLanguage.te => d.te.isEmpty ? poseLatin(d) : d.te,
  YogaLanguage.en => poseLatin(d),
};

/// The secondary line under a pose: the other scripts and the English
/// meaning ("భుజంగాసనం  ·  Cobra pose"), never repeating the main name.
String otherNames(Map<String, String> names, YogaLanguage lang, {String? main}) {
  final out = <String>[];
  for (final l in [YogaLanguage.sa, YogaLanguage.te, YogaLanguage.en]) {
    final n = (names[l.code] ?? '').trim();
    if (n.isEmpty || (l == lang && l != YogaLanguage.en) || n == main || out.contains(n)) continue;
    out.add(n);
  }
  return out.join('  ·  ');
}

/// Rebuilds [builder] whenever the yoga language changes.
class YogaLang extends StatelessWidget {
  const YogaLang({super.key, required this.builder});
  final Widget Function(BuildContext context, YogaLanguage lang) builder;

  @override
  Widget build(BuildContext context) => ValueListenableBuilder<YogaLanguage>(
    valueListenable: YogaPrefs.language,
    builder: (context, l, _) => builder(context, l),
  );
}

/// The LANGUAGE BAR: संस्कृतम् / తెలుగు / English as one quiet segmented pill.
/// A tap switches every yoga screen at once and persists (per user). Taps
/// are silent (haptics policy).
class YogaLanguageBar extends StatelessWidget {
  const YogaLanguageBar({super.key, this.compact = false});

  /// Smaller (the run screen's top, the pose search).
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final h = compact ? 38.0 : 44.0;
    return YogaLang(
      builder: (context, lang) => Semantics(
        label: 'Yoga language',
        container: true,
        // Natural width, scaled down only when the screen is too narrow.
        child: FittedBox(
          fit: BoxFit.scaleDown,
          child: Container(
            key: const ValueKey('yoga-lang-bar'),
            height: h,
            padding: const EdgeInsets.all(3),
            decoration: BoxDecoration(color: scheme.surfaceContainerHigh, borderRadius: BorderRadius.circular(h / 2)),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                for (final l in YogaLanguage.values)
                  Semantics(
                    button: true,
                    selected: l == lang,
                    label: l.englishName,
                    excludeSemantics: true,
                    child: GestureDetector(
                      key: ValueKey('yoga-lang-${l.code}'),
                      behavior: HitTestBehavior.opaque,
                      onTap: () {
                        if (l != lang) YogaPrefs.setLanguage(l);
                      },
                      child: AnimatedContainer(
                        duration: const Duration(milliseconds: 220),
                        curve: Curves.easeOutCubic,
                        height: h - 6,
                        constraints: BoxConstraints(minWidth: compact ? 72 : 84),
                        padding: EdgeInsets.symmetric(horizontal: compact ? 14 : 18),
                        decoration: BoxDecoration(
                          color: l == lang ? scheme.primary : Colors.transparent,
                          borderRadius: BorderRadius.circular(h / 2),
                        ),
                        child: Center(
                          widthFactor: 1,
                          child: Text(
                            l.nativeName,
                            maxLines: 1,
                            style: TextStyle(
                              fontSize: compact ? 14 : 15,
                              height: 1.1,
                              fontWeight: l == lang ? FontWeight.w700 : FontWeight.w500,
                              color: l == lang ? scheme.onPrimary : scheme.onSurfaceVariant,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Compact read-only poses of a block for cards (Timeline details, hero):
/// the summary ("3 सेट · 5 आसन") then one line per pose with its hold time
/// and, once something was held, the seconds actually held over the sets.
class YogaPoseLines extends StatelessWidget {
  const YogaPoseLines({
    super.key,
    required this.block,
    required this.fg,
    required this.muted,
    required this.accent,
    this.maxPoses = 12,
  });
  final YogaBlock block;
  final Color fg, muted, accent;
  final int maxPoses;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final tab = const [FontFeature.tabularFigures()];
    return YogaLang(
      builder: (context, lang) {
        final b = block;
        final shown = b.poses.take(maxPoses).toList();
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Icon(Icons.self_improvement, size: 18, color: accent),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    yogaBlockSummary(b, lang),
                    key: const ValueKey('yoga-lines-summary'),
                    style: t.bodyMedium?.copyWith(color: fg, fontWeight: FontWeight.w700),
                  ),
                ),
                Text(
                  '${YogaTerms.of(lang).time} ${holdLabel(b.plannedTotalS)}',
                  style: t.bodySmall?.copyWith(color: muted, fontFeatures: tab),
                ),
              ],
            ),
            if (b.poses.isEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 6, left: 28),
                child: Text('No poses yet', style: t.bodySmall?.copyWith(color: muted)),
              ),
            for (var i = 0; i < shown.length; i++)
              Padding(
                padding: const EdgeInsets.only(top: 5, left: 28),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    SizedBox(
                      width: 22,
                      child: Text(
                        '${i + 1}',
                        style: t.bodySmall?.copyWith(color: muted, fontFeatures: tab),
                      ),
                    ),
                    Expanded(
                      child: Text(
                        yogaName(shown[i], lang).isEmpty ? '-' : yogaName(shown[i], lang),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: t.bodyMedium?.copyWith(color: fg),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Text(
                      _heldText(b, i, shown[i].holdS),
                      style: t.bodySmall?.copyWith(color: muted, fontFeatures: tab),
                    ),
                  ],
                ),
              ),
            if (b.poses.length > shown.length)
              Padding(
                padding: const EdgeInsets.only(top: 4, left: 50),
                child: Text('+ ${b.poses.length - shown.length}', style: t.bodySmall?.copyWith(color: muted)),
              ),
          ],
        );
      },
    );
  }

  /// "0:30" planned; "0:30 · 0:30 · 0:12" once held.
  static String _heldText(YogaBlock b, int i, int hold) {
    final r = b.results;
    if (r == null || r.every((row) => i >= row.length || row[i] == null)) return holdLabel(hold);
    return [
      for (final row in r)
        if (i < row.length && row[i] != null) holdLabel(row[i]!),
    ].join(' · ');
  }
}
