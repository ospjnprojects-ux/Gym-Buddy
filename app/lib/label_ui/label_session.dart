/// Reads label photos on the phone and opens the review (ADDENDUM F2):
/// ML Kit text recognition -> label_read parsers (one photo, or two merged)
/// -> printed-barcode check -> the review screen -> the user's confirmed
/// values (stored on this phone by [LabelStore]).
library;

import 'package:flutter/material.dart';

import '../diagnostics/label_corrections.dart' show recordLabelCorrection;
import '../food_model.dart';
import '../label_read/label_read.dart';
import '../native/native_label.dart';
import '../product_store.dart';
import 'barcode_check.dart';
import 'label_review.dart';
import 'label_store.dart';
import 'label_values.dart';
import 'net_quantity.dart';

/// Result of reading one or two photos (before the user saw it).
class LabelRead {
  LabelRead({required this.draft, required this.photos, required this.names});
  final LabelDraft draft;
  final List<ReviewPhoto> photos;
  final List<String> names;
}

/// Runs the recogniser on [photoNames] (files in the products dir; one or
/// two), parses and merges. Never throws: a failing photo is skipped; null
/// when nothing could be recognised at all.
Future<LabelRead?> readLabelPhotos(
  List<String> photoNames, {
  required String barcode,
  OffProduct? product,
}) async {
  final photos = <ReviewPhoto>[];
  final readings = <LabelReading>[];
  final names = <String>[];
  for (final name in photoNames.toSet().take(2)) {
    try {
      final file = await ProductStore.file(name);
      if (!file.existsSync()) continue;
      final ocr = await NativeLabel.current.recognize(file.path);
      if (ocr.isEmpty) continue;
      photos.add(ReviewPhoto(file: file, ocr: ocr));
      readings.add(readLabel(ocr.boxes));
      names.add(name);
    } catch (_) {}
  }
  if (readings.isEmpty) return null;
  final reading = readings.length == 1 ? readings.first : mergeReadings(readings[0], readings[1]);
  final lines = [
    ...reading.lines,
    for (final ph in photos) ...ph.ocr.boxes.map((b) => b.text),
  ];
  // G1-B: the pack's net quantity ("Net Qty 200 g"), from the first photo that prints it.
  NetQuantity? net;
  for (final ph in photos) {
    net ??= netQuantityFromBoxes(ph.ocr.boxes);
  }
  final draft = draftFrom(reading, product: product, mismatch: barcodeMismatch(barcode, lines), net: net);
  await LabelStore.saveReading(barcode, draft, photos: names);
  return LabelRead(draft: draft, photos: photos, names: names);
}

/// What the guided capture does with the user's answer.
enum ReadOutcome { confirmed, skipped, nothingRead }

/// Reads, shows the review and stores the confirmation. [onConfirmed] gets
/// the user's values (apply them to the product there).
Future<(ReadOutcome, LabelRead?)> readAndReview(
  BuildContext context,
  List<String> photoNames, {
  required String barcode,
  OffProduct? product,
  required void Function(LabelConfirmation c, LabelRead read) onConfirmed,
}) async {
  final read = await readLabelPhotos(photoNames, barcode: barcode, product: product);
  if (read == null || read.draft.isEmpty) {
    return (ReadOutcome.nothingRead, read);
  }
  if (!context.mounted) return (ReadOutcome.skipped, read);
  final c = await showLabelReview(context, draft: read.draft, photos: read.photos, scannedBarcode: barcode);
  if (c == null) return (ReadOutcome.skipped, read);
  final finalBarcode = c.barcodeChoice ?? barcode;
  if (finalBarcode != barcode) {
    await LabelStore.saveReading(finalBarcode, read.draft, photos: read.names);
  }
  await LabelStore.saveConfirmation(
    finalBarcode,
    c,
    scanned: barcode,
    printed: read.draft.printedMismatch,
  );
  // 0.16.0 (D2-B): read-vs-confirmed record for the server, only with
  // product-sharing consent; queued in the background, never waits.
  recordLabelCorrection(
    barcode: finalBarcode,
    draft: read.draft,
    photos: [for (final (i, ph) in read.photos.indexed) (read.names[i], ph.ocr)],
    confirmation: c,
    engine: labelEngine,
  );
  onConfirmed(c, read);
  return (ReadOutcome.confirmed, read);
}
