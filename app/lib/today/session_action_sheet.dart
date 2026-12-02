/// What to do with a session that was just chosen (v0.7.2): START NOW (today),
/// START LATER (plan it on the day) or ALREADY DONE - LOG IT (a compact quick
/// log: start / end time and gym, then a done manual workout with every item
/// ticked). Shared by the Today "+" menu, the Today hero and the library.
///
/// Availability by day: today = all three; a future day = Start later only;
/// a past day = only the quick log (no choice screen).
library;

import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../db.dart' show Scope;
import '../gym.dart';
import '../h_chips.dart';
import '../machine_ui.dart' show locationIcon;
import '../nfc_store.dart' show applyNfcAtGym;
import '../session_screen.dart';
import '../session_style.dart';
import '../timeline/timeline_repository.dart';
import '../workout_db.dart';
import '../workout_gps.dart';
import '../workout_model.dart';
import '../workout_widgets.dart';
import '../variant_ui.dart' show VariantChips;
import 'day_bars.dart' show dateOf, dayLabel;

enum SessionAction { startNow, startLater, logDone }

enum DayKind { past, today, future }

DayKind dayKindOf(String date, String today) {
  final c = date.compareTo(today);
  return c < 0 ? DayKind.past : (c == 0 ? DayKind.today : DayKind.future);
}

/// The choices offered for a day of kind [k].
List<SessionAction> actionsFor(DayKind k) => switch (k) {
  DayKind.past => const [SessionAction.logDone],
  DayKind.today => const [SessionAction.startNow, SessionAction.startLater, SessionAction.logDone],
  DayKind.future => const [SessionAction.startLater],
};

typedef LatLonFix = ({double lat, double lon});

/// Everything the actions touch, so the Today screen (its data source) and
/// the library (the local database) share one implementation.
class SessionOps {
  const SessionOps({
    required this.schedule,
    required this.begin,
    required this.save,
    required this.open,
    required this.gyms,
    required this.fix,
    this.clock = DateTime.now,
    this.nfcAtGym,
  });

  /// The real app: the local database.
  factory SessionOps.local({DateTime Function() clock = DateTime.now}) => SessionOps(
    schedule: TimelineRepository.instance.scheduleSession,
    begin: WorkoutDb.instance.begin,
    save: WorkoutDb.instance.save,
    open: (c, w) => Navigator.of(c).push(MaterialPageRoute(builder: (_) => SessionScreen(workout: w))),
    gyms: GymDb.instance.all,
    fix: currentFix,
    clock: clock,
    nfcAtGym: applyNfcAtGym,
  );

  /// ADDENDUM T: verifies at_gym by an NFC check-in before the start (the
  /// local database; null = no check-ins to look at).
  final Future<bool> Function(Workout w)? nfcAtGym;

  /// A planned copy of a session on a day; [variantId] = the version (null = main).
  final Future<Workout?> Function(String sessionId, String date, {String? variantId}) schedule;

  /// Starts a planned workout; returns another running one when it blocks.
  final Future<Workout?> Function(Workout w) begin;
  final Future<void> Function(Workout w) save;
  final Future<void> Function(BuildContext context, Workout w) open;
  final Future<List<Gym>> Function() gyms;
  final Future<LatLonFix?> Function() fix;
  final DateTime Function() clock;
}

// ----------------------------------------------------------- pure logic

/// Ticks [e] as completed: strength sets as planned, cardio as planned,
/// yoga blocks: every pose held for its planned time in every set.
Exercise markExerciseDone(Exercise e) {
  final c = e.copy();
  if (c.isYoga) markYogaBlockDone(c.yoga);
  c.done = true;
  return c;
}

/// Records every pose of every set of [b] as held for its planned time.
void markYogaBlockDone(YogaBlock b) {
  for (var s = 0; s < b.sets; s++) {
    for (var i = 0; i < b.poses.length; i++) {
      b.recordHold(s, i, b.poses[i].holdS);
    }
  }
}

/// Default start / end (minutes since midnight) of the quick log. End = now
/// rounded down to 5 min (today) or 19:00 (another day); start = end minus
/// the session's estimate (60 min when none), never before midnight.
({int start, int end}) quickLogDefaults({
  required String date,
  required String today,
  required DateTime now,
  int? estimatedMin,
}) {
  final dur = (estimatedMin ?? 60).clamp(5, 600);
  var end = date == today ? now.hour * 60 + now.minute - now.minute % 5 : 19 * 60;
  final start = math.max(0, end - dur);
  if (end <= start) end = start + 5;
  return (start: start, end: end);
}

/// The DONE manual workout of the quick log: [session]'s id / name / colour /
/// icon / description, every item copied and ticked, [startMinute] to
/// [endMinute] on [date] (an end at or before the start = the next day).
/// at_gym follows the manual rule (a saved gym chosen); a [fix] (current
/// location) is stored as the start position and checked against [gyms].
Workout quickLogWorkout({
  required Routine session,
  required String date,
  required int startMinute,
  required int endMinute,
  Gym? gym,
  LatLonFix? fix,
  Iterable<Gym> gyms = const [],
  String? variantId,
}) {
  final v = session.variantById(variantId);
  final w = pastSession(
    name: session.name,
    date: dateOf(date),
    startMinute: startMinute,
    endMinute: endMinute,
    estimatedMin: session.estimatedMin,
    gym: gym,
    exercises: [for (final e in session.exercisesFor(v?.id)) markExerciseDone(e)],
    session: session,
  )
    ..variantId = v?.id
    ..variantName = v?.name;
  if (w.yoga != null) markYogaBlockDone(w.yoga!);
  if (fix != null) w.applyStartFix(fix.lat, fix.lon, gyms);
  return w;
}

/// The last gym used in a quick log, remembered per user.
class LastGym {
  static String get _key => 'quicklog_last_gym_${Scope.uid}';

  static Future<String?> load() async {
    try {
      return (await SharedPreferences.getInstance()).getString(_key);
    } catch (_) {
      return null;
    }
  }

  static Future<void> save(String gymId) async {
    try {
      await (await SharedPreferences.getInstance()).setString(_key, gymId);
    } catch (_) {}
  }
}

// ------------------------------------------------------------ the sheet

/// A chosen action, the day it applies to and the session version (null =
/// main).
typedef SessionChoice = ({SessionAction action, String date, String? variantId});

/// Shows the choice sheet for [session] on [date]. A past day skips it (only
/// the log applies). With [allowDayChange] (the library, which has no day
/// yet) the sheet offers "Another day".
Future<SessionChoice?> showSessionActionSheet(
  BuildContext context, {
  required Routine session,
  required String date,
  required String today,
  bool allowDayChange = false,
}) {
  if (!allowDayChange && dayKindOf(date, today) == DayKind.past) {
    if (session.variants.isEmpty) return Future.value((action: SessionAction.logDone, date: date, variantId: null));
  }
  return showModalBottomSheet<SessionChoice>(
    context: context,
    showDragHandle: true,
    isScrollControlled: true,
    useSafeArea: true,
    builder: (_) => SessionActionSheet(session: session, date: date, today: today, allowDayChange: allowDayChange),
  );
}

class SessionActionSheet extends StatefulWidget {
  const SessionActionSheet({
    super.key,
    required this.session,
    required this.date,
    required this.today,
    this.allowDayChange = false,
  });
  final Routine session;
  final String date, today;
  final bool allowDayChange;

  @override
  State<SessionActionSheet> createState() => _SessionActionSheetState();
}

class _SessionActionSheetState extends State<SessionActionSheet> {
  late String _date = widget.date;
  String? _variant;

  Future<void> _otherDay() async {
    final today = dateOf(widget.today);
    final d = await showDatePicker(
      context: context,
      initialDate: dateOf(_date),
      firstDate: DateTime(today.year - 1, today.month, today.day),
      lastDate: today.add(const Duration(days: 365)),
      helpText: 'Which day?',
    );
    if (d != null && mounted) setState(() => _date = localDate(d));
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final t = Theme.of(context).textTheme;
    final kind = dayKindOf(_date, widget.today);
    final actions = actionsFor(kind);
    final s = widget.session;
    void pick(SessionAction a) => Navigator.pop<SessionChoice>(context, (action: a, date: _date, variantId: _variant));
    Widget button(SessionAction a, IconData icon, String label, String sub, {bool primary = false}) {
      final style = ButtonStyle(
        minimumSize: const WidgetStatePropertyAll(Size.fromHeight(68)),
        shape: WidgetStatePropertyAll(RoundedRectangleBorder(borderRadius: BorderRadius.circular(20))),
      );
      final child = Row(
        children: [
          Icon(icon, size: 28),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(label, style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w800)),
                Text(sub, style: const TextStyle(fontSize: 13)),
              ],
            ),
          ),
        ],
      );
      final key = ValueKey('action-${a.name}');
      return Padding(
        padding: const EdgeInsets.only(bottom: 10),
        child: primary
            ? FilledButton(key: key, style: style, onPressed: () => pick(a), child: child)
            : a == SessionAction.logDone
            ? OutlinedButton(key: key, style: style, onPressed: () => pick(a), child: child)
            : FilledButton.tonal(key: key, style: style, onPressed: () => pick(a), child: child),
      );
    }

    final dayText = kind == DayKind.today ? 'today' : dayLabel(_date);
    return SingleChildScrollView(
      padding: EdgeInsets.fromLTRB(20, 0, 20, 16 + MediaQuery.viewInsetsOf(context).bottom),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              SessionIconBadge(color: s.color, icon: s.icon, size: 48),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      s.name.isEmpty ? '(unnamed)' : s.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: t.titleLarge?.copyWith(fontWeight: FontWeight.w800),
                    ),
                    Text(
                      'For $dayText',
                      key: const ValueKey('action-day'),
                      style: t.bodyMedium?.copyWith(color: scheme.onSurfaceVariant),
                    ),
                  ],
                ),
              ),
              if (widget.allowDayChange)
                TextButton(
                  key: const ValueKey('action-other-day'),
                  onPressed: _otherDay,
                  child: const Text('Another day'),
                ),
            ],
          ),
          const SizedBox(height: 16),
          if (s.variants.isNotEmpty) ...[
            Text('Version', style: t.titleSmall),
            const SizedBox(height: 6),
            VariantChips(routine: s, selected: _variant, onSelected: (id) => setState(() => _variant = id)),
            const SizedBox(height: 14),
          ],
          if (actions.contains(SessionAction.startNow))
            button(SessionAction.startNow, Icons.play_arrow_rounded, 'Start now', 'Begin it right away', primary: true),
          if (actions.contains(SessionAction.startLater))
            button(
              SessionAction.startLater,
              Icons.event_available,
              'Start later',
              kind == DayKind.today ? 'Plan it for today' : 'Plan it for ${dayLabel(_date)}',
              primary: kind == DayKind.future,
            ),
          if (actions.contains(SessionAction.logDone))
            button(
              SessionAction.logDone,
              Icons.task_alt,
              'Already done - log it',
              'Just the time and the place',
              primary: kind == DayKind.past,
            ),
          if (kind == DayKind.future)
            Padding(
              key: const ValueKey('action-future-note'),
              padding: const EdgeInsets.only(top: 2),
              child: Text(
                'This day has not happened yet - you can only plan it. Start it on the day.',
                textAlign: TextAlign.center,
                style: t.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
              ),
            ),
        ],
      ),
    );
  }
}

// ----------------------------------------------------------- quick log

/// Opens the quick log of [session] for [date]; returns the saved workout
/// (null when dismissed). [start] / [end] (minutes) override the defaults.
Future<Workout?> showQuickLogSheet(
  BuildContext context, {
  required Routine session,
  required String date,
  required SessionOps ops,
  int? start,
  int? end,
  String? variantId,
}) => showModalBottomSheet<Workout>(
  context: context,
  showDragHandle: true,
  isScrollControlled: true,
  useSafeArea: true,
  builder: (_) => QuickLogSheet(session: session, date: date, ops: ops, start: start, end: end, variantId: variantId),
);

String _hm(int minutes) {
  final m = minutes % (24 * 60);
  return '${(m ~/ 60).toString().padLeft(2, '0')}:${(m % 60).toString().padLeft(2, '0')}';
}

class QuickLogSheet extends StatefulWidget {
  const QuickLogSheet({
    super.key,
    required this.session,
    required this.date,
    required this.ops,
    this.start,
    this.end,
    this.variantId,
  });
  final Routine session;
  final String date;
  final SessionOps ops;

  /// The session version logged (null = main).
  final String? variantId;

  /// Test / preset overrides of the default times (minutes since midnight).
  final int? start, end;

  @override
  State<QuickLogSheet> createState() => _QuickLogSheetState();
}

class _QuickLogSheetState extends State<QuickLogSheet> {
  late int _start, _end;
  List<Gym> _gyms = const [];
  Gym? _gym;
  LatLonFix? _fix;
  bool _saving = false, _locating = false;

  @override
  void initState() {
    super.initState();
    final now = widget.ops.clock();
    final d = quickLogDefaults(
      date: widget.date,
      today: localDate(now),
      now: now,
      estimatedMin: widget.session.estimatedMin,
    );
    _start = widget.start ?? d.start;
    _end = widget.end ?? d.end;
    _loadGyms();
  }

  Future<void> _loadGyms() async {
    var g = <Gym>[];
    try {
      g = await widget.ops.gyms();
    } catch (_) {}
    final last = await LastGym.load();
    if (!mounted) return;
    setState(() {
      _gyms = g;
      if (_gym == null && _fix == null) _gym = g.where((x) => x.id == last).firstOrNull;
    });
  }

  Future<void> _pickTime(bool start) async {
    final v = start ? _start : _end;
    final t = await showTimePicker(
      context: context,
      initialTime: TimeOfDay(hour: v ~/ 60, minute: v % 60),
    );
    if (t == null || !mounted) return;
    setState(() => start ? _start = t.hour * 60 + t.minute : _end = t.hour * 60 + t.minute);
  }

  /// "Use my current location": the nearest saved gym within its radius, else
  /// the coordinates are kept with the workout.
  Future<void> _locate() async {
    setState(() => _locating = true);
    LatLonFix? f;
    try {
      f = await widget.ops.fix();
    } catch (_) {}
    if (!mounted) return;
    setState(() => _locating = false);
    if (f == null) {
      snack(context, 'No GPS fix - pick a gym instead');
      return;
    }
    final near = gymAt(_gyms, f.lat, f.lon);
    setState(() {
      _fix = f;
      _gym = near;
    });
    snack(context, near == null ? 'Location saved with the workout' : 'You are at ${near.title}');
  }

  Future<void> _save() async {
    setState(() => _saving = true);
    final w = quickLogWorkout(
      session: widget.session,
      date: widget.date,
      startMinute: _start,
      endMinute: _end,
      gym: _gym,
      fix: _fix,
      gyms: _gyms,
      variantId: widget.variantId,
    );
    // Logged right after the session: an NFC check-in before its start
    // verifies "at the gym" too (ADDENDUM T; never throws).
    await widget.ops.nfcAtGym?.call(w);
    try {
      await widget.ops.save(w);
      final g = _gym;
      if (g != null) await LastGym.save(g.id);
      if (mounted) Navigator.pop(context, w);
    } catch (e) {
      if (mounted) {
        setState(() => _saving = false);
        snack(context, 'Could not save: $e');
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final t = Theme.of(context).textTheme;
    final s = widget.session;
    final nextDay = _end <= _start;
    final span = Duration(minutes: _end - _start + (nextDay ? 24 * 60 : 0));
    final today = localDate(widget.ops.clock());
    Widget timeButton(String label, int v, bool start) => Expanded(
      child: OutlinedButton(
        key: ValueKey(start ? 'quick-start' : 'quick-end'),
        style: OutlinedButton.styleFrom(
          minimumSize: const Size.fromHeight(60),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        ),
        onPressed: () => _pickTime(start),
        child: Text('$label  ${_hm(v)}', style: const TextStyle(fontSize: 19, fontWeight: FontWeight.w700)),
      ),
    );
    Widget gymChip(String label, bool selected, VoidCallback onTap, {Key? key, IconData? icon}) => ChoiceChip(
      key: key,
      avatar: icon == null ? null : Icon(icon, size: 18),
      label: Text(label),
      selected: selected,
      visualDensity: const VisualDensity(vertical: 1),
      onSelected: (_) => onTap(),
    );
    return SingleChildScrollView(
      padding: EdgeInsets.fromLTRB(20, 0, 20, 16 + MediaQuery.viewInsetsOf(context).bottom),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              SessionIconBadge(color: s.color, icon: s.icon, size: 44),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Log ${s.name.isEmpty ? 'session' : s.name}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: t.titleLarge?.copyWith(fontWeight: FontWeight.w800),
                    ),
                    Text(
                      widget.date == today ? 'Today' : dayLabel(widget.date),
                      style: t.bodyMedium?.copyWith(color: scheme.onSurfaceVariant),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 16),
          Row(children: [timeButton('Start', _start, true), const SizedBox(width: 10), timeButton('End', _end, false)]),
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Text(
              '${formatSpan(span)}${nextDay ? '  (ends the next day)' : ''}',
              key: const ValueKey('quick-span'),
              textAlign: TextAlign.center,
              style: t.titleSmall,
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(0, 14, 0, 6),
            child: Text('Location', style: t.titleSmall),
          ),
          HChips(
            key: const ValueKey('quick-locations'),
            children: [
              gymChip(
                'No location',
                _gym == null,
                () => setState(() {
                  _gym = null;
                  _fix = null;
                }),
                key: const ValueKey('quick-gym-none'),
              ),
              for (final g in _gyms)
                gymChip(
                  g.title,
                  _gym?.id == g.id,
                  () => setState(() {
                    _gym = g;
                    _fix = null;
                  }),
                  key: ValueKey('quick-gym-${g.id}'),
                  icon: locationIcon(g),
                ),
            ],
          ),
          const SizedBox(height: 6),
          OutlinedButton.icon(
            key: const ValueKey('quick-locate'),
            style: OutlinedButton.styleFrom(minimumSize: const Size.fromHeight(52)),
            onPressed: _locating ? null : _locate,
            icon: _locating
                ? const SizedBox.square(dimension: 18, child: CircularProgressIndicator(strokeWidth: 2))
                : const Icon(Icons.my_location),
            label: Text(
              _fix != null && _gym == null
                  ? 'Location saved (${formatLatLon(_fix!.lat, _fix!.lon)})'
                  : 'Use my current location',
            ),
          ),
          const SizedBox(height: 16),
          FilledButton.icon(
            key: const ValueKey('quick-save'),
            style: FilledButton.styleFrom(
              minimumSize: const Size.fromHeight(60),
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
            ),
            onPressed: _saving ? null : _save,
            icon: const Icon(Icons.check),
            label: const Text('Save', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800)),
          ),
        ],
      ),
    );
  }
}

// ------------------------------------------------------- orchestration

/// Background start fix (never blocks, never throws): at_gym by the usual rule.
Future<void> locateStart(Workout w, SessionOps ops) async {
  try {
    final fix = await ops.fix();
    if (fix == null) return;
    var gyms = <Gym>[];
    try {
      gyms = await ops.gyms();
    } catch (_) {}
    w.applyStartFix(fix.lat, fix.lon, gyms);
    await ops.nfcAtGym?.call(w); // the GPS rule must not undo an NFC check-in
    await ops.save(w);
  } catch (_) {}
}

/// The whole flow after a session was chosen for [date]: the choice sheet,
/// then start now / plan / quick log. Returns the workout that was created
/// (null when cancelled or nothing was created).
Future<Workout?> sessionPicked(
  BuildContext context,
  Routine r, {
  required String date,
  required SessionOps ops,
  bool allowDayChange = false,
}) async {
  final today = localDate(ops.clock());
  final choice = await showSessionActionSheet(
    context,
    session: r,
    date: date,
    today: today,
    allowDayChange: allowDayChange,
  );
  if (choice == null || !context.mounted) return null;
  final day = choice.date;
  try {
    switch (choice.action) {
      case SessionAction.startNow:
        final w = await ops.schedule(r.id, today, variantId: choice.variantId);
        if (w == null) {
          if (context.mounted) snack(context, 'Save the session first');
          return null;
        }
        final other = await ops.begin(w);
        if (!context.mounted) return w;
        if (other != null) {
          snack(context, '"${other.title}" is still running - "${w.title}" is planned for today');
          return w;
        }
        unawaited(locateStart(w, ops));
        await ops.open(context, w);
        return w;
      case SessionAction.startLater:
        final w = await ops.schedule(r.id, day, variantId: choice.variantId);
        if (context.mounted) {
          snack(
            context,
            w == null ? 'Save the session first' : '${r.name} planned for ${day == today ? 'today' : dayLabel(day)}',
          );
        }
        return w;
      case SessionAction.logDone:
        final w = await showQuickLogSheet(context, session: r, date: day, ops: ops, variantId: choice.variantId);
        if (w != null && context.mounted) snack(context, '${r.name} logged');
        return w;
    }
  } catch (e) {
    if (context.mounted) snack(context, 'Could not complete: $e');
    return null;
  }
}
