import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

import 'api.dart';
import 'food_model.dart';

/// Open Food Facts barcode lookup (read-only, no account, ODbL data).
/// One request per scan; every product found is cached locally so repeat
/// scans work offline. No search-as-you-type.
class OffApi {
  static const kEmail = 'off_contact_email';
  static const attribution = 'Data from Open Food Facts (ODbL)';
  static const timeout = Duration(seconds: 10);

  /// "GymBuddy/0.6.0 (Android; personal use)" plus the contact email ONLY
  /// when the user entered one in Settings.
  static String userAgentFor(String version, String? email) {
    final e = email?.trim() ?? '';
    return 'GymBuddy/$version (Android; personal use${e.isEmpty ? '' : '; $e'})';
  }

  static Future<String> contactEmail() async =>
      (await SharedPreferences.getInstance()).getString(kEmail) ?? '';

  static Future<void> setContactEmail(String v) async =>
      (await SharedPreferences.getInstance()).setString(kEmail, v.trim());

  /// EAN-8/13, UPC-A/E (digits only).
  static bool validBarcode(String s) => RegExp(r'^\d{6,14}$').hasMatch(s);

  static Uri productUri(String barcode) => Uri.parse(
    'https://world.openfoodfacts.org/api/v3/product/$barcode.json'
    '?fields=product_name,brands,nutriments,serving_size,serving_quantity,quantity',
  );

  /// Local cache first, then one network request (10 s timeout).
  static Future<OffLookup> lookup(String barcode, {http.Client? client}) async {
    if (!validBarcode(barcode)) return (status: OffStatus.notFound, product: null);
    try {
      final hit = await FoodDb.instance.cachedProduct(barcode);
      if (hit != null) {
        return (status: hit.hasNutrition ? OffStatus.found : OffStatus.noNutrition, product: hit);
      }
    } catch (_) {}
    return fetch(barcode, client: client);
  }

  /// The one network request of a scan (no cache read); found products are cached.
  static Future<OffLookup> fetch(String barcode, {http.Client? client}) async {
    if (!validBarcode(barcode)) return (status: OffStatus.notFound, product: null);
    final c = client ?? http.Client();
    try {
      final r = await c
          .get(
            productUri(barcode),
            headers: {
              'User-Agent': userAgentFor(await Api.appVersion(), await contactEmail()),
              'Accept': 'application/json',
            },
          )
          .timeout(timeout);
      if (r.statusCode >= 500) return (status: OffStatus.offline, product: null);
      Object? json;
      try {
        json = jsonDecode(utf8.decode(r.bodyBytes));
      } on FormatException {
        return (status: OffStatus.notFound, product: null);
      }
      final res = parseOffResponse(barcode, json);
      if (res.product != null) {
        try {
          await FoodDb.instance.cacheProduct(res.product!);
        } catch (_) {}
      }
      return res;
    } catch (_) {
      return (status: OffStatus.offline, product: null);
    } finally {
      if (client == null) c.close();
    }
  }
}
