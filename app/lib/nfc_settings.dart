/// Settings -> NFC (ADDENDUM T, UI item 5): whether this phone reads NFC (and
/// a way to the system switch when it is off), the 'Open the machine when I
/// tap a sticker' switch, the current check-in, and every paired tag. A tag
/// is unpaired the one way things are removed in this app: hold it, drag it
/// to the bin at the top, Undo in the snackbar. Tags never leave the phone.
library;

import 'package:flutter/material.dart';

import 'drag_delete.dart';
import 'gym.dart';
import 'machine.dart';
import 'machine_ui.dart';
import 'nfc_service.dart';
import 'nfc_store.dart';
import 'nfc_ui.dart';
import 'workout_model.dart' show localTime;
import 'workout_widgets.dart' show snack;

/// One paired tag with what it opens ([name] null = its target was deleted).
typedef TagRow = ({NfcTag tag, String? name, IconData icon});

/// What the NFC page shows (test hook).
typedef NfcSettingsData = ({List<TagRow> tags});

Future<NfcSettingsData> loadNfcSettings() async {
  var tags = <NfcTag>[];
  try {
    tags = await NfcTagDb.instance.all();
  } catch (_) {}
  var machines = <String, Machine>{};
  var gyms = <String, Gym>{};
  try {
    machines = {for (final m in await MachineDb.instance.all()) m.id: m};
  } catch (_) {}
  try {
    gyms = {for (final g in await GymDb.instance.all()) g.id: g};
  } catch (_) {}
  return (
    tags: [
      for (final t in tags)
        if (t.isMachine)
          (
            tag: t,
            name: machines[t.targetId]?.title,
            icon: machines[t.targetId] == null ? Icons.help_outline : machineIcon(machines[t.targetId]!),
          )
        else
          (
            tag: t,
            name: gyms[t.targetId]?.title,
            icon: gyms[t.targetId] == null ? Icons.help_outline : locationIcon(gyms[t.targetId]!),
          ),
    ],
  );
}

class NfcSettingsScreen extends StatefulWidget {
  const NfcSettingsScreen({super.key, this.loader});
  final Future<NfcSettingsData> Function()? loader;

  @override
  State<NfcSettingsScreen> createState() => _NfcSettingsScreenState();
}

class _NfcSettingsScreenState extends State<NfcSettingsScreen> with WidgetsBindingObserver {
  NfcAvailability? _avail;
  List<TagRow>? _tags;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    NfcTagDb.instance.changes.addListener(_load);
    _check();
    _load();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    NfcTagDb.instance.changes.removeListener(_load);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _check(); // back from the system settings
  }

  Future<void> _check() async {
    final a = await NfcService.current.availability();
    if (mounted) setState(() => _avail = a);
  }

  Future<void> _load() async {
    final d = await (widget.loader ?? loadNfcSettings)();
    if (mounted) setState(() => _tags = d.tags);
  }

  Future<void> _unpair(TagRow r) async {
    try {
      await NfcTagDb.instance.unpair(r.tag.uid);
    } catch (_) {}
    if (widget.loader != null && mounted) setState(() => _tags?.remove(r));
    if (!mounted) return;
    snack(
      context,
      'Unpaired tag ${shortUid(r.tag.uid)}',
      action: SnackBarAction(
        label: 'UNDO',
        onPressed: () async {
          try {
            await NfcTagDb.instance.pair(r.tag.uid, kind: r.tag.kind, targetId: r.tag.targetId, label: r.tag.label);
          } catch (_) {}
          if (widget.loader != null && mounted) setState(() => _tags?.add(r));
        },
      ),
    );
  }

  Widget _status(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final scheme = Theme.of(context).colorScheme;
    final (IconData icon, Color bg, Color fg, String title, String sub) = switch (_avail) {
      null => (Icons.nfc, scheme.surfaceContainerHigh, scheme.onSurfaceVariant, 'Checking NFC...', ''),
      NfcAvailability.enabled => (
        Icons.nfc,
        scheme.primaryContainer,
        scheme.onPrimaryContainer,
        'NFC is on',
        'Tap a sticker while the app is open on any main screen.',
      ),
      NfcAvailability.supported => (
        Icons.nfc,
        scheme.errorContainer,
        scheme.onErrorContainer,
        'NFC is off',
        'Switch it on to use your stickers.',
      ),
      NfcAvailability.unavailable => (
        Icons.block,
        scheme.surfaceContainerHigh,
        scheme.onSurfaceVariant,
        'Not supported',
        'This phone has no NFC. Everything else works as before.',
      ),
    };
    return Card(
      key: const ValueKey('nfc-status'),
      margin: EdgeInsets.zero,
      color: bg,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Icon(icon, size: 32, color: fg),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        title,
                        key: const ValueKey('nfc-status-title'),
                        style: t.titleMedium?.copyWith(color: fg, fontWeight: FontWeight.w800),
                      ),
                      if (sub.isNotEmpty) Text(sub, style: t.bodySmall?.copyWith(color: fg)),
                    ],
                  ),
                ),
              ],
            ),
            if (_avail == NfcAvailability.supported) ...[
              const SizedBox(height: 12),
              FilledButton.icon(
                key: const ValueKey('nfc-open-settings'),
                style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(48)),
                onPressed: () => NfcService.current.openSettings(),
                icon: const Icon(Icons.settings),
                label: const Text('Open NFC settings'),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _checkin(BuildContext context) => ValueListenableBuilder(
    valueListenable: CurrentLocation.state,
    builder: (context, s, _) {
      if (s == null || CurrentLocation.active == null) return const SizedBox.shrink();
      return Card(
        key: const ValueKey('nfc-current-checkin'),
        margin: const EdgeInsets.only(top: 12),
        child: ListTile(
          minTileHeight: 64,
          leading: const Icon(Icons.where_to_vote_rounded),
          title: FutureBuilder<String?>(
            future: NfcPlaces.title(s.locationId),
            initialData: NfcPlaces.known(s.locationId),
            builder: (context, snap) => Text('Checked in at ${snap.data ?? '...'}'),
          ),
          subtitle: Text('Since ${localTime(s.since.toIso8601String())} - ends by itself after 6 hours'),
          trailing: TextButton(
            key: const ValueKey('nfc-check-out'),
            onPressed: () async {
              await CurrentLocation.clear();
              if (context.mounted) snack(context, 'Checked out');
            },
            child: const Text('Check out'),
          ),
        ),
      );
    },
  );

  Widget _tagTile(BuildContext context, TagRow r) {
    final scheme = Theme.of(context).colorScheme;
    final t = Theme.of(context).textTheme;
    final gone = r.name == null;
    final tile = Card(
      margin: const EdgeInsets.symmetric(vertical: 4),
      child: ListTile(
        minTileHeight: 64,
        leading: CircleAvatar(
          backgroundColor: gone ? scheme.surfaceContainerHighest : scheme.primaryContainer,
          child: Icon(r.icon, color: gone ? scheme.onSurfaceVariant : scheme.onPrimaryContainer),
        ),
        title: Text(
          r.name ?? (r.tag.isMachine ? 'Deleted machine' : 'Deleted location'),
          style: t.titleMedium?.copyWith(fontWeight: FontWeight.w600, color: gone ? scheme.onSurfaceVariant : null),
        ),
        subtitle: Text(
          'Tag ${shortUid(r.tag.uid)}${r.tag.label.isEmpty ? '' : '  -  ${r.tag.label}'}',
          style: t.bodySmall?.copyWith(fontFeatures: const [FontFeature.tabularFigures()]),
        ),
        trailing: Icon(Icons.drag_indicator, color: scheme.outline),
      ),
    );
    return DeleteDraggable(
      key: ValueKey('nfc-tag-${r.tag.uid}'),
      intent: DeleteIntent('tag ${shortUid(r.tag.uid)}', () => _unpair(r)),
      isCard: true,
      child: tile,
    );
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final scheme = Theme.of(context).colorScheme;
    final tags = _tags;
    final machines = [
      for (final r in tags ?? const <TagRow>[])
        if (r.tag.isMachine) r,
    ];
    final places = [
      for (final r in tags ?? const <TagRow>[])
        if (r.tag.isLocation) r,
    ];
    Widget section(String s) => Padding(
      padding: const EdgeInsets.fromLTRB(4, 20, 4, 4),
      child: Text(
        s,
        style: t.titleSmall?.copyWith(color: scheme.primary, fontWeight: FontWeight.w700),
      ),
    );
    return NfcForeground(
      child: DustbinScope(
        child: Scaffold(
          appBar: AppBar(title: const Text('NFC')),
          body: ListView(
            key: const ValueKey('nfc-settings'),
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
            children: [
              _status(context),
              _checkin(context),
              const SizedBox(height: 12),
              Card(
                margin: EdgeInsets.zero,
                child: ValueListenableBuilder<bool>(
                  valueListenable: NfcPrefs.openMachine,
                  builder: (context, on, _) => SwitchListTile(
                    key: const ValueKey('nfc-open-machine'),
                    title: const Text('Open the machine when I tap a sticker'),
                    subtitle: Text(
                      on
                          ? 'During a workout it offers that machine\'s exercises; otherwise a workout with it'
                          : 'Only its name shows; tap Open in the message to see it',
                    ),
                    value: on,
                    onChanged: NfcPrefs.setOpenMachine,
                  ),
                ),
              ),
              section('Paired tags'),
              if (tags == null)
                const Padding(
                  padding: EdgeInsets.all(24),
                  child: Center(child: CircularProgressIndicator()),
                )
              else if (tags.isEmpty)
                Padding(
                  key: const ValueKey('nfc-no-tags'),
                  padding: const EdgeInsets.fromLTRB(8, 8, 8, 0),
                  child: Text(
                    'No tags yet. Pair one from a machine (Machines) or a place (Locations -> Pair all machines, or Pair gym tag).',
                    style: t.bodyMedium?.copyWith(color: scheme.onSurfaceVariant),
                  ),
                )
              else ...[
                if (places.isNotEmpty) ...[
                  Padding(
                    padding: const EdgeInsets.fromLTRB(4, 4, 4, 0),
                    child: Text('Places (check in)', style: t.labelLarge?.copyWith(color: scheme.onSurfaceVariant)),
                  ),
                  for (final r in places) _tagTile(context, r),
                ],
                if (machines.isNotEmpty) ...[
                  Padding(
                    padding: const EdgeInsets.fromLTRB(4, 8, 4, 0),
                    child: Text('Machines', style: t.labelLarge?.copyWith(color: scheme.onSurfaceVariant)),
                  ),
                  for (final r in machines) _tagTile(context, r),
                ],
                Padding(
                  padding: const EdgeInsets.all(12),
                  child: Text(
                    'Long-press a tag and drag it to the bin at the top to unpair it.',
                    textAlign: TextAlign.center,
                    style: t.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
                  ),
                ),
              ],
              Padding(
                padding: const EdgeInsets.fromLTRB(8, 12, 8, 0),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Icon(Icons.lock_outline, size: 18, color: scheme.onSurfaceVariant),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        'Tags and check-ins stay on this phone and are never synced. The app only reads a sticker\'s id; it never writes to it.',
                        key: const ValueKey('nfc-local-only'),
                        style: t.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
