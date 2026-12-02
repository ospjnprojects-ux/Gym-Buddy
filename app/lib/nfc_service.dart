/// NFC reading (ADDENDUM T). READ-ONLY: only the tag UID is used and the app
/// never connects to or writes to a tag. Implemented with a tiny MethodChannel
/// in MainActivity.kt (NfcAdapter reader mode); it needs no runtime permission
/// and no plugin. [FakeNfcService] stands in for tests.
library;

import 'dart:async';

import 'package:flutter/services.dart';

/// NFC state of this phone.
enum NfcAvailability {
  /// No NFC hardware (or not Android): pairing is not possible.
  unavailable,

  /// The phone has NFC but it is switched off (offer the system settings).
  supported,

  /// Ready to read.
  enabled,
}

/// No tag was held to the phone in time.
class NfcTimeout implements Exception {
  const NfcTimeout();
  @override
  String toString() => 'NfcTimeout';
}

/// Reading was asked for while NFC is missing or off.
class NfcUnavailable implements Exception {
  const NfcUnavailable(this.availability);
  final NfcAvailability availability;
  @override
  String toString() => 'NfcUnavailable(${availability.name})';
}

final _hexUid = RegExp(r'^[0-9a-f]{4,40}$');

/// Canonical tag id: lowercase hex, no separators ("04:A1-b2 c3" -> "04a1b2c3").
/// Null when [raw] is not a plausible UID (even number of hex digits, 2..20 bytes).
String? normalizeUid(String? raw) {
  if (raw == null) return null;
  final s = raw.toLowerCase().replaceAll(RegExp(r'[\s:\-]'), '');
  return s.length.isEven && _hexUid.hasMatch(s) ? s : null;
}

/// Short form for the screens: the last 4 bytes, e.g. "...a1b2c3d4".
String shortUid(String uid) => uid.length <= 8 ? uid : '...${uid.substring(uid.length - 8)}';

abstract class NfcService {
  /// The app-wide service; tests swap in a [FakeNfcService].
  static NfcService? _current;
  static NfcService get current => _current ??= PlatformNfcService();
  static set current(NfcService s) => _current = s;

  /// Tests: the replaced service (null = none made yet) and its restore.
  static NfcService? get peek => _current;
  static void restore(NfcService? s) => _current = s;

  Future<NfcAvailability> availability();

  /// Tags read while somebody listens (foreground reader mode: switched on by
  /// the first listener and off after the last one, so nothing drains the
  /// battery while no NFC-aware screen is visible). UIDs are normalised.
  Stream<String> get tags;

  /// Tags the OS delivered through the Android intent while the app was
  /// already running (warm start). Always listening is free.
  Stream<String> get launchTags;

  /// The tag that launched the app (cold start). Returned once, then null.
  Future<String?> takeColdStartTag();

  /// Waits for one tag; throws [NfcUnavailable] when NFC is missing or off
  /// and [NfcTimeout] when nothing was held to the phone in time.
  Future<String> readOnce({Duration timeout = const Duration(seconds: 30)});

  /// Opens the system NFC settings (when [availability] is `supported`).
  Future<void> openSettings();
}

/// Shared readOnce built on [tags] + [availability].
Future<String> _readOnce(NfcService s, Duration timeout) async {
  final a = await s.availability();
  if (a != NfcAvailability.enabled) throw NfcUnavailable(a);
  // Cancel the subscription ourselves: Stream.first().timeout() would leave
  // reader mode switched on after a timeout.
  final done = Completer<String>();
  final sub = s.tags.listen((uid) {
    if (!done.isCompleted) done.complete(uid);
  });
  final timer = Timer(timeout, () {
    if (!done.isCompleted) done.completeError(const NfcTimeout());
  });
  try {
    return await done.future;
  } finally {
    timer.cancel();
    await sub.cancel();
  }
}

/// Android implementation over the "gymbuddy/nfc" channel.
class PlatformNfcService implements NfcService {
  PlatformNfcService({MethodChannel? channel}) : _ch = channel ?? const MethodChannel('gymbuddy/nfc') {
    _ch.setMethodCallHandler(_onCall);
    _foreground = StreamController<String>.broadcast(
      onListen: () => _call('startReading'),
      onCancel: () => _call('stopReading'),
    );
  }

  final MethodChannel _ch;
  late final StreamController<String> _foreground;
  final _launch = StreamController<String>.broadcast();

  Future<void> _call(String m) async {
    try {
      await _ch.invokeMethod<void>(m);
    } catch (_) {} // no platform side (tests, desktop): silent
  }

  Future<dynamic> _onCall(MethodCall c) async {
    if (c.method != 'tag' && c.method != 'launchTag') throw MissingPluginException();
    final uid = normalizeUid(c.arguments as String?);
    if (uid == null) return false;
    if (c.method == 'tag') {
      if (!_foreground.hasListener) return false; // let the OS keep it as pending
      _foreground.add(uid);
    } else {
      if (!_launch.hasListener) return false;
      _launch.add(uid);
    }
    return true;
  }

  @override
  Stream<String> get tags => _foreground.stream;

  @override
  Stream<String> get launchTags => _launch.stream;

  @override
  Future<NfcAvailability> availability() async {
    try {
      return switch (await _ch.invokeMethod<String>('availability')) {
        'enabled' => NfcAvailability.enabled,
        'supported' => NfcAvailability.supported,
        _ => NfcAvailability.unavailable,
      };
    } catch (_) {
      return NfcAvailability.unavailable;
    }
  }

  @override
  Future<String?> takeColdStartTag() async {
    try {
      return normalizeUid(await _ch.invokeMethod<String>('takeLaunchTag'));
    } catch (_) {
      return null;
    }
  }

  @override
  Future<String> readOnce({Duration timeout = const Duration(seconds: 30)}) => _readOnce(this, timeout);

  @override
  Future<void> openSettings() => _call('openSettings');
}

/// Test double: set [state], then [tap] a sticker.
class FakeNfcService implements NfcService {
  FakeNfcService({this.state = NfcAvailability.enabled, this.coldStartTag});

  NfcAvailability state;

  /// Returned (once) by [takeColdStartTag].
  String? coldStartTag;

  int settingsOpened = 0;

  /// Foreground listeners now (reader mode would be on while > 0).
  int get listeners => _listeners;
  int _listeners = 0;

  late final _fg = StreamController<String>.broadcast(
    onListen: () => _listeners++,
    onCancel: () => _listeners--,
  );
  final _launch = StreamController<String>.broadcast();

  /// A sticker is held to the phone while the app is in the foreground and
  /// something listens. Returns false when nobody listens (the tap is lost,
  /// like with reader mode off).
  bool tap(String uid) {
    final u = normalizeUid(uid);
    if (u == null || state != NfcAvailability.enabled || !_fg.hasListener) return false;
    _fg.add(u);
    return true;
  }

  /// The OS delivers a tag intent to the running app (warm start).
  bool launchTap(String uid) {
    final u = normalizeUid(uid);
    if (u == null || !_launch.hasListener) return false;
    _launch.add(u);
    return true;
  }

  @override
  Stream<String> get tags => _fg.stream;

  @override
  Stream<String> get launchTags => _launch.stream;

  @override
  Future<NfcAvailability> availability() async => state;

  @override
  Future<String?> takeColdStartTag() async {
    final t = normalizeUid(coldStartTag);
    coldStartTag = null;
    return t;
  }

  @override
  Future<String> readOnce({Duration timeout = const Duration(seconds: 30)}) => _readOnce(this, timeout);

  @override
  Future<void> openSettings() async => settingsOpened++;
}
