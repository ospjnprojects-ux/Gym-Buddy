import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'api.dart';
import 'auth.dart';
import 'db.dart' show nowUtc;
import 'food_model.dart';
import 'off_api.dart';

// ------------------------------------------------------------------ consent

/// Sharing products with the user's own server (ADDENDUM J). "Not now" asks
/// again next time; "Never" (or the Settings switch off) stops asking.
enum ShareConsent { unknown, allowed, notNow, never }

bool consentNeedsDialog(ShareConsent c) => c == ShareConsent.unknown || c == ShareConsent.notNow;
bool mayUpload(ShareConsent c) => c == ShareConsent.allowed;

class ProductPrefs {
  static const kConsent = 'product_share_consent', kAskPhotos = 'ask_label_photos';
  static const kLast = 'product_share_last';

  static Future<SharedPreferences> get _p => SharedPreferences.getInstance();

  static Future<ShareConsent> consent() async {
    try {
      final v = (await _p).getString(kConsent);
      return ShareConsent.values.firstWhere((c) => c.name == v, orElse: () => ShareConsent.unknown);
    } catch (_) {
      return ShareConsent.unknown;
    }
  }

  static Future<void> setConsent(ShareConsent c) async => (await _p).setString(kConsent, c.name);

  /// "Ask for label photos after scanning" (default on).
  static Future<bool> askPhotos() async {
    try {
      return (await _p).getBool(kAskPhotos) ?? true;
    } catch (_) {
      return true;
    }
  }

  static Future<void> setAskPhotos(bool v) async => (await _p).setBool(kAskPhotos, v);

  static Future<String> lastShare() async => (await _p).getString(kLast) ?? '';
}

// ------------------------------------------------------------- lookup chain

enum LookupOrigin { cache, off, server, none }

typedef ChainResult = ({OffStatus status, OffProduct? product, LookupOrigin origin});

/// Local cache -> Open Food Facts -> (still no nutrition) the server product
/// DB with a short timeout. Later sources only fill EMPTY fields. OFF is not
/// asked again for a product it already answered (one request per scan).
Future<ChainResult> lookupChain(
  String barcode, {
  required Future<OffProduct?> Function(String) cache,
  required Future<OffLookup> Function(String) off,
  required Future<OffProduct?> Function(String) server,
  Duration serverTimeout = const Duration(seconds: 4),
}) async {
  OffProduct? prod;
  try {
    prod = await cache(barcode);
  } catch (_) {}
  if (prod != null && prod.hasNutrition) {
    return (status: OffStatus.found, product: prod, origin: LookupOrigin.cache);
  }
  var origin = prod == null ? LookupOrigin.none : LookupOrigin.cache;
  var offline = false;
  void take(OffProduct? o, LookupOrigin from) {
    if (o == null) return;
    if (prod == null) {
      prod = o;
      origin = from;
    } else if (prod!.fillFrom(o)) {
      origin = from;
    }
  }

  if (prod == null || prod!.source != sourceOff) {
    final o = await off(barcode);
    offline = o.status == OffStatus.offline;
    take(o.product, LookupOrigin.off);
  }
  if (prod == null || !prod!.hasNutrition) {
    OffProduct? s;
    try {
      s = await server(barcode).timeout(serverTimeout);
    } catch (_) {} // offline / slow server: silently skipped
    take(s, LookupOrigin.server);
  }
  final p = prod;
  final status = p == null
      ? (offline ? OffStatus.offline : OffStatus.notFound)
      : (p.hasNutrition ? OffStatus.found : OffStatus.noNutrition);
  return (status: status, product: p, origin: origin);
}

// ------------------------------------------------------------ share queue

/// What one product POST / photo PUT answer means.
enum ShareStep { ok, retry, stop, reject }

ShareStep classifyShare(int status) => switch (status) {
  200 || 201 || 204 => ShareStep.ok,
  // rate limit, logged out, must update, quota: try again next sync
  429 || 401 || 403 || 426 || 507 => ShareStep.stop,
  // invalid / too large / not an image: never retried
  400 || 413 || 415 || 422 => ShareStep.reject,
  _ => ShareStep.retry, // network (-1), 5xx
};

/// Network side of the share queue (faked in tests).
abstract class ProductTransport {
  Future<int> postProduct(Map<String, dynamic> body);
  Future<int> putPhoto(String barcode, String role, File file);
}

const sharePending = 'pending', shareDone = 'shared', shareFailed = 'failed';

/// The clean cut-out made from a product photo (ADDENDUM F2): it lives next
/// to the original as `<photo stem>_clean.webp` and goes when the photo goes.
String cleanPhotoName(String photoName) => '${p.basenameWithoutExtension(photoName)}_clean.webp';

/// 12-digit UPC-A and the 13-digit EAN-13 with a leading 0 are one product
/// (as the server treats them, F1.2): the other spelling, if any.
String? barcodeAlias(String code) {
  if (!RegExp(r'^\d+$').hasMatch(code)) return null;
  if (code.length == 12) return '0$code';
  if (code.length == 13 && code.startsWith('0')) return code.substring(1);
  return null;
}

/// Local cache lookup that also finds the product under its other spelling.
Future<OffProduct?> cachedProductAnySpelling(String barcode) async {
  final hit = await FoodDb.instance.cachedProduct(barcode);
  if (hit != null) return hit;
  final alt = barcodeAlias(barcode);
  return alt == null ? null : FoodDb.instance.cachedProduct(alt);
}

/// Product cache + label photo files + the anonymous share queue.
class ProductStore {
  /// Tests point this at a temp dir.
  static String? dirOverride;

  static final progress = ValueNotifier<({int done, int total})?>(null);

  static Future<Directory> dir() async {
    final d = Directory(
      dirOverride ?? p.join((await getApplicationDocumentsDirectory()).path, 'products'),
    );
    if (!d.existsSync()) await d.create(recursive: true);
    return d;
  }

  static Future<File> file(String name) async => File(p.join((await dir()).path, name));

  /// Moves a captured photo into private storage; returns its file name.
  /// Metadata is kept as captured (user decision, see the consent text).
  static Future<String> adoptPhoto(String src, String barcode, String role) async {
    final ext = p.extension(src).toLowerCase();
    final name = '${barcode}_${role}_${DateTime.now().microsecondsSinceEpoch}'
        '${ext.isEmpty ? '.jpg' : ext}';
    final dst = await file(name);
    try {
      await File(src).rename(dst.path);
    } on FileSystemException {
      await File(src).copy(dst.path);
      try {
        await File(src).delete();
      } catch (_) {}
    }
    return name;
  }

  /// Deletes photo files and the clean cut-outs made from them.
  static Future<void> deletePhotos(Iterable<String> names) async {
    for (final n in names) {
      for (final name in [n, cleanPhotoName(n)]) {
        try {
          final f = await file(name);
          if (f.existsSync()) await f.delete();
        } catch (_) {}
      }
    }
  }

  /// The lookup chain with the real sources; the result is cached locally.
  static Future<ChainResult> lookup(String barcode) async {
    final r = await lookupChain(
      barcode,
      cache: cachedProductAnySpelling,
      off: OffApi.fetch,
      server: fetchServer,
    );
    if (r.product != null && r.origin != LookupOrigin.cache) {
      try {
        await FoodDb.instance.cacheProduct(r.product!);
      } catch (_) {}
    }
    return r;
  }

  /// GET /api/products/{barcode}; null when missing, logged out or offline.
  static Future<OffProduct?> fetchServer(String barcode, {http.Client? client}) async {
    if (Session.token == null || (await Api.serverUrl()).isEmpty) return null;
    final c = client ?? http.Client();
    try {
      final r = await c
          .get(await Api.uri('/api/products/$barcode'), headers: await Api.productHeaders())
          .timeout(const Duration(seconds: 4));
      if (r.statusCode != 200) return null;
      return OffProduct.fromServerJson(barcode, jsonDecode(utf8.decode(r.bodyBytes)));
    } catch (_) {
      return null;
    } finally {
      if (client == null) c.close();
    }
  }

  /// Stores what the guided flow captured. Replaced photo files are deleted;
  /// [share] queues the product for the next sync.
  static Future<void> saveCaptured(OffProduct prod, {required bool share}) async {
    final old = await FoodDb.instance.cachedProduct(prod.barcode);
    await deletePhotos([
      for (final r in photoRoles)
        if (old?.photos[r] != null && old!.photos[r] != prod.photos[r]) old.photos[r]!,
    ]);
    if (share) prod.shareState = sharePending;
    await FoodDb.instance.putProduct(prod);
  }

  static Future<int> pendingCount() async =>
      (await FoodDb.instance.productsWhere('share_state = ?', [sharePending])).length;

  /// Uploads every pending product: POST the facts, then PUT each photo the
  /// server has not had from us yet. Idempotent; failures wait for the next
  /// sync; never throws. Returns e.g. "Shared 3 products, 5 photos".
  static Future<String> run(ProductTransport t) async {
    var products = 0, photos = 0, waiting = 0;
    try {
      final queue = await FoodDb.instance.productsWhere('share_state = ?', [sharePending]);
      for (final (i, prod) in queue.indexed) {
        progress.value = (done: i, total: queue.length);
        final s = classifyShare(await t.postProduct(prod.toServerJson()));
        if (s == ShareStep.stop) {
          waiting += queue.length - i;
          break;
        }
        if (s == ShareStep.retry) {
          waiting++;
          continue;
        }
        if (s == ShareStep.reject) {
          await FoodDb.instance.putProduct(prod..shareState = shareFailed);
          continue;
        }
        var again = false, stop = false;
        for (final role in photoRoles) {
          final name = prod.photos[role];
          if (name == null || prod.photosShared.contains(role)) continue;
          final f = await file(name);
          if (!f.existsSync()) continue;
          final r = classifyShare(await t.putPhoto(prod.barcode, role, f));
          if (r == ShareStep.ok) photos++;
          if (r == ShareStep.ok || r == ShareStep.reject) {
            prod.photosShared.add(role);
          } else {
            again = true;
            stop = r == ShareStep.stop;
            if (stop) break;
          }
        }
        if (again) {
          waiting++;
        } else {
          prod
            ..shareState = shareDone
            ..sharedAt = nowUtc();
          products++;
        }
        await FoodDb.instance.putProduct(prod);
        if (stop) {
          waiting += queue.length - i - 1;
          break;
        }
      }
    } catch (_) {
      waiting++;
    } finally {
      progress.value = null;
    }
    if (products + photos + waiting == 0) return '';
    return 'Shared $products product${products == 1 ? '' : 's'}, '
        '$photos photo${photos == 1 ? '' : 's'}${waiting > 0 ? ' ($waiting waiting)' : ''}';
  }

  /// Sync step after the existing ones: only with consent, never throws.
  static Future<String> syncStep() async {
    try {
      if (!mayUpload(await ProductPrefs.consent())) return '';
      if (await pendingCount() == 0) return '';
      final t = HttpProductTransport();
      try {
        final msg = await run(t);
        if (msg.isNotEmpty) {
          await (await SharedPreferences.getInstance()).setString(ProductPrefs.kLast, msg);
        }
        return msg;
      } finally {
        t.close();
      }
    } catch (_) {
      return '';
    }
  }
}

/// Real transport: Bearer + version headers only (no device id), and the
/// body holds product facts only.
class HttpProductTransport implements ProductTransport {
  HttpProductTransport([http.Client? c]) : _c = c ?? http.Client();
  final http.Client _c;

  void close() => _c.close();

  Future<int> _send(String method, String path, Map<String, String> h, List<int> body, Duration t) async {
    try {
      final req = http.Request(method, await Api.uri(path))
        ..headers.addAll(await Api.productHeaders(h))
        ..bodyBytes = body;
      final res = await _c.send(req).timeout(t);
      await res.stream.drain<void>();
      return res.statusCode;
    } on ApiError catch (e) {
      return e.status;
    } catch (_) {
      return -1;
    }
  }

  @override
  Future<int> postProduct(Map<String, dynamic> body) => _send(
    'POST',
    '/api/products',
    {'Content-Type': 'application/json'},
    utf8.encode(jsonEncode(body)),
    const Duration(seconds: 15),
  );

  @override
  Future<int> putPhoto(String barcode, String role, File file) async {
    final ext = p.extension(file.path).toLowerCase();
    final mime = ext == '.png' ? 'image/png' : (ext == '.webp' ? 'image/webp' : 'image/jpeg');
    return _send(
      'PUT',
      '/api/products/$barcode/photo/$role',
      {'Content-Type': mime},
      await file.readAsBytes(),
      const Duration(seconds: 60),
    );
  }
}
