/// THE WHEEL (ADDENDUM Q): the pure math behind the Timeline wheel and the
/// horizontal streak week wheel. No widgets, no clock.
///
/// Model (0.9.1): a TREADMILL BELT seen from the side, not a ring. Items
/// (rows / day cells) are laid out flat along one axis in a [WheelStrip]
/// ("content" coordinates); the line in the middle of the viewport is the
/// CENTRE LINE. The whole viewport except a short END BAND at each edge is
/// the FLAT BELT: shown 1:1, no tilt, scale 1, opacity 1 - an ordinary list.
/// In each end band (radius R = [WheelStyle.band] of the viewport) the belt
/// rolls over a roller: a content distance s past the band start is turned
/// by phi = s / R and lands at R sin(phi) past it, and is gone after a
/// quarter turn - exactly at the viewport edge, as if it went under the
/// treadmill. The curve depends only on the screen position, never on how
/// many rows there are: a short list is a flat page.
///
/// 0.9.3: NOTHING ROTATES. An item over the roller keeps its middle on the
/// curve but is drawn upright: it only goes BACK (one uniform scale down,
/// to 1 - depthScale at the edge) and FADES; coming in from an end it grows
/// forward and fades in. Text, icons and lines always face the screen.
///
/// When the focused item is LARGE (today's card, an expanded bar) its
/// neighbours TUCK slightly behind it: every item at least one step away is
/// slid [WheelStyle.tuck] px towards the focus (flat, an overlap only) and
/// painted behind it. The tuck fades in with the focus size and is zero for
/// two items sharing the focus half way (the paint order can swap without a
/// visible pop).
///
/// [WheelStyle.flat] (reduced motion) flattens everything: identity
/// transforms, no fades, no tuck; snapping is unaffected.
library;

import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart' show Matrix4;

/// Which way the wheel turns.
enum WheelAxis { vertical, horizontal }

/// The look of one wheel. Every number is documented; the Timeline and the
/// week row instances live in lib/today/feel.dart.
@immutable
class WheelStyle {
  const WheelStyle({
    this.band = 0.1,
    this.minBand = 24,
    this.maxBand = 96,
    this.depthScale = 0.2,
    this.minOpacity = 0.0,
    this.fadePower = 1.4,
    this.cullOpacity = 0.035,
    this.tuck = 0,
    this.tuckAfter,
    this.tuckFrom = 160,
    this.tuckFull = 360,
    this.behindDim = 0,
    this.flat = false,
  }) : assert(band > 0 && band < 0.5);

  /// The ROLLER: the end band at each edge, this fraction of the viewport
  /// (clamped to [minBand]..[maxBand] px), is where the belt rolls away; its
  /// radius equals the band, so a quarter turn ends exactly at the edge.
  /// Everything between the two bands is the flat belt.
  final double band, minBand, maxBand;

  /// Roller radius (= end band) for a viewport [viewport] long.
  double rollerFor(double viewport) => (viewport * band).clamp(minBand, maxBand).clamp(0.0, viewport / 2).toDouble();

  /// How far an item goes BACK at the very end: uniform scale =
  /// 1 - depthScale * (1 - cos(roll)) (0.18 -> 0.82 at the edge).
  final double depthScale;

  /// Opacity at a quarter turn and the shape of the fade
  /// (opacity = 1 - (1 - minOpacity) * (roll / quarter turn)^fadePower).
  final double minOpacity, fadePower;

  /// Items fainter than this are not painted (nor hit); the fade is
  /// remapped so they reach zero exactly there (no popping).
  final double cullOpacity;

  /// Pixels the neighbours of a LARGE focused item tuck behind it (before
  /// it / after it; [tuckAfter] null = the same).
  final double tuck;
  final double? tuckAfter;

  /// Focus extents (px) where the tuck starts / reaches full strength.
  final double tuckFrom, tuckFull;

  /// Extra dimming of items rolling over the roller behind a large focused
  /// item (0..1; never on the flat belt).
  final double behindDim;

  /// Reduced motion: a flat list (still snaps).
  final bool flat;

  WheelStyle copyWith({bool? flat, double? tuck}) => WheelStyle(
    band: band,
    minBand: minBand,
    maxBand: maxBand,
    depthScale: depthScale,
    minOpacity: minOpacity,
    fadePower: fadePower,
    cullOpacity: cullOpacity,
    tuck: tuck ?? this.tuck,
    tuckAfter: tuck != null ? null : tuckAfter,
    tuckFrom: tuckFrom,
    tuckFull: tuckFull,
    behindDim: behindDim,
    flat: flat ?? this.flat,
  );
}

/// Items longer than this (and than twice the roller) are BIG CARDS: they
/// never go back as one piece, they slide on flat under the ends' fog.
const tallItem = 200.0;

/// Smooth 0..1 ramp (cubic Hermite).
double smoothstep(double x) {
  final t = x.clamp(0.0, 1.0);
  return t * t * (3 - 2 * t);
}

/// How strongly an item [depth] steps from the focus is tucked: 0 up to
/// half a step (two items sharing the focus never overlap), 1 from one step.
double tuckWeight(double depth) => smoothstep((depth - 0.5) / 0.5);

// ------------------------------------------------------------------ strip

/// Items laid out flat along the axis: extent of each item (its trailing gap
/// included) and the gap after it. The item at [originIndex] starts at 0
/// (earlier items have negative positions), so prepending items never moves
/// the others. An item's ANCHOR (its snap point) is the middle of the item
/// without its trailing gap.
class WheelStrip {
  WheelStrip({
    required List<Object> keys,
    required List<double> extents,
    List<double>? gaps,
    this.originIndex = 0,
  }) : keys = List.unmodifiable(keys),
       _extents = Float64List.fromList(extents),
       _gaps = Float64List.fromList(gaps ?? List<double>.filled(extents.length, 0)),
       _tops = Float64List(extents.length) {
    assert(keys.length == extents.length);
    assert(_gaps.length == extents.length);
    var y = 0.0;
    for (var i = originIndex - 1; i >= 0; i--) {
      y -= _extents[i];
      _tops[i] = y;
    }
    y = 0;
    for (var i = math.max(0, originIndex); i < extents.length; i++) {
      _tops[i] = y;
      y += _extents[i];
    }
  }

  static final empty = WheelStrip(keys: const [], extents: const []);

  final List<Object> keys;
  final Float64List _extents, _gaps, _tops;
  final int originIndex;
  Map<Object, int>? _index;

  int get length => keys.length;
  bool get isEmpty => keys.isEmpty;

  double top(int i) => _tops[i];
  double extent(int i) => _extents[i];
  double gap(int i) => _gaps[i];
  double bottom(int i) => _tops[i] + _extents[i];
  double anchor(int i) => _tops[i] + (_extents[i] - _gaps[i]) / 2;

  double get minAnchor => isEmpty ? 0 : anchor(0);
  double get maxAnchor => isEmpty ? 0 : anchor(length - 1);

  /// Index of [key], -1 when absent.
  int indexOfKey(Object key) => (_index ??= {for (var i = 0; i < length; i++) keys[i]: i})[key] ?? -1;

  /// Last item whose anchor is <= [p] (0 when [p] is above all of them).
  int floorAnchor(double p) {
    var lo = 0, hi = length - 1, r = 0;
    while (lo <= hi) {
      final m = (lo + hi) >> 1;
      if (anchor(m) <= p) {
        r = m;
        lo = m + 1;
      } else {
        hi = m - 1;
      }
    }
    return r;
  }

  /// The item nearest the centre line at offset [p] (the focus).
  int nearest(double p) {
    if (isEmpty) return -1;
    final k = floorAnchor(p);
    if (k + 1 < length && (anchor(k + 1) - p) < (p - anchor(k))) return k + 1;
    return k;
  }

  /// Fractional focus at [p]: k + t between the anchors of k and k + 1.
  double focusAt(double p) {
    if (length < 2) return 0;
    final k = floorAnchor(p);
    if (k >= length - 1) return (length - 1).toDouble();
    final a = anchor(k), b = anchor(k + 1);
    if (p <= a) return k.toDouble();
    return k + ((p - a) / (b - a)).clamp(0.0, 1.0);
  }

  /// First item whose end is below content position [y].
  int indexAt(double y) {
    var lo = 0, hi = length - 1, r = length - 1;
    while (lo <= hi) {
      final m = (lo + hi) >> 1;
      if (bottom(m) > y) {
        r = m;
        hi = m - 1;
      } else {
        lo = m + 1;
      }
    }
    return r;
  }

  /// Anchors of the items within [radius] px of [p] (snap candidates).
  List<double> anchorsNear(double p, double radius) {
    if (isEmpty) return const [];
    final a = indexAt(p - radius), b = indexAt(p + radius);
    return [for (var i = math.max(0, a - 1); i <= math.min(length - 1, b + 1); i++) anchor(i)];
  }
}

// ----------------------------------------------------------------- items

/// Where one item lands on screen in a frame. Positions are along the axis,
/// relative to the centre line ([center] < 0 = above / left of it).
class WheelItem {
  WheelItem({
    required this.index,
    required this.extent,
    required this.center,
    required this.scale,
    required this.opacity,
    required this.depth,
    required this.tucked,
  });

  final int index;

  /// Flat extent of the item (layout).
  final double extent;

  /// Screen centre along the axis (after the tuck).
  final double center;

  /// UNIFORM scale (0.9.3): 1 on the flat belt, smaller as the item goes
  /// back over the end. Never a rotation, skew or perspective: the content
  /// always faces the screen, crisp.
  final double scale;

  /// Extent on screen.
  double get projected => extent * scale;

  final double opacity;

  /// Steps from the (fractional) focus; paint far ones first.
  final double depth;

  /// Pixels pulled towards the focus.
  final double tucked;

  /// Visible span along the axis (not covered by items in front).
  late double visStart = start, visEnd = end;

  double get start => center - projected / 2;
  double get end => center + projected / 2;

  /// Painted at all.
  bool get shown => projected >= 0.5 && opacity > 0;

  /// The paint transform of an item of cross-axis size [cross] in a
  /// viewport whose centre line is at [mid] (along the axis) for [axis]:
  /// a translation and ONE uniform scale about the item's centre - a pure
  /// 2D similarity, so text, icons and lines are never rotated or skewed.
  Matrix4 matrix({required double cross, required double mid, required WheelAxis axis}) {
    final m = Matrix4.identity();
    if (axis == WheelAxis.vertical) {
      m.translateByDouble(cross / 2, mid + center, 0, 1);
      m.scaleByDouble(scale, scale, 1, 1);
      m.translateByDouble(-cross / 2, -extent / 2, 0, 1);
    } else {
      m.translateByDouble(mid + center, cross / 2, 0, 1);
      m.scaleByDouble(scale, scale, 1, 1);
      m.translateByDouble(-extent / 2, -cross / 2, 0, 1);
    }
    return m;
  }
}

/// One frame of the wheel: the item transforms for scroll offset [pixels].
class WheelFrame {
  WheelFrame._({
    required this.pixels,
    required this.focus,
    required this.flatHalf,
    required this.roller,
    required this.tuck,
    required this.flat,
    required this.items,
  });

  final double pixels;

  /// Fractional index of the focus.
  final double focus;

  /// The flat belt: [-flatHalf, flatHalf] around the centre line (screen =
  /// content, 1:1). Beyond it the belt rolls over a roller of radius
  /// [roller] and is gone a quarter turn later, at the viewport edge.
  final double flatHalf, roller;

  /// Pixels the neighbours tuck behind the focus in this frame.
  final double tuck;

  final bool flat;

  /// Items in index order (only the requested range).
  final List<WheelItem> items;

  /// Paint order: far items first, the focus last (it is in front).
  List<WheelItem> get paintOrder => [...items.where((i) => i.shown)]..sort((a, b) => b.depth.compareTo(a.depth));

  WheelItem? item(int index) {
    if (items.isEmpty) return null;
    final i = index - items.first.index;
    return i >= 0 && i < items.length ? items[i] : null;
  }

  /// Roll angle (0 on the flat belt, up to a quarter turn) at content
  /// offset [u] (relative to the centre line).
  double rollAt(double u) {
    if (flat) return 0;
    final s = u.abs() - flatHalf;
    if (s <= 0) return 0;
    return math.min(math.pi / 2, s / roller);
  }

  /// Screen position (relative to the centre line) of content offset [u]
  /// (relative to the centre line): the point mapping. 1:1 on the flat belt,
  /// then flatHalf + roller * sin(roll) over the roller.
  double project(double u) {
    if (flat || u.abs() <= flatHalf) return u;
    return u.sign * (flatHalf + roller * math.sin(rollAt(u)));
  }

  /// Local compression (cosine of the roll) at content offset [u].
  double slope(double u) => math.cos(rollAt(u));
}

/// Computes the frame for [strip] at [pixels] in a viewport [viewport] px
/// long (along the axis), for items [from]..[to] (default all).
WheelFrame solveWheel({
  required WheelStrip strip,
  required double pixels,
  required double viewport,
  required WheelStyle style,
  int? from,
  int? to,
}) {
  final n = strip.length;
  final half = viewport / 2;
  // The belt: a fixed band at each end rolls; NOTHING else depends on the
  // rows (how many there are, how far from the centre).
  final roller = style.rollerFor(viewport);
  final flatHalf = math.max(0.0, half - roller);
  if (n == 0) {
    return WheelFrame._(pixels: pixels, focus: 0, flatHalf: flatHalf, roller: roller, tuck: 0, flat: style.flat, items: const []);
  }
  final f = strip.focusAt(pixels);
  final k = f.floor().clamp(0, n - 1), k2 = math.min(n - 1, k + 1);
  final t = f - k;
  // The focus size only decides whether neighbours tuck behind it.
  double ext(int i) => strip.extent(i) - strip.gap(i);
  final size = ext(k) + (ext(k2) - ext(k)) * t;
  final phi = style.flat ? 0.0 : smoothstep((size - style.tuckFrom) / math.max(1, style.tuckFull - style.tuckFrom));
  final tuck = style.tuck * phi;
  final tuckA = (style.tuckAfter ?? style.tuck) * phi;
  final frame = WheelFrame._(
    pixels: pixels,
    focus: f,
    flatHalf: flatHalf,
    roller: roller,
    tuck: tuck,
    flat: style.flat,
    items: [],
  );
  final a = math.max(0, from ?? 0), b = math.min(n - 1, to ?? n - 1);
  for (var i = a; i <= b; i++) {
    final e = strip.extent(i);
    final u0 = strip.top(i) - pixels, u1 = u0 + e;
    final depth = (i - f).abs();
    if (style.flat) {
      frame.items.add(
        WheelItem(
          index: i,
          extent: e,
          center: (u0 + u1) / 2,
          scale: 1,
          opacity: 1,
          depth: depth,
          tucked: 0,
        ),
      );
      continue;
    }
    final side = (u0 + u1) / 2 < 0 ? -1.0 : 1.0;
    // The tuck slides a neighbour (flat) under the focused card, in content
    // space: on the belt it is a plain overlap, never a tilt.
    final w = tuckWeight(depth);
    final shift = (side < 0 ? tuck : tuckA) * w;
    final v0 = u0 - side * shift, v1 = u1 - side * shift;
    final onBelt = v0 >= -flatHalf && v1 <= flatHalf;
    // A BIG card cannot go back as one piece: it slides on flat and goes
    // under the end band's fog. Ordinary rows always go back.
    final tall = e > math.max(2 * roller, tallItem);
    if (onBelt || tall) {
      // The flat belt: exactly an ordinary list row.
      frame.items.add(
        WheelItem(
          index: i,
          extent: e,
          center: (v0 + v1) / 2,
          scale: 1,
          opacity: 1,
          depth: depth,
          tucked: shift,
        ),
      );
      continue;
    }
    // Over the end: the item's NEAR edge (the one facing the centre) follows
    // the roller - while it is still on the belt the item is simply flat and
    // whole - and the item only moves BACK (a uniform scale down about that
    // edge) and fades. It stays upright and undistorted.
    final near = side < 0 ? v1 : v0;
    final roll = frame.rollAt(near) / (math.pi / 2);
    final scale = 1 - style.depthScale * (1 - frame.slope(near).clamp(0.0, 1.0));
    final raw = (1 - (1 - style.minOpacity) * math.pow(roll, style.fadePower).toDouble()) * (1 - style.behindDim * phi * w);
    // Remapped so an item fades smoothly to nothing at the cull level
    // instead of popping out.
    final opacity = ((raw - style.cullOpacity) / (1 - style.cullOpacity)).clamp(0.0, 1.0);
    frame.items.add(
      WheelItem(
        index: i,
        extent: e,
        center: frame.project(near) + side * e * scale / 2,
        scale: scale,
        opacity: opacity,
        depth: depth,
        tucked: shift,
      ),
    );
  }
  _cover(frame);
  return frame;
}

/// Visible spans: items in front (nearer the focus) cover the near side of
/// the items behind them.
void _cover(WheelFrame frame) {
  final order = [...frame.items.where((i) => i.shown)]..sort((a, b) => a.depth.compareTo(b.depth));
  var lo = double.infinity, hi = double.negativeInfinity;
  final focus = frame.focus;
  for (final it in order) {
    if (lo.isFinite) {
      if (it.index < focus) {
        it.visEnd = math.max(it.start, math.min(it.end, lo));
      } else {
        it.visStart = math.min(it.end, math.max(it.start, hi));
      }
    }
    lo = math.min(lo, it.start);
    hi = math.max(hi, it.end);
  }
}

/// Items worth building around [pixels]: everything whose content lies
/// within the reach of the curve (beyond it items are culled anyway).
({int from, int to}) wheelRange({
  required WheelStrip strip,
  required double pixels,
  required double viewport,
  required WheelStyle style,
  int margin = 1,
}) {
  if (strip.isEmpty) return (from: 0, to: -1);
  final roller = style.rollerFor(viewport);
  // The belt is gone a quarter turn over the roller (plus what tucks in).
  final reach = style.flat
      ? viewport / 2 + 40
      : math.max(0.0, viewport / 2 - roller) + roller * math.pi / 2 + math.max(style.tuck, style.tuckAfter ?? 0);
  final a = strip.indexAt(pixels - reach), b = strip.indexAt(pixels + reach);
  return (from: math.max(0, a - margin), to: math.min(strip.length - 1, b + margin));
}
