// Push / pull / media of the encrypted backup.
//
// Rules this file enforces (each has a test):
//  * Backup OFF (or revoked, or paused) => not one call to the transport.
//  * Every upload body is a sealed envelope: no plaintext of user data.
//  * Pulled rows merge last-write-wins by the INNER updated_at; a newer local
//    row is never overwritten; tombstones are ordinary items.
//  * A failed batch keeps its rows pending (nothing is marked pushed) and is
//    retried with backoff; the next run continues where it stopped.
//  * 401 device_revoked stops everything, keeps local data and the key.
//
// ADDENDUM Z3 (the "backup freezes the phone / 12 items never sent" fix):
//  * Every AES-GCM seal/open of more than a few KB, and every push batch /
//    pull page of more than a few items, runs in a background isolate
//    ([VaultRunner]); the bytes are identical to the old inline code.
//  * Media goes up in pieces of 256 KiB .. 4 MiB (start 1 MiB, adapted to the
//    measured speed). Each piece is sealed once (off the UI isolate), then
//    sent as ONE short PUT whose timeout scales with its size; a piece the
//    server accepted is never sent again (a retry asks HEAD and continues at
//    the server's received offset, also across runs and app restarts).
//  * A file that the server can be reached for but that makes no progress in
//    [maxMediaRuns] runs in a row is marked failed with a plain reason and an
//    error status: no endless HEAD/seal/timeout loop any more.
//  * The sender is paced: one run per database at a time ([VaultRunLock]),
//    a yield to the event loop after every batch / page / piece, smaller
//    batches while the app is on screen or the phone reports low memory.
//  * 'vault.t ...' timing lines (numbers only) per phase: see pacing.dart.
import 'dart:async';
import 'dart:convert';
import 'dart:math' show max, min;
import 'dart:typed_data';

import 'package:sqflite/sqflite.dart';

import '../db.dart' show parseTs;
import 'crypto.dart';
import 'item_codec.dart';
import 'key_manager.dart';
import 'pacing.dart';
import 'status.dart';
import 'transport.dart';
import 'vault_store.dart';

/// Network conditions for the Wi-Fi / charging rules (a native bridge later).
abstract class VaultEnv {
  Future<bool> onWifi();
  Future<bool> charging();
}

class FakeVaultEnv implements VaultEnv {
  bool wifi = true, isCharging = false;
  @override
  Future<bool> onWifi() async => wifi;
  @override
  Future<bool> charging() async => isCharging;
}

/// Metadata of a local media file.
class LocalMedia {
  const LocalMedia({required this.id, required this.kind, required this.mime, required this.bytes, required this.createdAt});
  final String id, kind, mime, createdAt;
  final int bytes;
}

/// The phone's media files (photos, voice, video). The real binding to
/// media_store.dart is thin; tests use [MemoryMediaFiles].
abstract class VaultMediaFiles {
  /// All local media that may be backed up.
  Future<List<LocalMedia>> list();

  /// The plain bytes of one file, streamed.
  Stream<List<int>> read(String id);

  /// Stores a restored file. The implementation must write to a temporary
  /// file and only keep it when [plain] completes without error.
  Future<void> write(LocalMedia meta, Stream<List<int>> plain);
}

class MemoryMediaFiles implements VaultMediaFiles {
  final Map<String, ({LocalMedia meta, Uint8List bytes})> files = {};

  void add(LocalMedia meta, List<int> bytes) =>
      files[meta.id] = (meta: meta, bytes: Uint8List.fromList(bytes));

  @override
  Future<List<LocalMedia>> list() async => [for (final f in files.values) f.meta];

  @override
  Stream<List<int>> read(String id) async* {
    final b = files[id]!.bytes;
    for (var i = 0; i < b.length; i += 30000) {
      yield b.sublist(i, i + 30000 > b.length ? b.length : i + 30000);
    }
  }

  @override
  Future<void> write(LocalMedia meta, Stream<List<int>> plain) async {
    final b = BytesBuilder();
    await for (final p in plain) {
      b.add(p);
    }
    files[meta.id] = (meta: meta, bytes: b.toBytes());
  }
}

/// What "Ask me before each send" shows: counts only.
class SendPlan {
  const SendPlan({required this.items, required this.counts, required this.mediaFiles, required this.host});
  final int items, mediaFiles;
  final Map<String, int> counts;
  final String host;
}

typedef ConfirmSend = Future<bool> Function(SendPlan plan);
typedef Delay = Future<void> Function(Duration d);

class SyncReport {
  const SyncReport({
    this.pushed = 0,
    this.pulled = 0,
    this.applied = 0,
    this.keptLocal = 0,
    this.unreadable = 0,
    this.mediaSent = 0,
    required this.status,
  });
  final int pushed, pulled, applied, keptLocal, unreadable, mediaSent;
  final VaultStatus status;
}

/// Backoff: 1, 2, 4, 8 seconds between 5 attempts.
const maxAttempts = 5;
const _maxBatchItems = 100;
const _maxBatchBytes = 4 * 1024 * 1024;
const maxItemBytes = 1024 * 1024;

/// Push batch size while the app is on screen (smaller = shorter work slices).
const foregroundBatchItems = 50;

/// Push batch size while the phone reports low memory.
const lowMemoryBatchItems = 20;

/// Server limits for media: 65 MiB per request, 256 MiB per file.
/// ADDENDUM Z3: the phone sends much smaller pieces (see [mediaPieceStart]);
/// this stays the hard upper bound of one request.
const mediaPieceBytes = 64 * 1024 * 1024;
const maxMediaBytes = 256 * 1024 * 1024;

/// Media piece sizes (ADDENDUM Z3): first piece 1 MiB; doubled after a piece
/// that took < [mediaFastPieceMs], halved after a timeout; never outside
/// [mediaPieceMin]..[mediaPieceMax]. Each piece is one PUT.
const mediaPieceStart = 1024 * 1024;
const mediaPieceMin = 256 * 1024;
const mediaPieceMax = 4 * 1024 * 1024;
const mediaFastPieceMs = 3000;

/// Runs in a row in which the server answered but a file made NO progress
/// (no piece accepted) before that file is marked failed (no endless loop).
/// Runs where the server cannot be reached at all do not count.
const maxMediaRuns = 3;

/// The media_queue `last_error` of a file given up on by [maxMediaRuns].
const mediaStalledError = 'stalled: no progress after $maxMediaRuns tries';

class VaultSync {
  VaultSync({
    required this.db,
    required this.userId,
    required this.transport,
    required this.keyManager,
    required this.env,
    VaultStore? store,
    this.media,
    this.confirm,
    Delay? delay,
    Clock? clock,
    VaultRandom? random,
    VaultRunner? runner,
    VaultTiming? timing,
    MemoryPressure? memory,
    bool Function()? foreground,
    VaultPacer Function()? pacer,
  }) : store = store ?? VaultStore(db, userId, clock: clock),
       _delay = delay ?? Future<void>.delayed,
       _random = random ?? VaultRandom(),
       runner = runner ?? isolateRunner,
       timing = timing ?? VaultTiming.shared,
       memory = memory ?? (MemoryPressure()..attach()),
       _foreground = foreground ?? appInForeground,
       _newPacer = pacer ?? VaultPacer.new;

  /// Where CPU-heavy crypto runs (background isolate in production).
  final VaultRunner runner;

  /// 'vault.t' timing lines (numbers only).
  final VaultTiming timing;

  /// The OS low-memory signal: smaller batches/pieces and longer pauses.
  final MemoryPressure memory;
  final bool Function() _foreground;
  final VaultPacer Function() _newPacer;

  final Database db;
  final String userId;
  final VaultTransport transport;
  final KeyManager keyManager;
  final VaultEnv env;
  final VaultStore store;
  final VaultMediaFiles? media;

  /// Set when the user chose "Ask me before each send".
  ConfirmSend? confirm;
  final Delay _delay;
  final VaultRandom _random;
  final StatusHub _hub = StatusHub();

  VaultStatus get status => _hub.current;
  Stream<VaultStatus> get statuses => _hub.stream;

  Future<void> dispose() {
    memory.detach();
    return _hub.close();
  }

  // ---- settings the UI drives -------------------------------------------------
  /// Turns backup on. The key must already be stored ([KeyManager.activate]).
  /// Nothing is sent here: the first [backupNow] uploads the key check and
  /// every row (all rows are "never pushed" at this point).
  Future<void> enable({Set<VaultCategory>? categories, bool media = false}) async {
    if (!await keyManager.hasKey(userId)) throw StateError('no key on this phone');
    final cats = categories ?? {for (final c in VaultCategory.values) if (c != VaultCategory.media) c};
    await store.update({
      'enabled': 1,
      'categories': VaultStore.encodeCategories(cats),
      'media_enabled': media ? 1 : 0,
      'paused': 0,
    });
    await refreshStatus();
  }

  /// Turns backup off: from now on no vault call is made at all.
  Future<void> disable() async {
    await store.update({'enabled': 0});
    await refreshStatus();
  }

  Future<void> setCategories(Set<VaultCategory> c) async {
    await store.update({'categories': VaultStore.encodeCategories(c)});
    await refreshStatus();
  }

  Future<void> setMedia({bool? enabled, bool? wifiOnly, bool? chargingOnly}) async {
    await store.update({
      'media_enabled': ?(enabled == null ? null : (enabled ? 1 : 0)),
      'wifi_only': ?(wifiOnly == null ? null : (wifiOnly ? 1 : 0)),
      'charging_only': ?(chargingOnly == null ? null : (chargingOnly ? 1 : 0)),
    });
    await refreshStatus();
  }

  Future<void> setAskBeforeSend(bool v) => store.update({'ask_before_send': v ? 1 : 0});

  Future<void> pause() async {
    await store.update({'paused': 1});
    await refreshStatus();
  }

  Future<void> resume() async {
    await store.update({'paused': 0});
    await refreshStatus();
  }

  Future<void> setDeviceName(String name) => store.update({'device_name': name});

  /// After the user logged in again on a signed-out phone: the key is still
  /// here, so backup resumes and merges.
  Future<void> clearRevoked() async {
    await store.update({'revoked': 0});
    await refreshStatus();
  }

  // ---- status -------------------------------------------------------------------
  Future<int> pendingCount([VaultSettings? s]) async {
    s ??= await store.settings();
    var n = 0;
    for (final t in vaultTables) {
      if (s.covers(t.category)) n += await store.pendingCount(t);
    }
    if (s.covers(VaultCategory.media) || s.mediaEnabled) {
      n += (await store.mediaRows(direction: 'up', state: 'pending')).length;
    }
    return n;
  }

  DateTime? _last(VaultSettings s) => s.lastBackupAt == null ? null : DateTime.tryParse(s.lastBackupAt!)?.toUtc();

  /// Recomputes the resting status (off / revoked / paused / idle) from the DB.
  Future<VaultStatus> refreshStatus() async {
    final s = await store.settings();
    final VaultStatus st;
    if (!s.enabled) {
      st = const VaultStatus.off();
    } else if (s.revoked) {
      st = const VaultStatus.revoked();
    } else if (s.paused) {
      st = VaultStatus.paused(PauseReason.user, pending: await pendingCount(s), lastBackupAt: _last(s));
    } else {
      st = VaultStatus.idle(lastBackupAt: _last(s), pending: await pendingCount(s));
    }
    _hub.set(st);
    return st;
  }

  // ---- the run --------------------------------------------------------------------
  Future<SyncReport>? _running;

  /// Push, pull and (if switched on) media. One run at a time: a second call
  /// while a run is going returns that run; runs of other [VaultSync]s on the
  /// same database (user switch, restore) wait for each other.
  Future<SyncReport> backupNow() =>
      _running ??= VaultRunLock.of(db).run(_backupWatched).whenComplete(() => _running = null);

  /// The lock every run of this database shares.
  VaultRunLock get runLock => VaultRunLock.of(db);

  VaultPacer? _pacer;
  VaultPacer get _pace => _pacer ??= _newPacer();

  /// Yield to the event loop between units of work (longer when the phone
  /// is low on memory, so the OS can catch up).
  Future<void> _breathe() async {
    await _pace.breathe();
    if (memory.active) await Future<void>.delayed(const Duration(milliseconds: 250));
  }

  int _batchItems() {
    if (memory.active) return lowMemoryBatchItems;
    return _foreground() ? foregroundBatchItems : _maxBatchItems;
  }

  Future<SyncReport> _backupWatched() async {
    final stopProbe = timing.startLagProbe();
    _pacer = null;
    try {
      return await _backup();
    } finally {
      stopProbe();
    }
  }

  Future<SyncReport> _backup() async {
    var s = await store.settings();
    if (!s.enabled || s.revoked || s.paused) return SyncReport(status: await refreshStatus());
    final keys = await keyManager.load(userId);
    if (keys == null) return _stop(const VaultStatus.error(ErrorReason.noKey), s, kind: 'push', result: 'no key');
    final codec = ItemCodec(keys, userId, random: _random, runner: runner);

    final push = await _push(codec, s);
    if (push.stopped) return SyncReport(pushed: push.sent, status: _hub.current);
    s = await store.settings();
    final pull = await _pull(codec);
    if (pull.stopped) {
      return SyncReport(pushed: push.sent, pulled: pull.seen, applied: pull.applied, status: _hub.current);
    }
    var mediaSent = 0;
    ErrorReason? mediaGaveUp;
    s = await store.settings();
    if (s.mediaEnabled && media != null) {
      final m = await _pushMedia(keys, s);
      mediaSent = m.sent;
      mediaGaveUp = m.gaveUp;
      if (m.stopped) {
        return SyncReport(
          pushed: push.sent,
          pulled: pull.seen,
          applied: pull.applied,
          mediaSent: mediaSent,
          status: _hub.current,
        );
      }
    }
    await store.update({'last_backup_at': store.stamp()});
    var st = await refreshStatus();
    if (mediaGaveUp != null && st.state == VaultState.idle) {
      // A file was given up on in this run: say so (the reason is in the
      // activity log); the next run starts from idle again.
      st = VaultStatus.error(mediaGaveUp, pending: st.pending, lastBackupAt: st.lastBackupAt);
      _hub.set(st);
    }
    return SyncReport(
      pushed: push.sent,
      pulled: pull.seen,
      applied: pull.applied,
      keptLocal: pull.keptLocal,
      unreadable: pull.unreadable,
      mediaSent: mediaSent,
      status: st,
    );
  }

  Future<SyncReport> _stop(VaultStatus st, VaultSettings s, {required String kind, required String result}) async {
    _hub.set(st);
    await store.log(kind: kind, host: transport.host, result: result);
    return SyncReport(status: st);
  }

  /// Turns a transport failure into a status + log line. True = stop the run.
  Future<void> _handleFailure(VaultTransportException e, String kind, Map<String, int> counts) async {
    final s = await store.settings();
    final pending = await pendingCount(s);
    final last = _last(s);
    final VaultStatus st;
    switch (e.kind) {
      case VaultErrorKind.revoked:
        await store.update({'revoked': 1});
        st = const VaultStatus.revoked();
      case VaultErrorKind.offline:
        st = VaultStatus.paused(PauseReason.offline, pending: pending, lastBackupAt: last);
      case VaultErrorKind.quota:
        st = VaultStatus.error(ErrorReason.quota, pending: pending, lastBackupAt: last);
      case VaultErrorKind.unauthorized:
        st = VaultStatus.error(ErrorReason.unauthorized, pending: pending, lastBackupAt: last);
      case VaultErrorKind.rateLimited || VaultErrorKind.server:
        st = VaultStatus.error(ErrorReason.server, pending: pending, lastBackupAt: last);
      case VaultErrorKind.rejected:
        st = VaultStatus.error(ErrorReason.rejected, pending: pending, lastBackupAt: last);
    }
    _hub.set(st);
    await store.log(kind: kind, counts: counts, host: transport.host, result: 'failed: ${e.kind.name}', detail: e.message);
  }

  /// Runs [f] with up to [maxAttempts] tries and backoff for retryable errors.
  Future<T> _retry<T>(Future<T> Function() f) async {
    for (var attempt = 1;; attempt++) {
      try {
        return await f();
      } on VaultTransportException catch (e) {
        if (!e.retryable || attempt >= maxAttempts) rethrow;
        await _delay(e.retryAfter ?? Duration(seconds: 1 << (attempt - 1)));
      }
    }
  }

  // ---- push -------------------------------------------------------------------------
  Future<({int sent, bool stopped})> _push(ItemCodec codec, VaultSettings s) async {
    final tables = [for (final t in vaultTables) if (s.covers(t.category)) t];
    final wantMedia = s.mediaEnabled && media != null;
    if (wantMedia) await _enqueueLocalMedia();
    final metaRows = wantMedia ? await _pendingMeta() : const <Map<String, Object?>>[];

    final counts = <String, int>{};
    var total = metaRows.length;
    for (final t in tables) {
      final n = await store.pendingCount(t);
      if (n > 0) counts[t.category.name] = (counts[t.category.name] ?? 0) + n;
      total += n;
    }
    if (metaRows.isNotEmpty) counts[VaultCategory.media.name] = metaRows.length;
    final needsKeycheck = !s.keyCheckOk;
    if (total == 0 && !needsKeycheck) return (sent: 0, stopped: false);

    if (s.askBeforeSend && confirm != null) {
      final ok = await confirm!(
        SendPlan(items: total, counts: counts, mediaFiles: wantMedia ? (await store.mediaRows(direction: 'up', state: 'pending')).length : 0, host: transport.host),
      );
      if (!ok) {
        _hub.set(VaultStatus.paused(PauseReason.askDeclined, pending: total, lastBackupAt: _last(s)));
        await store.log(kind: 'declined', counts: counts, host: transport.host, result: 'not sent (you said Not now)');
        return (sent: 0, stopped: true);
      }
    }

    var done = 0, bytes = 0;
    _hub.set(VaultStatus.sending(done: 0, total: total));
    try {
      if (needsKeycheck) {
        final blob = await codec.crypto.sealKeycheck();
        await _retry(() => transport.putItems([VaultBlob(keycheckItemId, blob)]));
        await store.update({'key_check_ok': 1});
        await store.log(kind: 'keycheck', host: transport.host, result: 'ok', bytes: blob.length);
      }
      for (final t in tables) {
        while (true) {
          final fresh = await store.settings();
          if (fresh.paused || !fresh.enabled) {
            final st = await refreshStatus();
            return (sent: done, stopped: st.state != VaultState.idle);
          }
          final rows = await store.pendingRows(t, limit: _batchItems());
          if (rows.isEmpty) break;
          final recs = [for (final row in rows) codec.recordFromRow(t, row)];
          final batchSw = Stopwatch()..start();
          // Same result as sealing one by one (skip > 1 MiB, stop before the
          // 4 MiB batch cap), but off the UI isolate.
          final batch = await codec.sealBatch(recs, maxItemBytes: maxItemBytes, maxBatchBytes: _maxBatchBytes);
          var batchBytes = 0;
          for (final i in batch.sealed) {
            batchBytes += i.blob.length;
          }
          timing.phase('seal', n: batch.sealed.length + batch.skipped.length, bytes: batch.plainBytes, ms: msOf(batchSw));
          if (batch.skipped.isNotEmpty) {
            await store.markPushed(t.table, [
              for (final i in batch.skipped) (id: recs[i].id, updatedAt: recs[i].updatedAt),
            ]);
            await store.log(
              kind: 'push',
              host: transport.host,
              result: 'skipped',
              detail: '${batch.skipped.length} item(s) over the 1 MiB limit were not backed up',
            );
          }
          if (batch.sealed.isEmpty) continue;
          final upSw = Stopwatch()..start();
          await _retry(() => transport.putItems([for (final i in batch.sealed) VaultBlob(i.id, i.blob)]));
          timing.phase('upload', n: batch.sealed.length, bytes: batchBytes, ms: msOf(upSw));
          await store.markPushed(t.table, [
            for (final i in batch.sealed) (id: recs[i.index].id, updatedAt: recs[i.index].updatedAt),
          ]);
          done += batch.sealed.length;
          bytes += batchBytes;
          await store.log(
            kind: 'push',
            counts: {t.category.name: batch.sealed.length},
            bytes: batchBytes,
            host: transport.host,
            result: 'ok',
          );
          _hub.set(VaultStatus.sending(done: done, total: total, bytes: bytes));
          timing.phase('batch', n: batch.sealed.length, bytes: batchBytes, ms: msOf(batchSw));
          await _breathe();
        }
      }
      if (metaRows.isNotEmpty) {
        final marks = <String>[];
        final blobs = <VaultBlob>[];
        var b = 0;
        final recs = [
          for (final r in metaRows)
            VaultRecord(
              type: mediaMetaType,
              id: r['media_id'] as String,
              updatedAt: r['created_at'] as String? ?? '',
              deleted: false,
              data: {
                'id': r['media_id'],
                'kind': r['kind'],
                'mime': r['mime'],
                'bytes': r['total_bytes'],
                'created_at': r['created_at'],
              },
            ),
        ];
        for (var i = 0; i < recs.length; i += _maxBatchItems) {
          final part = recs.sublist(i, min(recs.length, i + _maxBatchItems));
          final sw = Stopwatch()..start();
          // Manifest entries are tiny: no size cap applies (as before).
          final sealed = await codec.sealBatch(part, maxItemBytes: 1 << 40, maxBatchBytes: 1 << 40);
          timing.phase('seal', n: part.length, bytes: sealed.plainBytes, ms: msOf(sw));
          for (final s in sealed.sealed) {
            blobs.add(VaultBlob(s.id, s.blob));
            marks.add(part[s.index].id);
            b += s.blob.length;
          }
          await _breathe();
        }
        for (var i = 0; i < blobs.length; i += _maxBatchItems) {
          final end = i + _maxBatchItems > blobs.length ? blobs.length : i + _maxBatchItems;
          final sw = Stopwatch()..start();
          await _retry(() => transport.putItems(blobs.sublist(i, end)));
          var n = 0;
          for (var j = i; j < end; j++) {
            n += blobs[j].blob.length;
          }
          timing.phase('upload', n: end - i, bytes: n, ms: msOf(sw));
        }
        for (final id in marks) {
          await store.upsertMedia(id, {'meta_pushed': 1});
        }
        done += blobs.length;
        bytes += b;
        await store.log(
          kind: 'push',
          counts: {VaultCategory.media.name: blobs.length},
          bytes: b,
          host: transport.host,
          result: 'ok',
        );
      }
    } on VaultTransportException catch (e) {
      await _handleFailure(e, 'push', counts);
      return (sent: done, stopped: true);
    }
    return (sent: done, stopped: false);
  }

  // ---- pull ---------------------------------------------------------------------------
  final Map<String, Set<String>> _columns = {};

  Future<Set<String>> _cols(String table) async => _columns[table] ??= {
    for (final r in await db.rawQuery('PRAGMA table_info($table)')) r['name'] as String,
  };

  Future<({int seen, int applied, int keptLocal, int unreadable, bool stopped})> _pull(
    ItemCodec codec, {
    void Function(int done)? onProgress,
  }) async {
    var cursor = (await store.settings()).cursor;
    var seen = 0, applied = 0, kept = 0, unreadable = 0;
    final counts = <String, int>{};
    var bytes = 0;
    try {
      while (true) {
        final page = await _retry(() => transport.changes(since: cursor));
        final toOpen = <({String id, Uint8List blob})>[];
        var pageBytes = 0;
        for (final c in page.items) {
          seen++;
          bytes += c.blob.length;
          if (c.id == keycheckItemId) continue;
          toOpen.add((id: c.id, blob: c.blob));
          pageBytes += c.blob.length;
        }
        // One page decrypted in one go, off the UI isolate unless tiny;
        // null = unreadable (exactly what codec.open would have thrown for).
        final sw = Stopwatch()..start();
        final opened = toOpen.isEmpty ? const <VaultRecord?>[] : await codec.openMany(toOpen);
        if (toOpen.isNotEmpty) timing.phase('open', n: toOpen.length, bytes: pageBytes, ms: msOf(sw));
        for (final rec in opened) {
          if (rec == null) {
            unreadable++;
            continue;
          }
          final r = await _applyRecord(rec);
          switch (r) {
            case _Applied.yes:
              applied++;
              final cat = tableForType(rec.type)?.category ?? VaultCategory.media;
              counts[cat.name] = (counts[cat.name] ?? 0) + 1;
            case _Applied.keptLocal:
              kept++;
            case _Applied.ignored:
              break;
          }
        }
        // The cursor moves only after the whole page is applied: a crash
        // replays the page, which is harmless (LWW is idempotent).
        if (page.nextSeq > cursor) {
          cursor = page.nextSeq;
          await store.setCursor(cursor);
        }
        onProgress?.call(seen);
        if (!page.more) break;
        await _breathe();
      }
    } on VaultTransportException catch (e) {
      await _handleFailure(e, 'pull', counts);
      return (seen: seen, applied: applied, keptLocal: kept, unreadable: unreadable, stopped: true);
    }
    if (seen > 0) {
      await store.log(
        kind: 'pull',
        counts: counts,
        bytes: bytes,
        host: transport.host,
        result: unreadable == 0 ? 'ok' : 'ok, $unreadable item(s) could not be read',
      );
    }
    return (seen: seen, applied: applied, keptLocal: kept, unreadable: unreadable, stopped: false);
  }

  /// Last-write-wins by the INNER updated_at. Equal timestamps keep the local row.
  Future<_Applied> _applyRecord(VaultRecord rec) async {
    if (rec.type == mediaMetaType) {
      final id = rec.id;
      if (await store.mediaRow(id) == null) {
        await store.upsertMedia(id, {
          'direction': 'down',
          'state': 'pending',
          'kind': rec.data['kind'] ?? '',
          'mime': rec.data['mime'] ?? '',
          'total_bytes': (rec.data['bytes'] as num?)?.toInt() ?? 0,
          'created_at': rec.data['created_at'] ?? '',
          'meta_pushed': 1,
        });
      }
      return _Applied.ignored;
    }
    final t = tableForType(rec.type);
    if (t == null) return _Applied.ignored; // a newer app's type: skipped, not lost on the server
    final cols = await _cols(t.table);
    final existing = await db.query(
      t.table,
      columns: ['updated_at'],
      where: 'user_id = ? AND ${t.idColumn} = ?',
      whereArgs: [userId, rec.id],
    );
    if (existing.isNotEmpty &&
        !parseTs(rec.updatedAt).isAfter(parseTs(existing.first['updated_at'] as String? ?? ''))) {
      return _Applied.keptLocal;
    }
    final row = <String, Object?>{
      for (final e in rec.data.entries)
        if (cols.contains(e.key) && e.key != 'user_id' && e.key != 'dirty') e.key: e.value,
      'user_id': userId,
      t.idColumn: t.idColumn == 'id' ? rec.id : (int.tryParse(rec.id) ?? rec.id),
      'updated_at': rec.updatedAt,
      if (t.hasDeleted) 'deleted': rec.deleted ? 1 : 0,
      if (cols.contains('dirty')) 'dirty': 0,
    };
    await db.insert(t.table, row, conflictAlgorithm: ConflictAlgorithm.replace);
    await store.markPushed(t.table, [(id: rec.id, updatedAt: rec.updatedAt)]);
    return _Applied.yes;
  }

  /// Pull only (used by restore, which has its own progress). Waits for a
  /// running backup of this database first (one run at a time).
  Future<({int seen, int applied, int keptLocal, int unreadable, bool stopped})> pullAll(
    ItemCodec codec, {
    void Function(int done)? onProgress,
  }) => runLock.run(() => _pull(codec, onProgress: onProgress));

  // ---- media ---------------------------------------------------------------------------
  Future<void> _enqueueLocalMedia() async {
    for (final m in await media!.list()) {
      if (await store.mediaRow(m.id) == null) {
        await store.upsertMedia(m.id, {
          'direction': 'up',
          'state': 'pending',
          'kind': m.kind,
          'mime': m.mime,
          'created_at': m.createdAt,
          'total_bytes': m.bytes,
        });
      }
    }
  }

  Future<List<Map<String, Object?>>> _pendingMeta() async => [
    for (final r in await store.mediaRows(direction: 'up'))
      if (r['meta_pushed'] == 0) r,
  ];

  /// Current media piece size (adapts to the measured upstream; kept across runs).
  int _piece = mediaPieceStart;

  /// Piece size the next media PUT starts with (tests, diagnostics).
  int get mediaPieceSize => _piece;

  /// Puts files given up on ([mediaStalledError]) back in the queue, e.g.
  /// after the user fixed the connection and asked to try again.
  Future<int> retryFailedMedia() async {
    var n = 0;
    for (final r in await store.mediaRows(direction: 'up', state: 'failed')) {
      if (r['last_error'] != mediaStalledError) continue;
      await store.upsertMedia(r['media_id'] as String, {'state': 'pending', 'attempts': 0, 'last_error': null});
      n++;
    }
    if (n > 0) await refreshStatus();
    return n;
  }

  Future<({int sent, bool stopped, ErrorReason? gaveUp})> _pushMedia(VaultKeys keys, VaultSettings s) async {
    final rows = await store.mediaRows(direction: 'up', state: 'pending');
    if (rows.isEmpty) return (sent: 0, stopped: false, gaveUp: null);
    if (s.wifiOnly && !await env.onWifi()) {
      _hub.set(VaultStatus.paused(PauseReason.noWifi, pending: rows.length, lastBackupAt: _last(s)));
      return (sent: 0, stopped: true, gaveUp: null);
    }
    if (s.chargingOnly && !await env.charging()) {
      _hub.set(VaultStatus.paused(PauseReason.notCharging, pending: rows.length, lastBackupAt: _last(s)));
      return (sent: 0, stopped: true, gaveUp: null);
    }
    final Object e0 = env;
    if (e0 is VaultPowerEnv && await e0.powerSave()) {
      // Battery saver: photos/videos wait for the next run (items went up).
      await store.log(kind: 'paused', host: transport.host, result: 'photos and videos wait: battery saver is on');
      return (sent: 0, stopped: false, gaveUp: null);
    }
    final crypto = MediaCrypto(keys, random: _random, runner: runner);
    var sent = 0, runBytes = 0;
    ErrorReason? gaveUp;
    _hub.set(VaultStatus.sending(done: 0, total: rows.length));
    for (final r in rows) {
      final fresh = await store.settings();
      if (fresh.paused || !fresh.enabled) {
        final st = await refreshStatus();
        return (sent: sent, stopped: st.state != VaultState.idle, gaveUp: gaveUp);
      }
      final id = r['media_id'] as String;
      final sid = await opaqueItemId(keys, 'media', id);
      var prefixB64 = r['enc_prefix'] as String? ?? '';
      if (prefixB64.isEmpty) {
        prefixB64 = b64(crypto.newPrefix());
        await store.upsertMedia(id, {'enc_prefix': prefixB64});
      }
      final prefix = unb64(prefixB64);
      final plainLen = (r['total_bytes'] as num).toInt();
      final total = MediaCrypto.sealedLength(plainLen);
      if (total > maxMediaBytes) {
        await store.upsertMedia(id, {'state': 'failed', 'last_error': 'file over 256 MiB'});
        continue;
      }
      final out = await _uploadFile(crypto, id, sid, prefix, total, (int at) {
        _hub.set(VaultStatus.sending(done: sent, total: rows.length, bytes: runBytes + at));
      });
      runBytes += out.bytes;
      if (out.stoppedByUser) {
        final st = await refreshStatus();
        return (sent: sent, stopped: st.state != VaultState.idle, gaveUp: gaveUp);
      }
      if (out.localProblem != null) {
        // The file changed or vanished on the phone: retrying cannot help.
        await store.upsertMedia(id, {'state': 'failed', 'last_error': out.localProblem});
        await store.log(
          kind: 'media',
          host: transport.host,
          result: 'failed: file unreadable',
          detail: 'A photo or video could not be read on this phone (changed or deleted); it was skipped.',
        );
        continue;
      }
      final e = out.error;
      if (e != null) {
        final attempts = r['attempts'] as int? ?? 0;
        final countable = out.reachedServer &&
            !out.progressed &&
            e.kind != VaultErrorKind.revoked &&
            e.kind != VaultErrorKind.unauthorized &&
            e.kind != VaultErrorKind.quota;
        if (countable && attempts + 1 >= maxMediaRuns) {
          // No endless loop: the server answers but this file never gets a
          // piece through. Give it up with a plain reason; go on with the rest.
          gaveUp = e.kind == VaultErrorKind.rejected ? ErrorReason.rejected : ErrorReason.server;
          await store.upsertMedia(id, {'state': 'failed', 'attempts': attempts + 1, 'last_error': mediaStalledError});
          await store.log(
            kind: 'media',
            counts: {VaultCategory.media.name: 1},
            host: transport.host,
            result: 'failed: gave up on 1 file',
            detail: e.kind == VaultErrorKind.offline
                ? 'The upload of a photo or video made no progress in $maxMediaRuns tries (connection too slow or dropping). It is no longer retried automatically.'
                : 'The server refused a photo or video $maxMediaRuns times (${e.message}). It is no longer retried automatically.',
          );
          continue;
        }
        await store.upsertMedia(id, {
          'attempts': out.progressed ? 0 : (countable ? attempts + 1 : attempts),
          'last_error': e.kind.name,
        });
        await _handleFailure(e, 'media', {VaultCategory.media.name: sent});
        return (sent: sent, stopped: true, gaveUp: gaveUp);
      }
      await store.upsertMedia(id, {'state': 'done', 'attempts': 0, 'last_error': null});
      sent++;
      await store.log(
        kind: 'media',
        counts: {VaultCategory.media.name: 1},
        bytes: total,
        host: transport.host,
        result: 'ok',
      );
      _hub.set(VaultStatus.sending(done: sent, total: rows.length, bytes: runBytes));
    }
    return (sent: sent, stopped: false, gaveUp: gaveUp);
  }

  /// Uploads one sealed file in pieces. Each attempt asks the server (HEAD)
  /// how much it holds and continues there; every piece is sealed once, off
  /// the UI isolate, then sent as one short PUT. Progress resets the attempt
  /// counter, so only [maxAttempts] failures IN A ROW end the attempt chain.
  Future<_MediaOutcome> _uploadFile(
    MediaCrypto crypto,
    String id,
    String sid,
    Uint8List prefix,
    int total,
    void Function(int sentThisFile) onProgress,
  ) async {
    var reached = false, progressed = false;
    var sentHere = 0, failures = 0;
    while (true) {
      _Take? take;
      try {
        final have = await transport.mediaLength(sid);
        reached = true;
        if (have >= total) return _MediaOutcome(bytes: sentHere, reachedServer: true, progressed: progressed);
        take = _Take(crypto.sealRange(sid, media!.read(id), prefix: prefix, from: have));
        var at = have;
        while (at < total) {
          final fresh = await store.settings();
          if (fresh.paused || !fresh.enabled) {
            return _MediaOutcome(bytes: sentHere, reachedServer: true, progressed: progressed, stoppedByUser: true);
          }
          final size = memory.active ? min(_piece, mediaPieceStart) : _piece;
          final end = min(total, at + size);
          final sealSw = Stopwatch()..start();
          final body = await take.next(end - at);
          timing.phase('media-seal', n: 1, bytes: body.length, ms: msOf(sealSw));
          final putSw = Stopwatch()..start();
          await transport.putMedia(sid, offset: at, end: end, total: total, body: Stream<List<int>>.value(body));
          final putMs = msOf(putSw);
          timing.phase('media-put', n: 1, bytes: body.length, ms: putMs);
          if (putMs < mediaFastPieceMs && end - at == _piece) _piece = min(mediaPieceMax, _piece * 2);
          sentHere += end - at;
          at = end;
          progressed = true;
          failures = 0; // progress: a later failure starts a fresh retry chain
          onProgress(sentHere);
          await _breathe();
        }
        return _MediaOutcome(bytes: sentHere, reachedServer: true, progressed: true);
      } on VaultTransportException catch (e) {
        if (e.kind == VaultErrorKind.offline && e.message == 'Timed out') {
          _piece = max(mediaPieceMin, _piece ~/ 2); // slower link: shorter PUTs
        }
        failures++;
        if (!e.retryable || failures >= maxAttempts) {
          return _MediaOutcome(bytes: sentHere, reachedServer: reached, progressed: progressed, error: e);
        }
        await take?.cancel();
        take = null;
        await _delay(e.retryAfter ?? Duration(seconds: 1 << (failures - 1)));
      } on VaultCryptoException {
        return _MediaOutcome(bytes: sentHere, reachedServer: reached, progressed: progressed, localProblem: 'file changed on the phone');
      } on Exception {
        return _MediaOutcome(bytes: sentHere, reachedServer: reached, progressed: progressed, localProblem: 'file could not be read');
      } finally {
        await take?.cancel();
      }
    }
  }

  /// Downloads and decrypts every queued 'down' media file into [media].
  Future<({int done, int failed})> pullMedia(VaultKeys keys, {void Function(int done, int total)? onProgress}) =>
      runLock.run(() => _pullMedia(keys, onProgress: onProgress));

  Future<({int done, int failed})> _pullMedia(VaultKeys keys, {void Function(int done, int total)? onProgress}) async {
    final list = await store.mediaRows(direction: 'down', state: 'pending');
    if (media == null || list.isEmpty) return (done: 0, failed: 0);
    final crypto = MediaCrypto(keys, random: _random, runner: runner);
    var done = 0, failed = 0;
    for (final r in list) {
      final id = r['media_id'] as String;
      final sid = await opaqueItemId(keys, 'media', id);
      final meta = LocalMedia(
        id: id,
        kind: r['kind'] as String? ?? '',
        mime: r['mime'] as String? ?? '',
        bytes: (r['total_bytes'] as num?)?.toInt() ?? 0,
        createdAt: r['created_at'] as String? ?? '',
      );
      try {
        final sw = Stopwatch()..start();
        await media!.write(meta, crypto.open(sid, transport.getMedia(sid)));
        timing.phase('open', n: 1, bytes: meta.bytes, ms: msOf(sw));
        await store.upsertMedia(id, {'state': 'done', 'last_error': null});
        done++;
      } on VaultCryptoException {
        failed++;
        await store.upsertMedia(id, {'state': 'failed', 'last_error': 'could not be decrypted'});
      } on VaultTransportException catch (e) {
        if (e.kind == VaultErrorKind.rejected && e.status == 404) {
          failed++;
          await store.upsertMedia(id, {'state': 'failed', 'last_error': 'missing on server'});
        } else {
          await _handleFailure(e, 'media', {});
          break;
        }
      }
      onProgress?.call(done + failed, list.length);
      await _breathe();
    }
    if (done + failed > 0) {
      await store.log(
        kind: 'media',
        counts: {VaultCategory.media.name: done},
        host: transport.host,
        result: failed == 0 ? 'ok (restored)' : 'ok, $failed file(s) failed',
      );
    }
    return (done: done, failed: failed);
  }

  /// Marks the status for the restore screen (no network).
  void setStatus(VaultStatus s) => _hub.set(s);

  /// Local settings for a freshly restored phone.
  Future<void> adoptRestored() => store.update({
    'enabled': 1,
    'key_check_ok': 1,
    'categories': VaultStore.encodeCategories([for (final c in VaultCategory.values) if (c != VaultCategory.media) c]),
    'revoked': 0,
    'paused': 0,
  });

  /// JSON-safe description of the settings for tests/debug (no secrets exist here).
  Future<String> describe() async {
    final s = await store.settings();
    return jsonEncode({'enabled': s.enabled, 'cursor': s.cursor, 'cats': s.categories.map((c) => c.name).toList()});
  }
}

enum _Applied { yes, keptLocal, ignored }

/// What happened to one media file in a run.
class _MediaOutcome {
  const _MediaOutcome({
    required this.bytes,
    required this.reachedServer,
    required this.progressed,
    this.stoppedByUser = false,
    this.error,
    this.localProblem,
  });

  /// Sealed bytes the server accepted in this run.
  final int bytes;

  /// The server answered at least one HEAD in this run.
  final bool reachedServer;

  /// At least one piece was accepted in this run.
  final bool progressed;
  final bool stoppedByUser;
  final VaultTransportException? error;

  /// The file could not be read/sealed on the phone (fixed text, no ids).
  final String? localProblem;
}

/// Reads exactly n bytes at a time from a stream of byte chunks (one piece
/// of the sealed file per PUT). Pulling a piece is what runs the sealing.
class _Take {
  _Take(Stream<Uint8List> s) : _it = StreamIterator<Uint8List>(s);
  final StreamIterator<Uint8List> _it;
  Uint8List? _rest;

  Future<Uint8List> next(int n) async {
    final out = Uint8List(n);
    var at = 0;
    while (at < n) {
      var b = _rest;
      _rest = null;
      if (b == null) {
        if (!await _it.moveNext()) throw const VaultCryptoException('media file shorter than recorded');
        b = _it.current;
      }
      final k = min(n - at, b.length);
      out.setRange(at, at + k, b);
      at += k;
      if (k < b.length) _rest = Uint8List.sublistView(b, k);
    }
    return out;
  }

  Future<void> cancel() => _it.cancel();
}
