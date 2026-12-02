/// SESSION-COLOUR BACKGROUND (ADDENDUM N item 4): while a bar is expanded
/// (or today's hero is in focus) the Timeline background eases towards a
/// darker shade of that session's colour, mixed into the surface at low
/// strength. The lanes read the same colour ([TimelineSurface]) so their
/// surface-coloured bridges and node rings stay invisible seams.
library;

import 'package:flutter/material.dart';

import '../timeline/color_engine.dart';
import 'feel.dart';

int _mix(int a, int b, double t) {
  int ch(int s) => (((a >> s) & 255) * (1 - t) + ((b >> s) & 255) * t).round().clamp(0, 255);
  return (ch(16) << 16) | (ch(8) << 8) | ch(0);
}

/// The darker shade of [rgb] that gets mixed in.
int deepShade(int rgb) {
  final lab = toOkLab(rgb);
  return fromOkLab(OkLab(lab.l * tintDarken, lab.a, lab.b)) & 0xFFFFFF;
}

/// Background (ARGB) for session colour [hex] on [surface] (ARGB). The mix
/// strength drops until every colour of [inks] (the text colours drawn on
/// the background) keeps >= 4.5:1.
int timelineTint(String hex, Brightness brightness, {required int surface, required List<int> inks}) {
  final c = parseHex(hex);
  final s = surface & 0xFFFFFF;
  if (c == null) return argb(s);
  final deep = deepShade(c);
  var k = brightness == Brightness.dark ? tintStrengthDark : tintStrengthLight;
  while (k > 0) {
    final bg = _mix(s, deep, k);
    if (inks.every((i) => contrastRatio(i & 0xFFFFFF, bg) >= minWhiteContrast)) return argb(bg);
    k -= 0.01;
  }
  return argb(s);
}

/// [timelineTint] with the theme's surface and text colours (null hex =
/// the plain surface).
Color timelineBackground(BuildContext context, String? hex) {
  final scheme = Theme.of(context).colorScheme;
  if (hex == null) return scheme.surface;
  return Color(
    timelineTint(
      hex,
      Theme.of(context).brightness,
      surface: scheme.surface.toARGB32(),
      inks: [scheme.onSurface.toARGB32(), scheme.onSurfaceVariant.toARGB32()],
    ),
  );
}

/// The colour the Timeline is painted on right now (animated).
class TimelineSurface extends InheritedWidget {
  const TimelineSurface({super.key, required this.color, required super.child});
  final Color color;

  static Color of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<TimelineSurface>()?.color ??
      Theme.of(context).colorScheme.surface;

  @override
  bool updateShouldNotify(TimelineSurface old) => old.color != color;
}
