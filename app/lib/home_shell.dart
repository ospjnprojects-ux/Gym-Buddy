import 'dart:async';

import 'package:flutter/material.dart';

import 'api.dart';
import 'auth.dart';
import 'auto_update/auto_update.dart';
import 'auto_update/auto_update_policy.dart' show UpdateTrigger;
import 'auto_update/update_entry.dart' show attachAutoUpdateChannel;
import 'db.dart' show Scope;
import 'diet_screen.dart';
import 'distribution.dart';
import 'drag_delete.dart';
import 'equipment_migration.dart';
import 'feedback_screen.dart';
import 'game/game_service.dart';
import 'gems/gem_store.dart';
import 'gym.dart';
import 'gyms_screen.dart';
import 'haptics.dart';
import 'location_prefs.dart';
import 'machines_screen.dart';
import 'nfc_router.dart';
import 'nfc_scan.dart';
import 'nfc_settings.dart';
import 'nfc_store.dart' show CurrentLocation;
import 'nfc_ui.dart';
import 'units.dart';
import 'progress_screen.dart';
import 'checkin_flow.dart' show CheckinPart;
import 'reminders_ui/reminder_hub.dart';
import 'reminders_ui/reminder_permission.dart' show maybeAutoPrompt;
import 'reminders_ui/reminder_routes.dart';
import 'screens.dart';
import 'sessions_library.dart';
import 'update_ui.dart';
import 'updater.dart';
import 'vault_ui/pin_practice.dart' show PracticeCard;
import 'vault_ui/restore_flow.dart' show RestoreOfferScreen;
import 'vault_ui/vault_holder.dart';
import 'vault_ui/vault_widgets.dart' show showAskBeforeSendSheet;
import 'version_policy.dart';
import 'today_screen.dart';
import 'workout_widgets.dart';
import 'yoga_terms.dart';

/// Users whose Home location + legacy-equipment migration already ran in this
/// process (it is idempotent; this only avoids repeating the work).
final _equipmentReady = <String>{};

/// After login (ADDENDUM O): make sure the Home location exists, then turn
/// the legacy free-text equipment into machines once. Never throws.
Future<void> runEquipmentSetup() async {
  final uid = Scope.uid;
  if (!_equipmentReady.add(uid)) return;
  try {
    await GymDb.instance.ensureHome();
    await migrateLegacyEquipment();
  } catch (_) {
    _equipmentReady.remove(uid); // no DB yet: try again next time
  }
}

/// Signed-in home: bottom NavigationBar with Timeline / Progress / Diet /
/// More (ADDENDUM L, N: the sessions library lives under More, workout
/// history is the past of the Timeline; the tab was called Today until
/// 0.7.4, code identifiers keep that name). The update banner sits above every
/// tab; one DustbinScope covers the tabs so hold-drag delete works on Today.
class HomeShell extends StatefulWidget {
  const HomeShell({super.key, this.initialTab = 0});
  final int initialTab;

  @override
  State<HomeShell> createState() => _HomeShellState();
}

class _HomeShellState extends State<HomeShell> with WidgetsBindingObserver {
  late int _tab = widget.initialTab;

  @override
  void initState() {
    super.initState();
    // A stored "update required" stays until this build is new enough.
    Api.appBuild().then(VersionGate.restore).catchError((_) {});
    // 0.17.0 (G1-A): automatic updates. Looks now (never blocks; a newer
    // build shows as a banner), on return to the app and in the background;
    // leaving the app installs a verified update; the notes show once after.
    WidgetsBinding.instance.addObserver(this);
    attachAutoUpdateChannel();
    AutoUpdate.instance.foreground = true;
    AutoUpdate.instance.run(UpdateTrigger.appStart);
    Game.instance.loadPrefs(force: true).catchError((_) => const GamePrefs()); // per user
    Haptics.instance.load(); // the two haptics switches (Settings)
    Gems.instance.refresh(); // 0.13.2: the gem balance of this user (header chip)
    UnitSetting.load(); // kg / lb (Settings)
    LocationPrefs.load(); // yoga / home workouts default to Home
    YogaPrefs.load().catchError((_) {}); // yoga language (per user)
    runEquipmentSetup();
    // Encrypted backup (0.13.0): status for the header, automatic runs while
    // the app is open, and the "Ask me before each send" sheet.
    _vault.askUi = (plan) async {
      if (!mounted) return false;
      final t = _vault.transport;
      return showAskBeforeSendSheet(context, plan, address: t is LiveVaultTransport ? t.baseUrl : null);
    };
    _vault.start().catchError((Object e) => debugPrint('backup: ${e.runtimeType}'));
    // NFC (ADDENDUM T): signed in = unlocked; a sticker that launched the app
    // (or arrived while locked) is delivered now to the scan handler.
    CurrentLocation.restore().catchError((_) {});
    NfcPrefs.load();
    _nfc = NfcScanHandler(context);
    NfcIntake.instance.attach(_onNfc).catchError((_) {});
    NfcIntake.instance.start().then((_) => NfcIntake.instance.unlock()).catchError((_) {});
    // Reminders + widgets (0.11.0): tick handler, widget snapshot, schedule,
    // presence, notification actions; their UI part arrives as an intent.
    ReminderHub.intents.addListener(_onIntent);
    ReminderHub.current.attach();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _onIntent();
      _askForNotifications();
      _showWhatsNew();
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    AutoUpdate.instance.onLifecycle(state);
  }

  /// Once after an update: what changed (notes kept before installing).
  Future<void> _showWhatsNew() async {
    final n = await AutoUpdate.instance.takeNotesAfterUpdate();
    if (n == null || !mounted || VersionGate.required.value != null) return;
    await showWhatsNew(context, n);
  }

  /// 0.12.3: reminders are on by default; once a week at most, when Android
  /// does not allow notifications yet, the friendly permission sheet (never
  /// over a deep link, an update gate or a workout).
  Future<void> _askForNotifications() async {
    await WidgetsBinding.instance.endOfFrame;
    if (!mounted || ReminderHub.intents.value != null || VersionGate.required.value != null) return;
    await maybeAutoPrompt(context, ReminderHub.current);
  }

  /// Bumped to open the Diet tab with its add sheet (daily check deep link);
  /// the sheet opens once, not every time the tab is shown again.
  int _dietAdd = 0;
  bool _dietAddPending = false;

  /// A notification / widget interaction: the Timeline handles start, skip
  /// and plain taps (it opens on its tab); check-ins open right here.
  void _onIntent() {
    final i = ReminderHub.intents.value;
    if (i == null || !mounted) return;
    switch (i.kind) {
      case ReminderIntentKind.checkinWeight || ReminderIntentKind.checkinPhoto:
        ReminderHub.intents.value = null;
        openReminderCheckin(
          context,
          i.kind == ReminderIntentKind.checkinWeight ? CheckinPart.weight : CheckinPart.photo,
        );
      case ReminderIntentKind.timeline:
        ReminderHub.intents.value = null;
        if (_tab != 0) setState(() => _tab = 0);
      case ReminderIntentKind.dietAdd:
        ReminderHub.intents.value = null;
        setState(() {
          _tab = 2;
          _dietAdd++;
          _dietAddPending = true;
        });
        WidgetsBinding.instance.addPostFrameCallback((_) => _dietAddPending = false);
      case ReminderIntentKind.start || ReminderIntentKind.skip:
        // The Timeline consumes it once it has loaded.
        if (_tab != 0) setState(() => _tab = 0);
    }
  }

  late final NfcScanHandler _nfc;

  /// Waits for the current frame (a cold-start tag may arrive while the
  /// first frame is still being built), then shows the result. Not awaited
  /// to the end: an open sheet must not hold back the next sticker.
  Future<void> _onNfc(NfcResult r) async {
    await WidgetsBinding.instance.endOfFrame;
    if (!mounted) return;
    unawaited(_nfc.handle(r).catchError((Object e) => debugPrint('NFC: $e')));
  }

  final VaultHolder _vault = VaultHolder.current;

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _vault.stop();
    _vault.askUi = null;
    ReminderHub.intents.removeListener(_onIntent);
    ReminderHub.peek?.detach();
    NfcIntake.instance.lock();
    if (NfcIntake.instance.onResult == _onNfc) NfcIntake.instance.onResult = null;
    super.dispose();
  }

  // Tabs are rebuilt on every switch so each shows fresh data (e.g. after
  // a sync from Settings or a session edited from More).
  Widget get _body => switch (_tab) {
    1 => const ProgressScreen(key: ValueKey('tab-progress')),
    2 => DietScreen(key: ValueKey(_dietAdd == 0 ? 'tab-diet' : 'tab-diet-$_dietAdd'), openAdd: _dietAddPending),
    3 => const MoreScreen(key: ValueKey('tab-more')),
    _ => const TodayScreen(key: ValueKey('tab-today')),
  };

  @override
  Widget build(BuildContext context) => ValueListenableBuilder<int?>(
    valueListenable: VersionGate.required,
    builder: (context, req, _) => req != null ? const UpdateRequiredScreen() : _home(context),
  );

  // NFC-aware: a sticker tapped on any tab is handled (reader mode is on only
  // while this shell, a workout page or another NFC-aware page is visible).
  Widget _home(BuildContext context) => NfcForeground(
    child: DustbinScope(
      child: Scaffold(
        body: ListenableBuilder(
          listenable: Listenable.merge([Updater.available, _vault.restoreBanner]),
          // Same tree shape with or without a banner, so the tab keeps its
          // state when a banner appears/disappears. 0.17.0 (G1-A): no backup
          // strip and no gem chip up here any more (backup state lives in
          // Settings > Privacy and backup and Data activity; rubies on the
          // Progress tab).
          builder: (context, child) {
            final u = Updater.available.value;
            final restore = _vault.restoreBanner.value;
            final top = u != null || restore;
            return Column(
              children: [
                top
                    ? SafeArea(
                        bottom: false,
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            if (u != null) const UpdateBanner(),
                            if (restore) VaultHeader(holder: _vault),
                          ],
                        ),
                      )
                    : const SizedBox.shrink(),
                Expanded(
                  // A banner above already consumed the status-bar inset.
                  child: MediaQuery.removePadding(context: context, removeTop: top, child: child!),
                ),
              ],
            );
          },
          // 0.13.1: the gentle "Practise your backup PIN" card, Timeline only.
          child: _tab == 0
              ? Column(
                  children: [
                    PracticeCard(holder: _vault),
                    Expanded(child: _body),
                  ],
                )
              : _body,
        ),
        bottomNavigationBar: NavigationBar(
          selectedIndex: _tab,
          onDestinationSelected: (i) {
            if (i != _tab) Haptics.play(HapticEvent.tab); // tabs: LIGHT
            Gems.instance.refresh(); // cheap; picks up a restore or a sync
            setState(() => _tab = i);
          },
          destinations: const [
            NavigationDestination(
              icon: Icon(Icons.view_timeline_outlined),
              selectedIcon: Icon(Icons.view_timeline),
              label: 'Timeline',
            ),
            NavigationDestination(
              icon: Icon(Icons.show_chart_outlined),
              selectedIcon: Icon(Icons.show_chart),
              label: 'Progress',
            ),
            NavigationDestination(
              icon: Icon(Icons.restaurant_outlined),
              selectedIcon: Icon(Icons.restaurant),
              label: 'Diet',
            ),
            NavigationDestination(icon: Icon(Icons.menu), selectedIcon: Icon(Icons.menu_open), label: 'More'),
          ],
        ),
      ),
    ),
  );
}

/// Everything beyond the three main tabs: Sessions (the library), Gyms,
/// Feedback, Notes, Settings (Streak, then Privacy), updates,
/// placeholders and the account (logout).
class MoreScreen extends StatelessWidget {
  const MoreScreen({super.key});

  void _push(BuildContext context, Widget page) => Navigator.of(context).push(MaterialPageRoute(builder: (_) => page));

  Future<void> _checkUpdate(BuildContext context) async {
    try {
      final u = await Updater.check();
      final build = await Updater.myBuild();
      if (!context.mounted) return;
      if (u == null) {
        snack(context, 'Up to date (build $build)');
      } else {
        showUpdateDialog(context, u);
      }
    } catch (e) {
      if (context.mounted) snack(context, 'Update check failed: $e');
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    Widget item(IconData icon, String title, VoidCallback onTap, [String? sub]) => ListTile(
      minTileHeight: 56,
      leading: Icon(icon),
      title: Text(title),
      subtitle: sub == null ? null : Text(sub),
      trailing: const Icon(Icons.chevron_right),
      onTap: onTap,
    );

    return Scaffold(
      appBar: AppBar(title: const Text('More')),
      body: ListView(
        padding: const EdgeInsets.only(bottom: 16),
        children: [
          Card(
            margin: const EdgeInsets.fromLTRB(12, 4, 12, 8),
            child: ListTile(
              leading: const CircleAvatar(child: Icon(Icons.person)),
              title: Text(Session.user?.username ?? '', style: t.titleMedium),
              subtitle: Text(
                Session.localOnly
                    ? 'Gym Buddy - on this phone only'
                    : (Session.offline ? 'Gym Buddy - offline login' : 'Gym Buddy'),
              ),
            ),
          ),
          item(
            Icons.auto_awesome_motion,
            'Sessions',
            () => _push(context, const SessionsLibraryScreen()),
            'Your reusable plans: create, edit, start, schedule',
          ),
          item(
            Icons.location_on_outlined,
            'Locations',
            () => _push(context, const LocationsScreen()),
            'Gyms, Home and other places',
          ),
          item(
            Icons.precision_manufacturing_outlined,
            'Machines',
            () => _push(context, const MachinesScreen()),
            'Your equipment per location, weight steps, settings',
          ),
          item(
            Icons.feedback_outlined,
            'Feedback',
            () => _push(context, const FeedbackScreen()),
            'Ideas and bugs for the server owner',
          ),
          item(Icons.note_alt, 'Notes', () => _push(context, const NotesScreen())),
          item(
            Icons.settings,
            'Settings',
            () => _push(context, const SettingsScreen()),
            'Server and updates, privacy and backup, training, food, help',
          ),
          // Google Play build: Google Play updates the app (no check here).
          if (Distribution.selfUpdate)
            ValueListenableBuilder<UpdateInfo?>(
              valueListenable: Updater.available,
              builder: (context, u, _) => u == null
                  ? item(Icons.system_update, 'Check for update', () => _checkUpdate(context))
                  : item(
                      Icons.system_update,
                      'Update available ${u.label}',
                      () => showUpdateDialog(context, u),
                      'Tap to see what changed and update',
                    ),
            ),
          const Divider(),
          item(
            Icons.directions_run,
            'Activity / GPS',
            () => snack(context, 'Activity / GPS is coming soon'),
            'Coming soon',
          ),
          item(
            Icons.nfc,
            'NFC tags',
            () => _push(context, const NfcSettingsScreen()),
            'Stickers on machines and at the gym door',
          ),
          const Divider(),
          item(Icons.logout, 'Logout', () async {
            if (await confirm(context, 'Log out?', ok: 'Logout')) await Session.logout();
          }, 'Your data stays on this phone'),
        ],
      ),
    );
  }
}

/// The "restore" banner after Skip, at the top of the main screens. 0.17.0
/// (G1-A): the backup status strip that used to sit here was removed; the
/// status is in Settings > Privacy and backup ([BackupSettingsEntry]) and
/// on the Data activity screen.
class VaultHeader extends StatelessWidget {
  const VaultHeader({super.key, required this.holder});
  final VaultHolder holder;

  @override
  Widget build(BuildContext context) => Column(
    mainAxisSize: MainAxisSize.min,
    children: [
      ValueListenableBuilder<bool>(
        valueListenable: holder.restoreBanner,
        builder: (context, show, _) => !show
            ? const SizedBox.shrink()
            : MaterialBanner(
                key: const ValueKey('restore-banner'),
                content: const Text('Your server has an encrypted backup of this account.'),
                leading: const Icon(Icons.settings_backup_restore),
                actions: [
                  TextButton(
                    style: TextButton.styleFrom(minimumSize: const Size(48, 48)),
                    onPressed: () => holder.setRestoreSkipped(false),
                    child: const Text('Hide'),
                  ),
                  TextButton(
                    style: TextButton.styleFrom(minimumSize: const Size(48, 48)),
                    onPressed: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => RestoreOfferScreen(holder: holder))),
                    child: const Text('Restore'),
                  ),
                ],
              ),
      ),
    ],
  );
}
