/// Local store of the name-check answers (table food_review, DB v17,
/// ADDENDUM Q1). Every answer is saved at once with a uuid client_id; the
/// server de-duplicates on it, so sending twice is safe. "Undo" hides the
/// last answer (a tombstone, so the vault backs the change up too).
library;

import 'package:sqflite/sqflite.dart';
import 'package:uuid/uuid.dart';

import '../db.dart' show NotesDb, Scope;
import 'food_models.dart';

abstract class ReviewStore {
  /// Saves [a] (a second save of the same client id changes nothing).
  Future<void> add(ReviewAnswer a, DateTime now);

  /// Live answers, oldest first.
  Future<List<ReviewAnswer>> all();

  /// Hides the newest live answer and returns it (null when none).
  Future<ReviewAnswer?> undoLast(DateTime now);

  /// The oldest [limit] answers not sent yet, oldest first.
  Future<List<ReviewAnswer>> unsent({int limit = 50});

  /// Marks these client ids as sent at [at].
  Future<void> markSent(Iterable<String> clientIds, DateTime at);
}

/// Same client id generator for every store.
String newClientId() => const Uuid().v4();

/// Totals over [answers] (live ones).
ReviewCounts countAnswers(Iterable<ReviewAnswer> answers) {
  var total = 0, unsent = 0, c = 0, w = 0, u = 0;
  final settled = <String>{};
  for (final a in answers) {
    total++;
    if (!a.sent) unsent++;
    switch (a.verdict) {
      case Verdict.correct:
        c++;
      case Verdict.wrong:
        w++;
      case Verdict.unsure:
        u++;
    }
  }
  settled.addAll(latestNameVerdicts(answers).entries.where((e) => e.value != Verdict.unsure).map((e) => e.key));
  return ReviewCounts(total: total, unsent: unsent, correct: c, wrong: w, unsure: u, ingredientsChecked: settled.length);
}

/// The newest name_te verdict per ingredient ([answers] oldest first).
Map<String, Verdict> latestNameVerdicts(Iterable<ReviewAnswer> answers) {
  final m = <String, Verdict>{};
  for (final a in answers) {
    if (a.field == reviewFieldName) m[a.ingredientId] = a.verdict;
  }
  return m;
}

/// The real store (per user = [Scope.uid]).
class DbReviewStore implements ReviewStore {
  DbReviewStore({Future<Database> Function()? db}) : _db = db ?? (() => NotesDb.instance.db);
  final Future<Database> Function() _db;

  static const _live = 'user_id = ? AND deleted = 0';

  @override
  Future<void> add(ReviewAnswer a, DateTime now) async {
    final db = await _db();
    await db.insert('food_review', a.toRow(Scope.uid, updatedAt: now), conflictAlgorithm: ConflictAlgorithm.ignore);
  }

  @override
  Future<List<ReviewAnswer>> all() async {
    final rows = await (await _db()).query(
      'food_review',
      where: _live,
      whereArgs: [Scope.uid],
      orderBy: 'at ASC, rowid ASC',
    );
    return rows.map(ReviewAnswer.tryRow).nonNulls.toList();
  }

  @override
  Future<ReviewAnswer?> undoLast(DateTime now) async {
    final db = await _db();
    final rows = await db.query(
      'food_review',
      where: _live,
      whereArgs: [Scope.uid],
      orderBy: 'at DESC, rowid DESC',
      limit: 1,
    );
    if (rows.isEmpty) return null;
    final a = ReviewAnswer.tryRow(rows.single);
    await db.update(
      'food_review',
      {'deleted': 1, 'updated_at': now.toUtc().toIso8601String()},
      where: 'user_id = ? AND id = ?',
      whereArgs: [Scope.uid, rows.single['id']],
    );
    return a;
  }

  @override
  Future<List<ReviewAnswer>> unsent({int limit = 50}) async {
    final rows = await (await _db()).query(
      'food_review',
      where: '$_live AND sent_at IS NULL',
      whereArgs: [Scope.uid],
      orderBy: 'at ASC, rowid ASC',
      limit: limit,
    );
    return rows.map(ReviewAnswer.tryRow).nonNulls.toList();
  }

  @override
  Future<void> markSent(Iterable<String> clientIds, DateTime at) async {
    final ids = clientIds.toList();
    if (ids.isEmpty) return;
    final db = await _db();
    final ts = at.toUtc().toIso8601String();
    final batch = db.batch();
    for (final id in ids) {
      batch.update(
        'food_review',
        {'sent_at': ts, 'updated_at': ts},
        where: 'user_id = ? AND id = ?',
        whereArgs: [Scope.uid, id],
      );
    }
    await batch.commit(noResult: true);
  }
}

/// In-memory store (tests).
class MemoryReviewStore implements ReviewStore {
  final _all = <String, List<ReviewAnswer>>{};
  final _hidden = <String, Set<String>>{};

  List<ReviewAnswer> get _mine => _all.putIfAbsent(Scope.uid, () => []);
  Set<String> get _gone => _hidden.putIfAbsent(Scope.uid, () => {});

  @override
  Future<void> add(ReviewAnswer a, DateTime now) async {
    if (_mine.any((x) => x.clientId == a.clientId)) return;
    _mine.add(a);
  }

  @override
  Future<List<ReviewAnswer>> all() async => [
    for (final a in _mine)
      if (!_gone.contains(a.clientId)) a,
  ];

  @override
  Future<ReviewAnswer?> undoLast(DateTime now) async {
    final live = await all();
    if (live.isEmpty) return null;
    _gone.add(live.last.clientId);
    return live.last;
  }

  @override
  Future<List<ReviewAnswer>> unsent({int limit = 50}) async =>
      [for (final a in await all()) if (!a.sent) a].take(limit).toList();

  @override
  Future<void> markSent(Iterable<String> clientIds, DateTime at) async {
    final ids = clientIds.toSet();
    for (var i = 0; i < _mine.length; i++) {
      if (ids.contains(_mine[i].clientId)) _mine[i] = _mine[i].markSent(at);
    }
  }
}
