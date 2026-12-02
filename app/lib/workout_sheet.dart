import 'package:flutter/material.dart';

import 'cardio_form.dart';
import 'description_widgets.dart';
import 'exercise_flow.dart';
import 'h_chips.dart';
import 'machine.dart';
import 'machine_ui.dart';
import 'machines_screen.dart' show showMachineEditor;
import 'muscles.dart';
import 'set_bars.dart';
import 'units.dart';
import 'workout_db.dart';
import 'workout_model.dart';
import 'yoga_editor.dart';

/// Add or edit a strength / cardio exercise.
///
/// * New ([initial] and [prefill] null): the EXERCISE CREATION FLOW
///   ([showExerciseFlow]: search the library first, create only if new).
/// * Edit ([initial]) or a filled-in new one ([prefill]): one sheet with the
///   type, name, equipment (the location's machines + 'New equipment'),
///   muscles, the SET BARS (weight steps from the machine, editable here)
///   or the cardio form, and the description.
///
/// Yoga items open their own editor (ADDENDUM L, untouched until 0.8.1).
/// No delete buttons: deleting is drag-to-dustbin only (ADDENDUM F).
/// [locationId] = the workout's location (its machines are offered).
Future<Exercise?> showExerciseSheet(
  BuildContext context, {
  Exercise? initial,
  Exercise? prefill,
  required Suggestions suggestions,
  String? locationId,
  List<Machine>? machines,
  Future<FlowData> Function()? flowLoader,
}) {
  if (initial != null && initial.isYoga) return showYogaEditor(context, initial);
  if (prefill != null && prefill.isYoga) return showYogaEditor(context, prefill, isNew: true);
  if (initial == null && prefill == null) {
    return showExerciseFlow(context, locationId: locationId, suggestions: suggestions, loader: flowLoader);
  }
  return showModalBottomSheet<Exercise>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    useSafeArea: true,
    builder: (_) =>
        ExerciseEditor(initial: initial, prefill: prefill, s: suggestions, locationId: locationId, machines: machines),
  );
}

/// The strength / cardio exercise editor: in a bottom sheet (pops the
/// result) or [inline] inside an expanded workout card (W-3: no sheet; the
/// bottom row is 'Just this workout' [onSave] and, with [onSaveAsNormal],
/// 'Save as new normal'; [onCancel] folds it without changes).
class ExerciseEditor extends StatefulWidget {
  const ExerciseEditor({
    super.key,
    this.initial,
    this.prefill,
    required this.s,
    this.locationId,
    this.machines,
    this.inline = false,
    this.onSave,
    this.onSaveAsNormal,
    this.onCancel,
  });
  final Exercise? initial, prefill;
  final Suggestions s;
  final String? locationId;
  final List<Machine>? machines;
  final bool inline;
  final ValueChanged<Exercise>? onSave, onSaveAsNormal;
  final VoidCallback? onCancel;

  @override
  State<ExerciseEditor> createState() => _ExerciseSheetState();
}

class _ExerciseSheetState extends State<ExerciseEditor> {
  late final Exercise e = widget.initial?.copy() ?? widget.prefill!.copy();
  late final _name = TextEditingController(text: e.name);
  late final _desc = TextEditingController(text: e.description);
  late CardioLink _link = CardioLink(e.cardio);
  final WeightUnit _unit = UnitSetting.unit.value;
  List<Machine> _machines = const [];
  WeightRules? _localRules;

  bool get _isNew => widget.initial == null;
  Exercise? get _last => widget.s.last(_name.text);

  Machine? get _machine => e.machineId == null ? null : _machines.where((m) => m.id == e.machineId).firstOrNull;

  @override
  void initState() {
    super.initState();
    if (widget.machines != null) {
      _machines = widget.machines!;
    } else {
      MachineDb.instance.all().then((l) {
        if (mounted) setState(() => _machines = l);
      }, onError: (_) {}); // no DB (tests)
    }
  }

  @override
  void dispose() {
    _name.dispose();
    _desc.dispose();
    super.dispose();
  }

  /// The machines offered: this location's (or all, one per name), plus the
  /// exercise's own machine wherever it lives.
  List<Machine> get _offered {
    final out = <Machine>[];
    final seen = <String>{};
    for (final m in _machines) {
      if (m.deleted) continue;
      final mine = m.id == e.machineId;
      if (!mine && widget.locationId != null && m.locationId != widget.locationId) continue;
      if (!mine && widget.locationId == null && !seen.add(nameKey(m.name))) continue;
      if (!mine && (m.kind == MachineKind.cardio) != e.isCardio) continue;
      out.add(m);
    }
    return out;
  }

  WeightRules get _rules => _localRules ?? _machine?.rules ?? const WeightRules();

  void _useMachine(Machine? m) => setState(() {
    e
      ..machineId = m?.id
      ..equipment = m?.name ?? '';
    if (m != null && e.muscles.isEmpty) e.muscles = [...m.muscles];
    if (m != null && !e.isCardio) e.category = m.kind == MachineKind.none ? 'bodyweight' : 'weight_training';
    _localRules = null;
  });

  Future<void> _newMachine() async {
    final m = await showMachineEditor(context, locationId: widget.locationId);
    if (m == null || !mounted) return;
    _machines = [..._machines, m];
    _useMachine(m);
  }

  Future<void> _editMachine(Machine m) async {
    final r = await showMachineEditor(context, initial: m);
    if (r == null || !mounted) return;
    setState(() {
      _machines = [for (final x in _machines) x.id == r.id ? r : x];
      e.equipment = r.name;
      _localRules = null;
    });
  }

  static const _localStepsKg = [1.0, 1.25, 2.0, 2.5, 4.0, 5.0, 10.0];

  Future<void> _changeStep() async {
    final m = _machine;
    if (m != null) return _editMachine(m);
    final list = _unit == WeightUnit.kg
        ? _localStepsKg
        : [
            for (final lb in [1.0, 2.5, 5.0, 10.0, 20.0]) storedKg(lb, WeightUnit.lb),
          ];
    final i = list.indexWhere((s) => (s - _rules.stepKg).abs() < 1e-3);
    setState(() => _localRules = WeightRules(stepKg: list[(i + 1) % list.length]));
  }

  Future<void> _editMuscles() async {
    var sel = {...e.muscles};
    final ok = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      useSafeArea: true,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setLocal) => Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
              child: Text('Target muscles', style: Theme.of(ctx).textTheme.titleLarge),
            ),
            Flexible(
              child: SingleChildScrollView(
                padding: const EdgeInsets.only(left: 16),
                child: MusclePicker(selected: sel, onChanged: (s) => setLocal(() => sel = s)),
              ),
            ),
            SafeArea(
              minimum: const EdgeInsets.fromLTRB(16, 8, 16, 12),
              child: FilledButton.icon(
                key: const ValueKey('muscles-done'),
                style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(56)),
                onPressed: () => Navigator.pop(ctx, true),
                icon: const Icon(Icons.check),
                label: const Text('Done', style: TextStyle(fontSize: 18)),
              ),
            ),
          ],
        ),
      ),
    );
    if (ok == true && mounted) {
      setState(
        () => e.muscles = [
          for (final m in muscles)
            if (sel.contains(m.key)) m.key,
          for (final k in sel)
            if (!isKnownMuscle(k)) k,
        ],
      );
    }
  }

  /// "Same as last time": every set's weight and reps (cardio: its values).
  void _applyLast(Exercise l) => setState(() {
    e
      ..setList = [for (final s in l.setList) s.copy()]
      ..setType(l.type)
      ..cardio = l.cardio.copy();
    _link = CardioLink(e.cardio);
  });

  /// Cardio: an automatic name (empty or an activity) follows the activity.
  void _activityPicked(String? a) => setState(() {
    if (a == null) return;
    final n = _name.text.trim().toLowerCase();
    if (n.isEmpty || cardioActivities.any((x) => x.toLowerCase() == n)) _name.text = a;
  });

  void _done({bool normal = false}) {
    if (e.isCardio && _name.text.trim().isEmpty) _name.text = e.cardio.activity;
    final name = _name.text.trim();
    if (name.isEmpty) return;
    // Keep the original id when editing so list position/undo stay stable.
    final out = Exercise.fromJson({...e.toJson(), 'id': widget.initial?.id ?? e.id})
      ..name = name
      ..description = _desc.text.trim();
    if (widget.inline) {
      (normal ? widget.onSaveAsNormal : widget.onSave)?.call(out);
      return;
    }
    Navigator.pop(context, out);
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final scheme = Theme.of(context).colorScheme;
    final cardio = e.isCardio;
    final last = _last;
    final m = _machine;
    final offered = _offered;
    final legacyText = e.machineId == null && e.equipment.trim().isNotEmpty;
    final fields = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(child: Text(_isNew ? 'Add exercise' : 'Edit exercise', style: t.titleLarge)),
            // Live preview, e.g. "15x3" (cardio: the distance).
            Text(
              cardio ? (e.cardio.distanceKm == null ? '' : '${trimNum(e.cardio.distanceKm!)} km') : e.repsSets,
              key: const ValueKey('sheet-preview'),
              style: t.headlineMedium?.copyWith(fontWeight: FontWeight.bold),
            ),
          ],
        ),
        const SizedBox(height: 12),
        SegmentedButton<String>(
          key: const ValueKey('type-selector'),
          segments: const [
            ButtonSegment(value: typeStrength, icon: Icon(Icons.fitness_center), label: Text('Strength')),
            ButtonSegment(value: typeCardio, icon: Icon(Icons.directions_run), label: Text('Cardio')),
          ],
          selected: {e.isCardio ? typeCardio : typeStrength},
          onSelectionChanged: (v) => setState(() {
            e.setType(v.first);
            if (_machine != null && (_machine!.kind == MachineKind.cardio) != e.isCardio) {
              e
                ..machineId = null
                ..equipment = '';
            }
            if (e.isCardio) _activityPicked(e.cardio.activity);
          }),
        ),
        const SizedBox(height: 12),
        TextField(
          key: const ValueKey('exercise-name'),
          controller: _name,
          textCapitalization: TextCapitalization.words,
          decoration: const InputDecoration(labelText: 'Exercise name', border: OutlineInputBorder()),
          onChanged: (_) => setState(() {}),
        ),
        if (last != null && !last.isYoga)
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
              key: const ValueKey('same-as-last'),
              onPressed: () => _applyLast(last),
              icon: const Icon(Icons.history),
              label: Text('Same as last time: ${last.isCardio ? last.cardio.details : last.setsText}'),
            ),
          ),
        const SectionLabel('Equipment', top: 12),
        HChips(
          key: const ValueKey('sheet-machines'),
          children: [
            ChoiceChip(
              key: const ValueKey('sheet-machine-none'),
              label: const Text('None'),
              selected: e.machineId == null && e.equipment.trim().isEmpty,
              onSelected: (_) => _useMachine(null),
            ),
            if (legacyText) ChoiceChip(label: Text(e.equipment.trim()), selected: true, onSelected: (_) {}),
            for (final x in offered)
              ChoiceChip(
                key: ValueKey('sheet-machine-${x.id}'),
                avatar: Icon(machineIcon(x), size: 18),
                label: Text(x.title),
                selected: e.machineId == x.id,
                onSelected: (_) => _useMachine(x),
              ),
            ActionChip(
              key: const ValueKey('sheet-new-machine'),
              avatar: Icon(Icons.add, size: 18, color: scheme.primary),
              label: const Text('New equipment'),
              onPressed: _newMachine,
            ),
          ],
        ),
        if (m != null)
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Text(
              [
                machineWeightSummary(m, _unit),
                if (m.settingsNote.trim().isNotEmpty) m.settingsNote.trim(),
              ].join('  -  '),
              key: const ValueKey('sheet-machine-summary'),
              style: t.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
            ),
          ),
        SectionLabel(
          'Muscles',
          top: 12,
          trailing: TextButton(
            key: const ValueKey('edit-muscles'),
            onPressed: _editMuscles,
            child: Text(e.muscles.isEmpty ? 'Add' : 'Change'),
          ),
        ),
        if (e.muscles.isEmpty)
          Text('None picked', style: t.bodySmall?.copyWith(color: scheme.onSurfaceVariant))
        else
          HChips(spacing: 4, fade: 16, children: [for (final k in e.muscles) TagPill(label: muscleName(k))]),
        const SizedBox(height: 16),
        if (cardio)
          CardioForm(
            cardio: e.cardio,
            link: _link,
            activities: widget.s.activities,
            speedStep: m?.cardio?.speedStep ?? 0.5,
            inclineStep: m?.cardio?.inclineStep ?? 0.5,
            onChanged: _activityPicked,
          )
        else ...[
          Row(
            children: [
              Text('Sets', style: t.titleMedium),
              const Spacer(),
              ActionChip(
                key: const ValueKey('sheet-step'),
                avatar: Icon(Icons.straighten, size: 18, color: scheme.primary),
                label: Text(
                  (_rules.customKg?.isNotEmpty ?? false) ? 'Set weights' : 'Step ${weightText(_rules.stepKg, _unit)}',
                ),
                onPressed: _changeStep,
              ),
            ],
          ),
          const SizedBox(height: 8),
          SetBarsEditor(
            key: ValueKey('sheet-bars-${_rules.stepKg}-${_rules.minKg}-${_rules.maxKg}-${_rules.customKg?.length}'),
            sets: e.setList,
            rules: _rules,
            unit: _unit,
            onChanged: (l) => setState(() => e.setList = l),
          ),
        ],
        const SizedBox(height: 16),
        DescriptionField(controller: _desc),
      ],
    );
    if (widget.inline) {
      final ok = !(_name.text.trim().isEmpty && !cardio);
      return Column(
        key: const ValueKey('inline-editor'),
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          fields,
          const SizedBox(height: 14),
          Row(
            children: [
              Expanded(
                child: OutlinedButton(
                  key: const ValueKey('edit-just-this'),
                  style: OutlinedButton.styleFrom(minimumSize: const Size.fromHeight(56)),
                  onPressed: ok ? () => _done() : null,
                  child: const Text('Just this workout', textAlign: TextAlign.center),
                ),
              ),
              if (widget.onSaveAsNormal != null) ...[
                const SizedBox(width: 10),
                Expanded(
                  child: FilledButton(
                    key: const ValueKey('edit-new-normal'),
                    style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(56)),
                    onPressed: ok ? () => _done(normal: true) : null,
                    child: const Text('Save as new normal', textAlign: TextAlign.center),
                  ),
                ),
              ],
            ],
          ),
          TextButton(key: const ValueKey('edit-cancel'), onPressed: widget.onCancel, child: const Text('Cancel')),
        ],
      );
    }
    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Flexible(
            child: SingleChildScrollView(padding: const EdgeInsets.fromLTRB(16, 0, 16, 8), child: fields),
          ),
          SafeArea(
            top: false,
            minimum: const EdgeInsets.fromLTRB(16, 8, 16, 12),
            child: FilledButton(
              key: const ValueKey('exercise-save'),
              style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(56)),
              onPressed: _name.text.trim().isEmpty && !cardio ? null : _done,
              child: Text(
                cardio ? 'Save  ${e.cardio.activity}' : 'Save  ${e.repsSets}',
                style: const TextStyle(fontSize: 18),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
