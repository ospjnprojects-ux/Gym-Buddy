import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:gymbuddy_server_gui/api.dart';
import 'package:gymbuddy_server_gui/controller.dart';

import 'fake_api.dart';

ServerController make(AdminApi api) => ServerController(
  api: api,
  paths: const RepoPaths(r'C:\nonexistent\GymBuddy'),
  stopGrace: const Duration(milliseconds: 50),
  cliRunner: (exe, args, cwd, env) => throw StateError('should not spawn in tests'),
);

void main() {
  test('adopts an already running server', () async {
    final c = make(
      FakeAdminApi(
        clientList: const [ClientInfo(id: 'a', kind: 'app')],
      ),
    );
    await c.poll();
    expect(c.phase, ServerPhase.running);
    expect(c.devicesConnected, 1);
    c.dispose();
  });

  test('server down is a calm Stopped state, not an error', () async {
    final c = make(FakeAdminApi(up: false));
    await c.poll();
    expect(c.phase, ServerPhase.stopped);
    expect(c.error, isNull);
    c.dispose();
  });

  test('running but key rejected -> running, not controllable, plain error', () async {
    final c = make(FakeAdminApi(tokenOk: false));
    await c.poll();
    expect(c.phase, ServerPhase.running);
    expect(c.controllable, isFalse);
    expect(c.error, contains("can't control it"));
    c.dispose();
  });

  test('stop uses /admin/shutdown and ends Stopped', () async {
    final api = FakeAdminApi();
    final c = make(api);
    await c.poll();
    await c.stop();
    expect(api.shutdownCalls, 1);
    expect(c.phase, ServerPhase.stopped);
    expect(c.error, isNull);
    c.dispose();
  });

  test('stop of a foreign server that refuses explains what to do', () async {
    final c = make(FakeAdminApi(tokenOk: false));
    await c.poll();
    await c.stop();
    expect(c.phase, ServerPhase.running);
    expect(c.error, contains('gymbuddy stop'));
    c.dispose();
  });

  test('start with missing venv gives setup instructions', () async {
    final c = make(FakeAdminApi(up: false));
    await c.start();
    expect(c.phase, ServerPhase.stopped);
    expect(c.error, contains('setup.ps1'));
    c.dispose();
  });

  test('start adopts when health is already ok', () async {
    final c = make(FakeAdminApi());
    await c.start();
    expect(c.phase, ServerPhase.running);
    c.dispose();
  });

  test('poll never throws even if the api misbehaves', () async {
    final c = make(_ThrowingApi());
    await c.poll();
    expect(c.error, isNotNull);
    c.dispose();
  });
  group('detached start (ADDENDUM S1)', () {
    ServerController makeStarting(FakeAdminApi api, List<List<String>> calls, {int exit = 0, bool comesUp = true,
        Map<String, String>? envOut, String? data}) {
      return ServerController(
        api: api,
        paths: RepoPaths(r'C:\GymBuddy', dataDir: data),
        port: 8028,
        startTimeout: const Duration(seconds: 2),
        fileExists: (p) => true,
        logTail: () async => ['ERROR: [Errno 10048] error while attempting to bind'],
        prefs: MemoryPrefs(),
        cliRunner: (exe, args, cwd, env) async {
          calls.add([exe, ...args]);
          envOut?.addAll(env);
          if (comesUp) api.up = true;
          return ProcessResult(1, exit, 'GymBuddy server started.', exit == 0 ? '' : 'error: server exited immediately');
        },
      );
    }

    test('Start runs `gymbuddy_cli.py start` (the CLI detaches); the GUI keeps no child process', () async {
      final api = FakeAdminApi(up: false);
      final calls = <List<String>>[];
      final env = <String, String>{};
      final c = makeStarting(api, calls, envOut: env, data: r'D:\data');
      await c.start();
      expect(calls, [
        [r'C:\GymBuddy\server\.venv\Scripts\python.exe', r'C:\GymBuddy\server\gymbuddy_cli.py', 'start'],
      ]);
      expect(env['GYMBUDDY_PORT'], '8028');
      expect(env['GYMBUDDY_DATA'], r'D:\data');
      expect(c.phase, ServerPhase.running);
      expect(c.error, isNull);
      c.dispose();
    });

    test('an already running server is adopted without running anything', () async {
      final calls = <List<String>>[];
      final c = makeStarting(FakeAdminApi(), calls);
      await c.start();
      expect(calls, isEmpty);
      expect(c.phase, ServerPhase.running);
      c.dispose();
    });

    test('a failed start is explained in plain words (port in use)', () async {
      final calls = <List<String>>[];
      final c = makeStarting(FakeAdminApi(up: false), calls, exit: 1, comesUp: false);
      await c.start();
      expect(c.phase, ServerPhase.stopped);
      expect(c.error, contains('port 8028'));
      c.dispose();
    });

    test('stop never kills a process: it only asks the server to shut down', () async {
      final api = FakeAdminApi();
      final calls = <List<String>>[];
      final c = makeStarting(api, calls);
      await c.poll();
      await c.stop();
      expect(api.shutdownCalls, 1);
      expect(calls, isEmpty);
      expect(c.phase, ServerPhase.stopped);
      c.dispose();
    });
  });

  group('closing the window (ADDENDUM S1)', () {
    test('the notice appears only the first time, and only while the server runs', () async {
      final prefs = MemoryPrefs();
      final c = ServerController(
        api: FakeAdminApi(),
        paths: const RepoPaths(r'C:\GymBuddy'),
        prefs: prefs,
        cliRunner: (e, a, w, v) => throw StateError('no'),
      );
      expect(await c.takeExitNotice(), isNull, reason: 'phase unknown: nothing to say');
      await c.poll();
      expect(await c.takeExitNotice(), exitNoticeText);
      expect(await c.takeExitNotice(), isNull);
      expect(prefs.data['exit_notice_seen'], isTrue);
      c.dispose();
    });

    test('a stopped server needs no notice and does not use up the first time', () async {
      final prefs = MemoryPrefs();
      final c = ServerController(
        api: FakeAdminApi(up: false),
        paths: const RepoPaths(r'C:\GymBuddy'),
        prefs: prefs,
        cliRunner: (e, a, w, v) => throw StateError('no'),
      );
      await c.poll();
      expect(await c.takeExitNotice(), isNull);
      expect(prefs.data, isEmpty);
      c.dispose();
    });
  });

  group('start with Windows (ADDENDUM S1)', () {
    test('status, on and off go through `gymbuddy_cli.py autostart`', () async {
      final calls = <List<String>>[];
      var on = false;
      final c = ServerController(
        api: FakeAdminApi(),
        paths: const RepoPaths(r'C:\GymBuddy'),
        fileExists: (p) => true,
        prefs: MemoryPrefs(),
        cliRunner: (exe, args, cwd, env) async {
          calls.add(args.sublist(1));
          if (args.last == 'on') on = true;
          if (args.last == 'off') on = false;
          return ProcessResult(1, 0, 'Start with Windows: ${on ? 'ON' : 'OFF'} (task)', '');
        },
      );
      await c.refreshAutostart();
      expect(c.autostartOn, isFalse);
      expect(await c.setAutostart(true), contains('sign in'));
      expect(c.autostartOn, isTrue);
      await c.setAutostart(false);
      expect(c.autostartOn, isFalse);
      expect(calls, [
        ['autostart', 'status'],
        ['autostart', 'on'],
        ['autostart', 'status'],
        ['autostart', 'off'],
        ['autostart', 'status'],
      ]);
      c.dispose();
    });

    test('a failure is reported in plain words and the switch state stays unknown', () async {
      final c = ServerController(
        api: FakeAdminApi(),
        paths: const RepoPaths(r'C:\GymBuddy'),
        fileExists: (p) => true,
        prefs: MemoryPrefs(),
        cliRunner: (e, a, w, v) async => ProcessResult(1, 1, '', 'error: access denied'),
      );
      expect(await c.setAutostart(true), contains('access denied'));
      expect(c.autostartOn, isNull);
      c.dispose();
    });
  });
}

class MemoryPrefs implements PrefsStore {
  final Map<String, dynamic> data = {};
  @override
  Future<Map<String, dynamic>> read() async => Map.of(data);
  @override
  Future<void> write(Map<String, dynamic> values) async {
    data
      ..clear()
      ..addAll(values);
  }
}

class _ThrowingApi extends FakeAdminApi {
  @override
  Future<ServerStatus> status() async => throw const FormatException('garbage');
}
