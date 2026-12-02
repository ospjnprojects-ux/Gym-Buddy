/// What a scanned sticker means, and the intake that holds tags back until the
/// user is signed in (ADDENDUM T). No screens here.
library;

import 'dart:async';

import 'package:flutter/foundation.dart';

import 'gym.dart';
import 'haptics.dart';
import 'machine.dart';
import 'nfc_service.dart';
import 'nfc_store.dart';

/// The meaning of one tag.
sealed class NfcResult {
  const NfcResult(this.uid);
  final String uid;
}

/// A sticker paired with a machine.
class MachineScanned extends NfcResult {
  const MachineScanned(super.uid, this.machine, this.tag);
  final Machine machine;
  final NfcTag tag;
}

/// A sticker paired with a location (gym / home / other): a check-in.
class LocationScanned extends NfcResult {
  const LocationScanned(super.uid, this.location, this.tag);
  final Gym location;
  final NfcTag tag;
}

/// Not paired yet (or its machine / location was deleted: [stale] is the old
/// pairing, so the screen can say so and offer to pair it again).
class UnknownTag extends NfcResult {
  const UnknownTag(super.uid, {this.stale});
  final NfcTag? stale;
}

class NfcRouter {
  NfcRouter._();

  /// Looks the tag up (normalising [rawUid]) and plays the read tick.
  /// A malformed id is an [UnknownTag] with the raw text.
  static Future<NfcResult> handle(String rawUid) async {
    final uid = normalizeUid(rawUid);
    if (uid == null) return UnknownTag(rawUid);
    Haptics.play(HapticEvent.nfcRead);
    final tag = await NfcTagDb.instance.find(uid);
    if (tag == null) return UnknownTag(uid);
    if (tag.isMachine) {
      final m = await MachineDb.instance.byId(tag.targetId);
      return m == null || m.deleted ? UnknownTag(uid, stale: tag) : MachineScanned(uid, m, tag);
    }
    final g = await GymDb.instance.byId(tag.targetId);
    return g == null ? UnknownTag(uid, stale: tag) : LocationScanned(uid, g, tag);
  }
}

/// Receives tags from the OS (cold start intent, warm intents) and from the
/// foreground reader, and hands the routed results to [onResult] ONLY after
/// [unlock] was called (login done) and a handler is attached. Until then tags
/// wait in a queue (oldest first, repeats collapsed, at most [maxQueue]).
class NfcIntake {
  // ignore: prefer_initializing_formals
  NfcIntake({NfcService? service}) : _service = service;

  static NfcIntake instance = NfcIntake();

  static const maxQueue = 5;

  final NfcService? _service;
  NfcService get service => _service ?? NfcService.current;

  final _queue = <String>[];
  bool _unlocked = false;
  bool _started = false;
  bool _flushing = false;
  StreamSubscription<String>? _sub;

  /// Called with every routed result. UI sets it once (e.g. in the app shell).
  FutureOr<void> Function(NfcResult r)? onResult;

  bool get unlocked => _unlocked;

  /// Tags waiting for unlock / a handler.
  List<String> get pending => List.unmodifiable(_queue);

  /// Listens for warm intents and picks up the cold-start tag (queued). Safe
  /// to call repeatedly.
  Future<void> start() async {
    if (_started) return;
    _started = true;
    _sub = service.launchTags.listen(submit);
    final cold = await service.takeColdStartTag();
    if (cold != null) await submit(cold);
  }

  /// Login / unlock happened: deliver everything that waited.
  Future<void> unlock() {
    _unlocked = true;
    return _flush();
  }

  /// Signed out: tags queue again (what was queued stays).
  void lock() => _unlocked = false;

  /// Sets the handler and delivers waiting tags when unlocked.
  Future<void> attach(FutureOr<void> Function(NfcResult r) handler) {
    onResult = handler;
    return _flush();
  }

  /// One tag arrived (from any source). Queued while locked / unattached.
  Future<void> submit(String rawUid) async {
    final uid = normalizeUid(rawUid);
    if (uid == null) return;
    if (!(_unlocked && onResult != null) || _flushing) {
      if (_queue.isEmpty || _queue.last != uid) _queue.add(uid);
      if (_queue.length > maxQueue) _queue.removeAt(0);
      if (_unlocked && onResult != null) await _flush();
      return;
    }
    await _deliver(uid);
  }

  Future<void> _deliver(String uid) async {
    final h = onResult;
    if (h == null) return;
    try {
      await h(await NfcRouter.handle(uid));
    } catch (e, st) {
      debugPrint('NFC handler failed: $e\n$st');
    }
  }

  Future<void> _flush() async {
    if (_flushing || !_unlocked || onResult == null) return;
    _flushing = true;
    try {
      while (_queue.isNotEmpty && _unlocked && onResult != null) {
        await _deliver(_queue.removeAt(0));
      }
    } finally {
      _flushing = false;
    }
  }

  Future<void> dispose() async {
    await _sub?.cancel();
    _sub = null;
    _started = false;
    _queue.clear();
    _unlocked = false;
    onResult = null;
  }
}
