/// Breadcrumbs of the reminder ticks (0.12.3, ADDENDUM Y): every time a tick
/// (live app, headless worker, test button) decided to SEND or to SKIP a
/// reminder, with the reason. Kept 7 days, LOCAL ONLY (never synced), shown
/// on the Reminders page so the user can see why a reminder did or did not
/// come. Also stores the two small facts the page needs about the past: when
/// reminders were first scheduled (battery hint) and the last automatic
/// permission prompt (at most once a week).
library;

import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

/// One breadcrumb.
class TickCrumb {
  TickCrumb({required DateTime at, required this.reason, required this.decision, this.detail = ''})
    : at = at.toUtc();

  final DateTime at;

  /// What woke the tick: periodic | due | arrival:GYM_ID | resume | test ...
  final String reason;

  /// sent | skip | none | off
  final String decision;

  /// "Weigh-in (weighin:2026-10-08)", "notifications are blocked" ...
  final String detail;

  Map<String, Object?> toJson() => {
    'at': at.toIso8601String(),
    'reason': reason,
    'decision': decision,
    if (detail.isNotEmpty) 'detail': detail,
  };

  static TickCrumb? fromJson(Object? j) {
    if (j is! Map) return null;
    final at = DateTime.tryParse('${j['at']}');
    if (at == null) return null;
    return TickCrumb(
      at: at,
      reason: '${j['reason'] ?? ''}',
      decision: '${j['decision'] ?? ''}',
      detail: '${j['detail'] ?? ''}',
    );
  }

  @override
  String toString() => 'TickCrumb($decision $reason $detail)';
}

/// How long breadcrumbs are kept.
const tickLogRetention = Duration(days: 7);

/// At most this many breadcrumbs are kept (a busy week stays small).
const tickLogMax = 400;

abstract class TickLogStore {
  Future<List<TickCrumb>> load();
  Future<void> saveAll(List<TickCrumb> crumbs);

  /// Small per-user facts (epoch ms): 'scheduled_since', 'prompted_at'.
  Future<int?> getMark(String name);
  Future<void> setMark(String name, int? value);
}

/// Appends [crumbs] and drops what is older than 7 days / over the limit.
Future<void> addCrumbs(TickLogStore store, List<TickCrumb> crumbs, DateTime now) async {
  if (crumbs.isEmpty) return;
  final cut = now.toUtc().subtract(tickLogRetention);
  final all = [
    for (final c in await store.load())
      if (!c.at.isBefore(cut)) c,
    ...crumbs,
  ];
  await store.saveAll(all.length > tickLogMax ? all.sublist(all.length - tickLogMax) : all);
}

/// The breadcrumbs of the last 7 days, newest first.
Future<List<TickCrumb>> recentCrumbs(TickLogStore store, DateTime now) async {
  final cut = now.toUtc().subtract(tickLogRetention);
  // Stored in the order they happened: newest first is the reverse (stable
  // for crumbs of the same tick, which share one time).
  return [
    for (final c in (await store.load()).reversed)
      if (!c.at.isBefore(cut)) c,
  ];
}

class MemoryTickLogStore implements TickLogStore {
  List<TickCrumb> crumbs = [];
  final marks = <String, int>{};

  @override
  Future<List<TickCrumb>> load() async => List.of(crumbs);

  @override
  Future<void> saveAll(List<TickCrumb> c) async => crumbs = List.of(c);

  @override
  Future<int?> getMark(String name) async => marks[name];

  @override
  Future<void> setMark(String name, int? value) async =>
      value == null ? marks.remove(name) : marks[name] = value;
}

/// shared_preferences, per user: "reminder_ticks_UID" (JSON list) and
/// "reminder_mark_NAME_UID". Readable from the headless isolate too.
class PrefsTickLogStore implements TickLogStore {
  PrefsTickLogStore(this.uid);
  final String Function() uid;

  String get _key => 'reminder_ticks_${uid()}';
  String _mark(String name) => 'reminder_mark_${name}_${uid()}';

  @override
  Future<List<TickCrumb>> load() async {
    try {
      final p = await SharedPreferences.getInstance();
      await p.reload(); // the headless isolate may have written meanwhile
      final raw = p.getString(_key);
      if (raw == null) return [];
      final j = jsonDecode(raw);
      return j is List ? [for (final x in j) ?TickCrumb.fromJson(x)] : [];
    } catch (_) {
      return [];
    }
  }

  @override
  Future<void> saveAll(List<TickCrumb> crumbs) async {
    try {
      final p = await SharedPreferences.getInstance();
      await p.setString(_key, jsonEncode([for (final c in crumbs) c.toJson()]));
    } catch (_) {}
  }

  @override
  Future<int?> getMark(String name) async {
    try {
      return (await SharedPreferences.getInstance()).getInt(_mark(name));
    } catch (_) {
      return null;
    }
  }

  @override
  Future<void> setMark(String name, int? value) async {
    try {
      final p = await SharedPreferences.getInstance();
      value == null ? await p.remove(_mark(name)) : await p.setInt(_mark(name), value);
    } catch (_) {}
  }
}
