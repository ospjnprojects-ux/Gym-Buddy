/// Presence (ADDENDUM V): geofence enter / exit events and optional periodic
/// samples per saved gym, kept locally for 90 days (table `presence_events`,
/// never synced, recorded only after the user opted in). From them: visits
/// (arrival, departure, dwell), the first arrival of a day and "at the gym
/// now". Pure model + a store with an in-memory fake.
library;

import 'package:sqflite/sqflite.dart' show ConflictAlgorithm;
import 'package:uuid/uuid.dart';

import '../db.dart';
import 'time_math.dart';

enum PresenceKind {
  enter,
  exit,

  /// Periodic sample: the phone was inside the gym's radius.
  sampleIn,

  /// Periodic sample: the phone was outside.
  sampleOut;

  bool get isInside => this == enter || this == sampleIn;

  static PresenceKind? parse(Object? v) {
    for (final k in values) {
      if (k.name == v) return k;
    }
    return null;
  }
}

class PresenceEvent {
  PresenceEvent({
    String? id,
    required this.gymId,
    required this.kind,
    required DateTime at,
    this.lat,
    this.lon,
  }) : id = id ?? const Uuid().v4(),
       at = at.toUtc();

  final String id;
  final String gymId;
  final PresenceKind kind;

  /// UTC.
  final DateTime at;
  final double? lat, lon;

  Map<String, Object?> toRow() => {
    'id': id,
    'gym_id': gymId,
    'kind': kind.name,
    'at': at.toIso8601String(),
    'lat': lat,
    'lon': lon,
  };

  static PresenceEvent? fromRow(Map<String, Object?> r) {
    final k = PresenceKind.parse(r['kind']);
    final at = parseIso(r['at'] as String?);
    if (k == null || at == null || r['gym_id'] is! String || r['id'] is! String) return null;
    return PresenceEvent(
      id: r['id'] as String,
      gymId: r['gym_id'] as String,
      kind: k,
      at: at,
      lat: (r['lat'] as num?)?.toDouble(),
      lon: (r['lon'] as num?)?.toDouble(),
    );
  }

  Map<String, dynamic> toJson() => {
    'id': id,
    'gym_id': gymId,
    'kind': kind.name,
    'at': at.toIso8601String(),
    if (lat != null) 'lat': lat,
    if (lon != null) 'lon': lon,
  };

  /// Lenient: null when the map is not an event (the native queue may hold junk).
  static PresenceEvent? fromJson(Object? j) =>
      j is Map ? fromRow(Map<String, Object?>.from(j)) : null;
}

/// One stay at a gym.
class Visit {
  const Visit({required this.gymId, required this.arrival, this.departure});
  final String gymId;

  /// UTC.
  final DateTime arrival;

  /// UTC, null while the visit is still open.
  final DateTime? departure;

  bool get isOpen => departure == null;

  /// Time spent: until [departure], or until [now] for an open visit.
  Duration dwell(DateTime now) => (departure ?? now.toUtc()).difference(arrival);

  /// "YYYY-MM-DD" of the local day of the arrival.
  String get day => localDay(arrival);
}

class PresenceModel {
  /// Derives visits from [events] (any order). [now] is the clock; a visit
  /// whose last sign of life is more than [maxOpenHours] old is treated as
  /// closed by a missed exit (the phone was off), so it never sticks forever.
  PresenceModel(Iterable<PresenceEvent> events, {required DateTime now, this.maxOpenHours = 12})
    : now = now.toUtc(),
      visits = _derive(events, now.toUtc(), maxOpenHours);

  static const retention = Duration(days: 90);

  final DateTime now;
  final int maxOpenHours;

  /// Oldest first.
  final List<Visit> visits;

  static List<Visit> _derive(Iterable<PresenceEvent> events, DateTime now, int maxOpenHours) {
    final byGym = <String, List<PresenceEvent>>{};
    for (final e in events) {
      if (e.at.isAfter(now)) continue;
      byGym.putIfAbsent(e.gymId, () => []).add(e);
    }
    final out = <Visit>[];
    final limit = Duration(hours: maxOpenHours);
    for (final g in byGym.entries) {
      final list = g.value..sort((a, b) => a.at.compareTo(b.at));
      DateTime? arrival, lastSeen;
      void close(DateTime? end) {
        if (arrival != null) out.add(Visit(gymId: g.key, arrival: arrival!, departure: end));
        arrival = null;
      }

      for (final e in list) {
        if (e.kind.isInside) {
          if (arrival != null && e.at.difference(lastSeen!) > limit) {
            close(lastSeen); // a long silence: the exit was missed
          }
          arrival ??= e.at;
          lastSeen = e.at;
        } else {
          close(e.at);
          lastSeen = e.at;
        }
      }
      if (arrival != null) close(now.difference(lastSeen!) > limit ? lastSeen : null);
    }
    out.sort((a, b) => a.arrival.compareTo(b.arrival));
    return List.unmodifiable(out);
  }

  /// The open visit (at [gymId], or at any gym), if the user is there now.
  Visit? current([String? gymId]) {
    Visit? best;
    for (final v in visits) {
      if (v.isOpen && (gymId == null || v.gymId == gymId)) {
        if (best == null || v.arrival.isAfter(best.arrival)) best = v;
      }
    }
    return best;
  }

  bool atGymNow([String? gymId]) => current(gymId) != null;

  /// Visits that began on the local day [day] ("YYYY-MM-DD"), oldest first.
  List<Visit> visitsOn(String day) => [
    for (final v in visits)
      if (v.day == day) v,
  ];

  /// The first arrival on [day] at [gymId] (any gym when null), UTC.
  DateTime? arrivalOn(String day, [String? gymId]) {
    for (final v in visits) {
      if (v.day == day && (gymId == null || v.gymId == gymId)) return v.arrival;
    }
    return null;
  }

  /// Day -> first arrival (any gym) for every day with a visit.
  Map<String, DateTime> get firstArrivalByDay {
    final m = <String, DateTime>{};
    for (final v in visits) {
      m.putIfAbsent(v.day, () => v.arrival);
    }
    return m;
  }

  /// Total time spent at gyms that began on [day].
  Duration dwellOn(String day) => visitsOn(day).fold(Duration.zero, (a, v) => a + v.dwell(now));
}

/// Storage of presence events (per user).
abstract class PresenceStore {
  Future<void> add(PresenceEvent e);

  /// Oldest first. [since] filters by time.
  Future<List<PresenceEvent>> events({DateTime? since});

  /// Deletes events older than the 90 day retention; returns how many.
  Future<int> prune(DateTime now);

  /// Deletes everything (the user turned presence off and chose to forget).
  Future<void> clear();
}

class MemoryPresenceStore implements PresenceStore {
  final List<PresenceEvent> all = [];

  @override
  Future<void> add(PresenceEvent e) async {
    if (all.any((x) => x.id == e.id)) return;
    all.add(e);
  }

  @override
  Future<List<PresenceEvent>> events({DateTime? since}) async {
    final l = [...all]..sort((a, b) => a.at.compareTo(b.at));
    return [
      for (final e in l)
        if (since == null || !e.at.isBefore(since.toUtc())) e,
    ];
  }

  @override
  Future<int> prune(DateTime now) async {
    final cut = now.toUtc().subtract(PresenceModel.retention);
    final n = all.length;
    all.removeWhere((e) => e.at.isBefore(cut));
    return n - all.length;
  }

  @override
  Future<void> clear() async => all.clear();
}

/// SQLite (`presence_events`), scoped to [Scope.uid].
class DbPresenceStore implements PresenceStore {
  @override
  Future<void> add(PresenceEvent e) async => (await NotesDb.instance.db).insert(
    'presence_events',
    {...e.toRow(), 'user_id': Scope.uid},
    conflictAlgorithm: ConflictAlgorithm.ignore,
  );

  @override
  Future<List<PresenceEvent>> events({DateTime? since}) async {
    final rows = await (await NotesDb.instance.db).query(
      'presence_events',
      where: since == null ? 'user_id = ?' : 'user_id = ? AND at >= ?',
      whereArgs: [Scope.uid, if (since != null) since.toUtc().toIso8601String()],
      orderBy: 'at ASC',
    );
    return [for (final r in rows) ?PresenceEvent.fromRow(r)];
  }

  @override
  Future<int> prune(DateTime now) async => (await NotesDb.instance.db).delete(
    'presence_events',
    where: 'user_id = ? AND at < ?',
    whereArgs: [Scope.uid, now.toUtc().subtract(PresenceModel.retention).toIso8601String()],
  );

  @override
  Future<void> clear() async => (await NotesDb.instance.db).delete(
    'presence_events',
    where: 'user_id = ?',
    whereArgs: [Scope.uid],
  );
}
