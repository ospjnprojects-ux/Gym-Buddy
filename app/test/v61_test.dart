import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gymbuddy/db.dart';
import 'package:gymbuddy/food_model.dart';
import 'package:gymbuddy/guided_capture.dart';
import 'package:gymbuddy/guided_flow.dart';
import 'package:gymbuddy/off_api.dart';
import 'package:gymbuddy/product_store.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

String _tmp(String name) =>
    '${Directory.systemTemp.createTempSync('gb61_').path}${Platform.pathSeparator}$name.db';

OffProduct _bar({double? kcal = 400, String source = sourceOff}) => OffProduct(
  barcode: '12345678',
  name: 'Bar',
  brands: 'Acme',
  kcal100: kcal,
  protein100: 10,
  source: source,
);

/// Records calls; answers from a script of status codes.
class _FakeTransport implements ProductTransport {
  _FakeTransport({this.post = const [], this.put = const []});
  List<int> post, put;
  final posts = <Map<String, dynamic>>[];
  final puts = <String>[];
  int _pi = 0, _ui = 0;

  @override
  Future<int> postProduct(Map<String, dynamic> body) async {
    posts.add(body);
    return _pi < post.length ? post[_pi++] : 200;
  }

  @override
  Future<int> putPhoto(String barcode, String role, File file) async {
    puts.add('$barcode/$role');
    return _ui < put.length ? put[_ui++] : 200;
  }
}

void main() {
  group('guided flow state machine', () {
    GuidedFlow flow({bool ask = true, bool labels = false, OffProduct? p}) =>
        GuidedFlow(product: p ?? _bar(), askPhotos: ask, labelsOnly: labels);

    test('happy path: lookup -> 3 photos -> confirm -> saved', () {
      final f = flow();
      expect(f.steps, CaptureStep.values);
      expect(f.canBack, isFalse);
      f.next();
      expect((f.step, f.role), (CaptureStep.nutrition, 'nutrition'));
      expect(f.takePhoto('n.jpg'), isNull); // photo steps advance by themselves
      expect(f.step, CaptureStep.ingredients);
      f.takePhoto('i.jpg');
      expect(f.step, CaptureStep.ingredients); // waits for the optional text
      expect(f.takePhoto('i2.jpg'), 'i.jpg'); // retake returns the replaced file
      f.next();
      f.takePhoto('p.jpg');
      expect(f.step, CaptureStep.confirm);
      f.next();
      expect(f.end, FlowEnd.saved);
      expect(f.result().photos, {'nutrition': 'n.jpg', 'ingredients': 'i2.jpg', 'product': 'p.jpg'});
      // Finished: nothing moves any more.
      f.back();
      expect(f.cancel(), isEmpty);
      expect(f.skip(), isEmpty);
      expect(f.end, FlowEnd.saved);
    });

    test('skip drops only this step\'s new photo; back works from every later step', () {
      final f = flow()..next();
      f.takePhoto('n.jpg');
      f.back();
      expect(f.step, CaptureStep.nutrition);
      expect(f.skip(), ['n.jpg']);
      expect(f.step, CaptureStep.ingredients);
      expect(f.skip(), isEmpty);
      expect(f.skip(), isEmpty);
      expect(f.step, CaptureStep.confirm);
      for (var i = 4; i > 0; i--) {
        expect(f.canBack, isTrue);
        f.back();
        expect(f.index, i - 1);
      }
      expect(f.canBack, isFalse);
      f.back();
      expect(f.index, 0);
    });

    test('skip on confirm keeps the product without an entry', () {
      final f = flow(ask: false);
      expect(f.steps, [CaptureStep.lookup, CaptureStep.confirm]);
      f.skip();
      expect(f.step, CaptureStep.confirm);
      f.skip();
      expect(f.end, FlowEnd.productOnly);
    });

    test('Enter manually from any step keeps everything captured', () {
      for (var at = 0; at < CaptureStep.values.length; at++) {
        final f = flow()..newPhotos['nutrition'] = 'n.jpg';
        f.index = at;
        f.edited = true;
        final photos = Map.of(f.newPhotos);
        f.manual();
        expect(f.end, FlowEnd.manual, reason: 'step $at');
        expect(f.result().photos, photos);
        expect(f.changed, isTrue);
      }
    });

    test('cancel returns every new photo, needs confirm only with photos', () {
      final f = flow()..next();
      expect(f.cancelNeedsConfirm, isFalse);
      f.takePhoto('n.jpg');
      f.takePhoto('i.jpg');
      expect(f.cancelNeedsConfirm, isTrue);
      expect(f.cancel()..sort(), ['i.jpg', 'n.jpg']);
      expect(f.end, FlowEnd.cancelled);
      expect(f.newPhotos, isEmpty);
      expect(flow().cancel(), isEmpty);
    });

    test('saved photos: offer Use saved / Retake; using saved keeps them', () {
      final p = _bar()..photos['nutrition'] = 'old.jpg';
      final f = flow(p: p)..next();
      expect(f.offerSaved, isTrue);
      expect(f.photoFor('nutrition'), 'old.jpg');
      f.next(); // use saved
      expect(f.step, CaptureStep.ingredients);
      f.back();
      f.takePhoto('new.jpg'); // retake
      expect(f.result().photos['nutrition'], 'new.jpg');
    });

    test('labels only: three photo steps, last one finishes product-only', () {
      final f = flow(labels: true);
      expect(f.steps.first, CaptureStep.nutrition);
      f.takePhoto('n.jpg');
      f.next();
      f.takePhoto('p.jpg');
      expect(f.end, FlowEnd.productOnly);
    });
  });

  group('consent', () {
    test('dialog only when unknown / not now; upload only when allowed', () async {
      SharedPreferences.setMockInitialValues({});
      expect(await ProductPrefs.consent(), ShareConsent.unknown);
      expect(await ProductPrefs.askPhotos(), isTrue);
      expect(
        ShareConsent.values.map((c) => (consentNeedsDialog(c), mayUpload(c))),
        [(true, false), (false, true), (true, false), (false, false)],
      );
      await ProductPrefs.setConsent(ShareConsent.never);
      expect(await ProductPrefs.consent(), ShareConsent.never);
      SharedPreferences.setMockInitialValues({ProductPrefs.kConsent: 'junk'});
      expect(await ProductPrefs.consent(), ShareConsent.unknown);
    });

    test('consent text names metadata and what is not shared', () {
      expect(consentText, contains('metadata'));
      expect(consentText, contains('NOT shared: your diary, amounts, meals, times or your name'));
      expect(consentText, contains('does not record which products'));
    });
  });

  group('lookup chain', () {
    Future<OffLookup> offFound(String b) async => (status: OffStatus.found, product: _bar());
    Future<OffLookup> offMissing(String b) async => (status: OffStatus.notFound, product: null);
    Future<OffLookup> offOffline(String b) async => (status: OffStatus.offline, product: null);

    test('cache hit with nutrition: no network at all', () async {
      final calls = <String>[];
      final r = await lookupChain(
        '12345678',
        cache: (_) async => _bar(),
        off: (b) async {
          calls.add('off');
          return offFound(b);
        },
        server: (_) async {
          calls.add('server');
          return null;
        },
      );
      expect((r.origin, r.status), (LookupOrigin.cache, OffStatus.found));
      expect(calls, isEmpty);
    });

    test('order cache -> OFF -> server; server only when OFF has no nutrition', () async {
      final calls = <String>[];
      Future<OffProduct?> cache(String _) async {
        calls.add('cache');
        return null;
      }

      Future<OffProduct?> server(String _) async {
        calls.add('server');
        return OffProduct.fromServerJson('12345678', {
          'name': 'Server bar',
          'nutrients': {'kcal': 380, 'sugars': 30},
          'ingredients_text': 'oats',
        });
      }

      var r = await lookupChain('12345678', cache: cache, off: (b) async {
        calls.add('off');
        return offFound(b);
      }, server: server);
      expect(calls, ['cache', 'off']);
      expect(r.origin, LookupOrigin.off);

      calls.clear();
      r = await lookupChain('12345678', cache: cache, off: (b) async {
        calls.add('off');
        return (status: OffStatus.noNutrition, product: _bar(kcal: null));
      }, server: server);
      expect(calls, ['cache', 'off', 'server']);
      // OFF name kept, server fills only empty fields.
      expect((r.product!.name, r.product!.kcal100, r.product!.more['sugars']), ('Bar', 380, 30));
      expect((r.origin, r.status), (LookupOrigin.server, OffStatus.found));

      r = await lookupChain('12345678', cache: cache, off: offMissing, server: server);
      expect((r.product!.name, r.origin), ('Server bar', LookupOrigin.server));
    });

    test('OFF already answered for a cached OFF product: not asked again', () async {
      var offCalls = 0;
      final r = await lookupChain(
        '12345678',
        cache: (_) async => _bar(kcal: null),
        off: (b) async {
          offCalls++;
          return offFound(b);
        },
        server: (_) async => null,
      );
      expect((offCalls, r.status, r.origin), (0, OffStatus.noNutrition, LookupOrigin.cache));
    });

    test('slow or failing server is skipped silently after the timeout', () async {
      final sw = Stopwatch()..start();
      var r = await lookupChain(
        '12345678',
        cache: (_) async => null,
        off: offOffline,
        server: (_) => Completer<OffProduct?>().future, // never answers
        serverTimeout: const Duration(milliseconds: 50),
      );
      expect(sw.elapsed, lessThan(const Duration(seconds: 20)));
      expect((r.status, r.product, r.origin), (OffStatus.offline, null, LookupOrigin.none));
      r = await lookupChain(
        '12345678',
        cache: (_) async => throw StateError('no db'),
        off: offMissing,
        server: (_) async => throw const SocketException('down'),
      );
      expect(r.status, OffStatus.notFound);
    });
  });

  group('product data + nutrient math', () {
    test('OFF parse keeps the extra nutrients; portion math per 100 g', () {
      final p = parseOffResponse('12345678', {
        'status': 'success',
        'product': {
          'product_name': 'Bar',
          'nutriments': {
            'energy-kcal_100g': 400,
            'proteins_100g': 10,
            'sugars_100g': 30,
            'salt_100g': 0.5,
            'saturated-fat_100g': 2,
          },
        },
      }).product!;
      expect((p.more['sugars'], p.more['salt'], p.more['sat_fat'], p.more['fiber']), (30, 0.5, 2, null));
      final x = portionFor(p, 45);
      expect((x.kcal, x.protein, x.carbs), (180, 4.5, null));
    });

    test('server JSON carries product facts only, with a name fallback', () {
      final p = OffProduct(barcode: '87654321', source: productSourceUser)
        ..setNutrient('kcal', 120)
        ..setNutrient('fiber', 3)
        ..ingredientsText = 'water, oats'
        ..photos['product'] = 'x.jpg'
        ..shareState = sharePending;
      final j = p.toServerJson();
      expect(j.keys.toSet(), {
        'barcode', 'name', 'brand', 'quantity', 'serving_size_g', 'nutrients', //
        'ingredients_text', 'source',
      });
      expect(j['name'], 'Unnamed product 87654321');
      expect((j['nutrients'] as Map).keys, nutrientKeys);
      expect((j['nutrients'] as Map)['fiber'], 3);
      final back = OffProduct.fromServerJson('87654321', jsonDecode(jsonEncode(j)))!;
      expect((back.kcal100, back.ingredientsText, back.source), (120, 'water, oats', productSourceUser));
      expect(OffProduct.fromServerJson('1', 'nope'), isNull);
    });

    test('fillFrom never overwrites, reports additions', () {
      final a = _bar()..ingredientsText = 'mine';
      expect(a.fillFrom(OffProduct(barcode: 'x', name: 'Other', kcal100: 1, ingredientsText: 'theirs')), isFalse);
      expect((a.name, a.kcal100, a.ingredientsText), ('Bar', 400, 'mine'));
      expect(a.fillFrom(OffProduct(barcode: 'x')..setNutrient('salt', 1)), isTrue);
    });
  });

  group('v7 database + share queue', () {
    setUpAll(() {
      sqfliteFfiInit();
      databaseFactory = databaseFactoryFfi;
    });

    test('v6 -> v7 extends the product cache and keeps cached products', () async {
      final file = _tmp('v6to7');
      final v6 = await openDatabase(
        file,
        version: 6,
        onCreate: (db, _) async {
          await db.execute('CREATE TABLE workouts(status TEXT, start_at TEXT, end_at TEXT)');
          await db.execute(
            'CREATE TABLE food_products(barcode TEXT PRIMARY KEY, json TEXT NOT NULL, fetched_at TEXT NOT NULL)',
          );
        },
      );
      await v6.insert('food_products', {
        'barcode': '12345678',
        'json': jsonEncode({'barcode': '12345678', 'name': 'Bar', 'kcal100': 400, 'protein100': 10}),
        'fetched_at': '2026-10-01T00:00:00Z',
      });
      await v6.close();
      final db = await openGymDb(file);
      expect(await db.getVersion(), dbVersion);
      final cols = (await db.rawQuery('PRAGMA table_info(food_products)')).map((c) => c['name']);
      expect(cols, containsAll(['ingredients_text', 'kcal_100g', 'sat_fat_100g', 'photo_nutrition', 'shared_at', 'share_state']));
      final p = productFromRow((await db.query('food_products')).single)!;
      expect((p.name, p.kcal100, p.shareState), ('Bar', 400, ''));
      expect(p.photos, isEmpty);
      await db.close();
      await File(file).delete();
    });

    test('v1 -> v7 jump still works', () async {
      final file = _tmp('v1to7');
      final v1 = await openDatabase(
        file,
        version: 1,
        onCreate: (db, _) => db.execute(
          '''CREATE TABLE notes(id TEXT PRIMARY KEY, title TEXT NOT NULL DEFAULT '',
          body TEXT NOT NULL DEFAULT '', updated_at TEXT NOT NULL,
          deleted INTEGER NOT NULL DEFAULT 0, dirty INTEGER NOT NULL DEFAULT 1)''',
        ),
      );
      await v1.insert('notes', {'id': 'n1', 'title': 'Hi', 'updated_at': '2026-01-01T00:00:00Z'});
      await v1.close();
      final db = await openGymDb(file);
      expect((await db.query('notes')).single['title'], 'Hi');
      final cols = (await db.rawQuery('PRAGMA table_info(food_products)')).map((c) => c['name']);
      expect(cols, containsAll(['photo_product', 'photos_shared', 'share_state']));
      await db.close();
      await File(file).delete();
    });

    test('share queue: photos after POST only, idempotent, retries, stops on 429', () async {
      SharedPreferences.setMockInitialValues({});
      await databaseFactory.deleteDatabase('${await getDatabasesPath()}/gymbuddy.db');
      final dir = Directory.systemTemp.createTempSync('gb61p_');
      ProductStore.dirOverride = dir.path;
      Future<String> photo(String role) async {
        final src = File('${dir.path}/tmp_$role.jpg')..writeAsBytesSync([0xFF, 0xD8, 0xFF, 1]);
        return ProductStore.adoptPhoto(src.path, '12345678', role);
      }

      final p = _bar(source: productSourceUser)
        ..photos['nutrition'] = await photo('nutrition')
        ..photos['product'] = await photo('product');
      await ProductStore.saveCaptured(p, share: true);
      final other = OffProduct(barcode: '87654321');
      await ProductStore.saveCaptured(other, share: true);
      expect(await ProductStore.pendingCount(), 2);

      // Network down: nothing is lost, no photo sent without its product.
      var t = _FakeTransport(post: [-1, -1]);
      expect(await ProductStore.run(t), contains('2 waiting'));
      expect(t.puts, isEmpty);
      expect(await ProductStore.pendingCount(), 2);

      // Rate limited on the first product: stop, everything waits.
      t = _FakeTransport(post: [429]);
      await ProductStore.run(t);
      expect(t.posts.length, 1);
      expect(t.puts, isEmpty);
      expect(await ProductStore.pendingCount(), 2);

      // One photo fails: product stays pending, only that photo is retried.
      t = _FakeTransport(put: [200, 500, 500]);
      final msg = await ProductStore.run(t);
      expect(t.puts, ['12345678/nutrition', '12345678/product']);
      expect(msg, startsWith('Shared 1 product, 1 photo'));
      final body = t.posts.firstWhere((b) => b['barcode'] == '12345678');
      expect(body.keys, isNot(contains('user_id')));
      expect(jsonEncode(t.posts), isNot(contains('device')));
      expect(t.posts.firstWhere((b) => b['barcode'] == '87654321')['name'], 'Unnamed product 87654321');

      t = _FakeTransport();
      await ProductStore.run(t);
      expect(t.puts, ['12345678/product']);
      expect(await ProductStore.pendingCount(), 0);
      final shared = (await FoodDb.instance.cachedProduct('12345678'))!;
      expect((shared.shareState, shared.sharedAt != null), (shareDone, true));
      expect(shared.photosShared, {'nutrition', 'product'});

      // Idempotent: a second run sends nothing.
      t = _FakeTransport();
      expect(await ProductStore.run(t), '');
      expect(t.posts, isEmpty);
      expect(t.puts, isEmpty);

      // Invalid data is never retried.
      await ProductStore.saveCaptured(OffProduct(barcode: '11112222'), share: true);
      t = _FakeTransport(post: [422]);
      await ProductStore.run(t);
      expect((await FoodDb.instance.cachedProduct('11112222'))!.shareState, shareFailed);

      // Without consent the sync step uploads nothing.
      await ProductStore.saveCaptured(OffProduct(barcode: '33334444'), share: true);
      expect(await ProductStore.syncStep(), '');
      expect(await ProductStore.pendingCount(), 1);

      // A lookup result never wipes local photos / share state.
      await FoodDb.instance.cacheProduct(_bar(kcal: 999)..ingredientsText = 'oats');
      final kept = (await FoodDb.instance.cachedProduct('12345678'))!;
      expect((kept.kcal100, kept.ingredientsText, kept.photos.length, kept.shareState), (400, 'oats', 2, shareDone));

      // Retaking a photo deletes the replaced file.
      final oldFile = kept.photos['product']!;
      kept.photos['product'] = await photo('product');
      await ProductStore.saveCaptured(kept, share: false);
      expect(File('${dir.path}/$oldFile').existsSync(), isFalse);
    });
  });

  group('guided capture sheet', () {
    Future<void> open(WidgetTester tester, ChainResult r, {bool ask = true}) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: GuidedCaptureSheet(
              barcode: '12345678',
              date: '2026-10-06',
              askPhotos: ask,
              lookup: (_) async => r,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
    }

    testWidgets('lookup step autofills nutrients and shows every button', (tester) async {
      await open(tester, (status: OffStatus.found, product: _bar(), origin: LookupOrigin.off));
      expect(find.text('Found on Open Food Facts'), findsOneWidget);
      expect(find.text(OffApi.attribution), findsOneWidget);
      final kcal = tester.widget<TextField>(find.byKey(const ValueKey('nutrient-kcal')));
      expect(kcal.controller!.text, '400');
      for (final k in ['back', 'skip', 'manual', 'cancel', 'primary']) {
        expect(find.byKey(ValueKey('guided-$k')), findsOneWidget, reason: k);
      }
      expect(tester.widget<TextButton>(find.byKey(const ValueKey('guided-back'))).onPressed, isNull);
      expect(find.byKey(const ValueKey('dot-4')), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('guided-primary')));
      await tester.pumpAndSettle();
      expect(find.text('Photo of the NUTRITION TABLE'), findsOneWidget);
      expect(find.text('Take photo'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('guided-skip')));
      await tester.pumpAndSettle();
      expect(find.text('Photo of the INGREDIENTS'), findsOneWidget);
      expect(find.byKey(const ValueKey('guided-ingredients')), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('guided-back')));
      await tester.pumpAndSettle();
      expect(find.text('Photo of the NUTRITION TABLE'), findsOneWidget);
    });

    testWidgets('setting off: lookup then confirm with computed calories', (tester) async {
      await open(tester, (status: OffStatus.found, product: _bar(), origin: LookupOrigin.off), ask: false);
      expect(find.byKey(const ValueKey('dot-1')), findsOneWidget);
      expect(find.byKey(const ValueKey('dot-2')), findsNothing);
      await tester.tap(find.byKey(const ValueKey('guided-primary')));
      await tester.pumpAndSettle();
      expect(find.text('Save'), findsOneWidget);
      expect(find.text('400'), findsOneWidget); // 100 g of 400 kcal/100 g
    });

    testWidgets('not found: says so and keeps the fields empty for typing', (tester) async {
      await open(tester, (status: OffStatus.notFound, product: null, origin: LookupOrigin.none));
      expect(find.textContaining('not known yet'), findsOneWidget);
      expect(find.text(OffApi.attribution), findsNothing);
    });
  });
}
