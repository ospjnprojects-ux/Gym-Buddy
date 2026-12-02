/// THE EXERCISE CREATION FLOW (ADDENDUM O, UI-A item 3). Replaces the old
/// strength / cardio add-exercise sheet (yoga keeps its own until 0.8.1).
///
///   SEARCH  one box + horizontally scrolling filter chips (kind, muscle
///           group) over the library: presets + the user's definitions.
///           Picking a hit loads its machine settings and last weights and
///           goes straight to SETS.
///   No match -> CREATE NEW in three steps:
///     1 EQUIPMENT  the session location's machines + kinds + 'New
///                  equipment' (the location's list grows while working out);
///                  a chosen machine shows its saved settings.
///     2 MUSCLES    grouped, horizontally scrolling multi-select.
///     3 NAME       name + description (saved as an ExerciseDef).
///   SETS    the set bars (SetBarsEditor) with the machine's weight rules, the
///           weight step editable right here; cardio: the cardio form with the
///           machine's speed / incline steps.
library;

import 'package:flutter/material.dart';

import 'cardio_form.dart';
import 'description_widgets.dart';
import 'exercise_def.dart';
import 'exercise_library.dart';
import 'h_chips.dart';
import 'haptics.dart';
import 'machine.dart';
import 'machine_ui.dart';
import 'machines_screen.dart';
import 'muscles.dart';
import 'presets/machine_presets.dart';
import 'set_bars.dart';
import 'units.dart';
import 'weight_steps.dart';
import 'workout_db.dart' show Suggestions;
import 'workout_model.dart';

/// What the flow reads (test hook): the user's defs, machines, locations.
typedef FlowData = ({List<ExerciseDef> defs, List<Machine> machines, List<Gym> locations});

/// Loads [FlowData] without throwing (no DB = empty lists).
Future<FlowData> loadFlowData() async {
  var defs = <ExerciseDef>[];
  var machines = <Machine>[];
  try {
    defs = await ExerciseDefDb.instance.all();
  } catch (_) {}
  try {
    machines = await MachineDb.instance.all();
  } catch (_) {}
  var locs = <Gym>[];
  try {
    locs = await GymDb.instance.all();
  } catch (_) {}
  return (defs: defs, machines: machines, locations: locs);
}

/// Opens the flow; returns the new exercise (null when dismissed).
/// [locationId] = the workout's location (null: machines of every location).
/// [machine] (an NFC sticker was tapped): starts creating a new exercise on
/// that machine (the equipment step with it chosen).
Future<Exercise?> showExerciseFlow(
  BuildContext context, {
  String? locationId,
  Suggestions suggestions = Suggestions.empty,
  Future<FlowData> Function()? loader,
  Machine? machine,
}) => showModalBottomSheet<Exercise>(
  context: context,
  isScrollControlled: true,
  showDragHandle: true,
  useSafeArea: true,
  builder: (_) => ExerciseFlow(locationId: locationId, suggestions: suggestions, loader: loader, machine: machine),
);

enum FlowStep { search, equipment, muscles, name, sets }

class ExerciseFlow extends StatefulWidget {
  const ExerciseFlow({super.key, this.locationId, this.suggestions = Suggestions.empty, this.loader, this.machine});
  final String? locationId;
  final Suggestions suggestions;
  final Future<FlowData> Function()? loader;

  /// Start creating a new exercise on this machine.
  final Machine? machine;

  @override
  State<ExerciseFlow> createState() => ExerciseFlowState();
}

class ExerciseFlowState extends State<ExerciseFlow> {
  FlowStep _step = FlowStep.search;
  final _history = <FlowStep>[];

  // data
  List<ExerciseDef> _defs = const [];
  List<Machine> _machines = const [];
  List<Gym> _locations = const [];
  bool _loaded = false;

  // search
  final _q = TextEditingController();
  final _kinds = <MachineKind>{};
  final _groups = <String>{};

  // create new
  bool _creating = false;
  String _type = typeStrength;
  Machine? _machine;
  MachineKind? _kindOnly;
  Set<String> _muscles = {};
  final _name = TextEditingController();
  final _desc = TextEditingController();

  // sets
  Exercise? _e;
  LibraryHit? _hit;
  WeightRules? _localRules;
  late CardioLink _link;
  final WeightUnit _unit = UnitSetting.unit.value;

  FlowStep get step => _step;

  @override
  void initState() {
    super.initState();
    final m = widget.machine;
    if (m != null) {
      // Straight into "create new" with the machine chosen (Back closes).
      _creating = true;
      _chooseMachine(m);
      _step = FlowStep.equipment;
    }
    (widget.loader ?? loadFlowData)().then((d) {
      if (!mounted) return;
      setState(() {
        _defs = d.defs;
        _machines = d.machines;
        _locations = d.locations;
        _loaded = true;
      });
    });
  }

  @override
  void dispose() {
    _q.dispose();
    _name.dispose();
    _desc.dispose();
    super.dispose();
  }

  Gym? get _location => _locations.where((g) => g.id == widget.locationId).firstOrNull;

  /// The machines offered in the equipment step: this location's (all
  /// locations, one per name, when the workout has none).
  List<Machine> get _here {
    final out = <Machine>[];
    final seen = <String>{};
    for (final m in _machines) {
      if (m.deleted) continue;
      if (widget.locationId != null && m.locationId != widget.locationId) continue;
      if (widget.locationId == null && !seen.add(nameKey(m.name))) continue;
      out.add(m);
    }
    return out;
  }

  void _go(FlowStep s) {
    if (s == _step) return;
    _history.add(_step);
    Haptics.play(HapticEvent.sectionChange); // a new section: heavy, rewarding
    setState(() => _step = s);
  }

  void _back() {
    if (_history.isEmpty) {
      Navigator.pop(context);
      return;
    }
    Haptics.play(HapticEvent.sectionChange);
    setState(() => _step = _history.removeLast());
  }

  // ---------------------------------------------------------- search step

  List<LibraryHit> get _hits => searchExerciseLibrary(
    _q.text,
    filters: LibraryFilters(kinds: _kinds, muscleGroups: _groups, locationId: widget.locationId),
    defs: _defs,
    machines: _machines,
    limit: 60,
  );

  /// The settings a preset's usual machine would bring (before it exists).
  static WeightRules _presetRules(MachinePreset p) =>
      WeightRules(stepKg: p.stepKg, minKg: p.minKg, maxKg: p.maxKg, customKg: p.customKg);

  void _pick(LibraryHit h) {
    final m = h.machine;
    final e = h.toExercise(machine: m);
    if (m == null && h.machinePreset != null) e.equipment = h.machinePreset!.name;
    _applyLast(e, widget.suggestions.last(h.name));
    _hit = h;
    _creating = false;
    _localRules = null;
    _startSets(e, m, h.machinePreset);
  }

  /// "Last weights": the latest logged sets of the same exercise.
  static void _applyLast(Exercise e, Exercise? last) {
    if (last == null || last.type != e.type) return;
    if (e.isCardio) {
      e.cardio = last.cardio.copy();
    } else {
      e.setList = [for (final s in last.setList) s.copy()];
    }
  }

  void _startSets(Exercise e, Machine? m, [MachinePreset? preset]) {
    if (e.isStrength && e.setList.every((s) => s.weightKg == null)) {
      final rules = m?.rules ?? (preset == null ? null : _presetRules(preset));
      final k = m?.kind ?? preset?.kind;
      if (rules != null && k != MachineKind.none) {
        final first = weightChoices(rules, maxCount: 1).firstOrNull;
        if (first != null) e.weightKg = first;
      }
    }
    _e = e;
    _link = CardioLink(e.cardio);
    _machine = m;
    _go(FlowStep.sets);
  }

  void _createNew() {
    final q = _q.text.trim();
    _creating = true;
    _hit = null;
    _machine = null;
    _kindOnly = null;
    _muscles = {};
    _type = _kinds.length == 1 && _kinds.first == MachineKind.cardio ? typeCardio : typeStrength;
    _name.text = q.isEmpty ? '' : q[0].toUpperCase() + q.substring(1);
    _go(FlowStep.equipment);
  }

  // ------------------------------------------------------- equipment step

  Future<void> _newMachine() async {
    final m = await showMachineEditor(
      context,
      locationId: widget.locationId,
      locations: _locations.isEmpty ? null : _locations,
      title: _location == null ? 'New equipment' : 'New equipment at ${_location!.title}',
      initial: null,
    );
    if (m == null || !mounted) return;
    setState(() {
      _machines = [..._machines, m];
      _chooseMachine(m);
    });
  }

  Future<void> _editMachine(Machine m) async {
    final r = await showMachineEditor(context, initial: m, locations: _locations.isEmpty ? null : _locations);
    if (r != null && mounted) {
      setState(() {
        _machines = [for (final x in _machines) x.id == r.id ? r : x];
        if (_machine?.id == r.id) _machine = r;
        _localRules = null;
      });
    }
  }

  void _chooseMachine(Machine? m) {
    _machine = m;
    _kindOnly = null;
    if (m != null) {
      _type = m.kind == MachineKind.cardio ? typeCardio : typeStrength;
      if (_muscles.isEmpty) _muscles = {...m.muscles};
    }
  }

  // ------------------------------------------------------------ sets step

  void _toSets() {
    final m = _machine;
    final def = ExerciseDef(
      name: _name.text.trim(),
      type: _type,
      machineId: m?.id,
      muscles: [
        for (final mm in muscles)
          if (_muscles.contains(mm.key)) mm.key,
      ],
      description: _desc.text.trim(),
    );
    final e = def.toExercise(machine: m);
    if (m == null && _kindOnly == MachineKind.none && e.isStrength) e.category = 'bodyweight';
    _applyLast(e, widget.suggestions.last(def.name));
    _pendingDef = def;
    _localRules = null;
    _startSets(e, m);
  }

  ExerciseDef? _pendingDef;

  WeightRules get _rules =>
      _localRules ??
      _machine?.rules ??
      (_hit?.machinePreset == null ? null : _presetRules(_hit!.machinePreset!)) ??
      defaultRulesFor(_machine?.kind ?? _kindOnly ?? _hit?.kind);

  static const _localStepsKg = [1.0, 1.25, 2.0, 2.5, 4.0, 5.0, 10.0];
  static final _localStepsLb = [for (final lb in [1.0, 2.5, 5.0, 10.0, 20.0]) storedKg(lb, WeightUnit.lb)];

  /// The weight step: a machine's is edited in its editor (and saved), a
  /// machine-less exercise cycles through common steps.
  Future<void> _changeStep() async {
    final m = _machine;
    if (m != null) {
      await _editMachine(m);
      return;
    }
    final list = _unit == WeightUnit.kg ? _localStepsKg : _localStepsLb;
    final cur = _rules.stepKg;
    final i = list.indexWhere((s) => (s - cur).abs() < 1e-3);
    setState(() => _localRules = WeightRules(stepKg: list[(i + 1) % list.length]));
  }

  Future<void> _save() async {
    final e = _e;
    if (e == null) return;
    // A preset's usual machine joins this location's list the first time.
    final mp = _hit?.machinePreset;
    if (_hit != null && _hit!.machine == null && mp != null && widget.locationId != null) {
      final m = mp.toMachine(widget.locationId);
      try {
        await MachineDb.instance.save(m);
      } catch (_) {}
      e
        ..machineId = m.id
        ..equipment = m.name;
    }
    final def = _pendingDef;
    if (_creating && def != null) {
      try {
        await ExerciseDefDb.instance.save(def);
      } catch (_) {} // no DB (tests): the exercise still carries def_id
    }
    if (mounted) Navigator.pop(context, e);
  }

  // ------------------------------------------------------------------ UI

  String get _title => switch (_step) {
    FlowStep.search => 'Add exercise',
    FlowStep.equipment => 'Equipment',
    FlowStep.muscles => 'Target muscles',
    FlowStep.name => 'Name it',
    FlowStep.sets => _e?.name.trim().isNotEmpty == true ? _e!.name : 'Sets',
  };

  /// 1..3 while creating (equipment, muscles, name), null otherwise.
  int? get _createIndex => switch (_step) {
    FlowStep.equipment => 1,
    FlowStep.muscles => 2,
    FlowStep.name => 3,
    _ => null,
  };

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final t = Theme.of(context).textTheme;
    final ci = _createIndex;
    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: SizedBox(
        height: MediaQuery.sizeOf(context).height * 0.9,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(4, 0, 16, 4),
              child: Row(
                children: [
                  if (_step != FlowStep.search)
                    IconButton(
                      key: const ValueKey('flow-back'),
                      tooltip: 'Back',
                      icon: const Icon(Icons.arrow_back),
                      onPressed: _back,
                    )
                  else
                    const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(_title, key: const ValueKey('flow-title'), style: t.titleLarge, maxLines: 1, overflow: TextOverflow.ellipsis),
                        if (ci != null)
                          Text('New exercise - step $ci of 3', style: t.bodySmall?.copyWith(color: scheme.onSurfaceVariant))
                        else if (_step == FlowStep.search && _location != null)
                          Text('At ${_location!.title}', style: t.bodySmall?.copyWith(color: scheme.onSurfaceVariant)),
                      ],
                    ),
                  ),
                  if (ci != null) _StepDots(index: ci),
                ],
              ),
            ),
            Expanded(
              child: AnimatedSwitcher(
                duration: const Duration(milliseconds: 220),
                switchInCurve: Curves.easeOutCubic,
                switchOutCurve: Curves.easeInCubic,
                transitionBuilder: (child, a) => FadeTransition(
                  opacity: a,
                  child: SlideTransition(
                    position: Tween(begin: const Offset(0.06, 0), end: Offset.zero).animate(a),
                    child: child,
                  ),
                ),
                child: KeyedSubtree(key: ValueKey(_step), child: _body(context)),
              ),
            ),
            _bottomBar(context),
          ],
        ),
      ),
    );
  }

  Widget _body(BuildContext context) => switch (_step) {
    FlowStep.search => _searchBody(context),
    FlowStep.equipment => _equipmentBody(context),
    FlowStep.muscles => ListView(
      padding: const EdgeInsets.fromLTRB(16, 8, 0, 16),
      children: [
        Padding(
          padding: const EdgeInsets.only(right: 16, bottom: 12),
          child: Text(
            'Pick every muscle it works. Tap a group name to pick the whole group.',
            style: Theme.of(context).textTheme.bodyMedium?.copyWith(color: Theme.of(context).colorScheme.onSurfaceVariant),
          ),
        ),
        MusclePicker(selected: _muscles, sidePadding: 0, onChanged: (s) => setState(() => _muscles = s)),
      ],
    ),
    FlowStep.name => ListView(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
      children: [
        TextField(
          key: const ValueKey('flow-name'),
          controller: _name,
          autofocus: _name.text.isEmpty,
          textCapitalization: TextCapitalization.words,
          decoration: const InputDecoration(labelText: 'Exercise name', hintText: 'Incline chest press', border: OutlineInputBorder()),
          onChanged: (_) => setState(() {}),
        ),
        const SizedBox(height: 12),
        DescriptionField(controller: _desc),
        const SizedBox(height: 16),
        _summaryCard(context),
      ],
    ),
    FlowStep.sets => _setsBody(context),
  };

  Widget _searchBody(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final t = Theme.of(context).textTheme;
    final hits = _hits;
    final q = normalizeText(_q.text);
    final exact = q.isNotEmpty && hits.any((h) => normalizeText(h.name) == q);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
          child: TextField(
            key: const ValueKey('flow-search'),
            controller: _q,
            textInputAction: TextInputAction.search,
            decoration: InputDecoration(
              hintText: 'Search exercise, machine or muscle',
              prefixIcon: const Icon(Icons.search),
              suffixIcon: _q.text.isEmpty
                  ? null
                  : IconButton(
                      tooltip: 'Clear',
                      icon: const Icon(Icons.close),
                      onPressed: () => setState(_q.clear),
                    ),
              filled: true,
              border: OutlineInputBorder(borderRadius: BorderRadius.circular(28), borderSide: BorderSide.none),
            ),
            onChanged: (_) => setState(() {}),
          ),
        ),
        HChips(
          key: const ValueKey('flow-filters'),
          padding: const EdgeInsets.symmetric(horizontal: 16),
          children: [
            for (final k in MachineKind.values)
              FilterChip(
                key: ValueKey('flow-filter-${k.wire}'),
                avatar: Icon(machineKindIcon(k), size: 18),
                label: Text(k.label),
                showCheckmark: false,
                selected: _kinds.contains(k),
                onSelected: (on) => setState(() => on ? _kinds.add(k) : _kinds.remove(k)),
              ),
            for (final g in muscleGroups)
              FilterChip(
                key: ValueKey('flow-filter-${g.key}'),
                label: Text(g.name),
                showCheckmark: false,
                selected: _groups.contains(g.key),
                onSelected: (on) => setState(() => on ? _groups.add(g.key) : _groups.remove(g.key)),
              ),
          ],
        ),
        const SizedBox(height: 4),
        Expanded(
          child: ListView.builder(
            key: const ValueKey('flow-results'),
            padding: const EdgeInsets.only(bottom: 16),
            itemCount: hits.length + (q.isNotEmpty && !exact ? 1 : 0) + (hits.isEmpty ? 1 : 0),
            itemBuilder: (context, i) {
              if (q.isNotEmpty && !exact) {
                if (i == 0) {
                  return ListTile(
                    key: const ValueKey('flow-create-query'),
                    minTileHeight: 64,
                    leading: CircleAvatar(
                      backgroundColor: scheme.primary,
                      child: Icon(Icons.add, color: scheme.onPrimary),
                    ),
                    title: Text('Create "${_q.text.trim()}"'),
                    subtitle: const Text('New exercise: equipment, muscles, name'),
                    onTap: _createNew,
                  );
                }
                i--;
              }
              if (hits.isEmpty) {
                return Padding(
                  padding: const EdgeInsets.all(24),
                  child: Text(
                    _loaded ? 'Nothing matches - create it as a new exercise.' : 'Loading your library...',
                    textAlign: TextAlign.center,
                    style: t.bodyMedium?.copyWith(color: scheme.onSurfaceVariant),
                  ),
                );
              }
              return _hitTile(context, hits[i]);
            },
          ),
        ),
      ],
    );
  }

  Widget _hitTile(BuildContext context, LibraryHit h) {
    final scheme = Theme.of(context).colorScheme;
    final t = Theme.of(context).textTheme;
    final last = widget.suggestions.last(h.name);
    final groups = groupsOf(h.muscles).map(muscleGroupName).join(', ');
    return ListTile(
      key: ValueKey('flow-hit-${h.name}'),
      minTileHeight: 64,
      leading: CircleAvatar(
        backgroundColor: h.isPreset ? scheme.surfaceContainerHighest : scheme.primaryContainer,
        child: Icon(
          h.machine != null ? machineIcon(h.machine!) : machineKindIcon(h.kind),
          color: h.isPreset ? scheme.onSurfaceVariant : scheme.onPrimaryContainer,
        ),
      ),
      title: Text(h.name),
      subtitle: Text(
        [
          if (h.machineName.isNotEmpty) h.machineName,
          if (groups.isNotEmpty) groups,
          if (last != null && !last.isYoga) 'last ${last.isCardio ? last.cardio.details : last.setsText}',
        ].join('  -  '),
        maxLines: 2,
        overflow: TextOverflow.ellipsis,
      ),
      trailing: h.isPreset
          ? (h.machine != null ? Icon(Icons.check_circle_outline, size: 20, color: scheme.primary) : null)
          : Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
              decoration: BoxDecoration(color: scheme.primaryContainer, borderRadius: BorderRadius.circular(8)),
              child: Text('Mine', style: t.labelSmall?.copyWith(color: scheme.onPrimaryContainer)),
            ),
      onTap: () => _pick(h),
    );
  }

  Widget _equipmentBody(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final t = Theme.of(context).textTheme;
    final here = [
      for (final m in _here)
        if ((_type == typeCardio) == (m.kind == MachineKind.cardio)) m,
    ];
    final kinds = _type == typeCardio
        ? const [MachineKind.cardio]
        : const [MachineKind.bodyMachine, MachineKind.freeWeights, MachineKind.none];
    final m = _machine;
    return ListView(
      padding: const EdgeInsets.only(top: 8, bottom: 16),
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: SegmentedButton<String>(
            key: const ValueKey('flow-type'),
            segments: const [
              ButtonSegment(value: typeStrength, icon: Icon(Icons.fitness_center), label: Text('Strength')),
              ButtonSegment(value: typeCardio, icon: Icon(Icons.directions_run), label: Text('Cardio')),
            ],
            selected: {_type},
            onSelectionChanged: (v) => setState(() {
              _type = v.first;
              if (_machine != null && (_machine!.kind == MachineKind.cardio) != (_type == typeCardio)) _machine = null;
              _kindOnly = null;
            }),
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 0),
          child: SectionLabel(_location == null ? 'Your equipment' : 'At ${_location!.title}'),
        ),
        HChips(
          key: const ValueKey('flow-machines'),
          padding: const EdgeInsets.symmetric(horizontal: 16),
          children: [
            for (final x in here)
              ChoiceChip(
                key: ValueKey('flow-machine-${x.id}'),
                avatar: Icon(machineIcon(x), size: 18),
                label: Text(x.title),
                selected: m?.id == x.id,
                onSelected: (_) => setState(() => _chooseMachine(m?.id == x.id ? null : x)),
              ),
            ActionChip(
              key: const ValueKey('flow-new-machine'),
              avatar: Icon(Icons.add, size: 18, color: scheme.primary),
              label: const Text('New equipment'),
              onPressed: _newMachine,
            ),
          ],
        ),
        if (here.isEmpty)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 6, 16, 0),
            child: Text(
              'No ${_type == typeCardio ? 'cardio machines' : 'equipment'} saved here yet - add it once, it stays in this place.',
              style: t.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
            ),
          ),
        const Padding(padding: EdgeInsets.fromLTRB(16, 0, 16, 0), child: SectionLabel('Or just the kind')),
        HChips(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          children: [
            for (final k in kinds)
              ChoiceChip(
                key: ValueKey('flow-kind-${k.wire}'),
                avatar: Icon(machineKindIcon(k), size: 18),
                label: Text(k.label),
                selected: m == null && _kindOnly == k,
                onSelected: (_) => setState(() {
                  _machine = null;
                  _kindOnly = k;
                }),
              ),
          ],
        ),
        if (m != null)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 0),
            child: _MachineCard(machine: m, unit: _unit, onEdit: () => _editMachine(m)),
          ),
      ],
    );
  }

  /// What is being created so far (name step).
  Widget _summaryCard(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final t = Theme.of(context).textTheme;
    final m = _machine;
    return Card(
      margin: EdgeInsets.zero,
      color: scheme.surfaceContainerLow,
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(m != null ? machineIcon(m) : machineKindIcon(_kindOnly ?? MachineKind.none), size: 20, color: scheme.primary),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    m?.title ?? (_kindOnly ?? MachineKind.none).label,
                    style: t.titleSmall?.copyWith(fontWeight: FontWeight.w700),
                  ),
                ),
                Text(_type == typeCardio ? 'Cardio' : 'Strength', style: t.labelMedium?.copyWith(color: scheme.onSurfaceVariant)),
              ],
            ),
            if (_muscles.isNotEmpty) ...[
              const SizedBox(height: 8),
              HChips(
                spacing: 4,
                fade: 16,
                children: [
                  for (final mm in muscles)
                    if (_muscles.contains(mm.key)) TagPill(label: mm.name),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _setsBody(BuildContext context) {
    final e = _e!;
    final scheme = Theme.of(context).colorScheme;
    final t = Theme.of(context).textTheme;
    final m = _machine;
    final last = widget.suggestions.last(e.name);
    final cardioSteps = m?.cardio ?? (m == null && _hit?.machinePreset?.speedStep != null
        ? CardioSteps(speedStep: _hit!.machinePreset!.speedStep!, inclineStep: _hit!.machinePreset!.inclineStep ?? 0.5)
        : null);
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
      children: [
        if (ExerciseTags.has(e)) ExerciseTags(exercise: e, maxMuscles: 6),
        if (e.description.trim().isNotEmpty)
          CollapsibleDescription(e.description, key: const ValueKey('flow-desc')),
        if (m != null && m.settingsNote.trim().isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Row(
              children: [
                Icon(Icons.tune, size: 18, color: scheme.primary),
                const SizedBox(width: 6),
                Expanded(child: Text(m.settingsNote.trim(), key: const ValueKey('flow-settings-note'), style: t.bodyMedium)),
              ],
            ),
          ),
        const SizedBox(height: 8),
        if (e.isCardio)
          CardioForm(
            cardio: e.cardio,
            link: _link,
            activities: widget.suggestions.activities,
            speedStep: cardioSteps?.speedStep ?? 0.5,
            inclineStep: cardioSteps?.inclineStep ?? 0.5,
            onChanged: (a) => setState(() {
              if (a == null) return;
              final n = e.name.trim().toLowerCase();
              if (n.isEmpty || cardioActivities.any((x) => x.toLowerCase() == n)) e.name = a;
            }),
          )
        else ...[
          Row(
            children: [
              ActionChip(
                key: const ValueKey('flow-step'),
                avatar: Icon(Icons.straighten, size: 18, color: scheme.primary),
                label: Text(
                  (_rules.customKg?.isNotEmpty ?? false) ? 'Set weights' : 'Step ${weightText(_rules.stepKg, _unit)}',
                ),
                tooltip: m == null ? 'Change the weight step' : 'Edit ${m.title}: weight step, min, max',
                onPressed: _changeStep,
              ),
              const Spacer(),
              if (last != null && last.isStrength)
                TextButton.icon(
                  key: const ValueKey('flow-same-as-last'),
                  onPressed: () => setState(() => e.setList = [for (final s in last.setList) s.copy()]),
                  icon: const Icon(Icons.history, size: 18),
                  label: const Text('Last time'),
                ),
            ],
          ),
          const SizedBox(height: 8),
          SetBarsEditor(
            key: ValueKey('flow-bars-${_rules.stepKg}-${_rules.minKg}-${_rules.maxKg}-${_rules.customKg?.length}'),
            sets: e.setList,
            rules: _rules,
            unit: _unit,
            onChanged: (l) => setState(() => e.setList = l),
          ),
        ],
      ],
    );
  }

  Widget _bottomBar(BuildContext context) {
    Widget primary(String label, VoidCallback? onTap, {Key? key, IconData icon = Icons.arrow_forward}) => FilledButton.icon(
      key: key,
      style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(56)),
      onPressed: onTap,
      icon: Icon(icon),
      label: Text(label, style: const TextStyle(fontSize: 18), maxLines: 1, overflow: TextOverflow.ellipsis),
    );
    final child = switch (_step) {
      FlowStep.search => FilledButton.tonalIcon(
        key: const ValueKey('flow-create'),
        style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(56)),
        onPressed: _createNew,
        icon: const Icon(Icons.add),
        label: const Text('Create new exercise', style: TextStyle(fontSize: 17)),
      ),
      FlowStep.equipment => primary(
        'Next: muscles',
        _machine != null || _kindOnly != null ? () => _go(FlowStep.muscles) : null,
        key: const ValueKey('flow-next'),
      ),
      FlowStep.muscles => primary(
        _muscles.isEmpty ? 'Skip: name it' : 'Next: name it',
        () => _go(FlowStep.name),
        key: const ValueKey('flow-next'),
      ),
      FlowStep.name => primary('Next: sets', _name.text.trim().isEmpty ? null : _toSets, key: const ValueKey('flow-next')),
      FlowStep.sets => primary(
        _e == null ? 'Add' : 'Add  ${_e!.isCardio ? _e!.cardio.activity : _e!.setsText}',
        _save,
        key: const ValueKey('flow-save'),
        icon: Icons.check,
      ),
    };
    return SafeArea(
      top: false,
      minimum: const EdgeInsets.fromLTRB(16, 8, 16, 12),
      child: child,
    );
  }
}

/// A chosen machine's saved settings (equipment step).
class _MachineCard extends StatelessWidget {
  const _MachineCard({required this.machine, required this.unit, required this.onEdit});
  final Machine machine;
  final WeightUnit unit;
  final VoidCallback onEdit;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final t = Theme.of(context).textTheme;
    final m = machine;
    return DecoratedBox(
      key: const ValueKey('flow-machine-card'),
      decoration: BoxDecoration(color: scheme.secondaryContainer, borderRadius: BorderRadius.circular(16)),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 12, 4, 12),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(machineIcon(m), color: scheme.onSecondaryContainer),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(m.title, style: t.titleMedium?.copyWith(color: scheme.onSecondaryContainer, fontWeight: FontWeight.w700)),
                  Text(machineWeightSummary(m, unit), style: t.bodyMedium?.copyWith(color: scheme.onSecondaryContainer)),
                  if (m.settingsNote.trim().isNotEmpty)
                    Text('My settings: ${m.settingsNote.trim()}', style: t.bodySmall?.copyWith(color: scheme.onSecondaryContainer)),
                  if (m.description.trim().isNotEmpty)
                    Text(m.description.trim(), style: t.bodySmall?.copyWith(color: scheme.onSecondaryContainer.withValues(alpha: 0.8))),
                ],
              ),
            ),
            IconButton(
              key: const ValueKey('flow-edit-machine'),
              tooltip: 'Edit settings',
              icon: Icon(Icons.edit_outlined, color: scheme.onSecondaryContainer),
              onPressed: onEdit,
            ),
          ],
        ),
      ),
    );
  }
}

class _StepDots extends StatelessWidget {
  const _StepDots({required this.index});
  final int index;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        for (var i = 1; i <= 3; i++)
          AnimatedContainer(
            duration: const Duration(milliseconds: 200),
            margin: const EdgeInsets.only(left: 4),
            width: i == index ? 18 : 8,
            height: 8,
            decoration: BoxDecoration(
              color: i <= index ? scheme.primary : scheme.outlineVariant,
              borderRadius: BorderRadius.circular(4),
            ),
          ),
      ],
    );
  }
}
