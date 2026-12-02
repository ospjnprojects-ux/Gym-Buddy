/// SESSION VARIANTS in the UI (ADDENDUM W): the chip row (Main + variants +
/// '+ Variant'), the new-variant sheet, rename / delete on a long press, the
/// "which version?" picker of the start paths, and two pure helpers: how a
/// planned workout switches variant and how the session editor writes its
/// list back into the session. Chips are silent (haptics policy).
library;

import 'package:flutter/material.dart';

import 'h_chips.dart';
import 'workout_model.dart';
import 'workout_widgets.dart' show askName, confirm;

// ------------------------------------------------------------ pure helpers

bool _sameExercise(Exercise a, Exercise b) {
  if (a.id == b.id) return true;
  if (a.defId != null && a.defId == b.defId) return true;
  final n = a.name.trim().toLowerCase();
  return n.isNotEmpty && n == b.name.trim().toLowerCase();
}

/// A PLANNED workout of [r] switches to variant [variantId] (null = main):
/// each of its strength exercises that matches one of the session's (same
/// id, library entry or name, in order) takes that variant's sets (not done,
/// manual flags kept). Exercises the user added keep theirs.
void applyVariant(Workout w, Routine r, String? variantId) {
  final v = r.variantById(variantId);
  final used = <Exercise>{};
  for (final s in r.exercisesFor(v?.id)) {
    if (!s.isStrength) continue;
    final t = w.exercises.where((e) => e.isStrength && !used.contains(e) && _sameExercise(e, s)).firstOrNull;
    if (t == null) continue;
    used.add(t);
    t.setList = [for (final x in s.setList) x.copy()..doneAt = null];
  }
  w
    ..variantId = v?.id
    ..variantName = v?.name;
}

bool _sameSets(List<SetEntry> a, List<SetEntry> b) {
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    final x = a[i], y = b[i];
    if (x.reps != y.reps ||
        x.weightKg != y.weightKg ||
        x.repsManual != y.repsManual ||
        x.weightManual != y.weightManual) {
      return false;
    }
  }
  return true;
}

Exercise _clone(Exercise e) => Exercise.fromJson(e.toJson())..setList = [for (final s in e.setList) s.copy()];

/// The session editor shows [view] = `r.exercisesFor(variantId)` (copies
/// with the session's ids) and edits it like any list; this writes it back:
/// order, additions and removals ([Routine.removeExercise], dropping the
/// variants' overrides) and every field go to the session; the SETS go to
/// the variant when one is chosen (only for exercises whose sets changed, so
/// the others keep following the main version) and to main otherwise.
void syncRoutineView(Routine r, String? variantId, List<Exercise> view) {
  final v = r.variantById(variantId);
  final before = {for (final e in r.exercisesFor(v?.id)) e.id: e};
  final main = {for (final e in r.exercises) e.id: e};
  final ids = {for (final e in view) e.id};
  for (final id in main.keys.toList()) {
    if (!ids.contains(id)) r.removeExercise(id);
  }
  r.exercises = [
    for (final e in view)
      if (v == null || main[e.id] == null)
        _clone(e) // main version, or new in the session: its sets are the main sets
      else
        (_clone(e)..setList = [for (final s in main[e.id]!.setList) s.copy()]),
  ];
  if (v == null) return;
  for (final e in view) {
    final b = before[e.id];
    if (!e.isStrength || main[e.id] == null) continue;
    if (b == null || !_sameSets(b.setList, e.setList)) r.setVariantSets(v.id, e.id, e.setList);
  }
}

/// "Main" or the variant's name.
String variantLabel(Routine r, String? variantId) => r.variantById(variantId)?.name ?? 'Main';

// ------------------------------------------- "save as new normal" (W-3)

/// The session's version of workout exercise [e] (variant [variantId]
/// applied; null when the session does not have it). Workout exercises get
/// new ids, so it matches by id, library entry, then name, in order.
Exercise? templateExercise(Routine r, String? variantId, Exercise e, [List<Exercise>? workoutItems]) {
  final src = r.exercisesFor(r.variantById(variantId)?.id);
  if (workoutItems == null) return src.where((s) => _sameExercise(e, s)).firstOrNull;
  // Same pairing as applyVariant: the n-th matching workout item takes the
  // n-th matching session exercise.
  final used = <Exercise>{};
  for (final s in src) {
    final t = workoutItems.where((x) => x.type == s.type && !used.contains(x) && _sameExercise(x, s)).firstOrNull;
    if (t == null) continue;
    if (identical(t, e)) return s;
    used.add(t);
  }
  return null;
}

/// True when [e]'s sets (count, reps, weight) differ from [template]'s.
bool setsDifferFrom(Exercise template, Exercise e) {
  final a = template.setList, b = e.setList;
  if (a.length != b.length) return true;
  for (var i = 0; i < a.length; i++) {
    if (a[i].reps != b[i].reps || a[i].weightKg != b[i].weightKg) return true;
  }
  return false;
}

/// A copy of the session's state, for Undo.
({List<Exercise> exercises, List<RoutineVariant> variants}) routineSnapshot(Routine r) {
  final c = Routine.fromJson(r.toJson());
  return (exercises: c.exercises, variants: c.variants);
}

void restoreRoutine(Routine r, ({List<Exercise> exercises, List<RoutineVariant> variants}) s) {
  r
    ..exercises = s.exercises
    ..variants = s.variants;
}

/// SAVE AS NEW NORMAL: workout exercise [original] (as it matched the
/// session) now looks like [edited]; that becomes the session's normal. The
/// sets go to variant [variantId] when one is chosen ([Routine.setVariantSets])
/// else to main; with [setsOnly] nothing else changes, otherwise the other
/// fields (name, machine, notes ...) go to the session's exercise. An
/// exercise the session does not have is added to it. Never done, never
/// with set times. The caller saves the session.
void writeAsNewNormal(
  Routine r,
  String? variantId,
  Exercise original,
  Exercise edited, {
  bool setsOnly = false,
  List<Exercise>? workoutItems,
}) {
  final v = r.variantById(variantId);
  final t = templateExercise(r, v?.id, original, workoutItems);
  final clean = [for (final s in edited.setList) s.copy()..doneAt = null];
  if (t == null) {
    r.exercises.add(edited.fresh());
    return;
  }
  final i = r.exercises.indexWhere((x) => x.id == t.id);
  if (i < 0) return;
  final main = r.exercises[i];
  if (!setsOnly) {
    r.exercises[i] = Exercise.fromJson({...edited.fresh().toJson(), 'id': main.id})
      ..setList = [for (final s in main.setList) s.copy()];
  }
  if (!r.exercises[i].isStrength) return;
  if (v != null) {
    r.setVariantSets(v.id, main.id, clean);
  } else {
    r.exercises[i].setList = clean;
  }
}

// ---------------------------------------------------------------- widgets

/// One horizontal row: Main, each variant, and '+ Variant' (with [onAdd]).
/// A long press on a variant chip calls [onLongPress] (rename / delete).
class VariantChips extends StatelessWidget {
  const VariantChips({
    super.key,
    required this.routine,
    required this.selected,
    required this.onSelected,
    this.onAdd,
    this.onLongPress,
    this.padding = EdgeInsets.zero,
  });
  final Routine routine;
  final String? selected;
  final ValueChanged<String?> onSelected;
  final VoidCallback? onAdd;
  final void Function(RoutineVariant v)? onLongPress;
  final EdgeInsetsGeometry padding;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final sel = routine.variantById(selected)?.id;
    Widget chip(String? id, String label) {
      final c = ChoiceChip(
        key: ValueKey(id == null ? 'variant-main' : 'variant-$id'),
        label: Text(label),
        selected: sel == id,
        showCheckmark: false,
        selectedColor: scheme.primary,
        labelStyle: TextStyle(fontWeight: FontWeight.w700, color: sel == id ? scheme.onPrimary : scheme.onSurface),
        visualDensity: const VisualDensity(vertical: 1),
        onSelected: (_) => onSelected(id),
      );
      final v = routine.variantById(id);
      if (v == null || onLongPress == null) return c;
      return Semantics(
        onLongPressHint: 'Rename or delete',
        child: GestureDetector(onLongPress: () => onLongPress!(v), child: c),
      );
    }

    return HChips(
      key: const ValueKey('variant-chips'),
      padding: padding,
      children: [
        chip(null, 'Main'),
        for (final v in routine.variants) chip(v.id, v.name),
        if (onAdd != null && routine.variants.length < maxVariants)
          ActionChip(
            key: const ValueKey('variant-add'),
            avatar: Icon(Icons.add, size: 18, color: scheme.primary),
            label: const Text('Variant'),
            tooltip: 'New variant',
            onPressed: onAdd,
          ),
      ],
    );
  }
}

/// What the new-variant sheet returns: the name and the version it starts
/// from (null = main).
typedef NewVariant = ({String name, String? from});

/// Name + 'Start from' (Main or another variant). Null when cancelled.
Future<NewVariant?> showNewVariantSheet(BuildContext context, Routine r, {String? from}) =>
    showModalBottomSheet<NewVariant>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (_) => _NewVariantSheet(routine: r, from: r.variantById(from)?.id),
    );

class _NewVariantSheet extends StatefulWidget {
  const _NewVariantSheet({required this.routine, this.from});
  final Routine routine;
  final String? from;

  @override
  State<_NewVariantSheet> createState() => _NewVariantSheetState();
}

class _NewVariantSheetState extends State<_NewVariantSheet> {
  final _name = TextEditingController();
  late String? _from = widget.from;

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  String? get _problem {
    final n = _name.text.trim();
    if (n.isEmpty) return null;
    if (n.toLowerCase() == 'main') return '"Main" is the session itself';
    return widget.routine.variantNameFree(n) ? null : 'There is already a variant called "$n"';
  }

  bool get _ok => _name.text.trim().isNotEmpty && _problem == null;

  void _create() {
    if (!_ok) return;
    Navigator.pop<NewVariant>(context, (name: _name.text.trim(), from: _from));
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: EdgeInsets.fromLTRB(20, 0, 20, 16 + MediaQuery.viewInsetsOf(context).bottom),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text('New variant', style: t.titleLarge?.copyWith(fontWeight: FontWeight.w800)),
          const SizedBox(height: 4),
          Text(
            'The same exercises with their own sets and weights.',
            style: t.bodyMedium?.copyWith(color: scheme.onSurfaceVariant),
          ),
          const SizedBox(height: 16),
          TextField(
            key: const ValueKey('variant-name'),
            controller: _name,
            autofocus: true,
            textCapitalization: TextCapitalization.words,
            decoration: InputDecoration(
              labelText: 'Name',
              hintText: 'e.g. Heavy, Light, Deload',
              errorText: _problem,
              border: const OutlineInputBorder(),
            ),
            onChanged: (_) => setState(() {}),
            onSubmitted: (_) => _create(),
          ),
          const SizedBox(height: 14),
          Text('Start from', style: t.titleSmall),
          const SizedBox(height: 6),
          VariantChips(
            key: const ValueKey('variant-from'),
            routine: widget.routine,
            selected: _from,
            onSelected: (id) => setState(() => _from = id),
          ),
          const SizedBox(height: 18),
          FilledButton.icon(
            key: const ValueKey('variant-create'),
            style: FilledButton.styleFrom(
              minimumSize: const Size.fromHeight(56),
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
            ),
            onPressed: _ok ? _create : null,
            icon: const Icon(Icons.add),
            label: const Text('Create variant', style: TextStyle(fontSize: 17, fontWeight: FontWeight.w700)),
          ),
        ],
      ),
    );
  }
}

enum VariantEdit { renamed, deleted }

/// Long press on a variant chip: Rename / Delete (asks first). Changes [r]
/// in place; the caller saves. Null when nothing changed.
Future<VariantEdit?> editVariant(BuildContext context, Routine r, RoutineVariant v) async {
  final what = await showModalBottomSheet<VariantEdit>(
    context: context,
    showDragHandle: true,
    useSafeArea: true,
    builder: (c) => SafeArea(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
            child: Text(v.name, style: Theme.of(c).textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w800)),
          ),
          ListTile(
            key: const ValueKey('variant-rename'),
            minTileHeight: 60,
            leading: const Icon(Icons.edit_outlined),
            title: const Text('Rename'),
            onTap: () => Navigator.pop(c, VariantEdit.renamed),
          ),
          ListTile(
            key: const ValueKey('variant-delete'),
            minTileHeight: 60,
            leading: const Icon(Icons.delete_outline),
            title: const Text('Delete'),
            subtitle: const Text('Workouts already done keep its name'),
            onTap: () => Navigator.pop(c, VariantEdit.deleted),
          ),
          const SizedBox(height: 8),
        ],
      ),
    ),
  );
  if (what == null || !context.mounted) return null;
  if (what == VariantEdit.renamed) {
    final n = await askName(context, 'Rename variant', v.name);
    if (n == null || n.toLowerCase() == 'main') return null;
    return r.renameVariant(v.id, n) ? VariantEdit.renamed : null;
  }
  if (!await confirm(context, 'Delete variant "${v.name}"?')) return null;
  return r.deleteVariant(v.id) ? VariantEdit.deleted : null;
}

/// "Which version?" before a start (variants exist): the chips with
/// [selected] chosen and one big [action] button. Null when dismissed; else
/// the chosen variant id (null = main) in a record.
Future<({String? id})?> showVariantPicker(
  BuildContext context,
  Routine r, {
  String? selected,
  String action = 'Start',
}) => showModalBottomSheet<({String? id})>(
  context: context,
  showDragHandle: true,
  useSafeArea: true,
  builder: (_) => _VariantPicker(routine: r, selected: r.variantById(selected)?.id, action: action),
);

class _VariantPicker extends StatefulWidget {
  const _VariantPicker({required this.routine, this.selected, required this.action});
  final Routine routine;
  final String? selected;
  final String action;

  @override
  State<_VariantPicker> createState() => _VariantPickerState();
}

class _VariantPickerState extends State<_VariantPicker> {
  late String? _sel = widget.selected;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final r = widget.routine;
    return SafeArea(
      minimum: const EdgeInsets.fromLTRB(20, 0, 20, 16),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            r.name.isEmpty ? 'Which version?' : '${r.name}: which version?',
            style: t.titleLarge?.copyWith(fontWeight: FontWeight.w800),
          ),
          const SizedBox(height: 12),
          VariantChips(routine: r, selected: _sel, onSelected: (id) => setState(() => _sel = id)),
          const SizedBox(height: 18),
          FilledButton.icon(
            key: const ValueKey('variant-picker-go'),
            style: FilledButton.styleFrom(
              minimumSize: const Size.fromHeight(60),
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
            ),
            onPressed: () => Navigator.pop<({String? id})>(context, (id: _sel)),
            icon: const Icon(Icons.play_arrow_rounded, size: 28),
            label: Text(
              '${widget.action} ${variantLabel(r, _sel)}',
              style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w800),
            ),
          ),
        ],
      ),
    );
  }
}
