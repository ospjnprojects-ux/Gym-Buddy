/// The rigid, snappy Timeline wheel (ADDENDUM N item 1, ADDENDUM Q): scroll
/// physics with a dead zone and critically damped snap springs onto the
/// rows' anchors (a row on the centre line), and the centre-crossing haptic
/// tracker. The decisions are pure functions (unit-tested); every number
/// comes from feel.dart. 0.9.0 removed the horizontal focus pager and the
/// focus-exit thresholds: everything is up / down.
library;

import 'dart:math' as math;

import 'package:flutter/physics.dart';
import 'package:flutter/widgets.dart';

import 'feel.dart';

// ------------------------------------------------------------- simulation

/// A critically damped spring onto [target] that never overshoots: the
/// release velocity towards the target is capped at w*|distance| (above
/// that a critically damped spring would cross the target once) and
/// velocity away from it is cut ([awayVelocityKeep]). Lands exactly.
class SnapSimulation extends Simulation {
  SnapSimulation({
    required double from,
    required this.target,
    required double velocity,
    double stiffness = snapStiffness,
  }) : super(tolerance: const Tolerance(distance: snapLandDistance, velocity: 20)) {
    final w = math.sqrt(stiffness / snapMass);
    final x0 = from - target;
    var v = velocity;
    if (x0 != 0 && v != 0) {
      final toward = v * x0 < 0;
      if (toward) {
        final cap = w * x0.abs();
        if (v.abs() > cap) v = v.sign * cap;
      } else {
        v *= awayVelocityKeep;
      }
    }
    initialVelocity = v;
    _spring = SpringSimulation(
      SpringDescription.withDampingRatio(mass: snapMass, stiffness: stiffness, ratio: snapDampingRatio),
      from,
      target,
      v,
      tolerance: tolerance,
    );
  }

  final double target;

  /// The velocity actually used (after the no-overshoot cap).
  late final double initialVelocity;
  late final SpringSimulation _spring;

  @override
  double x(double time) => isDone(time) ? target : _spring.x(time);

  @override
  double dx(double time) => isDone(time) ? 0 : _spring.dx(time);

  @override
  bool isDone(double time) => _spring.isDone(time);
}

// --------------------------------------------------------------- decisions

/// How many rows a release with [speed] px/s travels (0 = no fling).
int flingSteps(double speed) {
  if (speed < flingMinVelocity) return 0;
  return (1 + ((speed - flingMinVelocity) / velocityPerExtraRow).floor()).clamp(1, maxFlingRows);
}

/// Where a released drag lands among the sorted [snaps] (px offsets: the
/// rows' anchors). [origin] = the snap point the drag started on (null:
/// none). [focus] (today) is a hard stop: a fling never skips over it.
double snapRelease({
  required List<double> snaps,
  required double pixels,
  required double velocity,
  required double viewport,
  double? origin,
  double? focus,
}) {
  if (snaps.isEmpty) return pixels;
  final steps = flingSteps(velocity.abs());
  if (steps > 0) {
    final dir = velocity.sign;
    final ahead = [
      for (final s in snaps)
        if ((s - pixels) * dir > 0.5) s,
    ]..sort((a, b) => ((a - pixels).abs()).compareTo((b - pixels).abs()));
    final free = pixels + dir * velocity.abs() * freeFlingSeconds;
    if (ahead.isEmpty) return free;
    final next = ahead.first;
    // A row taller than the screen: glide a little, never past its end.
    if ((next - pixels).abs() > viewport * freeRestFraction * 2) {
      return dir > 0 ? math.min(free, next) : math.max(free, next);
    }
    var target = ahead[math.min(steps, ahead.length) - 1];
    final f = focus;
    if (f != null && (f - pixels) * dir > 0.5 && (target - f) * dir > 0.5) target = f;
    return target;
  }
  if (origin != null && (pixels - origin).abs() < leaveDistance) return origin;
  var nearest = snaps.first;
  for (final s in snaps) {
    if ((s - pixels).abs() < (nearest - pixels).abs()) nearest = s;
  }
  if ((nearest - pixels).abs() > viewport * freeRestFraction) return pixels; // free reading
  return nearest;
}

// ---------------------------------------------------------------- physics

/// Shared, mutable gesture state between the Timeline screen and its
/// [TimelinePhysics] (physics objects themselves are immutable).
class TimelineFeel {
  /// A finger touched the wheel (a drag, or a hold that stopped a motion):
  /// the next ballistic is a snap decision.
  bool release = false;

  /// The snap the last decision chose; reused when the dimensions change
  /// mid-flight (the spring keeps its target instead of stopping dead).
  double? target;

  /// The screen's decision: target offset for a release (null: free).
  double? Function(double pixels, double velocity)? resolve;

  /// Where the chosen target is NOW (rows change height while a card
  /// collapses after the release): the landing follows its row.
  double? Function()? retarget;

  void beginDrag() {
    release = true;
    target = null;
  }

  /// A programmatic jump / animation (back to today, centring a bar): no
  /// snap decision, no stale target.
  void programmatic() {
    release = false;
    target = null;
  }

  double? ballisticTarget(double pixels, double velocity) {
    if (release) {
      release = false;
      final t = resolve?.call(pixels, velocity);
      target = t;
      return t;
    }
    if (target != null) target = retarget?.call() ?? target;
    return target;
  }
}

/// No bounce, a dead zone, and spring landings chosen by
/// [TimelineFeel.resolve]. Programmatic jumps / animations are left alone.
class TimelinePhysics extends ScrollPhysics {
  const TimelinePhysics({required this.feel, super.parent});
  final TimelineFeel feel;

  @override
  TimelinePhysics applyTo(ScrollPhysics? ancestor) => TimelinePhysics(feel: feel, parent: buildParent(ancestor));

  @override
  double get dragStartDistanceMotionThreshold => dragDeadZone;

  /// Clamping (as ClampingScrollPhysics, on every platform): no overscroll.
  @override
  double applyBoundaryConditions(ScrollMetrics position, double value) {
    if (value < position.pixels && position.pixels <= position.minScrollExtent) return value - position.pixels;
    if (position.maxScrollExtent <= position.pixels && position.pixels < value) return value - position.pixels;
    if (value < position.minScrollExtent && position.minScrollExtent < position.pixels) {
      return value - position.minScrollExtent;
    }
    if (position.pixels < position.maxScrollExtent && position.maxScrollExtent < value) {
      return value - position.maxScrollExtent;
    }
    return 0;
  }

  @override
  Simulation? createBallisticSimulation(ScrollMetrics position, double velocity) {
    final p = position.pixels;
    final raw = feel.ballisticTarget(p, velocity);
    if (raw == null) {
      if (position.outOfRange) {
        final to = p.clamp(position.minScrollExtent, position.maxScrollExtent);
        return SnapSimulation(from: p, target: to, velocity: 0);
      }
      return null;
    }
    final t = raw.clamp(position.minScrollExtent, position.maxScrollExtent);
    if ((t - p).abs() < 0.01) return null;
    return SnapSimulation(from: p, target: t, velocity: velocity);
  }
}

/// The Timeline's controller: programmatic scrolls (jumpTo, animateTo) tell
/// [feel] so they are never re-snapped.
class TimelineScrollController extends ScrollController {
  TimelineScrollController(this.feel, {super.initialScrollOffset});
  final TimelineFeel feel;

  @override
  ScrollPosition createScrollPosition(ScrollPhysics physics, ScrollContext context, ScrollPosition? oldPosition) =>
      _TimelinePosition(
        feel: feel,
        physics: physics,
        context: context,
        oldPosition: oldPosition,
        initialPixels: initialScrollOffset,
        keepScrollOffset: keepScrollOffset,
        debugLabel: debugLabel,
      );
}

class _TimelinePosition extends ScrollPositionWithSingleContext {
  _TimelinePosition({
    required this.feel,
    required super.physics,
    required super.context,
    super.oldPosition,
    super.initialPixels,
    super.keepScrollOffset,
    super.debugLabel,
  });
  final TimelineFeel feel;

  @override
  Future<void> animateTo(double to, {required Duration duration, required Curve curve}) {
    feel.programmatic();
    return super.animateTo(to, duration: duration, curve: curve);
  }

  @override
  void jumpTo(double value) {
    feel.programmatic();
    super.jumpTo(value);
  }
}

// ------------------------------------------------------- centre crossings

/// What reaching the centre line means for the haptics policy.
enum RowFeel {
  /// a workout row (past / future): a TICK when it reaches the centre
  workout,

  /// one of today's rows: a MEDIUM snap when the wheel lands on it
  today,

  /// rest days, untracked days, empty days, marks: silent
  quiet,
}

/// Tracks the row on the centre line while the FINGER drives the wheel
/// (drag or its landing; programmatic jumps are silent): a workout row
/// reaching the centre ticks once; landing on one of today's rows from
/// elsewhere gives the medium focus snap.
class CentreTracker {
  Object? _row;
  Object? _rest;

  Object? get row => _row;

  /// The wheel came to rest on [key] (no feedback; e.g. after a jump).
  void settle(Object? key) {
    _row = key;
    _rest = key;
  }

  /// The row on the centre line changed during user motion: true = tick.
  bool cross(Object key, RowFeel feel) {
    if (key == _row) return false;
    _row = key;
    return feel == RowFeel.workout;
  }

  /// User motion ended on [key]: true = the medium focus snap.
  bool land(Object key, RowFeel feel) {
    final moved = key != _rest;
    _row = key;
    _rest = key;
    return moved && feel == RowFeel.today;
  }
}
