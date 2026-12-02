/// THE FEEL OF THE TIMELINE (ADDENDUM N, reworked for the 0.9.0 WHEEL of
/// ADDENDUM Q): every tunable number in one place.
///
/// The goal is RIGID, SNAPPY and DELIBERATE: the wheel moves less than a
/// normal list, only travels when the finger clearly asks for it, and always
/// lands with one row exactly on the centre line. Everything is up / down:
/// there is no horizontal pager and no "exit focus" gesture any more (0.9.0);
/// you simply keep scrolling. Units: logical pixels (dp), seconds, pixels per
/// second, radians.
///
/// Tuning tips (on a real phone):
/// * floaty / travels too far   -> raise [snapStiffness], lower [maxFlingRows]
/// * too hard to leave a row    -> lower [leaveDistance] / [flingMinVelocity]
/// * the ends fade too abruptly -> raise [timelineWheel] band
/// * yesterday shows too much   -> raise [timelineWheel] tuck
/// * collapse too sensitive     -> raise [collapseDistance]
library;

import 'package:flutter/animation.dart' show Cubic, Curve;

import '../wheel/wheel_math.dart';

// ------------------------------------------------------------ wheel drag

/// Dead zone: after the finger has paused (or at the very start of a drag)
/// movements smaller than this are eased in instead of scrolling 1:1, so a
/// resting thumb never nudges the wheel. Comes on top of the platform touch
/// slop that a drag needs before it starts at all. 0.9.4: tiny, so the
/// first movement of the finger already moves the wheel (and the card).
const dragDeadZone = 4.0;

/// A release slower than this (px/s) is "no fling": the wheel goes to the
/// nearest row (or back where it started, see [leaveDistance]).
const flingMinVelocity = 350.0;

/// A fling travels ONE row. Every further [velocityPerExtraRow] px/s above
/// [flingMinVelocity] adds one more row, up to [maxFlingRows]: a hard flick
/// spins the wheel a few rows, never a whole month.
const velocityPerExtraRow = 1500.0;
const maxFlingRows = 5;

/// A slow release closer than this to the row the drag started on springs
/// back to it: a velocity/distance threshold before leaving a row.
const leaveDistance = 28.0;

/// Rows taller than the screen have no snap point in their middle: a release
/// further than this fraction of the viewport from any snap point stays
/// where it is (free reading), a fling there moves at most
/// [freeFlingSeconds] x velocity. (0.9.0 cards never exceed the viewport;
/// kept for very large text.)
const freeRestFraction = 0.42;
const freeFlingSeconds = 0.16;

// ------------------------------------------------------------------ springs

/// Every landing is a critically damped spring (no wobble, no overshoot:
/// the release velocity towards the target is capped so it cannot cross).
/// Stiffness 820 with mass 1 settles a 300 px move in about 0.3 s.
const snapStiffness = 820.0;
const snapMass = 1.0;
const snapDampingRatio = 1.0;

/// Velocity away from the target at release is cut to this fraction: a
/// spring back never first drifts further away (rigid, not floaty).
const awayVelocityKeep = 0.0;

/// Below this distance (px) a spring counts as landed and jumps exactly
/// onto its target.
const snapLandDistance = 0.5;

/// "Today" button / back to today.
const jumpToTodayMs = 360;

/// Above this distance the jump first skips ahead (no endless animation).
const jumpSkipDistance = 3000.0;
const jumpSkipTo = 1200.0;

/// The "Today" button shows once the focus is this many rows away from
/// today's rows.
const todayButtonRows = 2;

// -------------------------------------------------------------- the wheel

/// THE TIMELINE BELT (0.9.1, a treadmill; see lib/wheel/wheel_math.dart).
/// The middle 93 % of the Timeline is a perfectly flat, straight list (no
/// tilt, full size, full opacity). Only the end band at the top and at the
/// bottom - 3.5 % of the height, 20..36 dp (0.9.4: thinner, for the taller
/// card) - follows a roller of that radius: rows there NEVER rotate
/// (0.9.3); they go back (uniform scale down to 0.82 at the edge, spacing a
/// little squashed) and fade out quickly, gone at the very edge; coming in
/// they grow forward. Neighbours of a large card slide 4 dp under it at the
/// top / 2 dp at the bottom.
const timelineWheel = WheelStyle(
  band: 0.035,
  minBand: 20,
  maxBand: 36,
  depthScale: 0.18,
  minOpacity: 0,
  fadePower: 0.85,
  cullOpacity: 0.04,
  tuck: 4,
  tuckAfter: 2,
  tuckFrom: 300,
  tuckFull: 420,
  behindDim: 0,
);

/// THE WEEK ROW BELT (Progress, horizontal): the days around today lie flat
/// and straight; only at the far left / right end (13 % of the width,
/// 28..60 dp) do days go back (upright, down to 70 %) and fade out; no tuck.
const weekWheel = WheelStyle(
  band: 0.13,
  minBand: 28,
  maxBand: 60,
  depthScale: 0.3,
  minOpacity: 0,
  fadePower: 1.0,
  cullOpacity: 0.05,
  tuck: 0,
);

/// Large card (today's card and every expanded bar): this fraction of the
/// wheel's height, within [largeCardMin]..[largeCardMax] dp (0.9.4: TALLER,
/// about 84 % of the height on a normal phone, leaving a thin straight
/// sliver of the neighbouring days).
const largeCardFraction = 0.86;
const largeCardMin = 300.0;
const largeCardMax = 760.0;

/// How much of the neighbouring days stays visible (flat) above and below a
/// large card before the end bands take them away.
const neighbourSliver = 16.0;

// ------------------------------------------------- finger-linked collapse

/// Dragging an expanded bar collapses it WITH the finger: progress =
/// (finger travel - [collapseDeadZone]) / [collapseDistance], in both
/// directions (back towards the start re-expands it).
const collapseDistance = 120.0;
const collapseDeadZone = 4.0;

/// On release the collapse completes past this progress (or with a fling
/// faster than [flingMinVelocity]) and reverses below it, on a stiff
/// critically damped spring.
const collapseCommit = 0.35;
const collapseStiffness = 900.0;

// --------------------------------------------------------- expand / tint

/// A card expanding / collapsing (ExpandingSessionCard: the same for
/// today's card and every bar).
const expandMs = 280;

/// Its curve: a firm ease-out (fast start, soft landing, no overshoot).
const Curve expandCurve = Cubic(0.2, 0.0, 0.0, 1.0);

/// Corner radius of a collapsed bar / a large card.
const barRadius = 18.0;
const largeRadius = 28.0;

/// Centred bottom actions (Repeat today, Continue): this fraction of the
/// row, at least [centredActionMin] dp (the old Repeat button was about
/// two thirds of the row; never narrower).
const centredActionFraction = 0.72;
const centredActionMin = 220.0;

/// The details cross-fade (summary <-> exercises).
const heroDetailsMs = 180;

/// Background easing to the session colour (ADDENDUM N item 4).
const tintMs = 280;

/// Strength of the (darkened) session colour mixed into the surface.
/// Lowered automatically if text contrast would drop under 4.5:1.
const tintStrengthLight = 0.10;
const tintStrengthDark = 0.16;

/// How much the session colour is darkened (OKLab lightness factor) before
/// it is mixed in: "a darker shade of that session's colour".
const tintDarken = 0.62;

// ----------------------------------------------------------------- haptics

/// Minimum time between two Timeline scroll ticks (a fast fling never buzzes).
const tickMinGapMs = 40;

/// Minimum time between two identical non-tick haptic events (debounce).
const hapticDebounceMs = 30;
