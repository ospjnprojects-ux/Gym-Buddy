/// HAPTICS POLICY (ADDENDUM N item 3). This file is the ONLY place in the
/// app that may call HapticFeedback (an audit test enforces it).
///
/// Everything vibrates through a NAMED event; only the events on
/// [Haptics.allowList] produce feedback. Ordinary buttons, chips, toggles,
/// list taps, colour pickers, ticks and countdown cues are silent on purpose.
/// Two switches (Settings): 'Haptics' (master) and 'Timeline haptics' (the
/// wheel's centre tick and today's focus snap). Phones without a vibration
/// motor are a silent no-op (the platform call does nothing; errors are
/// swallowed).
library;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'today/feel.dart';

/// How strong a feedback is.
enum HapticStrength {
  tick,
  light,
  medium,
  heavy,

  /// Two heavy pulses [Haptics.pulseGap] apart (the reward moment only).
  doublePulse,
}

/// Every place in the app that could vibrate, allowed or not.
enum HapticEvent {
  /// Bottom navigation tab changed. LIGHT.
  tab,

  /// Timeline wheel: a row with a workout reached the centre line while the
  /// finger turned the wheel (none for rest / untracked / empty days). TICK.
  timelineBarEnter,

  /// Timeline wheel: landed on one of today's rows (the finger, or the
  /// Today button). MEDIUM. (0.9.0 removed the pager and the exit-focus
  /// gesture with their medium / heavy events.)
  snapFocus,

  /// Slide to start / slide to stop completed. HEAVY.
  slideComplete,

  /// A dragged card is over the bin. LIGHT.
  binHover,

  /// Dropped on the bin. MEDIUM.
  binDrop,

  /// An NFC sticker was read successfully (ADDENDUM T): one tick. MEDIUM.
  nfcRead,

  /// A session was just finished (slide to stop / yoga Finish) and the gem
  /// reward shows (ADDENDUM G1; the user asked for a vibration here).
  /// DOUBLE PULSE. Used ONLY at that moment.
  reward,

  // ---- deliberately SILENT (documented here so the decision is visible)

  /// Ordinary taps: buttons, chips, toggles, list items, pickers.
  tap,

  /// One value step on a set bar (weight or reps). HEAVY, rewarding (0.8.0).
  setStep,

  /// Set bars: the selected bar changed. MEDIUM.
  setMove,

  /// Set bars / exercise sheet: scrolled between sections (row ends, steps).
  /// HEAVY, rewarding.
  sectionChange,

  /// Countdown / yoga cues: sounds only.
  cue,

  /// Game celebrations (engine unwired since 0.7.3).
  celebration,
}

/// Plays a strength on the device (replaced by a recording fake in tests).
typedef HapticDriver = Future<void> Function(HapticStrength s);

Future<void> _platform(HapticStrength s) => switch (s) {
  HapticStrength.tick => HapticFeedback.selectionClick(),
  HapticStrength.light => HapticFeedback.lightImpact(),
  HapticStrength.medium => HapticFeedback.mediumImpact(),
  HapticStrength.heavy => HapticFeedback.heavyImpact(),
  HapticStrength.doublePulse => _doublePulse(),
};

Future<void> _doublePulse() async {
  await HapticFeedback.heavyImpact();
  await Future<void>.delayed(Haptics.pulseGap);
  await HapticFeedback.heavyImpact();
}

class Haptics {
  Haptics({HapticDriver? driver, DateTime Function()? clock})
    : driver = driver ?? _platform,
      clock = clock ?? DateTime.now;

  /// The app-wide instance; tests may swap it ([debugReplace]).
  static Haptics instance = Haptics();

  @visibleForTesting
  static Haptics debugReplace(Haptics h) {
    final old = instance;
    instance = h;
    return old;
  }

  /// Shortcut for `Haptics.instance.fire(e)`.
  static bool play(HapticEvent e) => instance.fire(e);

  /// THE allow-list: event -> strength. Anything missing is silent.
  static const allowList = <HapticEvent, HapticStrength>{
    HapticEvent.tab: HapticStrength.light,
    HapticEvent.timelineBarEnter: HapticStrength.tick,
    HapticEvent.snapFocus: HapticStrength.medium,
    HapticEvent.slideComplete: HapticStrength.heavy,
    HapticEvent.binHover: HapticStrength.light,
    HapticEvent.binDrop: HapticStrength.medium,
    HapticEvent.nfcRead: HapticStrength.medium,
    HapticEvent.reward: HapticStrength.doublePulse,
    HapticEvent.setStep: HapticStrength.heavy,
    HapticEvent.setMove: HapticStrength.medium,
    HapticEvent.sectionChange: HapticStrength.heavy,
  };

  /// Events that the 'Timeline haptics' switch controls.
  static const timelineEvents = {
    HapticEvent.timelineBarEnter,
    HapticEvent.snapFocus,
  };

  static const kEnabled = 'haptics_enabled', kTimeline = 'haptics_timeline';

  /// Gap between the two pulses of [HapticStrength.doublePulse].
  static const pulseGap = Duration(milliseconds: 140);

  final HapticDriver driver;
  final DateTime Function() clock;

  /// Master switch and Timeline switch (both default on).
  final enabled = ValueNotifier<bool>(true);
  final timeline = ValueNotifier<bool>(true);

  final _last = <HapticEvent, DateTime>{};

  /// Plays [e] if allowed; true when it actually vibrated.
  bool fire(HapticEvent e) {
    final s = allowList[e];
    if (s == null || !enabled.value) return false;
    if (timelineEvents.contains(e) && !timeline.value) return false;
    final now = clock();
    final gap = e == HapticEvent.timelineBarEnter ? tickMinGapMs : hapticDebounceMs;
    final last = _last[e];
    if (last != null && now.difference(last).inMilliseconds < gap) return false;
    _last[e] = now;
    try {
      driver(s).catchError((_) {});
    } catch (_) {} // no motor / no platform channel: silent
    return true;
  }

  /// Loads both switches (device-wide preference).
  Future<void> load() async {
    try {
      final p = await SharedPreferences.getInstance();
      enabled.value = p.getBool(kEnabled) ?? true;
      timeline.value = p.getBool(kTimeline) ?? true;
    } catch (_) {}
  }

  Future<void> setEnabled(bool v) async {
    enabled.value = v;
    try {
      await (await SharedPreferences.getInstance()).setBool(kEnabled, v);
    } catch (_) {}
  }

  Future<void> setTimeline(bool v) async {
    timeline.value = v;
    try {
      await (await SharedPreferences.getInstance()).setBool(kTimeline, v);
    } catch (_) {}
  }
}
