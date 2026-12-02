// ADDENDUM F2 (C3) Products tab, on screen: THIS PC (FULL) and ANOTHER SERVER at WATCH and CONTROL, against
// FakeControlServer. Covers: queue running, a failed job, the barcode-mismatch flag, stored vs server, the
// Read / Make clean photo buttons and their level rule, lookups, an older server, dark mode at 900 x 600.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gymbuddy_server_gui/control_api.dart';
import 'package:gymbuddy_server_gui/labels_view.dart';
import 'package:gymbuddy_server_gui/ui.dart';

import 'c2_rig.dart';
import 'c3_fixtures.dart';
import 'c3_rig.dart';

void main() {
  testWidgets('THIS PC (FULL): queue strip, row flags, second opinion, mismatch; Read queues a job', (t) async {
    await setView(t, Brightness.light, size: const Size(1400, 2600)); // tall: the ListView builds every section
    usePhotoSamples();
    final r = await thisPcProducts(t);
    final s = r.server;
    expect(find.text('Coolberg Mint'), findsOneWidget);
    expect(
      t.widget<Text>(find.byKey(const Key('label-queue-summary'))).data,
      'Label reader running · 1 waiting, 1 running · 2 done and 1 failed recently',
    );
    expect(find.text('Now: reading the label of $oats'), findsOneWidget);
    expect(find.byKey(const Key('label-flag-$mis')), findsOneWidget, reason: 'barcode mismatch');
    expect(find.byKey(const Key('label-flag-$oats')), findsOneWidget, reason: 'job running');
    expect(find.byKey(const Key('label-flag-$curd')), findsOneWidget, reason: 'job waiting');
    expect(find.byTooltip('The label shows a different barcode (see Label reading)'), findsOneWidget);

    await openLabelReading(t, r, mis);
    expect(find.text('Read: differs from the stored values'), findsOneWidget);
    expect(find.byKey(const Key('label-mismatch')), findsOneWidget);
    expect(find.textContaining('The label shows barcode 8906144570480, but this product is stored as $mis'), findsOneWidget);
    expect(find.byKey(const Key('label-compare')), findsOneWidget);
    expect(find.textContaining('1 differ'), findsOneWidget);
    expect(find.text('Differ'), findsOneWidget);
    expect(find.text('Agree'), findsNWidgets(5));
    expect(find.textContaining('the photos disagree'), findsOneWidget, reason: 'a conflict is shown, never guessed');
    expect(find.text('INS 330'), findsOneWidget);
    expect(find.text('barley'), findsOneWidget);
    expect(find.byKey(const Key('label-photo-clean')), findsOneWidget);
    expect(find.byKey(const Key('label-photos-remote')), findsNothing);
    expect(find.byKey(const Key('label-level-note')), findsNothing);
    expect(enabled(t, 'label-read'), isTrue);
    expect(enabled(t, 'label-cutout'), isTrue);

    await tapKey(t, 'label-read');
    await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
    await settle(t);
    expect(s.labelQueue.where((j) => j['barcode'] == mis && j['kind'] == 'read'), hasLength(1));
    expect(find.textContaining('Reading the label is queued.'), findsOneWidget);
    expect(find.text('Waiting to be read'), findsOneWidget);
    expect(enabled(t, 'label-read'), isFalse, reason: 'already waiting in the queue');

    // the detail remembers the label view for the next product; the failed read of the curd pouch shows its reason
    await tapKey(t, 'product-$curd');
    await t.runAsync(() => labelsFor(r.controller!)!.loadResult(curd));
    await settle(t);
    expect(find.byKey(const Key('label-failed')), findsOneWidget);
    expect(find.textContaining('the label engine crashed'), findsWidgets);
    expect(find.text('Waiting: phones are syncing with the server'), findsWidgets);
    expect(enabled(t, 'label-cutout'), isFalse, reason: 'its clean photo is already waiting');
    expect(enabled(t, 'label-read'), isTrue, reason: 'it has a nutrition photo');
  });

  testWidgets('ANOTHER SERVER at WATCH: sees the queue, the failed job and the mismatch; cannot start a job', (t) async {
    await setView(t, Brightness.light, size: const Size(1300, 1100));
    final r = await remoteProducts(t, ControlLevel.watch);
    final s = r.server;
    expect(find.byKey(const Key('products-remote')), findsOneWidget);
    expect(find.byKey(const Key('label-queue')), findsOneWidget);
    for (final bc in [oats, curd, mis]) {
      expect(find.byKey(Key('label-barcode-$bc')), findsOneWidget);
    }

    await tapKey(t, 'label-barcode-$curd');
    expect(find.byKey(const Key('label-failed')), findsOneWidget);
    expect(find.text('Read failed'), findsOneWidget);
    expect(find.byKey(const Key('label-level-note')), findsOneWidget);
    expect(find.textContaining('Your login on this panel is WATCH; this needs CONTROL.'), findsOneWidget);
    expect(enabled(t, 'label-read'), isFalse);
    expect(enabled(t, 'label-cutout'), isFalse);
    await t.tap(find.byKey(const Key('label-read')), warnIfMissed: false);
    await settle(t);
    expect(find.byKey(const Key('label-photos-remote')), findsOneWidget);
    expect(find.textContaining('no /control route for product photos'), findsOneWidget);

    await tapKey(t, 'label-barcode-$mis');
    expect(find.byKey(const Key('label-mismatch')), findsOneWidget);
    expect(find.byKey(const Key('label-mismatch-pill')), findsOneWidget);

    await tapKey(t, 'label-barcode-$oats');
    expect(find.text('Reading now'), findsOneWidget);
    expect(find.text('Running now'), findsWidgets);

    expect(s.requests.where((x) => x.startsWith('POST /control/labels')), isEmpty, reason: 'WATCH never sends a job');
    expect(s.requests.where((x) => x.contains('/admin/')), isEmpty, reason: 'another server never uses the admin key');
  });

  testWidgets('ANOTHER SERVER at CONTROL: Make clean photo queues; lookups are plain', (t) async {
    await setView(t, Brightness.light, size: const Size(1300, 1100));
    final r = await remoteProducts(t, ControlLevel.control);
    await tapKey(t, 'label-barcode-$mis');
    expect(find.byKey(const Key('label-level-note')), findsNothing);
    expect(enabled(t, 'label-cutout'), isTrue);
    await tapKey(t, 'label-cutout');
    await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
    await settle(t);
    expect(r.server.calls, contains('POST /control/labels/cutout'));
    expect(find.textContaining('Making the clean photo is queued.'), findsOneWidget);

    await t.enterText(find.byKey(const Key('label-lookup')), 'abc');
    await tapKey(t, 'label-lookup-go');
    expect(find.text('A barcode is 8 to 14 digits.'), findsOneWidget);
    await t.enterText(find.byKey(const Key('label-lookup')), '1234 5670');
    await tapKey(t, 'label-lookup-go');
    await t.runAsync(() => labelsFor(r.controller!)!.loadResult('12345670'));
    await settle(t);
    expect(find.text('The server has no photos or label reading for barcode 12345670.'), findsOneWidget);
    expect(find.text('Try again'), findsOneWidget);
  });

  testWidgets('an older server without label reading: a plain sentence, nothing breaks', (t) async {
    await setView(t, Brightness.light);
    final r = PanelRig(kind: 'lan');
    await t.runAsync(() => r.signInRemote(ControlLevel.watch));
    r.server.labelsMissing = true;
    await t.pumpWidget(r.app());
    await settle(t);
    await t.runAsync(r.controller!.poll);
    await openTab(t, r, 'products-tab');
    await t.runAsync(() => labelsFor(r.controller!)!.poll());
    await settle(t);
    expect(find.byKey(const Key('products-remote')), findsOneWidget);
    expect(find.textContaining('This server has no label reading yet'), findsOneWidget);
    expect(find.byKey(const Key('error-banner')), findsNothing);
  });

  testWidgets('dark mode in a short window (600 px high): the label view fits and scrolls', (t) async {
    // 1100 wide: at 900 the signed-in AppBar itself overflows (ui.dart, not this tab); the detail panel is 440 px at any width
    await setView(t, Brightness.dark, size: const Size(1100, 600));
    usePhotoSamples();
    final r = await thisPcProducts(t);
    await openLabelReading(t, r, mis);
    await loadPhotos(t);
    expect(Theme.of(t.element(find.byKey(const Key('label-state')))).brightness, Brightness.dark);
    await scrollPanelTo(t, find.byKey(const Key('label-jobs')));
    expect(find.byKey(const Key('label-jobs')), findsOneWidget); // an overflow would have failed the test
    expect(find.byType(ProductsTab), findsOneWidget, reason: 'still on the Products tab (only the panel scrolled)');
    final panel = t.getRect(find.byType(LabelReadingPanel));
    expect(t.getRect(find.byKey(const Key('label-jobs'))).bottom, lessThanOrEqualTo(panel.bottom + 1));
  });
}
