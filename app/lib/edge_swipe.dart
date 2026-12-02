import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';

/// Android's back gesture starts at the screen edges: swipes that begin
/// within this many dp of either edge are ignored by the app (ADDENDUM H).
const kEdgeGuard = 32.0;

/// True when a gesture whose pointer went down at [globalX] started in the
/// back-gesture zone of a screen [screenWidth] wide.
bool startsAtScreenEdge(double globalX, double screenWidth, {double edge = kEdgeGuard}) =>
    globalX < edge || globalX > screenWidth - edge;

/// Pointer-down x of a drag start (DragStartBehavior.down) -> edge test.
bool dragStartsAtEdge(BuildContext context, DragStartDetails d) =>
    startsAtScreenEdge(d.globalPosition.dx, MediaQuery.sizeOf(context).width);

/// Horizontal swipe actions on a card: the card follows the finger, then
/// springs back. Past [threshold] of the width (or a fling) swiping RIGHT
/// calls [onRight], LEFT calls [onLeft]. Never removes anything. Swipes
/// starting at the screen edge are ignored.
class SwipeActions extends StatefulWidget {
  const SwipeActions({
    super.key,
    required this.child,
    required this.onRight,
    required this.onLeft,
    required this.rightBackground,
    required this.leftBackground,
    this.threshold = 0.35,
    this.enabled = true,
  });
  final Widget child, rightBackground, leftBackground;
  final VoidCallback onRight, onLeft;
  final double threshold;

  /// False: no swipe (the child's own horizontal gestures win, e.g. the set
  /// bars of an open exercise). The tree keeps its shape, so state survives.
  final bool enabled;

  @override
  State<SwipeActions> createState() => _SwipeActionsState();
}

class _SwipeActionsState extends State<SwipeActions> with SingleTickerProviderStateMixin {
  late final AnimationController _back = AnimationController(vsync: this, duration: const Duration(milliseconds: 200))
    ..addListener(() => setState(() => _dx = _from * (1 - Curves.easeOut.transform(_back.value))));
  double _dx = 0, _from = 0;
  bool _ignored = false;

  @override
  void dispose() {
    _back.dispose();
    super.dispose();
  }

  void _end(DragEndDetails d) {
    if (_ignored) return;
    final w = context.size?.width ?? 1;
    final v = d.primaryVelocity ?? 0;
    if (_dx > w * widget.threshold || (v > 900 && _dx > 24)) {
      widget.onRight();
    } else if (_dx < -w * widget.threshold || (v < -900 && _dx < -24)) {
      widget.onLeft();
    }
    _from = _dx;
    _back.forward(from: 0);
  }

  @override
  Widget build(BuildContext context) => GestureDetector(
    dragStartBehavior: DragStartBehavior.down, // start = pointer-down position
    onHorizontalDragStart: !widget.enabled
        ? null
        : (d) {
            _back.stop();
            _ignored = dragStartsAtEdge(context, d);
          },
    onHorizontalDragUpdate: !widget.enabled
        ? null
        : (d) {
            if (!_ignored) setState(() => _dx += d.delta.dx);
          },
    onHorizontalDragEnd: !widget.enabled ? null : _end,
    onHorizontalDragCancel: !widget.enabled
        ? null
        : () {
            _from = _dx;
            _back.forward(from: 0);
          },
    child: ClipRect(
      child: Stack(
        children: [
          if (_dx != 0) Positioned.fill(child: _dx > 0 ? widget.rightBackground : widget.leftBackground),
          Transform.translate(offset: Offset(_dx, 0), child: widget.child),
        ],
      ),
    ),
  );
}
