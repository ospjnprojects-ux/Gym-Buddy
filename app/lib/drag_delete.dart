import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'haptics.dart';

/// What a dragged card deletes when dropped on the dustbin. [onDelete] owns
/// any confirm dialog and the Undo snackbar.
class DeleteIntent {
  const DeleteIntent(this.label, this.onDelete);
  final String label;
  final FutureOr<void> Function() onDelete;
}

/// Pixels to scroll per tick while a dragged card is held at [y] (global)
/// over a vertical viewport spanning [top]..[bottom]. Negative = up.
/// Over the dustbin (above [top]) nothing scrolls; below [bottom] (the
/// bottom bars) scrolls down at full speed.
double autoScrollStep(
  double y,
  double top,
  double bottom, {
  double zone = 72,
  double maxStep = 18,
}) {
  if (bottom <= top || y < top) return 0;
  if (y >= bottom) return maxStep;
  final z = math.min(zone, (bottom - top) / 3);
  if (z <= 0) return 0;
  if (y < top + z) return -maxStep * (1 - (y - top) / z);
  if (y > bottom - z) return maxStep * (1 - (bottom - y) / z);
  return 0;
}

/// Drag state of one screen: whether a card is being dragged and whether it
/// is over the bin. Pure logic (unit-tested); the widgets only render it.
class DragDeleteController extends ChangeNotifier {
  int _active = 0;
  bool _overBin = false;

  bool get dragging => _active > 0;
  bool get overBin => _overBin;

  void begin() {
    _active++;
    notifyListeners();
  }

  /// Returns true only on the transition into the bin (fire the haptic once).
  bool enter() {
    if (!dragging || _overBin) return false;
    _overBin = true;
    notifyListeners();
    return true;
  }

  void leave() {
    if (!_overBin) return;
    _overBin = false;
    notifyListeners();
  }

  /// Drag finished anywhere (dropped elsewhere = no-op for the data).
  void end() {
    if (_active > 0) _active--;
    if (_active == 0) _overBin = false;
    notifyListeners();
  }

  /// Dropped on the bin: run the delete. The drag itself ends via [end].
  Future<void> accept(DeleteIntent intent) async {
    _overBin = false;
    notifyListeners();
    await intent.onDelete();
  }
}

/// Wraps a screen. While a [DeleteDraggable] below it is dragged, a dustbin
/// slides in at the top of the screen; dropping a card on it deletes it.
/// Also auto-scrolls the card's list when the finger rests near its edges.
/// With [inlineHeight] it is a small section bin instead (e.g. above the set
/// strip): it covers the top [inlineHeight] px of [child], no auto-scroll.
class DustbinScope extends StatefulWidget {
  const DustbinScope({super.key, required this.child, this.controller, this.inlineHeight});
  final Widget child;
  final DragDeleteController? controller;
  final double? inlineHeight;

  static DustbinScopeState? maybeOf(BuildContext context) =>
      context.findAncestorStateOfType<DustbinScopeState>();

  @override
  State<DustbinScope> createState() => DustbinScopeState();
}

class DustbinScopeState extends State<DustbinScope> {
  late final DragDeleteController _c = widget.controller ?? DragDeleteController();
  final _binKey = GlobalKey();
  ScrollableState? _scrollable;
  double? _pointerY;
  Timer? _ticker;

  DragDeleteController get controller => _c;

  @override
  void initState() {
    super.initState();
    _c.addListener(_changed);
  }

  @override
  void dispose() {
    _ticker?.cancel();
    _c.removeListener(_changed);
    if (widget.controller == null) _c.dispose();
    super.dispose();
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  void begin(ScrollableState? scrollable) {
    if (!mounted) return;
    _scrollable = widget.inlineHeight == null ? scrollable : null;
    _c.begin();
  }

  void end() {
    if (!mounted) return; // screen closed mid-drag
    _c.end();
    if (!_c.dragging) {
      _ticker?.cancel();
      _ticker = null;
      _scrollable = null;
      _pointerY = null;
    }
  }

  void _onMove(PointerMoveEvent e) {
    if (!_c.dragging) return;
    _pointerY = e.position.dy;
    _ticker ??= Timer.periodic(const Duration(milliseconds: 16), (_) => _autoScroll());
  }

  void _autoScroll() {
    final s = _scrollable, y = _pointerY;
    if (!_c.dragging || s == null || y == null || !s.mounted) return;
    final pos = s.position;
    if (pos.axis != Axis.vertical) return;
    final box = s.context.findRenderObject();
    if (box is! RenderBox || !box.attached || !box.hasSize) return;
    var top = box.localToGlobal(Offset.zero).dy;
    final bottom = top + box.size.height;
    final bin = _binKey.currentContext?.findRenderObject();
    if (bin is RenderBox && bin.attached && bin.hasSize) {
      top = math.max(top, bin.localToGlobal(Offset.zero).dy + bin.size.height);
    }
    final step = autoScrollStep(y, top, bottom);
    if (step == 0) return;
    final to = (pos.pixels + step).clamp(pos.minScrollExtent, pos.maxScrollExtent);
    if (to != pos.pixels) pos.jumpTo(to);
  }

  Widget _bin(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return DragTarget<DeleteIntent>(
      key: const ValueKey('dustbin'),
      onWillAcceptWithDetails: (_) {
        if (_c.enter()) Haptics.play(HapticEvent.binHover);
        return true;
      },
      onLeave: (_) => _c.leave(),
      onAcceptWithDetails: (d) {
        Haptics.play(HapticEvent.binDrop);
        _c.accept(d.data);
      },
      builder: (context, candidates, _) {
        final hot = candidates.isNotEmpty;
        final fg = hot ? scheme.onError : scheme.onErrorContainer;
        final inline = widget.inlineHeight;
        return Material(
          key: _binKey,
          elevation: hot ? 8 : 3,
          color: hot ? scheme.error : scheme.errorContainer,
          borderRadius: inline == null
              ? const BorderRadius.vertical(bottom: Radius.circular(24))
              : BorderRadius.circular(16),
          child: SafeArea(
            bottom: false,
            top: inline == null,
            child: SizedBox(
              height: inline ?? 88,
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  AnimatedScale(
                    scale: hot ? 1.35 : 1,
                    duration: const Duration(milliseconds: 150),
                    child: Icon(
                      hot ? Icons.delete_forever : Icons.delete_outline,
                      size: inline == null ? 36 : 28,
                      color: fg,
                    ),
                  ),
                  const SizedBox(width: 12),
                  Text(
                    hot ? 'Release to delete' : 'Drop here to delete',
                    style: TextStyle(fontSize: 18, fontWeight: FontWeight.w600, color: fg),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) => Listener(
    onPointerMove: _onMove,
    onPointerUp: (_) => _pointerY = null,
    onPointerCancel: (_) => _pointerY = null,
    child: Stack(
      children: [
        widget.child,
        Positioned(
          top: 0,
          left: 0,
          right: 0,
          child: AnimatedSwitcher(
            duration: const Duration(milliseconds: 180),
            transitionBuilder: (child, a) => SlideTransition(
              position: Tween(begin: const Offset(0, -1), end: Offset.zero).animate(a),
              child: FadeTransition(opacity: a, child: child),
            ),
            child: _c.dragging ? _bin(context) : const SizedBox.shrink(),
          ),
        ),
      ],
    ),
  );
}

/// Long-press then drag [child] to the dustbin of the enclosing
/// [DustbinScope]. Without a scope it is just [child].
class DeleteDraggable extends StatelessWidget {
  const DeleteDraggable({
    super.key,
    required this.intent,
    required this.child,
    this.isCard = false,
    this.stretch = true,
  });
  final DeleteIntent intent;
  final Widget child;

  /// Feedback as wide as the list (cards); false keeps the child's own size (chips).
  final bool stretch;

  /// [child] is already a Card (own shape/shadow): lift it without a backdrop.
  final bool isCard;

  @override
  Widget build(BuildContext context) {
    final scope = DustbinScope.maybeOf(context);
    if (scope == null) return child;
    return LayoutBuilder(
      builder: (context, box) {
        final width = box.hasBoundedWidth ? box.maxWidth : MediaQuery.sizeOf(context).width;
        return LongPressDraggable<DeleteIntent>(
          data: intent,
          // Picking a card up is silent: only bin hover / drop are allowed.
          hapticFeedbackOnStart: false,
          feedback: SizedBox(
            width: stretch ? width : null,
            child: isCard
                ? Material(
                    type: MaterialType.transparency,
                    child: Transform.scale(scale: 1.03, child: IgnorePointer(child: child)),
                  )
                : Material(
                    elevation: 10,
                    borderRadius: BorderRadius.circular(12),
                    clipBehavior: Clip.antiAlias,
                    child: IgnorePointer(child: child),
                  ),
          ),
          childWhenDragging: Opacity(opacity: 0.3, child: child),
          onDragStarted: () => scope.begin(Scrollable.maybeOf(context)),
          // Both fire even if the card scrolled away and was disposed.
          onDragCompleted: scope.end,
          onDraggableCanceled: (_, _) => scope.end(),
          child: child,
        );
      },
    );
  }
}
