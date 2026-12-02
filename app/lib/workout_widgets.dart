import 'dart:async';

import 'package:flutter/material.dart';

import 'description_widgets.dart';
import 'drag_delete.dart';
import 'edge_swipe.dart';
import 'exercise_flow.dart' show loadFlowData;
import 'exercise_run.dart';
import 'machine.dart' show Machine, MachineDb;
import 'machine_ui.dart' show ExerciseTags;
import 'set_bars.dart' show SetBarsEditor, WeightRules;
import 'units.dart' show UnitSetting;
import 'variant_ui.dart' show restoreRoutine, routineSnapshot, setsDifferFrom, writeAsNewNormal;
import 'workout_db.dart';
import 'workout_model.dart';
import 'workout_sheet.dart';
import 'yoga_editor.dart';
import 'yoga_terms.dart';
import 'yoga_ui.dart';

export 'exercise_run.dart' show SessionRun;

/// Snackbars (incl. Undo ones) always auto-dismiss: ~5s with an action.
void snack(BuildContext context, String msg, {SnackBarAction? action}) {
  ScaffoldMessenger.of(context)
    ..hideCurrentSnackBar()
    ..showSnackBar(
      SnackBar(
        content: Text(msg),
        action: action,
        persist: false,
        duration: Duration(seconds: action == null ? 4 : 5),
      ),
    );
}

/// Yes/no dialog for destructive actions.
Future<bool> confirm(BuildContext context, String title, {String ok = 'Delete'}) async =>
    await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text(title),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(c, true), child: Text(ok)),
        ],
      ),
    ) ==
    true;

/// Asks for a workout / session name; null if cancelled.
Future<String?> askName(BuildContext context, String title, String current) async {
  final r = await showDialog<String>(
    context: context,
    builder: (_) => _NameDialog(title: title, current: current),
  );
  return r == null || r.trim().isEmpty ? null : r.trim();
}

/// Owns its controller, so it lives until the dialog's exit animation ends.
class _NameDialog extends StatefulWidget {
  const _NameDialog({required this.title, required this.current});
  final String title, current;

  @override
  State<_NameDialog> createState() => _NameDialogState();
}

class _NameDialogState extends State<_NameDialog> {
  late final _c = TextEditingController(text: widget.current);

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(widget.title),
    content: TextField(
      controller: _c,
      autofocus: true,
      textCapitalization: TextCapitalization.sentences,
      onSubmitted: (v) => Navigator.pop(context, v),
    ),
    actions: [
      TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
      FilledButton(onPressed: () => Navigator.pop(context, _c.text), child: const Text('OK')),
    ],
  );
}

/// Reorderable item cards for [items] (a workout's or a session's),
/// persisted via [save] on every change. The last row is always the inline
/// "Add exercise" / "Add yoga" pair. Swipe LEFT = edit; swipe RIGHT = duplicate;
/// left handle = reorder; long-press + drag to the dustbin (inside a
/// DustbinScope) = delete with Undo - the only way to delete (ADDENDUM F).
/// Swipes starting at the screen edge are ignored (back gesture).
///
/// Plain lists (session editor, log a workout): a tap edits.
/// With [run] (a workout's page, ADDENDUM W + W-2) there are no ticks: a tap
/// EXPANDS the exercise in place (one open at a time, a tap on it or another
/// one folds it) to show its sets, targets and - while the workout runs -
/// the 'Done set' button; the PEN at the top right of the open card edits.
/// An exercise is complete when all its sets are done; a complete one offers
/// "Repeat" (a fresh copy right below).
class ExerciseList extends StatefulWidget {
  const ExerciseList({
    super.key,
    required this.items,
    required this.save,
    this.header,
    this.onChanged,
    this.run,
    this.onPlay,
    this.locationId,
  });
  final List<Exercise> items;
  final Future<void> Function() save;
  final Widget? header;
  final VoidCallback? onChanged;

  /// The workout page's run state (null = a plain list).
  final SessionRun? run;

  /// The workout's location: its machines are offered when adding / editing.
  final String? locationId;

  /// Countdown for yoga poses / flows (planned/running workouts only).
  final void Function(Exercise e)? onPlay;

  @override
  State<ExerciseList> createState() => ExerciseListState();
}

class ExerciseListState extends State<ExerciseList> {
  bool _sheetOpen = false;
  List<Exercise> get _items => widget.items;

  Future<void> _persist() async {
    setState(() {});
    await widget.save();
    widget.onChanged?.call();
  }

  /// Opens the editor; adds when [index] is null. Ignores re-entrant taps.
  /// Yoga items open the pose / flow editor.
  Future<void> edit([int? index]) => _open(() async {
    if (index != null && _items[index].isYoga) return showYogaEditor(context, _items[index]);
    var s = Suggestions.empty;
    try {
      s = await WorkoutDb.instance.suggestions();
    } catch (_) {} // no DB (tests): plain sheet
    // Machines, definitions and locations are read here, before the sheet
    // opens, so the sheet itself never waits on the database.
    final data = await loadFlowData();
    if (!mounted) return null;
    return showExerciseSheet(
      context,
      initial: index == null ? null : _items[index],
      suggestions: s,
      locationId: widget.locationId,
      machines: data.machines,
      flowLoader: () async => data,
    );
  }, index);

  /// "Add yoga block": the yoga block editor with the pose search open.
  Future<void> addYoga() => _open(() => showYogaPicker(context), null);

  Future<void> _open(Future<Exercise?> Function() sheet, int? index) async {
    if (_sheetOpen) return;
    _sheetOpen = true;
    try {
      final r = await sheet();
      if (r == null || !mounted) return;
      final i = index == null ? -1 : _items.indexWhere((e) => e.id == r.id);
      if (i < 0) {
        _items.add(r);
      } else {
        _items[i] = r;
      }
      await _persist();
    } finally {
      _sheetOpen = false;
    }
  }

  /// By id: a drag may finish after the list changed underneath it.
  void _deleteId(String id) {
    final i = _items.indexWhere((e) => e.id == id);
    if (i < 0 || !mounted) return;
    final removed = _items.removeAt(i);
    _persist();
    snack(
      context,
      'Deleted ${removed.name}',
      action: SnackBarAction(
        label: 'UNDO',
        onPressed: () {
          if (_items.any((e) => e.id == removed.id)) return;
          _items.insert(i.clamp(0, _items.length), removed);
          _persist();
        },
      ),
    );
  }

  void _duplicate(int i) {
    _items.insert(i + 1, _items[i].fresh());
    _persist();
    snack(context, 'Duplicated ${_items[i].name}');
  }

  /// The open (expanded) exercise of a workout page.
  String? _openId;

  String? get openId => _openId;

  void _toggle(String id) => setState(() {
    _openId = _openId == id ? null : id;
    _editId = null;
  });

  /// W-3: the open card whose editor is showing (the pen), with what the
  /// editor needs (read before it opens, so it never waits on the DB).
  String? _editId;
  Suggestions _editSuggestions = Suggestions.empty;
  List<Machine> _machines = const [];
  bool _machinesLoaded = false;

  String? get editId => _editId;

  @override
  void initState() {
    super.initState();
    // Only when an exercise uses a machine (its weight steps); otherwise
    // the default steps need no database read.
    if (widget.run != null && _items.any((e) => e.machineId != null)) _loadMachines();
  }

  Future<void> _loadMachines() async {
    try {
      final l = await MachineDb.instance.all();
      if (mounted) setState(() => _machines = l);
    } catch (_) {} // no DB (tests): default steps
    _machinesLoaded = true;
  }

  WeightRules _rulesFor(Exercise e) =>
      _machines.where((m) => m.id == e.machineId).firstOrNull?.rules ?? const WeightRules();

  /// The pen: the open card expands further into the editor (yoga: its
  /// own editor as before). The pen again folds the editor away.
  Future<void> _pen(int i) async {
    final e = _items[i];
    if (e.isYoga) return edit(i);
    if (_editId == e.id) {
      setState(() => _editId = null);
      return;
    }
    // Opens at once; "Same as last time" and the machines arrive when read.
    setState(() {
      _openId = e.id;
      _editId = e.id;
    });
    if (!_machinesLoaded && e.machineId != null) unawaited(_loadMachines());
    try {
      final s = await WorkoutDb.instance.suggestions();
      if (mounted) setState(() => _editSuggestions = s);
    } catch (_) {} // no DB (tests)
  }

  /// The inline editor's result: this workout only, or also the session's
  /// new normal (with Undo).
  Future<void> _edited(String id, Exercise out, {required bool normal}) async {
    final i = _items.indexWhere((x) => x.id == id);
    if (i < 0) return;
    final original = _items[i];
    if (normal) await _saveNormal(original, out, setsOnly: false);
    _items[i] = out;
    _editId = null;
    await _persist();
  }

  /// Writes [edited] as the session's normal for this workout's version;
  /// a snackbar confirms with Undo. Never silent, never without a session.
  Future<void> _saveNormal(Exercise original, Exercise edited, {required bool setsOnly}) async {
    final run = widget.run;
    final r = run?.routine;
    if (run == null || r == null || run.saveRoutine == null) return;
    final before = routineSnapshot(r);
    writeAsNewNormal(r, run.workout.variantId, original, edited, setsOnly: setsOnly, workoutItems: _items);
    try {
      await run.saveRoutine!();
    } catch (_) {}
    if (!mounted) return;
    final where = run.workout.variantName == null ? r.name : '${r.name} - ${run.workout.variantName}';
    snack(
      context,
      'Saved as the new normal for ${where.trim().isEmpty ? 'the session' : where}',
      action: SnackBarAction(
        label: 'UNDO',
        onPressed: () async {
          restoreRoutine(r, before);
          try {
            await run.saveRoutine!();
          } catch (_) {}
          if (mounted) setState(() {});
        },
      ),
    );
    setState(() {});
  }

  /// 'Done set' / tap on a done set: set [i] of [e] done now, or open again.
  /// When it completes the exercise, the next unfinished one opens.
  /// Ordinary taps: silent (haptics policy).
  void _mark(Exercise e, int i) {
    final run = widget.run;
    if (run == null || !run.running) return;
    final wasDone = e.setList[i].isDone;
    run.workout.markSet(e, i, now: run.clock());
    if (!wasDone && e.done) {
      final at = _items.indexOf(e);
      final next = [..._items.skip(at + 1), ..._items.take(at)].where((x) => x.isStrength && !x.done).firstOrNull;
      if (next != null) _openId = next.id;
    }
    _persist();
  }

  void _toggleDone(Exercise e) {
    e.done = !e.done;
    _persist();
  }

  void _repeat(int i) {
    repeatExercise(_items, i);
    _persist();
    snack(context, 'Added another ${_items[i].name}');
  }

  /// [to] is already adjusted for the removed item (onReorderItem).
  void _reorder(int from, int to) {
    if (from == to) return;
    _items.insert(to, _items.removeAt(from));
    _persist();
  }

  /// Inline last row: "Add exercise" (strength / cardio) and "Add yoga"
  /// (pose / flow) side by side; taller, with a hint, while the list is empty.
  Widget _addTiles(ColorScheme scheme) {
    final empty = _items.isEmpty;
    Widget tile(Key key, IconData icon, String label, VoidCallback onTap, Color bg, Color fg) => Expanded(
      child: Card(
        key: key,
        margin: EdgeInsets.zero,
        color: bg,
        child: InkWell(
          borderRadius: BorderRadius.circular(12),
          onTap: onTap,
          child: Padding(
            padding: EdgeInsets.symmetric(horizontal: 8, vertical: empty ? 24 : 14),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Icon(icon, size: 26, color: fg),
                const SizedBox(width: 6),
                Flexible(
                  child: Text(
                    label,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 17, fontWeight: FontWeight.w600, color: fg),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 4),
      child: Column(
        children: [
          Row(
            children: [
              tile(
                const ValueKey('add-exercise'),
                Icons.add,
                'Add exercise',
                edit,
                scheme.secondaryContainer,
                scheme.onSecondaryContainer,
              ),
              const SizedBox(width: 8),
              tile(
                const ValueKey('add-yoga'),
                Icons.self_improvement,
                'Add yoga block',
                addYoga,
                scheme.tertiaryContainer,
                scheme.onTertiaryContainer,
              ),
            ],
          ),
          if (empty)
            Padding(
              padding: const EdgeInsets.only(top: 10),
              child: Text(
                'Nothing here yet - add an exercise or a yoga block',
                textAlign: TextAlign.center,
                style: TextStyle(color: scheme.onSurfaceVariant),
              ),
            ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    Widget bg(Color c, IconData icon, String text, Alignment a) => Container(
      color: c,
      alignment: a,
      padding: const EdgeInsets.symmetric(horizontal: 24),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, color: Colors.white),
          const SizedBox(width: 8),
          Text(text, style: const TextStyle(color: Colors.white)),
        ],
      ),
    );

    return ReorderableListView.builder(
      header: widget.header,
      footer: _addTiles(scheme),
      padding: const EdgeInsets.only(bottom: 24),
      itemCount: _items.length,
      onReorderItem: _reorder,
      // Long-press is the drag-to-dustbin gesture; reorder uses the handle.
      buildDefaultDragHandles: false,
      itemBuilder: (context, i) {
        final e = _items[i];
        return SwipeActions(
          key: ValueKey(e.id),
          rightBackground: bg(Colors.blue.shade700, Icons.copy, 'Duplicate', Alignment.centerLeft),
          leftBackground: bg(scheme.primary, Icons.edit, 'Edit', Alignment.centerRight),
          // Swipes are actions, never removals: the card always springs back.
          onRight: () => _duplicate(i),
          onLeft: () => widget.run == null ? edit(i) : _pen(i),
          // An open card's set bars scroll sideways themselves.
          enabled: widget.run == null || _openId != e.id,
          child: DeleteDraggable(
            intent: DeleteIntent(e.name, () => _deleteId(e.id)),
            isCard: true,
            child: widget.run == null ? _plainCard(context, i, e) : _runCard(context, i, e, widget.run!),
          ),
        );
      },
    );
  }

  /// The machine shows as its own chip (no "Name - Machine").
  String _title(int i, Exercise e) =>
      '${i + 1}. ${ExerciseTags.has(e) && !e.isCardio && e.name.trim().isNotEmpty ? e.name : e.title}';

  Widget _handle(int i) => ReorderableDragStartListener(
    index: i,
    child: const SizedBox(
      width: 48,
      height: 48,
      child: Tooltip(message: 'Drag to reorder', child: Icon(Icons.drag_indicator)),
    ),
  );

  /// Session editor / log: tap = edit.
  Widget _plainCard(BuildContext context, int i, Exercise e) {
    final scheme = Theme.of(context).colorScheme;
    return Card(
      margin: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
      child: ListTile(
        contentPadding: const EdgeInsets.only(right: 16),
        leading: _handle(i),
        minLeadingWidth: 48,
        horizontalTitleGap: 4,
        title: Text(_title(i, e), style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w500)),
        // Compact sets: "15x3 @ 40kg", "15 x 40 / 45 / 50 kg", "12/10/8 @ 40/45/50";
        // cardio "5.2 km - 30:00 - 10.4 km/h - 2% incline"; yoga: target vs actual.
        subtitle: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            if (e.isYoga)
              YogaSummary(exercise: e)
            else
              Text(
                e.setsText,
                style: TextStyle(fontSize: 17, color: scheme.primary, fontWeight: FontWeight.w600),
              ),
            if (ExerciseTags.has(e)) ExerciseTags(exercise: e),
            if (e.description.trim().isNotEmpty) CollapsibleDescription(e.description, key: ValueKey('desc-${e.id}')),
          ],
        ),
        trailing: Text(
          e.isCardio
              ? 'Cardio'
              : e.isYoga
              ? 'Yoga'
              : categoryLabels[e.category] ?? e.category,
        ),
        onTap: () => edit(i),
      ),
    );
  }

  /// A workout page (W-2): compact card that expands in place.
  Widget _runCard(BuildContext context, int i, Exercise e, SessionRun run) {
    final scheme = Theme.of(context).colorScheme;
    final t = Theme.of(context).textTheme;
    final open = _openId == e.id;
    final complete = e.done; // derived from the sets for strength
    final still = MediaQuery.disableAnimationsOf(context);
    final progress = setProgress(e);
    final target = e.isStrength ? run.targetFor(e) : null;
    final summary = e.isYoga ? null : [e.setsText, if (progress.isNotEmpty && !complete) progress].join('  ·  ');

    final header = InkWell(
      key: ValueKey('exercise-${e.id}'),
      onTap: () => _toggle(e.id),
      child: Padding(
        padding: const EdgeInsets.only(right: 4),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            _handle(i),
            const SizedBox(width: 4),
            Expanded(
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 10),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      _title(i, e),
                      maxLines: open ? 3 : 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 17,
                        fontWeight: FontWeight.w600,
                        color: complete ? scheme.onSurfaceVariant : scheme.onSurface,
                      ),
                    ),
                    if (e.isYoga)
                      YogaSummary(exercise: e)
                    else
                      Text(
                        summary!,
                        key: ValueKey('summary-${e.id}'),
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 16,
                          color: complete ? scheme.onSurfaceVariant : scheme.primary,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    if (target != null && !open)
                      Text(
                        'Last time: ${target.summary}',
                        key: ValueKey('target-line-${e.id}'),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: t.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
                      ),
                  ],
                ),
              ),
            ),
            if (complete)
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 6),
                child: Icon(
                  Icons.check_circle_rounded,
                  key: ValueKey('complete-${e.id}'),
                  semanticLabel: 'Complete',
                  color: scheme.primary,
                ),
              ),
            if (e.isYoga && widget.onPlay != null)
              IconButton.filled(
                key: ValueKey('play-${e.id}'),
                tooltip: 'Start yoga',
                iconSize: 30,
                icon: const Icon(Icons.play_arrow),
                onPressed: () => widget.onPlay!(e),
              ),
            if (open)
              IconButton(
                key: ValueKey('edit-${e.id}'),
                tooltip: 'Edit exercise',
                iconSize: 24,
                style: IconButton.styleFrom(
                  backgroundColor: scheme.secondaryContainer,
                  foregroundColor: scheme.onSecondaryContainer,
                ),
                isSelected: _editId == e.id,
                icon: const Icon(Icons.edit_outlined),
                selectedIcon: const Icon(Icons.edit),
                onPressed: () => _pen(i),
              )
            else
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 8),
                child: Icon(Icons.expand_more_rounded, color: scheme.onSurfaceVariant),
              ),
          ],
        ),
      ),
    );

    final editing = open && _editId == e.id && !e.isYoga;
    final template = open && e.isStrength && !editing && run.canSaveNormal ? run.templateFor(e) : null;
    final differs = template != null && setsDifferFrom(template, e);
    // Running / finished: the set rows (Done set, step times) below the bars.
    final rows = run.running || e.setList.any((s) => s.isDone);
    final details = editing
        ? Padding(
            key: ValueKey('details-${e.id}'),
            padding: const EdgeInsets.fromLTRB(12, 0, 12, 4),
            child: ExerciseEditor(
              key: ValueKey('editor-${e.id}'),
              initial: e,
              s: _editSuggestions,
              locationId: widget.locationId,
              machines: _machinesLoaded ? _machines : null, // null: the editor reads them
              inline: true,
              onSave: (x) => _edited(e.id, x, normal: false),
              onSaveAsNormal: run.canSaveNormal ? (x) => _edited(e.id, x, normal: true) : null,
              onCancel: () => setState(() => _editId = null),
            ),
          )
        : open
        ? Padding(
            key: ValueKey('details-${e.id}'),
            padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (e.isStrength) ...[
                  // W-3: the bars live in the open card; they change THIS
                  // workout's sets (follow rules apply).
                  SetBarsEditor(
                    key: ValueKey('card-bars-${e.id}'),
                    sets: e.setList,
                    rules: _rulesFor(e),
                    unit: UnitSetting.unit.value,
                    onChanged: (l) {
                      e.setList = l;
                      _persist();
                    },
                  ),
                  if (differs)
                    Align(
                      alignment: Alignment.centerLeft,
                      child: TextButton.icon(
                        key: ValueKey('normal-${e.id}'),
                        onPressed: () => _saveNormal(e, e, setsOnly: true),
                        icon: const Icon(Icons.bookmark_add_outlined, size: 18),
                        label: Text(
                          run.workout.variantName == null
                              ? 'Save as new normal'
                              : 'Save as new normal for ${run.workout.variantName}',
                        ),
                      ),
                    ),
                  const SizedBox(height: 6),
                  ExerciseSetRows(exercise: e, run: run, onMark: (s) => _mark(e, s), showRows: rows),
                ],
                if (e.isCardio && run.running)
                  FilledButton.tonalIcon(
                    key: ValueKey('cardio-done-${e.id}'),
                    style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(56)),
                    onPressed: () => _toggleDone(e),
                    icon: Icon(e.done ? Icons.undo_rounded : Icons.check_rounded),
                    label: Text(e.done ? 'Not done yet' : 'Done', style: const TextStyle(fontSize: 17)),
                  ),
                if (ExerciseTags.has(e))
                  Padding(
                    padding: const EdgeInsets.only(top: 8),
                    child: ExerciseTags(exercise: e),
                  ),
                if (e.description.trim().isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(top: 6),
                    child: CollapsibleDescription(e.description, key: ValueKey('desc-${e.id}')),
                  ),
                if (complete && !run.workout.isDone)
                  Align(
                    alignment: Alignment.centerLeft,
                    child: TextButton.icon(
                      key: ValueKey('repeat-${e.id}'),
                      onPressed: () => _repeat(i),
                      icon: const Icon(Icons.replay),
                      label: const Text('Repeat'),
                    ),
                  ),
              ],
            ),
          )
        : const SizedBox(width: double.infinity);

    return Card(
      margin: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
      clipBehavior: Clip.antiAlias,
      elevation: open ? 3 : null,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: open ? BorderSide(color: scheme.primary.withValues(alpha: 0.5), width: 1.5) : BorderSide.none,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          header,
          // Reduced motion: the card simply changes size (no animation).
          if (still)
            details
          else
            AnimatedSize(
              duration: const Duration(milliseconds: 260),
              curve: Curves.easeOutCubic,
              alignment: Alignment.topCenter,
              child: details,
            ),
        ],
      ),
    );
  }
}

/// Yoga card line (ADDENDUM P): "3 सेट · 5 आसन", the pose names in the
/// chosen yoga script and, once held, the total time held.
class YogaSummary extends StatelessWidget {
  const YogaSummary({super.key, required this.exercise, this.muted});
  final Exercise exercise;
  final Color? muted;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final y = exercise.yoga;
    return YogaLang(
      builder: (context, lang) {
        final held = y.totalHeldS;
        final names = y.poses.map((p) => yogaName(p, lang)).where((n) => n.isNotEmpty).join('  ›  ');
        return Padding(
          padding: const EdgeInsets.only(top: 2),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                yogaBlockSummary(y, lang),
                key: ValueKey('yoga-target-${exercise.id}'),
                style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600, color: muted ?? scheme.primary),
              ),
              if (names.isNotEmpty)
                Text(
                  names,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(color: muted ?? scheme.onSurfaceVariant),
                ),
              if (held > 0)
                Text(
                  '${YogaTerms.of(lang).time} ${holdLabel(held)}',
                  key: ValueKey('yoga-actual-${exercise.id}'),
                  style: TextStyle(color: muted ?? scheme.onSurfaceVariant),
                ),
            ],
          ),
        );
      },
    );
  }
}
