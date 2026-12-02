/// ONE CARD FOR EVERY WORKOUT (ADDENDUM Q): today's large card and every day
/// bar are the same [ExpandingSessionCard], so a bar expands EXACTLY like
/// today's card looks (same animation, curve, duration, shape and content
/// layout). Collapsed (t = 0) it is a bar: icon + name + count on the
/// session tint (done), a dashed outline (planned) or a pulsing edge
/// (running). Expanded (t = 1) it is the large gradient card: status and
/// count pills with the pencil top right, the session icon, name and its
/// time (the SUMMARY), "Details" - a tap toggles the exercises / poses and
/// the other data in place - and at the bottom Slide to start, Continue or
/// Repeat today. Today's cards are pinned open; a tap on a bar opens it
/// (one at a time), a tap on its top row folds it back.
library;

import 'dart:ui' show lerpDouble;

import 'package:flutter/material.dart';
import 'package:flutter/physics.dart';

import '../presets/icon_keys.dart';
import '../session_style.dart';
import '../slide_control.dart';
import '../timeline/color_engine.dart';
import '../timeline/item_count.dart';
import '../workout_model.dart';
import '../yoga_terms.dart';
import '../yoga_ui.dart';
import 'day_bars.dart';
import 'feel.dart';

/// Which card is open (animated): one bar at a time, plus the cards that
/// are always open (today's). The open card's expansion t is the SINGLE
/// source of truth for its size, its look and the rows around it; taps
/// animate it, and since 0.9.4 a drag on the open card sets it directly
/// from the finger ([beginDrag] / [dragTo] / [endDrag]).
class ExpansionDriver extends ChangeNotifier {
  ExpansionDriver({required TickerProvider vsync})
    : _c = AnimationController(vsync: vsync, duration: const Duration(milliseconds: expandMs)),
      _settle = AnimationController.unbounded(vsync: vsync) {
    _c.addListener(notifyListeners);
    _c.addStatusListener((s) {
      if (s == AnimationStatus.completed) _closing = null;
    });
    _settle.addListener(() {
      if (_manual == null) return;
      _manual = _settle.value.clamp(0.0, 1.0);
      notifyListeners();
    });
  }

  final AnimationController _c;

  /// The release spring of a finger-driven collapse.
  final AnimationController _settle;
  String? _open, _closing;

  /// The open card's t while the finger (or its release spring) drives it.
  double? _manual;
  bool _dragging = false;
  int _gen = 0;

  /// Always open (today's workouts).
  Set<String> pinned = const {};

  /// No animation (reduced motion).
  bool still = false;

  String? get open => _open;
  bool get animating => _c.isAnimating || _settle.isAnimating || _manual != null;

  /// The finger is driving the open card.
  bool get dragging => _dragging;

  /// 0 = a bar, 1 = the large card.
  double t(String key) {
    if (pinned.contains(key)) return 1;
    final m = _manual;
    if (m != null && key == _open) return m;
    final v = expandCurve.transform(_c.value);
    if (key == _open) return v;
    if (key == _closing) return 1 - v;
    return 0;
  }

  bool isOpen(String key) => pinned.contains(key) || key == _open;

  void _run() {
    if (still) {
      _c.value = 1;
      _closing = null;
      notifyListeners();
    } else {
      _c.forward(from: 0);
    }
  }

  /// Opens [key] (the open one folds at the same time).
  void expand(String key) {
    if (_open == key || pinned.contains(key)) return;
    _closing = _open;
    _open = key;
    _run();
  }

  /// Folds the open card.
  void collapse() {
    if (_open == null) return;
    final from = _manual;
    _stopManual();
    _closing = _open;
    _open = null;
    if (from != null && !still) {
      // Continue from where the finger left it: t(closing) = 1 - curve(c).
      var lo = 0.0, hi = 1.0;
      for (var i = 0; i < 24; i++) {
        final m = (lo + hi) / 2;
        if (expandCurve.transform(m) < 1 - from) {
          lo = m;
        } else {
          hi = m;
        }
      }
      _c.value = lo;
      _c.forward();
    } else {
      _run();
    }
  }

  void _stopManual() {
    _gen++;
    _settle.stop();
    _manual = null;
    _dragging = false;
  }

  /// The finger takes the open card [key] (no-op otherwise); true when it did.
  bool beginDrag(String key) {
    if (_open != key || _c.isAnimating) return false;
    final from = t(key);
    _gen++;
    _settle.stop();
    _manual = from;
    _dragging = true;
    return true;
  }

  /// Collapse progress 0..1 straight from the finger (both directions).
  void dragTo(double progress) {
    if (!_dragging) return;
    final v = (1 - progress).clamp(0.0, 1.0);
    if (v == _manual) return;
    _manual = v;
    notifyListeners();
  }

  /// Progress of the finger-driven collapse (0 = still open).
  double get dragProgress => 1 - (_manual ?? 1);

  /// The finger lifted: [collapse] completes the fold, otherwise it springs
  /// back open; a stiff critically damped spring from where it is, carrying
  /// the release [velocity] (t per second).
  void endDrag({required bool collapse, double velocity = 0}) {
    if (!_dragging) return;
    _dragging = false;
    final from = _manual ?? 1, to = collapse ? 0.0 : 1.0;
    final gen = ++_gen;
    void done() {
      if (gen != _gen) return; // a new drag / tap took over
      if (collapse) {
        _open = null;
        _closing = null;
      }
      _manual = null;
      notifyListeners();
    }

    if (still || (from - to).abs() < 1e-3) {
      done();
      return;
    }
    _settle.value = from;
    _settle
        .animateWith(
          SpringSimulation(
            SpringDescription.withDampingRatio(mass: 1, stiffness: collapseStiffness, ratio: 1),
            from,
            to,
            velocity,
            tolerance: const Tolerance(distance: 0.002, velocity: 0.05),
          ),
        )
        .whenCompleteOrCancel(done);
  }

  /// Forgets a card that disappeared (deleted) without animating.
  void forget(String key) {
    if (_open == key) {
      _open = null;
      _stopManual();
    }
    if (_closing == key) _closing = null;
  }

  @override
  void dispose() {
    _c.dispose();
    _settle.dispose();
    super.dispose();
  }
}

/// White translucent pill on a coloured card.
class CardPill extends StatelessWidget {
  const CardPill({super.key, this.icon, required this.text, this.strong = false, this.trailing});
  final IconData? icon;
  final String text;
  final bool strong;
  final IconData? trailing;

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 7),
    decoration: BoxDecoration(
      color: Colors.white.withValues(alpha: strong ? 0.28 : 0.18),
      borderRadius: BorderRadius.circular(16),
    ),
    child: Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (icon != null) ...[Icon(icon, size: 17, color: Colors.white), const SizedBox(width: 6)],
        Flexible(
          child: Text(
            text,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(color: Colors.white, fontSize: 14.5, fontWeight: FontWeight.w700),
          ),
        ),
        if (trailing != null) ...[const SizedBox(width: 3), Icon(trailing, size: 18, color: Colors.white)],
      ],
    ),
  );
}

String _count(Workout w) => countText(workoutCount(w), YogaPrefs.language.value);

/// Keys of the parts of a card: today's cards keep the 0.7 "hero-*" keys.
class CardKeys {
  const CardKeys(this.w, this.hero);
  final Workout w;
  final bool hero;
  ValueKey<String> get card => ValueKey(hero ? 'hero-card' : 'bar-head-${w.id}');
  ValueKey<String> get name => ValueKey(hero ? 'hero-name' : 'summary-${w.id}');
  ValueKey<String> get edit => ValueKey(hero ? 'hero-edit' : 'edit-${w.id}');
  ValueKey<String> get slide => ValueKey(hero ? 'hero-slide' : 'slide-${w.id}');
  ValueKey<String> get repeat => ValueKey(hero ? 'hero-repeat' : 'repeat-${w.id}');
  ValueKey<String> get resume => ValueKey(hero ? 'hero-continue' : 'continue-${w.id}');
  ValueKey<String> get details => ValueKey(hero ? 'hero-details' : 'items-${w.id}');
  ValueKey<String> get collapse => ValueKey('collapse-${w.id}');
}

/// The card of workout [w]; its expansion comes from [ctx]'s driver.
class ExpandingSessionCard extends StatefulWidget {
  const ExpandingSessionCard({super.key, required this.w, required this.ctx, this.hero = false});
  final Workout w;
  final TimelineCtx ctx;

  /// One of today's cards (always open, "hero-*" keys).
  final bool hero;

  /// The shared animation (parity: today's card and every bar).
  static const duration = Duration(milliseconds: expandMs);
  static const curve = expandCurve;

  @override
  State<ExpandingSessionCard> createState() => _ExpandingSessionCardState();
}

class _ExpandingSessionCardState extends State<ExpandingSessionCard> with SingleTickerProviderStateMixin {
  AnimationController? _pulse;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _sync();
  }

  @override
  void didUpdateWidget(ExpandingSessionCard old) {
    super.didUpdateWidget(old);
    _sync();
  }

  void _sync() {
    final want = widget.w.isRunning && !MediaQuery.disableAnimationsOf(context);
    if (want && _pulse == null) {
      _pulse = AnimationController(vsync: this, duration: const Duration(milliseconds: 1600))..repeat(reverse: true);
    } else if (!want && _pulse != null) {
      _pulse!.dispose();
      _pulse = null;
    }
  }

  @override
  void dispose() {
    _pulse?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final p = _pulse;
    final x = widget.ctx.expansion;
    return AnimatedBuilder(
      animation: p == null ? x : Listenable.merge([x, p]),
      builder: (context, _) => _card(
        context,
        x.t(widget.w.id),
        p == null ? (widget.w.isRunning ? 0.5 : 0) : Curves.easeInOut.transform(p.value),
      ),
    );
  }

  Widget _card(BuildContext context, double t, double pulse) {
    final w = widget.w;
    final ctx = widget.ctx;
    final keys = CardKeys(w, widget.hero);
    final scheme = Theme.of(context).colorScheme;
    final b = Theme.of(context).brightness;
    final hex = cleanColor(w.color) ?? neutralColor;
    final c = sessionColor(hex);
    final deep = Color.lerp(c, Colors.black, 0.22)!;
    final radius = BorderRadius.circular(lerpDouble(barRadius, largeRadius, t)!);
    // A clean handover (0.9.4, the finger can hold any t): the large
    // content is gone below t 0.6, the bar row only appears below 0.4; in
    // between the solid colour block simply morphs - never two ghosted
    // layouts on top of each other.
    final largeOpacity = ((t - 0.6) / 0.4).clamp(0.0, 1.0);
    final barOpacity = ((0.4 - t) / 0.4).clamp(0.0, 1.0);
    final lookT = ((t - 0.15) / 0.5).clamp(0.0, 1.0); // gradient solid down to t 0.65
    final details = ctx.detailsKey == w.id && t > 0.5;
    final open = t >= 0.5;

    // The bar look (fades out) under the large gradient look (fades in).
    Widget barLook() {
      if (w.isPlanned) {
        return CustomPaint(
          foregroundPainter: DashedRRectPainter(color: c.withValues(alpha: 0.85), radius: radius.topLeft.x),
          child: DecoratedBox(decoration: BoxDecoration(color: scheme.surface, borderRadius: radius)),
        );
      }
      return DecoratedBox(
        decoration: BoxDecoration(
          color: Color(tintFor(hex, b)),
          borderRadius: radius,
          border: Border.all(color: c, width: w.isRunning ? 2.2 : 1.4),
          boxShadow: w.isRunning
              ? [BoxShadow(color: c.withValues(alpha: 0.18 + 0.32 * pulse), blurRadius: 6 + 12 * pulse, spreadRadius: 1 + 2 * pulse)]
              : null,
        ),
      );
    }

    final largeLook = DecoratedBox(
      decoration: BoxDecoration(
        borderRadius: radius,
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [Color.lerp(c, Colors.white, 0.06)!, deep],
        ),
        boxShadow: [
          BoxShadow(
            color: c.withValues(alpha: (0.30 + 0.25 * pulse) * t),
            blurRadius: 22 + 10 * pulse,
            spreadRadius: 2 * pulse,
            offset: const Offset(0, 10),
          ),
        ],
      ),
    );

    return Semantics(
      container: true,
      child: Stack(
        fit: StackFit.expand,
        children: [
          if (lookT < 1) Opacity(opacity: 1 - lookT, child: barLook()),
          if (lookT > 0) Opacity(opacity: lookT, child: largeLook),
          ClipRRect(
            borderRadius: radius,
            child: Material(
              type: MaterialType.transparency,
              child: InkWell(
                key: keys.card,
                onTap: open ? () => ctx.toggleDetails(w.id) : () => ctx.expand(w.id),
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    if (lookT > 0)
                      // Soft light from the top corner: depth without noise.
                      IgnorePointer(
                        child: Opacity(
                          opacity: lookT,
                          child: DecoratedBox(
                            decoration: BoxDecoration(
                              gradient: RadialGradient(
                                center: const Alignment(0.85, -1),
                                radius: 1.1,
                                colors: [Colors.white.withValues(alpha: 0.16), Colors.white.withValues(alpha: 0)],
                              ),
                            ),
                          ),
                        ),
                      ),
                    if (largeOpacity > 0)
                      Opacity(
                        opacity: largeOpacity,
                        child: IgnorePointer(
                          ignoring: largeOpacity < 0.5,
                          child: OverflowBox(
                            alignment: Alignment.topCenter,
                            minHeight: ctx.largeHeight,
                            maxHeight: ctx.largeHeight,
                            child: _Large(w: w, ctx: ctx, color: c, details: details, keys: keys, hero: widget.hero),
                          ),
                        ),
                      ),
                    if (barOpacity > 0)
                      Opacity(
                        opacity: barOpacity,
                        child: IgnorePointer(
                          ignoring: barOpacity < 0.5,
                          child: Align(
                            alignment: Alignment.topCenter,
                            child: SizedBox(
                              height: barHeight,
                              child: _BarRow(w: w, chip: w.isDone ? ctx.gym?.chipFor(w.id) : null),
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// The collapsed bar: status badge, name, count chip.
class _BarRow extends StatelessWidget {
  const _BarRow({required this.w, this.chip});
  final Workout w;

  /// Gym-time deviation and score ("+12 min, 88"), when a target exists.
  final String? chip;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final b = Theme.of(context).brightness;
    final hex = cleanColor(w.color) ?? neutralColor;
    final ink = w.isPlanned ? scheme.onSurface : Color(onTintColor(hex, b));
    final g = chip;
    return Semantics(
      button: true,
      expanded: false,
      label:
          '${w.title}, ${statusLabel(w)}, ${countText(workoutCount(w), YogaPrefs.language.value)}'
          '${g == null ? '' : ', gym time $g'}',
      excludeSemantics: true,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12),
        child: LayoutBuilder(
          // The chip only where the name keeps room (narrow bars drop it).
          builder: (context, box) => Row(
            children: [
              StatusBadge(w: w, size: 36),
              const SizedBox(width: 12),
              Expanded(
                child: Text(
                  w.title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: Theme.of(context).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700, color: ink),
                ),
              ),
              if (g != null && box.maxWidth >= 250) ...[
                const SizedBox(width: 6),
                GymTimeChip(key: ValueKey('gym-chip-${w.id}'), text: g, color: Color(onTintColor(hex, b))),
              ],
              const SizedBox(width: 8),
              CountChip(count: workoutCount(w), color: hex),
            ],
          ),
        ),
      ),
    );
  }
}

/// The small gym-time chip of a done workout ("+12 min, 88"): deviation from
/// the target start and the score (0.11.0).
class GymTimeChip extends StatelessWidget {
  const GymTimeChip({super.key, required this.text, required this.color});
  final String text;
  final Color color;

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
    decoration: BoxDecoration(
      color: color.withValues(alpha: 0.10),
      borderRadius: BorderRadius.circular(10),
      border: Border.all(color: color.withValues(alpha: 0.35)),
    ),
    child: Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(Icons.alarm_on_rounded, size: 13, color: color),
        const SizedBox(width: 3),
        Text(
          text,
          maxLines: 1,
          style: TextStyle(color: color, fontSize: 11.5, fontWeight: FontWeight.w800, height: 1.2),
        ),
      ],
    ),
  );
}

/// The large card: status + count + pencil, the summary (icon, name, time)
/// or the details, then the action.
class _Large extends StatelessWidget {
  const _Large({
    required this.w,
    required this.ctx,
    required this.color,
    required this.details,
    required this.keys,
    required this.hero,
  });
  final Workout w;
  final TimelineCtx ctx;
  final Color color;
  final bool details, hero;
  final CardKeys keys;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final (statusIcon, status) = w.isRunning
        ? (Icons.play_circle, 'Running')
        : w.isDone
        ? (Icons.check_circle, 'Done')
        : (Icons.event_available, 'Planned');
    // Summary first: just the time it took / the estimate (ADDENDUM N).
    final sub = w.isDone ? 'Done in ${timeSummary(w)}' : timeSummary(w);
    // 0.11.0: the gym-time chip of a done workout; on today's planned card
    // the countdown / ETA line when the expected gym time is near.
    final gymChip = w.isDone ? ctx.gym?.chipFor(w.id) : null;
    final eta = hero && w.isPlanned ? ctx.gym?.heroLine : null;
    final top = Row(
      children: [
        // The status gives way first on a narrow card (long count captions).
        Flexible(
          child: Align(
            alignment: Alignment.centerLeft,
            child: CardPill(icon: statusIcon, text: status, strong: true, trailing: hero ? null : Icons.expand_less),
          ),
        ),
        const SizedBox(width: 6),
        CardPill(text: _count(w)),
        // The pencil: top right, the same place on every card.
        EditPencil(key: keys.edit, color: Colors.white, onPressed: () => ctx.open(w)),
      ],
    );
    return Padding(
      padding: const EdgeInsets.fromLTRB(22, 14, 10, 22),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (hero)
            top
          else
            // The top row folds a bar back (today's cards stay open).
            Semantics(
              button: true,
              label: 'Collapse ${w.title}',
              child: GestureDetector(
                key: keys.collapse,
                behavior: HitTestBehavior.opaque,
                onTap: ctx.collapse,
                child: top,
              ),
            ),
          Expanded(
            child: Padding(
              padding: const EdgeInsets.only(right: 10),
              child: AnimatedSwitcher(
                duration: const Duration(milliseconds: heroDetailsMs),
                child: details
                    ? Padding(
                        key: keys.details,
                        padding: const EdgeInsets.only(top: 16),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            Row(
                              children: [
                                Expanded(
                                  child: Text(
                                    w.title,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: t.headlineSmall?.copyWith(color: Colors.white, fontWeight: FontWeight.w800),
                                  ),
                                ),
                                DetailsHint(open: true, color: Colors.white.withValues(alpha: 0.85)),
                              ],
                            ),
                            const SizedBox(height: 10),
                            Expanded(
                              // Long lists scroll inside the card; the edge fades.
                              child: ShaderMask(
                                blendMode: BlendMode.dstIn,
                                shaderCallback: (r) => const LinearGradient(
                                  begin: Alignment.topCenter,
                                  end: Alignment.bottomCenter,
                                  stops: [0, 0.88, 1],
                                  colors: [Colors.white, Colors.white, Colors.transparent],
                                ).createShader(r),
                                child: SingleChildScrollView(
                                  padding: const EdgeInsets.only(bottom: 16),
                                  child: WorkoutDetails(
                                    w: w,
                                    fg: Colors.white,
                                    muted: Colors.white.withValues(alpha: 0.8),
                                    accent: Colors.white,
                                    big: true,
                                  ),
                                ),
                              ),
                            ),
                          ],
                        ),
                      )
                    : LayoutBuilder(
                        key: const ValueKey('face'),
                        builder: (context, box) {
                          final compact = box.maxHeight < 170;
                          // Short cards tighten, then drop the extras before anything clips.
                          final showSub = sub.isNotEmpty && box.maxHeight >= 104;
                          final showHint = box.maxHeight >= 168 && gymChip == null && eta == null;
                          // 0.11.0: the gym pill only where it fits under the name
                          // (large text, small phones); else it joins the time line.
                          final s = MediaQuery.textScalerOf(context).scale(1);
                          final pillH = 18 * s + 14 + (compact ? 6 : 12);
                          final faceH = 34 + (compact ? 8 : 18) + 32 * s + (showSub ? 24 * s + (compact ? 2 : 8) : 0);
                          final hasGym = gymChip != null || eta != null;
                          final showGym = hasGym && box.maxHeight >= faceH + pillH + 6;
                          final icon = (box.maxHeight - 130 - (showGym ? pillH : 0)).clamp(34.0, 124.0);
                          // Tight: the countdown alone ("Leave in 18 min") / time + chip.
                          final line = hasGym && !showGym ? (eta?.split(',').first ?? '$sub  ·  $gymChip') : sub;
                          return SingleChildScrollView(
                            physics: const NeverScrollableScrollPhysics(),
                            child: ConstrainedBox(
                              constraints: BoxConstraints(minHeight: box.maxHeight),
                              child: Semantics(
                                button: true,
                                label: '${w.title}, $sub, show details',
                                excludeSemantics: true,
                                child: GestureDetector(
                                  key: keys.name,
                                  behavior: HitTestBehavior.opaque,
                                  onTap: () => ctx.toggleDetails(w.id),
                                  child: Column(
                                    mainAxisAlignment: MainAxisAlignment.center,
                                    children: [
                                      Container(
                                        width: icon,
                                        height: icon,
                                        decoration: BoxDecoration(
                                          shape: BoxShape.circle,
                                          color: Colors.white.withValues(alpha: 0.18),
                                          border: Border.all(color: Colors.white.withValues(alpha: 0.35), width: 1.5),
                                        ),
                                        child: Icon(iconFor(w.icon), color: Colors.white, size: icon * 0.5),
                                      ),
                                      SizedBox(height: compact ? 8 : 18),
                                      Text(
                                        w.title,
                                        textAlign: TextAlign.center,
                                        maxLines: 2,
                                        overflow: TextOverflow.ellipsis,
                                        style: t.headlineMedium?.copyWith(
                                          color: Colors.white,
                                          fontWeight: FontWeight.w800,
                                          height: 1.12,
                                        ),
                                      ),
                                      if (showSub) ...[
                                        SizedBox(height: compact ? 2 : 8),
                                        Text(
                                          line,
                                          key: line == sub ? null : const ValueKey('hero-gym-line'),
                                          textAlign: TextAlign.center,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: t.titleMedium?.copyWith(color: Colors.white.withValues(alpha: 0.88)),
                                        ),
                                      ],
                                      if (showGym) ...[
                                        SizedBox(height: compact ? 6 : 12),
                                        if (eta != null)
                                          CardPill(key: const ValueKey('hero-eta'), icon: Icons.near_me_rounded, text: eta)
                                        else
                                          CardPill(
                                            key: ValueKey('gym-card-chip-${w.id}'),
                                            icon: Icons.alarm_on_rounded,
                                            text: gymChip!,
                                          ),
                                      ],
                                      if (showHint) ...[
                                        const SizedBox(height: 12),
                                        DetailsHint(open: false, color: Colors.white.withValues(alpha: 0.8)),
                                      ],
                                    ],
                                  ),
                                ),
                              ),
                            ),
                          );
                        },
                      ),
              ),
            ),
          ),
          const SizedBox(height: 14),
          Padding(
            padding: const EdgeInsets.only(right: 12),
            child: _Action(w: w, ctx: ctx, color: color, keys: keys),
          ),
        ],
      ),
    );
  }
}

class _Action extends StatelessWidget {
  const _Action({required this.w, required this.ctx, required this.color, required this.keys});
  final Workout w;
  final TimelineCtx ctx;
  final Color color;
  final CardKeys keys;

  @override
  Widget build(BuildContext context) {
    if (w.isPlanned) {
      // The label never crowds the thumb (narrow phones, large text).
      return LayoutBuilder(
        builder: (context, box) => SlideAction(
          key: keys.slide,
          label: w.date == ctx.today ? 'SLIDE TO START' : 'START TODAY',
          color: Colors.white,
          iconColor: color,
          icon: Icons.play_arrow_rounded,
          height: 74,
          fontSize: (box.maxWidth / 17 / MediaQuery.textScalerOf(context).scale(1)).clamp(11.0, 18.0),
          onCompleted: () => ctx.start(w),
        ),
      );
    }
    final label = Theme.of(context).textTheme.labelLarge?.copyWith(fontSize: 18, fontWeight: FontWeight.w700);
    final white = FilledButton.styleFrom(
      minimumSize: const Size.fromHeight(62),
      backgroundColor: Colors.white,
      foregroundColor: Color.lerp(color, Colors.black, 0.15),
      textStyle: label,
    );
    if (w.isRunning) {
      return CentredAction(
        child: FilledButton.icon(
          key: keys.resume,
          style: white,
          onPressed: () => ctx.open(w),
          icon: const Icon(Icons.play_arrow_rounded),
          label: const Text('Continue workout', maxLines: 1, overflow: TextOverflow.ellipsis),
        ),
      );
    }
    return CentredAction(
      child: FilledButton.icon(
        key: keys.repeat,
        style: white,
        onPressed: () => ctx.repeat(w),
        icon: const Icon(Icons.replay),
        label: const Text('Repeat today', maxLines: 1, overflow: TextOverflow.ellipsis),
      ),
    );
  }
}
