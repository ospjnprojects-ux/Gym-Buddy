// Goldens of the ADDENDUM F2 Products tab (label reading), light + dark, with REAL fonts and generated photos.
// Regenerate (one flutter process at a time):
//   powershell -File scripts\with-flutter-lock.ps1 -WorkDir desktop flutter test test\c3_golden_test.dart --update-goldens
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gymbuddy_server_gui/control_api.dart';

import 'c2_rig.dart';
import 'c3_fixtures.dart';
import 'c3_rig.dart';

Future<void> _snap(WidgetTester t, String name, Brightness b) async {
  await t.pump(const Duration(milliseconds: 300));
  await expectLater(find.byKey(shotKey), matchesGoldenFile('goldens/c3_$name${b == Brightness.dark ? '_dark' : ''}.png'));
}

void main() {
  setUpAll(loadRealFonts);

  for (final b in Brightness.values) {
    // THIS PC (FULL): the table with label flags, the queue strip (one running, one waiting), and the label
    // reading of the mis-scanned Coolberg Mint: photos, mismatch, stored vs server (carbohydrate differs).
    testWidgets('golden THIS PC label reading ${b.name}', (t) async {
      await setView(t, b, size: const Size(1400, 1500));
      usePhotoSamples();
      final r = await thisPcProducts(t);
      await openLabelReading(t, r, mis);
      await loadPhotos(t);
      await _snap(t, 'this_pc_label', b);
    });

    // THIS PC: the lower half of the same reading (what the server read, self-checks, ingredients, jobs).
    testWidgets('golden THIS PC label reading, scrolled ${b.name}', (t) async {
      await setView(t, b, size: const Size(1400, 1000));
      usePhotoSamples();
      final r = await thisPcProducts(t);
      await openLabelReading(t, r, mis);
      await loadPhotos(t);
      await scrollPanelTo(t, find.byKey(const Key('label-ingredients')));
      await loadPhotos(t);
      await _snap(t, 'this_pc_label_scrolled', b);
    });

    // ANOTHER SERVER at WATCH: barcode list from the queue, the failed curd pouch with its clean photo waiting,
    // the WATCH reason under disabled buttons, and the note that photos are only on the server's PC.
    testWidgets('golden ANOTHER SERVER at WATCH, failed job ${b.name}', (t) async {
      await setView(t, b, size: const Size(1200, 900));
      await remoteProducts(t, ControlLevel.watch);
      await tapKey(t, 'label-barcode-$curd');
      await _snap(t, 'remote_watch_failed', b);
    });
  }
}
