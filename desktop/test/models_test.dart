import 'package:flutter_test/flutter_test.dart';
import 'package:gymbuddy_server_gui/api.dart';
import 'package:gymbuddy_server_gui/controller.dart';

void main() {
  test('ServerStatus parses the contract shape', () {
    final s = ServerStatus.fromJson({
      'running': true,
      'version': '0.3.0',
      'uptime_s': 42,
      'port': 8000,
      'lan_url': 'http://192.168.1.5:8000',
      'devices_connected': 2,
      'mcp': {
        'enabled': true,
        'tools': {'list_users': true, 'add_note': false},
        'writes_enabled': false,
      },
      'apk': {'published': true, 'version': '0.3.1', 'build': 4},
    });
    expect(s.devicesConnected, 2);
    expect(s.lanUrl, 'http://192.168.1.5:8000');
    expect(s.mcp.enabled, isTrue);
    expect(s.mcp.tools['add_note'], isFalse);
    expect(s.apkBuild, 4);
  });

  test('models tolerate missing / odd fields', () {
    expect(ServerStatus.fromJson(null).port, 8000);
    final c = ClientInfo.fromJson({'id': 'x', 'username': null, 'requests': '3'});
    expect(c.kind, 'other');
    expect(c.activity, 'idle');
    expect(c.requests, 3);
    final u = UserInfo.fromJson({'id': 7, 'username': 'sri', 'disabled': 1, 'sessions': 5});
    expect(u.id, '7');
    expect(u.disabled, isTrue);
    expect(McpCall.fromJson({'tool': 'list_users'}).ok, isTrue);
  });

  test('McpConfig round-trips', () {
    const c = McpConfig(enabled: true, writesEnabled: true, tools: {'a': true});
    final back = McpConfig.fromJson(c.toJson());
    expect(back.writesEnabled, isTrue);
    expect(back.tools, {'a': true});
  });

  test('timeAgo is plain language', () {
    final now = DateTime.utc(2026, 10, 5, 12);
    expect(timeAgo('2026-10-05T11:59:58Z', now: now), 'just now');
    expect(timeAgo('2026-10-05T11:59:30Z', now: now), '30s ago');
    expect(timeAgo('2026-10-05T11:50:00Z', now: now), '10 min ago');
    expect(timeAgo('', now: now), 'never');
  });

  group('findRoot', () {
    final files = {r'C:\Repo\GymBuddy\server\main.py'};
    bool ex(String p) => files.contains(p);
    test('walks up from the exe folder', () {
      expect(
        RepoPaths.findRoot(
          env: {},
          startDirs: [r'C:\Repo\GymBuddy\desktop\build\windows\x64\runner\Debug'],
          exists: ex,
        ),
        r'C:\Repo\GymBuddy',
      );
    });
    test('GYMBUDDY_ROOT wins when valid', () {
      expect(
        RepoPaths.findRoot(env: {'GYMBUDDY_ROOT': r'C:\Repo\GymBuddy\'}, startDirs: [r'C:\Other'], exists: ex),
        r'C:\Repo\GymBuddy',
      );
    });
    test('null when not found', () {
      expect(RepoPaths.findRoot(env: {}, startDirs: [r'C:\Other\x'], exists: ex), isNull);
    });
  });

  test('Claude config snippets point at the venv python and MCP script', () {
    const p = RepoPaths(r'C:\Repo\GymBuddy');
    expect(p.claudeDesktopConfig(), contains(r'server\\.venv\\Scripts\\python.exe'));
    expect(p.claudeDesktopConfig(), contains('gymbuddy_mcp.py'));
    expect(p.claudeCodeCommand(), startsWith('claude mcp add gymbuddy -- '));
  });

  test('start failure hints', () {
    expect(explainStartFailure(['[Errno 10048] error while attempting to bind'], 8000), contains('port 8000'));
    expect(explainStartFailure(["ModuleNotFoundError: No module named 'fastapi'"], 8000), contains('setup.ps1'));
  });
}
