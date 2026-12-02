/// Background update check (ADDENDUM G1-A): UpdateChannel.kt's WorkManager
/// worker (every few hours, only on an unmetered network) calls
/// [AutoUpdate.run] in the running app over 'gymbuddy/autoupdate' ('tick'),
/// or, when the app is closed, starts a short-lived headless engine running
/// [autoUpdateTick] below. Exported from main.dart so release (AOT) builds
/// keep it.
library;

import 'dart:ui' show DartPluginRegistrant;

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import 'auto_update.dart';
import 'auto_update_policy.dart';

/// Wires the live app to the worker: a 'tick' from Kotlin runs one look.
void attachAutoUpdateChannel() {
  const MethodChannel('gymbuddy/autoupdate').setMethodCallHandler((call) async {
    if (call.method == 'status') {
      await AutoUpdate.instance.refreshStatus();
      return null;
    }
    if (call.method != 'tick') return null;
    final skip = await AutoUpdate.instance.run(UpdateTrigger.periodic);
    return skip?.name ?? 'handed';
  });
}

@pragma('vm:entry-point')
Future<void> autoUpdateTick() async {
  WidgetsFlutterBinding.ensureInitialized();
  DartPluginRegistrant.ensureInitialized();
  const done = MethodChannel('gymbuddy/autoupdate_bg');
  var result = 'error';
  try {
    final a = AutoUpdate.instance..foreground = false; // nobody is looking at a closed app
    final skip = await a.run(UpdateTrigger.periodic);
    result = skip?.name ?? 'handed';
  } catch (_) {}
  // Always answer: the worker waits for this and then destroys the engine.
  try {
    await done.invokeMethod<void>('done', result);
  } catch (_) {}
}
