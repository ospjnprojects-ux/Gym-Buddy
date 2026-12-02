// Golden images of 0.13.3 (ADDENDUM R2): the in-app look-alike of the
// colourful motivation notification for every theme (light and dark shade)
// and the top of Reminders > Motivation. Real fonts (+ the Windows colour
// emoji font when present). Regenerate:
//   flutter test --update-goldens test/v133_golden_test.dart
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gymbuddy/reminders/motivation.dart';
import 'package:gymbuddy/reminders/reminder_scheduler.dart';
import 'package:gymbuddy/reminders_ui/motivation_screen.dart';
import 'package:gymbuddy/reminders_ui/nudge_card.dart';
import 'package:gymbuddy/reminders_ui/reminder_hub.dart';

import 'reminder_fakes.dart';
import 'today_fakes.dart' show goldenTheme;
import 'today_golden_test.dart' show loadRealFonts;

const _shot = ValueKey('shot');
final _bank = MessageBank.parse(File('assets/reminders/messages.json').readAsStringSync());

Future<void> _emoji() async {
  const f = r'C:\Windows\Fonts\seguiemj.ttf';
  if (!File(f).existsSync()) return;
  final bytes = File(f).readAsBytesSync();
  await (FontLoader('Segoe UI Emoji')..addFont(Future.value(ByteData.view(bytes.buffer)))).load();
}

Widget _app(Widget home, Brightness b) => RepaintBoundary(
  key: _shot,
  child: MaterialApp(
    debugShowCheckedModeBanner: false,
    theme: goldenTheme(Brightness.light),
    darkTheme: goldenTheme(Brightness.dark),
    themeMode: b == Brightness.dark ? ThemeMode.dark : ThemeMode.light,
    home: home,
  ),
);

/// One representative message per theme (with a gem line / a classic source).
List<(NudgeTheme, MotivationMessage, String?)> _samples() {
  MotivationMessage first(bool Function(MotivationMessage) f) => _bank.messages.firstWhere(f);
  const v = {'streak': '9', 'gems': '40', 'days': '2', 'minutes': '20', 'time': '18:30'};
  final out = <(NudgeTheme, MotivationMessage, String?)>[];
  for (final t in NudgeTheme.values) {
    final m = switch (t) {
      NudgeTheme.pink => first((m) => m.category == catStreakRisk && m.theme == t),
      NudgeTheme.sunrise => first((m) => m.isClassic && m.theme == t),
      NudgeTheme.orange => first((m) => m.category == catNoWorkout && m.theme == t),
      NudgeTheme.green => first((m) => m.category == catRestDay && m.theme == t),
      NudgeTheme.brand => first((m) => m.category == catMilestone && m.theme == t),
    };
    out.add((
      t,
      MotivationMessage(
        id: m.id,
        category: m.category,
        tone: m.tone,
        title: fillPlaceholders(m.title, v),
        body: fillPlaceholders(m.body, v),
        emoji: m.emoji,
        theme: t,
        cta: m.cta,
        source: m.source,
      ),
      t == NudgeTheme.pink || t == NudgeTheme.orange ? "+10 Rubies for today's session" : null,
    ));
  }
  return out;
}

void main() {
  setUpAll(() async {
    await loadRealFonts();
    await _emoji();
  });

  for (final b in Brightness.values) {
    testWidgets('golden nudge themes ${b.name}', (t) async {
      t.view.physicalSize = const Size(400, 1060) * 2;
      t.view.devicePixelRatio = 2;
      addTearDown(t.view.reset);
      await t.pumpWidget(
        _app(
          Scaffold(
            body: ListView(
              padding: const EdgeInsets.all(12),
              children: [
                for (final (theme, m, gem) in _samples())
                  Padding(
                    padding: const EdgeInsets.only(bottom: 10),
                    child: NudgeCard(
                      theme: theme,
                      emoji: m.emoji,
                      title: m.title,
                      body: m.body,
                      gemLine: gem,
                      source: m.source,
                      buttons: m.category != catRestDay && m.category != catMilestone,
                    ),
                  ),
              ],
            ),
          ),
          b,
        ),
      );
      await t.pumpAndSettle();
      await expectLater(find.byKey(_shot), matchesGoldenFile('goldens/v133_nudge_themes${b == Brightness.dark ? '_dark' : ''}.png'));
    });

    testWidgets('golden motivation screen ${b.name}', (t) async {
      t.view.physicalSize = const Size(400, 860) * 2;
      t.view.devicePixelRatio = 2;
      addTearDown(t.view.reset);
      final now = DateTime(2026, 10, 8, 12);
      final h = ReminderHub.memory(
        source: MemoryReminderDataSource(workoutList: [doneAt(DateTime(2026, 10, 6, 18)), doneAt(DateTime(2026, 10, 7, 18))]),
        clock: () => now,
        bank: _bank,
        gems: 40,
      );
      await t.pumpWidget(_app(MotivationScreen(hub: h, previewSalt: 7), b));
      await t.pumpAndSettle();
      await expectLater(find.byKey(_shot), matchesGoldenFile('goldens/v133_motivation${b == Brightness.dark ? '_dark' : ''}.png'));
    });
  }
}
