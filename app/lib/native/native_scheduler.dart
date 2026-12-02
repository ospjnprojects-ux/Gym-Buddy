/// Scheduler bridge ('gymbuddy/scheduler'). Android wakes the reminder logic
/// with WorkManager: a 15-minute periodic tick plus one-time work for the next
/// due moment (precision about +-5-15 min because of Doze; no exact alarms).
///
/// Each tick either runs the Dart rules ([BackgroundTick.handler], enabled
/// with [NativeScheduler.setHeadless]) - in the live app when it is open, else
/// in a headless engine running `reminderTick` (background_entry.dart) - or,
/// as the fallback, posts the due entries of the pre-computed 14-day schedule
/// written with [NativeScheduler.updateSchedule].
library;

import 'dart:convert';

import 'package:flutter/services.dart';

import 'native_common.dart';
import 'native_notifications.dart';

/// Answer of one Dart tick to the native scheduler.
class TickResult {
  const TickResult({required this.handled, this.posted = 0, this.nextDueAt});
  const TickResult.notHandled() : this(handled: false);

  /// False: the native fallback evaluates the stored schedule instead.
  final bool handled;
  final int posted;

  /// When the next one-time wake-up should happen (null: next schedule entry).
  final DateTime? nextDueAt;

  Map<String, Object?> toMap() => {
    'handled': handled,
    'posted': posted,
    if (nextDueAt != null) 'nextDueAtMs': nextDueAt!.millisecondsSinceEpoch,
  };
}

typedef TickHandler = Future<TickResult> Function(String reason);

/// The Dart reminder tick. Set it in the app (live ticks) AND in
/// `installBackgroundHandlers()` of background_entry.dart (headless ticks run
/// in a fresh isolate where nothing set at runtime exists).
class BackgroundTick {
  static TickHandler? handler;
}

/// One entry of the pre-computed schedule (native fallback).
class ScheduledReminder {
  const ScheduledReminder({required this.at, required this.notification, this.expiresAt, this.type});

  final DateTime at;
  final NotificationSpec notification;

  /// Not posted after this (default: [at] + 2 h), e.g. after the phone was off.
  final DateTime? expiresAt;

  /// Free-form kind ('prepare', 'go', 'measure', 'goal', ...), echoed in the fired log.
  final String? type;

  Map<String, Object?> toMap() => {
    ...notification.toMap(),
    'atMs': at.millisecondsSinceEpoch,
    if (expiresAt != null) 'expiresAtMs': expiresAt!.millisecondsSinceEpoch,
    if (type != null) 'type': type,
  };
}

/// Native AT THE GYM prompt used when the Dart tick does not run: posted once
/// per gym per day on a geofence arrival. '{gym}' in title/body is replaced
/// by the gym name given to registerGyms.
class ArrivalTemplate {
  const ArrivalTemplate({
    this.title = 'At the gym',
    this.body = 'You are at {gym}: start your workout?',
    this.enabled = true,
    this.suppressDays = const [],
  });

  final String title;
  final String body;
  final bool enabled;

  /// Local dates ('yyyy-MM-dd') with a workout done/running or a rest/sick/travel mark.
  final List<String> suppressDays;

  Map<String, Object?> toMap() => {
    'enabled': enabled,
    'title': title,
    'body': body,
    'channel': NotificationChannelId.reminders.name,
    'actions': [NotificationButton.start.name],
    'route': NotificationRoute.start.wire,
    'suppressDays': suppressDays,
  };
}

/// A reminder the native fallback posted (for Dart's sent-log).
class FiredReminder {
  const FiredReminder({required this.key, required this.at, this.id, this.type, this.msg});
  final String key;
  final DateTime at;
  final int? id;
  final String? type;

  /// The motivation message id it carried (0.13.3), for the no-repeat list.
  final String? msg;

  factory FiredReminder.fromMap(Map<String, Object?> m) => FiredReminder(
    key: (m['key'] as String?) ?? '',
    at: epochMs(m['atMs']) ?? DateTime.fromMillisecondsSinceEpoch(0),
    id: asInt(m['id']),
    type: m['type'] as String?,
    msg: m['msg'] as String?,
  );
}

class SchedulerStatus {
  const SchedulerStatus({this.lastTick, this.headless = false, this.hasSchedule = false, this.skipDay});
  final DateTime? lastTick;
  final bool headless;
  final bool hasSchedule;
  final String? skipDay;

  factory SchedulerStatus.fromMap(Map<Object?, Object?>? m) => SchedulerStatus(
    lastTick: epochMs(m?['lastTickMs']),
    headless: m?['headless'] == true,
    hasSchedule: m?['hasSchedule'] == true,
    skipDay: m?['skipDay'] as String?,
  );
}

abstract class NativeScheduler {
  static NativeScheduler? _current;
  static NativeScheduler get current => _current ??= PlatformNativeScheduler();
  static set current(NativeScheduler s) => _current = s;
  static NativeScheduler? get peek => _current;
  static void restore(NativeScheduler? s) => _current = s;

  /// Plans the periodic tick (idempotent) and the next one-time wake-up.
  Future<void> ensure();

  /// Replaces the stored 14-day schedule (and plans its next entry).
  Future<void> updateSchedule(List<ScheduledReminder> entries, {ArrivalTemplate? arrival});

  /// Lets ticks run the Dart rules (true) or only the stored schedule (false).
  Future<void> setHeadless(bool enabled);

  /// One-time wake-up at [at] (null: the next stored schedule entry).
  Future<void> planNext(DateTime? at);

  /// A tick as soon as WorkManager allows (e.g. after settings changed).
  Future<void> tickSoon(String reason);

  /// Reminders the native fallback posted since the last drain.
  Future<List<FiredReminder>> drainFired();

  /// Undo 'Skip today' (natively it silences the fallback for the day).
  Future<void> clearSkipDay();

  /// Master switch off: no ticks, no schedule.
  Future<void> cancelAll();

  Future<SchedulerStatus> status();
}

class PlatformNativeScheduler implements NativeScheduler {
  PlatformNativeScheduler({MethodChannel? channel}) : _ch = channel ?? const MethodChannel('gymbuddy/scheduler') {
    // The native worker asks the live app to run the tick when it is open.
    _ch.setMethodCallHandler((call) async {
      if (call.method != 'tick') throw MissingPluginException();
      final args = call.arguments;
      final reason = args is Map ? (args['reason'] as String? ?? 'periodic') : 'periodic';
      return (await runTick(reason)).toMap();
    });
  }

  final MethodChannel _ch;

  @override
  Future<void> ensure() => invokeOr<Object?>(_ch, 'ensure', null);

  @override
  Future<void> updateSchedule(List<ScheduledReminder> entries, {ArrivalTemplate? arrival}) {
    final sorted = [...entries]..sort((a, b) => a.at.compareTo(b.at));
    return invokeOr<Object?>(
      _ch,
      'updateSchedule',
      null,
      jsonEncode({
        'entries': [for (final e in sorted) e.toMap()],
        if (arrival != null) 'arrival': arrival.toMap(),
      }),
    );
  }

  @override
  Future<void> setHeadless(bool enabled) => invokeOr<Object?>(_ch, 'setHeadless', null, enabled);

  @override
  Future<void> planNext(DateTime? at) => invokeOr<Object?>(_ch, 'planNext', null, at?.millisecondsSinceEpoch);

  @override
  Future<void> tickSoon(String reason) => invokeOr<Object?>(_ch, 'tickSoon', null, reason);

  @override
  Future<List<FiredReminder>> drainFired() async {
    try {
      return [for (final m in mapList(await _ch.invokeMethod<List<Object?>>('drainFired'))) FiredReminder.fromMap(m)];
    } on MissingPluginException {
      return const [];
    }
  }

  @override
  Future<void> clearSkipDay() => invokeOr<Object?>(_ch, 'clearSkipDay', null);

  @override
  Future<void> cancelAll() => invokeOr<Object?>(_ch, 'cancelAll', null);

  @override
  Future<SchedulerStatus> status() async {
    try {
      return SchedulerStatus.fromMap(await _ch.invokeMethod<Map<Object?, Object?>>('status'));
    } on MissingPluginException {
      return const SchedulerStatus();
    }
  }
}

/// Runs [BackgroundTick.handler]; any failure counts as not handled so the
/// native fallback still posts the stored schedule.
Future<TickResult> runTick(String reason) async {
  final h = BackgroundTick.handler;
  if (h == null) return const TickResult.notHandled();
  try {
    return await h(reason);
  } catch (_) {
    return const TickResult.notHandled();
  }
}

class FakeNativeScheduler implements NativeScheduler {
  int ensures = 0;
  List<ScheduledReminder> schedule = const [];
  ArrivalTemplate? arrival;
  bool headless = false;
  DateTime? plannedNext;
  final soon = <String>[];
  final fired = <FiredReminder>[];
  bool cancelled = false;
  String? skipDay;

  /// The last background tick the fake reports (battery hint tests).
  DateTime? lastTick;

  @override
  Future<void> ensure() async => ensures++;

  @override
  Future<void> updateSchedule(List<ScheduledReminder> entries, {ArrivalTemplate? arrival}) async {
    schedule = List.unmodifiable(entries);
    this.arrival = arrival;
    cancelled = false;
  }

  @override
  Future<void> setHeadless(bool enabled) async => headless = enabled;

  @override
  Future<void> planNext(DateTime? at) async => plannedNext = at;

  @override
  Future<void> tickSoon(String reason) async => soon.add(reason);

  @override
  Future<List<FiredReminder>> drainFired() async {
    final out = List<FiredReminder>.of(fired);
    fired.clear();
    return out;
  }

  @override
  Future<void> clearSkipDay() async => skipDay = null;

  @override
  Future<void> cancelAll() async {
    cancelled = true;
    schedule = const [];
    headless = false;
  }

  @override
  Future<SchedulerStatus> status() async =>
      SchedulerStatus(lastTick: lastTick, headless: headless, hasSchedule: schedule.isNotEmpty, skipDay: skipDay);

}
