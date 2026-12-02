import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gymbuddy_server_gui/api.dart';
import 'package:gymbuddy_server_gui/controller.dart';
import 'package:gymbuddy_server_gui/main.dart';
import 'package:gymbuddy_server_gui/ui.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'fake_api.dart';

const _oats = ProductInfo(
  barcode: '5000112637922',
  name: 'Rolled oats',
  brand: 'Hilltop',
  quantity: '1 kg',
  servingSizeG: 40,
  nutrients: {'kcal': 372, 'protein': 13.5, 'carbs': 58.7, 'fat': 7},
  ingredientsText: 'Wholegrain oats',
  source: 'user',
  photos: {'nutrition': true, 'ingredients': false, 'product': true},
);
const _bar = ProductInfo(barcode: '12345678', name: 'Protein bar', brand: 'Fitto', nutrients: {'kcal': 380});
const _blank = ProductInfo(barcode: '87654321');

FakeAdminApi productApi() => FakeAdminApi(
  userList: const [
    UserInfo(id: 'u1', username: 'sri', sessions: 12, contribProducts: 12, contribPhotos: 31),
    UserInfo(id: 'u2', username: 'anu', sessions: 3),
  ],
)..productList = [_oats, _bar, _blank];

ServerController make(FakeAdminApi api) => ServerController(
  api: api,
  paths: const RepoPaths(r'C:\nonexistent\GymBuddy'),
  cliRunner: (exe, args, cwd, env) => throw StateError('should not spawn in tests'),
);

Future<ServerController> pumpProducts(
  WidgetTester t,
  FakeAdminApi api, {
  ThemeMode mode = ThemeMode.light,
  Size size = const Size(1200, 800),
}) async {
  t.view.physicalSize = size;
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.reset);
  const paths = RepoPaths(r'C:\Repo\GymBuddy');
  final c = make(api);
  await t.pumpWidget(
    MaterialApp(
      theme: appTheme(Brightness.light),
      darkTheme: appTheme(Brightness.dark),
      themeMode: mode,
      home: ServerHome(controller: c, paths: paths, autoStartPolling: false),
    ),
  );
  await t.runAsync(c.poll);
  await t.pump();
  await t.ensureVisible(find.byKey(const Key('products-tab'))); // the tab row scrolls in narrow windows
  await t.pumpAndSettle();
  await t.tap(find.byKey(const Key('products-tab')));
  await t.pumpAndSettle();
  await t.runAsync(c.poll);
  await t.pumpAndSettle();
  return c;
}

Future<void> settle(WidgetTester t) async {
  for (var i = 0; i < 5; i++) {
    await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
    await t.pump();
  }
  await t.pumpAndSettle();
}

void main() {
  group('models', () {
    test('product parses nested and flat shapes leniently', () {
      final p = ProductInfo.fromJson({
        'barcode': '5000112637922',
        'name': 'Oats',
        'serving_size_g': '40',
        'nutrients': {'kcal': 372, 'protein': '13.5', 'fat': null, 'salt': 'x'},
        'photos': {'nutrition': true, 'ingredients': false},
        'source': 'user',
      });
      expect(p.kcal, 372);
      expect(p.nutrients['protein'], 13.5);
      expect(p.nutrients['fat'], isNull);
      expect(p.nutrients['salt'], isNull);
      expect(p.servingSizeG, 40);
      expect(p.hasPhoto('nutrition'), isTrue);
      expect(p.hasPhoto('product'), isFalse);
      expect(p.photoCount, 1);

      final flat = ProductInfo.fromJson({'barcode': '12345678', 'kcal_100g': 99, 'sugars_100g': 4});
      expect(flat.kcal, 99);
      expect(flat.nutrients['sugars'], 4);

      final body = _oats.toEditJson();
      expect((body['nutrients'] as Map).keys, containsAll(productNutrientKeys));
      expect(body['serving_size_g'], 40);
      expect(body.containsKey('user_id'), isFalse);
    });

    test('stats, image sniffing, validation and contribution text', () {
      final s = ProductStats.fromJson({'products': 3, 'with_nutrition': 2, 'with_ingredients': 1, 'photos': 5});
      expect([s.products, s.withNutrition, s.withIngredients, s.photos], [3, 2, 1, 5]);
      expect(sniffImageMime([0xFF, 0xD8, 0xFF, 0xE0]), 'image/jpeg');
      expect(sniffImageMime([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]), 'image/png');
      expect(sniffImageMime([...'RIFF'.codeUnits, 0, 0, 0, 0, ...'WEBP'.codeUnits]), 'image/webp');
      expect(sniffImageMime(utf8.encode('<html>')), isNull);
      expect(validateProduct(_oats), isNull);
      expect(validateProduct(_oats.copyWith(nutrients: {'kcal': 950})), contains('between 0 and 900'));
      expect(validateProduct(_oats.copyWith(nutrients: {'protein': -1})), contains('Protein'));
      expect(validateProduct(_oats.copyWith(servingSizeG: () => 6000)), contains('5000'));
      expect(validateProduct(_oats.copyWith(name: 'x' * 201)), contains('name is too long'));
      expect(
        contributionLabel(const UserInfo(id: 'a', username: 'a', contribProducts: 12, contribPhotos: 31)),
        'Contributed 12 products, 31 photos',
      );
      expect(
        contributionLabel(const UserInfo(id: 'a', username: 'a', contribProducts: 1, contribPhotos: 1)),
        'Contributed 1 product, 1 photo',
      );
      expect(contributionLabel(const UserInfo(id: 'a', username: 'a')), contains('No contributions'));
      final u = UserInfo.fromJson({
        'id': 'u',
        'username': 'x',
        'contrib_products': 4,
        'contrib_photos': '9',
        'last_contrib_at': '2026-10-06T10:00:00Z',
      });
      expect([u.contribProducts, u.contribPhotos], [4, 9]);
      expect(u.lastContribAt, isNotEmpty);
    });
  });

  group('HTTP admin layer', () {
    late Directory dir;
    late String tokenFile;
    setUp(() {
      dir = Directory.systemTemp.createTempSync('gb_products_test');
      tokenFile = '${dir.path}\\admin_token';
      File(tokenFile).writeAsStringSync('tok');
    });
    tearDown(() => dir.deleteSync(recursive: true));

    test('list = plain JSON list + X-Total-Count; edits, deletes and photo upload hit the contract', () async {
      final seen = <String>[];
      final client = MockClient((r) async {
        seen.add('${r.method} ${r.url.path}${r.url.hasQuery ? '?${r.url.query}' : ''}');
        expect(r.headers['X-Admin-Token'] ?? r.headers['x-admin-token'], 'tok');
        final path = r.url.path;
        if (r.method == 'GET' && path == '/admin/products') {
          return http.Response(
            jsonEncode([
              {
                'barcode': '12345678',
                'name': 'Bar',
                'nutrients': {'kcal': 380},
                'photos': {'product': true},
                'created_at': '2026-10-06T10:00:00Z',
                'updated_at': '2026-10-06T10:00:00Z',
              },
            ]),
            200,
            headers: {'x-total-count': '73', 'content-type': 'application/json'},
          );
        }
        if (path == '/admin/products/stats') {
          return http.Response(
            jsonEncode({'products': 73, 'with_nutrition': 50, 'with_ingredients': 20, 'photos': 90}),
            200,
          );
        }
        if (r.method == 'PUT' && path == '/admin/products/12345678') {
          final b = jsonDecode(r.body) as Map;
          expect(b['name'], 'Bar 2');
          expect((b['nutrients'] as Map)['kcal'], 390);
          return http.Response(jsonEncode({...b, 'source': 'user'}), 200);
        }
        if (r.method == 'PUT' && path == '/admin/products/12345678/photo/nutrition') {
          expect(r.headers['content-type'], 'image/png');
          expect(r.bodyBytes.length, 8);
          return http.Response(jsonEncode({'accepted': true}), 200);
        }
        if (r.method == 'DELETE' && path == '/admin/products/99999999') {
          return http.Response(jsonEncode({'detail': 'Not Found'}), 404);
        }
        if (r.method == 'DELETE') return http.Response(jsonEncode({'ok': true}), 200);
        return http.Response('', 500);
      });
      final api = HttpAdminApi(baseUrl: 'http://127.0.0.1:8017', tokenFile: tokenFile, client: client);

      final page = await api.products(query: 'bar', limit: 50, offset: 50);
      expect(page.items.single.barcode, '12345678');
      expect(page.items.single.hasPhoto('product'), isTrue);
      expect(page.total, 73);
      expect(seen.last, 'GET /admin/products?query=bar&limit=50&offset=50');
      expect((await api.productStats()).products, 73);

      final saved = await api.updateProduct(page.items.single.copyWith(name: 'Bar 2', nutrients: {'kcal': 390}));
      expect(saved!.name, 'Bar 2');
      await api.replaceProductPhoto('12345678', 'nutrition', [0x89, 0x50, 0x4E, 0x47, 0, 0, 0, 0], 'image/png');
      await api.deleteProductPhoto('12345678', 'product');
      await api.deleteProduct('12345678');
      expect(seen, contains('DELETE /admin/products/12345678/photo/product'));
      expect(seen, contains('DELETE /admin/products/12345678'));
      await expectLater(
        api.deleteProduct('99999999'),
        throwsA(isA<ApiException>().having((e) => e.message, 'message', contains('no longer in the database'))),
      );
      expect(api.productPhotoUrl('12345678', 'product'), 'http://127.0.0.1:8017/admin/products/12345678/photo/product');
    });

    test('older server without product endpoints -> plain message', () async {
      final api = HttpAdminApi(
        baseUrl: 'http://127.0.0.1:8017',
        tokenFile: tokenFile,
        client: MockClient((_) async => http.Response(jsonEncode({'detail': 'Not Found'}), 404)),
      );
      await expectLater(
        api.productStats(),
        throwsA(isA<ApiException>().having((e) => e.message, 'm', contains("doesn't support that feature yet"))),
      );
    });
  });

  group('controller', () {
    test('polls stats + list only on the Products tab, searches and pages', () async {
      final api = productApi();
      final c = make(api);
      await c.poll();
      expect(api.productQueries, isEmpty);
      c.activeTab = 4;
      await c.poll();
      expect(c.productStats!.products, 3);
      expect(c.productStats!.photos, 2);
      expect(c.productList.length, 3);
      expect(c.productTotal, 3);
      expect(c.hasNextProductPage, isFalse);
      await c.searchProducts(' fitto ');
      expect(api.productQueries.last.query, 'fitto');
      expect(c.productList.single.barcode, '12345678');
      api.productList = [for (var i = 0; i < 60; i++) ProductInfo(barcode: '${10000000 + i}')];
      await c.searchProducts('');
      expect(c.hasNextProductPage, isTrue);
      await c.productPage(1);
      expect(api.productQueries.last.offset, 50);
      expect(c.productList.length, 10);
      c.dispose();
    });

    test('save, photo replace/delete and delete product update the state', () async {
      final api = productApi();
      final c = make(api)..activeTab = 4;
      await c.poll();
      await c.selectProduct(_oats.barcode);
      expect(c.selectedProduct!.name, 'Rolled oats');

      expect(await c.saveProduct(c.selectedProduct!.copyWith(name: 'Jumbo oats')), 'Saved Jumbo oats.');
      expect(api.productCalls, ['PUT ${_oats.barcode}']);
      expect(c.productList.first.name, 'Jumbo oats');
      await expectLater(
        c.saveProduct(c.selectedProduct!.copyWith(nutrients: {'kcal': 2000})),
        throwsA(isA<ApiException>()),
      );
      expect(api.productCalls.length, 1); // invalid values never sent

      final rev = c.photoRev;
      await c.replaceProductPhoto(c.selectedProduct!, 'ingredients', [0xFF, 0xD8, 0xFF, 1, 2]);
      expect(api.photoUploads.single.mime, 'image/jpeg');
      expect(c.selectedProduct!.hasPhoto('ingredients'), isTrue);
      expect(c.photoRev, rev + 1);
      await expectLater(
        c.replaceProductPhoto(c.selectedProduct!, 'product', utf8.encode('not an image')),
        throwsA(isA<ApiException>().having((e) => e.message, 'm', contains('not a JPEG'))),
      );
      await expectLater(
        c.replaceProductPhoto(c.selectedProduct!, 'product', List.filled(maxProductPhotoBytes + 1, 0)),
        throwsA(isA<ApiException>().having((e) => e.message, 'm', contains('too big'))),
      );
      await c.deleteProductPhoto(c.selectedProduct!, 'nutrition');
      expect(c.selectedProduct!.hasPhoto('nutrition'), isFalse);

      await c.deleteProduct(c.selectedProduct!);
      expect(c.selectedBarcode, isNull);
      expect(api.productList.map((p) => p.barcode), isNot(contains(_oats.barcode)));
      c.dispose();
    });

    test('missing product endpoints never become a global error', () async {
      final api = productApi()..productsMissing = true;
      final c = make(api)..activeTab = 4;
      await c.poll();
      expect(c.error, isNull);
      expect(c.productsError, contains("doesn't support that feature yet"));
      c.dispose();
    });
  });

  group('Products tab UI', () {
    testWidgets('stats strip, table, search and detail with photo slots', (t) async {
      final api = productApi();
      final c = await pumpProducts(t, api);
      expect(find.text('Products'), findsOneWidget);
      expect(find.descendant(of: find.byKey(const Key('stat-products')), matching: find.text('3')), findsOneWidget);
      expect(find.descendant(of: find.byKey(const Key('stat-photos')), matching: find.text('2')), findsOneWidget);
      expect(find.text('Rolled oats'), findsOneWidget);
      expect(find.text('Hilltop'), findsOneWidget);
      expect(find.text('5000112637922'), findsOneWidget);
      expect(find.text('372'), findsOneWidget);
      expect(find.text('Unnamed product'), findsOneWidget);
      expect(find.text('Showing 1-3 of 3'), findsOneWidget);

      await t.enterText(find.byKey(const Key('product-search')), 'fitto');
      await t.pump(const Duration(milliseconds: 400));
      await settle(t);
      expect(find.text('Protein bar'), findsOneWidget);
      expect(find.text('Rolled oats'), findsNothing);
      await t.enterText(find.byKey(const Key('product-search')), 'zzz');
      await t.pump(const Duration(milliseconds: 400));
      await settle(t);
      expect(find.text('Nothing matches "zzz"'), findsOneWidget);
      await t.enterText(find.byKey(const Key('product-search')), '');
      await t.pump(const Duration(milliseconds: 400));
      await settle(t);

      await t.tap(find.byKey(Key('product-${_oats.barcode}')));
      await settle(t);
      expect(c.selectedBarcode, _oats.barcode);
      for (final r in productPhotoRoles) {
        expect(find.byKey(Key('slot-$r')), findsOneWidget);
      }
      expect(find.byKey(const Key('photo-nutrition')), findsOneWidget);
      expect(find.byKey(const Key('photo-ingredients')), findsNothing);
      expect(find.text('No photo yet'), findsOneWidget);
      expect(find.byKey(const Key('delete-photo-ingredients')), findsNothing);
      // detail panel is right of the table
      expect(
        t.getRect(find.byKey(const Key('slot-nutrition'))).left,
        greaterThan(t.getRect(find.text('Hilltop').first).right),
      );

      await t.tap(find.byKey(const Key('photo-nutrition')));
      await t.pumpAndSettle();
      expect(find.byTooltip('Close'), findsOneWidget);
      await t.tap(find.byTooltip('Close'));
      await t.pumpAndSettle();
    });

    testWidgets('edit + save via PUT, plain-language validation', (t) async {
      final api = productApi();
      final c = await pumpProducts(t, api, size: const Size(1200, 1400));
      await t.tap(find.byKey(Key('product-${_oats.barcode}')));
      await settle(t);
      final save = find.byKey(const Key('save-product'));
      expect(t.widget<ButtonStyleButton>(save).onPressed, isNull); // nothing changed yet

      await t.enterText(find.byKey(const Key('field-kcal')), 'lots');
      await t.pump();
      await t.ensureVisible(save);
      await t.tap(save);
      await settle(t);
      expect(find.textContaining('Calories (kcal) must be a number'), findsOneWidget);
      expect(api.productCalls, isEmpty);

      await t.enterText(find.byKey(const Key('field-kcal')), '950');
      await t.tap(save);
      await settle(t);
      expect(find.textContaining('between 0 and 900'), findsOneWidget);
      expect(api.productCalls, isEmpty);

      await t.enterText(find.byKey(const Key('field-kcal')), '365,5');
      await t.enterText(find.byKey(const Key('field-name')), 'Jumbo oats');
      await t.tap(save);
      await settle(t);
      expect(api.productCalls, ['PUT ${_oats.barcode}']);
      expect(api.productList.first.kcal, 365.5);
      expect(api.productList.first.name, 'Jumbo oats');
      expect(find.text('Saved Jumbo oats.'), findsOneWidget);
      expect(c.productList.first.name, 'Jumbo oats');
    });

    testWidgets('replace and delete photos, delete product with confirm', (t) async {
      final old = pickPhotoFile;
      pickPhotoFile = () async => [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 1];
      addTearDown(() => pickPhotoFile = old);
      final api = productApi();
      final c = await pumpProducts(t, api, size: const Size(1200, 1400));
      await t.tap(find.byKey(Key('product-${_oats.barcode}')));
      await settle(t);

      await t.tap(find.byKey(const Key('replace-ingredients')));
      await settle(t);
      expect(api.photoUploads.single, (barcode: _oats.barcode, role: 'ingredients', bytes: 9, mime: 'image/png'));
      expect(find.text('Ingredients photo replaced.'), findsOneWidget);
      expect(find.byKey(const Key('photo-ingredients')), findsOneWidget);

      pickPhotoFile = () async => utf8.encode('hello');
      await t.tap(find.byKey(const Key('replace-product')));
      await settle(t);
      expect(find.text('That file is not a JPEG, PNG or WebP photo.'), findsOneWidget);
      expect(api.photoUploads.length, 1);

      await t.tap(find.byKey(const Key('delete-photo-nutrition')));
      await t.pumpAndSettle();
      expect(find.text('Delete the Nutrition table photo?'), findsOneWidget);
      await t.tap(find.byKey(const Key('confirm-delete-photo')));
      await settle(t);
      expect(api.productCalls, ['DELETE ${_oats.barcode}/nutrition']);
      expect(find.byKey(const Key('photo-nutrition')), findsNothing);

      final del = find.byKey(const Key('delete-product'));
      await t.ensureVisible(del);
      await t.tap(del);
      await t.pumpAndSettle();
      await t.tap(find.text('Cancel'));
      await t.pumpAndSettle();
      expect(api.productList.length, 3);
      await t.tap(del);
      await t.pumpAndSettle();
      await t.tap(find.byKey(const Key('confirm-delete-product')));
      await settle(t);
      expect(api.productCalls.last, 'DELETE ${_oats.barcode}');
      expect(c.selectedBarcode, isNull);
      expect(find.text('Rolled oats'), findsNothing);
    });

    testWidgets('empty database and older server are plain language', (t) async {
      final api = productApi()..productList = [];
      final c = await pumpProducts(t, api);
      expect(find.text('No products yet'), findsOneWidget);
      api.productsMissing = true;
      await t.runAsync(c.loadProducts);
      await t.pumpAndSettle();
      expect(find.text("Couldn't load products"), findsOneWidget);
      expect(find.textContaining("doesn't support that feature yet"), findsOneWidget);
      expect(find.byKey(const Key('error-banner')), findsNothing);
    });

    testWidgets('dark mode and the 900x600 minimum window', (t) async {
      final c = await pumpProducts(t, productApi(), mode: ThemeMode.dark, size: const Size(900, 600));
      await t.tap(find.byKey(Key('product-${_oats.barcode}')));
      await settle(t);
      expect(c.selectedProduct, isNotNull);
      expect(Theme.of(t.element(find.byKey(const Key('slot-product')))).brightness, Brightness.dark);
      expect(find.text('Rolled oats'), findsWidgets); // overflow would fail the test
    });

    testWidgets('Users tab shows contribution totals (numbers only)', (t) async {
      t.view.physicalSize = const Size(1100, 760);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      final api = productApi();
      final c = make(api);
      await t.pumpWidget(
        GymBuddyServerApp(
          home: ServerHome(controller: c, paths: const RepoPaths(r'C:\Repo'), autoStartPolling: false),
        ),
      );
      await t.runAsync(c.poll);
      await t.tap(find.text('Users'));
      await t.pumpAndSettle();
      await t.runAsync(c.poll);
      await t.pump();
      await t.runAsync(() => c.selectUser('u1'));
      await t.pumpAndSettle();
      expect(find.text('Contributed 12 products, 31 photos'), findsOneWidget);
      await t.runAsync(() => c.selectUser('u2'));
      await t.pumpAndSettle();
      expect(find.text('No contributions to the product database yet'), findsOneWidget);
    });
  });
}
