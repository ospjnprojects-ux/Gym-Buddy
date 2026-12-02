/// MACHINES (ADDENDUM O, UI-A item 2): the equipment library per location.
/// More -> Machines (and from each location): search, kind / body-part
/// filters, create / edit, presets picker, 'Copy to another location',
/// delete = hold-drag to the bin at the top with Undo. Weights are typed and
/// shown in the user's unit (storage stays kg).
library;

import 'package:flutter/material.dart';

import 'drag_delete.dart';
import 'exercise_library.dart' show searchMachines, MachineHit;
import 'gym.dart';
import 'h_chips.dart';
import 'machine.dart';
import 'machine_ui.dart';
import 'muscles.dart';
import 'nfc_store.dart' show NfcTagDb, nfcKindMachine;
import 'nfc_ui.dart';
import 'presets/icon_keys.dart';
import 'presets/machine_presets.dart';
import 'set_bars.dart' show WeightRules;
import 'units.dart';
import 'workout_widgets.dart' show snack;

/// Loads the locations (Home first) without throwing (no DB = empty).
Future<List<Gym>> loadLocations() async {
  try {
    await GymDb.instance.ensureHome();
  } catch (_) {}
  try {
    final l = await GymDb.instance.all();
    l.sort((a, b) {
      if (a.isHome != b.isHome) return a.isHome ? -1 : 1;
      return a.title.toLowerCase().compareTo(b.title.toLowerCase());
    });
    return l;
  } catch (_) {
    return [];
  }
}

// ------------------------------------------------------------ the editor

/// Add ([initial] null) or edit a machine. [preset] prefills a new one;
/// [locationId] places a new one (null = not placed). [locations] (test hook)
/// replaces the DB list for the location chips. Saves to MachineDb and
/// returns the machine; null when dismissed.
Future<Machine?> showMachineEditor(
  BuildContext context, {
  Machine? initial,
  MachinePreset? preset,
  String? locationId,
  List<Gym>? locations,
  String? title,
  Future<int> Function()? tagCount,
}) => showModalBottomSheet<Machine>(
  context: context,
  isScrollControlled: true,
  showDragHandle: true,
  useSafeArea: true,
  builder: (_) => MachineEditor(
    initial: initial,
    preset: preset,
    locationId: locationId,
    locations: locations,
    title: title,
    tagCount: tagCount,
  ),
);

class MachineEditor extends StatefulWidget {
  const MachineEditor({
    super.key,
    this.initial,
    this.preset,
    this.locationId,
    this.locations,
    this.title,
    this.tagCount,
  });
  final Machine? initial;
  final MachinePreset? preset;
  final String? locationId;
  final List<Gym>? locations;
  final String? title;

  /// Test hook: how many NFC tags open this machine.
  final Future<int> Function()? tagCount;

  @override
  State<MachineEditor> createState() => _MachineEditorState();
}

class _MachineEditorState extends State<MachineEditor> {
  late final Machine _m =
      widget.initial ?? widget.preset?.toMachine(widget.locationId) ?? Machine(locationId: widget.locationId);
  final WeightUnit _unit = UnitSetting.unit.value;

  late final _name = TextEditingController(text: _m.name);
  late final _desc = TextEditingController(text: _m.description);
  late final _note = TextEditingController(text: _m.settingsNote);
  late final _step = TextEditingController(text: weightNumber(_m.weight.stepKg, _unit));
  late final _min = TextEditingController(text: _m.weight.minKg == null ? '' : weightNumber(_m.weight.minKg!, _unit));
  late final _max = TextEditingController(text: _m.weight.maxKg == null ? '' : weightNumber(_m.weight.maxKg!, _unit));
  late final _custom = TextEditingController(
    text: _m.weight.customKg == null ? '' : _m.weight.customKg!.map((k) => weightNumber(k, _unit)).join(', '),
  );
  late final _speed = TextEditingController(text: trimNumber((_m.cardio ?? CardioSteps()).speedStep));
  late final _incline = TextEditingController(text: trimNumber((_m.cardio ?? CardioSteps()).inclineStep));

  late MachineKind _kind = _m.kind;
  late WeightType _type = _m.weight.type;
  late Set<String> _muscles = {..._m.muscles};
  late String _icon = _m.icon;
  late String? _loc = _m.locationId;
  List<Gym> _locations = const [];

  bool get _isNew => widget.initial == null;
  bool get _weighted => _kind == MachineKind.bodyMachine || _kind == MachineKind.freeWeights;

  @override
  void initState() {
    super.initState();
    if (widget.locations != null) {
      _locations = widget.locations!;
    } else {
      loadLocations().then((l) {
        if (mounted) setState(() => _locations = l);
      });
    }
  }

  @override
  void dispose() {
    for (final c in [_name, _desc, _note, _step, _min, _max, _custom, _speed, _incline]) {
      c.dispose();
    }
    super.dispose();
  }

  double? _kg(TextEditingController c) => c.text.trim().isEmpty ? null : parseWeightKg(c.text, _unit);

  /// Typed custom weights in kg (sorted, unique); null = none; [] = invalid.
  List<double>? get _customKg {
    final t = _custom.text.trim();
    if (t.isEmpty) return null;
    final out = <double>[];
    // Spaces / semicolons separate; without them, several commas do ("5,9,14");
    // a single comma is a decimal comma ("2,5").
    final parts = t.contains(RegExp(r'[\s;]'))
        ? t.split(RegExp(r'[\s;]+')).map((p) => p.replaceAll(RegExp(r',$'), ''))
        : ','.allMatches(t).length > 1
        ? t.split(',')
        : [t];
    for (final part in parts) {
      if (part.trim().isEmpty) continue;
      final v = parseWeightKg(part, _unit);
      if (v == null || v <= 0) return const [];
      out.add(v);
    }
    return cleanCustomList(out) ?? const [];
  }

  /// Plain-language problem with the typed numbers, or null when fine.
  String? get _problem {
    if (_name.text.trim().isEmpty) return 'Give it a name';
    if (_weighted) {
      final s = _kg(_step);
      if (s == null || s <= 0) return 'The step must be a weight above 0';
      if (_min.text.trim().isNotEmpty && _kg(_min) == null) return 'Min is not a number';
      if (_max.text.trim().isNotEmpty && _kg(_max) == null) return 'Max is not a number';
      final lo = _kg(_min), hi = _kg(_max);
      if (lo != null && hi != null && hi < lo) return 'Max is below min';
      final c = _customKg;
      if (c != null && c.isEmpty) return 'Set weights: numbers separated by spaces';
    }
    if (_kind == MachineKind.cardio) {
      final sp = double.tryParse(_speed.text.replaceAll(',', '.').trim());
      final inc = double.tryParse(_incline.text.replaceAll(',', '.').trim());
      if (sp == null || sp <= 0 || inc == null || inc <= 0) return 'Speed and incline steps must be above 0';
    }
    return null;
  }

  WeightRules get _previewRules => WeightRules(
    stepKg: (_kg(_step) ?? 0) > 0 ? _kg(_step)! : defaultStepKg,
    minKg: _kg(_min),
    maxKg: _kg(_max),
    customKg: (_customKg?.isEmpty ?? true) ? null : _customKg,
  );

  void _setKind(MachineKind k) => setState(() {
    final wasDefaultType = _type == Machine.defaultWeightType(_kind);
    _kind = k;
    if (wasDefaultType) _type = Machine.defaultWeightType(k);
    if (k == MachineKind.cardio && _muscles.isEmpty) _muscles = {'cardio'};
  });

  Future<void> _save() async {
    if (_problem != null) return;
    final m = _m
      ..name = _name.text.trim()
      ..kind = _kind
      ..description = _desc.text.trim()
      ..settingsNote = _note.text.trim()
      ..muscles = [
        for (final mm in muscles)
          if (_muscles.contains(mm.key)) mm.key,
        for (final k in _muscles)
          if (!isKnownMuscle(k)) k,
      ]
      ..icon = _icon
      ..locationId = _loc;
    if (_weighted) {
      final c = _customKg;
      m.weight = MachineWeight(
        stepKg: cleanStep(_kg(_step)),
        minKg: _kg(_min),
        maxKg: _kg(_max),
        type: _type,
        customKg: c == null || c.isEmpty ? null : c,
      );
    }
    if (_kind == MachineKind.cardio) {
      m.cardio = CardioSteps(
        speedStep: cleanStep(double.tryParse(_speed.text.replaceAll(',', '.').trim()), 0.1),
        inclineStep: cleanStep(double.tryParse(_incline.text.replaceAll(',', '.').trim()), 0.5),
      );
    }
    try {
      await MachineDb.instance.save(m);
    } catch (_) {
      m.touch(); // no DB (tests): still returned to the caller
    }
    if (mounted) Navigator.pop(context, m);
  }

  Future<void> _copy() async {
    final others = [
      for (final g in _locations)
        if (g.id != _m.locationId) g,
    ];
    final to = await showModalBottomSheet<Gym>(
      context: context,
      showDragHandle: true,
      useSafeArea: true,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
              child: Text('Copy "${_m.title}" to', style: Theme.of(ctx).textTheme.titleLarge),
            ),
            if (others.isEmpty)
              const Padding(
                padding: EdgeInsets.all(24),
                child: Text('No other location yet.', textAlign: TextAlign.center),
              ),
            for (final g in others)
              ListTile(
                key: ValueKey('copy-to-${g.id}'),
                minTileHeight: 56,
                leading: Icon(locationIcon(g)),
                title: Text(g.title),
                onTap: () => Navigator.pop(ctx, g),
              ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
    if (to == null || !mounted) return;
    try {
      await MachineDb.instance.copyToLocation(_m, to.id);
    } catch (_) {}
    if (mounted) snack(context, 'Copied to ${to.title} - its settings can differ there');
  }

  Widget _num(String label, TextEditingController c, {Key? key, String? suffix}) => Expanded(
    child: TextField(
      key: key,
      controller: c,
      keyboardType: const TextInputType.numberWithOptions(decimal: true),
      textAlign: TextAlign.center,
      decoration: InputDecoration(
        labelText: label,
        suffixText: suffix,
        border: const OutlineInputBorder(),
        isDense: true,
      ),
      onChanged: (_) => setState(() {}),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final scheme = Theme.of(context).colorScheme;
    final u = unitLabel(_unit);
    final problem = _problem;
    final loc = _locations.where((g) => g.id == _loc).firstOrNull;
    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Flexible(
            child: SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      CircleAvatar(
                        radius: 22,
                        backgroundColor: scheme.primaryContainer,
                        child: Icon(
                          isKnownIconKey(_icon) ? iconFor(_icon) : machineKindIcon(_kind),
                          color: scheme.onPrimaryContainer,
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Text(widget.title ?? (_isNew ? 'New equipment' : 'Edit equipment'), style: t.titleLarge),
                      ),
                    ],
                  ),
                  const SizedBox(height: 16),
                  TextField(
                    key: const ValueKey('machine-name'),
                    controller: _name,
                    textCapitalization: TextCapitalization.words,
                    decoration: const InputDecoration(
                      labelText: 'Name',
                      hintText: 'Chest press',
                      border: OutlineInputBorder(),
                    ),
                    onChanged: (_) => setState(() {}),
                  ),
                  const SectionLabel('Kind'),
                  HChips(
                    children: [
                      for (final k in MachineKind.values)
                        ChoiceChip(
                          key: ValueKey('machine-kind-${k.wire}'),
                          avatar: Icon(machineKindIcon(k), size: 18),
                          label: Text(k.label),
                          selected: _kind == k,
                          onSelected: (_) => _setKind(k),
                        ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    key: const ValueKey('machine-desc'),
                    controller: _desc,
                    minLines: 1,
                    maxLines: 3,
                    textCapitalization: TextCapitalization.sentences,
                    decoration: const InputDecoration(
                      labelText: 'What it does',
                      hintText: 'Seated press forward for the chest',
                      prefixIcon: Icon(Icons.info_outline),
                      border: OutlineInputBorder(),
                    ),
                  ),
                  const SectionLabel('Muscles it works'),
                  MusclePicker(selected: _muscles, onChanged: (s) => setState(() => _muscles = s)),
                  if (_weighted) ...[
                    SectionLabel('Weights ($u)'),
                    HChips(
                      children: [
                        for (final w in WeightType.values)
                          ChoiceChip(
                            key: ValueKey('machine-type-${w.wire}'),
                            label: Text(w.label),
                            selected: _type == w,
                            onSelected: (_) => setState(() => _type = w),
                          ),
                      ],
                    ),
                    const SizedBox(height: 12),
                    Row(
                      children: [
                        _num('Step', _step, key: const ValueKey('machine-step'), suffix: u),
                        const SizedBox(width: 8),
                        _num('Min', _min, key: const ValueKey('machine-min'), suffix: u),
                        const SizedBox(width: 8),
                        _num('Max', _max, key: const ValueKey('machine-max'), suffix: u),
                      ],
                    ),
                    const SizedBox(height: 12),
                    TextField(
                      key: const ValueKey('machine-custom'),
                      controller: _custom,
                      keyboardType: TextInputType.text,
                      decoration: InputDecoration(
                        labelText: 'Uneven stack? List its weights (optional)',
                        hintText: _unit == WeightUnit.kg ? '5 9 14 18 23' : '10 20 30 40',
                        suffixText: u,
                        border: const OutlineInputBorder(),
                      ),
                      onChanged: (_) => setState(() {}),
                    ),
                    if (problem == null)
                      Padding(
                        padding: const EdgeInsets.fromLTRB(4, 6, 4, 0),
                        child: Text(
                          'Set bars step through ${weightChoicesPreview(_previewRules, _unit)}',
                          key: const ValueKey('machine-steps-preview'),
                          style: t.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
                        ),
                      ),
                  ],
                  if (_kind == MachineKind.cardio) ...[
                    const SectionLabel('Steps'),
                    Row(
                      children: [
                        _num('Speed step', _speed, key: const ValueKey('machine-speed-step'), suffix: 'km/h'),
                        const SizedBox(width: 8),
                        _num('Incline step', _incline, key: const ValueKey('machine-incline-step'), suffix: '%'),
                      ],
                    ),
                  ],
                  const SizedBox(height: 16),
                  TextField(
                    key: const ValueKey('machine-note'),
                    controller: _note,
                    minLines: 1,
                    maxLines: 3,
                    textCapitalization: TextCapitalization.sentences,
                    decoration: const InputDecoration(
                      labelText: 'My settings (optional)',
                      hintText: 'Seat 4, back pad 2, wide handles',
                      prefixIcon: Icon(Icons.tune),
                      border: OutlineInputBorder(),
                    ),
                  ),
                  const SectionLabel('Icon'),
                  HChips(
                    spacing: 6,
                    children: [
                      for (final k in machineIconKeys)
                        _IconChoice(
                          key: ValueKey('machine-icon-$k'),
                          icon: iconFor(k),
                          selected: _icon == k,
                          onTap: () => setState(() => _icon = k),
                        ),
                    ],
                  ),
                  if (_locations.isNotEmpty) ...[
                    const SectionLabel('Location'),
                    HChips(
                      children: [
                        for (final g in _locations)
                          ChoiceChip(
                            key: ValueKey('machine-loc-${g.id}'),
                            avatar: Icon(locationIcon(g), size: 18),
                            label: Text(g.title),
                            selected: _loc == g.id,
                            onSelected: (_) => setState(() => _loc = g.id),
                          ),
                        if (_loc == null || loc == null)
                          ChoiceChip(
                            key: const ValueKey('machine-loc-none'),
                            label: const Text('Not placed'),
                            selected: _loc == null,
                            onSelected: (_) => setState(() => _loc = null),
                          ),
                      ],
                    ),
                  ],
                  if (!_isNew) ...[const SectionLabel('NFC tag'), _NfcRow(machine: _m, count: widget.tagCount)],
                  if (!_isNew)
                    Padding(
                      padding: const EdgeInsets.only(top: 12),
                      child: OutlinedButton.icon(
                        key: const ValueKey('machine-copy'),
                        style: OutlinedButton.styleFrom(minimumSize: const Size.fromHeight(48)),
                        onPressed: _copy,
                        icon: const Icon(Icons.copy_all_outlined),
                        label: const Text('Copy to another location'),
                      ),
                    ),
                ],
              ),
            ),
          ),
          // Thumb zone: the one primary action, always visible.
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (problem != null)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 6),
                    child: Text(
                      problem,
                      key: const ValueKey('machine-problem'),
                      textAlign: TextAlign.center,
                      style: t.bodySmall?.copyWith(
                        color: _name.text.trim().isEmpty ? scheme.onSurfaceVariant : scheme.error,
                      ),
                    ),
                  ),
                FilledButton.icon(
                  key: const ValueKey('machine-save'),
                  style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(56)),
                  onPressed: problem == null ? _save : null,
                  icon: const Icon(Icons.check),
                  label: Text(_isNew ? 'Save equipment' : 'Save changes', style: const TextStyle(fontSize: 18)),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// The machine editor's NFC row: how many stickers open this machine, and
/// 'Pair NFC tag'.
class _NfcRow extends StatefulWidget {
  const _NfcRow({required this.machine, this.count});
  final Machine machine;
  final Future<int> Function()? count;

  @override
  State<_NfcRow> createState() => _NfcRowState();
}

class _NfcRowState extends State<_NfcRow> {
  int _n = 0;

  @override
  void initState() {
    super.initState();
    NfcTagDb.instance.changes.addListener(_load);
    _load();
  }

  @override
  void dispose() {
    NfcTagDb.instance.changes.removeListener(_load);
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final c = widget.count;
      final n = c != null ? await c() : await NfcTagDb.instance.countFor(nfcKindMachine, widget.machine.id);
      if (mounted) setState(() => _n = n);
    } catch (_) {} // no DB (tests)
  }

  Future<void> _pair() async {
    await showPairTagSheet(
      context,
      kind: nfcKindMachine,
      targetId: widget.machine.id,
      targetName: widget.machine.title,
    );
    await _load();
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final t = Theme.of(context).textTheme;
    return Container(
      key: const ValueKey('machine-nfc'),
      padding: const EdgeInsets.fromLTRB(12, 10, 10, 10),
      decoration: BoxDecoration(color: scheme.surfaceContainerLow, borderRadius: BorderRadius.circular(16)),
      child: Row(
        children: [
          CircleAvatar(
            radius: 20,
            backgroundColor: _n > 0 ? scheme.primaryContainer : scheme.surfaceContainerHighest,
            child: Icon(Icons.nfc, color: _n > 0 ? scheme.onPrimaryContainer : scheme.onSurfaceVariant),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  _n == 0 ? 'No tag yet' : '${tagCountLabel(_n)} paired',
                  style: t.titleSmall?.copyWith(fontWeight: FontWeight.w700),
                ),
                Text(
                  'Tap its sticker to open this machine',
                  style: t.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          FilledButton.tonalIcon(
            key: const ValueKey('machine-pair-nfc'),
            style: FilledButton.styleFrom(
              minimumSize: const Size(48, 48),
              padding: const EdgeInsets.symmetric(horizontal: 14),
            ),
            onPressed: _pair,
            icon: const Icon(Icons.nfc, size: 18),
            label: Text(_n == 0 ? 'Pair NFC tag' : 'Pair another'),
          ),
        ],
      ),
    );
  }
}

class _IconChoice extends StatelessWidget {
  const _IconChoice({super.key, required this.icon, required this.selected, required this.onTap});
  final IconData icon;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Semantics(
      selected: selected,
      button: true,
      child: InkResponse(
        radius: 26,
        onTap: onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 160),
          width: 46,
          height: 46,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: selected ? scheme.primary : scheme.surfaceContainerHighest,
          ),
          child: Icon(icon, color: selected ? scheme.onPrimary : scheme.onSurfaceVariant),
        ),
      ),
    );
  }
}

// --------------------------------------------------------- presets picker

/// Built-in machines by kind / body part with a search box. Pops the preset.
Future<MachinePreset?> showMachinePresetPicker(BuildContext context, {MachineKind? kind}) =>
    showModalBottomSheet<MachinePreset>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      useSafeArea: true,
      builder: (_) => MachinePresetPicker(kind: kind),
    );

class MachinePresetPicker extends StatefulWidget {
  const MachinePresetPicker({super.key, this.kind});
  final MachineKind? kind;

  @override
  State<MachinePresetPicker> createState() => _MachinePresetPickerState();
}

class _MachinePresetPickerState extends State<MachinePresetPicker> {
  final _q = TextEditingController();
  late MachineKind? _kind = widget.kind;
  String? _group;

  @override
  void dispose() {
    _q.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final scheme = Theme.of(context).colorScheme;
    final hits = searchMachines(_q.text, kind: _kind, muscleGroup: _group, limit: 0);
    return SizedBox(
      height: MediaQuery.sizeOf(context).height * 0.88,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text('Equipment presets', style: t.titleLarge),
                const SizedBox(height: 12),
                _SearchBox(
                  controller: _q,
                  hint: 'Search machines',
                  fieldKey: const ValueKey('machine-preset-search'),
                  onChanged: () => setState(() {}),
                ),
              ],
            ),
          ),
          HChips(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            children: [
              for (final k in MachineKind.values)
                FilterChip(
                  key: ValueKey('preset-kind-${k.wire}'),
                  avatar: Icon(machineKindIcon(k), size: 18),
                  label: Text(k.label),
                  selected: _kind == k,
                  showCheckmark: false,
                  onSelected: (on) => setState(() => _kind = on ? k : null),
                ),
            ],
          ),
          const SizedBox(height: 6),
          HChips(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            children: [
              for (final g in muscleGroups)
                FilterChip(
                  key: ValueKey('preset-group-${g.key}'),
                  label: Text(g.name),
                  selected: _group == g.key,
                  showCheckmark: false,
                  onSelected: (on) => setState(() => _group = on ? g.key : null),
                ),
            ],
          ),
          const SizedBox(height: 4),
          Expanded(
            child: hits.isEmpty
                ? Center(
                    child: Text('No preset matches', style: t.bodyMedium?.copyWith(color: scheme.onSurfaceVariant)),
                  )
                : ListView.builder(
                    padding: const EdgeInsets.only(bottom: 24),
                    itemCount: hits.length,
                    itemBuilder: (_, i) {
                      final p = hits[i].preset!;
                      return ListTile(
                        key: ValueKey('machine-preset-${p.key}'),
                        minTileHeight: 64,
                        leading: CircleAvatar(
                          backgroundColor: scheme.secondaryContainer,
                          child: Icon(iconFor(p.icon), color: scheme.onSecondaryContainer),
                        ),
                        title: Text(p.name),
                        subtitle: Text(
                          [
                            p.kind.label,
                            p.groups.map(muscleGroupName).join(', '),
                            p.description,
                          ].where((s) => s.isNotEmpty).join('  -  '),
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                        ),
                        onTap: () => Navigator.pop(context, p),
                      );
                    },
                  ),
          ),
        ],
      ),
    );
  }
}

/// Rounded filled search field used by the library screens.
class _SearchBox extends StatelessWidget {
  const _SearchBox({required this.controller, required this.hint, required this.onChanged, this.fieldKey});
  final TextEditingController controller;
  final String hint;
  final VoidCallback onChanged;
  final Key? fieldKey;

  @override
  Widget build(BuildContext context) => TextField(
    key: fieldKey,
    controller: controller,
    decoration: InputDecoration(
      hintText: hint,
      prefixIcon: const Icon(Icons.search),
      suffixIcon: controller.text.isEmpty
          ? null
          : IconButton(
              tooltip: 'Clear',
              icon: const Icon(Icons.close),
              onPressed: () {
                controller.clear();
                onChanged();
              },
            ),
      filled: true,
      border: OutlineInputBorder(borderRadius: BorderRadius.circular(28), borderSide: BorderSide.none),
    ),
    onChanged: (_) => onChanged(),
  );
}

// -------------------------------------------------------------- the screen

/// What the machines screen shows (test hook).
typedef MachinesData = ({List<Machine> machines, List<Gym> locations});

class MachinesScreen extends StatefulWidget {
  const MachinesScreen({super.key, this.locationId, this.loader, this.tagCounts});

  /// Start filtered to this location (null = all locations).
  final String? locationId;
  final Future<MachinesData> Function()? loader;

  /// Test hook: NFC tags per machine id.
  final Future<Map<String, int>> Function()? tagCounts;

  @override
  State<MachinesScreen> createState() => _MachinesScreenState();
}

class _MachinesScreenState extends State<MachinesScreen> {
  List<Machine>? _machines;
  List<Gym> _locations = const [];
  Map<String, int> _tags = const {};
  late String? _loc = widget.locationId;
  MachineKind? _kind;
  String? _group;
  final _q = TextEditingController();

  @override
  void initState() {
    super.initState();
    MachineDb.instance.changes.addListener(_load);
    NfcTagDb.instance.changes.addListener(_loadTags);
    _load();
    _loadTags();
  }

  @override
  void dispose() {
    MachineDb.instance.changes.removeListener(_load);
    NfcTagDb.instance.changes.removeListener(_loadTags);
    _q.dispose();
    super.dispose();
  }

  Future<void> _loadTags() async {
    try {
      final c = await (widget.tagCounts ?? NfcTagDb.instance.machineCounts)();
      if (mounted) setState(() => _tags = c);
    } catch (_) {} // no DB (tests)
  }

  Future<void> _pair(Machine m) async {
    await showPairTagSheet(context, kind: nfcKindMachine, targetId: m.id, targetName: m.title);
    await _loadTags();
  }

  Future<void> _load() async {
    MachinesData d;
    if (widget.loader != null) {
      d = await widget.loader!();
    } else {
      var ms = <Machine>[];
      try {
        ms = await MachineDb.instance.all();
      } catch (_) {}
      d = (machines: ms, locations: await loadLocations());
    }
    if (mounted) {
      setState(() {
        _machines = d.machines;
        _locations = d.locations;
      });
    }
  }

  Gym? _locOf(String? id) => _locations.where((g) => g.id == id).firstOrNull;

  Future<void> _binned(Machine m) async {
    try {
      await MachineDb.instance.softDelete(m);
    } catch (_) {
      setState(() => _machines?.remove(m));
    }
    if (!mounted) return;
    snack(
      context,
      'Deleted ${m.title}',
      action: SnackBarAction(
        label: 'UNDO',
        onPressed: () async {
          m.deleted = false;
          try {
            await MachineDb.instance.save(m);
          } catch (_) {
            if (mounted) setState(() => _machines?.add(m));
          }
        },
      ),
    );
  }

  Future<void> _edit(Machine m) async {
    final r = await showMachineEditor(context, initial: m, locations: _locations);
    if (r != null && widget.loader != null && mounted) setState(() {});
  }

  /// New machines go to the filtered location, else Home.
  String? get _newLoc => _loc ?? _locations.where((g) => g.isHome).firstOrNull?.id;

  Future<void> _add() async {
    final m = await showMachineEditor(context, locationId: _newLoc, locations: _locations);
    if (m != null && widget.loader != null && mounted) setState(() => _machines?.add(m));
  }

  Future<void> _fromPreset() async {
    final p = await showMachinePresetPicker(context, kind: _kind);
    if (p == null || !mounted) return;
    final m = await showMachineEditor(context, preset: p, locationId: _newLoc, locations: _locations);
    if (m != null && widget.loader != null && mounted) setState(() => _machines?.add(m));
  }

  Widget _card(Machine m) {
    final scheme = Theme.of(context).colorScheme;
    final t = Theme.of(context).textTheme;
    final unit = UnitSetting.unit.value;
    final tags = _tags[m.id] ?? 0;
    return DeleteDraggable(
      key: ValueKey('machine-${m.id}'),
      intent: DeleteIntent(m.title, () => _binned(m)),
      isCard: true,
      child: Card(
        margin: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
        child: InkWell(
          borderRadius: BorderRadius.circular(12),
          onTap: () => _edit(m),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(12, 12, 8, 12),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                CircleAvatar(
                  radius: 22,
                  backgroundColor: scheme.primaryContainer,
                  child: Icon(machineIcon(m), color: scheme.onPrimaryContainer),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(m.title, style: t.titleMedium?.copyWith(fontWeight: FontWeight.w600)),
                      Text(
                        machineWeightSummary(m, unit),
                        style: t.bodySmall?.copyWith(color: scheme.primary, fontWeight: FontWeight.w600),
                      ),
                      if (m.settingsNote.trim().isNotEmpty)
                        Text(
                          m.settingsNote.trim(),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: t.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
                        ),
                      if (m.muscles.isNotEmpty || tags > 0)
                        Padding(
                          padding: const EdgeInsets.only(top: 6),
                          child: HChips(
                            spacing: 4,
                            fade: 16,
                            children: [
                              if (tags > 0) NfcTagCountPill(key: ValueKey('machine-tags-${m.id}'), count: tags),
                              for (final k in m.muscles) TagPill(label: muscleName(k)),
                            ],
                          ),
                        ),
                    ],
                  ),
                ),
                IconButton(
                  key: ValueKey('machine-pair-${m.id}'),
                  tooltip: 'Pair NFC tag',
                  color: tags > 0 ? scheme.primary : scheme.onSurfaceVariant,
                  icon: const Icon(Icons.nfc),
                  onPressed: () => _pair(m),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final scheme = Theme.of(context).colorScheme;
    final all = _machines;
    final pool = [
      for (final m in all ?? const <Machine>[])
        if (_loc == null || m.locationId == _loc) m,
    ];
    final hits = searchMachines(
      _q.text,
      machines: pool,
      kind: _kind,
      muscleGroup: _group,
      includePresets: false,
      limit: 0,
    );
    final shown = [for (final MachineHit h in hits) h.machine!];
    final fixed = widget.locationId != null ? _locOf(widget.locationId) : null;

    // Group by location when showing every location.
    final sections = <(String, List<Machine>)>[];
    if (_loc == null) {
      final ids = <String?>[for (final g in _locations) g.id, null];
      for (final id in ids) {
        final l = [
          for (final m in shown)
            if (m.locationId == id || (id == null && _locOf(m.locationId) == null)) m,
        ];
        if (l.isNotEmpty) sections.add((id == null ? 'Not placed' : _locOf(id)!.title, l));
      }
    } else {
      sections.add(('', shown));
    }

    return NfcForeground(
      child: DustbinScope(
        child: Scaffold(
          appBar: AppBar(title: Text(fixed == null ? 'Machines' : 'Machines - ${fixed.title}')),
          body: all == null
              ? const Center(child: CircularProgressIndicator())
              : ListView(
                  key: const ValueKey('machines-list'),
                  padding: const EdgeInsets.only(bottom: 24),
                  children: [
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
                      child: _SearchBox(
                        controller: _q,
                        hint: 'Search equipment or muscles',
                        fieldKey: const ValueKey('machines-search'),
                        onChanged: () => setState(() {}),
                      ),
                    ),
                    if (_locations.length > 1)
                      HChips(
                        padding: const EdgeInsets.symmetric(horizontal: 16),
                        children: [
                          ChoiceChip(
                            key: const ValueKey('machines-loc-all'),
                            label: const Text('All locations'),
                            selected: _loc == null,
                            onSelected: (_) => setState(() => _loc = null),
                          ),
                          for (final g in _locations)
                            ChoiceChip(
                              key: ValueKey('machines-loc-${g.id}'),
                              avatar: Icon(locationIcon(g), size: 18),
                              label: Text(g.title),
                              selected: _loc == g.id,
                              onSelected: (_) => setState(() => _loc = g.id),
                            ),
                        ],
                      ),
                    const SizedBox(height: 6),
                    HChips(
                      padding: const EdgeInsets.symmetric(horizontal: 16),
                      children: [
                        for (final k in MachineKind.values)
                          FilterChip(
                            key: ValueKey('machines-kind-${k.wire}'),
                            avatar: Icon(machineKindIcon(k), size: 18),
                            label: Text(k.label),
                            showCheckmark: false,
                            selected: _kind == k,
                            onSelected: (on) => setState(() => _kind = on ? k : null),
                          ),
                        for (final g in muscleGroups)
                          FilterChip(
                            key: ValueKey('machines-group-${g.key}'),
                            label: Text(g.name),
                            showCheckmark: false,
                            selected: _group == g.key,
                            onSelected: (on) => setState(() => _group = on ? g.key : null),
                          ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    if (shown.isEmpty)
                      Padding(
                        padding: const EdgeInsets.fromLTRB(32, 32, 32, 8),
                        child: Column(
                          children: [
                            Icon(Icons.precision_manufacturing_outlined, size: 56, color: scheme.outline),
                            const SizedBox(height: 12),
                            Text(
                              pool.isEmpty ? 'No equipment here yet' : 'Nothing matches',
                              style: t.titleMedium,
                              textAlign: TextAlign.center,
                            ),
                            const SizedBox(height: 4),
                            Text(
                              pool.isEmpty
                                  ? 'Add the machines you use, or pick them from the presets. '
                                        'Adding an exercise in a workout also adds its equipment here.'
                                  : 'Try another word or clear the filters.',
                              style: t.bodyMedium?.copyWith(color: scheme.onSurfaceVariant),
                              textAlign: TextAlign.center,
                            ),
                          ],
                        ),
                      ),
                    for (final (title, list) in sections) ...[
                      if (title.isNotEmpty)
                        Padding(
                          padding: const EdgeInsets.fromLTRB(20, 12, 20, 4),
                          child: Text(
                            title,
                            style: t.titleSmall?.copyWith(color: scheme.primary, fontWeight: FontWeight.w700),
                          ),
                        ),
                      for (final m in list) _card(m),
                    ],
                    if (shown.isNotEmpty)
                      Padding(
                        padding: const EdgeInsets.all(16),
                        child: Text(
                          'Long-press a machine and drag it to the bin at the top to delete.',
                          textAlign: TextAlign.center,
                          style: t.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
                        ),
                      ),
                  ],
                ),
          bottomNavigationBar: SafeArea(
            minimum: const EdgeInsets.fromLTRB(16, 8, 16, 12),
            child: Row(
              children: [
                Expanded(
                  flex: 2,
                  child: FilledButton.tonalIcon(
                    key: const ValueKey('machines-presets'),
                    style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(56)),
                    onPressed: _fromPreset,
                    icon: const Icon(Icons.list_alt),
                    label: const Text('Presets', maxLines: 1, style: TextStyle(fontSize: 17)),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  flex: 3,
                  // (Presets keeps two fifths so its label never wraps.)
                  child: FilledButton.icon(
                    key: const ValueKey('machines-add'),
                    style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(56)),
                    onPressed: _add,
                    icon: const Icon(Icons.add),
                    label: const Text('Add equipment', style: TextStyle(fontSize: 17)),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
