/// The full-screen reward right after a session is finished (ADDENDUM G1):
/// the big pink stone pops in, a burst of gems flies into the balance chip
/// at the top while it counts up, '+10' counts up under 'Session complete!',
/// the reasons appear one by one, confetti falls. Tap anywhere (or
/// Continue) to go on to the check-in photo. Reduced motion: the end frame
/// at once, no burst or confetti.
library;

import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../game/celebration.dart' show ConfettiBit, ConfettiPainter;
import '../theme.dart';
import 'gem_engine.dart';
import 'gem_store.dart';
import 'gem_widgets.dart';

/// Shows the reward for [result] (does nothing when nothing was earned).
Future<void> showGemReward(BuildContext context, GemResult result, {bool photoHint = true}) async {
  if (!result.earned) return;
  final after = result.balance ?? result.total;
  await Navigator.of(context).push(
    PageRouteBuilder<void>(
      opaque: true,
      transitionDuration: const Duration(milliseconds: 200),
      pageBuilder: (_, _, _) => GemRewardScreen(
        added: result.added,
        balanceBefore: after - result.total,
        balanceAfter: after,
        photoHint: photoHint,
      ),
      transitionsBuilder: (_, a, _, child) => FadeTransition(opacity: a, child: child),
    ),
  );
}

class GemRewardScreen extends StatefulWidget {
  const GemRewardScreen({
    super.key,
    required this.added,
    required this.balanceBefore,
    required this.balanceAfter,
    this.photoHint = true,
  });
  final List<GemEntry> added;
  final int balanceBefore, balanceAfter;

  /// 'Add a photo for +5 more' (the check-in comes next).
  final bool photoHint;

  static const duration = Duration(milliseconds: 2600);

  @override
  State<GemRewardScreen> createState() => _GemRewardScreenState();
}

class _GemRewardScreenState extends State<GemRewardScreen> with TickerProviderStateMixin {
  late final _c = AnimationController(vsync: this, duration: GemRewardScreen.duration);
  late final _confetti = AnimationController(vsync: this, duration: const Duration(milliseconds: 3200));
  late final List<GemShard> _shards = makeGemShards(gemBalance(widget.added).clamp(6, 24));
  late final List<ConfettiBit> _bits = _makeBits(60);
  final _stack = GlobalKey(), _chip = GlobalKey(), _big = GlobalKey();
  bool _closed = false, _started = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_started) return;
    _started = true;
    if (MediaQuery.maybeDisableAnimationsOf(context) ?? false) {
      _c.value = 1;
      _confetti.value = 1;
    } else {
      _c.forward();
      _confetti.forward();
    }
  }

  @override
  void dispose() {
    _c.dispose();
    _confetti.dispose();
    super.dispose();
  }

  void _close() {
    if (_closed) return;
    _closed = true;
    Navigator.of(context).maybePop();
  }

  Animation<double> _iv(double a, double b, [Curve curve = Curves.easeOut]) => CurvedAnimation(
    parent: _c,
    curve: Interval(a, b, curve: curve),
  );

  /// Centre of the widget with [key] inside the stack (null before layout).
  Offset? _centreOf(GlobalKey key) {
    final box = key.currentContext?.findRenderObject() as RenderBox?;
    final stack = _stack.currentContext?.findRenderObject() as RenderBox?;
    if (box == null || stack == null || !box.hasSize || !stack.hasSize) return null;
    return stack.globalToLocal(box.localToGlobal(box.size.center(Offset.zero)));
  }

  @override
  Widget build(BuildContext context) {
    final total = gemBalance(widget.added);
    final rows = gemBreakdown(widget.added);
    final pop = _iv(0, 0.28, Curves.elasticOut);
    final countUp = _iv(0.08, 0.5, Curves.easeOutCubic);
    final arrive = _iv(0.45, 0.92, Curves.easeOut);
    final hasPhoto = widget.added.any((e) => e.reason == gemReasonPhoto);

    // Its own messenger: the 'saved' / GPS snack bars of the session stay
    // on the session page instead of covering Continue.
    return ScaffoldMessenger(
      child: Scaffold(
        body: GestureDetector(
          key: const ValueKey('gem-reward'),
          behavior: HitTestBehavior.opaque,
          onTap: _close,
          child: DecoratedBox(
            decoration: const BoxDecoration(gradient: brandGradient),
            child: Stack(
              key: _stack,
              fit: StackFit.expand,
              children: [
                SafeArea(
                  minimum: const EdgeInsets.fromLTRB(24, 12, 24, 16),
                  child: DefaultTextStyle.merge(
                    style: const TextStyle(color: Colors.white),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Align(
                          alignment: Alignment.centerRight,
                          child: AnimatedBuilder(
                            animation: arrive,
                            builder: (context, _) {
                              final v =
                                  widget.balanceBefore +
                                  ((widget.balanceAfter - widget.balanceBefore) * arrive.value).round();
                              final bump = math.sin(arrive.value * math.pi) * 0.12;
                              return Transform.scale(
                                scale: 1 + bump,
                                child: GemPill(key: _chip, text: '$v', bg: Colors.white, fg: const Color(0xFF880E4F)),
                              );
                            },
                          ),
                        ),
                        const Spacer(flex: 2),
                        Center(
                          child: AnimatedBuilder(
                            animation: pop,
                            builder: (context, child) =>
                                Transform.scale(scale: pop.value.clamp(0.0, 1.3), child: child),
                            child: DecoratedBox(
                              key: _big,
                              decoration: BoxDecoration(
                                shape: BoxShape.circle,
                                gradient: RadialGradient(
                                  colors: [const Color(0xFFFF80AB).withValues(alpha: 0.55), Colors.transparent],
                                ),
                              ),
                              child: const Padding(padding: EdgeInsets.all(28), child: GemStone(size: 112)),
                            ),
                          ),
                        ),
                        const SizedBox(height: 8),
                        const Text(
                          'Session complete!',
                          key: ValueKey('gem-reward-title'),
                          textAlign: TextAlign.center,
                          style: TextStyle(fontSize: 30, fontWeight: FontWeight.w900),
                        ),
                        const SizedBox(height: 4),
                        const Text(
                          'You completed a session!',
                          textAlign: TextAlign.center,
                          style: TextStyle(fontSize: 17, color: Colors.white70),
                        ),
                        const SizedBox(height: 14),
                        AnimatedBuilder(
                          animation: countUp,
                          builder: (context, _) => Row(
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              Text(
                                '+${(total * countUp.value).round()}',
                                key: const ValueKey('gem-reward-total'),
                                style: const TextStyle(fontSize: 52, fontWeight: FontWeight.w900, height: 1.1),
                              ),
                              const SizedBox(width: 10),
                              const GemStone(size: 40),
                            ],
                          ),
                        ),
                        Text(
                          gemName,
                          textAlign: TextAlign.center,
                          style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w700),
                        ),
                        const SizedBox(height: 14),
                        for (final (i, r) in rows.indexed)
                          _Appear(
                            animation: _iv(0.3 + i * 0.07, 0.45 + i * 0.07),
                            child: Padding(
                              key: ValueKey('gem-reason-${r.reason}'),
                              padding: const EdgeInsets.symmetric(vertical: 4, horizontal: 12),
                              child: Row(
                                children: [
                                  Expanded(child: Text(gemReasonLabel(r.reason), style: const TextStyle(fontSize: 17))),
                                  Text(
                                    '+${r.delta}',
                                    style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w800),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        const Spacer(flex: 3),
                        if (widget.photoHint && !hasPhoto)
                          Padding(
                            padding: const EdgeInsets.only(bottom: 8),
                            child: Row(
                              mainAxisAlignment: MainAxisAlignment.center,
                              children: [
                                const Icon(Icons.photo_camera_outlined, color: Colors.white, size: 20),
                                const SizedBox(width: 8),
                                Flexible(
                                  child: Text(
                                    'Next: add a photo for +${GemConfig.photo} more',
                                    key: const ValueKey('gem-reward-photo-hint'),
                                    style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        const Text(
                          'Tap anywhere to continue',
                          textAlign: TextAlign.center,
                          style: TextStyle(color: Colors.white70),
                        ),
                        const SizedBox(height: 10),
                        FilledButton(
                          key: const ValueKey('gem-reward-continue'),
                          style: FilledButton.styleFrom(
                            minimumSize: const Size.fromHeight(56),
                            backgroundColor: Colors.white,
                            foregroundColor: brandDeep,
                          ),
                          onPressed: _close,
                          child: const Text('Continue', style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
                        ),
                      ],
                    ),
                  ),
                ),
                IgnorePointer(
                  child: AnimatedBuilder(
                    animation: _confetti,
                    builder: (context, _) =>
                        CustomPaint(painter: ConfettiPainter(_bits, _confetti.value), size: Size.infinite),
                  ),
                ),
                IgnorePointer(
                  child: AnimatedBuilder(
                    animation: _c,
                    builder: (context, _) => CustomPaint(
                      painter: GemShowerPainter(_shards, _c.value, from: _centreOf(_big), to: _centreOf(_chip)),
                      size: Size.infinite,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _Appear extends StatelessWidget {
  const _Appear({required this.animation, required this.child});
  final Animation<double> animation;
  final Widget child;

  @override
  Widget build(BuildContext context) => FadeTransition(
    opacity: animation,
    child: SlideTransition(
      position: Tween(begin: const Offset(0, 0.4), end: Offset.zero).animate(animation),
      child: child,
    ),
  );
}

// ---------------------------------------------------------------- the burst

class GemShard {
  GemShard(this.angle, this.reach, this.delay, this.size, this.spin);
  final double angle, reach, delay, size, spin;
}

List<GemShard> makeGemShards(int n) {
  final r = math.Random(11);
  return [
    for (var i = 0; i < n; i++)
      GemShard(
        (i / n) * math.pi * 2 + r.nextDouble() * 0.5,
        0.55 + r.nextDouble() * 0.45,
        r.nextDouble() * 0.16,
        14 + r.nextDouble() * 12,
        (r.nextDouble() - 0.5) * 2.4,
      ),
  ];
}

const _bitColors = [Color(0xFFFFC1DA), Color(0xFFF48FB1), Colors.white, Color(0xFFFFD54F), Color(0xFF80D8FF)];

List<ConfettiBit> _makeBits(int n) {
  final r = math.Random(5);
  return [
    for (var i = 0; i < n; i++)
      ConfettiBit(
        r.nextDouble(),
        r.nextDouble() * 0.3,
        0.7 + r.nextDouble() * 0.6,
        (r.nextDouble() - 0.5) * 0.12,
        (r.nextDouble() - 0.5) * 14,
        5 + r.nextDouble() * 5,
        _bitColors[i % _bitColors.length],
        r.nextDouble() * math.pi * 2,
      ),
  ];
}

/// Gems bursting out of the big stone ([from]) and then flying into the
/// balance chip ([to]); [t] is the reward animation 0..1. Nothing at t = 1
/// (the end frame) or before the layout is known.
class GemShowerPainter extends CustomPainter {
  GemShowerPainter(this.shards, this.t, {this.from, this.to});
  final List<GemShard> shards;
  final double t;
  final Offset? from, to;

  static const burstStart = 0.1, burstEnd = 0.36, flyEnd = 0.9;

  @override
  void paint(Canvas canvas, Size size) {
    final a = from, b = to;
    if (a == null || b == null || t <= burstStart || t >= 1) return;
    final radius = size.shortestSide * 0.32;
    for (final s in shards) {
      final scatter = a + Offset(math.cos(s.angle), math.sin(s.angle)) * radius * s.reach;
      Offset p;
      double scale = 1, opacity = 1;
      if (t < burstEnd) {
        final k = Curves.easeOutCubic.transform((t - burstStart) / (burstEnd - burstStart));
        p = Offset.lerp(a, scatter, k)!;
        scale = 0.4 + 0.6 * k;
      } else {
        final start = burstEnd + s.delay, end = flyEnd - (0.16 - s.delay) * 0.5;
        final k = Curves.easeInCubic.transform(((t - start) / (end - start)).clamp(0.0, 1.0));
        if (k >= 1) continue; // arrived in the chip
        // A gentle arc on the way up.
        final mid = Offset.lerp(scatter, b, 0.5)! + Offset(-40 * math.cos(s.angle), 30);
        final q = Offset.lerp(Offset.lerp(scatter, mid, k)!, Offset.lerp(mid, b, k)!, k)!;
        p = q;
        scale = 1 - 0.55 * k;
        opacity = k > 0.85 ? (1 - k) / 0.15 : 1;
      }
      final side = s.size * scale;
      canvas.save();
      canvas.translate(p.dx, p.dy);
      canvas.rotate(s.spin * t);
      paintGem(
        canvas,
        Rect.fromCenter(center: Offset.zero, width: side, height: side),
        opacity: opacity,
        sparkle: false,
      );
      canvas.restore();
    }
  }

  @override
  bool shouldRepaint(GemShowerPainter old) => old.t != t || old.from != from || old.to != to;
}
