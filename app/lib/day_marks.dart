/// Day marks (ADDENDUM L): why a day has no workout (rest, sick, travel,
/// missed ...). One per (user, date), a synced entity with the wire key
/// "day_marks"; a past day with neither a workout nor a mark is DERIVED as
/// "untracked" and never stored.
library;

import 'package:flutter/foundation.dart';

import 'db.dart';

const markRest = 'rest',
    markSick = 'sick',
    markTravel = 'travel',
    markMissed = 'missed',
    markOverslept = 'overslept',
    markBusy = 'busy',
    markOther = 'other';
const markKinds = [markRest, markSick, markTravel, markMissed, markOverslept, markBusy, markOther];

/// Excused by default: free freezes that use no rest budget. (Rest is not
/// here: it is a freeze that uses the monthly rest budget.)
const defaultExcusedKinds = {markSick, markTravel};

final _dateRe = RegExp(r'^\d{4}-\d{2}-\d{2}$');

/// Is [s] a "YYYY-MM-DD" date?
bool isIsoDate(String s) => _dateRe.hasMatch(s);

class DayMark {
  DayMark({
    required this.date,
    this.kind = markOther,
    this.reason = '',
    this.note = '',
    String? updatedAt,
    this.deleted = false,
    this.dirty = true,
  }) : updatedAt = updatedAt ?? nowUtc();

  /// "YYYY-MM-DD" (phone local day) - the identity of the mark.
  final String date;
  String kind;
  String reason;
  String note;
  String updatedAt;
  bool deleted;
  bool dirty;

  String get id => date;

  static String _kind(Object? v) => markKinds.contains(v) ? v as String : markOther;

  /// Server JSON. Server marks are never dirty.
  factory DayMark.fromJson(Map<String, dynamic> j, {bool dirty = false}) => DayMark(
    date: j['date'] as String,
    kind: _kind(j['kind']),
    reason: j['reason'] is String ? j['reason'] as String : '',
    note: j['note'] is String ? j['note'] as String : '',
    updatedAt: j['updated_at'] as String,
    deleted: j['deleted'] == true || j['deleted'] == 1,
    dirty: dirty,
  );

  factory DayMark.fromRow(Map<String, Object?> r) =>
      DayMark.fromJson(Map<String, dynamic>.from(r), dirty: r['dirty'] == 1);

  Map<String, dynamic> toJson() => {
    'date': date,
    'kind': kind,
    'reason': reason,
    'note': note,
    'updated_at': updatedAt,
    'deleted': deleted,
  };

  Map<String, Object?> toRow() => {
    ...toJson(),
    'id': date,
    'deleted': deleted ? 1 : 0,
    'dirty': dirty ? 1 : 0,
  };

  void touch() {
    updatedAt = nowUtc();
    dirty = true;
  }
}

/// Date -> mark kind of the live marks (what the streak engines look at).
class MarkIndex {
  MarkIndex(Iterable<DayMark> marks)
    : kinds = {
        for (final m in marks)
          if (!m.deleted) m.date: m.kind,
      };
  static final empty = MarkIndex(const []);
  final Map<String, String> kinds;
  bool get isEmpty => kinds.isEmpty;
  String? kindOn(String date) => kinds[date];
}

/// Day marks of the signed-in profile.
class DayMarkDb with UserTable {
  DayMarkDb._();
  static final DayMarkDb instance = DayMarkDb._();

  @override
  String get table => 'day_marks';

  /// Bumped on every local write / applied sync, so open views refresh.
  final changes = ValueNotifier<int>(0);

  Future<List<DayMark>> _query(String? where, [List<Object?> args = const []]) async =>
      (await rows(where: where, args: args, orderBy: 'date ASC')).map(DayMark.fromRow).toList();

  /// Every live mark.
  Future<List<DayMark>> live() => _query('deleted = 0');

  /// Live marks with from <= date <= to (both "YYYY-MM-DD", inclusive).
  Future<List<DayMark>> between(String from, String to) =>
      _query('deleted = 0 AND date >= ? AND date <= ?', [from, to]);

  /// The live mark of [date], if any.
  Future<DayMark?> onDate(String date) async {
    final l = await _query('deleted = 0 AND date = ?', [date]);
    return l.isEmpty ? null : l.first;
  }

  /// Creates or replaces the mark of [date] (also revives a tombstone).
  Future<DayMark> set(String date, String kind, {String reason = '', String note = ''}) async {
    final m = DayMark(date: date, kind: kind, reason: reason.trim(), note: note.trim());
    await save(m);
    return m;
  }

  /// Soft delete (tombstone, synced); false when there was no live mark.
  Future<bool> clear(String date) async {
    final m = await onDate(date);
    if (m == null) return false;
    m.deleted = true;
    await save(m);
    return true;
  }

  Future<void> save(DayMark m) async {
    m.touch();
    await put(m.toRow());
    changes.value++;
  }

  Future<List<DayMark>> dirty() => _query('dirty = 1');

  Future<void> markClean(List<DayMark> sent) => markCleanRows(sent.map((m) => m.toRow()));

  Future<int> applyRemote(List<DayMark> remote) async {
    final n = await applyRemoteRows(remote.map((m) => m.toRow()));
    if (n > 0) changes.value++;
    return n;
  }
}
