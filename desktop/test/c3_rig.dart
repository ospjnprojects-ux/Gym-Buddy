// ADDENDUM F2 (C3) widget-test helpers: the real signed-in panel (c2_rig.dart) with the label data of
// c3_fixtures.dart, the Products tab open, and generated photos instead of network images.
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gymbuddy_server_gui/control_api.dart';
import 'package:gymbuddy_server_gui/labels_view.dart';

import 'c2_rig.dart';
import 'c3_fixtures.dart';

/// Photos come from memory (tests have no network); restored after the test.
void usePhotoSamples() {
  final old = panelImageProvider;
  panelImageProvider = sampleImageProvider;
  addTearDown(() => panelImageProvider = old);
}

/// THIS PC signed in as owner (FULL) with the three products; the Products tab open.
Future<PanelRig> thisPcProducts(WidgetTester t) async {
  final r = PanelRig();
  await t.runAsync(r.signInThisPc);
  seedLabels(r.server);
  await t.pumpWidget(r.app());
  await settle(t);
  await t.runAsync(r.controller!.poll);
  await openTab(t, r, 'products-tab');
  await t.runAsync(() => labelsFor(r.controller!)!.poll());
  await settle(t);
  return r;
}

/// ANOTHER SERVER signed in at [level], label data only (no product list over /control); Products tab open.
Future<PanelRig> remoteProducts(WidgetTester t, ControlLevel level, {bool seed = true}) async {
  final r = PanelRig(kind: 'lan');
  await t.runAsync(() => r.signInRemote(level));
  if (seed) seedLabels(r.server, withProducts: false);
  await t.pumpWidget(r.app());
  await settle(t);
  await t.runAsync(r.controller!.poll);
  await openTab(t, r, 'products-tab');
  await t.runAsync(() => labelsFor(r.controller!)!.poll());
  await settle(t);
  return r;
}

/// Scrolls only the nearest VERTICAL list to [f]. (WidgetTester.ensureVisible also scrolls every ancestor,
/// including the tab pages: a target on the right half would slide the panel to the next tab.)
Future<void> showInList(WidgetTester t, Finder f) async {
  final ctx = t.element(f);
  final s = Scrollable.maybeOf(ctx);
  if (s != null && s.position.axis == Axis.vertical) {
    unawaited(s.position.ensureVisible(ctx.findRenderObject()!, alignment: 0.2));
  }
  await t.pump();
}

/// Scrolls the label reading panel down (vertical drags only) until [target] is built and shown.
Future<void> scrollPanelTo(WidgetTester t, Finder target) async {
  final list = find.descendant(of: find.byType(LabelReadingPanel), matching: find.byType(Scrollable)).first;
  for (var i = 0; i < 30 && target.evaluate().isEmpty; i++) {
    await t.drag(list, const Offset(0, -250));
    await t.pump();
  }
  await showInList(t, target);
  await settle(t);
}

Future<void> tapKey(WidgetTester t, String key) async {
  final f = find.byKey(Key(key));
  await showInList(t, f);
  await t.tap(f);
  await settle(t);
}

/// Opens the label reading of [barcode] on THIS PC (select the row, then "Label reading").
Future<void> openLabelReading(WidgetTester t, PanelRig r, String barcode) async {
  await tapKey(t, 'product-$barcode');
  await t.runAsync(() => r.controller!.loadSelectedProduct());
  await settle(t);
  await tapKey(t, 'detail-view-label');
  await t.runAsync(() => labelsFor(r.controller!)!.loadResult(barcode));
  await settle(t);
}

/// Decodes every photo on screen (image decoding needs real async in widget tests).
Future<void> loadPhotos(WidgetTester t) async {
  await t.runAsync(() async {
    for (final e in find.byType(Image).evaluate().toList()) {
      await precacheImage((e.widget as Image).image, e);
    }
  });
  await settle(t);
}

bool enabled(WidgetTester t, String key) => t.widget<ButtonStyleButton>(find.byKey(Key(key))).onPressed != null;
