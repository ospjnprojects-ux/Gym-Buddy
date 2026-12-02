/// Reusable pickers for Today / navigation (Phase 3, ADDENDUM L). Each one
/// is a bottom sheet; all return null when dismissed.
///
/// ```
///   showSessionPicker(context)          -> Future<Routine?>
///   showExercisePicker(context)         -> Future<Exercise?>  (strength / cardio)
///   showYogaPicker(context)             -> Future<Exercise?>  (yoga block)
///   showDayMarkSheet(context, date)     -> Future<DayMark?>   (saved via the repository)
/// ```
library;

import 'package:flutter/material.dart';

import 'day_marks.dart';
import 'exercise_flow.dart';
import 'h_chips.dart';
import 'presets/day_mark_presets.dart';
import 'sessions_library.dart';
import 'streaks.dart';
import 'timeline/timeline_repository.dart';
import 'workout_db.dart';
import 'workout_model.dart';

export 'yoga_editor.dart' show showYogaPicker;

// ------------------------------------------------------------- sessions

/// Pick one of the user's sessions (search, colour + icon + count), or
/// create a new one on the spot. [kind] (e.g. yoga) shows only that kind and
/// creates that kind. [loader] is a test hook.
Future<Routine?> showSessionPicker(BuildContext context, {Future<List<Routine>> Function()? loader, String? kind}) =>
    showModalBottomSheet<Routine>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      useSafeArea: true,
      builder: (_) => _SessionPicker(loader: loader, kind: kind),
    );

class _SessionPicker extends StatefulWidget {
  const _SessionPicker({this.loader, this.kind});
  final Future<List<Routine>> Function()? loader;
  final String? kind;

  @override
  State<_SessionPicker> createState() => _SessionPickerState();
}

class _SessionPickerState extends State<_SessionPicker> {
  List<Routine>? _items;
  final _q = TextEditingController();

  @override
  void initState() {
    super.initState();
    () async {
      var l = <Routine>[];
      try {
        l = await (widget.loader ?? RoutineDb.instance.all)();
      } catch (_) {}
      if (mounted) setState(() => _items = l);
    }();
  }

  @override
  void dispose() {
    _q.dispose();
    super.dispose();
  }

  Future<void> _create() async {
    final r = await createSession(context, kind: widget.kind);
    if (r != null && mounted) Navigator.pop(context, r);
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final t = Theme.of(context).textTheme;
    final q = _q.text.trim().toLowerCase();
    final items = [
      for (final r in _items ?? const <Routine>[])
        if ((widget.kind == null || r.kind == widget.kind) &&
            (q.isEmpty || r.name.toLowerCase().contains(q) || r.description.toLowerCase().contains(q)))
          r,
    ];
    final yoga = widget.kind == kindYoga;
    return SizedBox(
      height: MediaQuery.sizeOf(context).height * 0.8,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(yoga ? 'Yoga session' : 'Add a session', style: t.titleLarge),
                const SizedBox(height: 12),
                TextField(
                  key: const ValueKey('session-picker-search'),
                  controller: _q,
                  decoration: InputDecoration(
                    hintText: 'Search sessions',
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
            child: _items == null
                ? const Center(child: CircularProgressIndicator())
                : ListView(
                    padding: const EdgeInsets.only(bottom: 24),
                    children: [
                      for (final r in items)
                        SessionTile(
                          key: ValueKey('pick-session-${r.id}'),
                          routine: r,
                          onTap: () => Navigator.pop(context, r),
                        ),
                      if (items.isEmpty)
                        Padding(
                          padding: const EdgeInsets.all(24),
                          child: Text(
                            _items!.isEmpty || (yoga && q.isEmpty)
                                ? (yoga ? 'No yoga sessions yet.' : 'No sessions yet.')
                                : 'No session matches.',
                            textAlign: TextAlign.center,
                            style: t.bodyMedium?.copyWith(color: scheme.onSurfaceVariant),
                          ),
                        ),
                      Padding(
                        padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
                        child: OutlinedButton.icon(
                          key: const ValueKey('session-picker-new'),
                          style: OutlinedButton.styleFrom(minimumSize: const Size.fromHeight(52)),
                          onPressed: _create,
                          icon: const Icon(Icons.add),
                          label: Text(yoga ? 'New yoga session' : 'New session'),
                        ),
                      ),
                    ],
                  ),
          ),
        ],
      ),
    );
  }
}

// ------------------------------------------------------------ exercises

/// Strength / cardio item: the exercise creation flow (search the library
/// first, create only if new, then the sets). Returns the new exercise.
Future<Exercise?> showExercisePicker(BuildContext context, {String? locationId}) async {
  var s = Suggestions.empty;
  try {
    s = await WorkoutDb.instance.suggestions();
  } catch (_) {} // no DB (tests)
  final data = await loadFlowData();
  if (!context.mounted) return null;
  return showExerciseFlow(context, locationId: locationId, suggestions: s, loader: () async => data);
}

// ------------------------------------------------------------ day marks

const _weekdayNames = weekdays;
const _monthNames = [
  'January', 'February', 'March', 'April', 'May', 'June', 'July', //
  'August', 'September', 'October', 'November', 'December',
];

/// "Tuesday, 6 October".
String longDay(DateTime d) => '${_weekdayNames[d.weekday - 1]}, ${d.day} ${_monthNames[d.month - 1]}';

IconData markIcon(String kind) => switch (kind) {
  markRest => Icons.ac_unit,
  markSick => Icons.sick_outlined,
  markTravel => Icons.flight_takeoff,
  markOverslept => Icons.bedtime_outlined,
  markBusy => Icons.work_outline,
  markMissed => Icons.event_busy,
  _ => Icons.edit_note,
};

/// Why a day has no workout: reason chips (rest day, sick, travel,
/// overslept, busy, missed class, other) + free text reason + note. Saves
/// via [TimelineRepository.setDayMark] (replacing an existing mark of that
/// day) and returns the mark. [existing], [rules] and [onSave] are hooks
/// for tests / callers that already have them ([lookupExisting] false: the
/// caller knows the day has no mark).
Future<DayMark?> showDayMarkSheet(
  BuildContext context,
  DateTime date, {
  DayMark? existing,
  StreakRules? rules,
  Future<DayMark> Function(String date, String kind, String reason, String note)? onSave,
  bool lookupExisting = true,
}) async {
  final iso = localDate(date);
  var mark = existing;
  if (mark == null && lookupExisting) {
    try {
      mark = await DayMarkDb.instance.onDate(iso);
    } catch (_) {} // no DB (tests)
  }
  var r = rules;
  if (r == null) {
    try {
      r = await StreakRules.load();
    } catch (_) {}
  }
  if (!context.mounted) return null;
  return showModalBottomSheet<DayMark>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    useSafeArea: true,
    builder: (_) => DayMarkSheet(
      date: date,
      existing: mark,
      rules: r ?? const StreakRules(),
      onSave:
          onSave ?? (d, k, reason, note) => TimelineRepository.instance.setDayMark(d, k, reason: reason, note: note),
    ),
  );
}

class DayMarkSheet extends StatefulWidget {
  const DayMarkSheet({
    super.key,
    required this.date,
    required this.onSave,
    this.existing,
    this.rules = const StreakRules(),
  });
  final DateTime date;
  final DayMark? existing;
  final StreakRules rules;
  final Future<DayMark> Function(String date, String kind, String reason, String note) onSave;

  @override
  State<DayMarkSheet> createState() => _DayMarkSheetState();
}

class _DayMarkSheetState extends State<DayMarkSheet> {
  late String? _kind = widget.existing?.kind;
  late final _reason = TextEditingController(text: widget.existing?.reason ?? '');
  late final _note = TextEditingController(text: widget.existing?.note ?? '');
  bool _busy = false;

  @override
  void dispose() {
    _reason.dispose();
    _note.dispose();
    super.dispose();
  }

  void _pick(DayMarkPreset p) => setState(() {
    final presetReasons = dayMarkPresets.map((x) => x.reason).toSet();
    // Replace the reason when it is empty or still a preset's text.
    if (_reason.text.trim().isEmpty || presetReasons.contains(_reason.text.trim())) {
      _reason.text = p.reason;
    }
    _kind = p.kind;
  });

  Future<void> _save() async {
    final k = _kind;
    if (k == null || _busy) return;
    setState(() => _busy = true);
    try {
      final m = await widget.onSave(localDate(widget.date), k, _reason.text.trim(), _note.text.trim());
      if (mounted) Navigator.pop(context, m);
    } catch (e) {
      if (mounted) {
        setState(() => _busy = false);
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Could not save: $e')));
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final t = Theme.of(context).textTheme;
    final k = _kind;
    final excused = k != null && (k == markRest || widget.rules.excusedKinds.contains(k));
    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text('Why no workout?', style: t.titleLarge),
            Text(
              longDay(widget.date),
              key: const ValueKey('day-mark-date'),
              style: t.titleSmall?.copyWith(color: scheme.onSurfaceVariant),
            ),
            const SizedBox(height: 16),
            HChips(
              key: const ValueKey('day-mark-presets'),
              children: [
                for (final p in dayMarkPresets)
                  ChoiceChip(
                    key: ValueKey('mark-${p.kind}'),
                    avatar: Icon(markIcon(p.kind), size: 18),
                    label: Text(p.label),
                    selected: _kind == p.kind,
                    onSelected: (_) => _pick(p),
                  ),
              ],
            ),
            AnimatedSize(
              duration: const Duration(milliseconds: 200),
              child: k == null
                  ? const SizedBox(width: double.infinity)
                  : Padding(
                      padding: const EdgeInsets.only(top: 10),
                      child: Row(
                        children: [
                          Icon(
                            excused ? Icons.local_fire_department : Icons.heart_broken_outlined,
                            size: 18,
                            color: excused ? scheme.primary : scheme.error,
                          ),
                          const SizedBox(width: 6),
                          Expanded(
                            child: Text(
                              excused
                                  ? 'Keeps your streak alive'
                                  : 'Breaks your streak (change this in Settings > Streak)',
                              key: const ValueKey('day-mark-streak-hint'),
                              style: t.bodySmall?.copyWith(color: excused ? scheme.primary : scheme.error),
                            ),
                          ),
                        ],
                      ),
                    ),
            ),
            const SizedBox(height: 16),
            TextField(
              key: const ValueKey('day-mark-reason'),
              controller: _reason,
              textCapitalization: TextCapitalization.sentences,
              decoration: const InputDecoration(
                labelText: 'Reason',
                prefixIcon: Icon(Icons.short_text),
                border: OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              key: const ValueKey('day-mark-note'),
              controller: _note,
              minLines: 1,
              maxLines: 4,
              textCapitalization: TextCapitalization.sentences,
              decoration: const InputDecoration(
                labelText: 'Note (optional)',
                prefixIcon: Icon(Icons.notes),
                border: OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 20),
            FilledButton.icon(
              key: const ValueKey('day-mark-save'),
              style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(56)),
              onPressed: k == null || _busy ? null : _save,
              icon: const Icon(Icons.check),
              label: Text(k == null ? 'Pick a reason' : 'Save', style: const TextStyle(fontSize: 18)),
            ),
          ],
        ),
      ),
    );
  }
}
