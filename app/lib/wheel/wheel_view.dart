/// THE WHEEL VIEW (ADDENDUM Q): a virtualised, vertically scrolling wheel of
/// variable-height rows. Rows are laid out flat in a [WheelStrip] (their
/// heights are known up front, so 2,000 workouts cost nothing until they
/// come near the centre); only the rows within reach of the curve are built
/// ([wheelRange]); every frame [RenderWheel] solves the transforms
/// ([solveWheel]) for the current scroll offset and paints the rows far to
/// near (the focus last, in front), each in its own repaint boundary so a
/// scroll only moves layers. Hit testing goes through the same transforms
/// (front rows first), so taps, long-press drags and the slide-to-start
/// thumb work on tilted rows too.
///
/// While rows change height (a bar expanding, data reloading, older days
/// arriving on top) the row nearest the centre line keeps its place: its
/// anchor shift is applied as a scroll correction during layout.
library;

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart' show DragStartBehavior;
import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

import 'wheel_math.dart';

/// Paints behind (or in front of) the rows, with the frame's transforms.
abstract class WheelPainter extends ChangeNotifier {
  void paint(Canvas canvas, Size size, WheelFrame frame, WheelGeometry geometry);
}

/// Transforms of the built rows of one frame (for painters and tests).
class WheelGeometry {
  WheelGeometry(this.frame, this.matrices, this.cross, this.mid, this.axis);
  final WheelFrame frame;
  final Map<int, Matrix4> matrices;
  final double cross, mid;
  final WheelAxis axis;

  /// Row [index]'s local point [p] on screen (viewport coordinates).
  Offset? map(int index, Offset p) {
    final m = matrices[index];
    return m == null ? null : MatrixUtils.transformPoint(m, p);
  }

  /// The screen position of the centre line.
  double get centreLine => mid;
}

/// Reports what the wheel showed last (read by the screen, no rebuilds).
class WheelReport {
  WheelGeometry? geometry;
  double viewport = 0;
}

class WheelScrollView extends StatefulWidget {
  const WheelScrollView({
    super.key,
    required this.controller,
    required this.physics,
    required this.strip,
    required this.style,
    required this.itemBuilder,
    required this.generation,
    this.background,
    this.foreground,
    this.report,
    this.viewKey,
  });

  final ScrollController controller;
  final ScrollPhysics physics;
  final ValueListenable<WheelStrip> strip;
  final WheelStyle style;

  /// Builds row [index] (cached until [generation] changes).
  final Widget Function(BuildContext context, int index) itemBuilder;
  final Object generation;
  final WheelPainter? background, foreground;
  final WheelReport? report;
  final Key? viewKey;

  @override
  State<WheelScrollView> createState() => _WheelScrollViewState();
}

class _WheelScrollViewState extends State<WheelScrollView> {
  @override
  Widget build(BuildContext context) => Scrollable(
    key: widget.viewKey,
    controller: widget.controller,
    physics: widget.physics,
    axisDirection: AxisDirection.down,
    // The drag starts from where the finger went down: the wheel (and a
    // finger-driven card) moves with the very first motion, no lost slop.
    dragStartBehavior: DragStartBehavior.down,
    viewportBuilder: (context, offset) => _WheelBody(
      offset: offset,
      strip: widget.strip,
      style: widget.style,
      itemBuilder: widget.itemBuilder,
      generation: widget.generation,
      background: widget.background,
      foreground: widget.foreground,
      report: widget.report,
    ),
  );
}

class _WheelBody extends StatefulWidget {
  const _WheelBody({
    required this.offset,
    required this.strip,
    required this.style,
    required this.itemBuilder,
    required this.generation,
    this.background,
    this.foreground,
    this.report,
  });
  final ViewportOffset offset;
  final ValueListenable<WheelStrip> strip;
  final WheelStyle style;
  final Widget Function(BuildContext context, int index) itemBuilder;
  final Object generation;
  final WheelPainter? background, foreground;
  final WheelReport? report;

  @override
  State<_WheelBody> createState() => _WheelBodyState();
}

class _WheelBodyState extends State<_WheelBody> {
  final _cache = <Object, Widget>{};
  double _viewport = 0;
  ({int from, int to}) _range = (from: 0, to: -1);

  @override
  void initState() {
    super.initState();
    widget.offset.addListener(_moved);
    widget.strip.addListener(_moved);
  }

  @override
  void didUpdateWidget(_WheelBody old) {
    super.didUpdateWidget(old);
    if (old.offset != widget.offset) {
      old.offset.removeListener(_moved);
      widget.offset.addListener(_moved);
    }
    if (old.strip != widget.strip) {
      old.strip.removeListener(_moved);
      widget.strip.addListener(_moved);
    }
    if (old.generation != widget.generation) _cache.clear();
  }

  @override
  void dispose() {
    widget.offset.removeListener(_moved);
    widget.strip.removeListener(_moved);
    super.dispose();
  }

  double get _pixels {
    final o = widget.offset;
    return o is ScrollPosition && !o.hasPixels ? 0 : o.pixels;
  }

  ({int from, int to}) _compute() => _viewport <= 0
      ? (from: 0, to: -1)
      : wheelRange(strip: widget.strip.value, pixels: _pixels, viewport: _viewport, style: widget.style, margin: 2);

  void _moved() {
    if (!mounted) return;
    final r = _compute();
    if (r != _range) setState(() => _range = r);
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, box) {
      _viewport = box.maxHeight;
      _range = _compute();
      final strip = widget.strip.value;
      final live = <Object>{};
      final children = <Widget>[];
      for (var i = _range.from; i <= _range.to; i++) {
        final key = strip.keys[i];
        live.add(key);
        final child = _cache[key] ??= RepaintBoundary(child: widget.itemBuilder(context, i));
        children.add(WheelChild(key: ValueKey(key), index: i, child: child));
      }
      _cache.removeWhere((k, _) => !live.contains(k));
      return WheelViewport(
        offset: widget.offset,
        strip: widget.strip,
        style: widget.style,
        background: widget.background,
        foreground: widget.foreground,
        report: widget.report,
        children: children,
      );
    },
  );
}

/// Marks a row with its index in the strip.
class WheelChild extends ParentDataWidget<WheelParentData> {
  const WheelChild({super.key, required this.index, required super.child});
  final int index;

  @override
  void applyParentData(RenderObject renderObject) {
    final data = renderObject.parentData! as WheelParentData;
    if (data.index != index) {
      data.index = index;
      renderObject.parent?.markNeedsLayout();
    }
  }

  @override
  Type get debugTypicalAncestorWidgetClass => WheelViewport;
}

class WheelParentData extends ContainerBoxParentData<RenderBox> {
  int index = 0;
  Matrix4? matrix;
  double opacity = 1;
  final transformLayer = LayerHandle<TransformLayer>();
  final opacityLayer = LayerHandle<OpacityLayer>();
}

class WheelViewport extends MultiChildRenderObjectWidget {
  const WheelViewport({
    super.key,
    required this.offset,
    required this.strip,
    required this.style,
    this.background,
    this.foreground,
    this.report,
    super.children,
  });

  final ViewportOffset offset;
  final ValueListenable<WheelStrip> strip;
  final WheelStyle style;
  final WheelPainter? background, foreground;
  final WheelReport? report;

  @override
  RenderWheel createRenderObject(BuildContext context) => RenderWheel(
    offset: offset,
    strip: strip,
    style: style,
    background: background,
    foreground: foreground,
    report: report,
  );

  @override
  void updateRenderObject(BuildContext context, RenderWheel renderObject) {
    renderObject
      ..offset = offset
      ..strip = strip
      ..style = style
      ..background = background
      ..foreground = foreground
      ..report = report;
  }
}

class RenderWheel extends RenderBox
    with ContainerRenderObjectMixin<RenderBox, WheelParentData>, RenderBoxContainerDefaultsMixin<RenderBox, WheelParentData> {
  RenderWheel({
    required this._offset,
    required this._strip,
    required this._style,
    this._background,
    this._foreground,
    this.report,
  });

  ViewportOffset _offset;
  ValueListenable<WheelStrip> _strip;
  WheelStyle _style;
  WheelPainter? _background, _foreground;
  WheelReport? report;

  /// The strip the last layout used, and the row the centre line was on
  /// (key + anchor) when last painted: kept in place on the next layout.
  WheelStrip? _laidOut;
  Object? _anchorKey;
  double _anchorPos = 0;

  WheelFrame? _frame;
  WheelGeometry? _geometry;

  set offset(ViewportOffset v) {
    if (v == _offset) return;
    if (attached) _offset.removeListener(_moved);
    _offset = v;
    if (attached) _offset.addListener(_moved);
    markNeedsLayout();
  }

  set strip(ValueListenable<WheelStrip> v) {
    if (v == _strip) return;
    if (attached) _strip.removeListener(markNeedsLayout);
    _strip = v;
    if (attached) _strip.addListener(markNeedsLayout);
    markNeedsLayout();
  }

  set style(WheelStyle v) {
    if (v == _style) return;
    _style = v;
    _moved();
  }

  set background(WheelPainter? v) {
    if (v == _background) return;
    if (attached) _background?.removeListener(markNeedsPaint);
    _background = v;
    if (attached) _background?.addListener(markNeedsPaint);
    markNeedsPaint();
  }

  set foreground(WheelPainter? v) {
    if (v == _foreground) return;
    if (attached) _foreground?.removeListener(markNeedsPaint);
    _foreground = v;
    if (attached) _foreground?.addListener(markNeedsPaint);
    markNeedsPaint();
  }

  void _moved() {
    _frame = null;
    markNeedsPaint();
    markNeedsSemanticsUpdate();
  }

  @override
  void attach(PipelineOwner owner) {
    super.attach(owner);
    _offset.addListener(_moved);
    _strip.addListener(markNeedsLayout);
    _background?.addListener(markNeedsPaint);
    _foreground?.addListener(markNeedsPaint);
  }

  @override
  void detach() {
    _offset.removeListener(_moved);
    _strip.removeListener(markNeedsLayout);
    _background?.removeListener(markNeedsPaint);
    _foreground?.removeListener(markNeedsPaint);
    super.detach();
  }

  @override
  void dispose() {
    for (var c = firstChild; c != null; c = childAfter(c)) {
      final d = c.parentData! as WheelParentData;
      d.transformLayer.layer = null;
      d.opacityLayer.layer = null;
    }
    super.dispose();
  }

  @override
  void setupParentData(RenderBox child) {
    if (child.parentData is! WheelParentData) child.parentData = WheelParentData();
  }

  @override
  bool get isRepaintBoundary => true;

  @override
  bool get sizedByParent => true;

  @override
  Size computeDryLayout(BoxConstraints constraints) => constraints.biggest;

  double get _pixels {
    final o = _offset;
    return o is ScrollPosition && !o.hasPixels ? 0 : o.pixels;
  }

  @override
  void performLayout() {
    final strip = _strip.value;
    _offset.applyViewportDimension(size.height);
    // Keep the row on the centre line in place while rows change height.
    final key = _anchorKey;
    if (key != null && !identical(strip, _laidOut)) {
      final i = strip.indexOfKey(key);
      if (i >= 0) {
        final shift = strip.anchor(i) - _anchorPos;
        if (shift.abs() > 0.01) _offset.correctBy(shift);
        _anchorPos = strip.anchor(i);
      }
    }
    _laidOut = strip;
    for (var tries = 0; tries < 4; tries++) {
      if (_offset.applyContentDimensions(strip.minAnchor, strip.maxAnchor)) break;
    }
    for (var c = firstChild; c != null; c = childAfter(c)) {
      final d = c.parentData! as WheelParentData;
      final e = d.index < strip.length ? strip.extent(d.index) : 0.0;
      c.layout(BoxConstraints.tightFor(width: size.width, height: e), parentUsesSize: false);
    }
    _frame = null;
  }

  /// The frame for the current offset (solved lazily, once per paint).
  WheelFrame get frame => _frame ??= _solve();

  WheelGeometry? get geometry {
    frame;
    return _geometry;
  }

  WheelFrame _solve() {
    final strip = _laidOut ?? _strip.value;
    var lo = 1 << 30, hi = -1;
    for (var c = firstChild; c != null; c = childAfter(c)) {
      final i = (c.parentData! as WheelParentData).index;
      if (i < lo) lo = i;
      if (i > hi) hi = i;
    }
    final px = _pixels;
    final f = hi < 0
        ? solveWheel(strip: strip, pixels: px, viewport: size.height, style: _style, from: 0, to: -1)
        : solveWheel(strip: strip, pixels: px, viewport: size.height, style: _style, from: lo, to: hi);
    final mats = <int, Matrix4>{};
    for (var c = firstChild; c != null; c = childAfter(c)) {
      final d = c.parentData! as WheelParentData;
      final it = f.item(d.index);
      if (it == null || !it.shown) {
        d.matrix = null;
        d.opacity = 0;
        continue;
      }
      d.matrix = it.matrix(cross: size.width, mid: size.height / 2, axis: WheelAxis.vertical);
      d.opacity = it.opacity;
      mats[d.index] = d.matrix!;
    }
    if (strip.length > 0) {
      final n = strip.nearest(px);
      _anchorKey = strip.keys[n];
      _anchorPos = strip.anchor(n);
    }
    _geometry = WheelGeometry(f, mats, size.width, size.height / 2, WheelAxis.vertical);
    report?.geometry = _geometry;
    report?.viewport = size.height;
    return f;
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    final f = frame;
    final g = _geometry!;
    final bg = _background;
    if (bg != null) {
      final canvas = context.canvas;
      canvas.save();
      canvas.translate(offset.dx, offset.dy);
      bg.paint(canvas, size, f, g);
      canvas.restore();
    }
    final byIndex = <int, RenderBox>{};
    for (var c = firstChild; c != null; c = childAfter(c)) {
      byIndex[(c.parentData! as WheelParentData).index] = c;
    }
    for (final it in f.paintOrder) {
      final c = byIndex[it.index];
      if (c == null) continue;
      final d = c.parentData! as WheelParentData;
      final m = d.matrix;
      if (m == null) continue;
      d.transformLayer.layer = context.pushTransform(
        needsCompositing,
        offset,
        m,
        (ctx, o) {
          if (d.opacity >= 0.999) {
            d.opacityLayer.layer = null;
            ctx.paintChild(c, o);
          } else {
            d.opacityLayer.layer = ctx.pushOpacity(
              o,
              (d.opacity * 255).round(),
              (ctx2, o2) => ctx2.paintChild(c, o2),
              oldLayer: d.opacityLayer.layer,
            );
          }
        },
        oldLayer: d.transformLayer.layer,
      );
    }
    final fg = _foreground;
    if (fg != null) {
      final canvas = context.canvas;
      canvas.save();
      canvas.translate(offset.dx, offset.dy);
      fg.paint(canvas, size, f, g);
      canvas.restore();
    }
  }

  @override
  bool hitTestChildren(BoxHitTestResult result, {required Offset position}) {
    final f = frame;
    final byIndex = <int, RenderBox>{};
    for (var c = firstChild; c != null; c = childAfter(c)) {
      byIndex[(c.parentData! as WheelParentData).index] = c;
    }
    final order = f.paintOrder.reversed; // front first
    for (final it in order) {
      final c = byIndex[it.index];
      if (c == null) continue;
      final m = (c.parentData! as WheelParentData).matrix;
      if (m == null) continue;
      // Only the visible part of a row behind another one takes touches.
      final y = position.dy - size.height / 2;
      if (y < it.visStart - 0.5 || y > it.visEnd + 0.5) continue;
      final hit = result.addWithPaintTransform(
        transform: m,
        position: position,
        hitTest: (r, p) => c.hitTest(r, position: p),
      );
      if (hit) return true;
    }
    return false;
  }

  @override
  bool hitTestSelf(Offset position) => false;

  @override
  void applyPaintTransform(RenderBox child, Matrix4 transform) {
    frame;
    final m = (child.parentData! as WheelParentData).matrix;
    if (m == null) {
      // Not on screen: far below the viewport.
      transform.translateByDouble(0, size.height * 4, 0, 1);
      return;
    }
    transform.multiply(m);
  }

  @override
  void visitChildrenForSemantics(RenderObjectVisitor visitor) {
    frame;
    for (var c = firstChild; c != null; c = childAfter(c)) {
      final d = c.parentData! as WheelParentData;
      if (d.matrix != null && d.opacity > 0.2) visitor(c);
    }
  }

  @override
  Rect? describeApproximatePaintClip(RenderObject child) => Offset.zero & size;

  @override
  void debugFillProperties(DiagnosticPropertiesBuilder properties) {
    super.debugFillProperties(properties);
    properties.add(DoubleProperty('pixels', _pixels));
  }
}
