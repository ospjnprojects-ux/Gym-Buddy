/// HORIZONTAL CHIP ROWS (ADDENDUM O, UI-A item 4): every option / preset chip
/// group in the app is ONE row that scrolls sideways instead of wrapping onto
/// several lines. The edges fade out only on the side where more chips are
/// hidden, so the row reads as "there is more this way". Chips themselves are
/// ordinary Material chips (taps are silent: haptics policy).
library;

import 'package:flutter/material.dart';

/// A single-row, horizontally scrollable chip group with fade edges.
///
/// [padding] is the inner padding of the scrolling row (the fade sits on top
/// of it), so a row can bleed to the screen edges while its first chip still
/// lines up with the content above (pass the page's side padding here).
class HChips extends StatefulWidget {
  const HChips({
    super.key,
    required this.children,
    this.spacing = 8,
    this.padding = EdgeInsets.zero,
    this.fade = 28,
    this.controller,
    this.scrollable = true,
  });

  /// False: a fixed single row (clipped with the fade) for places whose own
  /// horizontal swipes must win (swipe-to-edit cards).
  final bool scrollable;

  final List<Widget> children;
  final double spacing;
  final EdgeInsetsGeometry padding;

  /// Width of the fade on each edge (0 = none).
  final double fade;
  final ScrollController? controller;

  @override
  State<HChips> createState() => _HChipsState();
}

class _HChipsState extends State<HChips> {
  late final ScrollController _c = widget.controller ?? ScrollController();
  bool _left = false, _right = false;

  @override
  void initState() {
    super.initState();
    _c.addListener(_update);
    WidgetsBinding.instance.addPostFrameCallback((_) => _update());
  }

  @override
  void didUpdateWidget(HChips old) {
    super.didUpdateWidget(old);
    WidgetsBinding.instance.addPostFrameCallback((_) => _update());
  }

  @override
  void dispose() {
    _c.removeListener(_update);
    if (widget.controller == null) _c.dispose();
    super.dispose();
  }

  void _update() {
    if (!mounted || !_c.hasClients || !_c.position.hasContentDimensions) return;
    final p = _c.position;
    final l = p.pixels > p.minScrollExtent + 0.5;
    final r = p.pixels < p.maxScrollExtent - 0.5;
    if (l != _left || r != _right) {
      setState(() {
        _left = l;
        _right = r;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final Widget row = NotificationListener<ScrollMetricsNotification>(
      onNotification: (_) {
        _update();
        return false;
      },
      child: SingleChildScrollView(
        controller: _c,
        scrollDirection: Axis.horizontal,
        padding: widget.padding,
        physics: widget.scrollable ? const ClampingScrollPhysics() : const NeverScrollableScrollPhysics(),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            for (final (i, c) in widget.children.indexed) ...[
              if (i > 0) SizedBox(width: widget.spacing),
              c,
            ],
          ],
        ),
      ),
    );
    if (widget.fade <= 0) return row;
    // Always the same tree shape (a mask that is fully opaque when nothing is
    // hidden), so the scroll position survives the fades appearing.
    return LayoutBuilder(
      builder: (context, box) {
        final w = box.maxWidth.isFinite && box.maxWidth > 0 ? box.maxWidth : 400.0;
        final f = (widget.fade / w).clamp(0.0, 0.3);
        return ShaderMask(
          blendMode: BlendMode.dstIn,
          shaderCallback: (rect) => LinearGradient(
            colors: [
              _left ? Colors.transparent : Colors.black,
              Colors.black,
              Colors.black,
              _right ? Colors.transparent : Colors.black,
            ],
            stops: [0, f, 1 - f, 1],
          ).createShader(rect),
          child: row,
        );
      },
    );
  }
}
