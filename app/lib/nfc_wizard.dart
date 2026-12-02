/// THE PAIRING WIZARD (ADDENDUM T, UI item 2): Locations -> a gym / Home ->
/// 'Pair all machines'. The overview lists the location's machines with
/// their paired state; 'Next unpaired' walks through them: the machine name
/// big, waiting for a sticker, saved and on to the next one by itself.
/// Skip / Back / Finish; 'x of n' shows where you are.
library;

import 'dart:async';

import 'package:flutter/material.dart';

import 'gym.dart';
import 'haptics.dart';
import 'machine.dart';
import 'machine_ui.dart';
import 'nfc_service.dart';
import 'nfc_store.dart';
import 'nfc_ui.dart';
import 'theme.dart';
import 'workout_widgets.dart' show snack;

/// How long the "Paired" state shows before the next machine.
const wizardAdvanceDelay = Duration(milliseconds: 900);

enum WizardPhase { waiting, saving, ask, saved, already, off, missing }

class PairingWizardScreen extends StatefulWidget {
  const PairingWizardScreen({super.key, required this.location, this.loader, this.counts});
  final Gym location;

  /// Test hooks: the location's machines, the tag counts.
  final Future<List<Machine>> Function()? loader;
  final Future<Map<String, int>> Function()? counts;

  @override
  State<PairingWizardScreen> createState() => PairingWizardState();
}

class PairingWizardState extends State<PairingWizardScreen> with WidgetsBindingObserver {
  List<Machine>? _machines;
  Map<String, int> _counts = {};

  /// The machine being paired (null = the overview).
  int? _at;
  final _trail = <int>[];
  WizardPhase _phase = WizardPhase.waiting;
  String? _uid, _owner;
  StreamSubscription<String>? _sub;
  VoidCallback? _release;
  Timer? _advance;

  NfcService get _nfc => NfcService.current;

  /// Test hooks.
  @visibleForTesting
  int? get current => _at;
  @visibleForTesting
  WizardPhase get phase => _phase;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _load();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _stopReading();
    _advance?.cancel();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed &&
        _at != null &&
        (_phase == WizardPhase.off || _phase == WizardPhase.missing)) {
      _startReading();
    }
  }

  Future<void> _load() async {
    var ms = <Machine>[];
    try {
      ms = await (widget.loader ?? () => MachineDb.instance.atLocation(widget.location.id))();
    } catch (_) {}
    var counts = <String, int>{};
    try {
      counts = await (widget.counts ?? NfcTagDb.instance.machineCounts)();
    } catch (_) {}
    if (!mounted) return;
    setState(() {
      _machines = ms;
      _counts = counts;
    });
  }

  int get _total => _machines?.length ?? 0;
  int get _paired => [
    for (final m in _machines ?? const <Machine>[])
      if ((_counts[m.id] ?? 0) > 0) m,
  ].length;
  bool _isPaired(int i) => (_counts[_machines![i].id] ?? 0) > 0;

  /// First unpaired machine after [from] (wrapping, never [from] itself).
  int? _nextUnpaired([int from = -1]) {
    final n = _total;
    for (var k = 1; k <= n; k++) {
      final i = (from + k) % n;
      if (i == from) break;
      if (!_isPaired(i)) return i;
    }
    return null;
  }

  // ------------------------------------------------------------ reading

  Future<void> _startReading() async {
    final a = await _nfc.availability();
    if (!mounted || _at == null) return;
    if (a != NfcAvailability.enabled) {
      setState(() => _phase = a == NfcAvailability.supported ? WizardPhase.off : WizardPhase.missing);
      return;
    }
    _release ??= NfcReader.claim();
    _sub ??= _nfc.tags.listen(_onTag);
    setState(() => _phase = WizardPhase.waiting);
  }

  void _stopReading() {
    _sub?.cancel();
    _sub = null;
    _release?.call();
    _release = null;
  }

  Future<void> _onTag(String uid) async {
    final i = _at;
    if (i == null || _phase != WizardPhase.waiting) return;
    final m = _machines![i];
    Haptics.play(HapticEvent.nfcRead);
    setState(() {
      _phase = WizardPhase.saving;
      _uid = uid;
    });
    try {
      final o = await pairScanned(uid, kind: nfcKindMachine, targetId: m.id);
      if (!mounted || _at != i) return;
      switch (o.result.status) {
        case PairStatus.needsMove:
          setState(() {
            _owner = o.ownerName;
            _phase = WizardPhase.ask;
          });
        case PairStatus.alreadyHere:
          _savedThen(i, already: true);
        case PairStatus.paired || PairStatus.moved:
          _counts[m.id] = (_counts[m.id] ?? 0) + 1;
          _savedThen(i);
      }
    } catch (e) {
      if (!mounted) return;
      setState(() => _phase = WizardPhase.waiting);
      snack(context, 'Could not pair: $e');
    }
  }

  Future<void> _move() async {
    final i = _at, uid = _uid;
    if (i == null || uid == null) return;
    final m = _machines![i];
    setState(() => _phase = WizardPhase.saving);
    try {
      await NfcTagDb.instance.move(uid, kind: nfcKindMachine, targetId: m.id);
      _counts[m.id] = (_counts[m.id] ?? 0) + 1;
      // The machine it came from may have lost its only tag.
      try {
        _counts = await (widget.counts ?? NfcTagDb.instance.machineCounts)();
      } catch (_) {}
      if (mounted) _savedThen(i);
    } catch (_) {
      if (mounted) setState(() => _phase = WizardPhase.waiting);
    }
  }

  /// Shows "Paired", then moves on to the next unpaired machine by itself.
  void _savedThen(int i, {bool already = false}) {
    setState(() => _phase = already ? WizardPhase.already : WizardPhase.saved);
    _advance?.cancel();
    _advance = Timer(wizardAdvanceDelay, () {
      if (!mounted || _at != i) return;
      final next = _nextUnpaired(i);
      next == null ? _finish(allDone: true) : _goTo(next);
    });
  }

  // ---------------------------------------------------------- navigation

  void _goTo(int i, {bool remember = true}) {
    _advance?.cancel();
    final from = _at;
    setState(() {
      if (remember && from != null && from != i) _trail.add(from);
      _at = i;
      _uid = null;
      _owner = null;
      _phase = WizardPhase.waiting;
    });
    _startReading();
  }

  void _begin([int? i]) {
    final start = i ?? _nextUnpaired();
    if (start == null) return;
    _trail.clear();
    _goTo(start, remember: false);
  }

  void _skip() {
    final i = _at;
    if (i == null) return;
    final next = _nextUnpaired(i);
    if (next == null) {
      _finish();
    } else {
      _goTo(next);
    }
  }

  void _back() {
    if (_trail.isEmpty) {
      _finish();
      return;
    }
    _goTo(_trail.removeLast(), remember: false);
  }

  void _finish({bool allDone = false}) {
    _advance?.cancel();
    _stopReading();
    setState(() {
      _at = null;
      _trail.clear();
      _phase = WizardPhase.waiting;
    });
    if (allDone) snack(context, 'Every machine here has a tag');
  }

  // ------------------------------------------------------------------ UI

  @override
  Widget build(BuildContext context) {
    final inFlow = _at != null;
    return PopScope(
      canPop: !inFlow,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && inFlow) _finish();
      },
      child: Scaffold(
        appBar: AppBar(
          title: Text(inFlow ? 'Pairing ${widget.location.title}' : 'Pair machines'),
          leading: inFlow
              ? IconButton(
                  key: const ValueKey('wizard-close'),
                  tooltip: 'Back to the list',
                  icon: const Icon(Icons.close),
                  onPressed: _finish,
                )
              : null,
        ),
        body: _machines == null
            ? const Center(child: CircularProgressIndicator())
            : AnimatedSwitcher(
                duration: const Duration(milliseconds: 220),
                child: inFlow ? KeyedSubtree(key: ValueKey('flow-$_at'), child: _flow(context)) : _overview(context),
              ),
        bottomNavigationBar: _machines == null
            ? null
            : SafeArea(
                minimum: const EdgeInsets.fromLTRB(16, 8, 16, 12),
                child: inFlow ? _flowBar(context) : _overviewBar(context),
              ),
      ),
    );
  }

  Widget _progress(BuildContext context, {required String label, required double value, Key? key}) {
    final scheme = Theme.of(context).colorScheme;
    final t = Theme.of(context).textTheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          label,
          key: key,
          style: t.labelLarge?.copyWith(color: scheme.primary, fontWeight: FontWeight.w800),
        ),
        const SizedBox(height: 6),
        ClipRRect(
          borderRadius: BorderRadius.circular(6),
          child: TweenAnimationBuilder<double>(
            tween: Tween(end: value),
            duration: const Duration(milliseconds: 400),
            curve: Curves.easeOutCubic,
            builder: (_, v, _) =>
                LinearProgressIndicator(value: v, minHeight: 8, backgroundColor: scheme.surfaceContainerHighest),
          ),
        ),
      ],
    );
  }

  Widget _overview(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final scheme = Theme.of(context).colorScheme;
    final ms = _machines!;
    if (ms.isEmpty) {
      return Center(
        key: const ValueKey('wizard-empty'),
        child: Padding(
          padding: const EdgeInsets.all(32),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.precision_manufacturing_outlined, size: 56, color: scheme.outline),
              const SizedBox(height: 12),
              Text('No machines at ${widget.location.title} yet', style: t.titleMedium, textAlign: TextAlign.center),
              const SizedBox(height: 4),
              Text(
                'Add the machines first, then give each one its sticker here.',
                textAlign: TextAlign.center,
                style: t.bodyMedium?.copyWith(color: scheme.onSurfaceVariant),
              ),
            ],
          ),
        ),
      );
    }
    return ListView(
      key: const ValueKey('wizard-overview'),
      padding: const EdgeInsets.only(bottom: 16),
      children: [
        GradientCard(
          margin: const EdgeInsets.fromLTRB(16, 8, 16, 12),
          child: Row(
            children: [
              const Icon(Icons.nfc, size: 40),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(widget.location.title, style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w800)),
                    const SizedBox(height: 2),
                    const Text(
                      'Stick a tag on each machine, then tap it with the phone to pair it.',
                      style: TextStyle(fontSize: 13),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
          child: _progress(
            context,
            label: '$_paired of $_total paired',
            value: _total == 0 ? 0 : _paired / _total,
            key: const ValueKey('wizard-paired-count'),
          ),
        ),
        for (final (i, m) in ms.indexed) _row(context, i, m),
      ],
    );
  }

  Widget _row(BuildContext context, int i, Machine m) {
    final scheme = Theme.of(context).colorScheme;
    final t = Theme.of(context).textTheme;
    final n = _counts[m.id] ?? 0;
    final paired = n > 0;
    return Card(
      key: ValueKey('wizard-row-${m.id}'),
      margin: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
      child: ListTile(
        minTileHeight: 64,
        leading: CircleAvatar(
          backgroundColor: paired ? scheme.primaryContainer : scheme.surfaceContainerHighest,
          child: Icon(machineIcon(m), color: paired ? scheme.onPrimaryContainer : scheme.onSurfaceVariant),
        ),
        title: Text(m.title, style: t.titleMedium?.copyWith(fontWeight: FontWeight.w600)),
        subtitle: Text(
          paired ? 'Paired - ${tagCountLabel(n)}' : 'Not paired yet',
          style: t.bodySmall?.copyWith(
            color: paired ? scheme.primary : scheme.onSurfaceVariant,
            fontWeight: paired ? FontWeight.w700 : null,
          ),
        ),
        trailing: paired
            ? Icon(Icons.check_circle_rounded, color: scheme.primary, key: ValueKey('wizard-done-${m.id}'))
            : Icon(Icons.radio_button_unchecked, color: scheme.outline),
        onTap: () => _begin(i),
      ),
    );
  }

  Widget _overviewBar(BuildContext context) {
    final next = _nextUnpaired();
    final all = _total > 0 && next == null;
    return FilledButton.icon(
      key: const ValueKey('wizard-next-unpaired'),
      style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(56)),
      onPressed: _total == 0
          ? null
          : all
          ? () => Navigator.of(context).maybePop()
          : () => _begin(),
      icon: Icon(all ? Icons.check : Icons.nfc),
      label: Text(all ? 'All paired - done' : 'Next unpaired', style: const TextStyle(fontSize: 18)),
    );
  }

  Widget _flow(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final scheme = Theme.of(context).colorScheme;
    final i = _at!;
    final m = _machines![i];
    final n = _counts[m.id] ?? 0;
    final muted = t.bodyMedium?.copyWith(color: scheme.onSurfaceVariant);
    final (Widget art, String title, String detail) = switch (_phase) {
      WizardPhase.waiting || WizardPhase.saving => (
        const NfcHoldHint(size: 180),
        _phase == WizardPhase.saving ? 'Got it - saving...' : 'Hold its sticker to your phone',
        n > 0
            ? 'It already has ${tagCountLabel(n)}. Another one is fine too.'
            : 'Waiting for the sticker on this machine.',
      ),
      WizardPhase.saved => (
        const NfcBadge(size: 120),
        'Paired',
        _uid == null ? 'On to the next one...' : 'Tag ${shortUid(_uid!)} - on to the next one...',
      ),
      WizardPhase.already => (
        const NfcBadge(icon: Icons.nfc, size: 120),
        'Already paired',
        'This sticker is on ${m.title} already.',
      ),
      WizardPhase.ask => (
        const NfcBadge(icon: Icons.swap_horiz_rounded, size: 120),
        'Move this tag here?',
        'It is paired with ${_owner ?? 'another machine'} now.',
      ),
      WizardPhase.off => (
        const NfcHoldHint(size: 180, active: false),
        'NFC is off',
        'Switch it on in the phone settings, then come back.',
      ),
      WizardPhase.missing => (
        Icon(Icons.nfc, size: 96, color: scheme.outline),
        'This phone cannot read NFC',
        'Pairing needs a phone with NFC.',
      ),
    };
    return LayoutBuilder(
      builder: (context, box) => SingleChildScrollView(
        key: const ValueKey('wizard-flow'),
        padding: const EdgeInsets.fromLTRB(24, 8, 24, 16),
        child: ConstrainedBox(
          constraints: BoxConstraints(minHeight: box.maxHeight - 24),
          // The name in the middle, the reading state low (thumb zone).
          child: IntrinsicHeight(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _progress(
                  context,
                  label: '${i + 1} of $_total',
                  value: (i + 1) / _total,
                  key: const ValueKey('wizard-position'),
                ),
                const SizedBox(height: 20),
                const Spacer(),
                Icon(machineIcon(m), size: 36, color: scheme.primary),
                const SizedBox(height: 8),
                Text(
                  m.title,
                  key: const ValueKey('wizard-machine'),
                  textAlign: TextAlign.center,
                  maxLines: 3,
                  overflow: TextOverflow.ellipsis,
                  style: t.displaySmall?.copyWith(fontWeight: FontWeight.w800, color: scheme.onSurface, height: 1.1),
                ),
                const SizedBox(height: 6),
                Text(m.kind.label, textAlign: TextAlign.center, style: muted),
                const SizedBox(height: 20),
                const Spacer(),
                Center(
                  child: AnimatedSwitcher(
                    duration: const Duration(milliseconds: 220),
                    transitionBuilder: (c, a) => ScaleTransition(
                      scale: Tween(begin: 0.85, end: 1.0).animate(a),
                      child: FadeTransition(opacity: a, child: c),
                    ),
                    child: SizedBox(
                      key: ValueKey(_phase),
                      height: 180,
                      child: Center(child: art),
                    ),
                  ),
                ),
                const SizedBox(height: 20),
                Text(
                  title,
                  key: const ValueKey('wizard-status'),
                  textAlign: TextAlign.center,
                  style: t.titleLarge?.copyWith(fontWeight: FontWeight.w800),
                ),
                const SizedBox(height: 6),
                Text(detail, textAlign: TextAlign.center, style: muted),
                if (_phase == WizardPhase.ask) ...[
                  const SizedBox(height: 16),
                  FilledButton.icon(
                    key: const ValueKey('wizard-move'),
                    style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(52)),
                    onPressed: _move,
                    icon: const Icon(Icons.swap_horiz_rounded),
                    label: const Text('Move tag here', style: TextStyle(fontSize: 16)),
                  ),
                  TextButton(
                    key: const ValueKey('wizard-keep'),
                    style: TextButton.styleFrom(minimumSize: const Size.fromHeight(48)),
                    onPressed: () => setState(() => _phase = WizardPhase.waiting),
                    child: Text('Keep it on ${_owner ?? 'the other machine'}'),
                  ),
                ],
                if (_phase == WizardPhase.off) ...[
                  const SizedBox(height: 16),
                  FilledButton.icon(
                    key: const ValueKey('wizard-open-settings'),
                    style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(52)),
                    onPressed: () => _nfc.openSettings(),
                    icon: const Icon(Icons.settings),
                    label: const Text('Open NFC settings', style: TextStyle(fontSize: 16)),
                  ),
                ],
                const SizedBox(height: 8),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _flowBar(BuildContext context) {
    final i = _at!;
    final last = _nextUnpaired(i) == null;
    return Row(
      children: [
        Expanded(
          child: OutlinedButton.icon(
            key: const ValueKey('wizard-back'),
            style: OutlinedButton.styleFrom(minimumSize: const Size.fromHeight(56)),
            onPressed: _back,
            icon: const Icon(Icons.arrow_back),
            label: const Text('Back', style: TextStyle(fontSize: 16)),
          ),
        ),
        const SizedBox(width: 8),
        Expanded(
          child: FilledButton.tonalIcon(
            key: const ValueKey('wizard-skip'),
            style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(56)),
            onPressed: last ? null : _skip,
            icon: const Icon(Icons.skip_next_rounded),
            label: const Text('Skip', style: TextStyle(fontSize: 16)),
          ),
        ),
        const SizedBox(width: 8),
        Expanded(
          child: FilledButton.icon(
            key: const ValueKey('wizard-finish'),
            style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(56)),
            onPressed: _finish,
            icon: const Icon(Icons.check),
            label: const Text('Finish', style: TextStyle(fontSize: 16)),
          ),
        ),
      ],
    );
  }
}
