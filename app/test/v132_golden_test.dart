// Golden images of the 0.13.2 health gems (ADDENDUM G1): the header strip
// with the gem chip, the reward screen (mid-burst and end frames), the Gems
// screen and the '+5' pop, light + dark. Real fonts. Regenerate:
//   flutter test --update-goldens test/v132_golden_test.dart
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gymbuddy/gems/gem_engine.dart';
import 'package:gymbuddy/gems/gem_reward.dart';
import 'package:gymbuddy/gems/gem_store.dart';
import 'package:gymbuddy/gems/gem_widgets.dart';
import 'package:gymbuddy/gems/gems_screen.dart';
import 'package:gymbuddy/vault/status.dart';
import 'package:gymbuddy/vault_ui/vault_indicator.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'today_fakes.dart' show goldenTheme;
import 'today_golden_test.dart' show loadRealFonts;

const _shot = ValueKey('shot');

void _size(WidgetTester t, {double h = 780}) {
  t.view.physicalSize = Size(360, h) * 2;
  t.view.devicePixelRatio = 2;
  addTearDown(t.view.reset);
}

String _n(String name, Brightness b) => b == Brightness.dark ? '${name}_dark' : name;

Widget _app(Widget home, Brightness b, {bool still = true}) => RepaintBoundary(
  key: _shot,
  child: MaterialApp(
    debugShowCheckedModeBanner: false,
    theme: goldenTheme(Brightness.light),
    darkTheme: goldenTheme(Brightness.dark),
    themeMode: b == Brightness.dark ? ThemeMode.dark : ThemeMode.light,
    builder: (c, child) => MediaQuery(data: MediaQuery.of(c).copyWith(disableAnimations: still), child: child!),
    home: home,
  ),
);

Future<void> _match(WidgetTester t, String name) =>
    expectLater(find.byKey(_shot), matchesGoldenFile('goldens/gems_$name.png'));

GemEntry _e(String key, int delta, String reason, DateTime at) =>
    GemEntry(id: key, key: key, at: at, delta: delta, reason: reason, workoutId: 'a');

final _ledger = [
  _e('workout:a', 10, gemReasonWorkout, DateTime(2026, 10, 26, 19, 2)),
  _e('streak:2026-10-26', 2, gemReasonStreak, DateTime(2026, 10, 26, 19, 2)),
  _e('photo:a', 5, gemReasonPhoto, DateTime(2026, 10, 26, 19, 4)),
  _e('workout:b', 10, gemReasonWorkout, DateTime(2026, 10, 28, 18, 40)),
  _e('pr:b:1', 3, gemReasonPr, DateTime(2026, 10, 28, 18, 40)),
  _e('week:2026-10-26', 15, gemReasonWeeklyGoal, DateTime(2026, 10, 28, 18, 40)),
];

final _added = [
  _e('workout:b', 10, gemReasonWorkout, DateTime(2026, 10, 28, 18, 40)),
  _e('pr:b:1', 3, gemReasonPr, DateTime(2026, 10, 28, 18, 40)),
  _e('pr:b:2', 3, gemReasonPr, DateTime(2026, 10, 28, 18, 40)),
  _e('streak:2026-10-28', 2, gemReasonStreak, DateTime(2026, 10, 28, 18, 40)),
];

Gems _gems(List<GemEntry> l) => Gems(store: MemoryGemStore(l));

void main() {
  setUpAll(loadRealFonts);
  setUp(() => SharedPreferences.setMockInitialValues({}));

  for (final b in Brightness.values) {
    testWidgets('header strip with the gem chip (${b.name})', (tester) async {
      _size(tester, h: 170);
      final g = _gems(_ledger);
      await tester.pumpWidget(
        _app(
          Scaffold(
            body: Column(
              children: [
                for (final st in [const VaultStatus.off(), VaultStatus.idle(lastBackupAt: DateTime(2026, 10, 28, 10, 32))])
                  Builder(
                    builder: (context) => ColoredBox(
                      color: VaultTone.of(context, st.state).bg,
                      child: Row(
                        children: [
                          Expanded(child: VaultIndicator(status: st, onTap: () {}, now: () => DateTime(2026, 10, 28, 12))),
                          Padding(padding: const EdgeInsets.only(right: 8), child: GemChip(gems: g)),
                        ],
                      ),
                    ),
                  ),
                const SizedBox(height: 12),
                const Row(
                  mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                  children: [GemStone(size: 16), GemStone(size: 24), GemStone(size: 40), GemStone(size: 64)],
                ),
              ],
            ),
          ),
          b,
        ),
      );
      await tester.pumpAndSettle();
      await _match(tester, _n('chip', b));
    });

    testWidgets('Gems screen (${b.name})', (tester) async {
      _size(tester, h: 1180);
      await tester.pumpWidget(_app(GemsScreen(gems: _gems(_ledger)), b));
      await tester.pumpAndSettle();
      await _match(tester, _n('screen', b));
    });

    testWidgets('+5 pop (${b.name})', (tester) async {
      _size(tester, h: 200);
      await tester.pumpWidget(
        _app(
          const Scaffold(
            body: Column(
              mainAxisAlignment: MainAxisAlignment.spaceEvenly,
              children: [
                Center(child: GemPop(amount: 5, t: 0.12)),
                Center(child: GemPop(amount: 5, t: 0.5)),
              ],
            ),
          ),
          b,
        ),
      );
      await tester.pumpAndSettle();
      await _match(tester, _n('pop', b));
    });
  }

  testWidgets('Gems screen, first open and empty', (tester) async {
    _size(tester);
    await tester.pumpWidget(_app(GemsScreen(gems: _gems(const [])), Brightness.light));
    await tester.pumpAndSettle();
    await _match(tester, 'screen_empty');
  });

  for (final (name, ms) in [('mid', 900), ('fly', 1700), ('end', 2700)]) {
    testWidgets('reward screen $name frame', (tester) async {
      _size(tester);
      await tester.pumpWidget(
        _app(GemRewardScreen(added: _added, balanceBefore: 45, balanceAfter: 63), Brightness.light, still: false),
      );
      for (var t = 0; t < ms; t += 100) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      await _match(tester, 'reward_$name');
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 4));
    });
  }

  testWidgets('reward screen, dark theme end frame (same gradient)', (tester) async {
    _size(tester);
    await tester.pumpWidget(_app(GemRewardScreen(added: _added, balanceBefore: 45, balanceAfter: 63), Brightness.dark));
    await tester.pump();
    await _match(tester, 'reward_end_dark');
  });
}
