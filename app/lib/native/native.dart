/// Android native layer of 0.11.0 (ADDENDUM V): widgets, notifications,
/// the reminder scheduler and gym presence. Each service is an interface with
/// a MethodChannel implementation (the default) and a Fake for tests.
library;

import 'native_diag.dart';
import 'native_label.dart';
import 'native_notifications.dart';
import 'native_presence.dart';
import 'native_scheduler.dart';
import 'native_widgets.dart';

export 'native_common.dart' show NativePermission;
export 'native_diag.dart';
export 'native_label.dart';
export 'native_notifications.dart';
export 'native_presence.dart';
export 'native_scheduler.dart';
export 'native_widgets.dart';

class NativeBridge {
  /// Tests: every service becomes a fresh Fake and the tick handler is cleared.
  static void resetForTests() {
    NativeWidgets.current = FakeNativeWidgets();
    NativeNotifications.current = FakeNativeNotifications();
    NativeScheduler.current = FakeNativeScheduler();
    NativePresence.current = FakeNativePresence();
    NativeLabel.current = FakeNativeLabel();
    NativeDiag.current = FakeNativeDiag(); // 0.16.0 problem reports
    BackgroundTick.handler = null;
  }
}
