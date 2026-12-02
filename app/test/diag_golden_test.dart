// Golden images of ADDENDUM D2-A: Settings > Diagnostics (list, detail with
// the exact text) and the 'Ask each time' prompt, light + dark, real fonts.
// Regenerate: flutter test --update-goldens test/diag_golden_test.dart
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gymbuddy/diagnostics/breadcrumbs.dart';
import 'package:gymbuddy/diagnostics/diag_prompt.dart';
import 'package:gymbuddy/diagnostics/diag_report.dart';
import 'package:gymbuddy/diagnostics/diag_screen.dart';
import 'package:gymbuddy/diagnostics/diagnostics.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'food_ui_fakes.dart' show shotKey, uiApp;
import 'today_golden_test.dart' show loadRealFonts;

DiagReport sample(String type, String screen, int minute, {String kind = kindError, String message = 'Bad state: No element'}) =>
    DiagReport.build(
      clientId: '00000000-0000-4000-8000-0000000000${minute.toString().padLeft(2, '0')}',
      kind: kind,
      errorType: type,
      message: message,
      stack:
          '#0      ListBase.first (dart:collection/list.dart:56:5)\n'
          '#1      DietScreen._load (package:gymbuddy/diet_screen.dart:212:31)\n'
          '#2      _rootRunUnary (dart:async/zone.dart:1538:47)',
      screen: screen,
      breadcrumbs: [
        Crumb(DateTime.utc(2026, 11, 7, 9, 0), 'route', 'push HomeShell'),
        Crumb(DateTime.utc(2026, 11, 7, 9, 1), 'route', 'push DietScreen'),
        Crumb(DateTime.utc(2026, 11, 7, 9, 2), 'action', 'sync'),
      ],
      occurredAt: DateTime.utc(2026, 11, 7, 9, minute),
      appVersion: '0.16.0',
      build: 42,
      android: '16',
      deviceModel: 'SM-X000',
      freeMb: 350,
      totalMb: 7600,
    );

void _size(WidgetTester t, {double h = 780}) {
  t.view.physicalSize = Size(360, h) * 2;
  t.view.devicePixelRatio = 2;
  addTearDown(t.view.reset);
}

String _n(String name, Brightness b) => b == Brightness.dark ? '${name}_dark' : name;
Future<void> _match(String name) => expectLater(find.byKey(shotKey), matchesGoldenFile('goldens/diag_$name.png'));

void _fill() {
  final a = Diagnostics.store.add(sample('StateError', 'DietScreen', 2));
  a.repeats = 2;
  final b = Diagnostics.store.add(sample('IllegalStateException', 'native', 10, kind: kindCrash));
  final c = Diagnostics.store.add(sample('Manual', 'DiagnosticsScreen', 20, kind: kindManual, message: 'Manual report'));
  final d = Diagnostics.store.add(sample('SocketException', 'SettingsScreen', 30, message: 'Connection refused <addr>'));
  Diagnostics.store.setState([b.clientId], DiagState.sent);
  Diagnostics.store.setState([c.clientId], DiagState.queued);
  Diagnostics.store.setState([d.clientId], DiagState.rejected);
}

void main() {
  setUpAll(() async {
    await loadRealFonts();
    const consolas = r'C:\Windows\Fonts\consola.ttf';
    if (File(consolas).existsSync()) {
      final bytes = File(consolas).readAsBytesSync();
      await (FontLoader('monospace')..addFont(Future.value(ByteData.view(Uint8List.fromList(bytes).buffer)))).load();
    }
  });
  setUp(() => SharedPreferences.setMockInitialValues({}));

  for (final b in Brightness.values) {
    testWidgets('diagnostics list (${b.name})', (t) async {
      _size(t);
      _fill();
      await t.pumpWidget(uiApp(const DiagnosticsScreen(), brightness: b));
      await t.pumpAndSettle();
      await _match(_n('list', b));
    });

    testWidgets('report detail (${b.name})', (t) async {
      _size(t, h: 1100);
      await t.pumpWidget(uiApp(DiagReportScreen(report: sample('StateError', 'DietScreen', 2)), brightness: b));
      await t.pumpAndSettle();
      await _match(_n('detail', b));
    });

    testWidgets('ask prompt (${b.name})', (t) async {
      _size(t);
      final r = sample('StateError', 'DietScreen', 2);
      await t.pumpWidget(
        uiApp(
          Builder(
            builder: (c) => Scaffold(
              body: Center(
                child: TextButton(onPressed: () => showReportPrompt(c, r), child: const Text('open')),
              ),
            ),
          ),
          brightness: b,
        ),
      );
      await t.tap(find.text('open'));
      await t.pumpAndSettle();
      await _match(_n('prompt', b));
    });
  }

  testWidgets('empty list', (t) async {
    _size(t, h: 640);
    await t.pumpWidget(uiApp(const DiagnosticsScreen()));
    await t.pumpAndSettle();
    await _match('empty');
  });
}
