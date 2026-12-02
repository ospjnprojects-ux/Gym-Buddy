// Opt-in live smoke test against the REAL server code on a spare port with a throwaway data dir.
// Run:  $env:GYMBUDDY_LIVE_SMOKE='1'; $env:GYMBUDDY_PORT='8765'; $env:GYMBUDDY_DATA='<temp dir>'; flutter test test/live_smoke_test.dart
// Skipped unless all three are set; refuses to run on port 8000 or without a separate data dir.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:gymbuddy_server_gui/api.dart';
import 'package:gymbuddy_server_gui/controller.dart';

void main() {
  final env = Platform.environment;
  final port = int.tryParse(env['GYMBUDDY_PORT'] ?? '') ?? 8000;
  final data = env['GYMBUDDY_DATA'] ?? '';
  final skip = env['GYMBUDDY_LIVE_SMOKE'] != '1' || port == 8000 || data.isEmpty
      ? 'live smoke test is opt-in (needs GYMBUDDY_LIVE_SMOKE=1, a non-8000 GYMBUDDY_PORT and GYMBUDDY_DATA)'
      : null;

  test(
    'start -> poll every tab -> stop on a spare port',
    () async {
      final root = RepoPaths.findRoot(env: env, startDirs: [Directory.current.path])!;
      final paths = RepoPaths(root, dataDir: data);
      final api = HttpAdminApi(baseUrl: 'http://127.0.0.1:$port', tokenFile: paths.adminTokenFile);
      final c = ServerController(api: api, paths: paths, port: port);
      expect(await api.health(), isFalse, reason: 'port $port must be free before the test');
      try {
        await c.start();
        expect(c.error, isNull);
        expect(c.phase, ServerPhase.running);
        expect(c.status?.port, port);
        for (final tab in [1, 2, 3, 0]) {
          c.activeTab = tab;
          await c.poll();
          expect(c.error, isNull, reason: 'tab $tab');
        }
        expect(c.logs, isNotEmpty);
        final before = c.mcp!;
        await c.updateMcp(before.copyWith(writesEnabled: !before.writesEnabled));
        expect(c.mcp!.writesEnabled, !before.writesEnabled);
        expect(await c.backup(), contains('Backup saved'));
        // ignore: avoid_print
        print(
          'status: v${c.status?.version} lan=${c.status?.lanUrl} users=${c.users.length} '
          'tools=${c.mcp?.tools.length} logs=${c.logs.length}',
        );
        await c.stop();
        expect(c.phase, ServerPhase.stopped);
        expect(await api.health(), isFalse);
      } finally {
        if (await api.health()) await c.stop();
        c.dispose();
      }
    },
    skip: skip,
    timeout: const Timeout(Duration(minutes: 2)),
  );
}
