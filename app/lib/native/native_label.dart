/// Label camera flow bridge ('gymbuddy/label', ADDENDUM F2 / F1.3): on-device
/// text recognition (ML Kit, bundled Latin model, offline) and the product
/// cut-out (ML Kit subject segmentation through Google Play services: an
/// OPTIONAL model the phone downloads; never required). Kotlin side:
/// android/app/src/main/kotlin/com/gymbuddy/gymbuddy/LabelChannel.kt.
library;

import 'dart:math' as math;

import 'package:flutter/services.dart';

import '../label_read/ocr_box.dart';
import 'native_common.dart';

/// Text recognised on one photo, in the coordinates of the UPRIGHT photo
/// ([width] x [height] pixels as the native side decoded it).
class OcrResult {
  const OcrResult({required this.width, required this.height, required this.boxes});

  static const empty = OcrResult(width: 0, height: 0, boxes: []);

  final int width, height;
  final List<OcrBox> boxes;

  bool get isEmpty => boxes.isEmpty;

  /// Channel answer -> result; malformed lines are skipped, never thrown.
  factory OcrResult.fromChannel(Object? raw) {
    if (raw is! Map) return empty;
    final lines = <OcrBox>[];
    final items = raw['lines'];
    for (final l in items is List ? items : const []) {
      if (l is! Map) continue;
      final text = l['text'];
      final pts = l['points'];
      if (text is! String || text.trim().isEmpty || pts is! List || pts.length != 8) continue;
      if (pts.any((v) => v is! num)) continue;
      final c = l['confidence'];
      lines.add(
        OcrBox.fromPoints(
          id: lines.length,
          text: text,
          points: [for (var i = 0; i < 8; i += 2) math.Point(pts[i] as num, pts[i + 1] as num)],
          confidence: c is num && c > 0 ? c.toDouble().clamp(0.0, 1.0) : null,
        ),
      );
    }
    return OcrResult(width: asInt(raw['width']) ?? 0, height: asInt(raw['height']) ?? 0, boxes: lines);
  }
}

/// Subject-segmentation model on this phone.
enum SegmenterStatus {
  ready,

  /// Play services has not downloaded the model (yet).
  missing,

  /// No Google Play services / not Android: the cut-out cannot run here.
  unavailable;

  static SegmenterStatus parse(Object? v) => switch (v) {
    'ready' => ready,
    'missing' || 'requested' => missing,
    _ => unavailable,
  };
}

/// What a cut-out attempt gave.
enum CutoutStatus {
  ok,

  /// A mask was found but it is not a clean product (too small, the whole
  /// photo, fragmented): keep the original with a vignette, offer retry.
  poor,

  /// The model is not on the phone (yet) or no Play services.
  unavailable,
  failed;

  static CutoutStatus parse(Object? v) => switch (v) {
    'ok' => ok,
    'poor' => poor,
    'unavailable' => unavailable,
    _ => failed,
  };
}

abstract class NativeLabel {
  static NativeLabel? _current;
  static NativeLabel get current => _current ??= PlatformNativeLabel();
  static set current(NativeLabel v) => _current = v;
  static NativeLabel? get peek => _current;
  static void restore(NativeLabel? v) => _current = v;

  /// Text on the photo at [path] (an app-private file). Empty when the
  /// platform has no recogniser (desktop, tests without a fake).
  Future<OcrResult> recognize(String path);

  Future<SegmenterStatus> segmenterStatus();

  /// Asks Play services for the model: [urgent] only after the user tapped
  /// Retry; otherwise it downloads when the phone is idle. Never blocks.
  Future<SegmenterStatus> requestSegmenter({bool urgent = false});

  /// Cut-out of [src] composited (soft shadow + glow, transparent) into
  /// [dst] as WebP with alpha. [src] is never modified.
  Future<CutoutStatus> cutout(String src, String dst);
}

class PlatformNativeLabel implements NativeLabel {
  PlatformNativeLabel({MethodChannel? channel}) : _ch = channel ?? const MethodChannel('gymbuddy/label');
  final MethodChannel _ch;

  @override
  Future<OcrResult> recognize(String path) async {
    final raw = await invokeOr<Object?>(_ch, 'recognize', null, {'path': path});
    return OcrResult.fromChannel(raw);
  }

  @override
  Future<SegmenterStatus> segmenterStatus() async {
    try {
      return SegmenterStatus.parse(await invokeOr<Object?>(_ch, 'segmenterStatus', null));
    } on PlatformException {
      return SegmenterStatus.unavailable;
    }
  }

  @override
  Future<SegmenterStatus> requestSegmenter({bool urgent = false}) async {
    try {
      return SegmenterStatus.parse(await invokeOr<Object?>(_ch, 'requestSegmenter', null, {'urgent': urgent}));
    } on PlatformException {
      return SegmenterStatus.unavailable;
    }
  }

  @override
  Future<CutoutStatus> cutout(String src, String dst) async {
    try {
      final r = await invokeOr<Object?>(_ch, 'cutout', null, {'src': src, 'dst': dst});
      if (r == null) return CutoutStatus.unavailable;
      return CutoutStatus.parse(r is Map ? r['status'] : null);
    } on PlatformException {
      return CutoutStatus.failed;
    }
  }
}

/// Test double: canned OCR per path (or one for all), scripted cut-out.
class FakeNativeLabel implements NativeLabel {
  FakeNativeLabel({this.ocr = OcrResult.empty, this.cutoutResult = CutoutStatus.unavailable});

  OcrResult ocr;
  final ocrByPath = <String, OcrResult>{};
  CutoutStatus cutoutResult;
  SegmenterStatus status = SegmenterStatus.missing;
  Object? recognizeError;

  /// Called on a successful cut-out to create [dst] (tests write a file).
  Future<void> Function(String src, String dst)? writeCutout;
  final recognized = <String>[];
  final cutouts = <(String, String)>[];
  final requests = <bool>[];

  @override
  Future<OcrResult> recognize(String path) async {
    recognized.add(path);
    if (recognizeError != null) throw recognizeError!;
    return ocrByPath[path] ?? ocr;
  }

  @override
  Future<SegmenterStatus> segmenterStatus() async => status;

  @override
  Future<SegmenterStatus> requestSegmenter({bool urgent = false}) async {
    requests.add(urgent);
    return status;
  }

  @override
  Future<CutoutStatus> cutout(String src, String dst) async {
    cutouts.add((src, dst));
    if (cutoutResult == CutoutStatus.ok) await writeCutout?.call(src, dst);
    return cutoutResult;
  }
}
