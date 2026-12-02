/// Media references and the end-of-session check-in (ADDENDUM I wire
/// formats). Pure data, lenient parsing, unknown keys preserved.
library;

import 'package:uuid/uuid.dart';

const kindPhoto = 'photo', kindVoice = 'voice', kindVideo = 'video';
const mediaKinds = [kindPhoto, kindVoice, kindVideo];

/// Server limits (bytes) per kind; the phone checks them before queueing.
const mediaLimits = {kindPhoto: 8 << 20, kindVoice: 15 << 20, kindVideo: 80 << 20};

/// Uuid-like ids only (the server validates the same way).
final _idRe = RegExp(r'^[0-9a-fA-F-]{8,64}$');
bool validMediaId(String id) => _idRe.hasMatch(id);

String mediaExt(String kind, [String? mime]) => switch (kind) {
  kindPhoto => 'jpg',
  kindVoice => 'm4a',
  _ => mime == 'video/3gpp' ? '3gp' : 'mp4',
};

String defaultMime(String kind) => switch (kind) {
  kindPhoto => 'image/jpeg',
  kindVoice => 'audio/mp4',
  _ => 'video/mp4',
};

class MediaRef {
  MediaRef({
    String? id,
    required this.kind,
    String? mime,
    this.bytes = 0,
    this.durationS,
    String? createdAt,
    Map<String, dynamic>? extra,
  }) : id = id ?? const Uuid().v4(),
       mime = mime ?? defaultMime(kind),
       createdAt = createdAt ?? DateTime.now().toUtc().toIso8601String(),
       extra = extra ?? {};

  final String id;
  final String kind;
  final String mime;
  int bytes;
  int? durationS;
  final String createdAt;
  final Map<String, dynamic> extra;

  static const _keys = {'id', 'kind', 'mime', 'bytes', 'duration_s', 'created_at'};

  /// Null for junk (no valid id / kind) so one bad entry never loses the rest.
  static MediaRef? tryJson(Object? j, [String? kind]) {
    if (j is! Map) return null;
    final id = j['id'], k = j['kind'] ?? kind;
    if (id is! String || !validMediaId(id) || !mediaKinds.contains(k)) return null;
    final b = j['bytes'], d = j['duration_s'], m = j['mime'], c = j['created_at'];
    return MediaRef(
      id: id,
      kind: k as String,
      mime: m is String && m.isNotEmpty ? m : null,
      bytes: b is num && b >= 0 ? b.round() : 0,
      durationS: d is num && d >= 0 ? d.round() : null,
      createdAt: c is String && c.isNotEmpty ? c : null,
      extra: {
        for (final e in j.entries)
          if (e.key is String && !_keys.contains(e.key)) e.key as String: e.value,
      },
    );
  }

  Map<String, dynamic> toJson() => {
    ...extra,
    'id': id,
    'kind': kind,
    'mime': mime,
    'bytes': bytes,
    'duration_s': durationS,
    'created_at': createdAt,
  };

  /// `media/<id>.<ext>` below the app documents dir.
  String get fileName => '$id.${mediaExt(kind, mime)}';

  DateTime get created => DateTime.tryParse(createdAt)?.toLocal() ?? DateTime(1970);
}

List<MediaRef> mediaList(Object? v, String kind) =>
    v is List ? v.map((e) => MediaRef.tryJson(e, kind)).nonNulls.toList() : [];

/// Workout "checkin": body weight, note, photos, voice notes, videos.
class Checkin {
  Checkin({
    this.bodyWeightKg,
    this.note = '',
    List<MediaRef>? photos,
    List<MediaRef>? voice,
    List<MediaRef>? videos,
    String? at,
    Map<String, dynamic>? extra,
  }) : photos = photos ?? [],
       voice = voice ?? [],
       videos = videos ?? [],
       at = at ?? DateTime.now().toUtc().toIso8601String(),
       extra = extra ?? {};

  double? bodyWeightKg;
  String note;
  List<MediaRef> photos, voice, videos;
  String at;
  Map<String, dynamic> extra;

  static const _keys = {'body_weight_kg', 'note', 'photos', 'voice', 'videos', 'at'};

  /// Null when absent / not an object.
  static Checkin? tryJson(Object? j) {
    if (j is! Map) return null;
    final w = j['body_weight_kg'], n = j['note'], a = j['at'];
    return Checkin(
      bodyWeightKg: w is num && w.isFinite && w > 0 && w < 1000 ? w.toDouble() : null,
      note: n is String ? n : '',
      photos: mediaList(j['photos'], kindPhoto),
      voice: mediaList(j['voice'], kindVoice),
      videos: mediaList(j['videos'], kindVideo),
      at: a is String && a.isNotEmpty ? a : null,
      extra: {
        for (final e in j.entries)
          if (e.key is String && !_keys.contains(e.key)) e.key as String: e.value,
      },
    );
  }

  Map<String, dynamic> toJson() => {
    ...extra,
    'body_weight_kg': bodyWeightKg,
    'note': note,
    'photos': [for (final m in photos) m.toJson()],
    'voice': [for (final m in voice) m.toJson()],
    'videos': [for (final m in videos) m.toJson()],
    'at': at,
  };

  Checkin copy() => Checkin.tryJson(toJson())!;

  bool get isEmpty =>
      bodyWeightKg == null &&
      note.trim().isEmpty &&
      photos.isEmpty &&
      voice.isEmpty &&
      videos.isEmpty;

  List<MediaRef> get allMedia => [...photos, ...voice, ...videos];

  List<MediaRef> listFor(String kind) => switch (kind) {
    kindPhoto => photos,
    kindVoice => voice,
    _ => videos,
  };

  /// Removes [id] from any list; returns (kind list, index, ref) for Undo.
  ({List<MediaRef> list, int index, MediaRef ref})? remove(String id) {
    for (final l in [photos, voice, videos]) {
      final i = l.indexWhere((m) => m.id == id);
      if (i >= 0) return (list: l, index: i, ref: l.removeAt(i));
    }
    return null;
  }
}

/// Body weight in [kg] moved by [delta] (0.1 steps), 20..400 kg.
double stepBodyWeight(double kg, double delta) =>
    (((kg + delta) * 10).round() / 10).clamp(20.0, 400.0);
