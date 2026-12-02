/// NFC repositories (ADDENDUM T). LOCAL ONLY: these tables are never synced
/// and have no sync category (the Privacy page lists them as staying on this
/// phone).
library;

import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'db.dart';
import 'gym.dart';
import 'nfc_checkin.dart';
import 'nfc_service.dart' show normalizeUid;
import 'workout_model.dart' show Workout;

export 'nfc_checkin.dart';

const nfcKindMachine = 'machine', nfcKindLocation = 'location';

/// One sticker. It belongs to exactly ONE target; a target may have many tags.
class NfcTag {
  NfcTag({
    required this.uid,
    required this.kind,
    required this.targetId,
    this.label = '',
    String? createdAt,
    String? updatedAt,
  }) : createdAt = createdAt ?? nowUtc(),
       updatedAt = updatedAt ?? nowUtc();

  /// Lowercase hex, no separators.
  final String uid;

  /// 'machine' | 'location'.
  final String kind;
  final String targetId;
  final String label;
  final String createdAt;
  final String updatedAt;

  bool get isMachine => kind == nfcKindMachine;
  bool get isLocation => kind == nfcKindLocation;

  factory NfcTag.fromRow(Map<String, Object?> r) => NfcTag(
    uid: r['uid'] as String,
    kind: r['kind'] == nfcKindLocation ? nfcKindLocation : nfcKindMachine,
    targetId: r['target_id'] as String,
    label: r['label'] as String? ?? '',
    createdAt: r['created_at'] as String?,
    updatedAt: r['updated_at'] as String?,
  );

  Map<String, Object?> toRow() => {
    'uid': uid,
    'kind': kind,
    'target_id': targetId,
    'label': label,
    'created_at': createdAt,
    'updated_at': updatedAt,
  };

  @override
  String toString() => 'NfcTag($uid -> $kind:$targetId)';
}

/// What [NfcTagDb.pair] did.
enum PairStatus {
  /// A new tag was saved.
  paired,

  /// The tag already belongs to this very target (nothing changed).
  alreadyHere,

  /// The tag belongs to ANOTHER target; nothing changed. Ask "Move this tag?"
  /// and call [NfcTagDb.move].
  needsMove,

  /// The tag was moved (from [PairResult.previous]).
  moved,
}

class PairResult {
  const PairResult(this.status, this.tag, [this.previous]);
  final PairStatus status;

  /// The tag now stored (for needsMove: the one that stays as it was).
  final NfcTag tag;

  /// The tag as it was before a move / the existing owner on needsMove.
  final NfcTag? previous;

  bool get changed => status == PairStatus.paired || status == PairStatus.moved;
}

class NfcTagDb with UserTable {
  NfcTagDb._();
  static final NfcTagDb instance = NfcTagDb._();

  @override
  String get table => 'nfc_tags';

  /// Bumped on every write, so open lists can refresh.
  final changes = ValueNotifier<int>(0);

  static String _uid(String raw) {
    final u = normalizeUid(raw);
    if (u == null) throw ArgumentError.value(raw, 'uid', 'not a tag id');
    return u;
  }

  Future<NfcTag?> find(String uid) async {
    final u = normalizeUid(uid);
    if (u == null) return null;
    final r = await rows(where: 'uid = ?', args: [u]);
    return r.isEmpty ? null : NfcTag.fromRow(r.first);
  }

  Future<List<NfcTag>> all() async =>
      (await rows(orderBy: 'created_at, uid')).map(NfcTag.fromRow).toList();

  Future<List<NfcTag>> forTarget(String kind, String targetId) async => (await rows(
    where: 'kind = ? AND target_id = ?',
    args: [kind, targetId],
    orderBy: 'created_at, uid',
  )).map(NfcTag.fromRow).toList();

  Future<int> countFor(String kind, String targetId) async => (await forTarget(kind, targetId)).length;

  /// Tag counts per machine id (for the tag chips on machine cards).
  Future<Map<String, int>> machineCounts() async {
    final out = <String, int>{};
    for (final r in await rows(where: 'kind = ?', args: [nfcKindMachine])) {
      final id = r['target_id'] as String;
      out[id] = (out[id] ?? 0) + 1;
    }
    return out;
  }

  /// Pairs [uid] with a target. A tag that belongs to another target is NOT
  /// moved unless [move] is true (otherwise [PairStatus.needsMove]).
  Future<PairResult> pair(
    String uid, {
    required String kind,
    required String targetId,
    String label = '',
    bool move = false,
  }) async {
    final u = _uid(uid);
    if (kind != nfcKindMachine && kind != nfcKindLocation) {
      throw ArgumentError.value(kind, 'kind', 'machine or location');
    }
    if (targetId.isEmpty) throw ArgumentError.value(targetId, 'targetId');
    final old = await find(u);
    if (old != null && old.kind == kind && old.targetId == targetId) {
      return PairResult(PairStatus.alreadyHere, old);
    }
    if (old != null && !move) return PairResult(PairStatus.needsMove, old, old);
    final tag = NfcTag(
      uid: u,
      kind: kind,
      targetId: targetId,
      label: label.isNotEmpty ? label : (old?.label ?? ''),
      createdAt: old?.createdAt,
    );
    await put(tag.toRow());
    changes.value++;
    return PairResult(old == null ? PairStatus.paired : PairStatus.moved, tag, old);
  }

  /// Moves an already paired tag to another target (the user said yes).
  Future<PairResult> move(String uid, {required String kind, required String targetId}) =>
      pair(uid, kind: kind, targetId: targetId, move: true);

  /// Removes one tag; true when it existed.
  Future<bool> unpair(String uid) async {
    final u = normalizeUid(uid);
    if (u == null) return false;
    final n = await (await db).delete(
      table,
      where: 'user_id = ? AND uid = ?',
      whereArgs: [Scope.uid, u],
    );
    if (n > 0) changes.value++;
    return n > 0;
  }

  /// Removes every tag of a target (e.g. when the machine is deleted).
  Future<int> unpairTarget(String kind, String targetId) async {
    final n = await (await db).delete(
      table,
      where: 'user_id = ? AND kind = ? AND target_id = ?',
      whereArgs: [Scope.uid, kind, targetId],
    );
    if (n > 0) changes.value++;
    return n;
  }
}

class NfcCheckinDb with UserTable {
  NfcCheckinDb._();
  static final NfcCheckinDb instance = NfcCheckinDb._();

  @override
  String get table => 'nfc_checkins';

  final changes = ValueNotifier<int>(0);

  /// Records a check-in at [locationId] ([at] defaults to now).
  Future<NfcCheckin> record(String locationId, {String via = checkinViaNfc, DateTime? at}) async {
    final c = NfcCheckin(locationId: locationId, via: via, at: at);
    await put(c.toRow());
    changes.value++;
    return c;
  }

  /// Newest first.
  Future<List<NfcCheckin>> all({int? limit}) async =>
      (await rows(orderBy: 'at DESC', limit: limit)).map(NfcCheckin.fromRow).toList();

  /// Check-ins at or after [since], newest first.
  Future<List<NfcCheckin>> since(DateTime since) async => (await rows(
    where: 'at >= ?',
    args: [since.toUtc().toIso8601String()],
    orderBy: 'at DESC',
  )).map(NfcCheckin.fromRow).toList();

  Future<NfcCheckin?> latest() async {
    final l = await all(limit: 1);
    return l.isEmpty ? null : l.first;
  }

  /// Check-ins that could verify a workout starting at [startIso].
  Future<List<NfcCheckin>> candidatesFor(String startIso) async {
    final s = DateTime.tryParse(startIso)?.toUtc();
    return s == null ? const [] : since(s.subtract(nfcCheckinWindow));
  }
}

/// Verifies [w] against the stored check-ins (ADDENDUM T): a start within 90
/// minutes after an NFC check-in at its location sets at_gym (never clears
/// it). Does NOT save; true when it verified. Never throws.
Future<bool> applyNfcAtGym(Workout w) async {
  try {
    final start = w.startAt;
    if (start == null || start.isEmpty) return false;
    final checkins = await NfcCheckinDb.instance.candidatesFor(start);
    if (checkins.isEmpty) return false;
    final gyms = await GymDb.instance.all();
    return w.applyNfcCheckins(checkins, gyms);
  } catch (_) {
    return false;
  }
}

/// Where the user is checked in right now (set by a check-in, forgotten after
/// 6 h or by the user). Kept per user in SharedPreferences so it survives an
/// app restart. [state] drives the "Checked in at ..." chip.
class CurrentLocation {
  CurrentLocation._();

  /// Tests replace the clock.
  static DateTime Function() clock = DateTime.now;

  static final ValueNotifier<({String locationId, DateTime since})?> state = ValueNotifier(null);

  static String get _key => 'current_location_${Scope.uid}';

  /// The active check-in, or null (an expired one is dropped here).
  static ({String locationId, DateTime since})? get active {
    final s = state.value;
    if (s == null) return null;
    if (clock().toUtc().difference(s.since) >= currentLocationTtl) {
      state.value = null;
      _forget();
      return null;
    }
    return s;
  }

  static String? get locationId => active?.locationId;

  /// Checks in at [locationId]: records the nfc_checkin row, sets the state.
  static Future<NfcCheckin> checkIn(String locationId, {String via = checkinViaNfc}) async {
    final c = await NfcCheckinDb.instance.record(locationId, via: via, at: clock());
    state.value = (locationId: locationId, since: c.at);
    await _save();
    return c;
  }

  /// "Not here any more".
  static Future<void> clear() async {
    state.value = null;
    await _forget();
  }

  /// Loads the stored state for the current user (call after login).
  static Future<void> restore() async {
    try {
      final raw = (await SharedPreferences.getInstance()).getString(_key);
      final j = raw == null ? null : jsonDecode(raw);
      if (j is Map && j['location_id'] is String && j['since'] is String) {
        state.value = (locationId: j['location_id'] as String, since: parseTs(j['since'] as String));
        active; // drops an expired one
        return;
      }
    } catch (_) {}
    state.value = null;
  }

  static Future<void> _save() async {
    final s = state.value;
    if (s == null) return;
    try {
      await (await SharedPreferences.getInstance()).setString(
        _key,
        jsonEncode({'location_id': s.locationId, 'since': s.since.toIso8601String()}),
      );
    } catch (_) {}
  }

  static Future<void> _forget() async {
    try {
      await (await SharedPreferences.getInstance()).remove(_key);
    } catch (_) {}
  }

  @visibleForTesting
  static void resetForTests() {
    clock = DateTime.now;
    state.value = null;
  }
}
