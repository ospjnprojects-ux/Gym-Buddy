/// ADDENDUM G1-C: keeps the home-screen food widget's numbers fresh.
///
/// Battery: no timer and no background work of its own. Dart writes today's
/// numbers when the diary changes (FoodDb.changes, coalesced into one write
/// per burst), when the home screen comes up and when the app is resumed.
/// The native side redraws on the same schedule as the other widgets
/// (updatePeriodMillis 30 min, the non-wakeup midnight alarm, the existing
/// 15-min reminder tick) and draws a stored date other than today as an
/// empty day, so the widget is right after midnight without waking Dart.
library;

import 'dart:async';

import 'package:flutter/widgets.dart';

import '../db.dart' show Scope;
import '../diet_screen.dart' show kcalGoal;
import '../food_model.dart';
import '../native/native_widgets.dart';
import 'nutrition_math.dart';

class FoodWidgetSync with WidgetsBindingObserver {
  FoodWidgetSync({
    Future<List<FoodEntry>> Function(String date)? loadDay,
    Future<int> Function()? goal,
    DateTime Function()? clock,
    Listenable? changes,
  }) : loadDay = loadDay ?? FoodDb.instance.onDate,
       goal = goal ?? kcalGoal,
       clock = clock ?? DateTime.now,
       // ignore: prefer_initializing_formals
       _changes = changes;

  static FoodWidgetSync? _current;
  static FoodWidgetSync get instance => _current ??= FoodWidgetSync();
  static set instance(FoodWidgetSync s) => _current = s;
  static FoodWidgetSync? get peek => _current;
  static void resetForTests() {
    _current?.detach();
    _current = null;
  }

  final Future<List<FoodEntry>> Function(String date) loadDay;
  final Future<int> Function() goal;
  final DateTime Function() clock;
  final Listenable? _changes;
  Listenable get changes => _changes ?? FoodDb.instance.changes;

  bool _attached = false;
  bool get attached => _attached;

  /// Signed-in home screen is up (called next to the reminder hub's attach).
  void attach() {
    if (_attached) return;
    _attached = true;
    changes.addListener(changed);
    try {
      WidgetsBinding.instance.addObserver(this);
    } catch (_) {}
    unawaited(push());
  }

  /// Home screen gone. [signedOut]: the widget must not keep showing the
  /// previous user's day, so it is cleared ("Open Gym Buddy").
  void detach({bool? signedOut}) {
    if (!_attached) return;
    _attached = false;
    changes.removeListener(changed);
    try {
      WidgetsBinding.instance.removeObserver(this);
    } catch (_) {}
    if (signedOut ?? Scope.uid.isEmpty) unawaited(_write(const {}));
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) unawaited(push());
  }

  bool _queued = false;

  /// A diary change: one write after the current burst.
  void changed() {
    if (_queued) return;
    _queued = true;
    scheduleMicrotask(() {
      _queued = false;
      unawaited(push());
    });
  }

  Future<void>? _running;
  bool _again = false;

  /// Computes today's numbers and writes them to the native side. Calls
  /// during a running push are coalesced into one more pass.
  Future<void> push() {
    final r = _running;
    if (r != null) {
      _again = true;
      return r;
    }
    return _running = _loop().whenComplete(() => _running = null);
  }

  Future<void> _loop() async {
    do {
      _again = false;
      await _pushOnce();
    } while (_again);
  }

  Future<void> _pushOnce() async {
    final now = clock();
    List<FoodEntry> today;
    try {
      today = await loadDay(ymd(now));
    } catch (_) {
      return; // no database yet: keep what the widget shows
    }
    var g = 0;
    try {
      g = await goal();
    } catch (_) {}
    await _write(foodWidgetData(today, now: now, kcalGoal: g));
  }

  Future<void> _write(Map<String, Object?> data) async {
    try {
      await NativeWidgets.current.updateFood(data);
    } catch (_) {}
  }
}
