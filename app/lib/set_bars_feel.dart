/// THE FEEL OF THE SET BARS (ADDENDUM O, UI-B): every tunable number of the
/// vertical set bars in one place, plus the pure helpers the widget uses (no
/// clock, no widgets; unit-tested). Same spirit as lib/today/feel.dart:
/// rigid, snappy, deliberate. Units: logical pixels (dp), px per second.
///
/// Tuning tips (on a real phone):
/// * values change too easily  -> raise [setBarStepPx]
/// * long climbs are tiring     -> lower [setFlingMinVelocity] / [velocityPerExtraStep]
/// * row floats / overshoots    -> raise [barSnapStiffness], lower [maxFlingBars]
library;

import 'dart:math' as math;

import 'package:flutter/widgets.dart';

import 'today/feel.dart' show snapLandDistance, snapMass;

// ------------------------------------------------------------ value swipes

/// Vertical finger travel for ONE value step (one weight step / one rep).
const setBarStepPx = 22.0;

/// A release faster than this (px/s, vertical) is a FLING: the value keeps
/// rolling for [flingExtraSteps] more steps.
const setFlingMinVelocity = 900.0;

/// Every further [velocityPerExtraStep] px/s adds one more rolled step, up to
/// [maxFlingSteps]: flings accelerate gently, one flick never runs away.
const velocityPerExtraStep = 1100.0;
const maxFlingSteps = 6;

/// Time between two rolled fling steps (each one is a step with its haptic).
const flingStepMs = 60;

/// Extra steps a release at [velocity] (px/s, sign ignored) rolls on.
int flingExtraSteps(double velocity) {
  final v = velocity.abs();
  if (!v.isFinite || v < setFlingMinVelocity) return 0;
  return math.min(maxFlingSteps, 1 + ((v - setFlingMinVelocity) / velocityPerExtraStep).floor());
}

// --------------------------------------------------------------- bar look

/// Height of the bar track (the full-scale value), before text scaling.
const barTrackHeight = 184.0;

/// Base bar width and gap (the width grows with the text scale up to
/// [barMaxWidth] so big numbers stay readable).
const barBaseWidth = 64.0;
const barMaxWidth = 108.0;
const barGap = 10.0;

/// A non-zero value never draws thinner than this (px) so it reads as "some".
const barMinFill = 10.0;

/// Selected bar / value changes animate this fast (rigid, not floaty).
const barAnimMs = 110;

/// How full a bar is (0..1): [value] relative to [reference] (the machine
/// max when known, else the largest value in the row). Null / zero / no
/// reference -> 0; values above the reference -> 1.
double barFraction(double? value, double? reference) {
  if (value == null || reference == null || !value.isFinite || !reference.isFinite) return 0;
  if (value <= 0 || reference <= 0) return 0;
  return math.min(1, value / reference);
}

// ----------------------------------------------------- horizontal row snap

/// A slow release lands on the nearest bar; a fling moves at least one bar
/// and one more per [velocityPerExtraBar] above [barFlingVelocity], at most
/// [maxFlingBars].
const barFlingVelocity = 380.0;
const velocityPerExtraBar = 1800.0;
const maxFlingBars = 4;

/// Landing spring (critically damped, no overshoot).
const barSnapStiffness = 900.0;

/// The scroll offset a release at [pixels] with [velocity] lands on: a
/// multiple of [extent] (bar + gap) clamped to [min]..[max] (the true end of
/// the row is always reachable).
double barSnapTarget(double pixels, double velocity, double extent, double min, double max) {
  if (extent <= 0) return pixels.clamp(min, max);
  final page = pixels / extent;
  double target;
  if (velocity.abs() < barFlingVelocity) {
    target = page.roundToDouble() * extent;
    // The true end is a snap point too (the row rarely ends on the grid).
    if ((max - pixels).abs() < (target - pixels).abs()) target = max;
  } else {
    final extra = math.min(maxFlingBars - 1, ((velocity.abs() - barFlingVelocity) / velocityPerExtraBar).floor());
    final k = velocity > 0 ? (page + 1e-3).floor() + 1 + extra : (page - 1e-3).ceil() - 1 - extra;
    target = k * extent;
    // A fling towards the end that lands just short of it goes all the way.
    if (velocity > 0 && max - target < extent / 2) target = max;
  }
  return target.clamp(min, max);
}

/// Rigid, snapping physics of the horizontal bar row: clamped edges (never a
/// bounce), every release lands exactly on a bar edge with a critically
/// damped spring whose start velocity is capped so it can never overshoot.
class SetBarScrollPhysics extends ScrollPhysics {
  const SetBarScrollPhysics({required this.extent, super.parent});

  /// Bar width + gap: the snap grid.
  final double extent;

  @override
  SetBarScrollPhysics applyTo(ScrollPhysics? ancestor) =>
      SetBarScrollPhysics(extent: extent, parent: buildParent(ancestor));

  @override
  SpringDescription get spring =>
      SpringDescription.withDampingRatio(mass: snapMass, stiffness: barSnapStiffness, ratio: 1);

  @override
  Simulation? createBallisticSimulation(ScrollMetrics position, double velocity) {
    if (position.outOfRange) return super.createBallisticSimulation(position, velocity);
    final target = barSnapTarget(
      position.pixels,
      velocity,
      extent,
      position.minScrollExtent,
      position.maxScrollExtent,
    );
    final d = target - position.pixels;
    if (d.abs() < snapLandDistance) return null;
    // Only velocity TOWARDS the target, at most w * distance (no overshoot).
    final w = math.sqrt(barSnapStiffness / snapMass);
    var v = velocity.sign == d.sign ? velocity : 0.0;
    final cap = w * d.abs();
    v = v.clamp(-cap, cap);
    return ScrollSpringSimulation(spring, position.pixels, target, v, tolerance: toleranceFor(position));
  }
}
