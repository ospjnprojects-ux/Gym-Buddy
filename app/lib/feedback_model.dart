import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:uuid/uuid.dart';

import 'checkin_model.dart';
import 'db.dart';

const feedbackKinds = ['idea', 'bug', 'other'];
const feedbackStatuses = ['new', 'seen', 'done'];
const feedbackKindLabels = {'idea': 'Idea', 'bug': 'Bug', 'other': 'Other'};
const feedbackStatusLabels = {'new': 'New', 'seen': 'Seen', 'done': 'Done'};

Object? _decoded(Object? v) {
  if (v is! String) return v;
  try {
    return jsonDecode(v);
  } on FormatException {
    return null;
  }
}

Map<String, dynamic> _extraOf(Object? v) {
  final d = _decoded(v);
  return d is Map ? Map<String, dynamic>.from(d) : {};
}

/// Feedback to the server owner (ADDENDUM I-C). "status" is server-owned:
/// the phone sends it but only the owner (/admin) changes it.
class FeedbackItem {
  FeedbackItem({
    String? id,
    this.kind = 'idea',
    this.message = '',
    List<MediaRef>? voice,
    this.appVersion = '',
    this.screen,
    String? createdAt,
    String? updatedAt,
    this.deleted = false,
    this.status = 'new',
    this.dirty = true,
    Map<String, dynamic>? extra,
  }) : id = id ?? const Uuid().v4(),
       voice = voice ?? [],
       createdAt = createdAt ?? nowUtc(),
       updatedAt = updatedAt ?? nowUtc(),
       extra = extra ?? {};

  final String id;
  String kind, message, appVersion;
  List<MediaRef> voice;
  String? screen;
  final String createdAt;
  String updatedAt;
  bool deleted;
  String status;
  bool dirty;
  Map<String, dynamic> extra;

  static const _keys = {
    'id', 'kind', 'message', 'voice', 'app_version', 'screen', 'created_at', //
    'updated_at', 'deleted', 'status', 'dirty', 'user_id', 'extra',
  };

  factory FeedbackItem.fromJson(Map<String, dynamic> j, {bool dirty = false}) {
    final k = j['kind'], s = j['status'], sc = j['screen'];
    return FeedbackItem(
      id: j['id'] as String,
      kind: feedbackKinds.contains(k) ? k as String : 'other',
      message: j['message'] as String? ?? '',
      voice: mediaList(_decoded(j['voice']), kindVoice),
      appVersion: j['app_version'] as String? ?? '',
      screen: sc is String && sc.isNotEmpty ? sc : null,
      createdAt: j['created_at'] as String?,
      updatedAt: j['updated_at'] as String? ?? nowUtc(),
      deleted: j['deleted'] == true || j['deleted'] == 1,
      status: feedbackStatuses.contains(s) ? s as String : 'new',
      dirty: dirty,
      extra: {
        ..._extraOf(j['extra']),
        for (final e in j.entries)
          if (!_keys.contains(e.key)) e.key: e.value,
      },
    );
  }

  factory FeedbackItem.fromRow(Map<String, Object?> r) =>
      FeedbackItem.fromJson(Map<String, dynamic>.from(r), dirty: r['dirty'] == 1);

  Map<String, dynamic> toJson() => {
    ...extra,
    'id': id,
    'kind': kind,
    'message': message,
    'voice': [for (final v in voice) v.toJson()],
    'app_version': appVersion,
    'screen': screen,
    'created_at': createdAt,
    'updated_at': updatedAt,
    'deleted': deleted,
    'status': status,
  };

  Map<String, Object?> toRow() => {
    for (final e in toJson().entries)
      if (_keys.contains(e.key)) e.key: e.value,
  }
    ..['voice'] = jsonEncode([for (final v in voice) v.toJson()])
    ..['deleted'] = deleted ? 1 : 0
    ..['dirty'] = dirty ? 1 : 0
    ..['extra'] = jsonEncode(extra);

  void touch() {
    updatedAt = nowUtc();
    dirty = true;
  }
}

class FeedbackDb with UserTable {
  FeedbackDb._();
  static final FeedbackDb instance = FeedbackDb._();

  @override
  String get table => 'feedback';

  final changes = ValueNotifier<int>(0);

  Future<List<FeedbackItem>> _query(String where) async =>
      (await rows(where: where, orderBy: 'created_at DESC')).map(FeedbackItem.fromRow).toList();

  Future<List<FeedbackItem>> all() => _query('deleted = 0');

  Future<void> save(FeedbackItem f) async {
    f.touch();
    await put(f.toRow());
    changes.value++;
  }

  Future<void> softDelete(FeedbackItem f) async {
    f.deleted = true;
    await save(f);
  }

  Future<List<FeedbackItem>> dirty() => _query('dirty = 1');

  /// Feedback (live AND deleted) with voice notes.
  Future<List<FeedbackItem>> withVoice() => _query("voice != '[]'");

  Future<void> markClean(List<FeedbackItem> sent) => markCleanRows(sent.map((f) => f.toRow()));

  /// Last-write-wins like every entity, except "status": the server's
  /// value always wins, even over a newer local edit.
  Future<int> applyRemote(List<FeedbackItem> remote) async {
    var n = await applyRemoteRows(remote.map((f) => f.toRow()));
    for (final f in remote) {
      n += await (await db).update(
        table,
        {'status': f.status},
        where: 'user_id = ? AND id = ? AND status != ?',
        whereArgs: [Scope.uid, f.id, f.status],
      );
    }
    if (n > 0) changes.value++;
    return n;
  }
}
