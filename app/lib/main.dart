import 'dart:async';

import 'package:flutter/material.dart';

import 'auth.dart';
import 'diagnostics/diagnostics.dart' show Diagnostics, DiagNavigatorObserver;
import 'home_shell.dart';
import 'login_screen.dart';
import 'theme.dart';
import 'vault/pacing.dart' show VaultTiming;
import 'vault_ui/devices_screen.dart' show RevokedScreen;
import 'vault_ui/restore_flow.dart' show RestoreOfferScreen;
import 'vault_ui/vault_holder.dart';

// Keeps the headless reminder entrypoint in release (AOT) builds (0.11.0).
export 'native/background_entry.dart' show reminderTick;
// Keeps the headless update-check entrypoint in release builds (0.17.0).
export 'auto_update/update_entry.dart' show autoUpdateTick;

final navigatorKey = GlobalKey<NavigatorState>();
final messengerKey = GlobalKey<ScaffoldMessengerState>();

void main() {
  // Timing lines of the backup ('vault.t ...', no ids or secrets) reach GymBuddy's own log.
  VaultTiming.globalSink = debugPrint;
  // 0.16.0 problem reports (ADDENDUM D2-A): every uncaught error is captured
  // (FlutterError, PlatformDispatcher, this zone), redacted and kept locally.
  runZonedGuarded(() {
    WidgetsFlutterBinding.ensureInitialized();
    Diagnostics.install(navigator: navigatorKey);
    runApp(const GymBuddyApp());
  }, Diagnostics.onZoneError);
}

void _replaceAll(Widget page) => navigatorKey.currentState?.pushAndRemoveUntil(
  MaterialPageRoute(builder: (_) => page),
  (_) => false,
);

Widget _login([String? message]) => LoginScreen(
  message: message,
  onSignedIn: (status) async {
    // Backup (0.13.0): device name + a stale "signed out" mark first (local),
    // then the home screen, then "Restore your data?" on a new phone.
    final vault = VaultHolder.current;
    await vault.afterLogin();
    _replaceAll(const HomeShell());
    messengerKey.currentState?.showSnackBar(SnackBar(content: Text(status)));
    if (await vault.shouldOfferRestore()) {
      navigatorKey.currentState?.push(MaterialPageRoute(builder: (_) => RestoreOfferScreen(holder: vault)));
    }
  },
);

/// 401 device_revoked (0.13.0): this phone was signed out; data and key stay.
void _revoked() => _replaceAll(RevokedScreen(onLogin: () => _replaceAll(_login())));

class GymBuddyApp extends StatelessWidget {
  const GymBuddyApp({super.key});

  @override
  Widget build(BuildContext context) => MaterialApp(
    title: 'Gym Buddy',
    navigatorKey: navigatorKey,
    navigatorObservers: [DiagNavigatorObserver()], // breadcrumbs: screen names only
    scaffoldMessengerKey: messengerKey,
    debugShowCheckedModeBanner: false,
    theme: appTheme(Brightness.light),
    darkTheme: appTheme(Brightness.dark),
    home: const StartupGate(),
  );
}

/// Restores the stored session: home screen if signed in, else login.
class StartupGate extends StatefulWidget {
  const StartupGate({super.key});

  @override
  State<StartupGate> createState() => _StartupGateState();
}

class _StartupGateState extends State<StartupGate> {
  bool? _signedIn;

  @override
  void initState() {
    super.initState();
    // Logout or a 401 anywhere returns to login; local data is kept.
    Session.onSignedOut = (reason) => _replaceAll(_login(reason));
    Session.onRevoked = _revoked;
    // The backup saw 401 device_revoked: end the session the same way.
    VaultHolder.current.onRevoked = () => Session.revoked();
    Session.restore().then((ok) => ok, onError: (_) => false).then((ok) {
      if (mounted) setState(() => _signedIn = ok);
    });
  }

  @override
  Widget build(BuildContext context) => switch (_signedIn) {
    null => const Scaffold(body: Center(child: CircularProgressIndicator())),
    true => const HomeShell(),
    false => _login(),
  };
}
