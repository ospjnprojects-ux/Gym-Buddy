// ADDENDUM F2 (C3) test data: three products in the shapes server\labels.py writes (label.json, job views),
// modelled on the F1.0 products, and small generated PNGs so goldens show photos instead of broken images.
//   MIS   034340570480  Coolberg Mint: read, second opinion (carbohydrate differs), label prints 8906144570480
//   CURD  8906144570510 curd pouch: last read FAILED (engine crashed); a clean-photo job waits in the queue
//   OATS  5000112637922 rolled oats: never read; its read job is RUNNING now
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/widgets.dart';

import 'fake_control_server.dart';

const mis = '034340570480';
const curd = '8906144570510';
const oats = '5000112637922';

Map<String, dynamic> misLabel() => {
  'version': 1,
  'barcode': mis,
  'state': 'ready',
  'reason': null,
  'updated_at': '2026-11-03T10:42:10Z',
  'read_at': '2026-11-03T10:42:10Z',
  'parser': 'f1.2-1',
  'engine': {
    'name': 'rapidocr',
    'version': '3.10',
    'model': 'PP-OCRv6 small',
    'runtime': 'onnxruntime',
    'preprocessing': 'none (raw photo)',
  },
  'timings': {
    'model_load_s': 1.2,
    'total_s': 12.4,
    'photos': {'nutrition': 6.1, 'ingredients': 5.1},
    'peak_mb': 512,
  },
  'photos': {
    'nutrition': {'repairs': <String>[], 'lines': <String>[]},
    'ingredients': {
      'repairs': ['energy 408 -> 40.8 (decimal point lost)'],
      'lines': <String>[],
    },
  },
  'merged': {
    'nutrition': {
      'energy_kcal': 40.8,
      'protein_g': 0.0,
      'carbohydrate_g': 10.2,
      'total_sugars_g': 10,
      'added_sugars_g': 9.8,
      'fat_g': 0.0,
      'sodium_mg': 2.34,
    },
    'conflicts': [
      {
        'field': 'trans_fat_g',
        'values': {'nutrition': 0.0, 'ingredients': 0.2},
      },
    ],
    'sources': {
      'energy_kcal': ['ingredients', 'nutrition'],
      'protein_g': ['ingredients', 'nutrition'],
      'carbohydrate_g': ['nutrition'],
      'total_sugars_g': ['ingredients', 'nutrition'],
      'added_sugars_g': ['nutrition'],
      'fat_g': ['nutrition'],
      'sodium_mg': ['nutrition'],
    },
    'serving': {'serving_size': 330, 'serving_unit': 'ml', 'basis': 'per 100 ml'},
    'ingredients_raw':
        'Carbonated water, Sugar, Barley malt, Acidity regulator (INS 330), Preservative (INS 211)',
    'ingredients': ['Carbonated water', 'Sugar', 'Barley malt', 'Acidity regulator (INS 330)', 'Preservative (INS 211)'],
    'additives': ['INS 211', 'INS 330'],
    'allergens': ['barley'],
    'checks': [
      {'check': 'energy_vs_macros', 'ok': true, 'detail': 'energy 40.8 vs 4P+4C+9F = 40.8'},
      {'check': 'sugars<=carbohydrate', 'ok': true, 'detail': '10 <= 10.2'},
      {'check': 'added<=total_sugars', 'ok': true, 'detail': '9.8 <= 10'},
    ],
    'printed_barcodes': ['8906144570480'],
  },
  'barcode_check': {
    'barcode': mis,
    'check_digit_ok': true,
    'printed': ['8906144570480'],
    'matches_label': false,
    'mismatch': true,
    'note': 'the label shows 8906144570480 but the product is stored as $mis: the phone probably mis-scanned the barcode (nothing was renamed)',
  },
  'result': 'second_opinion',
  'user_confirmed': {
    'source': 'products_table:user',
    'nutrients': {
      'kcal': 40.8,
      'protein': 0.0,
      'carbs': 11.0,
      'fat': 0.0,
      'sugars': 10.0,
      'fiber': null,
      'salt': 0.00585,
      'sat_fat': null,
    },
  },
  'server_read': {'energy_kcal': 40.8},
  'comparison': {
    'kcal': {'stored': 40.8, 'server': 40.8, 'verdict': 'agree'},
    'protein': {'stored': 0.0, 'server': 0.0, 'verdict': 'agree'},
    'carbs': {'stored': 11.0, 'server': 10.2, 'verdict': 'differ'},
    'fat': {'stored': 0.0, 'server': 0.0, 'verdict': 'agree'},
    'sugars': {'stored': 10.0, 'server': 10, 'verdict': 'agree'},
    'salt': {'stored': 0.00585, 'server': 0.00585, 'verdict': 'agree'},
  },
  'cutout': {
    'state': 'ready',
    'reason': null,
    'at': '2026-11-03T10:44:02Z',
    'engine': {'name': 'rembg', 'version': '2.0', 'model': 'u2net', 'composite': 'soft sweep'},
    'timings': {'model_load_s': 0.8, 'mask_s': 1.6, 'total_s': 2.1, 'peak_mb': 980},
    'files': ['cutout.webp', 'clean.webp'],
  },
};

Map<String, dynamic> curdLabel() => {
  'version': 1,
  'barcode': curd,
  'state': 'failed',
  'reason': 'the label engine crashed',
  'failed_at': '2026-11-03T10:31:00Z',
  'updated_at': '2026-11-03T10:31:00Z',
};

/// Seeds [s] with the three products, their label state and the job queue (one running, one waiting, one
/// failed, two done). [withProducts] also fills THIS PC's product table (/admin/products).
void seedLabels(FakeControlServer s, {bool withProducts = true}) {
  s.labelProducts
    ..[mis] = FakeLabelProduct(label: misLabel(), hasCutout: true, hasClean: true)
    ..[curd] = FakeLabelProduct(photos: const {'nutrition': true, 'ingredients': false, 'product': true}, label: curdLabel())
    ..[oats] = FakeLabelProduct();
  s.now = DateTime.utc(2026, 11, 3, 10, 40);
  s.addLabelJob(mis, 'read', state: 'done', note: '12.4 s');
  s.addLabelJob(curd, 'read', state: 'failed', reason: 'the label engine crashed');
  s.addLabelJob(mis, 'cutout', state: 'done', note: '2.1 s');
  s.now = DateTime.utc(2026, 11, 3, 10, 50);
  s.addLabelJob(oats, 'read', state: 'running');
  s.addLabelJob(curd, 'cutout', note: 'waiting: phones are syncing with the server');
  s.now = DateTime.utc(2026, 11, 3, 10, 0);
  if (!withProducts) return;
  Map<String, dynamic> photos(String bc) => {for (final e in s.labelProducts[bc]!.photos.entries) e.key: e.value};
  s.products = [
    {
      'barcode': mis,
      'name': 'Coolberg Mint',
      'brand': 'Coolberg',
      'quantity': '330 ml',
      'kcal_100g': 40.8,
      'protein_100g': 0.0,
      'carbs_100g': 11.0,
      'fat_100g': 0.0,
      'sugars_100g': 10.0,
      'salt_100g': 0.00585,
      'ingredients_text': 'Carbonated water, sugar, barley malt',
      'source': 'user',
      'photos': photos(mis),
    },
    {'barcode': curd, 'name': 'Curd pouch', 'brand': 'Heritage', 'source': 'user', 'photos': photos(curd)},
    {
      'barcode': oats,
      'name': 'Rolled oats',
      'brand': 'Hilltop',
      'quantity': '1 kg',
      'kcal_100g': 372,
      'source': 'openfoodfacts',
      'photos': photos(oats),
    },
  ];
}

// ------------------------------------------------------------- tiny PNGs
final _crcTable = List<int>.generate(256, (n) {
  var c = n;
  for (var k = 0; k < 8; k++) {
    c = (c & 1) != 0 ? 0xEDB88320 ^ (c >> 1) : c >> 1;
  }
  return c;
});

int _crc(List<int> bytes) {
  var c = 0xFFFFFFFF;
  for (final b in bytes) {
    c = _crcTable[(c ^ b) & 0xFF] ^ (c >> 8);
  }
  return c ^ 0xFFFFFFFF;
}

Uint8List encodePng(int w, int h, Uint8List rgba) {
  final raw = BytesBuilder();
  for (var y = 0; y < h; y++) {
    raw.addByte(0);
    raw.add(Uint8List.sublistView(rgba, y * w * 4, (y + 1) * w * 4));
  }
  final out = BytesBuilder()..add([137, 80, 78, 71, 13, 10, 26, 10]);
  void chunk(String type, List<int> data) {
    final td = [...type.codeUnits, ...data];
    out
      ..add((ByteData(4)..setUint32(0, data.length)).buffer.asUint8List())
      ..add(td)
      ..add((ByteData(4)..setUint32(0, _crc(td))).buffer.asUint8List());
  }

  chunk('IHDR', (ByteData(13)
        ..setUint32(0, w)
        ..setUint32(4, h)
        ..setUint8(8, 8)
        ..setUint8(9, 6))
      .buffer
      .asUint8List());
  chunk('IDAT', ZLibCodec().encode(raw.toBytes()));
  chunk('IEND', const []);
  return out.toBytes();
}

typedef _Px = List<int>? Function(double x, double y); // x, y in 0..1; null = keep the background

Uint8List _paint(int w, int h, List<int> Function(double x, double y) bg, List<_Px> layers) {
  final px = Uint8List(w * h * 4);
  for (var j = 0; j < h; j++) {
    for (var i = 0; i < w; i++) {
      final x = i / w, y = j / h;
      var c = bg(x, y);
      for (final l in layers) {
        c = l(x, y) ?? c;
      }
      px.setAll((j * w + i) * 4, c);
    }
  }
  return encodePng(w, h, px);
}

/// A green glass bottle with a white label band (the Coolberg-like product).
List<int>? _bottle(double x, double y) {
  final cx = (x - 0.5).abs();
  if (y > 0.08 && y < 0.14 && cx < 0.06) return [40, 40, 40, 255]; // cap
  if (y >= 0.14 && y < 0.32 && cx < 0.05 + (y - 0.14) * 0.35) return [46, 125, 50, 255]; // neck
  if (y >= 0.32 && y < 0.90 && cx < 0.13) {
    if (y > 0.52 && y < 0.70) return (y * 40).floor().isEven && cx < 0.09 ? [27, 94, 32, 255] : [245, 245, 240, 255];
    return cx > 0.10 ? [30, 95, 35, 255] : [56, 142, 60, 255];
  }
  return null;
}

final Map<String, Uint8List> _pngs = {};

Uint8List samplePng(String which) => _pngs[which] ??= switch (which) {
  'nutrition' => _paint(200, 150, (x, y) => [250, 250, 246, 255], [
    (x, y) => y < 0.16 ? [33, 33, 33, 255] : null,
    (x, y) => y > 0.22 && (y * 12).floor().isEven && x > 0.08 && x < (0.55 + (y * 7 % 1) * 0.35) ? [90, 90, 90, 255] : null,
  ]),
  'ingredients' => _paint(200, 150, (x, y) => [255, 248, 225, 255], [
    (x, y) => y > 0.12 && y < 0.9 && (y * 16).floor() % 3 == 0 && x > 0.06 && x < 0.94 ? [120, 100, 80, 255] : null,
  ]),
  'product' => _paint(200, 200, (x, y) => [(150 + 60 * y).round(), (110 + 40 * y).round(), (80 + 20 * x).round(), 255], [
    (x, y) => y > 0.75 && (x * 10).floor().isEven ? [70, 90, 160, 255] : null,
    (x, y) => x > 0.72 && y > 0.4 && y < 0.8 ? [230, 190, 160, 255] : null, // a hand
    _bottle,
  ]),
  'cutout' => _paint(200, 200, (x, y) => [0, 0, 0, 0], [_bottle]),
  _ => _paint(200, 200, (x, y) => [(236 - 18 * y).round(), (236 - 18 * y).round(), (238 - 16 * y).round(), 255], [
    (x, y) {
      final dx = (x - 0.5) / 0.22, dy = (y - 0.905) / 0.035;
      final d = dx * dx + dy * dy;
      return d < 1 ? [(180 + 40 * d).round(), (180 + 40 * d).round(), (184 + 40 * d).round(), 255] : null;
    },
    _bottle,
  ]),
};

/// Which sample a panel URL asks for: `/admin/labels/{bc}/image/{cutout,clean}`, `/admin/products/{bc}/photo/{role}`.
String sampleFor(String url) {
  final u = Uri.parse(url);
  final last = u.pathSegments.isEmpty ? '' : u.pathSegments.last;
  return const {'nutrition', 'ingredients', 'product', 'cutout', 'clean'}.contains(last) ? last : 'product';
}

final Map<String, ImageProvider> _providers = {};

/// For `panelImageProvider` in tests: the same MemoryImage per sample (so a precache hits the cache).
ImageProvider sampleImageProvider(String url, Map<String, String> headers) =>
    _providers.putIfAbsent(sampleFor(url), () => MemoryImage(samplePng(sampleFor(url))));
