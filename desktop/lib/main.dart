import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';

import 'api.dart';
import 'control_api.dart';
import 'controller.dart';
import 'panel_ui.dart';
import 'phone.dart';
import 'session.dart';
import 'session_store.dart';
import 'ui.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  final env = Platform.environment;
  final port = int.tryParse(env['GYMBUDDY_PORT'] ?? '') ?? 8000; // default per contract
  final root = RepoPaths.findRoot(
    env: env,
    startDirs: [File(Platform.resolvedExecutable).parent.path, Directory.current.path],
  );
  runApp(GymBuddyServerApp(home: buildPanel(root, port)));
}

/// Why THIS PC cannot be used (null = it can). Another server always stays possible (ADDENDUM C2).
String? thisPcProblem(String? root, RepoPaths? paths, {bool Function(String path)? exists}) {
  final ex = exists ?? (p) => File(p).existsSync();
  if (root == null || paths == null) {
    return "This app is not inside the GymBuddy folder, so it can't use a server on this PC. Move it back there "
        '(or set GYMBUDDY_ROOT). You can still connect to another server.';
  }
  if (!ex(paths.venvPython)) {
    return 'The server on this PC is not set up yet. In the GymBuddy folder open "scripts", right-click setup.ps1 '
        'and choose "Run with PowerShell", then open this app again. You can still connect to another server.';
  }
  return null;
}

/// ADDENDUM C2: connection screen -> server login -> control panel. The admin key of THIS PC is used only to
/// bootstrap (first login, its own pairing code) and for the PC-only features; another server never sees it.
Widget buildPanel(String? root, int port) {
  final paths = root == null ? null : RepoPaths(root, dataDir: Platform.environment['GYMBUDDY_DATA']);
  final problem = thisPcProblem(root, paths);
  final localBase = 'http://127.0.0.1:$port';
  final admin = paths == null ? null : HttpAdminApi(baseUrl: localBase, tokenFile: paths.adminTokenFile);
  final access = admin == null ? null : HttpLocalAccessApi(admin);
  final store = DpapiSessionStore.standard();
  // Only for the Start button of the sign-in screen: the same detached start as `gymbuddy start`.
  final starter = (problem == null && admin != null) ? ServerController(api: admin, paths: paths!, port: port) : null;
  final session = PanelSession(
    clientFor: (url) => ControlClient(baseUrl: url),
    localAccess: access,
    localBaseUrl: localBase,
    localUnavailableReason: problem,
    startLocalServer: starter == null
        ? null
        : () async {
            await starter.start();
            return starter.isRunning ? null : (starter.error ?? "The server didn't start.");
          },
    store: store,
    history: FileHistoryStore.standard(),
    deviceName: 'Windows panel on ${Platform.environment['COMPUTERNAME'] ?? 'a PC'}',
  );
  unawaited(session.init());
  return PanelRoot(
    session: session,
    homeBuilder: (s) => buildSignedInHome(s, paths: paths, port: port, admin: admin, access: access, storage: store.description),
  );
}

/// The control panel for a signed-in [session]: every tab on /control; on THIS PC also the local-only ones.
Widget buildSignedInHome(
  PanelSession session, {
  required RepoPaths? paths,
  required int port,
  AdminApi? admin,
  LocalAccessApi? access,
  String storage = '',
  // for tests: a fake Phone (USB) tab, manual polling, a fixed clock, and a handle on the controller
  PhoneController? phone,
  bool autoStartPolling = true,
  DateTime Function()? now,
  void Function(ServerController controller)? onController,
}) {
  final st = session.session!;
  final thisPc = st.kind == ServerKind.thisPc;
  final api = ControlAdminApi(
    client: session.client!,
    local: thisPc ? admin : null,
    level: st.level,
    // a revoked panel / disabled login: back to sign-in, after this frame
    onUnauthorized: (m) => scheduleMicrotask(() => session.sessionEnded(m)),
  );
  final login = ControlLogin(
    remote: !thisPc,
    server: st.baseUrl,
    deviceId: st.deviceId,
    operator: st.operator,
    device: st.device,
    level: st.level,
    storage: storage,
  );
  final p = paths ?? const RepoPaths('');
  final controller = ServerController(
    api: api,
    paths: p,
    port: port,
    login: login,
    access: thisPc ? access : null,
    prefs: thisPc ? null : FilePrefsStore('${panelDataDir()}\\gui_prefs.json'),
    now: now,
  );
  onController?.call(controller);
  return ServerHome(
    paths: p,
    onSignOut: session.signOut,
    controller: controller,
    phone: phone,
    autoStartPolling: autoStartPolling,
  );
}

/// The old entry point (admin key only), kept for the existing tests: the panel without a server login.
Widget buildHome(String? root, int port) {
  if (root == null) {
    return const SetupProblemScreen(
      title: "Can't find the GymBuddy folder",
      message:
          'This app needs to live inside the GymBuddy folder (the one that contains "server"). '
          'Move it back there, or set the GYMBUDDY_ROOT environment variable to that folder, then open it again.',
    );
  }
  final paths = RepoPaths(root, dataDir: Platform.environment['GYMBUDDY_DATA']);
  if (!File(paths.venvPython).existsSync()) {
    return const SetupProblemScreen(
      title: 'The server is not set up yet',
      message:
          'Its Python environment is missing. In the GymBuddy folder, open "scripts", '
          'right-click setup.ps1 and choose "Run with PowerShell". When it finishes, open this app again.',
    );
  }
  return ServerHome(
    paths: paths,
    controller: ServerController(
      api: HttpAdminApi(baseUrl: 'http://127.0.0.1:$port', tokenFile: paths.adminTokenFile),
      paths: paths,
      port: port,
    ),
  );
}

ThemeData appTheme(Brightness b) => ThemeData(
  useMaterial3: true,
  colorScheme: ColorScheme.fromSeed(seedColor: const Color(0xFF2E7D32), brightness: b),
);

class GymBuddyServerApp extends StatelessWidget {
  final Widget home;
  const GymBuddyServerApp({super.key, required this.home});

  @override
  Widget build(BuildContext context) => MaterialApp(
    title: 'GymBuddy Server',
    debugShowCheckedModeBanner: false,
    theme: appTheme(Brightness.light),
    darkTheme: appTheme(Brightness.dark),
    themeMode: ThemeMode.system,
    home: home,
  );
}
