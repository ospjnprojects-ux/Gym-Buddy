/// Problem-report bridge ('gymbuddy/diagnostics', ADDENDUM D2-A). Kotlin side:
/// android/app/src/main/kotlin/com/gymbuddy/gymbuddy/DiagChannel.kt: an
/// uncaught-exception handler that writes ONE small file (type, message,
/// stack, time) before the app dies, read and deleted at the next start;
/// plus the device facts a report may hold (Android version, model) and the
/// phone's free / total memory.
library;

import 'package:flutter/services.dart';

import 'native_common.dart';

/// What the Kotlin handler saved when the app crashed last time.
class NativeCrash {
  const NativeCrash({required this.type, required this.message, required this.stack, required this.at, this.thread = ''});
  final String type, message, stack, thread;
  final DateTime at;

  static NativeCrash? fromChannel(Object? raw) {
    if (raw is! Map) return null;
    final at = epochMs(raw['at']) ?? DateTime.now();
    final type = raw['type'];
    if (type is! String || type.isEmpty) return null;
    return NativeCrash(
      type: type,
      message: '${raw['message'] ?? ''}',
      stack: '${raw['stack'] ?? ''}',
      thread: '${raw['thread'] ?? ''}',
      at: at.toUtc(),
    );
  }
}

typedef DeviceFacts = ({String android, String model});
typedef MemoryFacts = ({int? freeMb, int? totalMb});

abstract class NativeDiag {
  static NativeDiag? _current;
  static NativeDiag get current => _current ??= PlatformNativeDiag();
  static set current(NativeDiag v) => _current = v;

  /// The crash saved by the native handler (then deleted), or null.
  Future<NativeCrash?> takeCrash();

  Future<DeviceFacts> device();

  Future<MemoryFacts> memory();
}

class PlatformNativeDiag implements NativeDiag {
  PlatformNativeDiag({MethodChannel? channel}) : _ch = channel ?? const MethodChannel('gymbuddy/diagnostics');
  final MethodChannel _ch;

  @override
  Future<NativeCrash?> takeCrash() async {
    try {
      return NativeCrash.fromChannel(await invokeOr<Object?>(_ch, 'takeCrash', null));
    } catch (_) {
      return null;
    }
  }

  @override
  Future<DeviceFacts> device() async {
    try {
      final r = await invokeOr<Object?>(_ch, 'device', null);
      if (r is Map) return (android: '${r['android'] ?? ''}', model: '${r['model'] ?? ''}');
    } catch (_) {}
    return (android: '', model: '');
  }

  @override
  Future<MemoryFacts> memory() async {
    try {
      final r = await invokeOr<Object?>(_ch, 'memory', null);
      if (r is Map) return (freeMb: asInt(r['free_mb']), totalMb: asInt(r['total_mb']));
    } catch (_) {}
    return (freeMb: null, totalMb: null);
  }
}

class FakeNativeDiag implements NativeDiag {
  FakeNativeDiag({this.crash, this.android = '14', this.model = 'Test Phone', this.freeMb = 512, this.totalMb = 7600});
  NativeCrash? crash;
  String android, model;
  int? freeMb, totalMb;
  int takes = 0;

  @override
  Future<NativeCrash?> takeCrash() async {
    takes++;
    final c = crash;
    crash = null;
    return c;
  }

  @override
  Future<DeviceFacts> device() async => (android: android, model: model);

  @override
  Future<MemoryFacts> memory() async => (freeMb: freeMb, totalMb: totalMb);
}
