/// NFC check-ins (ADDENDUM T): the pure model and the "at the gym by
/// check-in" rule. LOCAL ONLY: never synced, never uploaded.
library;

import 'package:uuid/uuid.dart';

import 'db.dart' show parseTs;
import 'gym.dart';

/// How a check-in happened.
const checkinViaNfc = 'nfc', checkinViaManual = 'manual';

/// A workout whose start is within this long AFTER a check-in at its location
/// counts as "at the gym" (verified, in addition to GPS).
const nfcCheckinWindow = Duration(minutes: 90);

/// The current location is forgotten this long after the check-in.
const currentLocationTtl = Duration(hours: 6);

class NfcCheckin {
  NfcCheckin({String? id, required this.locationId, DateTime? at, this.via = checkinViaNfc})
    : id = id ?? const Uuid().v4(),
      at = (at ?? DateTime.now()).toUtc();

  final String id;
  final String locationId;

  /// UTC.
  final DateTime at;

  /// 'nfc' | 'manual'.
  final String via;

  factory NfcCheckin.fromRow(Map<String, Object?> r) => NfcCheckin(
    id: r['id'] as String,
    locationId: r['location_id'] as String,
    at: parseTs(r['at'] as String? ?? ''),
    via: r['via'] == checkinViaManual ? checkinViaManual : checkinViaNfc,
  );

  Map<String, Object?> toRow() => {
    'id': id,
    'location_id': locationId,
    'at': at.toIso8601String(),
    'via': via,
  };

  @override
  String toString() => 'NfcCheckin($locationId @ ${at.toIso8601String()} $via)';
}

/// The check-in that makes a session starting at [startIso] "at the gym":
/// the latest one at or before the start, at most [nfcCheckinWindow] before
/// it. With [locationId] only check-ins at that location count; Home
/// check-ins (per [gyms]) never verify a gym visit. Null when none matches.
NfcCheckin? matchingCheckin(
  String? startIso,
  Iterable<NfcCheckin> checkins, {
  String? locationId,
  Iterable<Gym> gyms = const [],
}) {
  final start = startIso == null || startIso.isEmpty ? null : DateTime.tryParse(startIso)?.toUtc();
  if (start == null) return null;
  final homes = {for (final g in gyms) if (g.isHome) g.id};
  NfcCheckin? best;
  for (final c in checkins) {
    if (homes.contains(c.locationId)) continue;
    if (locationId != null && c.locationId != locationId) continue;
    final age = start.difference(c.at);
    if (age.isNegative || age > nfcCheckinWindow) continue;
    if (best == null || c.at.isAfter(best.at)) best = c;
  }
  return best;
}
