/// Home-screen widgets bridge ('gymbuddy/widgets'). The three Android widgets
/// (STREAK 2x2, WEEK 4x2, NEXT GYM 4x2) are drawn natively from a JSON
/// snapshot that Dart writes here; no Flutter engine runs for them.
///
/// Snapshot keys (all optional; see android/NATIVE_NOTES.md):
/// ```
/// { "streakDays": 9, "restUsed": 2, "restBudget": 6,
///   "week": [ {"date":"2026-10-05","label":"M",
///              "state":"workout|rest|missed|none|today",
///              "color":"#7C6CFF", "today": false}, ... 7 entries, Monday first ],
///   "joinedRuns": [ {"from":0, "to":2} ],          // indexes into week
///   "weekGoal": {"done":2, "target":3},
///   "next": {"title":"Push day", "color":"#7C6CFF", "targetTime":"19:00",
///            "learnedTime":"18:40", "uses":"target|learned",
///            "atMs": 1760202000000, "countdown":"in 2 h", "eta":"about 22 min with traffic",
///            "gym":"Iron Temple"},
///   "theme": {"accent":"#6A58FA"} }
/// ```
/// The countdown is recomputed natively from `next.atMs` on every redraw.
///
/// 0.17.0 (ADDENDUM G1-C) FOOD widget ('GymBuddy food', 4x2): today's kcal,
/// P/C/F mini bars and a camera button. Its data is a SEPARATE native key
/// written by [NativeWidgets.updateFood] (the snapshot above is rewritten
/// whole by the reminder hub and must not carry it):
/// ```
/// { "date":"2026-11-07", "kcal":1234, "goal":2000, "protein":80.5,
///   "carbs":150, "fat":40, "shares":{"protein":26.1,"carbs":48.6,"fat":25.3},
///   "count":5, "updatedMs":1762500000000 }
/// ```
/// A date other than the phone's today is drawn as an empty day natively.
library;

import 'dart:convert';

import 'package:flutter/services.dart';

import 'native_common.dart';

enum WidgetKind { streak, week, next, food }

/// How many of each widget the user has on the home screen.
class WidgetCounts {
  const WidgetCounts({this.streak = 0, this.week = 0, this.next = 0, this.food = 0});
  final int streak;
  final int week;
  final int next;

  /// 0.17.0 'GymBuddy food'.
  final int food;
  int get total => streak + week + next + food;

  factory WidgetCounts.fromMap(Map<Object?, Object?>? m) => WidgetCounts(
    streak: asInt(m?['streak']) ?? 0,
    week: asInt(m?['week']) ?? 0,
    next: asInt(m?['next']) ?? 0,
    food: asInt(m?['food']) ?? 0,
  );
}

abstract class NativeWidgets {
  static NativeWidgets? _current;
  static NativeWidgets get current => _current ??= PlatformNativeWidgets();
  static set current(NativeWidgets w) => _current = w;
  static NativeWidgets? get peek => _current;
  static void restore(NativeWidgets? w) => _current = w;

  /// Stores [snapshot] and redraws every widget.
  Future<void> updateSnapshot(Map<String, Object?> snapshot);

  /// Redraws from the stored snapshot (e.g. after a theme change).
  Future<void> refresh();

  /// 0.17.0: stores today's food numbers and redraws the food widgets only.
  Future<void> updateFood(Map<String, Object?> data);

  Future<WidgetCounts> installed();

  /// Asks the launcher to pin [kind] (Android 8+ launchers that support it).
  Future<bool> requestPin(WidgetKind kind);
}

class PlatformNativeWidgets implements NativeWidgets {
  PlatformNativeWidgets({MethodChannel? channel}) : _ch = channel ?? const MethodChannel('gymbuddy/widgets');
  final MethodChannel _ch;

  @override
  Future<void> updateSnapshot(Map<String, Object?> snapshot) =>
      invokeOr<Object?>(_ch, 'updateSnapshot', null, jsonEncode(snapshot));

  @override
  Future<void> refresh() => invokeOr<Object?>(_ch, 'refresh', null);

  @override
  Future<void> updateFood(Map<String, Object?> data) =>
      invokeOr<Object?>(_ch, 'updateFood', null, jsonEncode(data));

  @override
  Future<WidgetCounts> installed() async {
    try {
      return WidgetCounts.fromMap(await _ch.invokeMethod<Map<Object?, Object?>>('installed'));
    } on MissingPluginException {
      return const WidgetCounts();
    }
  }

  @override
  Future<bool> requestPin(WidgetKind kind) => invokeOr<bool>(_ch, 'requestPin', false, kind.name);
}

/// Records what the app would show; tests read [snapshots].
class FakeNativeWidgets implements NativeWidgets {
  final snapshots = <Map<String, Object?>>[];
  int refreshes = 0;
  WidgetCounts counts = const WidgetCounts();
  final pinRequests = <WidgetKind>[];
  bool pinSupported = true;

  Map<String, Object?>? get last => snapshots.isEmpty ? null : snapshots.last;

  /// 0.17.0 food widget data, in call order.
  final foods = <Map<String, Object?>>[];
  Map<String, Object?>? get lastFood => foods.isEmpty ? null : foods.last;

  @override
  Future<void> updateFood(Map<String, Object?> data) async =>
      foods.add(jsonDecode(jsonEncode(data)) as Map<String, Object?>);

  @override
  Future<void> updateSnapshot(Map<String, Object?> snapshot) async =>
      snapshots.add(jsonDecode(jsonEncode(snapshot)) as Map<String, Object?>);

  @override
  Future<void> refresh() async => refreshes++;

  @override
  Future<WidgetCounts> installed() async => counts;

  @override
  Future<bool> requestPin(WidgetKind kind) async {
    pinRequests.add(kind);
    return pinSupported;
  }
}
