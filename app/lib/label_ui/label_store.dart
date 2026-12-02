/// Label readings and the user's CONFIRMED values, kept on this phone
/// (ADDENDUM F2). A sibling of the product cache: one small JSON file per
/// barcode next to the label photos (`<products dir>/<barcode>.label.json`),
/// so no database migration is needed and older app versions simply ignore
/// the files. Never uploaded: the server only receives what the existing
/// consented share queue sends (product facts and the three photos).
library;

import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import '../db.dart' show nowUtc;
import '../product_store.dart';
import 'barcode_check.dart';
import 'label_values.dart';

const labelEngine = 'mlkit-text-latin';
const _maxCorrections = 60;

class LabelRecord {
  LabelRecord({
    required this.barcode,
    Map<String, Object?>? read,
    Map<String, Object?>? confirmed,
    List<Map<String, Object?>>? corrections,
    Map<String, Object?>? barcodeCheck,
    Map<String, Object?>? cutout,
    Map<String, Object?>? extra,
  }) : read = read ?? {},
       confirmed = confirmed ?? {},
       corrections = corrections ?? [],
       barcodeCheck = barcodeCheck ?? {},
       cutout = cutout ?? {},
       extra = extra ?? {};

  final String barcode;

  /// Last reading: {photos, engine, read_at, values{key: v}, flags{key: [..]},
  /// ingredients_text, allergens, additives, printed_barcodes}.
  final Map<String, Object?> read;

  /// The user's confirmed values: {values{key: v|null}, serving_g,
  /// serving_unit, ingredients_text, confirmed_at}.
  final Map<String, Object?> confirmed;

  /// Every change the user made to a read value (newest last, capped).
  final List<Map<String, Object?>> corrections;

  /// {scanned, printed, choice: scanned|label, at}.
  final Map<String, Object?> barcodeCheck;

  /// {src, state: ok|poor|unavailable|failed, at}.
  final Map<String, Object?> cutout;

  /// Unknown keys from newer versions, written back unchanged.
  final Map<String, Object?> extra;

  Map<String, double?> get confirmedValues => {
    for (final e in ((confirmed['values'] as Map?) ?? const {}).entries)
      '${e.key}': e.value is num ? (e.value as num).toDouble() : null,
  };

  Map<String, Object?> toJson() => {
    ...extra,
    'v': 1,
    'barcode': barcode,
    'read': read,
    'confirmed': confirmed,
    'corrections': corrections,
    'barcode_check': barcodeCheck,
    'cutout': cutout,
  };

  static Map<String, Object?> _map(Object? v) =>
      v is Map ? {for (final e in v.entries) '${e.key}': e.value} : <String, Object?>{};

  static LabelRecord? fromJson(Object? j) {
    if (j is! Map) return null;
    final m = _map(j);
    final b = m['barcode'];
    if (b is! String || b.isEmpty) return null;
    const known = {'v', 'barcode', 'read', 'confirmed', 'corrections', 'barcode_check', 'cutout'};
    return LabelRecord(
      barcode: b,
      read: _map(m['read']),
      confirmed: _map(m['confirmed']),
      corrections: [
        for (final c in (m['corrections'] as List?) ?? const [])
          if (c is Map) _map(c),
      ],
      barcodeCheck: _map(m['barcode_check']),
      cutout: _map(m['cutout']),
      extra: {
        for (final e in m.entries)
          if (!known.contains(e.key)) e.key: e.value,
      },
    );
  }
}

/// Reads and writes [LabelRecord]s. Every call swallows file errors (a broken
/// file must never break the scan flow); a corrupt file reads as none.
class LabelStore {
  static Future<File> _file(String barcode) async =>
      File(p.join((await ProductStore.dir()).path, '$barcode.label.json'));

  /// The record for [barcode] or one of its aliases (UPC-A = EAN-13 with 0).
  static Future<LabelRecord?> load(String barcode) async {
    for (final b in [barcode, ...barcodeAliases(barcode)]) {
      try {
        final f = await _file(b);
        if (!f.existsSync()) continue;
        final r = LabelRecord.fromJson(jsonDecode(await f.readAsString()));
        if (r != null) return r;
      } catch (_) {}
    }
    return null;
  }

  static Future<void> save(LabelRecord r) async {
    try {
      final f = await _file(r.barcode);
      final tmp = File('${f.path}.part');
      await tmp.writeAsString(jsonEncode(r.toJson()), flush: true);
      await tmp.rename(f.path);
    } catch (_) {}
  }

  static Future<LabelRecord> _loadOrNew(String barcode) async =>
      await load(barcode) ?? LabelRecord(barcode: barcode);

  /// Stores what was read (before the user looked at it).
  static Future<void> saveReading(String barcode, LabelDraft d, {required List<String> photos}) async {
    final r = await _loadOrNew(barcode);
    r.read
      ..clear()
      ..addAll({
        'photos': photos,
        'engine': labelEngine,
        'read_at': nowUtc(),
        'values': {for (final f in d.fields) f.spec.nutrient.key: f.value},
        'flags': {
          for (final f in d.fields)
            if (f.read != null && f.read!.flags.isNotEmpty)
              f.spec.nutrient.key: [for (final x in f.read!.flags) x.name]..sort(),
        },
        'serving_g': d.servingG,
        'serving_unit': d.servingUnit,
        'ingredients_text': d.ingredientsText,
        'allergens': d.reading.allergens,
        'additives': d.reading.additives,
        'printed_mismatch': d.printedMismatch,
        if (d.netQuantity != null) 'net_quantity': {'amount': d.netQuantity!.amount, 'unit': d.netQuantity!.unit},
      });
    await save(r);
  }

  /// Stores the user's confirmed values and what they corrected.
  static Future<void> saveConfirmation(
    String barcode,
    LabelConfirmation c, {
    String? scanned,
    String? printed,
  }) async {
    final r = await _loadOrNew(barcode);
    final now = nowUtc();
    r.confirmed
      ..clear()
      ..addAll({
        'values': {for (final e in c.values.entries) e.key.key: e.value},
        'serving_g': c.servingG,
        'serving_unit': c.servingUnit,
        'ingredients_text': c.ingredientsText,
        if (c.packG != null) 'pack_g': c.packG,
        if (c.packG != null) 'pack_unit': c.packUnit ?? 'g',
        'confirmed_at': now,
      });
    for (final x in c.corrections) {
      r.corrections.add({'field': x.key, 'read': x.read, 'confirmed': x.confirmed, 'at': now});
    }
    if (r.corrections.length > _maxCorrections) {
      r.corrections.removeRange(0, r.corrections.length - _maxCorrections);
    }
    if (c.barcodeChoice != null) {
      r.barcodeCheck
        ..clear()
        ..addAll({
          'scanned': scanned,
          'printed': printed ?? r.read['printed_mismatch'],
          'choice': c.barcodeChoice == scanned ? 'scanned' : 'label',
          'at': now,
        });
    }
    await save(r);
  }

  /// G1-B Crosscheck: the user confirmed ONE value ([key] = a Nutrient key,
  /// per 100 in its unit; [read] = what the label reading gave). The other
  /// confirmed values stay; a changed value is logged as a correction.
  static Future<void> confirmField(String barcode, String key, double? value, {double? read}) async {
    final r = await _loadOrNew(barcode);
    final now = nowUtc();
    final values = <String, Object?>{
      for (final e in ((r.confirmed['values'] as Map?) ?? const {}).entries) '${e.key}': e.value,
    };
    values[key] = value;
    r.confirmed
      ..['values'] = values
      ..['confirmed_at'] = now;
    final same = read == null || value == null ? read == value : (read - value).abs() < 1e-9;
    if (!same) {
      r.corrections.add({'field': key, 'read': read, 'confirmed': value, 'at': now, 'via': 'crosscheck'});
      if (r.corrections.length > _maxCorrections) {
        r.corrections.removeRange(0, r.corrections.length - _maxCorrections);
      }
    }
    final checked = <String, Object?>{
      for (final e in ((r.extra['crosschecked'] as Map?) ?? const {}).entries) '${e.key}': e.value,
    };
    checked[key] = now;
    r.extra['crosschecked'] = checked;
    await save(r);
  }

  static Future<void> saveCutoutState(String barcode, String src, String state) async {
    final r = await _loadOrNew(barcode);
    r.cutout
      ..clear()
      ..addAll({'src': src, 'state': state, 'at': nowUtc()});
    await save(r);
  }
}
