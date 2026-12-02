/// Gym presence bridge ('gymbuddy/presence'): Play services geofences for the
/// saved gyms, enter/exit events queued natively (also while the app is
/// closed) and drained here, plus the location permission steps. Opt-in only;
/// no continuous GPS polling.
library;

import 'dart:async';

import 'package:flutter/services.dart';

import 'native_common.dart';

class GymFence {
  const GymFence({required this.id, required this.lat, required this.lon, this.radiusM = 150, this.name});
  final String id;
  final double lat;
  final double lon;

  /// Clamped natively to 100..2000 m (smaller fences are unreliable).
  final double radiusM;

  /// Used by the native AT THE GYM fallback text.
  final String? name;

  Map<String, Object?> toMap() => {
    'id': id,
    'lat': lat,
    'lon': lon,
    'radius': radiusM,
    if (name != null) 'name': name,
  };
}

enum PresenceEventType { enter, exit }

class PresenceEvent {
  const PresenceEvent({required this.gymId, required this.type, required this.at});
  final String gymId;
  final PresenceEventType type;
  final DateTime at;

  static PresenceEvent? fromMap(Map<String, Object?> m) {
    final id = m['gymId'] as String?;
    final at = epochMs(m['atMs']);
    final type = switch (m['type']) {
      'enter' => PresenceEventType.enter,
      'exit' => PresenceEventType.exit,
      _ => null,
    };
    if (id == null || at == null || type == null) return null;
    return PresenceEvent(gymId: id, type: type, at: at);
  }

  @override
  String toString() => 'PresenceEvent($gymId ${type.name} $at)';
}

/// Why registering the fences did not (fully) work.
enum PresenceError {
  /// Location not granted.
  permission,

  /// 'Allow all the time' missing (Android 10+): fences would not fire in the background.
  backgroundPermission,

  /// Location is switched off on the phone.
  locationOff,
  tooMany,
  unavailable,
  failed;

  static PresenceError? parse(Object? v) => switch (v) {
    null => null,
    'permission' => permission,
    'background_permission' => backgroundPermission,
    'location_off' => locationOff,
    'too_many' => tooMany,
    'unavailable' => unavailable,
    _ => failed,
  };
}

class LocationPermissionStatus {
  const LocationPermissionStatus({
    this.foreground = NativePermission.denied,
    this.precise = false,
    this.background = NativePermission.denied,
    this.sdk = 0,
    this.backgroundViaSettings = false,
    this.backgroundOptionLabel = 'Allow all the time',
  });

  final NativePermission foreground;
  final bool precise;
  final NativePermission background;
  final int sdk;

  /// Android 11+: 'Allow all the time' is chosen on the system settings page
  /// that [NativePresence.requestBackground] opens (no dialog).
  final bool backgroundViaSettings;

  /// The system's own (localised) label of that option, for the disclosure text.
  final String backgroundOptionLabel;

  bool get ready => foreground == NativePermission.granted && background == NativePermission.granted;

  factory LocationPermissionStatus.fromMap(Map<Object?, Object?>? m) => LocationPermissionStatus(
    foreground: NativePermission.parse(m?['foreground']),
    precise: m?['precise'] == true,
    background: NativePermission.parse(m?['background']),
    sdk: asInt(m?['sdk']) ?? 0,
    backgroundViaSettings: m?['backgroundViaSettings'] == true,
    backgroundOptionLabel: (m?['backgroundOptionLabel'] as String?) ?? 'Allow all the time',
  );
}

abstract class NativePresence {
  static NativePresence? _current;
  static NativePresence get current => _current ??= PlatformNativePresence();
  static set current(NativePresence p) => _current = p;
  static NativePresence? get peek => _current;
  static void restore(NativePresence? p) => _current = p;

  /// Google Play services present (geofencing needs it).
  Future<bool> available();

  /// Replaces the registered gyms (persisted natively, re-registered after
  /// reboot / app update / app open). Null on success.
  Future<PresenceError?> registerGyms(List<GymFence> gyms);

  /// Removes every fence (opt-out).
  Future<void> clear();

  /// Enter/exit events since the last drain, oldest first.
  Future<List<PresenceEvent>> drainEvents();

  /// Fires when new events were queued while the app is open.
  Stream<void> get eventsAvailable;

  Future<LocationPermissionStatus> locationStatus();

  /// 'While using the app' (system dialog).
  Future<LocationPermissionStatus> requestForeground();

  /// 'Allow all the time': Android 10 dialog, Android 11+ the system
  /// settings page; the app details page when the system refuses to ask.
  /// Needs foreground first (throws a PlatformException 'foreground_first').
  Future<LocationPermissionStatus> requestBackground();

  Future<void> openAppSettings();
}

class PlatformNativePresence implements NativePresence {
  PlatformNativePresence({MethodChannel? channel}) : _ch = channel ?? const MethodChannel('gymbuddy/presence');
  final MethodChannel _ch;
  StreamController<void>? _ctrl;

  @override
  Future<bool> available() => invokeOr<bool>(_ch, 'available', false);

  @override
  Future<PresenceError?> registerGyms(List<GymFence> gyms) async {
    try {
      return PresenceError.parse(await _ch.invokeMethod<Object?>('registerGyms', [for (final g in gyms) g.toMap()]));
    } on MissingPluginException {
      return PresenceError.unavailable;
    }
  }

  @override
  Future<void> clear() => invokeOr<Object?>(_ch, 'clear', null);

  @override
  Future<List<PresenceEvent>> drainEvents() async {
    try {
      return [
        for (final m in mapList(await _ch.invokeMethod<List<Object?>>('drainEvents')))
          ?PresenceEvent.fromMap(m),
      ];
    } on MissingPluginException {
      return const [];
    }
  }

  @override
  Stream<void> get eventsAvailable {
    final existing = _ctrl;
    if (existing != null) return existing.stream;
    final ctrl = StreamController<void>.broadcast();
    _ctrl = ctrl;
    _ch.setMethodCallHandler((call) async {
      if (call.method == 'eventsAvailable') ctrl.add(null);
      return null;
    });
    return ctrl.stream;
  }

  Future<LocationPermissionStatus> _status(String method) async {
    try {
      return LocationPermissionStatus.fromMap(await _ch.invokeMethod<Map<Object?, Object?>>(method));
    } on MissingPluginException {
      return const LocationPermissionStatus();
    }
  }

  @override
  Future<LocationPermissionStatus> locationStatus() => _status('locationStatus');

  @override
  Future<LocationPermissionStatus> requestForeground() => _status('requestForeground');

  @override
  Future<LocationPermissionStatus> requestBackground() => _status('requestBackground');

  @override
  Future<void> openAppSettings() => invokeOr<Object?>(_ch, 'openAppSettings', null);
}

class FakeNativePresence implements NativePresence {
  bool isAvailable = true;
  List<GymFence> registered = const [];
  PresenceError? registerError;
  final _events = <PresenceEvent>[];
  final _ctrl = StreamController<void>.broadcast();
  LocationPermissionStatus status = const LocationPermissionStatus(sdk: 34, backgroundViaSettings: true);
  int foregroundRequests = 0;
  int backgroundRequests = 0;
  int settingsOpened = 0;

  /// Simulates a geofence transition.
  void emit(PresenceEvent e) {
    _events.add(e);
    _ctrl.add(null);
  }

  @override
  Future<bool> available() async => isAvailable;

  @override
  Future<PresenceError?> registerGyms(List<GymFence> gyms) async {
    registered = List.unmodifiable(gyms);
    return registerError;
  }

  @override
  Future<void> clear() async => registered = const [];

  @override
  Future<List<PresenceEvent>> drainEvents() async {
    final out = List<PresenceEvent>.of(_events);
    _events.clear();
    return out;
  }

  @override
  Stream<void> get eventsAvailable => _ctrl.stream;

  @override
  Future<LocationPermissionStatus> locationStatus() async => status;

  @override
  Future<LocationPermissionStatus> requestForeground() async {
    foregroundRequests++;
    status = LocationPermissionStatus(
      foreground: NativePermission.granted,
      precise: true,
      background: status.background,
      sdk: status.sdk,
      backgroundViaSettings: status.backgroundViaSettings,
    );
    return status;
  }

  @override
  Future<LocationPermissionStatus> requestBackground() async {
    backgroundRequests++;
    if (status.foreground != NativePermission.granted) {
      throw PlatformException(code: 'foreground_first', message: 'Allow location while using the app first');
    }
    status = LocationPermissionStatus(
      foreground: status.foreground,
      precise: status.precise,
      background: NativePermission.granted,
      sdk: status.sdk,
      backgroundViaSettings: status.backgroundViaSettings,
    );
    return status;
  }

  @override
  Future<void> openAppSettings() async => settingsOpened++;
}
