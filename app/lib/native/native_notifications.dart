/// Notifications bridge ('gymbuddy/notifications'): native NotificationManager
/// with three channels, the Android 13+ POST_NOTIFICATIONS flow, and the
/// interactions (tap deep links, Start workout / Snooze 30 min / Skip today)
/// delivered back to Dart through a persistent native queue (cold start safe).
library;

import 'dart:async';

import 'package:flutter/services.dart';

import 'native_common.dart';

/// 0.13.3: [nudges] = 'GymBuddy nudges' (high importance, heads-up, the
/// colourful motivation notifications; the user can mute it alone).
enum NotificationChannelId { reminders, measurements, goals, nudges }

/// [go] = "Let's go" (opens the start flow, reported as action 'start'),
/// [later] = "Later" (snooze for [NotificationSpec.laterMinutes], 2 h).
enum NotificationButton { start, snooze, skip, go, later }

/// Where a tap leads. Strings on the wire: start, checkin_weight,
/// checkin_photo, timeline.
enum NotificationRoute {
  start('start'),
  checkinWeight('checkin_weight'),
  checkinPhoto('checkin_photo'),
  timeline('timeline'),

  /// 0.12.3 daily check: the Diet tab with the add-food sheet open.
  dietAdd('diet_add');


  const NotificationRoute(this.wire);
  final String wire;

  static NotificationRoute? parse(Object? v) {
    for (final r in values) {
      if (r.wire == v) return r;
    }
    return null;
  }
}

class NotificationSpec {
  const NotificationSpec({
    required this.id,
    required this.title,
    required this.body,
    this.channel = NotificationChannelId.reminders,
    this.buttons = const [],
    this.route,
    this.key,
    this.payload,
    this.style,
    this.laterMinutes = 120,
  });

  /// Android notification id (re-using an id replaces that notification).
  final int id;
  final String title;
  final String body;
  final NotificationChannelId channel;
  final List<NotificationButton> buttons;
  final NotificationRoute? route;

  /// Dedupe key (also echoed back with every interaction).
  final String? key;

  /// Opaque string echoed back with every interaction.
  final String? payload;

  /// 0.13.3 colourful look (custom layout): {theme: brand|pink|orange|
  /// green|sunrise, emoji, cta, gem_line?, msg_id, category}. Null = the
  /// standard notification.
  final Map<String, Object?>? style;

  /// How long "Later" snoozes.
  final int laterMinutes;

  Map<String, Object?> toMap() => {
    'id': id,
    'channel': channel.name,
    'title': title,
    'body': body,
    'actions': [for (final b in buttons) b.name],
    if (route != null) 'route': route!.wire,
    if (key != null) 'key': key,
    if (payload != null) 'payload': payload,
    if (style != null) 'style': style,
    if (buttons.contains(NotificationButton.later)) 'laterMin': laterMinutes,
  };
}

/// The user's interaction with a notification or a widget button.
class NotificationAction {
  const NotificationAction({
    required this.origin,
    required this.action,
    this.route,
    this.id,
    this.key,
    this.payload,
    this.at,
    this.snoozeMinutes,
  });

  /// 'notification' or 'widget'.
  final String origin;

  /// 'tap', 'start', 'snooze' or 'skip'.
  final String action;
  final NotificationRoute? route;
  final int? id;
  final String? key;
  final String? payload;
  final DateTime? at;

  /// A snooze of a set length ("Later" = 120); null = the settings' snooze.
  final int? snoozeMinutes;

  bool get isStart => action == 'start' || (action == 'tap' && route == NotificationRoute.start);
  bool get isSkip => action == 'skip';
  bool get isSnooze => action == 'snooze';

  factory NotificationAction.fromMap(Map<String, Object?> m) => NotificationAction(
    origin: (m['origin'] as String?) ?? 'notification',
    action: (m['action'] as String?) ?? 'tap',
    route: NotificationRoute.parse(m['route']),
    id: asInt(m['id']),
    key: m['key'] as String?,
    payload: m['payload'] as String?,
    at: epochMs(m['atMs']),
    snoozeMinutes: asInt(m['snoozeMin']),
  );

  @override
  String toString() => 'NotificationAction($origin/$action ${route?.wire} id=$id key=$key)';
}

abstract class NativeNotifications {
  static NativeNotifications? _current;
  static NativeNotifications get current => _current ??= PlatformNativeNotifications();
  static set current(NativeNotifications n) => _current = n;
  static NativeNotifications? get peek => _current;
  static void restore(NativeNotifications? n) => _current = n;

  Future<NativePermission> permissionStatus();

  /// Shows the Android 13+ system dialog when it still can (explain why in
  /// the app first); returns the state afterwards. Older Android: no dialog.
  Future<NativePermission> requestPermission();

  /// The app's notification settings page (for [NativePermission.blocked]).
  Future<void> openSettings();

  /// False when notifications are blocked.
  Future<bool> show(NotificationSpec spec);

  /// Removes notification [id] and any pending snooze of it.
  Future<void> cancel(int id);
  Future<void> cancelAll();

  /// Interactions queued natively (also the one that cold-started the app);
  /// returned once.
  Future<List<NotificationAction>> takePendingActions();

  /// Interactions as they happen: drains the queue when listened to and on
  /// every native 'actionsAvailable' poke.
  Stream<NotificationAction> get actions;
}

class PlatformNativeNotifications implements NativeNotifications {
  PlatformNativeNotifications({MethodChannel? channel})
    : _ch = channel ?? const MethodChannel('gymbuddy/notifications');
  final MethodChannel _ch;
  StreamController<NotificationAction>? _ctrl;
  bool _draining = false;

  @override
  Future<NativePermission> permissionStatus() async =>
      NativePermission.parse(await invokeOr<Object?>(_ch, 'permissionStatus', 'denied'));

  @override
  Future<NativePermission> requestPermission() async =>
      NativePermission.parse(await invokeOr<Object?>(_ch, 'requestPermission', 'denied'));

  @override
  Future<void> openSettings() => invokeOr<Object?>(_ch, 'openSettings', null);

  @override
  Future<bool> show(NotificationSpec spec) => invokeOr<bool>(_ch, 'show', false, spec.toMap());

  @override
  Future<void> cancel(int id) => invokeOr<Object?>(_ch, 'cancel', null, id);

  @override
  Future<void> cancelAll() => invokeOr<Object?>(_ch, 'cancelAll', null);

  @override
  Future<List<NotificationAction>> takePendingActions() async {
    try {
      return [
        for (final m in mapList(await _ch.invokeMethod<List<Object?>>('takePendingActions')))
          NotificationAction.fromMap(m),
      ];
    } on MissingPluginException {
      return const [];
    }
  }

  @override
  Stream<NotificationAction> get actions {
    final existing = _ctrl;
    if (existing != null) return existing.stream;
    final ctrl = StreamController<NotificationAction>.broadcast(onListen: _pump);
    _ctrl = ctrl;
    _ch.setMethodCallHandler((call) async {
      if (call.method == 'actionsAvailable') await _pump();
      return null;
    });
    return ctrl.stream;
  }

  Future<void> _pump() async {
    // A poke during a drain makes the running drain go round once more.
    if (_draining) {
      _again = true;
      return;
    }
    _draining = true;
    try {
      do {
        _again = false;
        for (final a in await takePendingActions()) {
          _ctrl?.add(a);
        }
      } while (_again);
    } finally {
      _draining = false;
    }
  }

  bool _again = false;
}

/// In-memory stand-in: [shown] / [cancelled] record calls, [deliver] simulates
/// a tap or button press.
class FakeNativeNotifications implements NativeNotifications {
  NativePermission permission = NativePermission.denied;

  /// What [requestPermission] turns [permission] into.
  NativePermission afterRequest = NativePermission.granted;
  int permissionRequests = 0;
  int settingsOpened = 0;
  final shown = <NotificationSpec>[];
  final cancelled = <int>[];
  int cancelAllCalls = 0;
  final _pending = <NotificationAction>[];
  final _ctrl = StreamController<NotificationAction>.broadcast();

  @override
  Future<NativePermission> permissionStatus() async => permission;

  @override
  Future<NativePermission> requestPermission() async {
    permissionRequests++;
    if (permission != NativePermission.granted) permission = afterRequest;
    return permission;
  }

  @override
  Future<void> openSettings() async => settingsOpened++;

  @override
  Future<bool> show(NotificationSpec spec) async {
    if (permission != NativePermission.granted) return false;
    shown.add(spec);
    return true;
  }

  @override
  Future<void> cancel(int id) async => cancelled.add(id);

  @override
  Future<void> cancelAll() async => cancelAllCalls++;

  @override
  Future<List<NotificationAction>> takePendingActions() async {
    final out = List<NotificationAction>.of(_pending);
    _pending.clear();
    return out;
  }

  /// Queues [a] for [takePendingActions] (cold start) when nobody listens,
  /// else emits it on [actions].
  void deliver(NotificationAction a) {
    if (_ctrl.hasListener) {
      _ctrl.add(a);
    } else {
      _pending.add(a);
    }
  }

  @override
  Stream<NotificationAction> get actions => _ctrl.stream;
}
