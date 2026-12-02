/// LOCATIONS (ADDENDUM O, UI-A item 1): gyms, Home and other places. More ->
/// Locations: list, create / edit (name, kind, coordinates via paste or the
/// current location, radius), delete by hold-drag to the bin with Undo, and
/// each location's machines. Home needs no coordinates and cannot be deleted
/// (it is recreated on every start anyway).
library;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';

import 'drag_delete.dart';
import 'gym.dart';
import 'h_chips.dart';
import 'location_prefs.dart';
import 'machine.dart';
import 'machine_ui.dart';
import 'machines_screen.dart';
import 'nfc_store.dart' show NfcTagDb, nfcKindLocation;
import 'nfc_ui.dart';
import 'nfc_wizard.dart';
import 'steppers.dart' show StepperRow, typeNumber;
import 'theme.dart';
import 'workout_gps.dart';
import 'workout_widgets.dart' show snack;

/// Add ([initial] null) or edit a location: name, kind, pasted coordinates
/// (or the current location) and radius. A gym needs coordinates; Home and
/// other places may leave them empty. Saves to GymDb and returns it; null if
/// dismissed.
Future<Gym?> showGymEditor(BuildContext context, {Gym? initial, String kind = gymKindGym}) => showModalBottomSheet<Gym>(
  context: context,
  isScrollControlled: true,
  showDragHandle: true,
  useSafeArea: true,
  builder: (_) => _GymEditor(initial, initial?.kind ?? kind),
);

class _GymEditor extends StatefulWidget {
  const _GymEditor(this.initial, this.kind);
  final Gym? initial;
  final String kind;

  @override
  State<_GymEditor> createState() => _GymEditorState();
}

class _GymEditorState extends State<_GymEditor> {
  late final _name = TextEditingController(text: widget.initial?.name ?? '');
  late final _coords = TextEditingController(
    text: _hasCoords(widget.initial) ? formatLatLon(widget.initial!.lat, widget.initial!.lon) : '',
  );
  late String _kind = widget.kind;
  late double _radius = widget.initial?.radiusM ?? gymRadiusM;
  bool _locating = false;

  static bool _hasCoords(Gym? g) => g != null && !(g.lat == 0 && g.lon == 0);

  LatLon? get _parsed => parseCoordinates(_coords.text);
  bool get _needsCoords => _kind == gymKindGym;

  @override
  void dispose() {
    _name.dispose();
    _coords.dispose();
    super.dispose();
  }

  Future<void> _paste() async {
    final d = await Clipboard.getData(Clipboard.kTextPlain);
    if (d?.text != null && mounted) setState(() => _coords.text = d!.text!.trim());
  }

  Future<void> _here() async {
    setState(() => _locating = true);
    final fix = await currentFix();
    if (!mounted) return;
    setState(() {
      _locating = false;
      if (fix != null) _coords.text = formatLatLon(fix.lat, fix.lon);
    });
    if (fix == null) snack(context, 'No GPS fix - paste the coordinates instead');
  }

  Future<void> _maps() async {
    final ok = await launchUrl(
      Uri.parse('https://maps.google.com/'),
      mode: LaunchMode.externalApplication,
    ).catchError((_) => false);
    if (!ok && mounted) snack(context, 'Could not open Google Maps');
  }

  bool get _valid {
    if (_name.text.trim().isEmpty) return false;
    final empty = _coords.text.trim().isEmpty;
    if (empty) return !_needsCoords;
    return _parsed != null;
  }

  Future<void> _save() async {
    if (!_valid) return;
    final p = _parsed;
    final g = widget.initial ?? Gym(lat: p?.lat ?? 0, lon: p?.lon ?? 0);
    g
      ..name = _name.text.trim()
      ..lat = p?.lat ?? 0
      ..lon = p?.lon ?? 0
      ..radiusM = _radius
      ..kind = _kind;
    try {
      await GymDb.instance.save(g);
    } catch (_) {} // no DB (tests): still returned to the caller
    if (mounted) Navigator.pop(context, g);
  }

  void _setRadius(double v) => setState(() => _radius = v.clamp(25, 2000).roundToDouble());

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final scheme = Theme.of(context).colorScheme;
    final p = _parsed;
    final empty = _coords.text.trim().isEmpty;
    final isHomeRow = widget.initial?.isHome ?? false;
    final noun = switch (_kind) {
      gymKindHome => 'home',
      gymKindOther => 'location',
      _ => 'gym',
    };
    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(widget.initial == null ? 'New $noun' : 'Edit $noun', style: t.titleLarge),
            const SizedBox(height: 12),
            TextField(
              controller: _name,
              textCapitalization: TextCapitalization.words,
              decoration: InputDecoration(
                labelText: _kind == gymKindGym ? 'Gym name' : 'Name',
                border: const OutlineInputBorder(),
              ),
              onChanged: (_) => setState(() {}),
            ),
            if (!isHomeRow) ...[
              const SectionLabel('Kind', top: 12),
              HChips(
                children: [
                  for (final k in [gymKindGym, gymKindHome, gymKindOther])
                    ChoiceChip(
                      key: ValueKey('location-kind-$k'),
                      avatar: Icon(locationIcon(Gym(lat: 0, lon: 0, kind: k)), size: 18),
                      label: Text(locationKindLabel(k)),
                      selected: _kind == k,
                      onSelected: (_) => setState(() => _kind = k),
                    ),
                ],
              ),
            ],
            const SizedBox(height: 12),
            TextField(
              key: const ValueKey('gym-coords'),
              controller: _coords,
              minLines: 1,
              maxLines: 3,
              decoration: InputDecoration(
                labelText: _needsCoords ? 'Coordinates or Google Maps link' : 'Coordinates (optional)',
                hintText: '28.6139, 77.2090',
                border: const OutlineInputBorder(),
                suffixIcon: IconButton(tooltip: 'Paste', icon: const Icon(Icons.content_paste), onPressed: _paste),
              ),
              onChanged: (_) => setState(() {}),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(4, 6, 4, 0),
              child: Text(
                empty
                    ? (_needsCoords
                          ? 'In Google Maps, long-press your gym, copy the coordinates, paste here.'
                          : 'No coordinates needed: pick this place when you log a workout.')
                    : p == null
                    ? 'Not recognised - paste "lat, lon" or a Google Maps link'
                    : 'Location ${formatLatLon(p.lat, p.lon)}  (radius ${_radius.round()} m)',
                style: t.bodySmall?.copyWith(color: !empty && p == null ? scheme.error : scheme.onSurfaceVariant),
              ),
            ),
            const SizedBox(height: 12),
            Row(
              children: [
                Expanded(
                  child: OutlinedButton.icon(
                    style: OutlinedButton.styleFrom(minimumSize: const Size.fromHeight(48)),
                    onPressed: _locating ? null : _here,
                    icon: _locating
                        ? const SizedBox.square(dimension: 18, child: CircularProgressIndicator(strokeWidth: 2))
                        : const Icon(Icons.my_location),
                    label: const Text('Use my current location'),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: OutlinedButton.icon(
                    style: OutlinedButton.styleFrom(minimumSize: const Size.fromHeight(48)),
                    onPressed: _maps,
                    icon: const Icon(Icons.map_outlined),
                    label: const Text('Open Google Maps'),
                  ),
                ),
              ],
            ),
            if (!empty && p != null) ...[
              const SizedBox(height: 8),
              StepperRow(
                key: const ValueKey('location-radius'),
                label: 'Radius',
                value: '${_radius.round()} m',
                onDec: () => _setRadius(_radius - 25),
                onInc: () => _setRadius(_radius + 25),
                onTap: () async {
                  final v = await typeNumber(context, 'Radius (metres)', _radius.round());
                  if (v != null && mounted) _setRadius(v.toDouble());
                },
              ),
              Text(
                'Workouts started within this distance count as "at the gym".',
                style: t.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
              ),
            ],
            if (widget.initial != null) ...[const SectionLabel('Gym tag (NFC)'), _GymTagRow(location: widget.initial!)],
            const SizedBox(height: 16),
            FilledButton.icon(
              style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(56)),
              onPressed: _valid ? _save : null,
              icon: const Icon(Icons.check),
              label: Text(_kind == gymKindGym ? 'Save gym' : 'Save location', style: const TextStyle(fontSize: 18)),
            ),
          ],
        ),
      ),
    );
  }
}

/// The location editor's gym tag: a sticker at the door checks you in.
class _GymTagRow extends StatefulWidget {
  const _GymTagRow({required this.location});
  final Gym location;

  @override
  State<_GymTagRow> createState() => _GymTagRowState();
}

class _GymTagRowState extends State<_GymTagRow> {
  int _n = 0;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final n = await NfcTagDb.instance.countFor(nfcKindLocation, widget.location.id);
      if (mounted) setState(() => _n = n);
    } catch (_) {} // no DB (tests)
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final t = Theme.of(context).textTheme;
    return Container(
      key: const ValueKey('location-nfc'),
      padding: const EdgeInsets.fromLTRB(12, 10, 10, 10),
      decoration: BoxDecoration(color: scheme.surfaceContainerLow, borderRadius: BorderRadius.circular(16)),
      child: Row(
        children: [
          CircleAvatar(
            radius: 20,
            backgroundColor: _n > 0 ? scheme.primaryContainer : scheme.surfaceContainerHighest,
            child: Icon(
              Icons.where_to_vote_outlined,
              color: _n > 0 ? scheme.onPrimaryContainer : scheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  _n == 0 ? 'No gym tag yet' : '${tagCountLabel(_n)} paired',
                  style: t.titleSmall?.copyWith(fontWeight: FontWeight.w700),
                ),
                Text(
                  'Tap it when you arrive to check in',
                  style: t.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          FilledButton.tonalIcon(
            key: const ValueKey('location-pair-nfc'),
            style: FilledButton.styleFrom(
              minimumSize: const Size(48, 48),
              padding: const EdgeInsets.symmetric(horizontal: 14),
            ),
            onPressed: () async {
              await showPairTagSheet(
                context,
                kind: nfcKindLocation,
                targetId: widget.location.id,
                targetName: widget.location.title,
              );
              await _load();
            },
            icon: const Icon(Icons.nfc, size: 18),
            label: const Text('Pair gym tag'),
          ),
        ],
      ),
    );
  }
}

/// What the locations screen shows (test hook).
typedef LocationsData = ({List<Gym> locations, Map<String, int> machineCounts});

/// More -> Locations: Home and the gyms / other places with their machines.
class LocationsScreen extends StatefulWidget {
  const LocationsScreen({super.key, this.loader});
  final Future<LocationsData> Function()? loader;

  @override
  State<LocationsScreen> createState() => _LocationsScreenState();
}

class _LocationsScreenState extends State<LocationsScreen> {
  List<Gym>? _items;
  Map<String, int> _counts = const {};

  @override
  void initState() {
    super.initState();
    GymDb.instance.changes.addListener(_load);
    MachineDb.instance.changes.addListener(_load);
    _load();
  }

  @override
  void dispose() {
    GymDb.instance.changes.removeListener(_load);
    MachineDb.instance.changes.removeListener(_load);
    super.dispose();
  }

  Future<void> _load() async {
    LocationsData d;
    if (widget.loader != null) {
      d = await widget.loader!();
    } else {
      final l = await loadLocations();
      final counts = <String, int>{};
      try {
        for (final m in await MachineDb.instance.all()) {
          if (m.locationId != null) counts[m.locationId!] = (counts[m.locationId!] ?? 0) + 1;
        }
      } catch (_) {}
      d = (locations: l, machineCounts: counts);
    }
    if (mounted) {
      setState(() {
        _items = d.locations;
        _counts = d.machineCounts;
      });
    }
  }

  Future<void> _binned(Gym g) async {
    try {
      await GymDb.instance.softDelete(g);
    } catch (_) {
      setState(() => _items?.remove(g));
    }
    if (!mounted) return;
    snack(
      context,
      'Deleted ${g.title}',
      action: SnackBarAction(
        label: 'UNDO',
        onPressed: () {
          g.deleted = false;
          GymDb.instance.save(g).catchError((_) {
            if (mounted) setState(() => _items?.add(g));
          });
        },
      ),
    );
  }

  Widget _card(Gym g) {
    final scheme = Theme.of(context).colorScheme;
    final t = Theme.of(context).textTheme;
    final n = _counts[g.id] ?? 0;
    final coords = g.lat == 0 && g.lon == 0 ? null : formatLatLon(g.lat, g.lon);
    final card = Card(
      margin: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: () => showGymEditor(context, initial: g),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 12, 8, 8),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  CircleAvatar(
                    radius: 22,
                    backgroundColor: g.isHome ? scheme.tertiaryContainer : scheme.primaryContainer,
                    child: Icon(
                      locationIcon(g),
                      color: g.isHome ? scheme.onTertiaryContainer : scheme.onPrimaryContainer,
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(g.title, style: t.titleMedium?.copyWith(fontWeight: FontWeight.w600)),
                        Text(
                          [
                            locationKindLabel(g.kind),
                            coords == null
                                ? (g.isHome ? 'no coordinates needed' : 'no coordinates')
                                : '${g.radiusM.round()} m around $coords',
                          ].join('  -  '),
                          style: t.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
                        ),
                      ],
                    ),
                  ),
                  const Icon(Icons.edit_outlined, size: 20),
                  const SizedBox(width: 8),
                ],
              ),
              const SizedBox(height: 4),
              Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  if (n > 0)
                    Flexible(
                      child: TextButton.icon(
                        key: ValueKey('location-pair-all-${g.id}'),
                        style: TextButton.styleFrom(minimumSize: const Size(48, 44)),
                        onPressed: () =>
                            Navigator.of(context)
                                .push(MaterialPageRoute(builder: (_) => PairingWizardScreen(location: g))),
                        icon: const Icon(Icons.nfc, size: 20),
                        label: const Text('Pair all machines', maxLines: 1, overflow: TextOverflow.ellipsis),
                      ),
                    ),
                  Flexible(
                    child: TextButton.icon(
                      key: ValueKey('location-machines-${g.id}'),
                      style: TextButton.styleFrom(minimumSize: const Size(48, 44)),
                      onPressed: () =>
                          Navigator.of(context)
                              .push(MaterialPageRoute(builder: (_) => MachinesScreen(locationId: g.id))),
                      icon: const Icon(Icons.precision_manufacturing_outlined, size: 20),
                      label: Text(
                        n == 0 ? 'Machines' : '$n machine${n == 1 ? '' : 's'}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
    if (g.isHome) return KeyedSubtree(key: ValueKey(g.id), child: card);
    return DeleteDraggable(
      key: ValueKey(g.id),
      intent: DeleteIntent(g.title, () => _binned(g)),
      isCard: true,
      child: card,
    );
  }

  @override
  Widget build(BuildContext context) {
    final items = _items;
    final t = Theme.of(context).textTheme;
    final scheme = Theme.of(context).colorScheme;
    return NfcForeground(
      child: DustbinScope(
        child: Scaffold(
          appBar: AppBar(title: const Text('Locations')),
          body: items == null
              ? const Center(child: CircularProgressIndicator())
              : ListView(
                  key: const ValueKey('locations-list'),
                  padding: const EdgeInsets.only(bottom: 16),
                  children: [
                    GradientCard(
                      margin: const EdgeInsets.fromLTRB(16, 8, 16, 8),
                      child: Text(
                        'Each place keeps its own machines and weight steps. Workouts started '
                        'near a saved gym count toward your streak.',
                      ),
                    ),
                    for (final g in items) _card(g),
                    if (items.isEmpty)
                      const Padding(
                        padding: EdgeInsets.all(24),
                        child: Text('No locations saved yet.', textAlign: TextAlign.center),
                      ),
                    ValueListenableBuilder<bool>(
                      valueListenable: LocationPrefs.yogaAtHome,
                      builder: (context, on, _) => SwitchListTile(
                        key: const ValueKey('yoga-home-default'),
                        contentPadding: const EdgeInsets.symmetric(horizontal: 20),
                        title: const Text('Yoga and home workouts default to Home'),
                        subtitle: const Text('A workout with only yoga is placed at Home unless you pick a place'),
                        value: on,
                        onChanged: LocationPrefs.set,
                      ),
                    ),
                    if (items.any((g) => !g.isHome))
                      Padding(
                        padding: const EdgeInsets.all(16),
                        child: Text(
                          'Long-press a location and drag it to the bin at the top to delete.',
                          textAlign: TextAlign.center,
                          style: t.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
                        ),
                      ),
                  ],
                ),
          bottomNavigationBar: SafeArea(
            minimum: const EdgeInsets.fromLTRB(16, 8, 16, 12),
            child: FilledButton.icon(
              key: const ValueKey('add-location'),
              style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(56)),
              onPressed: () async {
                final g = await showGymEditor(context);
                if (g != null && widget.loader != null && mounted) setState(() => _items?.add(g));
              },
              icon: const Icon(Icons.add_location_alt),
              label: const Text('Add location', style: TextStyle(fontSize: 18)),
            ),
          ),
        ),
      ),
    );
  }
}
