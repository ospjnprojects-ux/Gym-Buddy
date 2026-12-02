// ONE app-level owner of the encrypted backup (ADDENDUM Z): builds the
// VaultSync for the signed-in user with the real HTTP transport (saved server
// address + Bearer token), runs it automatically while the app is open,
// mirrors its status for the header indicator, shows the ongoing
// notification for long uploads, asks before each send when the user wants
// that, and turns 401 device_revoked into the revoked screen.
//
// Registered in test/test_support.dart ([VaultHolder.resetForTests]).
// ignore_for_file: prefer_initializing_formals
import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/widgets.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite/sqflite.dart';

import '../api.dart';
import '../auth.dart';
import '../db.dart';
import '../server_addresses.dart';
import '../sync_permissions.dart';
import '../vault/bip39.dart';
import '../vault/crypto.dart';
import '../vault/item_codec.dart';
import '../vault/key_manager.dart';
import '../vault/recovery.dart';
import '../vault/restore.dart';
import '../vault/status.dart';
import '../vault/transport.dart';
import '../vault/vault_store.dart';
import '../vault/vault_sync.dart';
import 'practice_store.dart';
import 'vault_native.dart';

/// Old readable-sync category -> the backup category that now carries it.
const oldSyncToVault = <String, VaultCategory>{
  syncWorkouts: VaultCategory.workouts,
  syncSessions: VaultCategory.sessions,
  syncNotes: VaultCategory.notes,
  syncGyms: VaultCategory.places,
  syncMachines: VaultCategory.places,
  syncDayMarks: VaultCategory.streaks,
  syncFood: VaultCategory.food,
  syncExerciseDefs: VaultCategory.library,
};

/// Old sync categories that must NOT go readable to the server any more
/// because the encrypted backup is on for them. Feedback is never here.
Set<String> vaultedOldCategories(VaultSettings s) => !s.enabled
    ? const {}
    : {
        for (final e in oldSyncToVault.entries)
          if (s.covers(e.value)) e.key,
      };

/// The transport on the address that works right now (Wi-Fi or Anywhere),
/// with the Bearer token of the open session. Every path is HttpVaultTransport's.
class LiveVaultTransport implements VaultTransport {
  LiveVaultTransport();
  String _base = '';
  HttpVaultTransport? _http;

  /// Picks the address (call before a run so [host] is right in the log and
  /// in the "about to send" sheet).
  Future<HttpVaultTransport> resolve() async {
    final base = await ServerAddresses.active();
    if (base != _base || _http == null) {
      _base = base;
      _http = HttpVaultTransport(baseUrl: base, headers: () => Api.authHeaders());
    }
    return _http!;
  }

  Future<HttpVaultTransport> _t() async {
    try {
      return await resolve();
    } catch (_) {
      throw const VaultTransportException(VaultErrorKind.offline, 'No server address reachable');
    }
  }

  @override
  String get host => _http?.host ?? Uri.tryParse(_base)?.authority ?? '';

  /// Full address for the "about to send" sheet (scheme shows http vs https).
  String get baseUrl => _base;

  @override
  Future<PutResult> putItems(List<VaultBlob> items) async => (await _t()).putItems(items);
  @override
  Future<ChangesPage> changes({required int since, int limit = 200}) async =>
      (await _t()).changes(since: since, limit: limit);
  @override
  Future<int> mediaLength(String id) async => (await _t()).mediaLength(id);
  @override
  Future<void> putMedia(String id, {required int offset, required int end, required int total, required Stream<List<int>> body}) async =>
      (await _t()).putMedia(id, offset: offset, end: end, total: total, body: body);
  @override
  Future<void> purge() async => (await _t()).purge();
  @override
  Stream<List<int>> getMedia(String id, {int offset = 0}) async* {
    yield* (await _t()).getMedia(id, offset: offset);
  }

  @override
  Future<VaultStats> stats() async => (await _t()).stats();
  @override
  Future<List<VaultDevice>> devices() async => (await _t()).devices();
  @override
  Future<void> revokeDevice(String id) async => (await _t()).revokeDevice(id);
}

/// The recovery package wire (ADDENDUM Z2) on the address that works right
/// now, with the Bearer token of the open session. Paths and field names are
/// HttpRecoveryTransport's only.
class LiveRecoveryTransport implements RecoveryTransport {
  LiveRecoveryTransport();
  String _base = '';
  HttpRecoveryTransport? _http;

  Future<HttpRecoveryTransport> _t() async {
    final String base;
    try {
      base = await ServerAddresses.active();
    } catch (_) {
      throw const RecoveryTransportException(RecoveryErrorKind.offline);
    }
    if (base != _base || _http == null) {
      _base = base;
      _http = HttpRecoveryTransport(baseUrl: base, headers: () => Api.authHeaders());
    }
    return _http!;
  }

  @override
  Future<int> putRecovery(RecoveryUpload u) async => (await _t()).putRecovery(u);
  @override
  Future<RecoveryPackage> unlock(Uint8List authToken) async => (await _t()).unlock(authToken);
  @override
  Future<RecoveryRemoteStatus> recoveryStatus() async => (await _t()).recoveryStatus();
  @override
  Future<void> deleteRecovery(Uint8List proof) async => (await _t()).deleteRecovery(proof);
}

/// What the UI shows about recovery, read from this phone only (no network):
/// whether the key is here, whether a PIN + object was set on this phone
/// (the local verifier exists) and whether the user saved the 24 words.
class RecoveryState {
  const RecoveryState({this.hasKey = false, this.pinSet = false, this.wordsSaved = false});
  final bool hasKey, pinSet, wordsSaved;

  /// "Recovery: PIN + object set" (+ ", recovery words saved").
  String get line => 'Recovery: PIN + object ${pinSet ? 'set' : 'not set'}${wordsSaved ? ', recovery words saved' : ''}';
}

class VaultHolder with WidgetsBindingObserver {
  VaultHolder({
    VaultTransport Function()? transport,
    Future<Database> Function()? database,
    VaultNative? native,
    Future<Bip39> Function()? bip39,
    VaultMediaFiles? media,
    this.clock,
    this.random,
    Delay? delay,
    this.notifyAfter = const Duration(seconds: 5),
    this.autoEvery = const Duration(minutes: 15),
    RecoveryTransport Function()? recoveryTransport,
    Future<ObjectList> Function()? objects,
    RecoveryKdf? kdf,
    this.recoveryParams = RecoveryKdfParams.standard,
    PracticeStore? practiceStore,
    Future<Duration> Function()? kdfBenchmark,
  }) : _transportFactory = transport ?? LiveVaultTransport.new,
       _database = database ?? (() => NotesDb.instance.db),
       _native = native,
       _bip39Loader = bip39 ?? Bip39.load,
       _media = media,
       _delay = delay,
       _recoveryTransportFactory = recoveryTransport ?? LiveRecoveryTransport.new,
       _objectsLoader = objects ?? ObjectList.load,
       kdf = kdf ?? const Argon2idKdf(),
       practiceStore = practiceStore ?? PrefsPracticeStore(),
       kdfBenchmark = kdfBenchmark ?? Argon2idKdf.benchmark;

  // ---- the app-wide instance --------------------------------------------------
  static VaultHolder? _current;
  static VaultHolder get current => _current ??= VaultHolder(media: const StoreMediaFiles());
  static set current(VaultHolder h) {
    final old = _current;
    _current = h;
    if (old != null && !identical(old, h)) old.dispose();
  }

  static VaultHolder? get peek => _current;

  /// False in tests (test_support): no automatic runs, timers or lifecycle hooks.
  static bool autoStart = true;

  static void resetForTests() {
    _current?.dispose();
    _current = null;
    autoStart = false;
  }

  final VaultTransport Function() _transportFactory;
  final Future<Database> Function() _database;
  final VaultNative? _native;
  final Future<Bip39> Function() _bip39Loader;
  final VaultMediaFiles? _media;
  final Clock? clock;
  final VaultRandom? random;
  final Delay? _delay;
  final Duration notifyAfter, autoEvery;

  // ---- PIN + object recovery (ADDENDUM Z2) -------------------------------------
  final RecoveryTransport Function() _recoveryTransportFactory;
  final Future<ObjectList> Function() _objectsLoader;

  /// Argon2id (background isolate) in the app; a fast stand-in in tests.
  final RecoveryKdf kdf;
  final RecoveryKdfParams recoveryParams;

  /// Practice counters (SharedPreferences; counters only, never the PIN).
  final PracticeStore practiceStore;

  /// The "KDF speed test" of Data activity: one real derivation, timed.
  final Future<Duration> Function() kdfBenchmark;

  ObjectList? _objects;
  RecoveryService? _recovery;
  PinPractice? _practice;

  /// Key / PIN / words state of the signed-in user (local only).
  final recoveryState = ValueNotifier<RecoveryState>(const RecoveryState());

  /// The gentle "Practise your backup PIN" card is due (Timeline, Data activity).
  final practiceDue = ValueNotifier<bool>(false);

  VaultNative get native => _native ?? VaultNative.instance;

  /// What the header indicator shows (off until a user's backup is loaded).
  final status = ValueNotifier<VaultStatus>(const VaultStatus.off());

  /// Bumped after every run / settings change (activity screen reloads).
  final revision = ValueNotifier<int>(0);

  /// "Delete my old readable data from the server" is offered (after the
  /// first completed backup, when the old sync was used; never automatic).
  final oldDataOffer = ValueNotifier<bool>(false);

  /// The user skipped "Restore your data?": a banner offers it again.
  final restoreBanner = ValueNotifier<bool>(false);

  /// The UI that asks "About to send ..." (set by the home screen). Without
  /// a UI (app in the background) nothing is sent while the mode is on.
  ConfirmSend? askUi;

  /// Called when the server says this phone was signed out.
  VoidCallback? onRevoked;

  VaultSync? _sync;
  VaultTransport? _transport;
  String _uid = '';
  Bip39? _bip;
  StreamSubscription<VaultStatus>? _sub;
  Timer? _notifyTimer, _auto;
  bool _notifying = false, _observing = false;
  final AttemptLimiter limiter = AttemptLimiter();

  Future<Bip39> bip39() async => _bip ??= await _bip39Loader();

  VaultTransport? get transport => _transport;

  /// The sync of the signed-in user (rebuilt when the user changes); null
  /// when nobody is signed in.
  Future<VaultSync?> sync() async {
    final uid = Scope.uid;
    if (uid.isEmpty) {
      await _drop();
      return null;
    }
    if (_sync != null && _uid == uid) return _sync;
    await _drop();
    final db = await _database();
    final t = _transportFactory();
    final km = KeyManager(storage: native.keyStorage, bip39: await bip39(), random: random);
    final s = VaultSync(
      db: db,
      userId: uid,
      transport: t,
      keyManager: km,
      env: native.env,
      media: _media,
      confirm: _confirm,
      delay: _delay,
      clock: clock,
      random: random,
    );
    _sync = s;
    _transport = t;
    _uid = uid;
    _sub = s.statuses.listen(_onStatus);
    await s.refreshStatus();
    _onStatus(s.status);
    await _loadFlags();
    return s;
  }

  Future<void> _drop() async {
    await _sub?.cancel();
    _sub = null;
    final s = _sync;
    _sync = null;
    _transport = null;
    _uid = '';
    _notifyTimer?.cancel();
    if (_notifying) {
      _notifying = false;
      unawaited(native.backupNotification(false));
    }
    status.value = const VaultStatus.off();
    oldDataOffer.value = false;
    restoreBanner.value = false;
    _recovery = null;
    _practice = null;
    recoveryState.value = const RecoveryState();
    practiceDue.value = false;
    if (s != null) await s.dispose();
  }

  Future<bool> _confirm(SendPlan p) async {
    final ui = askUi;
    if (ui == null) return false;
    return ui(p);
  }

  void _onStatus(VaultStatus s) {
    final was = status.value.state;
    status.value = s;
    revision.value++;
    if (s.isSending) {
      _notifyTimer ??= Timer(notifyAfter, () {
        if (status.value.isSending) {
          _notifying = true;
          native.backupNotification(true);
        }
      });
    } else {
      _notifyTimer?.cancel();
      _notifyTimer = null;
      if (_notifying) {
        _notifying = false;
        native.backupNotification(false);
      }
    }
    if (s.state == VaultState.revoked && was != VaultState.revoked) onRevoked?.call();
  }

  // ---- flags kept in prefs (no secrets) ----------------------------------------
  String get _kOffer => 'vault_old_offer_$_uid';
  String get _kSkipped => 'vault_restore_skipped_$_uid';

  Future<void> _loadFlags() async {
    try {
      final p = await SharedPreferences.getInstance();
      restoreBanner.value = p.getBool(_kSkipped) ?? false;
      final s = await _sync!.store.settings();
      if (s.enabled || await _sync!.keyManager.hasKey(_uid)) restoreBanner.value = false;
      await _checkOffer(s);
    } catch (_) {}
    await refreshRecovery();
  }

  Future<void> _checkOffer(VaultSettings s) async {
    if (s.lastBackupAt == null || !s.enabled) {
      oldDataOffer.value = false;
      return;
    }
    final p = await SharedPreferences.getInstance();
    final state = p.getString(_kOffer);
    if (state != null) {
      oldDataOffer.value = false;
      return;
    }
    // Only when the old readable sync was ever used on this phone.
    oldDataOffer.value = await Api.lastSync() != null;
  }

  /// The user answered the offer: 'done' (deleted) or 'dismissed'.
  Future<void> settleOldDataOffer(String outcome) async {
    oldDataOffer.value = false;
    await sync();
    try {
      (await SharedPreferences.getInstance()).setString(_kOffer, outcome);
    } catch (_) {}
  }

  Future<void> setRestoreSkipped(bool v) async {
    await sync();
    restoreBanner.value = v;
    try {
      final p = await SharedPreferences.getInstance();
      v ? await p.setBool(_kSkipped, true) : await p.remove(_kSkipped);
    } catch (_) {}
  }

  // ---- PIN + object recovery (ADDENDUM Z2) -------------------------------------------
  String get _kWords => 'vault_words_saved_$_uid';

  /// The 703 objects (cached).
  Future<ObjectList> objectList() async => _objects ??= await _objectsLoader();

  /// The recovery service of the signed-in user; null when nobody is signed in.
  Future<RecoveryService?> recovery() async {
    final s = await sync();
    if (s == null) return null;
    if (_recovery != null && _recovery!.userId == _uid) return _recovery;
    final r = RecoveryService(
      userId: _uid,
      transport: _recoveryTransportFactory(),
      storage: native.keyStorage,
      objects: await objectList(),
      keyManager: s.keyManager,
      kdf: kdf,
      params: recoveryParams,
      random: random,
      clock: clock,
    );
    _recovery = r;
    _practice = PinPractice(userId: _uid, service: r, store: practiceStore, clock: clock);
    return r;
  }

  Future<PinPractice?> practice() async {
    await recovery();
    return _practice;
  }

  /// Re-reads the local recovery state and whether practice is due. Local
  /// only: no network call, ever (also when backup is off).
  Future<void> refreshRecovery() async {
    try {
      final r = await recovery();
      if (r == null) return;
      final hasKey = await r.keyManager!.hasKey(_uid);
      final pinSet = await r.hasLocalVerifier();
      final p = await SharedPreferences.getInstance();
      var words = p.getBool(_kWords);
      if (words == null && hasKey && !pinSet && (await _sync!.store.settings()).enabled) {
        // Turned on with 0.13.0, which always ended with the 24-word quiz.
        words = true;
        await p.setBool(_kWords, true);
      }
      recoveryState.value = RecoveryState(hasKey: hasKey, pinSet: pinSet, wordsSaved: words ?? false);
      practiceDue.value = hasKey && pinSet && await _practice!.isDue();
    } catch (e) {
      debugPrint('recovery state: ${e.runtimeType}');
    }
  }

  Future<void> setWordsSaved(bool v) async {
    await sync();
    try {
      await (await SharedPreferences.getInstance()).setBool(_kWords, v);
    } catch (_) {}
    await refreshRecovery();
  }

  /// First PIN + object, or a new one (Change PIN / object): wraps the key on
  /// this phone, uploads the package, keeps a local verifier and restarts
  /// the practice schedule. Slow on purpose (Argon2id runs twice, in an isolate).
  Future<RecoveryResult<void>> setRecovery({required String pin, required String object}) async {
    final r = await recovery();
    if (r == null) return const RecoveryResult.failed(RecoveryFailure.unauthorized);
    final res = await r.setup(pin: pin, object: object);
    if (res.ok) await _practice!.started();
    await refreshRecovery();
    revision.value++;
    return res;
  }

  /// Server-side state of the package (exists, lock). One GET; only called
  /// from the restore screen the user opened.
  Future<RecoveryResult<RecoveryRemoteStatus>> recoveryStatus() async {
    final r = await recovery();
    if (r == null) return const RecoveryResult.failed(RecoveryFailure.unauthorized);
    return r.status();
  }

  /// New phone: PIN + object -> key -> the normal restore (key check, full
  /// pull, media) -> practice schedule starts.
  Future<RestoreWithPin> restoreWithPin({
    required String pin,
    required String object,
    void Function(RestoreProgress p)? onProgress,
    bool includeMedia = true,
  }) async {
    final s = await sync();
    final r = await recovery();
    if (s == null || r == null) {
      return const RestoreWithPin(recovery: RecoveryResult.failed(RecoveryFailure.unauthorized));
    }
    final t = _transport;
    if (t is LiveVaultTransport) {
      try {
        await t.resolve();
      } catch (_) {}
    }
    final out = await r.restoreOnNewPhone(
      pin: pin,
      object: object,
      restore: VaultRestore(sync: s, bip39: await bip39(), limiter: limiter, random: random),
      bip39: await bip39(),
      onProgress: onProgress,
      includeMedia: includeMedia,
    );
    if (out.ok) {
      await _practice!.started();
      await setRestoreSkipped(false);
    }
    await refreshRecovery();
    revision.value++;
    return out;
  }

  // ---- runs -----------------------------------------------------------------------
  /// One backup run (push, pull, media). Never throws; null when not signed in.
  /// With backup off this makes no network call at all (VaultSync's rule).
  Future<SyncReport?> backupNow() async {
    final s = await sync();
    if (s == null) return null;
    try {
      final settings = await s.store.settings();
      if (!settings.enabled || settings.revoked || settings.paused) {
        await s.refreshStatus();
        return null;
      }
      final t = _transport;
      if (t is LiveVaultTransport) {
        try {
          await t.resolve();
        } catch (_) {}
      }
      final r = await s.backupNow();
      await _checkOffer(await s.store.settings());
      revision.value++;
      return r;
    } catch (e) {
      debugPrint('backup: ${e.runtimeType}');
      return null;
    }
  }

  /// Home screen opened: load the status and, if backup is on, run it now and
  /// every [autoEvery] while the app is open, and when it comes back.
  Future<void> start() async {
    await sync();
    if (!autoStart) return;
    if (!_observing) {
      WidgetsBinding.instance.addObserver(this);
      _observing = true;
    }
    _auto?.cancel();
    _auto = Timer.periodic(autoEvery, (_) => backupNow());
    unawaited(backupNow());
  }

  void stop() {
    _auto?.cancel();
    _auto = null;
    if (_observing) {
      WidgetsBinding.instance.removeObserver(this);
      _observing = false;
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) unawaited(backupNow());
  }

  // ---- after login -------------------------------------------------------------------
  /// Right after a login, BEFORE the home screen: remember the device name
  /// and lift a stale revoked mark (the key is still here, so backup resumes
  /// and merges). Local only.
  Future<void> afterLogin() async {
    final s = await sync();
    if (s == null) return;
    try {
      await s.setDeviceName(await native.deviceName());
      if ((await s.store.settings()).revoked) await s.clearRevoked();
    } catch (_) {}
  }

  /// Whether to offer "Restore your data?": only after an online login, on a
  /// phone without a key and with backup never set up, when the server holds
  /// a backup. That one GET /api/vault/stats reads counts and sends nothing;
  /// it is written to the activity log.
  Future<bool> shouldOfferRestore() async {
    final s = await sync();
    if (s == null) return false;
    try {
      final st = await s.store.settings();
      if (Session.offline || st.enabled || await s.keyManager.hasKey(_uid)) return false;
      final t = _transport;
      if (t is LiveVaultTransport) await t.resolve();
      final stats = await s.transport.stats();
      await s.store.log(
        kind: 'check',
        host: s.transport.host,
        result: stats.items > 0 ? 'a backup exists' : 'no backup yet',
        detail: 'Asked whether a backup exists. Nothing was sent.',
      );
      return stats.items > 0;
    } catch (_) {
      return false;
    }
  }

  Future<RestoreResult> restore(List<String> words, {void Function(RestoreProgress p)? onProgress, bool includeMedia = true}) async {
    final s = await sync();
    if (s == null) return const RestoreResult.failed(RestoreFailure.transport);
    final t = _transport;
    if (t is LiveVaultTransport) {
      try {
        await t.resolve();
      } catch (_) {}
    }
    final r = await VaultRestore(sync: s, bip39: await bip39(), limiter: limiter, random: random)
        .run(words, onProgress: onProgress, includeMedia: includeMedia);
    if (r.ok) {
      await setRestoreSkipped(false);
      await setWordsSaved(true); // they just typed them: they have them
    }
    revision.value++;
    return r;
  }

  void dispose() {
    stop();
    _notifyTimer?.cancel();
    final s = _sync;
    _sync = null;
    _sub?.cancel();
    if (s != null) unawaited(s.dispose());
  }
}

/// For Api.sync: old readable categories the backup now carries (empty when
/// backup is off or unreadable, so the old behaviour stays).
Future<Set<String>> vaultedOldCategoriesNow() async {
  if (Scope.uid.isEmpty) return const {};
  try {
    final s = await VaultStore(await NotesDb.instance.db, Scope.uid).settings();
    return vaultedOldCategories(s);
  } catch (_) {
    return const {};
  }
}

/// Rows per backup category, for the setup checklist ("87 workouts, ...").
Future<Map<VaultCategory, int>> categoryCounts(Database db, String uid) async {
  final out = <VaultCategory, int>{};
  for (final t in vaultTables) {
    final r = await db.rawQuery(
      'SELECT COUNT(*) AS n FROM ${t.table} WHERE user_id = ?${t.hasDeleted ? ' AND deleted = 0' : ''}',
      [uid],
    );
    out[t.category] = (out[t.category] ?? 0) + ((r.first['n'] as int?) ?? 0);
  }
  return out;
}
