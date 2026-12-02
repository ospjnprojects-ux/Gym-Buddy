/// Session colour assignment (ADDENDUM L-3): perceptual distance in OKLab,
/// auto-picked colours that are far from every existing session colour,
/// white-label contrast >= 4.5:1, tints for both themes. Pure Dart (only
/// dart:math and dart:ui's Brightness enum).
library;

import 'dart:math' as math;
import 'dart:ui' show Brightness;

/// Target minimum OKLab distance between two session colours.
const minColorDistance = 0.12;

/// Contrast needed for white text on a solid fill.
const minWhiteContrast = 4.5;

/// Starting hue (OKLCH degrees, a blue); later hues step by the golden angle
/// so consecutive sessions alternate far-apart hues.
const _baseHue = 262.0;
const _goldenAngle = 137.50776405003785;

// ---------------------------------------------------------------- hex / rgb

/// "#RRGGBB" -> 0xRRGGBB (null when invalid).
int? parseHex(String? s) {
  if (s == null) return null;
  final t = s.trim();
  if (!RegExp(r'^#[0-9A-Fa-f]{6}$').hasMatch(t)) return null;
  return int.parse(t.substring(1), radix: 16);
}

/// 0xRRGGBB -> "#RRGGBB" (upper case).
String hexOf(int rgb) => '#${(rgb & 0xFFFFFF).toRadixString(16).padLeft(6, '0').toUpperCase()}';

/// 0xRRGGBB -> 0xFFRRGGBB (what Flutter's Color(int) wants).
int argb(int rgb) => 0xFF000000 | (rgb & 0xFFFFFF);

double _toLin(int c) {
  final x = c / 255.0;
  return x <= 0.04045 ? x / 12.92 : math.pow((x + 0.055) / 1.055, 2.4).toDouble();
}

int _fromLin(double v) {
  final c = v <= 0 ? 0.0 : (v >= 1 ? 1.0 : v);
  final x = c <= 0.0031308 ? c * 12.92 : 1.055 * math.pow(c, 1 / 2.4) - 0.055;
  return (x * 255).round().clamp(0, 255);
}

double _cbrt(double x) => x < 0 ? -math.pow(-x, 1 / 3).toDouble() : math.pow(x, 1 / 3).toDouble();

// ------------------------------------------------------------------- OKLab

/// A colour in OKLab (L 0..1, a/b about -0.4..0.4).
class OkLab {
  const OkLab(this.l, this.a, this.b);
  final double l, a, b;

  double get chroma => math.sqrt(a * a + b * b);
  double get hue {
    final h = math.atan2(b, a) * 180 / math.pi;
    return h < 0 ? h + 360 : h;
  }

  /// From OKLCH (hue in degrees).
  factory OkLab.lch(double l, double c, double hueDeg) {
    final h = hueDeg * math.pi / 180;
    return OkLab(l, c * math.cos(h), c * math.sin(h));
  }
}

/// sRGB (0xRRGGBB) -> OKLab.
OkLab toOkLab(int rgb) {
  final r = _toLin((rgb >> 16) & 255), g = _toLin((rgb >> 8) & 255), b = _toLin(rgb & 255);
  final l = _cbrt(0.4122214708 * r + 0.5363325363 * g + 0.0514459929 * b);
  final m = _cbrt(0.2119034982 * r + 0.6806995451 * g + 0.1073969566 * b);
  final s = _cbrt(0.0883024619 * r + 0.2817188376 * g + 0.6299787005 * b);
  return OkLab(
    0.2104542553 * l + 0.7936177850 * m - 0.0040720468 * s,
    1.9779984951 * l - 2.4285922050 * m + 0.4505937099 * s,
    0.0259040371 * l + 0.7827717662 * m - 0.8086757660 * s,
  );
}

/// Linear sRGB of an OKLab colour (unclamped).
List<double> _linear(OkLab c) {
  final l = math.pow(c.l + 0.3963377774 * c.a + 0.2158037573 * c.b, 3).toDouble();
  final m = math.pow(c.l - 0.1055613458 * c.a - 0.0638541728 * c.b, 3).toDouble();
  final s = math.pow(c.l - 0.0894841775 * c.a - 1.2914855480 * c.b, 3).toDouble();
  return [
    4.0767416621 * l - 3.3077115913 * m + 0.2309699292 * s,
    -1.2684380046 * l + 2.6097574011 * m - 0.3413193965 * s,
    -0.0041960863 * l - 0.7034186147 * m + 1.7076147010 * s,
  ];
}

/// OKLab -> sRGB 0xRRGGBB (clamped; use [_inGamut] to test first).
int fromOkLab(OkLab c) {
  final v = _linear(c);
  return (_fromLin(v[0]) << 16) | (_fromLin(v[1]) << 8) | _fromLin(v[2]);
}

bool _inGamut(OkLab c) {
  final v = _linear(c);
  return v.every((x) => x >= -0.002 && x <= 1.002);
}

/// Perceptual distance (Euclidean in OKLab) of two colours.
double colorDistance(int a, int b) {
  final x = toOkLab(a), y = toOkLab(b);
  final dl = x.l - y.l, da = x.a - y.a, db = x.b - y.b;
  return math.sqrt(dl * dl + da * da + db * db);
}

// ---------------------------------------------------------------- contrast

/// WCAG relative luminance.
double relativeLuminance(int rgb) =>
    0.2126 * _toLin((rgb >> 16) & 255) +
    0.7152 * _toLin((rgb >> 8) & 255) +
    0.0722 * _toLin(rgb & 255);

/// WCAG contrast ratio (1..21).
double contrastRatio(int a, int b) {
  final x = relativeLuminance(a), y = relativeLuminance(b);
  final hi = math.max(x, y), lo = math.min(x, y);
  return (hi + 0.05) / (lo + 0.05);
}

/// Contrast of white text on the solid fill [rgb].
double contrastWithWhite(int rgb) => contrastRatio(0xFFFFFF, rgb);

const _ink = 0x1B1B1F;

/// Label colour (ARGB) for text on the solid fill [fill]: white when it
/// reaches 4.5:1 (always the case for assigned colours), else whichever of
/// white / near-black reads better.
int textColorOn(String fill) {
  final c = parseHex(fill) ?? 0x808080;
  if (contrastWithWhite(c) >= minWhiteContrast) return 0xFFFFFFFF;
  return contrastRatio(_ink, c) > contrastWithWhite(c) ? argb(_ink) : 0xFFFFFFFF;
}

const _lightSurface = 0xFFFFFF, _darkSurface = 0x1E1E24;

int _mix(int a, int b, double t) {
  int ch(int s) => (((a >> s) & 255) * (1 - t) + ((b >> s) & 255) * t).round().clamp(0, 255);
  return (ch(16) << 16) | (ch(8) << 8) | ch(0);
}

/// Soft background (ARGB) for a "done" bar of colour [color]: the colour
/// washed into white (light) or into the dark surface (dark).
int tintFor(String color, Brightness brightness) {
  final c = parseHex(color) ?? 0x808080;
  return argb(
    brightness == Brightness.dark ? _mix(_darkSurface, c, 0.30) : _mix(_lightSurface, c, 0.14),
  );
}

/// Text / icon colour (ARGB) in the hue of [color] that reads on its
/// [tintFor] with at least 4.5:1 (darker in light mode, lighter in dark).
int onTintColor(String color, Brightness brightness) {
  final c = parseHex(color) ?? 0x808080;
  final bg = tintFor(color, brightness) & 0xFFFFFF;
  final lab = toOkLab(c);
  final dark = brightness == Brightness.dark;
  var l = dark ? math.max(lab.l, 0.75) : math.min(lab.l, 0.42);
  final step = dark ? 0.02 : -0.02;
  for (var i = 0; i < 40; i++) {
    final cand = fromOkLab(OkLab.lch(l, math.min(lab.chroma, 0.12), lab.hue));
    if (contrastRatio(cand, bg) >= minWhiteContrast) return argb(cand);
    l = (l + step).clamp(0.0, 1.0);
  }
  return dark ? 0xFFFFFFFF : argb(_ink);
}

// --------------------------------------------------------------- assignment

/// A session's colour, for conflict checks.
class SessionColor {
  const SessionColor(this.id, this.name, this.color);
  final String id, name;

  /// "#RRGGBB"
  final String color;
}

/// The closest existing colour and how close it is.
class ColorConflict {
  const ColorConflict(this.session, this.distance);
  final SessionColor session;
  final double distance;
  bool get exact => distance == 0;
}

class _Cand {
  const _Cand(this.rgb, this.lab);
  final int rgb;
  final OkLab lab;
}

/// Candidates (tier-major: lightness/chroma tiers, then golden-angle hues).
/// Only in-gamut colours with white contrast >= 4.5 and no near-grey.
final List<List<_Cand>> _tiers = () {
  const tiers = [
    (0.55, 0.17),
    (0.50, 0.16),
    (0.45, 0.14),
    (0.55, 0.11),
    (0.40, 0.12),
    (0.50, 0.10),
    (0.36, 0.10),
  ];
  return [
    for (final (l, c) in tiers)
      [
        for (var k = 0; k < 72; k++)
          ...() {
            final lab = OkLab.lch(l, c, (_baseHue + k * _goldenAngle) % 360);
            if (!_inGamut(lab)) return const <_Cand>[];
            final rgb = fromOkLab(lab);
            if (contrastWithWhite(rgb) < minWhiteContrast) return const <_Cand>[];
            return [_Cand(rgb, toOkLab(rgb))];
          }(),
      ],
  ];
}();

double _dist(OkLab x, OkLab y) {
  final dl = x.l - y.l, da = x.a - y.a, db = x.b - y.b;
  return math.sqrt(dl * dl + da * da + db * db);
}

double _minDist(OkLab c, List<OkLab> others) {
  var m = double.infinity;
  for (final o in others) {
    final d = _dist(c, o);
    if (d < m) m = d;
  }
  return m;
}

List<OkLab> _labs(Iterable<String?> colors) => [
  for (final c in colors)
    if (parseHex(c) case final rgb?) toOkLab(rgb),
];

/// A colour far from every colour in [existing] ("#RRGGBB" strings; junk is
/// ignored). Hue alternates in golden-angle order (blue, orange-red, green,
/// violet ...); the first candidate at distance >= [minDistance] wins, and
/// the requirement relaxes in 0.01 steps (down to 0.02) when the palette is
/// crowded; as a last resort the candidate with the largest distance wins.
/// Never an exact duplicate. Deterministic.
String assignColor(Iterable<String?> existing, {double minDistance = minColorDistance}) {
  final labs = _labs(existing);
  final taken = {
    for (final c in existing) ?parseHex(c),
  };
  for (var t = minDistance; t >= 0.02 - 1e-9; t -= 0.01) {
    for (final tier in _tiers) {
      for (final c in tier) {
        if (!taken.contains(c.rgb) && _minDist(c.lab, labs) >= t) return hexOf(c.rgb);
      }
    }
  }
  _Cand? best;
  var bestD = -1.0;
  for (final tier in _tiers) {
    for (final c in tier) {
      if (taken.contains(c.rgb)) continue;
      final d = _minDist(c.lab, labs);
      if (d > bestD) {
        bestD = d;
        best = c;
      }
    }
  }
  if (best != null) return hexOf(best.rgb);
  // Everything taken (absurdly many sessions): walk the grey-blue ramp.
  for (var i = 0; i < 0x10000; i++) {
    final rgb = 0x203040 + i * 3;
    if (!taken.contains(rgb)) return hexOf(rgb);
  }
  return hexOf(0x203040);
}

/// The closest session colour in [others] when it lies below [minDistance]
/// (exact duplicates have distance 0); null when [color] is distinct enough
/// from all of them (or invalid).
ColorConflict? isTooClose(
  String color,
  Iterable<SessionColor> others, {
  double minDistance = minColorDistance,
}) {
  final rgb = parseHex(color);
  if (rgb == null) return null;
  ColorConflict? best;
  for (final o in others) {
    final orgb = parseHex(o.color);
    if (orgb == null) continue;
    final d = colorDistance(rgb, orgb);
    if (d < minDistance && (best == null || d < best.distance)) best = ColorConflict(o, d);
  }
  return best;
}

/// A distinct colour as near as possible to the user's [color]: small hue /
/// lightness changes first (so it still feels like the same colour), else
/// [assignColor]. Always readable with white text.
String suggestAlternative(
  String color,
  Iterable<SessionColor> others, {
  double minDistance = minColorDistance,
}) {
  final rgb = parseHex(color);
  final labs = _labs([for (final o in others) o.color]);
  if (rgb == null) return assignColor([for (final o in others) o.color], minDistance: minDistance);
  final base = toOkLab(rgb);
  final found = <(double, int)>[];
  for (var dh = -180; dh <= 180; dh += 6) {
    for (final dl in const [0.0, -0.06, 0.06, -0.12, 0.12]) {
      for (final dc in const [0.0, 0.03]) {
        final lab = OkLab.lch(
          (base.l + dl).clamp(0.38, 0.62),
          math.max(0.10, base.chroma + dc).clamp(0.10, 0.20),
          (base.hue + dh) % 360,
        );
        if (!_inGamut(lab)) continue;
        final c = fromOkLab(lab);
        if (contrastWithWhite(c) < minWhiteContrast) continue;
        final l2 = toOkLab(c);
        if (_minDist(l2, labs) < minDistance) continue;
        found.add((_dist(l2, base), c));
      }
    }
  }
  if (found.isNotEmpty) {
    found.sort((a, b) => a.$1.compareTo(b.$1));
    return hexOf(found.first.$2);
  }
  return assignColor([for (final o in others) o.color], minDistance: minDistance);
}
