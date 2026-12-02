/// Finish celebration (ADDENDUM K): full-screen summary after slide-to-stop
/// and the check-in: animated XP breakdown, level progress / level-up,
/// newly unlocked badges, confetti (CustomPainter), haptic and the
/// generated beep. Tap anywhere (or Continue) to skip.
library;

import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:audioplayers/audioplayers.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../haptics.dart';
import '../theme.dart';
import '../workout_model.dart';
import 'game_engine.dart';
import 'game_service.dart';
import 'game_widgets.dart' show badgeIcon, formatXp, tierColors;

/// A short three-beep alert as a 16-bit mono WAV (no bundled asset needed).
Uint8List beepWav({int beeps = 3, int ms = 160, int gapMs = 90, double hz = 1046}) {
  const rate = 22050;
  final tone = rate * ms ~/ 1000, gap = rate * gapMs ~/ 1000;
  final n = beeps * (tone + gap);
  final b = ByteData(44 + n * 2);
  void str(int o, String s) {
    for (var i = 0; i < s.length; i++) {
      b.setUint8(o + i, s.codeUnitAt(i));
    }
  }

  str(0, 'RIFF');
  b.setUint32(4, 36 + n * 2, Endian.little);
  str(8, 'WAVE');
  str(12, 'fmt ');
  b.setUint32(16, 16, Endian.little);
  b.setUint16(20, 1, Endian.little);
  b.setUint16(22, 1, Endian.little);
  b.setUint32(24, rate, Endian.little);
  b.setUint32(28, rate * 2, Endian.little);
  b.setUint16(32, 2, Endian.little);
  b.setUint16(34, 16, Endian.little);
  str(36, 'data');
  b.setUint32(40, n * 2, Endian.little);
  for (var i = 0; i < n; i++) {
    final k = i % (tone + gap);
    final v = k < tone ? math.sin(2 * math.pi * hz * k / rate) * 0.6 * 32767 : 0.0;
    b.setInt16(44 + i * 2, v.round(), Endian.little);
  }
  return b.buffer.asUint8List();
}

/// After finishing [w]: computes the new state and shows the celebration
/// when gamification is on and something was earned. [before] is the state
/// computed before [w] was finished.
Future<void> celebrateFinish(BuildContext context, Workout w, GameState before) async {
  final game = Game.instance;
  if (!game.enabled) return;
  final after = await game.current();
  if (after == null || !context.mounted || !game.enabled) return;
  final diff = diffGame(before, after);
  final reward = workoutReward(w, before, after);
  if (reward.total <= 0 && diff.newBadges.isEmpty) return;
  await showCelebration(context, reward: reward, diff: diff, before: before, after: after);
}

Future<void> showCelebration(
  BuildContext context, {
  required XpBreakdown reward,
  required GameDiff diff,
  required GameState before,
  required GameState after,
  bool sound = true,
}) => Navigator.of(context).push(
  PageRouteBuilder<void>(
    opaque: true,
    transitionDuration: const Duration(milliseconds: 250),
    pageBuilder: (_, _, _) => CelebrationScreen(
      reward: reward,
      diff: diff,
      before: before,
      after: after,
      sound: sound,
    ),
    transitionsBuilder: (_, a, _, child) => FadeTransition(opacity: a, child: child),
  ),
);

class CelebrationScreen extends StatefulWidget {
  const CelebrationScreen({
    super.key,
    required this.reward,
    required this.diff,
    required this.before,
    required this.after,
    this.sound = true,
  });
  final XpBreakdown reward;
  final GameDiff diff;
  final GameState before, after;
  final bool sound;

  static const duration = Duration(milliseconds: 3600);

  @override
  State<CelebrationScreen> createState() => _CelebrationScreenState();
}

class _CelebrationScreenState extends State<CelebrationScreen> with TickerProviderStateMixin {
  late final _c = AnimationController(vsync: this, duration: CelebrationScreen.duration);
  late final _confetti = AnimationController(vsync: this, duration: const Duration(seconds: 4));
  late final List<ConfettiBit> _particles = _makeBits(90);
  AudioPlayer? _player;
  bool _closed = false;
  Timer? _levelBuzz;

  @override
  void initState() {
    super.initState();
    _c.forward();
    _confetti.forward();
    Haptics.play(HapticEvent.celebration); // not on the allow-list: silent
    if (widget.diff.leveledUp) {
      _levelBuzz = Timer(
        Duration(milliseconds: (CelebrationScreen.duration.inMilliseconds * 0.78).round()),
        () => Haptics.play(HapticEvent.celebration),
      );
    }
    if (widget.sound) _beep();
  }

  Future<void> _beep() async {
    try {
      SystemSound.play(SystemSoundType.alert);
      _player = AudioPlayer();
      await _player!.play(BytesSource(beepWav(beeps: 2, ms: 120, hz: 1318), mimeType: 'audio/wav'));
    } catch (_) {} // sound is a nicety
  }

  @override
  void dispose() {
    _levelBuzz?.cancel();
    _c.dispose();
    _confetti.dispose();
    try {
      _player?.dispose();
    } catch (_) {}
    super.dispose();
  }

  void _close() {
    if (_closed) return;
    _closed = true;
    Navigator.of(context).maybePop();
  }

  List<({String label, int xp, IconData icon, List<String> details})> get _rows {
    final r = widget.reward;
    return [
      if (r.workout != 0) (label: 'Workout', xp: r.workout, icon: Icons.fitness_center, details: const []),
      if (r.exercises != 0)
        (label: 'Exercises', xp: r.exercises, icon: Icons.check_circle_outline, details: const []),
      if (r.checkin != 0)
        (label: 'Check-in', xp: r.checkin, icon: Icons.photo_camera_outlined, details: const []),
      if (r.prs != 0)
        (label: 'Personal records', xp: r.prs, icon: Icons.emoji_events, details: r.prLabels),
      if (r.streak != 0)
        (label: 'Streak bonus', xp: r.streak, icon: Icons.local_fire_department, details: const []),
      if (r.goal != 0) (label: 'Weekly goal', xp: r.goal, icon: Icons.flag, details: const []),
      if (r.quests != 0) (label: 'Daily quests', xp: r.quests, icon: Icons.task_alt, details: const []),
      if (r.diet != 0) (label: 'Food log', xp: r.diet, icon: Icons.restaurant, details: const []),
    ];
  }

  Animation<double> _iv(double a, double b, [Curve curve = Curves.easeOut]) =>
      CurvedAnimation(parent: _c, curve: Interval(a, b, curve: curve));

  @override
  Widget build(BuildContext context) {
    final rows = _rows;
    final total = widget.reward.total;
    final after = widget.after;
    final leveled = widget.diff.leveledUp;
    final startProgress = leveled ? 0.0 : widget.before.levelProgress;
    final countUp = _iv(0.05, 0.55, Curves.easeOutCubic);
    final bar = _iv(0.5, 0.8, Curves.easeOutCubic);
    final levelUp = _iv(0.72, 0.95, Curves.elasticOut);
    final badgesIn = _iv(0.8, 1.0);
    final step = rows.isEmpty ? 0.0 : math.min(0.08, 0.45 / rows.length);

    return Scaffold(
      body: GestureDetector(
        key: const ValueKey('celebration'),
        behavior: HitTestBehavior.opaque,
        onTap: _close,
        child: DecoratedBox(
          decoration: const BoxDecoration(gradient: brandGradient),
          child: Stack(
            fit: StackFit.expand,
            children: [
              SafeArea(
                minimum: const EdgeInsets.fromLTRB(24, 16, 24, 16),
                child: DefaultTextStyle.merge(
                  style: const TextStyle(color: Colors.white),
                  child: IconTheme.merge(
                    data: const IconThemeData(color: Colors.white),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        const SizedBox(height: 12),
                        const Text(
                          'Workout complete!',
                          textAlign: TextAlign.center,
                          style: TextStyle(fontSize: 26, fontWeight: FontWeight.bold),
                        ),
                        const SizedBox(height: 8),
                        AnimatedBuilder(
                          animation: countUp,
                          builder: (context, _) => Text(
                            '+${formatXp((total * countUp.value).round())}',
                            key: const ValueKey('celebration-total'),
                            textAlign: TextAlign.center,
                            style: const TextStyle(
                              fontSize: 48,
                              fontWeight: FontWeight.w900,
                              color: Colors.white,
                            ),
                          ),
                        ),
                        const SizedBox(height: 8),
                        Expanded(
                          child: ListView(
                            padding: EdgeInsets.zero,
                            children: [
                              for (final (i, r) in rows.indexed)
                                _Appear(
                                  animation: _iv(0.08 + i * step, 0.2 + i * step),
                                  child: Padding(
                                    key: ValueKey('reward-${r.label}'),
                                    padding: const EdgeInsets.symmetric(vertical: 5),
                                    child: Column(
                                      crossAxisAlignment: CrossAxisAlignment.start,
                                      children: [
                                        Row(
                                          children: [
                                            Icon(r.icon, size: 22),
                                            const SizedBox(width: 10),
                                            Expanded(
                                              child: Text(r.label, style: const TextStyle(fontSize: 17)),
                                            ),
                                            Text(
                                              '+${r.xp} XP',
                                              style: const TextStyle(
                                                fontSize: 17,
                                                fontWeight: FontWeight.bold,
                                              ),
                                            ),
                                          ],
                                        ),
                                        for (final d in r.details)
                                          Padding(
                                            padding: const EdgeInsets.only(left: 32, top: 2),
                                            child: Text(d, style: const TextStyle(color: Colors.white70)),
                                          ),
                                      ],
                                    ),
                                  ),
                                ),
                              const SizedBox(height: 16),
                              AnimatedBuilder(
                                animation: bar,
                                builder: (context, _) {
                                  final v = startProgress + (after.levelProgress - startProgress) * bar.value;
                                  return Column(
                                    crossAxisAlignment: CrossAxisAlignment.stretch,
                                    children: [
                                      Text(
                                        'Level ${after.level}  -  ${after.xpIntoLevel} / ${after.xpForNextLevel} XP',
                                        key: const ValueKey('celebration-level'),
                                        style: const TextStyle(fontWeight: FontWeight.w600),
                                      ),
                                      const SizedBox(height: 6),
                                      ClipRRect(
                                        borderRadius: BorderRadius.circular(6),
                                        child: LinearProgressIndicator(
                                          value: v.clamp(0.0, 1.0),
                                          minHeight: 12,
                                          color: Colors.white,
                                          backgroundColor: Colors.white24,
                                        ),
                                      ),
                                    ],
                                  );
                                },
                              ),
                              if (leveled)
                                AnimatedBuilder(
                                  animation: levelUp,
                                  builder: (context, child) => Transform.scale(
                                    scale: levelUp.value.clamp(0.0, 1.4),
                                    child: child,
                                  ),
                                  child: Padding(
                                    key: const ValueKey('celebration-levelup'),
                                    padding: const EdgeInsets.only(top: 18),
                                    child: Column(
                                      children: [
                                        const Icon(Icons.keyboard_double_arrow_up, size: 40),
                                        const Text(
                                          'LEVEL UP!',
                                          style: TextStyle(
                                            fontSize: 30,
                                            fontWeight: FontWeight.w900,
                                            letterSpacing: 2,
                                          ),
                                        ),
                                        Text(
                                          'You reached level ${widget.diff.levelAfter}',
                                          style: const TextStyle(fontSize: 17),
                                        ),
                                      ],
                                    ),
                                  ),
                                ),
                              if (widget.diff.newBadges.isNotEmpty)
                                _Appear(
                                  animation: badgesIn,
                                  child: Padding(
                                    padding: const EdgeInsets.only(top: 20),
                                    child: Column(
                                      crossAxisAlignment: CrossAxisAlignment.stretch,
                                      children: [
                                        Text(
                                          widget.diff.newBadges.length == 1
                                              ? 'New badge unlocked'
                                              : '${widget.diff.newBadges.length} new badges unlocked',
                                          textAlign: TextAlign.center,
                                          style: const TextStyle(
                                            fontSize: 18,
                                            fontWeight: FontWeight.bold,
                                          ),
                                        ),
                                        const SizedBox(height: 10),
                                        Wrap(
                                          alignment: WrapAlignment.center,
                                          spacing: 14,
                                          runSpacing: 12,
                                          children: [
                                            for (final b in widget.diff.newBadges)
                                              SizedBox(
                                                key: ValueKey('new-badge-${b.def.id}'),
                                                width: 92,
                                                child: Column(
                                                  children: [
                                                    Container(
                                                      width: 60,
                                                      height: 60,
                                                      decoration: BoxDecoration(
                                                        shape: BoxShape.circle,
                                                        color: Colors.white24,
                                                        border: Border.all(
                                                          color: tierColors[b.def.tier] ?? Colors.white,
                                                          width: 3,
                                                        ),
                                                      ),
                                                      child: Icon(badgeIcon(b.def.icon), size: 30),
                                                    ),
                                                    const SizedBox(height: 4),
                                                    Text(
                                                      b.def.title,
                                                      textAlign: TextAlign.center,
                                                      maxLines: 2,
                                                      style: const TextStyle(fontWeight: FontWeight.w600),
                                                    ),
                                                  ],
                                                ),
                                              ),
                                          ],
                                        ),
                                      ],
                                    ),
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
                          key: const ValueKey('celebration-continue'),
                          style: FilledButton.styleFrom(
                            minimumSize: const Size.fromHeight(56),
                            backgroundColor: Colors.white,
                            foregroundColor: brandDeep,
                          ),
                          onPressed: _close,
                          child: const Text(
                            'Continue',
                            style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
              IgnorePointer(
                child: AnimatedBuilder(
                  animation: _confetti,
                  builder: (context, _) => CustomPaint(
                    painter: ConfettiPainter(_particles, _confetti.value),
                    size: Size.infinite,
                  ),
                ),
              ),
            ],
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

// ---------------------------------------------------------------- confetti

class ConfettiBit {
  ConfettiBit(this.x, this.delay, this.speed, this.drift, this.spin, this.size, this.color, this.phase);
  final double x, delay, speed, drift, spin, size, phase;
  final Color color;
}

const _confettiColors = [
  Color(0xFFFFD54F),
  Color(0xFF69F0AE),
  Color(0xFFFF8A80),
  Color(0xFF80D8FF),
  Colors.white,
  Color(0xFFEA80FC),
];

List<ConfettiBit> _makeBits(int n) {
  final r = math.Random(7);
  return [
    for (var i = 0; i < n; i++)
      ConfettiBit(
        r.nextDouble(),
        r.nextDouble() * 0.35,
        0.7 + r.nextDouble() * 0.6,
        (r.nextDouble() - 0.5) * 0.12,
        (r.nextDouble() - 0.5) * 14,
        6 + r.nextDouble() * 6,
        _confettiColors[i % _confettiColors.length],
        r.nextDouble() * math.pi * 2,
      ),
  ];
}

/// Falling paper bits; [t] runs 0..1 once.
class ConfettiPainter extends CustomPainter {
  ConfettiPainter(this.particles, this.t);
  final List<ConfettiBit> particles;
  final double t;

  @override
  void paint(Canvas canvas, Size size) {
    if (t <= 0 || t >= 1) return;
    final paint = Paint();
    for (final p in particles) {
      final local = ((t - p.delay) / (1 - p.delay)).clamp(0.0, 1.0);
      if (local <= 0) continue;
      final y = -20 + local * p.speed * (size.height + 60);
      if (y > size.height + 20) continue;
      final x = (p.x + p.drift * local + 0.02 * math.sin(p.phase + local * 10)) * size.width;
      final fade = local > 0.8 ? (1 - local) / 0.2 : 1.0;
      paint.color = p.color.withValues(alpha: fade.clamp(0.0, 1.0));
      canvas.save();
      canvas.translate(x, y);
      canvas.rotate(p.phase + p.spin * local);
      canvas.drawRect(
        Rect.fromCenter(center: Offset.zero, width: p.size, height: p.size * 0.5),
        paint,
      );
      canvas.restore();
    }
  }

  @override
  bool shouldRepaint(ConfettiPainter old) => old.t != t;
}
