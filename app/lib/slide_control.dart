import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';

import 'edge_swipe.dart';
import 'haptics.dart';

/// Pure slide-to-confirm logic (unit-tested): the thumb position as a
/// fraction 0..1 of the track. Completes only when dragged to [threshold];
/// releasing earlier snaps back (cancel).
class SlideProgress {
  SlideProgress({this.threshold = 0.92});
  final double threshold;
  double value = 0;
  bool completed = false;

  /// Moves the thumb by [dx] px on a track with [travel] px of play.
  /// Returns true exactly once: on the move that reaches the threshold.
  bool drag(double dx, double travel) {
    if (completed || travel <= 0) return false;
    value = (value + dx / travel).clamp(0.0, 1.0);
    if (value < threshold) return false;
    value = 1;
    completed = true;
    return true;
  }

  /// Finger lifted: short of the threshold = cancel (snap back).
  void release() {
    if (!completed) value = 0;
  }

  void reset() {
    value = 0;
    completed = false;
  }
}

/// Full-width "slide to ..." bar: drag the round thumb left-to-right all
/// the way to fire [onCompleted] (heavy haptic). Early release snaps back.
class SlideAction extends StatefulWidget {
  const SlideAction({
    super.key,
    required this.label,
    required this.color,
    required this.icon,
    required this.onCompleted,
    this.enabled = true,
    this.height = 72,
    this.iconColor = Colors.white,
    this.fontSize = 20,
  });
  final String label;
  final Color color;
  final IconData icon;
  final Future<void> Function() onCompleted;
  final bool enabled;
  final double height;

  /// Glyph on the thumb (white by default; a colour on a white thumb).
  final Color iconColor;
  final double fontSize;

  @override
  State<SlideAction> createState() => _SlideActionState();
}

class _SlideActionState extends State<SlideAction> with SingleTickerProviderStateMixin {
  final _p = SlideProgress();
  bool _edge = false; // drag started in the back-gesture zone: ignored
  late final _c = AnimationController(vsync: this, duration: const Duration(milliseconds: 220));

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  Future<void> _update(DragUpdateDetails d, double travel) async {
    if (_edge) return;
    if (!widget.enabled || !_p.drag(d.delta.dx, travel)) {
      _c.value = _p.value;
      return;
    }
    _c.value = 1;
    Haptics.play(HapticEvent.slideComplete);
    try {
      await widget.onCompleted();
    } finally {
      // Still on screen (e.g. the action was refused): offer it again.
      if (mounted) {
        _p.reset();
        _c.animateTo(0);
      }
    }
  }

  void _end() {
    if (_p.completed) return;
    _p.release();
    _c.animateTo(0, curve: Curves.easeOutBack);
  }

  @override
  Widget build(BuildContext context) {
    final h = widget.height, thumb = h - 12;
    final fg = widget.enabled ? widget.color : Colors.grey;
    return Semantics(
      button: true,
      label: widget.label,
      child: LayoutBuilder(
        builder: (context, box) {
          final travel = box.maxWidth - thumb - 12;
          return AnimatedBuilder(
            animation: _c,
            builder: (context, _) {
              final x = _c.value.clamp(0.0, 1.0) * travel;
              return Container(
                height: h,
                decoration: BoxDecoration(
                  color: fg.withValues(alpha: 0.18),
                  borderRadius: BorderRadius.circular(h / 2),
                  border: Border.all(color: fg, width: 2),
                ),
                child: Stack(
                  children: [
                    // Trail behind the thumb.
                    Positioned(
                      left: 0,
                      top: 0,
                      bottom: 0,
                      width: x + thumb + 12,
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          color: fg.withValues(alpha: 0.35),
                          borderRadius: BorderRadius.circular(h / 2),
                        ),
                      ),
                    ),
                    Center(
                      child: Padding(
                        padding: EdgeInsets.only(left: thumb),
                        child: Opacity(
                          opacity: (1 - _c.value * 1.5).clamp(0.0, 1.0),
                          child: Text(
                            '${widget.label}  >>>',
                            maxLines: 1,
                            overflow: TextOverflow.fade,
                            softWrap: false,
                            style: TextStyle(
                              fontSize: widget.fontSize,
                              fontWeight: FontWeight.bold,
                              color: fg,
                              letterSpacing: 0.6,
                            ),
                          ),
                        ),
                      ),
                    ),
                    Positioned(
                      left: 4 + x,
                      top: 4,
                      child: GestureDetector(
                        key: const ValueKey('slide-thumb'),
                        behavior: HitTestBehavior.opaque,
                        dragStartBehavior: DragStartBehavior.down,
                        onHorizontalDragStart: (d) => _edge = dragStartsAtEdge(context, d),
                        onHorizontalDragUpdate: (d) => _update(d, travel),
                        onHorizontalDragEnd: (_) => _end(),
                        onHorizontalDragCancel: _end,
                        child: Container(
                          width: thumb,
                          height: thumb,
                          decoration: BoxDecoration(
                            color: fg,
                            shape: BoxShape.circle,
                            boxShadow: const [BoxShadow(blurRadius: 4, color: Colors.black26)],
                          ),
                          child: Icon(widget.icon, color: widget.iconColor, size: thumb * 0.6),
                        ),
                      ),
                    ),
                  ],
                ),
              );
            },
          );
        },
      ),
    );
  }
}
