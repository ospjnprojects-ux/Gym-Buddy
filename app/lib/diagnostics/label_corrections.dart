/// LABEL CORRECTION records (ADDENDUM D2-B): when the user confirms a label
/// reading, what the phone read (text lines with confidence per photo, the
/// parsed values) next to what the user confirmed and which fields they
/// corrected. PRODUCT data only (barcode, label text, values): no user id,
/// no time zone, no file names. Kept and sent ONLY when product sharing is
/// allowed (the existing consent of ADDENDUM J); queued in one private file
/// and sent to POST /api/label-corrections with an idempotent client id.
/// Never blocks the label flow; never throws.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:uuid/uuid.dart';

import '../api.dart' show Api;
import '../food_model.dart' show photoRoles;
import '../label_ui/label_values.dart';
import '../native/native_label.dart' show OcrResult;
import '../product_store.dart' show ProductPrefs, mayUpload;
import 'diag_store.dart' show defaultDiagDir;
import 'outbox.dart';

const labelCorrectionsPath = '/api/label-corrections';
const labelBatch = 10, maxLabelRecordBytes = 64 * 1024, maxLabelQueue = 100;
const _maxLineText = 300, _maxIngredients = 4000;

/// Sent with every label-correction POST while product sharing is on (the
/// sender only sends while it is on): the server refuses without it.
const productSharingHeader = 'X-GymBuddy-Product-Sharing';

/// After a 403 no_consent the queue waits this long (or for a consent
/// change) before asking the server again.
const noConsentRecheck = Duration(hours: 24);

typedef OcrLine = ({String text, double? conf});
typedef PhotoLines = ({String role, List<OcrLine> lines});

/// 'nutrition' from `<barcode>_nutrition_<time>.jpg`; 'label' when unknown.
String photoRoleOf(String fileName) {
  final parts = p.basenameWithoutExtension(fileName).split('_');
  for (final x in parts.skip(1)) {
    if (photoRoles.contains(x)) return x;
  }
  return 'label';
}

double? _round(double? v) => v == null ? null : double.parse(v.toStringAsFixed(4));

/// Exactly the wire record (<= 64 KB: the longest photo loses lines from
/// the end until it fits).
Map<String, Object?> buildLabelCorrection({
  required String clientId,
  required String barcode,
  required String appVersion,
  required String engine,
  required List<PhotoLines> photos,
  required Map<String, Object?> parsed,
  required Map<String, Object?> confirmed,
  required List<String> corrected,
  required DateTime occurredAt,
}) {
  final ph = [
    for (final x in photos)
      (
        role: x.role,
        lines: [
          for (final l in x.lines)
            (text: l.text.length > _maxLineText ? l.text.substring(0, _maxLineText) : l.text, conf: _round(l.conf)),
        ],
      ),
  ];
  Map<String, Object?> rec() => {
    'client_id': clientId,
    'barcode': barcode,
    'app_version': appVersion,
    'engine': engine,
    'photos': [
      for (final x in ph)
        {
          'role': x.role,
          'lines': [for (final l in x.lines) {'text': l.text, 'conf': l.conf}],
        },
    ],
    'parsed': parsed,
    'confirmed': confirmed,
    'corrected': corrected,
    'occurred_at': occurredAt.toUtc().toIso8601String(),
  };
  var out = rec();
  while (utf8.encode(jsonEncode(out)).length > maxLabelRecordBytes) {
    final longest = ph.where((x) => x.lines.isNotEmpty).fold<PhotoLines?>(
      null,
      (a, b) => a == null || b.lines.length > a.lines.length ? b : a,
    );
    if (longest == null) break;
    longest.lines.removeRange((longest.lines.length * 3) ~/ 4, longest.lines.length);
    out = rec();
  }
  return out;
}

bool _sameValue(Object? a, Object? b) {
  if (a is num && b is num) return (a - b).abs() < 1e-9;
  if (a is String && b is String) return a.trim() == b.trim();
  return a == b;
}

/// The record for one confirmation of the review screen.
Map<String, Object?> labelCorrectionFrom({
  required String barcode,
  required LabelDraft draft,
  required List<(String name, OcrResult ocr)> photos,
  required LabelConfirmation confirmation,
  required String appVersion,
  required String engine,
  String? clientId,
  DateTime? occurredAt,
}) {
  String ing(String s) => s.length > _maxIngredients ? s.substring(0, _maxIngredients) : s;
  final parsed = <String, Object?>{
    for (final f in draft.fields) f.spec.nutrient.key: f.value,
    'serving_g': draft.servingG,
    'serving_unit': draft.servingUnit,
    'ingredients_text': ing(draft.ingredientsText),
  };
  final confirmed = <String, Object?>{
    for (final f in draft.fields) f.spec.nutrient.key: confirmation.values[f.spec.nutrient],
    'serving_g': confirmation.servingG,
    'serving_unit': confirmation.servingUnit,
    'ingredients_text': ing(confirmation.ingredientsText),
  };
  return buildLabelCorrection(
    clientId: clientId ?? const Uuid().v4(),
    barcode: barcode,
    appVersion: appVersion,
    engine: engine,
    photos: [
      for (final (name, ocr) in photos)
        (role: photoRoleOf(name), lines: [for (final b in ocr.boxes) (text: b.text, conf: b.confidence)]),
    ],
    parsed: parsed,
    confirmed: confirmed,
    corrected: [
      for (final k in parsed.keys)
        if (!_sameValue(parsed[k], confirmed[k])) k,
    ],
    occurredAt: occurredAt ?? DateTime.now(),
  );
}

/// The queue of records waiting for the server (oldest first), persisted in
/// the diagnostics folder. Sent records are dropped.
class LabelCorrections {
  LabelCorrections({
    this.dir,
    JsonTransport? transport,
    this.scheduler,
    DateTime Function()? clock,
    Future<bool> Function()? consent,
    this.sendOnAdd = true,
  })
    : clock = clock ?? DateTime.now,
      _consent = consent ?? _productConsent,
      // ignore: prefer_initializing_formals
      _transport = transport;

  static LabelCorrections instance = LabelCorrections(dir: defaultDiagDir, scheduler: (after, run) => Timer(after, run));

  static Future<bool> _productConsent() async => mayUpload(await ProductPrefs.consent());

  final Future<Directory?> Function()? dir;
  final RetryScheduler? scheduler;
  final DateTime Function() clock;
  final Future<bool> Function() _consent;
  final JsonTransport? _transport;

  /// [add] also starts a send (off in tests that drive the sender by hand).
  final bool sendOnAdd;

  final _items = <Map<String, Object?>>[];
  Future<void>? _loading;
  Future<void> _io = Future.value();

  Outbox? _outbox;
  Outbox get outbox => _outbox ??= Outbox(
    path: labelCorrectionsPath,
    listKey: 'records',
    batchSize: labelBatch,
    transport: _transport,
    backoff: Backoff(clock: clock),
    scheduler: scheduler,
    pending: (limit) async {
      if (!await _consent()) {
        // Consent off: nothing goes; a server 'no_consent' stop is forgotten,
        // so turning it on again retries (ADDENDUM D2-B server rule).
        if (noConsentSince != null) {
          noConsentSince = null;
          await _save();
        }
        return const [];
      }
      await load();
      final since = noConsentSince;
      if (since != null && clock().difference(since) < noConsentRecheck) return const [];
      return [for (final r in _items.take(limit)) (id: '${r['client_id']}', wire: r)];
    },
    headers: () async => {productSharingHeader: 'on'},
    halt: (r) {
      if (r.status != 403 || r.code != 'no_consent') return false;
      noConsentSince = clock();
      unawaited(_save());
      return true;
    },
    markSent: _remove,
    markRejected: _remove,
  );

  /// Set when the server answered 403 no_consent (it has not accepted a
  /// product contribution from this account yet): records are kept but not
  /// sent until the consent changes, or [noConsentRecheck] has passed.
  DateTime? noConsentSince;

  List<Map<String, Object?>> get pending => List.unmodifiable(_items);

  Future<File?> _file() async {
    final d = await dir?.call();
    return d == null ? null : File(p.join(d.path, 'label_corrections.json'));
  }

  Future<void> load() => _loading ??= () async {
    try {
      final f = await _file();
      if (f != null && f.existsSync()) {
        final j = jsonDecode(await f.readAsString());
        for (final r in (j is Map ? j['records'] as List? : null) ?? const []) {
          if (r is Map && r['client_id'] is String) _items.add({for (final e in r.entries) '${e.key}': e.value});
        }
        if (j is Map) noConsentSince = DateTime.tryParse('${j['no_consent_since']}');
      }
    } catch (_) {}
  }();

  Future<void> _save() {
    _io = _io.then((_) async {
      try {
        final f = await _file();
        if (f == null) return;
        final tmp = File('${f.path}.part');
        await tmp.writeAsString(jsonEncode({
            'v': 1,
            'records': _items,
            if (noConsentSince != null) 'no_consent_since': noConsentSince!.toUtc().toIso8601String(),
          }), flush: true);
        await tmp.rename(f.path);
      } catch (_) {}
    });
    return _io;
  }

  Future<void> _remove(List<String> ids) async {
    final s = ids.toSet();
    _items.removeWhere((r) => s.contains(r['client_id']));
    await _save();
  }

  /// Keeps [record] (only with product-sharing consent) and tries to send.
  /// Returns false when it was not kept. Never throws.
  Future<bool> add(Map<String, Object?> record) async {
    try {
      if (!await _consent()) return false;
      await load();
      if (_items.any((r) => r['client_id'] == record['client_id'])) return true;
      _items.add(record);
      if (_items.length > maxLabelQueue) _items.removeRange(0, _items.length - maxLabelQueue);
      await _save();
      if (sendOnAdd) kick();
      return true;
    } catch (_) {
      return false;
    }
  }

  /// Sends when the back-off allows. Fire and forget.
  void kick() {
    unawaited(() async {
      try {
        await load();
        if (_items.isEmpty) return;
        await outbox.run();
      } catch (_) {}
    }());
  }

  /// Waits for the queue file (tests).
  Future<void> flush() => _io;

  static void resetForTests() => instance = LabelCorrections();
}

/// Hook for the label review (label_session.dart): builds the record of a
/// confirmed reading and queues it in the background. Never throws, never waits.
void recordLabelCorrection({
  required String barcode,
  required LabelDraft draft,
  required List<(String name, OcrResult ocr)> photos,
  required LabelConfirmation confirmation,
  required String engine,
}) {
  unawaited(() async {
    try {
      final q = LabelCorrections.instance;
      if (!await q._consent()) return;
      final rec = labelCorrectionFrom(
        barcode: barcode,
        draft: draft,
        photos: photos,
        confirmation: confirmation,
        appVersion: await Api.appVersion(),
        engine: engine,
        occurredAt: q.clock(),
      );
      await q.add(rec);
    } catch (_) {}
  }());
}
