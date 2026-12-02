/// Headless Dart entrypoint for the Android reminder worker (ADDENDUM V).
///
/// ReminderScheduler.kt starts a short-lived FlutterEngine running
/// [reminderTick] when the app is closed and the headless path is enabled
/// (NativeScheduler.setHeadless(true)). The isolate is fresh: nothing the app
/// set at runtime exists here, so [installBackgroundHandlers] must wire the
/// reminder engine statically. When no handler is installed (or it throws),
/// the tick reports 'not handled' and Kotlin evaluates the pre-computed
/// schedule instead. Notifications are posted through
/// NativeNotifications.current (the same native code as in the app).
///
/// The library is exported from main.dart so release (AOT) builds keep it.
library;

import 'dart:ui' show DartPluginRegistrant;

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import '../reminders_ui/reminder_hub.dart';
import 'native_scheduler.dart';

/// Sets [BackgroundTick.handler] to the Dart reminder tick (ReminderRules ->
/// NativeNotifications.show -> sent-log, see [ReminderHub.tick]). Called by
/// the headless entrypoint below AND at app start (ReminderHub.attach), so
/// live and headless ticks run the same code.
void installBackgroundHandlers() {
  BackgroundTick.handler = (reason) => ReminderHub.current.tick(reason);
}

@pragma('vm:entry-point')
Future<void> reminderTick() async {
  WidgetsFlutterBinding.ensureInitialized();
  DartPluginRegistrant.ensureInitialized();
  const channel = MethodChannel('gymbuddy/background');
  var result = const TickResult.notHandled();
  try {
    installBackgroundHandlers();
    final reason = await channel.invokeMethod<String>('reason') ?? 'periodic';
    result = await runTick(reason);
  } catch (_) {
    result = const TickResult.notHandled();
  }
  // Always answer: the worker waits for this (25 s at most) and then
  // destroys the engine.
  await channel.invokeMethod<void>('tickDone', result.toMap());
}
