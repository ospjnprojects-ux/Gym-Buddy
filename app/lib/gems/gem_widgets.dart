/// Health gem art and small widgets (ADDENDUM G1): the PINK stone (drawn,
/// no image asset), the header chip with the balance, and the small '+5'
/// pop after a check-in photo.
library;

import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'gem_config.dart';
import 'gem_store.dart';
import 'gems_screen.dart';

// ---------------------------------------------------------------- art

/// Rose / ruby pinks of the stone, light facet to dark facet.
const gemPinks = [
  Color(0xFFFFC1DA), // table
  Color(0xFFF48FB1), // crown left
  Color(0xFFEC407A), // crown right
  Color(0xFFF06292), // pavilion middle
  Color(0xFFD81B60), // pavilion left
  Color(0xFFAD1457), // pavilion right
];
const gemOutline = Color(0xFF880E4F);

/// Paints one faceted pink stone into [r] (a cut gem seen from the side:
/// flat table, crown, girdle, pointed pavilion). [opacity] fades it.
void paintGem(Canvas canvas, Rect r, {double opacity = 1, bool sparkle = true}) {
  if (opacity <= 0 || r.isEmpty) return;
  Offset p(double x, double y) => Offset(r.left + x * r.width, r.top + y * r.height);
  final t0 = p(0.28, 0.12), t1 = p(0.72, 0.12);
  final g0 = p(0.04, 0.38), g1 = p(0.32, 0.38), g2 = p(0.68, 0.38), g3 = p(0.96, 0.38);
  final b = p(0.5, 0.94);
  Path poly(List<Offset> pts) => Path()..addPolygon(pts, true);
  final fill = Paint()..isAntiAlias = true;
  void facet(List<Offset> pts, Color c) {
    fill.color = c.withValues(alpha: opacity);
    canvas.drawPath(poly(pts), fill);
  }

  facet([g0, t0, g1], gemPinks[1]);
  facet([t0, t1, g2, g1], gemPinks[0]);
  facet([t1, g3, g2], gemPinks[2]);
  facet([g0, g1, b], gemPinks[4]);
  facet([g1, g2, b], gemPinks[3]);
  facet([g2, g3, b], gemPinks[5]);

  final line = Paint()
    ..isAntiAlias = true
    ..style = PaintingStyle.stroke
    ..strokeJoin = StrokeJoin.round
    ..color = gemOutline.withValues(alpha: opacity)
    ..strokeWidth = math.max(1, r.shortestSide * 0.05);
  final inner = Paint()
    ..isAntiAlias = true
    ..style = PaintingStyle.stroke
    ..color = gemOutline.withValues(alpha: 0.45 * opacity)
    ..strokeWidth = math.max(0.6, r.shortestSide * 0.025);
  canvas
    ..drawLine(g0, g3, inner)
    ..drawLine(t0, g1, inner)
    ..drawLine(t1, g2, inner)
    ..drawLine(g1, b, inner)
    ..drawLine(g2, b, inner)
    ..drawPath(poly([t0, t1, g3, b, g0]), line);

  if (sparkle && r.shortestSide >= 14) {
    // A small four-point glint on the table.
    final c = p(0.38, 0.22), s = r.shortestSide * 0.09;
    final glint = Path()
      ..moveTo(c.dx, c.dy - s)
      ..quadraticBezierTo(c.dx, c.dy, c.dx + s, c.dy)
      ..quadraticBezierTo(c.dx, c.dy, c.dx, c.dy + s)
      ..quadraticBezierTo(c.dx, c.dy, c.dx - s, c.dy)
      ..quadraticBezierTo(c.dx, c.dy, c.dx, c.dy - s)
      ..close();
    canvas.drawPath(glint, Paint()..color = Colors.white.withValues(alpha: 0.9 * opacity));
  }
}

class _GemPainter extends CustomPainter {
  const _GemPainter({this.sparkle = true});
  final bool sparkle;

  @override
  void paint(Canvas canvas, Size size) => paintGem(canvas, Offset.zero & size, sparkle: sparkle);

  @override
  bool shouldRepaint(_GemPainter old) => old.sparkle != sparkle;
}

/// The pink health stone, [size] logical pixels square.
class GemStone extends StatelessWidget {
  const GemStone({super.key, this.size = 20, this.sparkle = true});
  final double size;
  final bool sparkle;

  @override
  Widget build(BuildContext context) => ExcludeSemantics(
    child: CustomPaint(size: Size.square(size), painter: _GemPainter(sparkle: sparkle)),
  );
}

// ---------------------------------------------------------------- chip

/// Chip colours, readable in light and dark (>= 4.5:1).
({Color fg, Color bg}) gemTone(BuildContext context) => Theme.of(context).brightness == Brightness.dark
    ? (fg: const Color(0xFFFFB3D1), bg: const Color(0xFF4A1430))
    : (fg: const Color(0xFF880E4F), bg: const Color(0xFFFCE4EC));

/// The pill itself (pink stone + number); shared by the header chip and the
/// reward screen.
class GemPill extends StatelessWidget {
  const GemPill({super.key, required this.text, this.fg, this.bg});
  final String text;
  final Color? fg, bg;

  @override
  Widget build(BuildContext context) {
    final tone = gemTone(context);
    return Container(
      height: 30,
      padding: const EdgeInsets.fromLTRB(8, 0, 12, 0),
      decoration: BoxDecoration(color: bg ?? tone.bg, borderRadius: BorderRadius.circular(15)),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          const GemStone(size: 20),
          const SizedBox(width: 6),
          Text(
            text,
            style: TextStyle(
              color: fg ?? tone.fg,
              fontSize: 14,
              fontWeight: FontWeight.w800,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
        ],
      ),
    );
  }
}

/// The balance at the top of the app. Tap = the Gems screen.
class GemChip extends StatefulWidget {
  const GemChip({super.key, this.gems});

  /// Defaults to [Gems.instance].
  final Gems? gems;

  @override
  State<GemChip> createState() => _GemChipState();
}

class _GemChipState extends State<GemChip> {
  Gems get _gems => widget.gems ?? Gems.instance;

  @override
  void initState() {
    super.initState();
    _gems.ensureLoaded();
  }

  @override
  Widget build(BuildContext context) => ValueListenableBuilder<int?>(
    valueListenable: _gems.balance,
    builder: (context, b, _) {
      final n = b ?? 0;
      return Semantics(
        button: true,
        label: '$n $gemName. Opens $gemName',
        excludeSemantics: true,
        child: InkWell(
          key: const ValueKey('gem-chip'),
          borderRadius: BorderRadius.circular(20),
          enableFeedback: false, // haptics policy: ordinary taps are silent
          onTap: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => GemsScreen(gems: _gems))),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 5),
            child: GemPill(text: '$n'),
          ),
        ),
      );
    },
  );
}

// ---------------------------------------------------------------- strip part

/// The rubies part of the progress strip (streak | this week | rubies) on
/// Today and Progress: the only place the balance shows since 0.17.0 (G1-A;
/// the header chip at the top is gone). Tap = the Rubies screen.
class GemStripItem extends StatefulWidget {
  const GemStripItem({super.key, this.gems, this.bold, this.small});

  /// Defaults to [Gems.instance].
  final Gems? gems;
  final TextStyle? bold, small;

  @override
  State<GemStripItem> createState() => _GemStripItemState();
}

class _GemStripItemState extends State<GemStripItem> {
  Gems get _gems => widget.gems ?? Gems.instance;

  @override
  void initState() {
    super.initState();
    _gems.ensureLoaded();
  }

  @override
  Widget build(BuildContext context) => ValueListenableBuilder<int?>(
    valueListenable: _gems.balance,
    builder: (context, b, _) {
      final n = b ?? 0;
      return Semantics(
        button: true,
        label: '$n $gemName. Opens $gemName',
        excludeSemantics: true,
        child: InkWell(
          key: const ValueKey('strip-gems'),
          borderRadius: BorderRadius.circular(14),
          enableFeedback: false, // haptics policy: ordinary taps are silent
          onTap: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => GemsScreen(gems: _gems))),
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 48),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                const GemStone(size: 26),
                const SizedBox(width: 6),
                Flexible(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text('$n', style: widget.bold, maxLines: 1, overflow: TextOverflow.ellipsis),
                      Text(gemName.toLowerCase(), style: widget.small, maxLines: 1, overflow: TextOverflow.ellipsis),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      );
    },
  );
}

// ---------------------------------------------------------------- +5 pop

/// One frame of the small pop: scales in, floats up and fades ([t] 0..1).
class GemPop extends StatelessWidget {
  const GemPop({super.key, required this.amount, required this.t});
  final int amount;
  final double t;

  @override
  Widget build(BuildContext context) {
    final grow = Curves.elasticOut.transform((t / 0.3).clamp(0.0, 1.0));
    final leave = ((t - 0.7) / 0.3).clamp(0.0, 1.0);
    final tone = gemTone(context);
    return Opacity(
      opacity: 1 - leave,
      child: Transform.translate(
        offset: Offset(0, -28 * leave),
        child: Transform.scale(
          scale: 0.4 + 0.6 * grow,
          child: DecoratedBox(
            key: const ValueKey('gem-pop'),
            decoration: BoxDecoration(
              color: tone.bg,
              borderRadius: BorderRadius.circular(24),
              border: Border.all(color: tone.fg.withValues(alpha: 0.25)),
              boxShadow: const [BoxShadow(color: Color(0x33000000), blurRadius: 14, offset: Offset(0, 4))],
            ),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(12, 8, 16, 8),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const GemStone(size: 28),
                  const SizedBox(width: 8),
                  Text(
                    '+$amount',
                    style: TextStyle(color: tone.fg, fontSize: 22, fontWeight: FontWeight.w900),
                  ),
                  const SizedBox(width: 6),
                  Text(gemName, style: TextStyle(color: tone.fg, fontSize: 15, fontWeight: FontWeight.w600)),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Shows the '+[amount]' pop near the top of the screen for a moment (on
/// the root overlay, so it survives the sheet closing). Never blocks.
void showGemPop(BuildContext context, int amount) {
  final overlay = Overlay.maybeOf(context, rootOverlay: true);
  if (overlay == null || amount == 0) return;
  late OverlayEntry entry;
  entry = OverlayEntry(
    builder: (_) => _GemPopHost(amount: amount, onDone: () {
      if (entry.mounted) entry.remove();
    }),
  );
  overlay.insert(entry);
}

class _GemPopHost extends StatefulWidget {
  const _GemPopHost({required this.amount, required this.onDone});
  final int amount;
  final VoidCallback onDone;

  static const duration = Duration(milliseconds: 1800);

  @override
  State<_GemPopHost> createState() => _GemPopHostState();
}

class _GemPopHostState extends State<_GemPopHost> with SingleTickerProviderStateMixin {
  late final _c = AnimationController(vsync: this, duration: _GemPopHost.duration);

  @override
  void initState() {
    super.initState();
    _c.forward().whenCompleteOrCancel(() => scheduleMicrotask(widget.onDone));
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final still = MediaQuery.maybeDisableAnimationsOf(context) ?? false;
    final top = MediaQuery.paddingOf(context).top + 64;
    return Positioned(
      top: top,
      left: 0,
      right: 0,
      child: IgnorePointer(
        child: Center(
          child: AnimatedBuilder(
            animation: _c,
            // Reduced motion: no bounce or float, just shown for a moment.
            builder: (context, _) => GemPop(amount: widget.amount, t: still ? 0.5 : _c.value),
          ),
        ),
      ),
    );
  }
}
