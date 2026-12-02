/// App-side wallet for health gems (ADDENDUM G1): the gem_ledger table of the
/// signed-in user, the balance for the header chip, and the two moments that
/// pay (a session finished, its check-in photo saved). Nothing here ever
/// throws into the finish flow: a failure just pays nothing.
library;

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite/sqflite.dart';
import 'package:uuid/uuid.dart';

import '../db.dart' show NotesDb, Scope;
import '../game/game_service.dart';
import '../streaks.dart';
import '../workout_db.dart';
import '../workout_model.dart';
import 'gem_engine.dart';

/// Where the ledger lives (per user = [Scope.uid]).
abstract class GemStore {
  /// The whole ledger of the current user, newest first.
  Future<List<GemEntry>> entries();

  /// Adds the entries whose key is new for the current user; returns the
  /// ones actually added (a key already present is ignored).
  Future<List<GemEntry>> add(Iterable<GemAward> awards, DateTime now);
}

/// The real store: table gem_ledger (UNIQUE(user_id, key) makes a second
/// payment of the same key impossible even across two racing calls).
class DbGemStore implements GemStore {
  DbGemStore({Future<Database> Function()? db}) : _db = db ?? (() => NotesDb.instance.db);
  final Future<Database> Function() _db;

  @override
  Future<List<GemEntry>> entries() async {
    final rows = await (await _db()).query(
      'gem_ledger',
      where: 'user_id = ? AND deleted = 0',
      whereArgs: [Scope.uid],
      orderBy: 'at DESC, rowid DESC',
    );
    return rows.map(GemEntry.tryRow).nonNulls.toList();
  }

  @override
  Future<List<GemEntry>> add(Iterable<GemAward> awards, DateTime now) async {
    final db = await _db();
    final have = {
      for (final r in await db.query('gem_ledger', columns: ['key'], where: 'user_id = ?', whereArgs: [Scope.uid]))
        r['key'] as String,
    };
    final fresh = newEntries(existingKeys: have, awards: awards, now: now, newId: const Uuid().v4);
    final added = <GemEntry>[];
    for (final e in fresh) {
      final n = await db.insert('gem_ledger', {
        ...e.toRow(),
        'user_id': Scope.uid,
      }, conflictAlgorithm: ConflictAlgorithm.ignore);
      if (n > 0) added.add(e);
    }
    return added;
  }
}

/// In-memory store (tests).
class MemoryGemStore implements GemStore {
  MemoryGemStore([List<GemEntry> initial = const []]) : _all = {'': [...initial]};
  final Map<String, List<GemEntry>> _all;
  var _n = 0;

  List<GemEntry> get _mine => _all.putIfAbsent(Scope.uid, () => []);

  @override
  Future<List<GemEntry>> entries() async => [..._mine.reversed];

  @override
  Future<List<GemEntry>> add(Iterable<GemAward> awards, DateTime now) async {
    final fresh = newEntries(
      existingKeys: {for (final e in _mine) e.key},
      awards: awards,
      now: now,
      newId: () => 'g${++_n}',
    );
    _mine.addAll(fresh);
    return fresh;
  }
}

/// What a payment moment added.
class GemResult {
  const GemResult(this.added, this.balance);
  static const none = GemResult([], null);
  final List<GemEntry> added;

  /// The balance after it (null when unknown).
  final int? balance;
  int get total => gemBalance(added);
  bool get earned => total > 0;
}

/// Inputs of [finishAwards] besides the workout.
typedef GemContext = ({List<Workout> history, int weeklyGoal, StreakRules rules});

Future<GemContext> _loadContext() async {
  final goal = (await Game.instance.loadPrefs()).weeklyGoal;
  return (history: await WorkoutDb.instance.logged(), weeklyGoal: goal, rules: await StreakRules.load());
}

class Gems {
  Gems({GemStore? store, DateTime Function()? clock, Future<GemContext> Function()? context})
    : store = store ?? DbGemStore(),
      clock = clock ?? DateTime.now,
      context = context ?? _loadContext;

  /// The app-wide wallet; tests swap it (registered in test_support.dart).
  static Gems instance = Gems();

  static void resetForTests() => instance = Gems();

  final GemStore store;
  final DateTime Function() clock;
  final Future<GemContext> Function() context;

  /// Balance of the signed-in user for the header chip; null = not loaded.
  final balance = ValueNotifier<int?>(null);

  /// Bumped when the ledger changed (the Gems screen reloads).
  final changes = ValueNotifier<int>(0);
  String? _balanceFor;

  static String kIntroSeen(String uid) => 'gems_intro_seen_$uid';

  /// Reloads the balance (also after a user switch / restore).
  Future<int?> refresh() async {
    final uid = Scope.uid;
    try {
      final b = gemBalance(await store.entries());
      if (Scope.uid == uid) {
        _balanceFor = uid;
        balance.value = b;
      }
      return b;
    } catch (_) {
      return balance.value;
    }
  }

  /// Loads the balance once per user.
  Future<void> ensureLoaded() async {
    if (_balanceFor != Scope.uid || balance.value == null) await refresh();
  }

  Future<GemResult> _pay(Iterable<GemAward> awards) async {
    if (awards.isEmpty) return GemResult(const [], balance.value);
    try {
      final added = await store.add(awards, clock());
      final b = await refresh();
      if (added.isNotEmpty) changes.value++;
      return GemResult(added, b);
    } catch (e) {
      debugPrint('gems: ${e.runtimeType}');
      return GemResult.none;
    }
  }

  /// [w] was just finished (slide to stop / yoga Finish): pays what it earns.
  Future<GemResult> finish(Workout w) async {
    try {
      final c = await context();
      return await _pay(finishAwards(w: w, history: c.history, weeklyGoal: c.weeklyGoal, rules: c.rules));
    } catch (e) {
      debugPrint('gems: ${e.runtimeType}');
      return GemResult.none;
    }
  }

  /// The check-in right after finishing [w] was saved: +photo once.
  Future<GemResult> photo(Workout w) async {
    final a = photoAward(w);
    return a == null ? GemResult(const [], balance.value) : _pay([a]);
  }

  /// The plain "we start at 0" note: true only on the first open (per user).
  Future<bool> takeIntro() async {
    try {
      final p = await SharedPreferences.getInstance();
      final k = kIntroSeen(Scope.uid);
      if (p.getBool(k) ?? false) return false;
      await p.setBool(k, true);
      return true;
    } catch (_) {
      return false;
    }
  }
}
