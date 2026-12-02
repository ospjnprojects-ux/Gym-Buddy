import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:uuid/uuid.dart';

import 'db.dart';

/// Default radius of a saved gym: a session started within it is "at the gym".
const gymRadiusM = 150.0;

typedef LatLon = ({double lat, double lon});

double? _num(Object? v) => v is num && v.isFinite ? v.toDouble() : null;

LatLon? _valid(double? lat, double? lon) =>
    lat != null && lon != null && lat.abs() <= 90 && lon.abs() <= 180 ? (lat: lat, lon: lon) : null;

/// Great-circle distance in metres.
double distanceM(double lat1, double lon1, double lat2, double lon2) {
  const r = 6371000.0;
  double rad(double d) => d * math.pi / 180;
  final dLat = rad(lat2 - lat1), dLon = rad(lon2 - lon1);
  final a =
      math.pow(math.sin(dLat / 2), 2) +
      math.cos(rad(lat1)) * math.cos(rad(lat2)) * math.pow(math.sin(dLon / 2), 2);
  return 2 * r * math.asin(math.min(1, math.sqrt(a)));
}

/// "28.613900, 77.209000".
String formatLatLon(double lat, double lon) =>
    '${lat.toStringAsFixed(6)}, ${lon.toStringAsFixed(6)}';

// ------------------------------------------------------------ coordinates

const _n = r'[-+]?\d{1,3}(?:\.\d+)?';
const _pair = '($_n)\\s*,\\s*($_n)';

/// Parses pasted coordinates: "28.6139, 77.2090", "28.6139 77.2090",
/// "28.6139° N, 77.2090° E", "N 28.6139 E 77.2090", DMS
/// (28°36'50"N 77°12'32"E) and Google Maps URLs (!3dLAT!4dLON, ?q= / ll= /
/// query= / center=, @lat,lon,zoom, /place/lat,lon). Null when invalid or
/// out of range.
LatLon? parseCoordinates(String raw) {
  var s = raw.trim();
  if (s.isEmpty) return null;
  try {
    s = Uri.decodeFull(s);
  } catch (_) {}
  final url = RegExp(
    r'^(https?://|www\.|maps\.|goo\.gl)|google\.[a-z.]+/',
    caseSensitive: false,
  ).hasMatch(s);
  if (!url) return _plain(s.replaceFirst(RegExp(r'^geo:', caseSensitive: false), ''));
  final u = s.replaceAll('+', ' ');
  for (final re in [
    RegExp(r'!3d([-+]?\d+(?:\.\d+)?)!4d([-+]?\d+(?:\.\d+)?)'), // the dropped pin / place
    RegExp('[?&](?:q|ll|query|center|destination|daddr|sll)=\\s*(?:loc:)?\\s*$_pair'),
    RegExp('@$_pair'),
    RegExp('/(?:place|search|dir)/$_pair'),
  ]) {
    final m = re.firstMatch(u);
    if (m != null) return _valid(double.tryParse(m[1]!), double.tryParse(m[2]!));
  }
  return null; // a URL without coordinates (e.g. a short link)
}

/// One component: optional hemisphere letter (leading OR trailing), degrees,
/// optional minutes and seconds.
const _dms =
    '\\s*(\\d+(?:\\.\\d+)?)?\\s*(?:°|º|deg\\b)?\\s*'
    '(?:(\\d+(?:\\.\\d+)?)\\s*[\'′’]\\s*)?'
    '(?:(\\d+(?:\\.\\d+)?)\\s*(?:"|″|”|\'\')\\s*)?';
final _leading = RegExp('([NSEWnsew])\\s*([-+])?$_dms', caseSensitive: false);
final _trailing = RegExp('([-+])?$_dms([NSEWnsew])?', caseSensitive: false);

LatLon? _plain(String s) {
  final lead = RegExp(r'^[NSEWnsew](?![a-zA-Z])').hasMatch(s);
  final re = lead ? _leading : _trailing;
  final comps = <({double v, String? h})>[];
  final rest = s.replaceAllMapped(re, (m) {
    // Groups: leading = (h, sign, deg, min, sec); trailing = (sign, deg, min, sec, h).
    final h = lead ? m[1] : m[5];
    final sign = lead ? m[2] : m[1];
    final deg = lead ? m[3] : m[2];
    final min = lead ? m[4] : m[3];
    final sec = lead ? m[5] : m[4];
    if (deg == null) return m[0]!.trim().isEmpty ? m[0]! : 'x'; // letters alone = junk
    final mm = double.parse(min ?? '0'), ss = double.parse(sec ?? '0');
    if (mm >= 60 || ss >= 60 || ((min != null || sec != null) && deg.contains('.'))) {
      return 'x';
    }
    var v = double.parse(deg) + mm / 60 + ss / 3600;
    final hu = h?.toUpperCase();
    if (sign == '-' || hu == 'S' || hu == 'W') v = -v;
    if (sign == '-' && (hu == 'S' || hu == 'W')) return 'x'; // double negative
    comps.add((v: v, h: hu));
    return ' ';
  });
  if (comps.length != 2 || !RegExp(r'^[\s,;/]*$').hasMatch(rest)) return null;
  var (a, b) = (comps[0], comps[1]);
  bool isLon(String? h) => h == 'E' || h == 'W';
  bool isLat(String? h) => h == 'N' || h == 'S';
  if (isLon(a.h) && (b.h == null || isLat(b.h))) (a, b) = (b, a); // "E .., N .."
  if (isLon(a.h) || isLat(b.h)) return null;
  return _valid(a.v, b.v);
}

// -------------------------------------------------------------------- Gym

/// Location kinds (ADDENDUM O): a Gym row is any saved location.
const gymKindGym = 'gym', gymKindHome = 'home', gymKindOther = 'other';
const gymKinds = [gymKindGym, gymKindHome, gymKindOther];

/// Fixed id of the per-user default HOME location, so every device of a user
/// creates the SAME row (sync merges it instead of duplicating it).
const homeLocationId = '00000000-0000-4000-8000-000000000a01';

/// A saved location (gym, home or other; synced like routines; wire key "gyms").
class Gym {
  Gym({
    String? id,
    this.name = '',
    required this.lat,
    required this.lon,
    this.radiusM = gymRadiusM,
    this.kind = gymKindGym,
    String? updatedAt,
    this.deleted = false,
    this.dirty = true,
  }) : id = id ?? const Uuid().v4(),
       updatedAt = updatedAt ?? nowUtc();

  final String id;
  String name;
  double lat, lon, radiusM;

  /// "gym" | "home" | "other".
  String kind;
  String updatedAt;
  bool deleted;
  bool dirty;

  /// Lenient: bad coordinates become 0,0; a bad radius the default.
  factory Gym.fromJson(Map<String, dynamic> j, {bool dirty = false}) {
    final r = _num(j['radius_m']);
    return Gym(
      id: j['id'] as String,
      name: j['name'] as String? ?? '',
      lat: _num(j['lat']) ?? 0,
      lon: _num(j['lon']) ?? 0,
      radiusM: r != null && r > 0 ? r : gymRadiusM,
      kind: gymKinds.contains(j['kind']) ? j['kind'] as String : gymKindGym,
      updatedAt: j['updated_at'] as String? ?? nowUtc(),
      deleted: j['deleted'] == true || j['deleted'] == 1,
      dirty: dirty,
    );
  }

  factory Gym.fromRow(Map<String, Object?> r) =>
      Gym.fromJson(Map<String, dynamic>.from(r), dirty: r['dirty'] == 1);

  Map<String, dynamic> toJson() => {
    'id': id,
    'name': name,
    'lat': lat,
    'lon': lon,
    'radius_m': radiusM,
    'kind': kind,
    'updated_at': updatedAt,
    'deleted': deleted,
  };

  Map<String, Object?> toRow() => toJson()
    ..['deleted'] = deleted ? 1 : 0
    ..['dirty'] = dirty ? 1 : 0;

  /// The default HOME location (no coordinates needed).
  factory Gym.home({String? updatedAt}) => Gym(
    id: homeLocationId,
    name: 'Home',
    lat: 0,
    lon: 0,
    kind: gymKindHome,
    updatedAt: updatedAt,
  );

  bool get isHome => kind == gymKindHome;

  String get title => name.trim().isEmpty ? (isHome ? 'Home' : 'Gym') : name.trim();

  bool contains(double lat, double lon) => distanceM(this.lat, this.lon, lat, lon) <= radiusM;

  void touch() {
    updatedAt = nowUtc();
    dirty = true;
  }
}

/// The nearest saved gym whose radius contains the fix, if any.
Gym? gymAt(Iterable<Gym> gyms, double lat, double lon) {
  Gym? best;
  var bestD = double.infinity;
  for (final g in gyms) {
    if (g.deleted || g.isHome) continue; // Home has no place on the map
    final d = distanceM(g.lat, g.lon, lat, lon);
    if (d <= g.radiusM && d < bestD) (best, bestD) = (g, d);
  }
  return best;
}

class GymDb with UserTable {
  GymDb._();
  static final GymDb instance = GymDb._();

  @override
  String get table => 'gyms';

  /// Bumped on every write, so open lists can refresh (e.g. Undo).
  final changes = ValueNotifier<int>(0);

  Future<List<Gym>> _query(String where) async =>
      (await rows(where: where, orderBy: 'name COLLATE NOCASE')).map(Gym.fromRow).toList();

  Future<List<Gym>> all() => _query('deleted = 0');

  /// A live location by id (null when missing or deleted).
  Future<Gym?> byId(String id) async {
    final r = await rows(where: 'deleted = 0 AND id = ?', args: [id]);
    return r.isEmpty ? null : Gym.fromRow(r.first);
  }

  /// The live HOME location of this user, created (or revived) when missing.
  /// Idempotent; the same fixed id on every device.
  Future<Gym> ensureHome() async {
    final live = await _query("deleted = 0 AND kind = 'home'");
    if (live.isNotEmpty) return live.first;
    final old = await rows(where: 'id = ?', args: [homeLocationId]);
    final home = old.isEmpty ? Gym.home() : (Gym.fromRow(old.first)..deleted = false..kind = gymKindHome);
    await save(home);
    return home;
  }

  /// Live locations of one [kind].
  Future<List<Gym>> ofKind(String kind) => _query("deleted = 0 AND kind = '${gymKinds.contains(kind) ? kind : gymKindGym}'");

  Future<void> save(Gym g) async {
    g.touch();
    await put(g.toRow());
    changes.value++;
  }

  Future<void> softDelete(Gym g) async {
    g.deleted = true;
    await save(g);
  }

  Future<List<Gym>> dirty() => _query('dirty = 1');

  Future<void> markClean(List<Gym> sent) => markCleanRows(sent.map((g) => g.toRow()));

  Future<int> applyRemote(List<Gym> remote) async {
    final n = await applyRemoteRows(remote.map((g) => g.toRow()));
    if (n > 0) changes.value++;
    return n;
  }
}
