/// SCAN HANDLING (ADDENDUM T, UI item 4): what happens when a paired or new
/// sticker is tapped anywhere in the app (or launched the app):
///   location -> check in, sheet 'Checked in at (gym)' (start / continue);
///   machine  -> with a running workout: that machine's exercises, one tap
///               to add (a single one is added at once, with Undo); without
///               one: 'Start a workout with (machine)' / 'Just look';
///   unknown  -> 'New tag': pair to a machine / a location, or ignore.
/// One result sheet at a time: a newer tap replaces the open one.
library;

import 'dart:async';

import 'package:flutter/material.dart';

import 'exercise_def.dart';
import 'exercise_flow.dart';
import 'exercise_library.dart' show searchMachines;
import 'machine.dart';
import 'machine_ui.dart';
import 'machines_screen.dart' show loadLocations, showMachineEditor;
import 'nfc_router.dart';
import 'nfc_service.dart' show shortUid;
import 'nfc_store.dart';
import 'nfc_ui.dart';
import 'session_screen.dart';
import 'today/day_bars.dart' show dayLabel;
import 'today/session_action_sheet.dart' show SessionOps, locateStart;
import 'units.dart';
import 'workout_db.dart';
import 'workout_model.dart';
import 'workout_widgets.dart' show snack;

// ------------------------------------------------- a machine's exercises

/// One exercise done on (or defined for) a machine.
class MachineExercise {
  const MachineExercise({required this.name, this.last, this.lastDate, this.def});
  final String name;

  /// The latest logged entry (its sets are "the last weights").
  final Exercise? last;

  /// Local date of [last].
  final String? lastDate;
  final ExerciseDef? def;

  /// A fresh workout item: the last sets when known, else the definition.
  Exercise toExercise(Machine m) {
    final l = last;
    final Exercise e;
    if (l != null) {
      e = l.fresh();
    } else if (def != null) {
      e = def!.toExercise(machine: m);
    } else {
      e = buildLibraryExercise(name: name, type: m.kind == MachineKind.cardio ? typeCardio : typeStrength, machine: m);
    }
    return e
      ..machineId = m.id
      ..equipment = m.name;
  }
}

bool _onMachine(Exercise e, Machine m) {
  if (e.isYoga) return false;
  if (e.machineId != null) return e.machineId == m.id;
  return e.equipment.trim().isNotEmpty && nameKey(e.equipment) == nameKey(m.name);
}

/// The exercises of [m], most recently used first (with their last sets),
/// then definitions for it that were never logged. [excludeWorkoutId] = the
/// running workout (its own items are not "last time").
List<MachineExercise> machineExercises(
  Machine m,
  Iterable<Workout> logged,
  Iterable<ExerciseDef> defs, {
  String? excludeWorkoutId,
}) {
  final ws = [
    for (final w in logged)
      if (!w.deleted && !w.isPlanned && w.id != excludeWorkoutId) w,
  ]..sort((a, b) => (b.startAt ?? b.date).compareTo(a.startAt ?? a.date));
  final byKey = {
    for (final d in defs)
      if (!d.deleted && d.machineId == m.id) nameKey(d.name): d,
  };
  final out = <MachineExercise>[];
  final seen = <String>{};
  for (final w in ws) {
    for (final e in w.exercises) {
      if (!_onMachine(e, m)) continue;
      final name = e.name.trim().isEmpty ? e.title : e.name.trim();
      final k = nameKey(name);
      if (k.isEmpty || !seen.add(k)) continue;
      out.add(MachineExercise(name: name, last: e, lastDate: w.date, def: byKey[k]));
    }
  }
  for (final d in byKey.values) {
    if (seen.add(nameKey(d.name))) out.add(MachineExercise(name: d.name.trim(), def: d));
  }
  return out;
}

/// [machineExercises] from the database (empty without one).
Future<List<MachineExercise>> loadMachineExercises(Machine m, {String? excludeWorkoutId}) async {
  var logged = <Workout>[];
  var defs = <ExerciseDef>[];
  try {
    logged = await WorkoutDb.instance.logged();
  } catch (_) {}
  try {
    defs = await ExerciseDefDb.instance.forMachine(m.id);
  } catch (_) {}
  return machineExercises(m, logged, defs, excludeWorkoutId: excludeWorkoutId);
}

// ----------------------------------------------------------- the handler

enum CheckinChoice { start, resume, checkOut }

/// Sheet result of a machine scan with a running workout.
typedef MachinePick = ({MachineExercise? exercise, bool createNew});

enum MachineStartChoice { start, look }

enum NewTagChoice { machine, location, ignore }

/// Turns routed scans into screens. [context] must sit under the app's
/// navigator and stay mounted (the signed-in shell).
class NfcScanHandler {
  NfcScanHandler(this.context, {this.openWorkout, this.fix});
  final BuildContext context;

  /// How a workout page opens (tests); default pushes [SessionScreen].
  final Future<void> Function(BuildContext context, Workout w)? openWorkout;

  /// The start GPS fix (tests pass one that returns null at once).
  final Future<({double lat, double lon})?> Function()? fix;

  Route<Object?>? _sheet;

  Future<void> handle(NfcResult r) async {
    if (!context.mounted) return;
    switch (r) {
      case LocationScanned():
        await _location(r.location);
      case MachineScanned():
        await _machine(r.machine);
      case UnknownTag():
        await _unknown(r);
    }
  }

  // ------------------------------------------------------------ helpers

  void _dismiss() {
    final s = _sheet;
    _sheet = null;
    if (s != null && s.isActive && context.mounted) Navigator.of(context).removeRoute(s);
  }

  /// One result sheet at a time (a newer scan replaces it). The sheet is
  /// NFC-aware itself, so the next sticker can be tapped right away.
  Future<T?> _show<T>(Widget Function(BuildContext ctx) builder) {
    _dismiss();
    return showModalBottomSheet<T>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      useSafeArea: true,
      builder: (ctx) {
        _sheet = ModalRoute.of(ctx);
        return NfcForeground(child: builder(ctx));
      },
    );
  }

  Future<Workout?> _running() async {
    final open = OpenSession.current?.workout;
    if (open != null && open.isRunning && !open.deleted) return open;
    try {
      return await WorkoutDb.instance.running();
    } catch (_) {
      return null;
    }
  }

  Future<void> _open(Workout w) async {
    if (!context.mounted) return;
    final f = openWorkout;
    if (f != null) return f(context, w);
    await Navigator.of(context).push(MaterialPageRoute(builder: (_) => SessionScreen(workout: w)));
  }

  Future<Gym?> _gym(String? id) async {
    if (id == null) return null;
    try {
      return await GymDb.instance.byId(id);
    } catch (_) {
      return null;
    }
  }

  /// Starts a new workout at [gym] (at_gym by the NFC check-in rule in
  /// [WorkoutDb.begin], then the GPS fix in the background), optionally with
  /// an exercise for [machine], and opens it.
  Future<void> _startAt(Gym? gym, {Machine? machine}) async {
    final w = Workout.plan(gym: gym);
    Workout? other;
    try {
      other = await WorkoutDb.instance.begin(w);
    } catch (e) {
      if (context.mounted) snack(context, 'Could not start: $e');
      return;
    }
    if (!context.mounted) return;
    if (other != null) {
      snack(context, '"${other.title}" is still running - finish it first');
      return;
    }
    final ops = SessionOps.local();
    final f = fix;
    unawaited(
      locateStart(
        w,
        f == null
            ? ops
            : SessionOps(
                schedule: ops.schedule,
                begin: ops.begin,
                save: ops.save,
                open: ops.open,
                gyms: ops.gyms,
                fix: f,
                nfcAtGym: ops.nfcAtGym,
              ),
      ),
    );
    if (machine != null) {
      final e = await _chooseFor(machine, w);
      if (e != null) {
        w.exercises.add(e);
        try {
          await WorkoutDb.instance.save(w);
        } catch (_) {}
      }
    }
    await _open(w);
  }

  // ------------------------------------------------------------ location

  Future<void> _location(Gym g) async {
    NfcPlaces.remember(g);
    try {
      await CurrentLocation.checkIn(g.id);
    } catch (_) {}
    if (!context.mounted) return;
    final running = await _running();
    if (!context.mounted) return;
    final c = await _show<CheckinChoice>((_) => CheckedInSheet(gym: g, running: running));
    await _afterCheckin(c, g, running);
  }

  Future<void> _afterCheckin(CheckinChoice? c, Gym? g, Workout? running) async {
    switch (c) {
      case CheckinChoice.start:
        await _startAt(g);
      case CheckinChoice.resume:
        if (running != null) await _open(running);
      case CheckinChoice.checkOut:
        await CurrentLocation.clear();
        if (context.mounted) snack(context, 'Checked out');
      case null:
        break;
    }
  }

  /// The chip on the Timeline: the active check-in with its actions.
  Future<void> showCurrent() async {
    final s = CurrentLocation.active;
    if (s == null) return;
    final g = await _gym(s.locationId);
    final running = await _running();
    if (!context.mounted) return;
    final c = await _show<CheckinChoice>(
      (_) => CheckedInSheet(gym: g, running: running, since: s.since, fallbackName: NfcPlaces.known(s.locationId)),
    );
    await _afterCheckin(c, g, running);
  }

  // ------------------------------------------------------------- machine

  Future<void> _machine(Machine m) async {
    if (!NfcPrefs.openMachine.value) {
      // Quiet: just say which machine it was, with a way in.
      snack(
        context,
        m.title,
        action: SnackBarAction(label: 'OPEN', onPressed: () => unawaited(_machineOpen(m))),
      );
      return;
    }
    await _machineOpen(m);
  }

  Future<void> _machineOpen(Machine m) async {
    final running = await _running();
    if (!context.mounted) return;
    if (running != null) {
      await _addOnMachine(m, running);
      return;
    }
    final c = await _show<MachineStartChoice>((_) => MachineStartSheet(machine: m));
    if (!context.mounted) return;
    switch (c) {
      case MachineStartChoice.start:
        final here = CurrentLocation.locationId;
        await _startAt(await _gym(here ?? m.locationId), machine: m);
      case MachineStartChoice.look:
        await showMachineEditor(context, initial: m);
      case null:
        break;
    }
  }

  /// The exercise for [m] in [w]: one known -> it, none -> the creation flow
  /// on this machine, several -> the pick sheet. Null = nothing chosen.
  Future<Exercise?> _chooseFor(Machine m, Workout w) async {
    final options = await loadMachineExercises(m, excludeWorkoutId: w.id);
    if (!context.mounted) return null;
    if (options.length == 1) return options.single.toExercise(m);
    if (options.isEmpty) return _newOn(m, w);
    final pick = await _show<MachinePick>((_) => MachineScanSheet(machine: m, workout: w, options: options));
    if (pick == null || !context.mounted) return null;
    if (pick.createNew) return _newOn(m, w);
    return pick.exercise?.toExercise(m);
  }

  Future<Exercise?> _newOn(Machine m, Workout w) async {
    var s = Suggestions.empty;
    try {
      s = await WorkoutDb.instance.suggestions();
    } catch (_) {}
    if (!context.mounted) return null;
    _dismiss();
    return showExerciseFlow(context, locationId: w.gymId ?? m.locationId, suggestions: s, machine: m);
  }

  Future<void> _addOnMachine(Machine m, Workout w) async {
    final e = await _chooseFor(m, w);
    if (e == null || !context.mounted) return;
    await _add(w, e);
    if (!context.mounted) return;
    snack(
      context,
      'Added ${e.name.trim().isEmpty ? m.title : e.name} to ${w.title}',
      action: SnackBarAction(label: 'UNDO', onPressed: () => unawaited(_remove(w, e.id))),
    );
  }

  Future<void> _add(Workout w, Exercise e) async {
    final open = OpenSession.current;
    if (open != null && open.workout.id == w.id) return open.add(e);
    w.exercises.add(e);
    try {
      await WorkoutDb.instance.save(w);
    } catch (_) {}
  }

  Future<void> _remove(Workout w, String id) async {
    final open = OpenSession.current;
    if (open != null && open.workout.id == w.id) return open.remove(id);
    w.exercises.removeWhere((x) => x.id == id);
    try {
      await WorkoutDb.instance.save(w);
    } catch (_) {}
  }

  // ------------------------------------------------------------- unknown

  Future<void> _unknown(UnknownTag r) async {
    String? staleName;
    final st = r.stale;
    if (st != null && st.isMachine) {
      try {
        final m = await MachineDb.instance.byId(st.targetId);
        staleName = m?.title;
      } catch (_) {}
    }
    if (!context.mounted) return;
    final c = await _show<NewTagChoice>((_) => NewTagSheet(uid: r.uid, stale: st, staleName: staleName));
    if (!context.mounted) return;
    switch (c) {
      case NewTagChoice.machine:
        final m = await showMachinePickSheet(context);
        if (m == null || !context.mounted) return;
        await _pairNew(r.uid, nfcKindMachine, m.id, m.title);
      case NewTagChoice.location:
        final g = await showLocationPickSheet(context);
        if (g == null || !context.mounted) return;
        await _pairNew(r.uid, nfcKindLocation, g.id, g.title);
      case NewTagChoice.ignore || null:
        break;
    }
  }

  Future<void> _pairNew(String uid, String kind, String targetId, String name) async {
    try {
      final o = await pairScanned(uid, kind: kind, targetId: targetId);
      if (!context.mounted) return;
      if (o.result.status == PairStatus.needsMove) {
        final ok = await showDialog<bool>(
          context: context,
          builder: (ctx) => AlertDialog(
            title: const Text('Move this tag here?'),
            content: Text('It is paired with ${o.ownerName} now. Moving it pairs it with $name instead.'),
            actions: [
              TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Keep it')),
              FilledButton(
                key: const ValueKey('new-tag-move'),
                onPressed: () => Navigator.pop(ctx, true),
                child: const Text('Move tag'),
              ),
            ],
          ),
        );
        if (ok != true) return;
        await NfcTagDb.instance.move(uid, kind: kind, targetId: targetId);
      }
      if (context.mounted) snack(context, 'Tag ${shortUid(uid)} paired with $name');
    } catch (e) {
      if (context.mounted) snack(context, 'Could not pair: $e');
    }
  }
}

// ------------------------------------------------------------- the sheets

/// Shared frame of the scan result sheets: a header and the thumb-zone
/// actions at the bottom.
class _ScanSheet extends StatelessWidget {
  const _ScanSheet({required this.header, required this.actions, this.body, this.sheetKey});
  final Widget header;
  final Widget? body;
  final List<Widget> actions;
  final Key? sheetKey;

  @override
  Widget build(BuildContext context) => SafeArea(
    key: sheetKey,
    top: false,
    minimum: const EdgeInsets.fromLTRB(20, 0, 20, 16),
    child: Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        header,
        if (body != null) Flexible(child: body!),
        const SizedBox(height: 16),
        ...actions,
      ],
    ),
  );
}

Widget _primary(String label, VoidCallback onTap, {Key? key, IconData icon = Icons.play_arrow_rounded}) =>
    FilledButton.icon(
      key: key,
      style: FilledButton.styleFrom(
        minimumSize: const Size.fromHeight(56),
        padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 10),
      ),
      onPressed: onTap,
      icon: Icon(icon),
      label: Text(
        label,
        maxLines: 2,
        textAlign: TextAlign.center,
        overflow: TextOverflow.ellipsis,
        style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w700),
      ),
    );

Widget _quiet(String label, VoidCallback onTap, {Key? key}) => TextButton(
  key: key,
  style: TextButton.styleFrom(minimumSize: const Size.fromHeight(48)),
  onPressed: onTap,
  child: Text(label, style: const TextStyle(fontSize: 16)),
);

/// 'Checked in at (gym)': start a workout here, or continue the running one.
class CheckedInSheet extends StatelessWidget {
  const CheckedInSheet({super.key, required this.gym, this.running, this.since, this.fallbackName});
  final Gym? gym;
  final Workout? running;

  /// Set when the sheet shows an earlier check-in (the Timeline chip).
  final DateTime? since;
  final String? fallbackName;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final scheme = Theme.of(context).colorScheme;
    final name = gym?.title ?? fallbackName ?? 'your gym';
    final home = gym?.isHome ?? false;
    final r = running;
    return _ScanSheet(
      sheetKey: const ValueKey('checkin-sheet'),
      header: Column(
        children: [
          const NfcBadge(icon: Icons.where_to_vote_rounded, size: 84),
          const SizedBox(height: 14),
          Text(
            'Checked in at $name',
            key: const ValueKey('checkin-title'),
            textAlign: TextAlign.center,
            style: t.headlineSmall?.copyWith(fontWeight: FontWeight.w800),
          ),
          const SizedBox(height: 6),
          Text(
            since != null
                ? 'Since ${localTime(since!.toUtc().toIso8601String())}. It ends by itself after 6 hours.'
                : home
                ? 'Workouts you start now are placed at Home.'
                : 'Start a workout within 90 minutes and it counts as a gym visit.',
            textAlign: TextAlign.center,
            style: t.bodyMedium?.copyWith(color: scheme.onSurfaceVariant),
          ),
          if (r != null) ...[const SizedBox(height: 14), _RunningPill(workout: r)],
        ],
      ),
      actions: [
        if (r != null)
          _primary(
            'Continue workout',
            () => Navigator.pop(context, CheckinChoice.resume),
            key: const ValueKey('checkin-continue'),
          )
        else
          _primary(
            home ? 'Start a workout at Home' : 'Start a workout here',
            () => Navigator.pop(context, CheckinChoice.start),
            key: const ValueKey('checkin-start'),
          ),
        const SizedBox(height: 4),
        if (since != null)
          _quiet('Check out', () => Navigator.pop(context, CheckinChoice.checkOut), key: const ValueKey('checkin-out'))
        else
          _quiet('Not now', () => Navigator.pop(context), key: const ValueKey('checkin-dismiss')),
      ],
    );
  }
}

class _RunningPill extends StatelessWidget {
  const _RunningPill({required this.workout});
  final Workout workout;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
      decoration: BoxDecoration(color: scheme.secondaryContainer, borderRadius: BorderRadius.circular(20)),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.play_circle_fill_rounded, size: 18, color: Colors.green.shade600),
          const SizedBox(width: 6),
          Flexible(
            child: Text(
              '${workout.title} - started ${localTime(workout.startAt)}',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontWeight: FontWeight.w600, color: scheme.onSecondaryContainer),
            ),
          ),
        ],
      ),
    );
  }
}

/// The machine at the top of the machine sheets.
class _MachineHeader extends StatelessWidget {
  const _MachineHeader({required this.machine, required this.subtitle});
  final Machine machine;
  final String subtitle;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final scheme = Theme.of(context).colorScheme;
    return Row(
      children: [
        Container(
          width: 56,
          height: 56,
          decoration: BoxDecoration(color: scheme.primaryContainer, borderRadius: BorderRadius.circular(18)),
          child: Icon(machineIcon(machine), size: 30, color: scheme.onPrimaryContainer),
        ),
        const SizedBox(width: 14),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                machine.title,
                key: const ValueKey('machine-sheet-title'),
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: t.headlineSmall?.copyWith(fontWeight: FontWeight.w800, height: 1.15),
              ),
              const SizedBox(height: 2),
              Text(
                subtitle,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: t.bodyMedium?.copyWith(color: scheme.onSurfaceVariant),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

/// A machine was tapped during a workout: its exercises, one tap to add.
class MachineScanSheet extends StatelessWidget {
  const MachineScanSheet({super.key, required this.machine, required this.workout, required this.options});
  final Machine machine;
  final Workout workout;
  final List<MachineExercise> options;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final t = Theme.of(context).textTheme;
    return _ScanSheet(
      sheetKey: const ValueKey('machine-scan-sheet'),
      header: Padding(
        padding: const EdgeInsets.only(bottom: 12),
        child: _MachineHeader(machine: machine, subtitle: 'Add to ${workout.title} - tap one'),
      ),
      body: Card(
        margin: EdgeInsets.zero,
        clipBehavior: Clip.antiAlias,
        child: ListView.separated(
          shrinkWrap: true,
          padding: EdgeInsets.zero,
          itemCount: options.length,
          separatorBuilder: (_, _) => const Divider(height: 1, indent: 16, endIndent: 16),
          itemBuilder: (context, i) {
            final o = options[i];
            final l = o.last;
            return ListTile(
              key: ValueKey('machine-option-$i'),
              minTileHeight: 68,
              contentPadding: const EdgeInsets.fromLTRB(16, 4, 8, 4),
              title: Text(o.name, style: t.titleMedium?.copyWith(fontWeight: FontWeight.w700)),
              subtitle: Text(
                l == null
                    ? 'Not done yet'
                    : 'Last ${l.setsText}${o.lastDate == null ? '' : '  -  ${dayLabel(o.lastDate!)}'}',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: t.bodyMedium?.copyWith(
                  color: l == null ? scheme.onSurfaceVariant : scheme.primary,
                  fontWeight: FontWeight.w600,
                ),
              ),
              trailing: Icon(Icons.add_circle_rounded, size: 32, color: scheme.primary),
              onTap: () => Navigator.pop<MachinePick>(context, (exercise: o, createNew: false)),
            );
          },
        ),
      ),
      actions: [
        FilledButton.tonalIcon(
          key: const ValueKey('machine-new-exercise'),
          style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(56)),
          onPressed: () => Navigator.pop<MachinePick>(context, (exercise: null, createNew: true)),
          icon: const Icon(Icons.add),
          label: const Text('New exercise on this machine', style: TextStyle(fontSize: 17)),
        ),
      ],
    );
  }
}

/// A machine was tapped with no workout running.
class MachineStartSheet extends StatelessWidget {
  const MachineStartSheet({super.key, required this.machine});
  final Machine machine;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final t = Theme.of(context).textTheme;
    final m = machine;
    return _ScanSheet(
      sheetKey: const ValueKey('machine-start-sheet'),
      header: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _MachineHeader(machine: m, subtitle: machineWeightSummary(m, UnitSetting.unit.value)),
          if (m.settingsNote.trim().isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 12),
              child: Container(
                padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
                decoration: BoxDecoration(color: scheme.surfaceContainerHigh, borderRadius: BorderRadius.circular(14)),
                child: Row(
                  children: [
                    Icon(Icons.tune, size: 18, color: scheme.primary),
                    const SizedBox(width: 8),
                    Expanded(child: Text('My settings: ${m.settingsNote.trim()}', style: t.bodyMedium)),
                  ],
                ),
              ),
            ),
          const SizedBox(height: 8),
          Text(
            'No workout is running.',
            textAlign: TextAlign.center,
            style: t.bodyMedium?.copyWith(color: scheme.onSurfaceVariant),
          ),
        ],
      ),
      actions: [
        _primary(
          'Start a workout with ${m.title}',
          () => Navigator.pop(context, MachineStartChoice.start),
          key: const ValueKey('machine-start'),
        ),
        const SizedBox(height: 8),
        OutlinedButton.icon(
          key: const ValueKey('machine-look'),
          style: OutlinedButton.styleFrom(minimumSize: const Size.fromHeight(52)),
          onPressed: () => Navigator.pop(context, MachineStartChoice.look),
          icon: const Icon(Icons.visibility_outlined),
          label: const Text('Just look', style: TextStyle(fontSize: 16)),
        ),
      ],
    );
  }
}

/// A sticker that is not paired (or whose machine / location was deleted).
class NewTagSheet extends StatelessWidget {
  const NewTagSheet({super.key, required this.uid, this.stale, this.staleName});
  final String uid;
  final NfcTag? stale;
  final String? staleName;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final scheme = Theme.of(context).colorScheme;
    final st = stale;
    final what = st == null
        ? null
        : st.isMachine
        ? (staleName == null ? 'a machine that was deleted' : '$staleName, which was deleted')
        : 'a location that was deleted';
    return _ScanSheet(
      sheetKey: const ValueKey('new-tag-sheet'),
      header: Column(
        children: [
          const NfcBadge(icon: Icons.nfc, size: 84),
          const SizedBox(height: 14),
          Text(
            'New tag',
            key: const ValueKey('new-tag-title'),
            style: t.headlineSmall?.copyWith(fontWeight: FontWeight.w800),
          ),
          const SizedBox(height: 8),
          TagIdPill(uid),
          const SizedBox(height: 10),
          Text(
            what == null
                ? 'This sticker is not paired yet. What is it on?'
                : 'It was paired with $what. Pair it again?',
            textAlign: TextAlign.center,
            style: t.bodyMedium?.copyWith(color: scheme.onSurfaceVariant),
          ),
        ],
      ),
      actions: [
        _primary(
          'Pair to a machine',
          () => Navigator.pop(context, NewTagChoice.machine),
          key: const ValueKey('new-tag-machine'),
          icon: Icons.precision_manufacturing_outlined,
        ),
        const SizedBox(height: 8),
        FilledButton.tonalIcon(
          key: const ValueKey('new-tag-location'),
          style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(52)),
          onPressed: () => Navigator.pop(context, NewTagChoice.location),
          icon: const Icon(Icons.where_to_vote_outlined),
          label: const Text('Pair to a location', style: TextStyle(fontSize: 16)),
        ),
        const SizedBox(height: 4),
        _quiet('Ignore', () => Navigator.pop(context, NewTagChoice.ignore), key: const ValueKey('new-tag-ignore')),
      ],
    );
  }
}

// --------------------------------------------------------------- pickers

/// Search the user's machines (the current location's first). [loader]: test hook.
Future<Machine?> showMachinePickSheet(BuildContext context, {Future<List<Machine>> Function()? loader}) =>
    showModalBottomSheet<Machine>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      useSafeArea: true,
      builder: (_) => _MachinePick(loader: loader),
    );

class _MachinePick extends StatefulWidget {
  const _MachinePick({this.loader});
  final Future<List<Machine>> Function()? loader;

  @override
  State<_MachinePick> createState() => _MachinePickState();
}

class _MachinePickState extends State<_MachinePick> {
  final _q = TextEditingController();
  List<Machine>? _all;
  Map<String, String> _places = const {};

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    var ms = <Machine>[];
    try {
      ms = await (widget.loader ?? MachineDb.instance.all)();
    } catch (_) {}
    final locs = await loadLocations();
    final here = CurrentLocation.locationId;
    ms.sort((a, b) {
      final ah = a.locationId == here, bh = b.locationId == here;
      if (ah != bh) return ah ? -1 : 1;
      return a.title.toLowerCase().compareTo(b.title.toLowerCase());
    });
    if (!mounted) return;
    setState(() {
      _all = ms;
      _places = {for (final g in locs) g.id: g.title};
    });
  }

  @override
  void dispose() {
    _q.dispose();
    super.dispose();
  }

  Future<void> _new() async {
    final m = await showMachineEditor(context, locationId: CurrentLocation.locationId, title: 'New equipment');
    if (m != null && mounted) Navigator.pop(context, m);
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final scheme = Theme.of(context).colorScheme;
    final all = _all;
    final shown = all == null
        ? const <Machine>[]
        : _q.text.trim().isEmpty
        ? all
        : [for (final h in searchMachines(_q.text, machines: all, includePresets: false, limit: 0)) h.machine!];
    return SizedBox(
      height: MediaQuery.sizeOf(context).height * 0.85,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text('Which machine is it on?', style: t.titleLarge),
                const SizedBox(height: 12),
                TextField(
                  key: const ValueKey('machine-pick-search'),
                  controller: _q,
                  decoration: InputDecoration(
                    hintText: 'Search machines',
                    prefixIcon: const Icon(Icons.search),
                    filled: true,
                    border: OutlineInputBorder(borderRadius: BorderRadius.circular(28), borderSide: BorderSide.none),
                  ),
                  onChanged: (_) => setState(() {}),
                ),
              ],
            ),
          ),
          Expanded(
            child: all == null
                ? const Center(child: CircularProgressIndicator())
                : shown.isEmpty
                ? Center(
                    child: Text(
                      all.isEmpty ? 'No machines saved yet' : 'Nothing matches',
                      style: t.bodyMedium?.copyWith(color: scheme.onSurfaceVariant),
                    ),
                  )
                : ListView.builder(
                    itemCount: shown.length,
                    itemBuilder: (_, i) {
                      final m = shown[i];
                      return ListTile(
                        key: ValueKey('machine-pick-${m.id}'),
                        minTileHeight: 60,
                        leading: CircleAvatar(
                          backgroundColor: scheme.primaryContainer,
                          child: Icon(machineIcon(m), color: scheme.onPrimaryContainer),
                        ),
                        title: Text(m.title),
                        subtitle: Text(_places[m.locationId] ?? 'Not placed'),
                        onTap: () => Navigator.pop(context, m),
                      );
                    },
                  ),
          ),
          SafeArea(
            top: false,
            minimum: const EdgeInsets.fromLTRB(16, 8, 16, 12),
            child: FilledButton.tonalIcon(
              key: const ValueKey('machine-pick-new'),
              style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(52)),
              onPressed: _new,
              icon: const Icon(Icons.add),
              label: const Text('New equipment', style: TextStyle(fontSize: 16)),
            ),
          ),
        ],
      ),
    );
  }
}

/// Pick one of the saved locations. [loader]: test hook.
Future<Gym?> showLocationPickSheet(BuildContext context, {Future<List<Gym>> Function()? loader}) {
  final places = (loader ?? loadLocations)(); // once, not on every rebuild
  return showModalBottomSheet<Gym>(
    context: context,
    showDragHandle: true,
    useSafeArea: true,
    builder: (ctx) => FutureBuilder<List<Gym>>(
      future: places,
      builder: (ctx, snap) {
        final l = snap.data;
        final t = Theme.of(ctx).textTheme;
        return SafeArea(
          minimum: const EdgeInsets.only(bottom: 12),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                child: Text('Which place is it at?', style: t.titleLarge),
              ),
              if (l == null)
                const Padding(
                  padding: EdgeInsets.all(24),
                  child: Center(child: CircularProgressIndicator()),
                )
              else if (l.isEmpty)
                const Padding(
                  padding: EdgeInsets.all(24),
                  child: Text('No locations saved yet.', textAlign: TextAlign.center),
                )
              else
                for (final g in l)
                  ListTile(
                    key: ValueKey('location-pick-${g.id}'),
                    minTileHeight: 56,
                    leading: Icon(locationIcon(g)),
                    title: Text(g.title),
                    subtitle: Text(locationKindLabel(g.kind)),
                    onTap: () => Navigator.pop(ctx, g),
                  ),
            ],
          ),
        );
      },
    ),
  );
}
