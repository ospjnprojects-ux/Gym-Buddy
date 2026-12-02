/// Shared bits of the Android native bridge (ADDENDUM V, 0.11.0).
library;

import 'package:flutter/services.dart';

/// Runtime permission state as reported by the native side.
enum NativePermission {
  /// Granted.
  granted,

  /// Not granted, but the app may still show the system dialog.
  denied,

  /// The system will not show the dialog again: send the user to settings.
  blocked;

  static NativePermission parse(Object? v) => switch (v) {
    'granted' => granted,
    'blocked' => blocked,
    _ => denied,
  };
}

/// Calls [method] on [channel]; off Android (desktop runs, widget tests
/// without a mock) the missing plugin yields [fallback] instead of throwing.
Future<T> invokeOr<T>(MethodChannel channel, String method, T fallback, [Object? args]) async {
  try {
    final r = await channel.invokeMethod<Object?>(method, args);
    return r == null ? fallback : r as T;
  } on MissingPluginException {
    return fallback;
  }
}

/// Typed list of maps from a channel result (platform maps are `Map<Object?, Object?>`).
List<Map<String, Object?>> mapList(Object? raw) => [
  for (final e in (raw as List?) ?? const [])
    if (e is Map) {for (final kv in e.entries) kv.key.toString(): kv.value},
];

int? asInt(Object? v) => v is num ? v.toInt() : (v is String ? int.tryParse(v) : null);

DateTime? epochMs(Object? v) {
  final ms = asInt(v);
  return ms == null || ms <= 0 ? null : DateTime.fromMillisecondsSinceEpoch(ms);
}
