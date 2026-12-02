import 'dart:async';

import 'package:flutter/material.dart';

import 'checkin_card.dart';
import 'description_widgets.dart';
import 'drag_delete.dart';
import 'exercise_run.dart';
import 'game/game_engine.dart' show recordsAgainst;
import 'game/game_widgets.dart' show showRecordToast;
import 'gems/gem_reward.dart';
import 'gems/gem_store.dart';
import 'gems/gem_widgets.dart' show showGemPop;
import 'haptics.dart';
import 'nfc_store.dart' show applyNfcAtGym;
import 'nfc_ui.dart';
import 'previous_data.dart';
import 'session_details_sheet.dart';
import 'slide_control.dart';
import 'step_timing.dart';
import 'theme.dart';
import 'variant_ui.dart';
import 'workout_db.dart';
import 'workout_gps.dart';
import 'workout_history.dart';
import 'workout_model.dart';
import 'workout_widgets.dart';
import 'yoga_editor.dart';
import 'yoga_run_screen.dart';
import 'yoga_terms.dart';
import 'yoga_ui.dart';

/// Start/end time bar (replaces the ticking timer). Left label = start,
/// right = end ("--:--" until known). While running it fills smoothly,
/// re-evaluated every ~15 s; when done it is full with the total centred.
class TimeBar extends StatefulWidget {
  const TimeBar({super.key, required this.workout, this.average = Duration.zero});
  final Workout workout;
  final Duration average;

  @override
  State<TimeBar> createState() => _TimeBarState();
}

class _TimeBarState extends State<TimeBar> {
  Timer? _tick;

  @override
  void initState() {
    super.initState();
    _tick = Timer.periodic(const Duration(seconds: 15), (_) {
      if (widget.workout.isRunning) setState(() {});
    });
  }

  @override
  void dispose() {
    _tick?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final s = timeBarState(widget.workout, average: widget.average);
    final scheme = Theme.of(context).colorScheme;
    final t = Theme.of(context).textTheme;
    final running = widget.workout.isRunning;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ClipRRect(
          borderRadius: BorderRadius.circular(8),
          child: SizedBox(
            height: 16,
            child: Stack(
              fit: StackFit.expand,
              children: [
                ColoredBox(color: scheme.surfaceContainerHighest),
                TweenAnimationBuilder<double>(
                  tween: Tween(end: s.fill),
                  duration: const Duration(milliseconds: 900),
                  curve: Curves.easeOut,
                  builder: (context, v, _) => FractionallySizedBox(
                    key: const ValueKey('time-bar-fill'),
                    alignment: Alignment.centerLeft,
                    widthFactor: v,
                    child: running
                        ? ColoredBox(color: Colors.green.shade600)
                        : const DecoratedBox(decoration: BoxDecoration(gradient: brandGradient)),
                  ),
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 4),
        Row(
          children: [
            Text(s.left, style: t.titleMedium),
            Expanded(
              child: Text(
                s.center ?? '',
                textAlign: TextAlign.center,
                style: t.titleLarge?.copyWith(fontWeight: FontWeight.bold),
              ),
            ),
            Text(s.right, style: t.titleMedium),
          ],
        ),
      ],
    );
  }
}

/// One session: name, time bar, exercises (inline "+ Add exercise" as the
/// last row). Bottom bar: planned = a 'Start workout' button above the slide
/// to start; running = slide to stop; done = the summary. Exercises stay
/// editable in every state. The header card drags to the dustbin.
///
/// ADDENDUM W: no exercise ticks. A tap opens an exercise in place with its
/// sets; while running the current set has a big 'Done set' (timestamps
/// give every step's time) and an elapsed clock runs under the header. A
/// planned workout of a session with variants shows the variant chips above
/// the exercises; every exercise shows the previous result of THAT variant
/// as its target.
class SessionScreen extends StatefulWidget {
  const SessionScreen({
    super.key,
    required this.workout,
    this.clock,
    this.history,
    this.routineLoader,
    this.saveRoutine,
  });
  final Workout workout;

  /// Test hook: stores the session after "Save as new normal" (default: the DB).
  final Future<void> Function(Routine r)? saveRoutine;

  /// Test hooks: the clock (elapsed time, set timestamps), the finished
  /// workouts (records, targets; default the local DB) and the session the
  /// workout came from (variants; default the local DB).
  final DateTime Function()? clock;
  final Future<List<Workout>> Function()? history;
  final Future<Routine?> Function()? routineLoader;

  @override
  State<SessionScreen> createState() => _SessionScreenState();
}

class _SessionScreenState extends State<SessionScreen> {
  Workout get w => widget.workout;
  DateTime _now() => (widget.clock ?? DateTime.now)();
  Duration _avg = Duration.zero;
  bool _busy = false;

  /// Other sessions (for live "New record" callouts) and the records
  /// already known for this one (so each is announced once).
  List<Workout>? _others;
  final _knownRecords = <String>{};

  /// The session this workout came from (its variants) and the previous
  /// result of the same variant (targets).
  Routine? _routine;
  PreviousResult? _previous;

  void _pickPrevious() {
    final rid = w.routineId, others = _others;
    _previous = rid == null || others == null
        ? null
        : PreviousData.pick(others, rid, w.variantId, excludeWorkoutId: w.id);
  }

  Future<void> _loadRoutine() async {
    final rid = w.routineId;
    if (rid == null) return;
    Routine? r;
    try {
      r =
          await (widget.routineLoader ??
              () async => (await RoutineDb.instance.all()).where((x) => x.id == rid).firstOrNull)();
    } catch (_) {} // no DB (tests)
    if (mounted && r != null) setState(() => _routine = r);
  }

  /// Planned only: switch to variant [id] (its sets) and its targets.
  Future<void> _useVariant(String? id) async {
    final r = _routine;
    if (r == null || !w.isPlanned || r.variantById(id)?.id == w.variantId) return;
    setState(() {
      applyVariant(w, r, id);
      _pickPrevious();
    });
    try {
      await WorkoutDb.instance.save(w);
    } catch (_) {}
  }

  Future<void> _newVariant() async {
    final r = _routine;
    if (r == null) return;
    final n = await showNewVariantSheet(context, r, from: w.variantId);
    if (n == null || !mounted) return;
    final v = r.addVariant(n.name, n.from);
    if (v == null) return;
    try {
      await RoutineDb.instance.save(r);
    } catch (_) {}
    if (!mounted) return;
    await _useVariant(v.id);
    if (mounted) snack(context, 'Variant "${v.name}" added to ${r.name.isEmpty ? 'the session' : r.name}');
  }

  Future<void> _variantMenu(RoutineVariant v) async {
    final r = _routine;
    if (r == null) return;
    final res = await editVariant(context, r, v);
    if (res == null || !mounted) return;
    try {
      await RoutineDb.instance.save(r);
    } catch (_) {}
    if (!mounted) return;
    if (res == VariantEdit.deleted && w.variantId == v.id) {
      await _useVariant(null);
    } else if (res == VariantEdit.renamed && w.variantId == v.id) {
      w.variantName = r.variantById(v.id)?.name;
      try {
        await WorkoutDb.instance.save(w);
      } catch (_) {}
    }
    if (mounted) setState(() {});
  }

  /// A machine sticker tapped while this page is open adds to THIS object.
  late final OpenSessionEntry _open = (workout: w, add: _nfcAdd, remove: _nfcRemove);

  Future<void> _nfcAdd(Exercise e) async {
    if (!mounted) return;
    setState(() => w.exercises.add(e));
    await _save();
  }

  Future<void> _nfcRemove(String id) async {
    if (!mounted) return;
    setState(() => w.exercises.removeWhere((x) => x.id == id));
    await _save();
  }

  @override
  void dispose() {
    OpenSession.closed(_open);
    super.dispose();
  }

  @override
  void initState() {
    super.initState();
    OpenSession.opened(_open);
    (widget.history ?? WorkoutDb.instance.logged)().then((l) {
      _others = [
        for (final o in l)
          if (o.id != w.id) o,
      ];
      _knownRecords.addAll(_records());
      if (mounted) {
        setState(() {
          _avg = averageSessionLength(l);
          _pickPrevious();
        });
      }
    }, onError: (_) {}); // no DB (tests): 60 min scale
    _loadRoutine();
    // A yoga session that was just started (slide to start on the Timeline,
    // Start now) goes straight into its run.
    if (_yogaReady && w.isRunning && w.yoga!.results == null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _runYoga();
      });
    }
  }

  bool get _yogaReady => w.isYogaSession && w.yoga != null && w.yoga!.poses.isNotEmpty;

  /// The run screen for the yoga session; Finish ends the workout and goes
  /// to the check-in.
  Future<void> _runYoga() async {
    final y = w.yoga;
    if (y == null || y.poses.isEmpty) return;
    final exit = await showYogaRun(context, block: y, title: w.title, color: w.color, onSave: _save);
    if (!mounted) return;
    if (exit == YogaRunExit.finish && w.isRunning) {
      await _stop(); // saves, then the check-in
      return;
    }
    setState(() {});
    try {
      await _save();
    } catch (_) {}
  }

  List<String> _records() {
    final others = _others;
    if (others == null || w.isPlanned) return const [];
    try {
      return recordsAgainst(w.exercises, others, before: DateTime.tryParse(w.startAt ?? ''), excludeId: w.id);
    } catch (_) {
      return const [];
    }
  }

  /// Saves, then shows a toast for each record this session newly beats.
  Future<void> _save() async {
    await WorkoutDb.instance.save(w);
    if (!mounted) return;
    final fresh = [
      for (final r in _records())
        if (_knownRecords.add(r)) r,
    ];
    if (fresh.isNotEmpty) showRecordToast(context, fresh);
  }

  Future<void> _start() async {
    if (_busy || !w.isPlanned) return;
    setState(() => _busy = true);
    try {
      final other = await WorkoutDb.instance.begin(w);
      if (!mounted) return;
      if (other != null) {
        snack(context, '"${other.title}" is still running - stop it first');
      } else {
        _locate(start: true); // background; never blocks the session
        if (_yogaReady) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted) _runYoga();
          });
        }
      }
    } catch (e) {
      if (mounted) snack(context, 'Could not start: $e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// Pays the gems of the finished session, vibrates (the ONE place the
  /// reward haptic is used) and shows the reward animation when something
  /// was earned. Never throws.
  Future<void> _reward() async {
    try {
      final gems = await Gems.instance.finish(w);
      if (!mounted) return;
      Haptics.play(HapticEvent.reward);
      await showGemReward(context, gems);
    } catch (e) {
      debugPrint('gem reward: ${e.runtimeType}');
    }
  }

  Future<void> _stop() async {
    if (_busy || !w.isRunning) return;
    setState(() => _busy = true);
    try {
      w.finish();
      await WorkoutDb.instance.save(w);
      _locate(start: false);
      if (mounted) snack(context, '${w.title} saved (${formatSpan(w.elapsed())})');
      // 0.13.2 (ADDENDUM G1): the reward moment. The session is already
      // saved; nothing here may stop the check-in from following.
      if (mounted) await _reward();
      // After STOP straight to the end-of-session check-in (every step optional).
      if (mounted && await editCheckin(context, w, flow: true) && mounted) {
        final photo = await Gems.instance.photo(w); // +5 once, never throws
        if (mounted && photo.earned) showGemPop(context, photo.total);
      }
    } catch (e) {
      if (mounted) snack(context, 'Could not stop: $e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// GPS fix in the background. Written into the on-screen object while it
  /// is open, else into the stored copy, so edits made meanwhile survive.
  Future<void> _locate({required bool start}) async {
    final fix = await currentFix();
    if (fix == null) {
      if (mounted) snack(context, 'No GPS fix - saved without location');
      return;
    }
    final t = mounted ? w : await WorkoutDb.instance.byId(w.id);
    if (t == null || t.deleted) return;
    if (start) {
      var gyms = <Gym>[];
      try {
        gyms = await GymDb.instance.all();
      } catch (_) {}
      t.applyStartFix(fix.lat, fix.lon, gyms);
      await applyNfcAtGym(t); // the GPS rule must not undo a check-in (ADDENDUM T)
    } else {
      t
        ..endLat = fix.lat
        ..endLon = fix.lon;
    }
    await WorkoutDb.instance.save(t);
    if (mounted) setState(() {});
  }

  /// The run screen for a yoga block item (a new go starts from set 1).
  Future<void> _play(Exercise e) async {
    e.done = false;
    final exit = await showYogaRun(
      context,
      block: e.yoga,
      title: e.name,
      color: w.color,
      onSave: () async {
        e.done = e.yoga.allDone;
        await _save();
      },
    );
    if (exit == YogaRunExit.finish && e.yoga.posesDone > 0) e.done = true;
    try {
      await _save();
    } catch (_) {}
    if (mounted) setState(() {});
  }

  /// Yoga session page: the run button (running) or the hint (planned).
  Widget? _yogaRunCard() {
    final y = w.yoga;
    if (y == null || w.isDone) return null;
    final scheme = Theme.of(context).colorScheme;
    if (w.isPlanned) {
      return Padding(
        padding: const EdgeInsets.fromLTRB(24, 0, 24, 8),
        child: Text(
          'Slide to start below - the run begins at once.',
          textAlign: TextAlign.center,
          style: Theme.of(context).textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
        ),
      );
    }
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
      child: FilledButton.icon(
        key: const ValueKey('yoga-run'),
        style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(60)),
        onPressed: y.poses.isEmpty ? null : _runYoga,
        icon: const Icon(Icons.play_arrow_rounded, size: 28),
        label: Text(
          y.results == null ? 'Begin' : 'Run again',
          style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w700),
        ),
      ),
    );
  }

  Future<void> _rename() async {
    final n = await askName(context, 'Workout name', w.title);
    if (n == null || !mounted) return;
    w.name = n;
    await WorkoutDb.instance.save(w);
    if (mounted) setState(() {});
  }

  /// Finished sessions: date, start/end time, estimate, gym (and name).
  Future<void> _editDetails() async {
    if (!w.isDone || _busy) return;
    var gyms = <Gym>[];
    try {
      gyms = await GymDb.instance.all();
    } catch (_) {} // no DB (tests)
    if (!mounted) return;
    if (!await showSessionDetailsSheet(context, w, gyms: gyms) || !mounted) return;
    try {
      await WorkoutDb.instance.save(w); // dirty -> syncs
      if (mounted) snack(context, 'Workout updated');
    } catch (e) {
      if (mounted) snack(context, 'Could not save: $e');
    }
    if (mounted) setState(() {});
  }

  /// Total active time of a finished, tracked workout (null without set times).
  Duration? _active() {
    if (w.manual) return null;
    final s = stepDurations(w);
    return s.isEmpty ? null : totalActive(s);
  }

  /// Above the exercises: the variant chips (planned, the session has a
  /// version to choose) or the variant this workout ran (read-only).
  Widget? _variantRow() {
    final r = _routine;
    final t = Theme.of(context).textTheme;
    final scheme = Theme.of(context).colorScheme;
    if (w.isPlanned && r != null && !w.isYogaSession) {
      return Padding(
        padding: const EdgeInsets.fromLTRB(0, 0, 0, 6),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 2, 20, 4),
              child: Text(
                r.variants.isEmpty ? 'Version' : 'Version - targets are the last result of this version',
                style: t.labelLarge?.copyWith(color: scheme.onSurfaceVariant),
              ),
            ),
            VariantChips(
              routine: r,
              selected: w.variantId,
              onSelected: _useVariant,
              onAdd: _newVariant,
              onLongPress: _variantMenu,
              padding: const EdgeInsets.symmetric(horizontal: 16),
            ),
          ],
        ),
      );
    }
    final name = w.variantName;
    if (name == null) return null;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 6),
      child: Align(
        alignment: Alignment.centerLeft,
        child: Chip(
          key: const ValueKey('variant-ran'),
          avatar: Icon(Icons.tune, size: 18, color: scheme.primary),
          label: Text('Variant: $name'),
          visualDensity: VisualDensity.compact,
        ),
      ),
    );
  }

  String _coord(double? lat, double? lon) =>
      lat == null || lon == null ? 'no GPS' : '${lat.toStringAsFixed(5)}, ${lon.toStringAsFixed(5)}';

  Widget _header() {
    final t = Theme.of(context).textTheme;
    final muted = t.bodySmall?.copyWith(color: Theme.of(context).colorScheme.outline);
    return DeleteDraggable(
      intent: DeleteIntent(w.title, () async {
        if (await deleteSession(context, w) && mounted) Navigator.of(context).pop();
      }),
      isCard: true,
      child: Card(
        margin: const EdgeInsets.fromLTRB(16, 8, 16, 8),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              InkWell(
                onTap: _rename,
                child: Row(
                  children: [
                    // The name takes all the room it needs (the chip stays right).
                    Expanded(
                      child: Row(
                        children: [
                          Flexible(
                            child: Text(w.title, style: t.headlineSmall, overflow: TextOverflow.ellipsis),
                          ),
                          const SizedBox(width: 4),
                          Icon(Icons.edit, size: 16, color: Theme.of(context).colorScheme.outline),
                        ],
                      ),
                    ),
                    const SizedBox(width: 8),
                    StatusChip(w.status),
                  ],
                ),
              ),
              Row(
                children: [
                  Expanded(
                    child: InkWell(
                      key: const ValueKey('session-when'),
                      onTap: w.isDone ? _editDetails : null,
                      child: Text(
                        ['${w.day}, ${w.date}', if (w.gymName != null) '@ ${w.gymName}'].join('  '),
                        style: t.titleSmall,
                      ),
                    ),
                  ),
                  if (w.yoga != null && w.yoga!.totalHeldS > 0)
                    Text(
                      '${YogaTerms.of(YogaPrefs.language.value).time} ${holdLabel(w.yoga!.totalHeldS)}',
                      key: const ValueKey('yoga-held-total'),
                      style: t.titleSmall?.copyWith(fontWeight: FontWeight.bold),
                    ),
                ],
              ),
              if (w.exercises.isNotEmpty)
                Text(
                  '${doneCount(w.exercises).done}/${w.exercises.length} exercises complete',
                  key: const ValueKey('done-count'),
                  style: t.titleSmall?.copyWith(fontWeight: FontWeight.bold),
                ),
              if (w.description.trim().isNotEmpty)
                CollapsibleDescription(w.description, key: const ValueKey('workout-description')),
              if (w.estimate != null && !w.isDone) Text('Estimated ${formatEstimate(w.estimatedMin!)}', style: muted),
              const SizedBox(height: 12),
              TimeBar(workout: w, average: _avg),
              if (w.isRunning)
                Padding(
                  padding: const EdgeInsets.only(top: 4),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.baseline,
                    textBaseline: TextBaseline.alphabetic,
                    children: [
                      Text(
                        'Elapsed',
                        style: t.titleMedium?.copyWith(color: Theme.of(context).colorScheme.onSurfaceVariant),
                      ),
                      const SizedBox(width: 10),
                      Flexible(
                        child: FittedBox(
                          fit: BoxFit.scaleDown,
                          alignment: Alignment.centerLeft,
                          child: ElapsedClock(workout: w, clock: _now),
                        ),
                      ),
                    ],
                  ),
                ),
              if (w.isDone && _active() != null)
                Padding(
                  padding: const EdgeInsets.only(top: 4),
                  child: Text(
                    'Active ${stepText(_active()!)} over ${stepDurations(w).length} sets',
                    key: const ValueKey('active-total'),
                    style: t.titleSmall?.copyWith(fontWeight: FontWeight.w700),
                  ),
                ),
              if (!w.isPlanned)
                Padding(
                  padding: const EdgeInsets.only(top: 6),
                  child: Text(
                    w.manual
                        ? 'Added after the fact${w.atGym ? ' - at the gym' : ''}'
                        : 'Start: ${_coord(w.startLat, w.startLon)}'
                              '${w.isDone ? '   End: ${_coord(w.endLat, w.endLon)}' : ''}'
                              '${w.atGym ? '   At the gym' : ''}',
                    style: muted,
                  ),
                ),
              if (w.isDone)
                Padding(
                  padding: const EdgeInsets.only(top: 4),
                  child: Text('Hold and drag this card up to delete the workout', style: muted),
                ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _bottom() {
    if (w.isDone) {
      final scheme = Theme.of(context).colorScheme;
      return Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
            decoration: BoxDecoration(color: scheme.primaryContainer, borderRadius: BorderRadius.circular(32)),
            child: Text(
              textAlign: TextAlign.center,
              'Done  -  ${localTime(w.startAt)} to ${localTime(w.endAt)}  -  '
              '${formatSpan(w.elapsed())}'
              '${w.estimate == null ? '' : '\nEstimated ${formatEstimate(w.estimatedMin!)} - actual ${formatSpan(w.elapsed())}'}',
              style: TextStyle(fontSize: 18, fontWeight: FontWeight.w600, color: scheme.onPrimaryContainer),
            ),
          ),
          const SizedBox(height: 8),
          FilledButton.tonalIcon(
            key: const ValueKey('edit-details'),
            style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(52)),
            onPressed: _editDetails,
            icon: const Icon(Icons.edit_calendar),
            label: const Text('Edit date, time & gym', style: TextStyle(fontSize: 17)),
          ),
        ],
      );
    }
    final start = w.isPlanned;
    final slide = SlideAction(
      key: ValueKey('slide-${w.status}'),
      label: start ? 'SLIDE TO START' : 'SLIDE TO STOP',
      color: start ? Colors.green.shade600 : Colors.red.shade700,
      icon: start ? Icons.play_arrow : Icons.stop,
      enabled: !_busy,
      onCompleted: start ? _start : _stop,
    );
    if (!start) return slide;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        FilledButton.icon(
          key: const ValueKey('start-workout'),
          style: FilledButton.styleFrom(
            minimumSize: const Size.fromHeight(56),
            backgroundColor: Colors.green.shade600,
            foregroundColor: Colors.white,
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(28)),
          ),
          onPressed: _busy ? null : _start,
          icon: const Icon(Icons.play_arrow_rounded, size: 28),
          label: Text(
            w.variantName == null ? 'Start workout' : 'Start workout - ${w.variantName}',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w800),
          ),
        ),
        const SizedBox(height: 8),
        slide,
      ],
    );
  }

  Widget _body() {
    if (w.yoga != null) {
      return YogaBlockEditor(
        block: w.yoga!,
        onChanged: _save,
        showResults: true,
        header: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _header(),
            if (w.isDone || w.hasCheckin) CheckinCard(workout: w, onChanged: () => setState(() {})),
          ],
        ),
        belowPlan: _yogaRunCard(),
      );
    }
    final variants = _variantRow();
    return ExerciseList(
      items: w.exercises,
      save: _save,
      onChanged: () => setState(() {}),
      header: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _header(),
          if (w.isDone || w.hasCheckin) CheckinCard(workout: w, onChanged: () => setState(() {})),
          ?variants,
        ],
      ),
      run: SessionRun(
        workout: w,
        previous: _previous,
        clock: _now,
        routine: _routine,
        saveRoutine: _routine == null ? null : () => (widget.saveRoutine ?? RoutineDb.instance.save)(_routine!),
      ),
      onPlay: w.isDone ? null : _play,
      locationId: w.gymId,
    );
  }

  @override
  Widget build(BuildContext context) => NfcForeground(
    child: DustbinScope(
      child: Scaffold(
        appBar: AppBar(title: Text(w.isPlanned ? 'Planned workout' : 'Workout')),
        body: _body(),
        bottomNavigationBar: SafeArea(
          // Side margins keep the slide thumb out of the back-gesture zone.
          minimum: const EdgeInsets.fromLTRB(24, 8, 24, 12),
          child: _bottom(),
        ),
      ),
    ),
  );
}
