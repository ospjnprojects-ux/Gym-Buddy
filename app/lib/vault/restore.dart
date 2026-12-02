// Restore on a new phone: typed phrase -> checksum -> key-check item on the
// server (decides whether it is the RIGHT phrase before anything is
// downloaded) -> full pull with progress -> media -> normal backup resumes.
import 'dart:async';
import 'dart:typed_data';

import 'bip39.dart';
import 'crypto.dart';
import 'item_codec.dart';
import 'key_manager.dart';
import 'status.dart';
import 'transport.dart';
import 'vault_store.dart';
import 'vault_sync.dart';

enum RestoreFailure {
  /// Words missing, an unknown word, or the checksum failed.
  badPhrase,

  /// The phrase is well-formed but is not the key of this account's vault.
  wrongPhrase,

  /// The server holds no vault for this account (no key-check item).
  noVault,

  /// Too many wrong tries: wait (see [RestoreResult.retryAt]).
  locked,

  /// Network / server problem; nothing was changed locally except what arrived.
  transport,
}

enum RestorePhase { checking, items, media, done }

class RestoreProgress {
  const RestoreProgress(this.phase, this.done, this.total);
  final RestorePhase phase;
  final int done, total;
}

class RestoreResult {
  const RestoreResult.ok({this.items = 0, this.rows = 0, this.media = 0, this.mediaFailed = 0, this.unreadable = 0})
    : failure = null,
      phraseError = null,
      retryAt = null,
      transportError = null;
  const RestoreResult.failed(this.failure, {this.phraseError, this.retryAt, this.transportError})
    : items = 0,
      rows = 0,
      media = 0,
      mediaFailed = 0,
      unreadable = 0;

  final RestoreFailure? failure;
  final PhraseException? phraseError;
  final DateTime? retryAt;
  final VaultErrorKind? transportError;

  /// Items received, rows written, media files restored.
  final int items, rows, media, mediaFailed, unreadable;

  bool get ok => failure == null;
}

/// Local brake against guessing: after [maxTries] wrong phrases, [lockFor].
class AttemptLimiter {
  AttemptLimiter({this.maxTries = 5, this.lockFor = const Duration(minutes: 1), Clock? clock})
    : _now = clock ?? systemClock;
  final int maxTries;
  final Duration lockFor;
  final Clock _now;
  int _fails = 0;
  DateTime? _until;

  DateTime? lockedUntil() {
    final u = _until;
    if (u != null && _now().isBefore(u)) return u;
    if (u != null) {
      _until = null;
      _fails = 0;
    }
    return null;
  }

  void failed() {
    if (++_fails >= maxTries) _until = _now().add(lockFor);
  }

  void succeeded() {
    _fails = 0;
    _until = null;
  }
}

class VaultRestore {
  VaultRestore({
    required this.sync,
    required this.bip39,
    AttemptLimiter? limiter,
    this.random,
  }) : limiter = limiter ?? AttemptLimiter();

  final VaultSync sync;
  final Bip39 bip39;
  final AttemptLimiter limiter;
  final VaultRandom? random;

  KeyManager get _km => sync.keyManager;
  VaultTransport get _t => sync.transport;

  /// Scans the server's change pages for the key-check blob (it is the first
  /// item ever written, so this is normally the first page). Null = no vault.
  Future<Uint8List?> _findKeycheck() async {
    var since = 0;
    while (true) {
      final page = await _t.changes(since: since);
      for (final c in page.items) {
        if (c.id == keycheckItemId) return c.blob;
      }
      if (!page.more) return null;
      since = page.nextSeq;
    }
  }

  Future<RestoreResult> run(List<String> words, {void Function(RestoreProgress p)? onProgress, bool includeMedia = true}) async {
    final locked = limiter.lockedUntil();
    if (locked != null) return RestoreResult.failed(RestoreFailure.locked, retryAt: locked);

    final Uint8List mk;
    try {
      mk = _km.decodeOnly(words);
    } on PhraseException catch (e) {
      // A typo is not a guess at the real key; it still counts against the limit.
      limiter.failed();
      return RestoreResult.failed(RestoreFailure.badPhrase, phraseError: e);
    }

    onProgress?.call(const RestoreProgress(RestorePhase.checking, 0, 0));
    final keys = await VaultKeys.derive(mk);
    final codec = ItemCodec(keys, sync.userId, random: random);
    final Uint8List? check;
    try {
      check = await _findKeycheck();
    } on VaultTransportException catch (e) {
      return RestoreResult.failed(RestoreFailure.transport, transportError: e.kind);
    }
    if (check == null) return const RestoreResult.failed(RestoreFailure.noVault);
    if (!await codec.crypto.verifyKeycheck(check)) {
      limiter.failed();
      final l = limiter.lockedUntil();
      return RestoreResult.failed(RestoreFailure.wrongPhrase, retryAt: l);
    }
    limiter.succeeded();

    // Right phrase: keep the key, start from the beginning of the vault.
    await _km.storeFromPhrase(sync.userId, words);
    await sync.adoptRestored();
    await sync.store.setCursor(0);

    var total = 0;
    try {
      total = (await _t.stats()).items;
    } on VaultTransportException {
      // progress total unknown: still restores
    }
    onProgress?.call(RestoreProgress(RestorePhase.items, 0, total));
    final pull = await sync.pullAll(
      codec,
      onProgress: (done) => onProgress?.call(RestoreProgress(RestorePhase.items, done, total)),
    );
    if (pull.stopped) {
      return RestoreResult.failed(RestoreFailure.transport, transportError: _lastKind(sync.status));
    }
    var media = 0, failed = 0;
    if (includeMedia) {
      final m = await sync.pullMedia(keys, onProgress: (d, t) => onProgress?.call(RestoreProgress(RestorePhase.media, d, t)));
      media = m.done;
      failed = m.failed;
    }
    await sync.store.log(
      kind: 'restore',
      host: _t.host,
      result: 'ok',
      counts: {'items': pull.applied, 'media': media},
    );
    onProgress?.call(RestoreProgress(RestorePhase.done, pull.seen, total));
    await sync.refreshStatus();
    return RestoreResult.ok(
      items: pull.seen,
      rows: pull.applied,
      media: media,
      mediaFailed: failed,
      unreadable: pull.unreadable,
    );
  }

  VaultErrorKind? _lastKind(VaultStatus s) => switch (s.state) {
    VaultState.revoked => VaultErrorKind.revoked,
    VaultState.paused => VaultErrorKind.offline,
    _ => VaultErrorKind.server,
  };
}
