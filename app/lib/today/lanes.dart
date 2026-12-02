/// The COLOUR LANE gutter of the Timeline (ADDENDUM L-2 / L-3, on the 0.9
/// belt of ADDENDUM Q). One painter draws every rail behind the rows. Since
/// 0.9.4 the lanes are STRAIGHT again: each lane is a vertical line at its
/// slot's x from its first to its last bar (round caps exactly there, open
/// ends running off the visible rows), fading with the rows at the belt's
/// ends; each bar gets a straight horizontal connector from its lane's node
/// dot to the bar's edge (hidden where the row is tucked behind the card).
library;

import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';

import '../session_style.dart' show sessionColor;
import '../timeline/lane_engine.dart';
import '../wheel/wheel_math.dart';
import '../wheel/wheel_view.dart';

/// Horizontal geometry of the gutter for [slots] lanes ([slots] may be
/// fractional while the gutter animates between widths).
@immutable
class LaneLayout {
  const LaneLayout(this.slots);
  final double slots;

  /// Lanes that may be drawn.
  int get count => slots.ceil();

  /// Space before the first lane.
  static const lead = 14.0;

  /// Space between the last lane and the bars.
  static const gap = 10.0;

  /// Outer margin when there are no lanes (and on the right).
  static const margin = 16.0;

  static const stroke = 3.0;

  double get spacing => laneSpacing(count);

  /// Lanes only (<= 72 dp).
  double get gutter => spacing * slots;

  /// Where the bars start (no lanes: just the margin).
  double get contentLeft {
    if (slots <= 0) return margin;
    final full = lead + gutter + gap;
    if (slots >= 1) return full;
    return margin + (full - margin) * slots; // 0 -> 1 lane, animated
  }

  double xOf(int slot) => lead + spacing * (slot + 0.5);

  bool shows(int slot) => slot >= 0 && slot < count;

  @override
  bool operator ==(Object other) => other is LaneLayout && other.slots == slots;

  @override
  int get hashCode => slots.hashCode;
}

/// The lanes of one day and which piece (row) of the day holds the first /
/// last bar of each session (caps end exactly there).
class DayLanes {
  DayLanes(this.cells, List<String?> pieceSessions) {
    for (var i = 0; i < pieceSessions.length; i++) {
      final s = pieceSessions[i];
      if (s == null) continue;
      _first.putIfAbsent(s, () => i);
      _last[s] = i;
    }
  }

  static final empty = DayLanes(const [], const []);

  final List<LaneCell> cells;
  final _first = <String, int>{}, _last = <String, int>{};

  int? firstPiece(String? session) => session == null ? null : _first[session];
  int? lastPiece(String? session) => session == null ? null : _last[session];

  /// Does slot [slot]'s rail enter piece [piece] from above / leave it
  /// below (through the piece's node)?
  ({bool above, bool below}) railAt(int slot, int piece) {
    if (slot < 0 || slot >= cells.length) return (above: false, below: false);
    final c = cells[slot];
    final first = firstPiece(c.sessionId), last = lastPiece(c.sessionId);
    switch (c.kind) {
      case LaneKind.passes:
        return (above: true, below: true);
      case LaneKind.starts:
        if (first == null) return (above: true, below: true);
        return (above: piece > first, below: piece >= first);
      case LaneKind.ends:
        if (last == null) return (above: true, below: true);
        return (above: piece <= last, below: piece < last);
      case LaneKind.startsEnds:
        if (first == null || last == null) return (above: false, below: false);
        return (above: piece > first && piece <= last, below: piece >= first && piece < last);
      case LaneKind.none:
      case LaneKind.dot:
        return (above: false, below: false);
    }
  }
}

/// How a node looks where a bar meets its lane.
enum NodeStyle { filled, hollow, none }

/// A connector from a lane (or a short stub) to the bar's left edge.
@immutable
class Connector {
  const Connector({required this.color, required this.slot, this.node = NodeStyle.filled});
  final Color color;

  /// Gutter slot of the bar's session (-1 = no lane: a short stub).
  final int slot;
  final NodeStyle node;
}

/// What one wheel row contributes to the gutter.
class RowLanes {
  const RowLanes({required this.lanes, required this.piece, this.connector, this.session});
  final DayLanes lanes;

  /// Index of the row among its day's rows.
  final int piece;
  final Connector? connector;

  /// The row's session (its lane is drawn at full strength when focused).
  final String? session;

  ({bool above, bool below}) rail(int slot) => lanes.railAt(slot, piece);

  LaneCell? cell(int slot) => slot < lanes.cells.length ? lanes.cells[slot] : null;
}

class _Pt {
  _Pt(this.p, this.alpha);
  final Offset p;
  final double alpha;
}

/// The belt's ends: a soft fade to the background over each end band, so
/// whatever goes over the roller (or a big card sliding under it) fades out
/// of sight instead of being cut by the viewport edge.
class BeltFog extends WheelPainter {
  Color _surface = Colors.white;

  set surface(Color c) {
    if (c == _surface) return;
    _surface = c;
    notifyListeners();
  }

  @override
  void paint(Canvas canvas, Size size, WheelFrame frame, WheelGeometry g) {
    if (frame.flat || frame.roller <= 0) return;
    final band = math.min(frame.roller * 0.85, size.height / 2);
    final solid = _surface, clear = _surface.withValues(alpha: 0);
    canvas.drawRect(
      Rect.fromLTWH(0, 0, size.width, band),
      Paint()..shader = ui.Gradient.linear(Offset.zero, Offset(0, band), [solid, clear], [0.08, 1]),
    );
    canvas.drawRect(
      Rect.fromLTWH(0, size.height - band, size.width, band),
      Paint()..shader = ui.Gradient.linear(Offset(0, size.height), Offset(0, size.height - band), [solid, clear], [0.08, 1]),
    );
  }
}

/// Draws the rails (straight vertical lines), straight connectors and node
/// dots of the visible rows; everything fades with its row.
class WheelLanePainter extends WheelPainter {
  RowLanes? Function(int index) _infoOf = _none;
  double Function(int index) _nodeOf = _zero;
  LaneLayout _layout = const LaneLayout(0);
  Color _surface = Colors.white;
  String? _focus;

  static RowLanes? _none(int i) => null;
  static double _zero(int i) => 0;

  LaneLayout get layout => _layout;

  void update({
    required RowLanes? Function(int index) infoOf,
    required double Function(int index) nodeOf,
    required LaneLayout layout,
    required Color surface,
    required String? focus,
  }) {
    final changed = layout != _layout || surface != _surface || focus != _focus;
    _infoOf = infoOf;
    _nodeOf = nodeOf;
    _layout = layout;
    _surface = surface;
    _focus = focus;
    if (changed) notifyListeners();
  }

  /// Rows changed (new data): repaint.
  void refresh() => notifyListeners();

  Color _laneColor(LaneCell c) {
    var base = sessionColor(c.color);
    if (_surface.computeLuminance() < 0.2) base = Color.lerp(base, Colors.white, 0.18)!; // dark mode
    return base;
  }

  @override
  void paint(Canvas canvas, Size size, WheelFrame frame, WheelGeometry g) {
    final items = [
      for (final it in frame.items)
        if (it.shown && g.matrices.containsKey(it.index)) it,
    ];
    if (items.isEmpty) return;
    final mid = g.mid;

    // 0.9.4: STRAIGHT lanes. A lane keeps its x everywhere (a vertical
    // line); only its height follows the rows (and it fades with them).
    Offset at(WheelItem it, double x, double y) {
      final p = g.map(it.index, Offset(x, y))!;
      final sy = (p.dy - mid).clamp(it.visStart, math.max(it.visStart, it.visEnd));
      return Offset(x, sy + mid);
    }

    final layout = _layout;
    for (var slot = 0; slot < layout.count; slot++) {
      final x = layout.xOf(slot);
      var run = <_Pt>[];
      LaneCell? runCell;
      void close() {
        if (run.length >= 2 && runCell != null) _drawRail(canvas, run, runCell!, slot);
        run = <_Pt>[];
        runCell = null;
      }

      for (var k = 0; k < items.length; k++) {
        final it = items[k];
        final info = _infoOf(it.index);
        final r = info?.rail(slot) ?? (above: false, below: false);
        if (info == null || (!r.above && !r.below)) {
          close();
          continue;
        }
        final cell = info.cell(slot);
        if (cell == null || cell.isEmpty) {
          close();
          continue;
        }
        final alpha = it.opacity;
        if (r.above) {
          final prev = k > 0 ? items[k - 1] : null;
          final joined = run.isNotEmpty && prev != null && prev.index == it.index - 1 && runCell?.sessionId == cell.sessionId;
          if (!joined) {
            close();
            run.add(_Pt(at(it, x, 0), alpha)); // from beyond: the row's top edge
          }
        } else {
          close();
        }
        runCell = cell;
        // One point per row (its node), all on the same vertical line.
        run.add(_Pt(at(it, x, _nodeOf(it.index)), alpha));
        if (!r.below) {
          close();
          continue;
        }
        final next = k + 1 < items.length ? items[k + 1] : null;
        if (next == null || next.index != it.index + 1) {
          run.add(_Pt(at(it, x, it.extent), alpha)); // to beyond: the bottom edge
          close();
        }
      }
      close();
    }

    // Connectors and nodes on top of the rails.
    for (final it in items) {
      final info = _infoOf(it.index);
      final c = info?.connector;
      if (info == null || c == null) continue;
      final y = _nodeOf(it.index);
      final p = g.map(it.index, Offset(0, y))!;
      final sy = p.dy - mid;
      if (sy < it.visStart - 1 || sy > it.visEnd + 1) continue; // tucked behind the focus
      _drawConnector(canvas, it, g, c, y);
    }
  }

  void _drawRail(Canvas canvas, List<_Pt> raw, LaneCell cell, int slot) {
    final focus = cell.sessionId == _focus;
    final base = _laneColor(cell);
    // Strictly downwards (tucked rows can repeat a point).
    final pts = <_Pt>[];
    for (final p in raw) {
      if (pts.isEmpty || p.p.dy > pts.last.p.dy + 0.75) pts.add(p);
    }
    if (pts.length < 2) return;
    // One straight vertical line from the first point to the last.
    final path = Path()
      ..moveTo(pts.first.p.dx, pts.first.p.dy)
      ..lineTo(pts.last.p.dx, pts.last.p.dy);
    final top = pts.first.p.dy, bottom = pts.last.p.dy;
    final k = focus ? 1.0 : 0.8;
    final paint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = LaneLayout.stroke
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round
      ..isAntiAlias = true;
    if ((bottom - top).abs() < 1) {
      paint.color = base.withValues(alpha: k * pts.first.alpha);
    } else {
      var last = 0.0;
      final stops = <double>[
        for (final p in pts) last = math.max(last, ((p.p.dy - top) / (bottom - top)).clamp(0.0, 1.0)),
      ];
      paint.shader = ui.Gradient.linear(
        Offset(0, top),
        Offset(0, bottom),
        [for (final p in pts) base.withValues(alpha: k * p.alpha)],
        stops,
      );
    }
    canvas.drawPath(path, paint);
  }

  /// A straight horizontal connector from the lane's node to the bar's left
  /// edge, and a simple round node dot on the lane.
  void _drawConnector(Canvas canvas, WheelItem it, WheelGeometry g, Connector c, double y) {
    final layout = _layout;
    final end = layout.contentLeft + 1; // tucks under the bar's edge
    final hasLane = layout.shows(c.slot);
    final b = g.map(it.index, Offset(end, y))!;
    // The lane stays vertical at its x; the bar's edge moves in as the row
    // goes back - the connector simply spans the difference.
    final a = Offset(hasLane ? layout.xOf(c.slot) : b.dx - 9, b.dy);
    final alpha = it.opacity;
    final surface = _surface.withValues(alpha: alpha);
    final col = c.color.withValues(alpha: alpha);
    // A surface-coloured bridge: lanes to the right pass UNDER the connector.
    if (hasLane && (b.dx - a.dx) > 8) {
      canvas.drawLine(
        Offset(a.dx + 6, a.dy),
        b,
        Paint()
          ..color = surface
          ..strokeWidth = LaneLayout.stroke + 4,
      );
    }
    canvas.drawLine(
      a,
      b,
      Paint()
        ..color = col
        ..strokeWidth = LaneLayout.stroke
        ..strokeCap = StrokeCap.round,
    );
    if (c.node == NodeStyle.none) return;
    final big = hasLane ? 6.0 : 4.5;
    canvas.drawCircle(a, big + 1.75, Paint()..color = surface);
    canvas.drawCircle(a, big, Paint()..color = col);
    if (c.node == NodeStyle.hollow) canvas.drawCircle(a, big - 2.5, Paint()..color = surface);
  }
}
