/// SET-BY-SET RUN (ADDENDUM W, UI): what an exercise shows when it is open
/// on a session page: its set rows (values, the previous result of the same
/// session variant as targets, step times, a quiet better / same / worse
/// mark) and, while the workout runs, the big 'Done set' button for the
/// current set. Tapping a done set clears it again (undo). Silent: no
/// haptics (allow-list).
library;

import 'dart:async';

import 'package:flutter/material.dart';

import 'previous_data.dart';
import 'step_timing.dart';
import 'variant_ui.dart' show templateExercise;
import 'workout_model.dart';

/// What a session page hands its exercise list.
class SessionRun {
  const SessionRun({required this.workout, this.previous, this.clock = DateTime.now, this.routine, this.saveRoutine});
  final Workout workout;

  /// The previous result of this session variant (null = none: no targets).
  final PreviousResult? previous;
  final DateTime Function() clock;

  /// The session the workout came from ("Save as new normal" writes to it;
  /// null = no session: the option is hidden) and how it is stored.
  final Routine? routine;
  final Future<void> Function()? saveRoutine;

  bool get running => workout.isRunning;

  bool get canSaveNormal => routine != null && saveRoutine != null;

  /// The session's version of [e] for this workout's variant (null = none).
  Exercise? templateFor(Exercise e) =>
      routine == null ? null : templateExercise(routine!, workout.variantId, e, workout.exercises);

  ExerciseTarget? targetFor(Exercise e) => previous?.targetFor(e);

  /// How long each finished set took, by "exerciseId/setIndex". Workouts
  /// entered after the fact have no real set times (none shown).
  Map<String, Duration> steps() =>
      workout.manual ? const {} : {for (final s in stepDurations(workout)) '${s.exerciseId}/${s.setIndex}': s.duration};
}

String _two(int n) => n.toString().padLeft(2, '0');

/// The running clock: "05:07", "1:05:07".
String clockText(Duration d) {
  final h = d.inHours, m = d.inMinutes % 60, s = d.inSeconds % 60;
  return h > 0 ? '$h:${_two(m)}:${_two(s)}' : '${_two(m)}:${_two(s)}';
}

/// A step time: "0:42", "1:42", "1:02:03".
String stepText(Duration d) {
  final h = d.inHours, m = d.inMinutes % 60, s = d.inSeconds % 60;
  return h > 0 ? '$h:${_two(m)}:${_two(s)}' : '$m:${_two(s)}';
}

/// "40 kg × 10", "10 reps" (no weight).
String setValueText(SetEntry s) =>
    s.weightKg == null ? '${s.reps} reps' : '${unitNumber(s.weightKg)} $unitSuffix × ${s.reps}';

/// "last 40 × 10", "last 10 reps".
String targetSetText(TargetSet t) =>
    t.weightKg == null ? 'last ${t.reps} reps' : 'last ${unitNumber(t.weightKg)} × ${t.reps}';

/// "x/y sets" progress of a strength exercise ("" when nothing is done).
String setProgress(Exercise e) {
  if (!e.isStrength) return '';
  final d = e.setList.where((s) => s.isDone).length;
  return d == 0 ? '' : '$d/${e.setList.length} sets';
}

/// The elapsed time of a running workout, updated every second (text only).
class ElapsedClock extends StatefulWidget {
  const ElapsedClock({super.key, required this.workout, this.clock = DateTime.now, this.style});
  final Workout workout;
  final DateTime Function() clock;
  final TextStyle? style;

  @override
  State<ElapsedClock> createState() => _ElapsedClockState();
}

class _ElapsedClockState extends State<ElapsedClock> {
  Timer? _t;

  @override
  void initState() {
    super.initState();
    _t = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted && widget.workout.isRunning) setState(() {});
    });
  }

  @override
  void dispose() {
    _t?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final d = elapsedSince(widget.workout.startAt, widget.clock());
    final text = clockText(d);
    return Semantics(
      label: 'Elapsed time',
      value: text,
      liveRegion: false,
      child: ExcludeSemantics(
        child: Text(
          text,
          key: const ValueKey('elapsed-clock'),
          style: (widget.style ?? Theme.of(context).textTheme.headlineMedium)?.copyWith(
            fontWeight: FontWeight.w800,
            fontFeatures: const [FontFeature.tabularFigures()],
          ),
        ),
      ),
    );
  }
}

/// The open strength exercise: target line, one row per set and (running)
/// the 'Done set' button. [onMark] toggles set i (done now / clear).
class ExerciseSetRows extends StatelessWidget {
  const ExerciseSetRows({
    super.key,
    required this.exercise,
    required this.run,
    required this.onMark,
    this.showRows = true,
    this.showTarget = true,
  });
  final Exercise exercise;
  final SessionRun run;
  final ValueChanged<int> onMark;

  /// False: only the target line (a planned workout: the bars show the sets).
  final bool showRows;
  final bool showTarget;

  @override
  Widget build(BuildContext context) {
    final e = exercise;
    final scheme = Theme.of(context).colorScheme;
    final t = Theme.of(context).textTheme;
    final target = run.targetFor(e);
    final steps = run.steps();
    final next = run.workout.nextSetIndex(e);
    final running = run.running;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (target != null && showTarget)
          Padding(
            padding: const EdgeInsets.only(bottom: 6),
            child: Row(
              children: [
                Icon(Icons.history, size: 16, color: scheme.onSurfaceVariant),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    'Last time: ${target.summary}',
                    key: ValueKey('target-${e.id}'),
                    style: t.bodyMedium?.copyWith(color: scheme.onSurfaceVariant),
                  ),
                ),
              ],
            ),
          ),
        for (var i = 0; showRows && i < e.setList.length; i++)
          _SetRow(
            key: ValueKey('set-row-${e.id}-$i'),
            exercise: e,
            index: i,
            current: running && i == next,
            target: target != null && i < target.sets.length ? target.sets[i] : null,
            step: steps['${e.id}/$i'],
            onTap: running && e.setList[i].isDone ? () => onMark(i) : null,
          ),
        if (running && next != null)
          Padding(
            padding: const EdgeInsets.only(top: 10),
            child: FilledButton.icon(
              key: ValueKey('done-set-${e.id}'),
              style: FilledButton.styleFrom(
                minimumSize: const Size.fromHeight(60),
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
              ),
              onPressed: () => onMark(next),
              icon: const Icon(Icons.check_rounded, size: 28),
              label: Text('Done set ${next + 1}', style: const TextStyle(fontSize: 19, fontWeight: FontWeight.w800)),
            ),
          ),
      ],
    );
  }
}

class _SetRow extends StatelessWidget {
  const _SetRow({
    super.key,
    required this.exercise,
    required this.index,
    required this.current,
    this.target,
    this.step,
    this.onTap,
  });
  final Exercise exercise;
  final int index;
  final bool current;
  final TargetSet? target;
  final Duration? step;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final s = exercise.setList[index];
    final done = s.isDone;
    final cmp = done && target != null ? PreviousData.compareSet(s, target!.entry) : null;
    final (IconData? cmpIcon, Color cmpColor, String cmpText) = switch (cmp) {
      SetCompare.better => (Icons.arrow_upward_rounded, scheme.primary, 'better than last time'),
      SetCompare.same => (Icons.drag_handle_rounded, scheme.onSurfaceVariant, 'same as last time'),
      SetCompare.worse => (Icons.arrow_downward_rounded, scheme.outline, 'below last time'),
      null => (null, scheme.outline, ''),
    };
    final fg = current ? scheme.onPrimaryContainer : scheme.onSurface;
    final muted = current ? scheme.onPrimaryContainer.withValues(alpha: 0.75) : scheme.onSurfaceVariant;
    final badge = Container(
      width: 30,
      height: 30,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        color: done ? scheme.primary : (current ? scheme.primary : Colors.transparent),
        border: done || current ? null : Border.all(color: scheme.outlineVariant, width: 1.5),
      ),
      child: done
          ? Icon(Icons.check_rounded, size: 18, color: scheme.onPrimary)
          : Text(
              '${index + 1}',
              style: TextStyle(
                fontWeight: FontWeight.w800,
                fontSize: 14,
                color: current ? scheme.onPrimary : scheme.onSurfaceVariant,
              ),
            ),
    );
    final row = Padding(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 9),
      child: Row(
        children: [
          badge,
          const SizedBox(width: 12),
          Text(
            setValueText(s),
            style: TextStyle(
              fontSize: 17,
              fontWeight: FontWeight.w700,
              color: fg,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              target == null ? '' : targetSetText(target!),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 13, color: muted),
            ),
          ),
          if (done && step != null)
            Text(
              stepText(step!),
              key: ValueKey('step-${exercise.id}-$index'),
              style: TextStyle(
                fontSize: 15,
                fontWeight: FontWeight.w600,
                color: muted,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
          if (cmpIcon != null)
            Padding(
              padding: const EdgeInsets.only(left: 6),
              child: Icon(cmpIcon, key: ValueKey('cmp-${exercise.id}-$index-${cmp!.name}'), size: 18, color: cmpColor),
            ),
        ],
      ),
    );
    final label = [
      'Set ${index + 1}',
      setValueText(s),
      if (target != null) targetSetText(target!),
      if (done) 'done${step == null ? '' : ' in ${stepText(step!)}'}',
      if (cmpText.isNotEmpty) cmpText,
      if (current) 'current set',
    ].join(', ');
    return Semantics(
      container: true,
      button: onTap != null,
      label: label,
      hint: onTap == null ? null : 'Tap to mark it not done',
      child: ExcludeSemantics(
        child: Padding(
          padding: const EdgeInsets.only(bottom: 4),
          child: Material(
            color: current
                ? scheme.primaryContainer
                : (done ? scheme.surfaceContainerHighest.withValues(alpha: 0.6) : Colors.transparent),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(14),
              side: current ? BorderSide(color: scheme.primary, width: 2) : BorderSide.none,
            ),
            clipBehavior: Clip.antiAlias,
            child: InkWell(onTap: onTap, child: row),
          ),
        ),
      ),
    );
  }
}
