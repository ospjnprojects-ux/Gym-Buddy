/// Running a yoga block (ADDENDUM P, 'wait for the timer'): a pure Dart,
/// deterministic, timestamp-based state machine. No timers, no clock of its
/// own: every call gets `now`, so nothing is lost when the app is in the
/// background or the screen locks - [YogaRunner.tick] catches up over every
/// boundary that passed, each phase starting exactly when the previous ended.
///
/// Per set, for each pose: HOLD (hold_s countdown), event [holdEnded] (the
/// soft drum), then TRANSITION (transition_s calm gap; skipped when 0). After
/// the transition of the last pose the set ends: event [setEnded] (the bell),
/// the next set starts at once. After the last set: event [finished] and the
/// '+' bar may [addSet] (one more round) or the user leaves. The ACTUAL
/// seconds held are recorded into `block.results[set][pose]`; stopping early
/// records what was held in the current pose.
library;

import 'yoga_block.dart';

enum YogaPhase { hold, transition, finished, stopped }

enum YogaEventType { holdEnded, setEnded, finished }

/// Something that happened at [at] (the exact boundary time, which can be
/// long before the `now` of the tick that reported it).
class YogaEvent {
  const YogaEvent(this.type, this.set, this.pose, this.at);
  final YogaEventType type;

  /// Set / pose indexes (0-based) the event belongs to.
  final int set, pose;
  final DateTime at;

  /// How long ago it happened (play sounds only for recent events).
  Duration age(DateTime now) => now.difference(at);

  @override
  String toString() => 'YogaEvent($type, set $set, pose $pose, $at)';
}

class YogaRunner {
  /// Starts running [block] at [startAt]. [resetResults] (default) clears
  /// earlier recorded times first; the block is changed in place.
  YogaRunner(this.block, {required DateTime startAt, bool resetResults = true})
    : _phaseStart = startAt {
    if (resetResults) block.resetResults();
    if (block.poses.isEmpty) {
      _phase = YogaPhase.finished;
      _pending.add(YogaEvent(YogaEventType.finished, 0, 0, startAt));
    }
  }

  /// Called after every recorded time (save the item there).
  void Function()? onRecord;

  final YogaBlock block;
  YogaPhase _phase = YogaPhase.hold;
  int _set = 0, _pose = 0;
  DateTime _phaseStart;
  DateTime? _pausedAt;
  final List<YogaEvent> _pending = [];

  // -- state ----------------------------------------------------------------

  YogaPhase get phase => _phase;
  bool get paused => _pausedAt != null;
  bool get isFinished => _phase == YogaPhase.finished;
  bool get isStopped => _phase == YogaPhase.stopped;

  /// Finished or stopped: nothing runs any more (except [addSet] after a
  /// finish).
  bool get isDone => isFinished || isStopped;
  bool get isRunning => !isDone && !paused;

  /// 0-based index of the current set / pose. After the end they stay on the
  /// last set and pose (or the new set after [addSet]).
  int get setIndex => _set;
  int get poseIndex => _pose;
  int get setCount => block.sets;

  YogaPose? get currentPose =>
      _pose >= 0 && _pose < block.poses.length ? block.poses[_pose] : null;

  Duration get _phaseLength => switch (_phase) {
    YogaPhase.hold => Duration(seconds: currentPose?.holdS ?? 0),
    YogaPhase.transition => Duration(seconds: block.transitionS),
    _ => Duration.zero,
  };

  /// Time spent in the current phase (paused time excluded), clamped to the
  /// phase length; a clock that went backwards counts as zero.
  Duration elapsed(DateTime now) {
    if (isDone) return Duration.zero;
    final at = _pausedAt ?? now;
    final e = at.difference(_phaseStart);
    final cap = _phaseLength;
    return e.isNegative ? Duration.zero : (e > cap ? cap : e);
  }

  /// Whole seconds left in the current phase, rounded up (so 00:01 shows
  /// until it is really over); 0 when done.
  int remainingS(DateTime now) {
    if (isDone) return 0;
    final ms = _phaseLength.inMilliseconds - elapsed(now).inMilliseconds;
    return ms <= 0 ? 0 : (ms + 999) ~/ 1000;
  }

  /// 0..1 of the current phase.
  double phaseFraction(DateTime now) {
    final len = _phaseLength.inMilliseconds;
    if (isDone || len <= 0) return isDone ? 1.0 : 0.0;
    return elapsed(now).inMilliseconds / len;
  }

  /// Bar fill (0..1) of pose [i] in the CURRENT set: done poses stay filled,
  /// the current hold fills bottom-up, a transition keeps its bar full,
  /// poses to come are empty. After a stop: what was recorded / hold_s.
  double barFill(int i, DateTime now) {
    if (i < 0 || i >= block.poses.length) return 0;
    switch (_phase) {
      case YogaPhase.finished:
        return 1;
      case YogaPhase.stopped:
        final v = block.results == null ? null : block.results![_set][i];
        return v == null ? 0 : (v / block.poses[i].holdS).clamp(0.0, 1.0);
      case YogaPhase.transition:
        return i <= _pose ? 1 : 0;
      case YogaPhase.hold:
        if (i < _pose) return 1;
        if (i > _pose) return 0;
        return phaseFraction(now);
    }
  }

  /// [barFill] of every pose of the current set.
  List<double> barFills(DateTime now) => [
    for (var i = 0; i < block.poses.length; i++) barFill(i, now),
  ];

  /// Seconds recorded so far for (set, pose), null when not done.
  int? recorded(int set, int pose) {
    final r = block.results;
    if (r == null || set < 0 || set >= r.length || pose < 0 || pose >= r[set].length) return null;
    return r[set][pose];
  }

  // -- driving ----------------------------------------------------------------

  /// Advances over every boundary that passed by [now] and returns the
  /// events in order (also events left from the constructor). Call it from
  /// the UI ticker and when the app returns to the foreground.
  List<YogaEvent> tick(DateTime now) {
    final out = <YogaEvent>[..._pending];
    _pending.clear();
    while (isRunning) {
      final end = _phaseStart.add(_phaseLength);
      if (now.isBefore(end)) break;
      _boundary(end, out);
    }
    return out;
  }

  void _boundary(DateTime end, List<YogaEvent> out) {
    if (_phase == YogaPhase.hold) {
      block.recordHold(_set, _pose, currentPose!.holdS);
      onRecord?.call();
      out.add(YogaEvent(YogaEventType.holdEnded, _set, _pose, end));
      if (block.transitionS > 0) {
        _phase = YogaPhase.transition;
        _phaseStart = end;
        return;
      }
    }
    // The transition after pose _pose is over (or there is none).
    if (_pose < block.poses.length - 1) {
      _pose++;
      _phase = YogaPhase.hold;
      _phaseStart = end;
      return;
    }
    out.add(YogaEvent(YogaEventType.setEnded, _set, _pose, end));
    if (_set < block.sets - 1) {
      _set++;
      _pose = 0;
      _phase = YogaPhase.hold;
      _phaseStart = end;
    } else {
      _phase = YogaPhase.finished;
      _phaseStart = end;
      out.add(YogaEvent(YogaEventType.finished, _set, _pose, end));
    }
  }

  /// Pauses (after catching up to [now]). Returns the events that caught up.
  List<YogaEvent> pause(DateTime now) {
    final ev = tick(now);
    if (isRunning) _pausedAt = now;
    return ev;
  }

  /// Resumes: the paused time does not count. Returns the events (none).
  List<YogaEvent> resume(DateTime now) {
    final at = _pausedAt;
    if (at == null) return const [];
    final gap = now.difference(at);
    if (!gap.isNegative) _phaseStart = _phaseStart.add(gap);
    _pausedAt = null;
    return const [];
  }

  /// Stops early (after catching up to [now]): the current hold keeps the
  /// whole seconds held so far (when at least one); the run is over.
  List<YogaEvent> stop(DateTime now) {
    final ev = tick(now);
    if (isDone) return ev;
    if (_phase == YogaPhase.hold) {
      final held = elapsed(now).inSeconds;
      if (held > 0) {
        block.recordHold(_set, _pose, held.clamp(1, currentPose!.holdS));
        onRecord?.call();
      }
    }
    _pausedAt = null;
    _phase = YogaPhase.stopped;
    return ev;
  }

  /// The '+' bar: one more set. While running it extends the run; after a
  /// finish it starts the new set at [now]. Not possible after a stop (or at
  /// the maximum number of sets). Returns whether a set was added.
  bool addSet(DateTime now) {
    if (isStopped || block.poses.isEmpty || !block.addSet()) return false;
    if (isFinished) {
      _set = block.sets - 1;
      _pose = 0;
      _phase = YogaPhase.hold;
      _phaseStart = now;
      _pausedAt = null;
    }
    return true;
  }

  /// Total seconds held so far in this run.
  int get totalHeldS => block.totalHeldS;
}
