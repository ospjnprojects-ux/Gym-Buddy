import 'dart:math' as math;

/// Confidence used when the OCR engine gives none (ML Kit on some platforms).
const double unknownOcrConfidence = 0.85;

/// One piece of recognised text with its position on the photo.
///
/// Generic on purpose: it can be built from an ML Kit `TextLine`
/// (text + `cornerPoints`, optional confidence and angle) or from the RapidOCR
/// JSON written by `tools/label_bench` (text + 4 corner points + score).
///
/// [corners] are in image pixels, clockwise starting at the top-left corner of
/// the text as it reads: top-left, top-right, bottom-right, bottom-left. This
/// is the order both ML Kit and RapidOCR use.
class OcrBox {
  OcrBox({
    required this.id,
    required this.text,
    required List<math.Point<double>> corners,
    this.confidence,
    List<double>? charConfidences,
  }) : corners = List.unmodifiable(_fourCorners(corners)),
       charConfidences =
           charConfidences == null || charConfidences.length != text.length
           ? null
           : List.unmodifiable(charConfidences);

  /// Optional 0..1 confidence per character of [text] (ML Kit symbols, when
  /// the engine gives them). Null = only the line [confidence] is known.
  /// Ignored when its length differs from the text's.
  final List<double>? charConfidences;

  /// The same box with other text (spelling repair). Per-character
  /// confidences are dropped when the length changes.
  OcrBox withText(String newText) => OcrBox(
    id: id,
    text: newText,
    corners: corners,
    confidence: confidence,
    charConfidences: newText.length == text.length ? charConfidences : null,
  );

  /// From integer or double points, e.g. ML Kit `TextLine.cornerPoints`
  /// (`List<Point<int>>`, clockwise from top-left).
  factory OcrBox.fromPoints({
    required int id,
    required String text,
    required List<math.Point<num>> points,
    double? confidence,
  }) => OcrBox(
    id: id,
    text: text,
    corners: [
      for (final p in points) math.Point(p.x.toDouble(), p.y.toDouble()),
    ],
    confidence: confidence,
  );

  /// A box from an axis-aligned rectangle, optionally rotated by
  /// [angleDegrees] (clockwise, around the rectangle's centre), as ML Kit
  /// reports `boundingBox` + `angle`.
  factory OcrBox.fromRect({
    required int id,
    required String text,
    required double left,
    required double top,
    required double right,
    required double bottom,
    double angleDegrees = 0,
    double? confidence,
  }) {
    final cx = (left + right) / 2;
    final cy = (top + bottom) / 2;
    final a = angleDegrees * math.pi / 180;
    final c = math.cos(a);
    final s = math.sin(a);
    math.Point<double> rot(double x, double y) {
      final dx = x - cx;
      final dy = y - cy;
      return math.Point(cx + dx * c - dy * s, cy + dx * s + dy * c);
    }

    return OcrBox(
      id: id,
      text: text,
      corners: [
        rot(left, top),
        rot(right, top),
        rot(right, bottom),
        rot(left, bottom),
      ],
      confidence: confidence,
    );
  }

  /// Stable id (index in the input list) so the UI can map a field back to
  /// the recognised region it came from.
  final int id;
  final String text;
  final List<math.Point<double>> corners;

  /// 0..1 recognition confidence, or null when the engine gives none.
  final double? confidence;

  double get effectiveConfidence =>
      (confidence ?? unknownOcrConfidence).clamp(0.0, 1.0).toDouble();

  /// Axis-aligned bounds (left, top, right, bottom) for highlighting.
  List<double> get bounds {
    var l = double.infinity, t = double.infinity;
    var r = -double.infinity, b = -double.infinity;
    for (final p in corners) {
      l = math.min(l, p.x);
      t = math.min(t, p.y);
      r = math.max(r, p.x);
      b = math.max(b, p.y);
    }
    return [l, t, r, b];
  }

  Map<String, Object?> toJson() => {
    'id': id,
    'text': text,
    'box': [
      for (final p in corners) [p.x, p.y],
    ],
    if (confidence != null) 'score': confidence,
  };

  /// Parses one RapidOCR item `{box: [[x,y] x4], text, score}`.
  static OcrBox? fromRapidOcrItem(int id, Object? item) {
    if (item is! Map) return null;
    final text = item['text'];
    final box = item['box'];
    if (text is! String || box is! List) return null;
    final pts = <math.Point<double>>[];
    for (final p in box) {
      if (p is List && p.length >= 2 && p[0] is num && p[1] is num) {
        pts.add(math.Point((p[0] as num).toDouble(), (p[1] as num).toDouble()));
      }
    }
    if (pts.isEmpty) return null;
    final score = item['score'];
    return OcrBox(
      id: id,
      text: text,
      corners: pts,
      confidence: score is num ? score.toDouble() : null,
    );
  }

  /// Parses the RapidOCR JSON of `tools/label_bench/raw` (`{items: [...]}`),
  /// or a bare list of items. Malformed items are skipped.
  static List<OcrBox> fromRapidOcrJson(Object? json) {
    final items = json is Map ? json['items'] : json;
    if (items is! List) return const [];
    final out = <OcrBox>[];
    for (final it in items) {
      final b = fromRapidOcrItem(out.length, it);
      if (b != null) out.add(b);
    }
    return out;
  }

  @override
  String toString() => 'OcrBox($id, "$text")';
}

/// Normalises any number of points to 4 corners. Fewer or more than 4 points
/// become the axis-aligned bounding rectangle; no points becomes a 1x1 box.
List<math.Point<double>> _fourCorners(List<math.Point<double>> pts) {
  if (pts.length == 4) return pts;
  if (pts.isEmpty) {
    return const [
      math.Point(0, 0),
      math.Point(1, 0),
      math.Point(1, 1),
      math.Point(0, 1),
    ];
  }
  var l = double.infinity, t = double.infinity;
  var r = -double.infinity, b = -double.infinity;
  for (final p in pts) {
    l = math.min(l, p.x);
    t = math.min(t, p.y);
    r = math.max(r, p.x);
    b = math.max(b, p.y);
  }
  return [
    math.Point(l, t),
    math.Point(r, t),
    math.Point(r, b),
    math.Point(l, b),
  ];
}
