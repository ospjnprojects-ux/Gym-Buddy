/// THE YOGA RUN SCREEN (ADDENDUM P, 'wait for the timer'). Vertical BARS,
/// one per pose, side by side in a horizontally scrollable row: the current
/// pose's bar fills bottom-up with its hold time, done poses stay filled,
/// the transition is a calm gap between bars. The big display shows ONLY
/// `countdown <gap> pose name` in the yoga script; plus pause / resume /
/// stop and the language bar. A trailing '+' bar adds one more set (repeat);
/// after the last set it is the way to go again, or Finish.
///
/// Driven by [YogaRunner] (timestamp based: locking the screen or leaving
/// the app keeps time; coming back catches up without replaying old cues).
/// Sound cues only through [YogaSounds] (drum after each hold, bell after
/// each set); no vibration. The screen stays awake while it is open. Actual
/// holds are written into the block as they happen ([YogaRunScreen.onSave]).
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

import 'theme.dart';
import 'yoga_block.dart';
import 'yoga_runner.dart';
import 'yoga_sounds.dart';
import 'yoga_terms.dart';
import 'yoga_ui.dart';

/// How the run screen was left.
enum YogaRunExit {
  /// "Finish": the run is over (a yoga session's workout ends here).
  finish,

  /// Left without finishing (after a stop: "Close").
  close,
}

/// Opens the run screen for [block] (a fresh run from set 1; recorded times
/// are cleared first). [onSave] persists after every recorded hold.
Future<YogaRunExit?> showYogaRun(
  BuildContext context, {
  required YogaBlock block,
  required String title,
  required Future<void> Function() onSave,
  String? color,
}) => Navigator.of(context).push<YogaRunExit>(
  MaterialPageRoute(
    fullscreenDialog: true,
    builder: (_) => YogaRunScreen(block: block, title: title, onSave: onSave, color: color),
  ),
);

class YogaRunScreen extends StatefulWidget {
  const YogaRunScreen({
    super.key,
    required this.block,
    required this.onSave,
    this.title = '',
    this.color,
    this.clock,
    this.sounds,
    this.wakelock = true,
  });
  final YogaBlock block;
  final Future<void> Function() onSave;
  final String title;

  /// The session colour ("#RRGGBB"); the bars use the brand gradient.
  final String? color;

  /// Test hooks: the clock (default DateTime.now) and the sounds (default
  /// the audio player with the user's volume / mute).
  final DateTime Function()? clock;
  final YogaSounds? sounds;
  final bool wakelock;

  /// Test hooks for runs opened through [showYogaRun] (e.g. from a workout
  /// page): a fake clock, fake sounds, no wakelock.
  static DateTime Function()? debugClock;
  static YogaSounds Function()? debugSounds;
  static bool debugWakelock = true;

  @override
  State<YogaRunScreen> createState() => YogaRunScreenState();
}

class YogaRunScreenState extends State<YogaRunScreen> with WidgetsBindingObserver {
  late final YogaRunner run = YogaRunner(widget.block, startAt: _now())..onRecord = _save;
  late final bool _ownSounds = widget.sounds == null && YogaRunScreen.debugSounds == null;
  late final YogaSounds _sounds =
      widget.sounds ?? YogaRunScreen.debugSounds?.call() ?? AudioYogaSounds(YogaPrefs.store);
  late final bool _wake = widget.wakelock && YogaRunScreen.debugWakelock;
  final _scroll = ScrollController();
  Timer? _tick;
  int _shownPose = -1, _shownSet = -1;
  bool _asking = false;

  DateTime _now() => (widget.clock ?? YogaRunScreen.debugClock ?? DateTime.now)();

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    if (_wake) {
      try {
        WakelockPlus.enable().catchError((_) {});
      } catch (_) {}
    }
    _tick = Timer.periodic(const Duration(milliseconds: 100), (_) => _onTick());
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _tick?.cancel();
    _scroll.dispose();
    if (_ownSounds) _sounds.dispose();
    if (_wake) {
      try {
        WakelockPlus.disable().catchError((_) {});
      } catch (_) {}
    }
    super.dispose();
  }

  /// Back from the background / screen lock: catch up at once (old cues are
  /// not replayed: [playCues] only plays events of the last 3 seconds).
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && mounted) _onTick();
  }

  void _save() => widget.onSave().catchError((_) {});

  void _onTick() {
    if (!mounted) return;
    final now = _now();
    _handle(run.tick(now), now);
    setState(() {});
    _follow();
  }

  void _handle(List<YogaEvent> ev, DateTime now) {
    if (ev.isNotEmpty) playCues(_sounds, ev, now);
  }

  /// Keeps the current bar in view (centred) when the pose changes.
  void _follow() {
    if (run.poseIndex == _shownPose && run.setIndex == _shownSet) return;
    _shownPose = run.poseIndex;
    _shownSet = run.setIndex;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scroll.hasClients) return;
      final p = _scroll.position;
      final x =
          (_barLeft(run.isFinished ? widget.block.poses.length : run.poseIndex) +
                  barWidth / 2 -
                  p.viewportDimension / 2)
              .clamp(0.0, p.maxScrollExtent);
      _scroll.animateTo(x, duration: const Duration(milliseconds: 600), curve: Curves.easeInOutCubic);
    });
  }

  static const barWidth = 46.0, barGap = 18.0, rowPad = 24.0;
  double _barLeft(int i) => rowPad + i * (barWidth + barGap);

  void pauseOrResume() {
    final now = _now();
    setState(() {
      if (run.paused) {
        run.resume(now);
      } else {
        _handle(run.pause(now), now);
      }
    });
  }

  /// Stop asks first (the run pauses meanwhile); held times are kept.
  Future<void> askStop() async {
    if (run.isDone || _asking) return;
    _asking = true;
    final wasRunning = !run.paused;
    if (wasRunning) _handle(run.pause(_now()), _now());
    setState(() {});
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('Stop here?'),
        content: const Text('What you held so far is kept.'),
        actions: [
          TextButton(
            key: const ValueKey('run-keep-going'),
            onPressed: () => Navigator.pop(c, false),
            child: const Text('Keep going'),
          ),
          FilledButton(
            key: const ValueKey('run-stop-confirm'),
            onPressed: () => Navigator.pop(c, true),
            child: const Text('Stop'),
          ),
        ],
      ),
    );
    _asking = false;
    if (!mounted) return;
    final now = _now();
    setState(() {
      if (ok == true) {
        _handle(run.stop(now), now);
        _sounds.stop();
      } else if (wasRunning) {
        run.resume(now);
      }
    });
  }

  void addSet() {
    final now = _now();
    setState(() {
      if (run.addSet(now)) _save();
    });
    _follow();
  }

  void _leave(YogaRunExit how) => Navigator.of(context).pop(how);

  // ------------------------------------------------------------ build

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return PopScope(
      canPop: run.isDone,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) askStop();
      },
      child: Scaffold(
        backgroundColor: scheme.surface,
        body: SafeArea(
          child: YogaLang(
            builder: (context, lang) => Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _top(context),
                const SizedBox(height: 6),
                const Center(child: YogaLanguageBar(compact: true)),
                Expanded(child: _display(context, lang)),
                _setLine(context, lang),
                const SizedBox(height: 14),
                SizedBox(height: barAreaHeight, child: _bars(context, lang)),
                const SizedBox(height: 22),
                _controls(context, lang),
                const SizedBox(height: 16),
              ],
            ),
          ),
        ),
      ),
    );
  }

  static const barAreaHeight = 236.0, barHeight = 200.0;

  Widget _top(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return SizedBox(
      height: 48,
      child: Row(
        children: [
          IconButton(
            key: const ValueKey('run-close-x'),
            tooltip: run.isDone ? 'Close' : 'Stop',
            icon: Icon(Icons.close, color: scheme.onSurfaceVariant),
            onPressed: () => run.isDone ? _leave(run.isFinished ? YogaRunExit.finish : YogaRunExit.close) : askStop(),
          ),
          Expanded(
            child: Text(
              widget.title,
              textAlign: TextAlign.center,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: Theme.of(context).textTheme.titleSmall?.copyWith(color: scheme.onSurfaceVariant),
            ),
          ),
          const SizedBox(width: 48),
        ],
      ),
    );
  }

  /// The ONLY big text: `countdown <gap> pose name`. During a transition it
  /// counts the gap down and names the pose that comes next, softly.
  Widget _display(BuildContext context, YogaLanguage lang) {
    final scheme = Theme.of(context).colorScheme;
    final now = _now();
    final terms = YogaTerms.of(lang);
    final poses = widget.block.poses;
    Widget body;
    if (run.isDone) {
      final held = run.totalHeldS;
      body = Column(
        key: const ValueKey('run-done-body'),
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            run.isFinished ? Icons.check_circle_outline : Icons.stop_circle_outlined,
            size: 64,
            color: scheme.primary,
          ),
          const SizedBox(height: 14),
          Text(
            '${terms.time}  ${yogaClock(held)}',
            key: const ValueKey('run-total'),
            style: TextStyle(
              fontSize: 40,
              fontWeight: FontWeight.w300,
              color: scheme.onSurface,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
          const SizedBox(height: 6),
          Text(
            '${terms.setsLabel(run.isFinished ? widget.block.sets : run.setIndex + 1)}  ·  '
            '${terms.posesLabel(widget.block.posesDone)}',
            style: TextStyle(fontSize: 17, color: scheme.onSurfaceVariant),
          ),
        ],
      );
    } else {
      final transition = run.phase == YogaPhase.transition;
      final next = transition
          ? (run.poseIndex + 1 < poses.length
                ? poses[run.poseIndex + 1]
                : (run.setIndex + 1 < run.setCount ? poses.first : null))
          : run.currentPose;
      final name = next == null ? '' : yogaName(next, lang);
      final soft = transition || run.paused;
      final ink = soft ? scheme.onSurfaceVariant.withValues(alpha: 0.7) : scheme.onSurface;
      body = AnimatedOpacity(
        duration: const Duration(milliseconds: 400),
        opacity: run.paused ? 0.55 : 1,
        child: Text.rich(
          TextSpan(
            children: [
              TextSpan(
                text: yogaClock(run.remainingS(now)),
                style: TextStyle(
                  fontSize: 76,
                  fontWeight: FontWeight.w200,
                  letterSpacing: -1,
                  fontFeatures: const [FontFeature.tabularFigures()],
                  color: ink,
                ),
              ),
              TextSpan(
                text: '   ',
                style: TextStyle(fontSize: 40, color: ink),
              ),
              TextSpan(
                text: name,
                style: TextStyle(fontSize: 38, fontWeight: FontWeight.w500, height: 1.3, color: ink),
              ),
            ],
          ),
          key: const ValueKey('run-big'),
          textAlign: TextAlign.center,
          maxLines: 3,
          overflow: TextOverflow.ellipsis,
        ),
      );
    }
    return Center(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 20),
        child: AnimatedSwitcher(
          duration: const Duration(milliseconds: 450),
          // A new key per phase of the screen (live / done, again after '+').
          child: KeyedSubtree(key: ValueKey('display-${run.isDone}-${widget.block.sets}'), child: body),
        ),
      ),
    );
  }

  /// "सेट 2 / 3" with one quiet dot per set.
  Widget _setLine(BuildContext context, YogaLanguage lang) {
    final scheme = Theme.of(context).colorScheme;
    final n = run.setCount, cur = run.isFinished ? n : run.setIndex + 1;
    return Row(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        Text(
          '${YogaTerms.of(lang).set} $cur / $n',
          key: const ValueKey('run-set'),
          style: TextStyle(fontSize: 15, color: scheme.onSurfaceVariant, fontWeight: FontWeight.w600),
        ),
        const SizedBox(width: 10),
        for (var s = 0; s < n.clamp(0, 12); s++)
          Container(
            width: 7,
            height: 7,
            margin: const EdgeInsets.symmetric(horizontal: 3),
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: s < (run.isFinished ? n : run.setIndex)
                  ? scheme.primary
                  : s == run.setIndex
                  ? scheme.primary.withValues(alpha: 0.4)
                  : scheme.outlineVariant,
            ),
          ),
      ],
    );
  }

  Widget _bars(BuildContext context, YogaLanguage lang) {
    final now = _now();
    final poses = widget.block.poses;
    final fills = run.barFills(now);
    final transition = run.phase == YogaPhase.transition;
    final gapFill = transition ? run.phaseFraction(now) : 0.0;
    return LayoutBuilder(
      builder: (context, box) => SingleChildScrollView(
        key: const ValueKey('run-bars'),
        controller: _scroll,
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: rowPad),
        child: ConstrainedBox(
          constraints: BoxConstraints(minWidth: box.maxWidth - 2 * rowPad),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              for (var i = 0; i < poses.length; i++) ...[
                PoseBar(
                  key: ValueKey('run-bar-$i'),
                  fill: fills[i],
                  current: !run.isDone && i == run.poseIndex && run.phase == YogaPhase.hold,
                  label: holdLabel(poses[i].holdS),
                ),
                _Gap(fill: transition && i == run.poseIndex ? gapFill : 0),
              ],
              PlusBar(
                key: const ValueKey('run-plus'),
                label: '+ ${YogaTerms.of(lang).set}',
                prominent: run.isFinished,
                enabled: !run.isStopped && widget.block.sets < maxYogaSets,
                onTap: addSet,
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _controls(BuildContext context, YogaLanguage lang) {
    const h = 64.0;
    final big = FilledButton.styleFrom(
      minimumSize: const Size.fromHeight(h),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(h / 2)),
    );
    const label = TextStyle(fontSize: 19, fontWeight: FontWeight.w700);
    final Widget row;
    if (run.isDone) {
      row = Row(
        children: [
          if (run.isStopped) ...[
            Expanded(
              child: OutlinedButton(
                key: const ValueKey('run-close'),
                style: OutlinedButton.styleFrom(
                  minimumSize: const Size.fromHeight(h),
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(h / 2)),
                ),
                onPressed: () => _leave(YogaRunExit.close),
                child: const Text('Close', style: TextStyle(fontSize: 17)),
              ),
            ),
            const SizedBox(width: 12),
          ],
          Expanded(
            flex: 2,
            child: FilledButton.icon(
              key: const ValueKey('run-finish'),
              style: big,
              onPressed: () => _leave(YogaRunExit.finish),
              icon: const Icon(Icons.check),
              label: const Text('Finish', style: label),
            ),
          ),
        ],
      );
    } else {
      row = Row(
        children: [
          SizedBox(
            width: h,
            height: h,
            child: IconButton.outlined(
              key: const ValueKey('run-stop'),
              tooltip: 'Stop',
              iconSize: 28,
              onPressed: askStop,
              icon: const Icon(Icons.stop_rounded),
            ),
          ),
          const SizedBox(width: 14),
          Expanded(
            child: FilledButton.icon(
              key: const ValueKey('run-pause'),
              style: big,
              onPressed: pauseOrResume,
              icon: Icon(run.paused ? Icons.play_arrow_rounded : Icons.pause_rounded, size: 28),
              label: Text(run.paused ? 'Resume' : 'Pause', style: label),
            ),
          ),
        ],
      );
    }
    return Padding(padding: const EdgeInsets.symmetric(horizontal: 24), child: row);
  }
}

/// One pose: a tall rounded bar filling bottom-up ([fill] 0..1) with the
/// purple-blue gradient; its hold time below. The current one is ringed.
class PoseBar extends StatelessWidget {
  const PoseBar({super.key, required this.fill, required this.label, this.current = false});
  final double fill;
  final String label;
  final bool current;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final dark = Theme.of(context).brightness == Brightness.dark;
    const w = YogaRunScreenState.barWidth, h = YogaRunScreenState.barHeight;
    final f = fill.clamp(0.0, 1.0);
    return Semantics(
      label: '$label, ${(f * 100).round()} percent',
      child: Column(
        children: [
          Container(
            width: w,
            height: h,
            decoration: BoxDecoration(
              color: dark ? scheme.surfaceContainerHighest : scheme.surfaceContainerHigh,
              borderRadius: BorderRadius.circular(16),
              border: current ? Border.all(color: scheme.primary.withValues(alpha: 0.7), width: 2) : null,
            ),
            clipBehavior: Clip.antiAlias,
            alignment: Alignment.bottomCenter,
            child: FractionallySizedBox(
              heightFactor: f,
              widthFactor: 1,
              child: const DecoratedBox(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.bottomCenter,
                    end: Alignment.topCenter,
                    colors: [brandBlue, brandViolet, brandPurple],
                  ),
                ),
              ),
            ),
          ),
          const SizedBox(height: 8),
          Text(
            label,
            style: TextStyle(
              fontSize: 13,
              fontWeight: current ? FontWeight.w800 : FontWeight.w500,
              color: current ? scheme.primary : scheme.onSurfaceVariant,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
        ],
      ),
    );
  }
}

/// The calm gap between two bars; during a transition a hairline grows in it.
class _Gap extends StatelessWidget {
  const _Gap({required this.fill});
  final double fill;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return SizedBox(
      width: YogaRunScreenState.barGap,
      height: YogaRunScreenState.barHeight,
      child: Align(
        alignment: Alignment.bottomCenter,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 100),
          width: 3,
          height: YogaRunScreenState.barHeight * fill.clamp(0.0, 1.0),
          decoration: BoxDecoration(
            color: scheme.primary.withValues(alpha: 0.35),
            borderRadius: BorderRadius.circular(2),
          ),
        ),
      ),
    );
  }
}

/// The trailing '+' bar: one more set. Dashed and quiet while running,
/// filled (prominent) once the last set is done.
class PlusBar extends StatelessWidget {
  const PlusBar({super.key, required this.label, required this.onTap, this.prominent = false, this.enabled = true});
  final String label;
  final VoidCallback onTap;
  final bool prominent, enabled;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    const w = YogaRunScreenState.barWidth + 8, h = YogaRunScreenState.barHeight;
    final fg = !enabled
        ? scheme.outlineVariant
        : prominent
        ? scheme.onPrimaryContainer
        : scheme.primary;
    return Semantics(
      button: true,
      enabled: enabled,
      label: label,
      excludeSemantics: true,
      child: Column(
        children: [
          Material(
            color: prominent && enabled ? scheme.primaryContainer : Colors.transparent,
            borderRadius: BorderRadius.circular(16),
            child: InkWell(
              borderRadius: BorderRadius.circular(16),
              onTap: enabled ? onTap : null,
              child: CustomPaint(
                painter: prominent && enabled ? null : _DashedBar(color: fg.withValues(alpha: 0.7)),
                child: SizedBox(
                  width: w,
                  height: h,
                  child: Icon(Icons.add_rounded, size: 32, color: fg),
                ),
              ),
            ),
          ),
          const SizedBox(height: 8),
          Text(
            label,
            style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: fg),
          ),
        ],
      ),
    );
  }
}

class _DashedBar extends CustomPainter {
  _DashedBar({required this.color});
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.6;
    final path = Path()..addRRect(RRect.fromRectAndRadius(Offset.zero & size, const Radius.circular(16)).deflate(1));
    for (final m in path.computeMetrics()) {
      for (var d = 0.0; d < m.length; d += 10) {
        canvas.drawPath(m.extractPath(d, (d + 5).clamp(0, m.length)), paint);
      }
    }
  }

  @override
  bool shouldRepaint(_DashedBar old) => old.color != color;
}
