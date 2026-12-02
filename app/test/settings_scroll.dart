// Shared by the Settings tests (G1-A, 0.17.0): Settings is one long lazy
// list, so a row far down is not built until it is scrolled to. These
// helpers scroll to it on a normal phone-sized view instead of making the
// view taller.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

final _list = find.byKey(const ValueKey('settings-list'));

Finder settingsScrollable() => find.descendant(of: _list, matching: find.byType(Scrollable)).first;

/// Scrolls the Settings list so the row with [key] is on screen (from the
/// top, so rows above the current position are found too).
Future<void> scrollToSetting(WidgetTester t, String key, {bool fromTop = true}) async {
  final s = settingsScrollable();
  if (fromTop) {
    t.state<ScrollableState>(s).position.jumpTo(0);
    await t.pump();
  }
  await t.scrollUntilVisible(find.byKey(ValueKey(key)), 250, scrollable: s);
  await t.pump();
}

/// Top of the row [key] in list-content coordinates (independent of the
/// scroll position): compares the order of rows that are never on screen
/// together.
Future<double> settingsY(WidgetTester t, String key) async {
  await scrollToSetting(t, key);
  final pos = t.state<ScrollableState>(settingsScrollable()).position;
  return pos.pixels + t.getTopLeft(find.byKey(ValueKey(key))).dy - t.getTopLeft(_list).dy;
}

/// A phone-sized view (1080 x 2340 at 2.625 = 411 x 891 dp).
void phoneView(WidgetTester t) {
  t.view.physicalSize = const Size(1080, 2340);
  t.view.devicePixelRatio = 2.625;
  addTearDown(t.view.reset);
}
