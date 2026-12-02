import 'package:flutter/material.dart';

import 'account_delete.dart' show DeleteAccountEntry;
import 'api.dart';
import 'db.dart';
import 'diagnostics/diag_screen.dart' show DiagnosticsSettingsEntry;
import 'diagnostics/diagnostics.dart' show Diagnostics, DiagPrefs, SendMode, sendModeLabels;
import 'feedback_screen.dart' show FeedbackScreen;
import 'vault/status.dart' show VaultState, VaultStatus;
import 'vault_ui/data_activity.dart' show DataActivityScreen;
import 'vault_ui/vault_indicator.dart' show indicatorIcon, indicatorText;
import 'diet_screen.dart' show kcalGoal, setKcalGoal;
import 'drag_delete.dart';
import 'game/game_service.dart';
import 'guided_capture.dart' show askShareConsent;
import 'haptics.dart';
import 'media_store.dart';
import 'off_api.dart';
import 'privacy_screen.dart';
import 'server_addresses.dart';
import 'product_store.dart';
import 'qr_connect.dart';
import 'reminders/reminder_models.dart' show ReminderSettings;
import 'reminders_ui/reminder_hub.dart';
import 'reminders_ui/reminders_screen.dart';
import 'server_target.dart';
import 'gyms_screen.dart';
import 'location_prefs.dart';
import 'machines_screen.dart';
import 'menu/menu_entry.dart';
import 'nfc_settings.dart';
import 'steppers.dart' show StepperRow;
import 'units.dart';
import 'streak_settings.dart';
import 'streaks.dart';
import 'theme.dart';
import 'timeline/timeline_repository.dart';
import 'workout_db.dart';
import 'update_ui.dart';
import 'updater.dart';
import 'yoga_sounds.dart';
import 'yoga_terms.dart';
import 'yoga_ui.dart';
import 'distribution.dart';
import 'vault_ui/devices_screen.dart' show DevicesScreen;
import 'vault_ui/pin_practice.dart' show RecoverySettingsCard;
import 'vault_ui/vault_holder.dart' show VaultHolder;

void _snack(BuildContext context, String msg) {
  ScaffoldMessenger.of(context)
    ..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(content: Text(msg)));
}

/// Connection failure: offer "Scan QR again" (the laptop's IP may have changed).
void _rescanSnack(BuildContext context, String msg) {
  ScaffoldMessenger.of(context)
    ..hideCurrentSnackBar()
    ..showSnackBar(
      SnackBar(
        content: Text(msg),
        duration: const Duration(seconds: 8),
        action: SnackBarAction(
          label: 'Scan QR again',
          onPressed: () async {
            final r = await QrConnect.scanAndConnect(context);
            if (r != null &&
                r.status != ConnectStatus.cancelled &&
                context.mounted) {
              _snack(context, r.message);
            }
          },
        ),
      ),
    );
}

// ---------------------------------------------------------------- Notes

class NotesScreen extends StatefulWidget {
  const NotesScreen({super.key});

  @override
  State<NotesScreen> createState() => _NotesScreenState();
}

class _NotesScreenState extends State<NotesScreen> {
  List<Note> _notes = [];

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    var notes = <Note>[];
    try {
      notes = await NotesDb.instance.visibleNotes();
    } catch (_) {} // DB unavailable
    if (mounted) setState(() => _notes = notes);
  }

  Future<void> _edit(Note note) async {
    await Navigator.of(context)
        .push(MaterialPageRoute(builder: (_) => NoteEditor(note: note)));
    await _load();
  }

  Future<void> _sync() async {
    try {
      final msg = await Api.sync();
      if (mounted) _snack(context, msg);
    } catch (e) {
      if (mounted) {
        looksUnreachable(e)
            ? _rescanSnack(context, 'Sync failed: cannot reach the server')
            : _snack(context, 'Sync failed: $e');
      }
    }
    await _load();
  }

  /// The single delete path: hold-drag to the top bin, Undo ~5 s.
  Future<void> _delete(Note n) async {
    try {
      await NotesDb.instance.softDelete(n);
    } catch (e) {
      if (mounted) _snack(context, 'Could not delete: $e');
      return;
    }
    if (!mounted) return;
    setState(() => _notes.removeWhere((x) => x.id == n.id));
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text('Deleted ${n.title.isEmpty ? 'note' : n.title}'),
          persist: false,
          duration: const Duration(seconds: 5),
          action: SnackBarAction(
            label: 'UNDO',
            onPressed: () async {
              n.deleted = false;
              await NotesDb.instance.save(n);
              await _load();
            },
          ),
        ),
      );
  }

  @override
  Widget build(BuildContext context) => DustbinScope(
    child: Scaffold(
      appBar: AppBar(title: const Text('Notes')),
      bottomNavigationBar: SafeArea(
        minimum: const EdgeInsets.fromLTRB(12, 0, 12, 12),
        child: Row(
          children: [
            Expanded(
              child: OutlinedButton.icon(
                style: OutlinedButton.styleFrom(
                  minimumSize: const Size.fromHeight(56),
                ),
                onPressed: _sync,
                icon: const Icon(Icons.sync),
                label: const Text('Sync now'),
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: FilledButton.icon(
                style: FilledButton.styleFrom(
                  minimumSize: const Size.fromHeight(56),
                ),
                onPressed: () => _edit(Note.create()),
                icon: const Icon(Icons.add),
                label: const Text('New note'),
              ),
            ),
          ],
        ),
      ),
      body: _notes.isEmpty
          ? const Center(child: Text('No notes yet. Tap + to add one.'))
          : RefreshIndicator(
              onRefresh: _sync,
              child: ListView.builder(
                padding: const EdgeInsets.only(top: 4, bottom: 16),
                itemCount: _notes.length,
                itemBuilder: (_, i) {
                  final n = _notes[i];
                  return DeleteDraggable(
                    key: ValueKey('note-${n.id}'),
                    intent: DeleteIntent('note', () => _delete(n)),
                    isCard: true,
                    child: Card(
                      margin: const EdgeInsets.symmetric(
                        horizontal: 16,
                        vertical: 4,
                      ),
                      child: ListTile(
                        minTileHeight: 60,
                        title: Text(n.title.isEmpty ? '(untitled)' : n.title),
                        subtitle: Text(
                          n.body,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                        ),
                        trailing: n.dirty
                            ? const Icon(Icons.cloud_upload_outlined, size: 18)
                            : null,
                        onTap: () => _edit(n),
                      ),
                    ),
                  );
                },
              ),
            ),
    ),
  );
}

class NoteEditor extends StatefulWidget {
  const NoteEditor({super.key, required this.note});
  final Note note;

  @override
  State<NoteEditor> createState() => _NoteEditorState();
}

class _NoteEditorState extends State<NoteEditor> {
  late final _title = TextEditingController(text: widget.note.title);
  late final _body = TextEditingController(text: widget.note.body);

  @override
  void dispose() {
    _title.dispose();
    _body.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final n = widget.note;
    if (n.title != _title.text || n.body != _body.text) {
      n
        ..title = _title.text
        ..body = _body.text;
      await NotesDb.instance.save(n);
    }
    if (mounted) Navigator.of(context).pop();
  }

  // No delete button (single delete rule): notes are deleted from the list
  // by holding and dragging them up to the bin.
  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Edit note')),
    bottomNavigationBar: SafeArea(
      minimum: const EdgeInsets.fromLTRB(12, 0, 12, 12),
      child: FilledButton.icon(
        key: const ValueKey('note-save'),
        style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(56)),
        onPressed: _save,
        icon: const Icon(Icons.check),
        label: const Text('Save'),
      ),
    ),
    body: Padding(
      padding: const EdgeInsets.all(16),
      child: Column(
        children: [
          TextField(
            controller: _title,
            decoration: const InputDecoration(labelText: 'Title'),
            textCapitalization: TextCapitalization.sentences,
          ),
          const SizedBox(height: 12),
          Expanded(
            child: TextField(
              controller: _body,
              decoration: const InputDecoration(
                labelText: 'Note',
                alignLabelWithHint: true,
                border: OutlineInputBorder(),
              ),
              maxLines: null,
              expands: true,
              textAlignVertical: TextAlignVertical.top,
              textCapitalization: TextCapitalization.sentences,
            ),
          ),
        ],
      ),
    ),
  );
}

// ---------------------------------------------------------------- Settings

class SettingsScreen extends StatefulWidget {
  const SettingsScreen({super.key});

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  List<SavedAddress> _addrs = const [];
  String? _inUse;
  final Map<String, AddressTest?> _tests = {}; // null = running
  final _offEmail = TextEditingController();
  int _goal = 0;
  String? _lastSync;
  bool _busy = false;
  StreakRules _rules = const StreakRules();
  int? _streakNow;
  bool _askPhotos = true;
  ShareConsent _consent = ShareConsent.unknown;
  String _shareLast = '';
  int _sharePending = 0;
  double _yogaVolume = defaultYogaVolume;
  bool _yogaMuted = false;
  YogaSounds? _testSounds;

  @override
  void initState() {
    super.initState();
    _init();
  }

  Future<void> _loadYoga() async {
    try {
      final s = YogaPrefs.store;
      _yogaVolume = await s.volume();
      _yogaMuted = await s.muted();
    } catch (_) {}
    if (mounted) setState(() {});
  }

  Future<void> _init() async {
    _loadYoga();
    await _loadAddrs();
    _lastSync = await Api.lastSync();
    _rules = await StreakRules.load();
    if (mounted) setState(() {}); // the Streak entry first
    _currentStreak().then((n) {
      if (mounted) setState(() => _streakNow = n);
    });
    await Game.instance.loadPrefs();
    _goal = await kcalGoal();
    _offEmail.text = await OffApi.contactEmail();
    await _loadShare();
    if (mounted) setState(() {});
  }

  Future<void> _loadShare() async {
    _askPhotos = await ProductPrefs.askPhotos();
    _consent = await ProductPrefs.consent();
    try {
      _shareLast = await ProductPrefs.lastShare();
      _sharePending = await ProductStore.pendingCount();
    } catch (_) {}
  }

  /// Current streak for the Streak entry (null until loaded / no DB).
  Future<int?> _currentStreak() async {
    try {
      final ws = await WorkoutDb.instance.logged();
      final marks = await TimelineRepository.instance.allMarks();
      return computeStreaks(ws, _rules, marks: marks).current;
    } catch (_) {
      return null;
    }
  }

  Future<void> _openStreak() async {
    await Navigator.of(context)
        .push(MaterialPageRoute(builder: (_) => const StreakSettingsScreen()));
    try {
      _rules = await StreakRules.load();
    } catch (_) {}
    _streakNow = await _currentStreak();
    if (mounted) setState(() {});
  }

  /// STREAK: the first, prominent entry (ADDENDUM L) -> the full page.
  Widget _streakEntry() {
    final n = _streakNow;
    return GradientCard(
      key: const ValueKey('settings-streak'),
      margin: const EdgeInsets.only(top: 8),
      onTap: _openStreak,
      child: Row(
        children: [
          const Icon(Icons.local_fire_department, size: 44),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  'Streak',
                  style: TextStyle(fontSize: 20, fontWeight: FontWeight.w800),
                ),
                if (n != null)
                  Text(
                    'Current streak: $n day${n == 1 ? '' : 's'}',
                    style: const TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                Text(
                  rulesSummary(_rules),
                  style: const TextStyle(fontSize: 13),
                ),
              ],
            ),
          ),
          const Icon(Icons.chevron_right, size: 28),
        ],
      ),
    );
  }

  /// Locations (gyms, Home, other) and the machines that live there.
  Widget _locationsEntry() => Card(
    key: const ValueKey('settings-locations'),
    margin: const EdgeInsets.only(top: 16),
    child: Column(
      children: [
        ListTile(
          minTileHeight: 64,
          leading: const Icon(Icons.location_on_outlined),
          title: const Text('Locations'),
          subtitle: const Text(
            'Gyms, Home and other places - gym workouts count for the streak',
          ),
          trailing: const Icon(Icons.chevron_right),
          onTap: () => Navigator.of(context)
              .push(MaterialPageRoute(builder: (_) => const LocationsScreen())),
        ),
        const Divider(height: 1, indent: 16, endIndent: 16),
        ListTile(
          key: const ValueKey('settings-machines'),
          minTileHeight: 64,
          leading: const Icon(Icons.precision_manufacturing_outlined),
          title: const Text('Machines'),
          subtitle: const Text(
            'Equipment per location with weight steps and your settings',
          ),
          trailing: const Icon(Icons.chevron_right),
          onTap: () => Navigator.of(context)
              .push(MaterialPageRoute(builder: (_) => const MachinesScreen())),
        ),
        ValueListenableBuilder<bool>(
          valueListenable: LocationPrefs.yogaAtHome,
          builder: (context, on, _) => SwitchListTile(
            key: const ValueKey('settings-yoga-home'),
            title: const Text('Yoga and home workouts default to Home'),
            value: on,
            onChanged: LocationPrefs.set,
          ),
        ),
      ],
    ),
  );

  /// NFC (ADDENDUM T): status, the open-the-machine switch, paired tags.
  Widget _nfcEntry() => Card(
    key: const ValueKey('settings-nfc'),
    margin: const EdgeInsets.only(top: 16),
    child: ListTile(
      minTileHeight: 64,
      leading: const Icon(Icons.nfc),
      title: const Text('NFC tags'),
      subtitle: const Text('Stickers on machines and at the gym door - they stay on this phone'),
      trailing: const Icon(Icons.chevron_right),
      onTap: () => Navigator.of(context)
          .push(MaterialPageRoute(builder: (_) => const NfcSettingsScreen())),
    ),
  );

  /// Units (ADDENDUM O): kg or lb everywhere weights are shown or typed;
  /// storage always stays kg.
  Widget _unitsCard() => Card(
    key: const ValueKey('units-settings'),
    margin: const EdgeInsets.only(top: 16),
    child: Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
      child: ValueListenableBuilder<WeightUnit>(
        valueListenable: UnitSetting.unit,
        builder: (context, u, _) => Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('Units', style: Theme.of(context).textTheme.titleMedium),
                  Text(
                    'Weights are shown and typed in ${u == WeightUnit.kg ? 'kilograms' : 'pounds'}',
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                ],
              ),
            ),
            SegmentedButton<WeightUnit>(
              key: const ValueKey('units-switch'),
              showSelectedIcon: false,
              segments: const [
                ButtonSegment(value: WeightUnit.kg, label: Text('kg')),
                ButtonSegment(value: WeightUnit.lb, label: Text('lb')),
              ],
              selected: {u},
              onSelectionChanged: (s) => UnitSetting.set(s.first),
            ),
          ],
        ),
      ),
    ),
  );

  /// Reminders (0.11.0): second entry, right after Streak.
  Widget _remindersEntry() => Card(
    key: const ValueKey('settings-reminders'),
    margin: const EdgeInsets.only(top: 8),
    child: ValueListenableBuilder<int>(
      valueListenable: ReminderHub.current.revision,
      builder: (context, _, _) => FutureBuilder<ReminderSettings>(
        future: ReminderHub.current.scheduler.settings(),
        builder: (context, snap) => ListTile(
          minTileHeight: 64,
          leading: const Icon(Icons.notifications_active_outlined),
          title: const Text('Reminders'),
          subtitle: Text(
            snap.data?.enabled ?? false
                ? 'On - your gym time, measurements, goal and streak, widgets'
                : 'Off - your gym time, travel time, home-screen widgets',
          ),
          trailing: const Icon(Icons.chevron_right),
          onTap: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const RemindersScreen())),
        ),
      ),
    ),
  );

  /// Privacy (ADDENDUM M): right after Streak and Reminders.
  Widget _privacyEntry() => Card(
    key: const ValueKey('settings-privacy'),
    margin: const EdgeInsets.only(top: 8),
    child: ListTile(
      minTileHeight: 64,
      leading: const Icon(Icons.lock_outline),
      title: const Text('Privacy'),
      subtitle: const Text(
        'What leaves this phone: everything is off unless you allow it',
      ),
      trailing: const Icon(Icons.chevron_right),
      onTap: () =>
          Navigator.of(context)
              .push(MaterialPageRoute(builder: (_) => const PrivacyScreen())),
    ),
  );

  /// Devices (0.13.0): phones signed in to this account, with Sign out.
  Widget _devicesEntry() => Card(
    key: const ValueKey('settings-devices'),
    margin: const EdgeInsets.only(top: 8),
    child: ListTile(
      minTileHeight: 64,
      leading: const Icon(Icons.devices_outlined),
      title: const Text('Devices'),
      subtitle: const Text('Phones signed in to your account - sign one out'),
      trailing: const Icon(Icons.chevron_right),
      onTap: () => Navigator.of(context)
          .push(MaterialPageRoute(builder: (_) => DevicesScreen(holder: VaultHolder.current))),
    ),
  );

  /// The weekly workout goal (the weekly ring on Today and Progress), stored
  /// on this phone per user.
  Widget _weeklyGoalCard() => ValueListenableBuilder<GamePrefs>(
    valueListenable: Game.instance.prefs,
    builder: (context, p, _) => Card(
      key: const ValueKey('game-settings'),
      margin: const EdgeInsets.only(top: 16),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text('Weekly goal', style: Theme.of(context).textTheme.titleMedium),
            StepperRow(
              key: const ValueKey('game-weekly-goal'),
              label: 'Workouts per week',
              value: '${p.weeklyGoal} workout${p.weeklyGoal == 1 ? '' : 's'}',
              onDec: () => Game.instance.setWeeklyGoal(p.weeklyGoal - 1),
              onInc: () => Game.instance.setWeeklyGoal(p.weeklyGoal + 1),
              onTap: () {},
            ),
          ],
        ),
      ),
    ),
  );

  /// Haptics (ADDENDUM N): master + Timeline switches, device-wide.
  Widget _hapticsCard() {
    final h = Haptics.instance;
    return Card(
      key: const ValueKey('haptics-settings'),
      margin: const EdgeInsets.only(top: 16),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 4),
        child: ListenableBuilder(
          listenable: Listenable.merge([h.enabled, h.timeline]),
          builder: (context, _) => Column(
            children: [
              SwitchListTile(
                key: const ValueKey('haptics-master'),
                title: const Text('Haptics'),
                subtitle: const Text(
                  'Light on tabs, firm on slide to start/stop and the bin',
                ),
                value: h.enabled.value,
                onChanged: h.setEnabled,
              ),
              SwitchListTile(
                key: const ValueKey('haptics-timeline'),
                title: const Text('Timeline haptics'),
                subtitle: const Text(
                  'A tick for each past workout while scrolling, focus snaps',
                ),
                value: h.enabled.value && h.timeline.value,
                onChanged: h.enabled.value ? h.setTimeline : null,
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// Yoga (ADDENDUM P): the yoga language (pose names and the Set / Pose /
  /// Time terms; the rest of the app keeps its language) and the cue sounds'
  /// volume + mute, per user. Applied by the run screen at every cue.
  Widget _yogaCard() {
    final t = Theme.of(context).textTheme;
    final scheme = Theme.of(context).colorScheme;
    return Card(
      key: const ValueKey('yoga-settings'),
      margin: const EdgeInsets.only(top: 16),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 8, 8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text('Yoga language', style: t.titleMedium),
            Padding(
              padding: const EdgeInsets.only(right: 8),
              child: Text(
                'Pose names and Set / Pose / Time on the yoga screens; the rest of the app stays as it is',
                style: t.bodySmall,
              ),
            ),
            const SizedBox(height: 10),
            const Center(child: YogaLanguageBar()),
            const SizedBox(height: 8),
            SwitchListTile(
              key: const ValueKey('yoga-sounds-on'),
              contentPadding: const EdgeInsets.only(right: 8),
              title: const Text('Yoga sounds'),
              subtitle: const Text(
                'A soft drum after each pose, a long bell after each set',
              ),
              value: !_yogaMuted,
              onChanged: (on) {
                setState(() => _yogaMuted = !on);
                YogaPrefs.store.setMuted(!on).catchError((_) {});
              },
            ),
            Row(
              children: [
                Icon(
                  Icons.volume_down,
                  color: _yogaMuted
                      ? scheme.outlineVariant
                      : scheme.onSurfaceVariant,
                ),
                Expanded(
                  child: Slider(
                    key: const ValueKey('yoga-volume'),
                    value: _yogaVolume,
                    label: '${(_yogaVolume * 100).round()}%',
                    divisions: 20,
                    onChanged: _yogaMuted
                        ? null
                        : (v) => setState(() => _yogaVolume = v),
                    onChangeEnd: (v) =>
                        YogaPrefs.store.setVolume(v).catchError((_) {}),
                  ),
                ),
                IconButton(
                  key: const ValueKey('yoga-sound-test'),
                  tooltip: 'Play the drum',
                  onPressed: _yogaMuted
                      ? null
                      : () => (_testSounds ??= AudioYogaSounds(
                          YogaPrefs.store,
                        )).play(YogaCue.drum),
                  icon: const Icon(Icons.play_circle_outline),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  void _setGoal(int v) {
    setState(() => _goal = v.clamp(0, 10000));
    setKcalGoal(_goal).catchError((_) {});
  }

  /// Diet (ADDENDUM I-D): the daily calorie goal.
  Widget _dietCard() => Card(
    key: const ValueKey('diet-settings'),
    margin: const EdgeInsets.only(top: 16),
    child: Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text('Diet goal', style: Theme.of(context).textTheme.titleMedium),
          StepperRow(
            label: 'Goal',
            value: _goal == 0 ? 'none' : '$_goal kcal',
            onDec: () => _setGoal(_goal - 50),
            onInc: () => _setGoal(_goal == 0 ? 2000 : _goal + 50),
            onTap: () {},
          ),
        ],
      ),
    ),
  );

  /// Open Food Facts: optional contact email (never sent unless entered
  /// here), label capture and anonymous product sharing (ADDENDUM J).
  Widget _offCard() => Card(
    key: const ValueKey('off-settings'),
    margin: const EdgeInsets.only(top: 16),
    child: Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            'Open Food Facts',
            style: Theme.of(context).textTheme.titleMedium,
          ),
          const SizedBox(height: 8),
          TextField(
            controller: _offEmail,
            keyboardType: TextInputType.emailAddress,
            autocorrect: false,
            decoration: const InputDecoration(
              labelText: 'Contact email for Open Food Facts (optional)',
              helperText: 'Only sent to Open Food Facts with barcode lookups if you enter it',
              helperMaxLines: 2,
              border: OutlineInputBorder(),
            ),
            onChanged: (v) => OffApi.setContactEmail(v).catchError((_) {}),
          ),
        ],
      ),
    ),
  );

  /// Label capture + anonymous product sharing (ADDENDUM J).
  Widget _productCard() => Card(
    key: const ValueKey('product-settings'),
    margin: const EdgeInsets.only(top: 16),
    child: Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SwitchListTile(
            key: const ValueKey('ask-label-photos'),
            title: const Text('Ask for label photos after scanning'),
            value: _askPhotos,
            onChanged: (v) {
              setState(() => _askPhotos = v);
              ProductPrefs.setAskPhotos(v).catchError((_) {});
            },
          ),
          SwitchListTile(
            key: const ValueKey('share-products'),
            title: const Text('Share product data and photos with my server'),
            subtitle: const Text(
              'Barcode, nutrition, ingredients, label photos. Never your diary.',
            ),
            value: _consent == ShareConsent.allowed,
            onChanged: (v) async {
              final c = v ? await askShareConsent(context) : ShareConsent.never;
              if (!v) await ProductPrefs.setConsent(c).catchError((_) {});
              if (mounted) setState(() => _consent = c);
            },
          ),
          ValueListenableBuilder<({int done, int total})?>(
            valueListenable: ProductStore.progress,
            builder: (context, p, _) => Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: p == null
                  ? Text(
                      [
                        if (_shareLast.isNotEmpty) 'Last: $_shareLast',
                        if (_sharePending > 0)
                          '$_sharePending product(s) waiting to share',
                      ].join('\n'),
                      style: Theme.of(context).textTheme.bodySmall,
                    )
                  : LinearProgressIndicator(
                      value: p.total == 0 ? null : p.done / p.total,
                    ),
            ),
          ),
        ],
      ),
    ),
  );

  Widget _about() => Padding(
    key: const ValueKey('settings-about'),
    padding: const EdgeInsets.only(top: 16),
    child: Text(
      'About: Gym Buddy is a personal app that syncs only with your own server. '
      'Barcode nutrition: ${OffApi.attribution}, openfoodfacts.org.',
      style: Theme.of(context).textTheme.bodySmall,
    ),
  );

  @override
  void dispose() {
    _testSounds?.dispose();
    _offEmail.dispose();
    _list.dispose();
    super.dispose();
  }

  final _list = ScrollController();
  final _problemReportsKey = GlobalKey();

  /// Diagnostics' link back here: scrolls to the 'Send problem reports' row
  /// (Privacy and backup). The list builds lazily, so it first steps up
  /// until the row is built, then brings it into view.
  Future<void> _showProblemReports() async {
    for (var i = 0; i < 60 && mounted && _problemReportsKey.currentContext == null; i++) {
      if (!_list.hasClients) return;
      final pos = _list.position;
      final up = (pos.pixels - pos.viewportDimension * 0.8).clamp(pos.minScrollExtent, pos.maxScrollExtent);
      if (up == pos.pixels) break;
      pos.jumpTo(up);
      await WidgetsBinding.instance.endOfFrame;
    }
    final c = _problemReportsKey.currentContext;
    if (c != null && c.mounted) {
      await Scrollable.ensureVisible(c, alignment: 0.1, duration: const Duration(milliseconds: 250));
    }
  }

  Future<void> _loadAddrs() async {
    try {
      _addrs = await ServerAddresses.list();
      _inUse = await ServerAddresses.inUse();
    } catch (_) {}
    if (mounted) setState(() {});
  }

  Future<void> _testAddr(SavedAddress a) async {
    setState(() => _tests[a.url] = null);
    final r = await ServerAddresses.test(a.url);
    if (!mounted) return;
    setState(() => _tests[a.url] = r);
  }

  Future<void> _prefer(SavedAddress a) async {
    await ServerAddresses.setPreferred(a.url);
    await _loadAddrs();
  }

  Future<void> _removeAddr(SavedAddress a) async {
    await ServerAddresses.remove(a.url);
    _tests.remove(a.url);
    await _loadAddrs();
  }

  Future<void> _addManual() async {
    final r = await QrConnect.enterManually(
      context,
      asPreferred: _addrs.isEmpty,
      prefill: false,
    );
    if (r == null || !mounted) return;
    await _loadAddrs();
    if (mounted && r.status != ConnectStatus.cancelled) {
      r.canRetry
          ? _rescanSnack(context, r.message)
          : _snack(context, r.message);
    }
  }

  Widget _addressTile(SavedAddress a, int i) {
    final test = _tests[a.url];
    final running = _tests.containsKey(a.url) && test == null;
    final inUse = a.url == _inUse;
    return Column(
      key: ValueKey('addr-$i'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ListTile(
          leading: Icon(switch (a.kind) {
            AddressKind.lan => Icons.wifi,
            AddressKind.tailscale => Icons.public,
            AddressKind.public => Icons.language,
            AddressKind.manual => Icons.link,
            AddressKind.tunnel => Icons.cloud_outlined,
          }),
          title: Text(a.hostPort),
          subtitle: Text(
            [
              kindLabel(a.kind),
              if (i == 0) 'preferred',
              if (inUse) 'in use',
              if (running) 'testing...' else if (test != null) test.message,
            ].join(' - '),
            key: ValueKey('addr-info-$i'),
          ),
          trailing: inUse ? const Icon(Icons.check_circle, size: 20) : null,
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8),
          child: Row(
            children: [
              Expanded(
                child: TextButton(
                  key: ValueKey('addr-test-$i'),
                  onPressed: running ? null : () => _testAddr(a),
                  child: const Text('Test'),
                ),
              ),
              if (i != 0)
                Expanded(
                  child: TextButton(
                    key: ValueKey('addr-prefer-$i'),
                    onPressed: () => _prefer(a),
                    child: const Text('Preferred'),
                  ),
                ),
              Expanded(
                child: TextButton(
                  key: ValueKey('addr-remove-$i'),
                  onPressed: () => _removeAddr(a),
                  child: const Text('Remove'),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _serverCard() {
    final cur = _inUse == null ? null : hostPortOf(_inUse!);
    return Card(
      key: const ValueKey('server-settings'),
      margin: const EdgeInsets.only(top: 8, bottom: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          ListTile(
            leading: const Icon(Icons.dns_outlined),
            title: Text(
              cur == null ? 'No server connected' : 'Connected to $cur',
            ),
            subtitle: const Text(
              'Wi-Fi is used at home, Anywhere when you are away. '
              'The app picks the one that works.',
            ),
          ),
          for (var i = 0; i < _addrs.length; i++) ...[
            const Divider(height: 1),
            _addressTile(_addrs[i], i),
          ],
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 12),
            child: Text(
              addressHint,
              key: const ValueKey('address-hint'),
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _scan() async {
    final r = await QrConnect.scanAndConnect(
      context,
      asPreferred: _addrs.isEmpty,
    );
    if (r == null || !mounted) return;
    await _loadAddrs();
    if (!mounted) return;
    if (r.status == ConnectStatus.cancelled) return;
    r.canRetry ? _rescanSnack(context, r.message) : _snack(context, r.message);
    setState(() {});
  }

  /// Saves the URL, then runs [action] and shows its result.
  Future<void> _run(Future<String> Function() action) async {
    setState(() => _busy = true);
    try {
      final msg = await action();
      if (mounted) _snack(context, msg);
    } catch (e) {
      if (mounted) {
        looksUnreachable(e)
            ? _rescanSnack(
                context,
                'Cannot reach the server. If its address changed, scan the QR again.',
              )
            : _snack(context, 'Error: $e');
      }
    }
    _lastSync = await Api.lastSync();
    await _loadAddrs();
    await _loadShare();
    if (mounted) setState(() => _busy = false);
  }

  Future<String> _checkUpdate() async {
    final u = await Updater.check();
    if (u == null) return 'Up to date (build ${await Updater.myBuild()})';
    if (mounted) showUpdateDialog(context, u);
    return 'Update available ${u.label}';
  }

  /// One of the six section headers (G1-A): a title and one plain line.
  Widget _section(String id, String title, String subtitle, {bool first = false}) {
    final t = Theme.of(context).textTheme;
    final cs = Theme.of(context).colorScheme;
    return Semantics(
      header: true,
      child: Padding(
        key: ValueKey('settings-section-$id'),
        padding: EdgeInsets.fromLTRB(4, first ? 4 : 32, 4, 4),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(title, style: t.titleLarge?.copyWith(color: cs.primary, fontWeight: FontWeight.w700)),
            const SizedBox(height: 2),
            Text(subtitle, style: t.bodyMedium?.copyWith(color: cs.onSurfaceVariant)),
          ],
        ),
      ),
    );
  }

  /// Backup (G1-A): the status line that used to be the strip on every main
  /// screen; a problem shows here in the error colour. Opens Data activity.
  Widget _backupEntry() {
    final holder = VaultHolder.current;
    return Card(
      key: const ValueKey('settings-backup'),
      margin: const EdgeInsets.only(top: 8),
      child: ValueListenableBuilder<VaultStatus>(
        valueListenable: holder.status,
        builder: (context, st, _) {
          final problem = st.state == VaultState.error || st.state == VaultState.revoked;
          final cs = Theme.of(context).colorScheme;
          return ListTile(
            minTileHeight: 64,
            leading: Icon(indicatorIcon(st.state), color: problem ? cs.error : null),
            title: const Text('Encrypted backup and data activity'),
            subtitle: Text(
              indicatorText(st, DateTime.now()),
              key: const ValueKey('settings-backup-status'),
              style: problem ? TextStyle(color: cs.error, fontWeight: FontWeight.w600) : null,
            ),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => Navigator.of(context)
                .push(MaterialPageRoute(builder: (_) => DataActivityScreen(holder: holder))),
          );
        },
      ),
    );
  }

  /// 'Send problem reports' (D2-A): Off / Ask each time / Always. The only
  /// place to change it (Diagnostics shows it read-only with a link here).
  Widget _problemReportsCard() => Card(
    key: const ValueKey('settings-problem-reports'),
    margin: const EdgeInsets.only(top: 8),
    child: KeyedSubtree(key: _problemReportsKey, child: _problemReportsBody()),
  );

  Widget _problemReportsBody() => Padding(
    padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
    child: ValueListenableBuilder<SendMode>(
      valueListenable: DiagPrefs.mode,
      builder: (context, m, _) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text('Send problem reports', style: Theme.of(context).textTheme.titleMedium),
          Text(
            'Crash and error reports, to your own server only. No food, workouts or names.',
            style: Theme.of(context).textTheme.bodySmall,
          ),
          const SizedBox(height: 10),
          SegmentedButton<SendMode>(
            key: const ValueKey('settings-problem-reports-mode'),
            showSelectedIcon: false,
            segments: [
              for (final s in SendMode.values) ButtonSegment(value: s, label: Text(sendModeLabels[s]!)),
            ],
            selected: {m},
            onSelectionChanged: (s) => Diagnostics.setMode(s.first),
          ),
        ],
      ),
    ),
  );

  /// Feedback (ideas and bugs for the server owner).
  Widget _feedbackEntry() => Card(
    key: const ValueKey('settings-feedback'),
    margin: const EdgeInsets.only(top: 8),
    child: ListTile(
      minTileHeight: 64,
      leading: const Icon(Icons.feedback_outlined),
      title: const Text('Feedback'),
      subtitle: const Text('Ideas and bugs for the server owner'),
      trailing: const Icon(Icons.chevron_right),
      onTap: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const FeedbackScreen())),
    ),
  );

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Settings')),
    body: ListView(
      key: const ValueKey('settings-list'),
      controller: _list,
      padding: const EdgeInsets.all(16),
      children: [
        // G1-A (0.17.0): one scrolling screen, six sections in this order,
        // every item in one place only.
        // (1) Account and server
        _section('account', 'Account and server', 'Your server, sync and app updates', first: true),
        _serverCard(),
        FilledButton.icon(
          style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(52)),
          onPressed: _busy ? null : _scan,
          icon: const Icon(Icons.qr_code_scanner),
          label: Text(
            _addrs.isEmpty ? 'Scan QR to connect' : 'Add address by QR',
          ),
        ),
        const SizedBox(height: 8),
        OutlinedButton.icon(
          key: const ValueKey('add-address-manual'),
          style: OutlinedButton.styleFrom(
            minimumSize: const Size.fromHeight(48),
          ),
          onPressed: _busy ? null : _addManual,
          icon: const Icon(Icons.edit),
          label: const Text('Add address manually'),
        ),
        // 0.13.0: the phones signed in to this account (Sign out).
        _devicesEntry(),
        const SizedBox(height: 16),
        Text('Last sync: ${_lastSync ?? 'never'}'),
        const SizedBox(height: 4),
        Text(
          'Sync sends feedback and only the data you allowed in Privacy.',
          style: Theme.of(context).textTheme.bodySmall,
        ),
        const SizedBox(height: 8),
        FilledButton.icon(
          key: const ValueKey('settings-sync-now'),
          onPressed: _busy ? null : () => _run(Api.sync),
          icon: const Icon(Icons.sync),
          label: const Text('Sync now'),
        ),
        const SizedBox(height: 8),
        OutlinedButton.icon(
          key: const ValueKey('settings-test-connection'),
          onPressed: _busy ? null : () => _run(Api.health),
          icon: const Icon(Icons.wifi_tethering),
          label: const Text('Test connection'),
        ),
        const SizedBox(height: 8),
        if (_busy) const LinearProgressIndicator(),
        ValueListenableBuilder<MediaProgress?>(
          valueListenable: MediaStore.instance.progress,
          builder: (context, p, _) => p == null
              ? const SizedBox.shrink()
              : Padding(
                  padding: const EdgeInsets.only(top: 6),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Text('Uploading ${p.kind} ${p.done + 1} of ${p.total}'),
                      LinearProgressIndicator(
                        value: p.total == 0 ? null : p.done / p.total,
                      ),
                    ],
                  ),
                ),
        ),
        // Google Play build: no update buttons and no 'Update automatically'
        // (Google Play updates the app); the sideload build is unchanged.
        if (Distribution.selfUpdate) ...[
        const SizedBox(height: 8),
        OutlinedButton.icon(
          key: const ValueKey('settings-check-update'),
          onPressed: _busy ? null : () => _run(_checkUpdate),
          icon: const Icon(Icons.system_update),
          label: const Text('Check for update'),
        ),
        ValueListenableBuilder<UpdateInfo?>(
          valueListenable: Updater.available,
          builder: (context, u, _) => u == null
              ? const SizedBox.shrink()
              : Card(
                  margin: const EdgeInsets.only(top: 12),
                  child: Padding(
                    padding: const EdgeInsets.all(16),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        UpdateDetails(u),
                        const SizedBox(height: 12),
                        FilledButton.icon(
                          onPressed: () => showUpdateDialog(context, u),
                          icon: const Icon(Icons.download),
                          label: Text('Update to latest v${u.version}'),
                        ),
                      ],
                    ),
                  ),
                ),
        ),
        // 0.17.0: 'Update automatically' (default on).
        const AutoUpdateTile(),
        ],
        // (2) Privacy and backup
        _section('privacy', 'Privacy and backup', 'What leaves this phone, your backup and its recovery'),
        _privacyEntry(),
        _backupEntry(),
        // 0.13.1: Practice now / Change PIN / object / Add recovery words
        // (shown once this phone holds the backup key).
        RecoverySettingsCard(holder: VaultHolder.current),
        _problemReportsCard(),
        // Google Play account deletion: 'Delete my account' (server account) or
        // 'Delete all data on this phone' (the phone-only profile).
        const DeleteAccountEntry(),
        // (3) Training
        _section('training', 'Training', 'Streak, goals, reminders and where you train'),
        _streakEntry(),
        _weeklyGoalCard(),
        _remindersEntry(),
        _unitsCard(),
        _locationsEntry(),
        _nfcEntry(),
        _yogaCard(),
        // (4) Food
        _section('food', 'Food', 'Your diet goal, the food menu and product data'),
        _dietCard(),
        const MenuSettingsEntry(), // ADDENDUM F2: Settings > Menu
        _offCard(),
        _productCard(),
        // (5) App feel
        _section('feel', 'App feel', 'How the app feels in your hand'),
        _hapticsCard(),
        // (6) Help and feedback
        _section('help', 'Help and feedback', 'Problem reports, ideas and bugs, about the app'),
        // 0.16.0: Settings > Diagnostics (problem reports); its read-only
        // 'Send problem reports' line links back to the row above.
        DiagnosticsSettingsEntry(onShowSetting: _showProblemReports),
        _feedbackEntry(),
        _about(),
      ],
    ),
  );
}
