// 0.11.0 (ADDENDUM V) travel time: request shapes of the three providers,
// response parsing, failure mapping, the call budget and the service
// fallbacks. Every call goes to a fake HTTP client; time is injected.
import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:gymbuddy/gym.dart';
import 'package:gymbuddy/travel/travel_models.dart';
import 'package:gymbuddy/travel/travel_providers.dart';
import 'package:gymbuddy/travel/travel_service.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

const LatLon home = (lat: 28.60, lon: 77.20);
const LatLon gym = (lat: 28.6139, lon: 77.2090);

/// "Now" for the providers (Thursday 8 Oct 2026, 18:00 local).
final clockNow = DateTime(2026, 10, 8, 18);

class Recorder {
  final requests = <http.Request>[];
}

MockClient client(Recorder rec, int status, Object body, {Map<String, String>? headers}) {
  return MockClient((req) async {
    rec.requests.add(req);
    return http.Response(body is String ? body : jsonEncode(body), status, headers: headers ?? const {'content-type': 'application/json'});
  });
}

Future<TravelEstimate> mapbox(http.Client c, {TravelMode mode = TravelMode.driving, Duration? timeout}) =>
    MapboxDirections(apiKey: 'KEY', client: c, clock: () => clockNow, timeout: timeout ?? travelTimeout)
        .estimate(from: home, to: gym, mode: mode, departAt: clockNow);

Future<TravelEstimate> tomtom(http.Client c, {TravelMode mode = TravelMode.driving, DateTime? depart}) =>
    TomTomRouting(apiKey: 'KEY', client: c, clock: () => clockNow)
        .estimate(from: home, to: gym, mode: mode, departAt: depart ?? clockNow);

Future<TravelEstimate> google(http.Client c, {TravelMode mode = TravelMode.driving, DateTime? depart}) =>
    GoogleRoutes(apiKey: 'KEY', client: c, clock: () => clockNow)
        .estimate(from: home, to: gym, mode: mode, departAt: depart ?? clockNow);

Matcher fails(TravelFailure f) => throwsA(isA<TravelException>().having((e) => e.failure, 'failure', f));

void main() {
  group('Mapbox Directions', () {
    test('driving uses driving-traffic with the token, lon,lat order', () async {
      final rec = Recorder();
      final e = await mapbox(client(rec, 200, {'code': 'Ok', 'routes': [{'duration': 1320.0, 'distance': 9000}]}));
      expect(e.minutes, 22);
      expect(e.trafficAware, isTrue);
      expect(e.source, 'mapbox');
      final r = rec.requests.single;
      expect(r.method, 'GET');
      expect(r.url.host, 'api.mapbox.com');
      expect(r.url.path, '/directions/v5/mapbox/driving-traffic/77.2,28.6;77.209,28.6139');
      expect(r.url.queryParameters['access_token'], 'KEY');
      expect(r.url.scheme, 'https');
    });
    test('walking and cycling profiles are not traffic aware', () async {
      for (final m in [TravelMode.walking, TravelMode.cycling]) {
        final rec = Recorder();
        final e = await mapbox(client(rec, 200, {'code': 'Ok', 'routes': [{'duration': 600}]}), mode: m);
        expect(e.trafficAware, isFalse);
        expect(rec.requests.single.url.path, contains('/mapbox/${m.name}/'));
      }
    });
    test('seconds round up to whole minutes, at least 1', () async {
      Future<int> mins(num s) async =>
          (await mapbox(client(Recorder(), 200, {'code': 'Ok', 'routes': [{'duration': s}]}))).minutes;
      expect(await mins(1321), 23);
      expect(await mins(5), 1);
      expect(await mins(0), 1);
    });
    test('failure mapping', () async {
      Future<TravelEstimate> with_(int status, Object body) => mapbox(client(Recorder(), status, body));
      await expectLater(with_(401, {'message': 'Not Authorized - Invalid Token'}), fails(TravelFailure.unauthorized));
      await expectLater(with_(403, {}), fails(TravelFailure.unauthorized));
      await expectLater(with_(429, {'message': 'Rate limit'}), fails(TravelFailure.quota));
      await expectLater(with_(422, {'code': 'InvalidInput'}), fails(TravelFailure.badRequest));
      await expectLater(with_(503, 'down'), fails(TravelFailure.server));
      await expectLater(with_(200, 'not json'), fails(TravelFailure.badResponse));
      await expectLater(with_(200, [1, 2]), fails(TravelFailure.badResponse));
      await expectLater(with_(200, {'code': 'Ok', 'routes': []}), fails(TravelFailure.badResponse));
      await expectLater(with_(200, {'code': 'Ok', 'routes': [{'duration': 'x'}]}), fails(TravelFailure.badResponse));
      await expectLater(with_(200, {'code': 'NoRoute'}), fails(TravelFailure.noRoute));
      await expectLater(with_(200, {'code': 'InvalidInput'}), fails(TravelFailure.badRequest));
    });
    test('transport errors: network and timeout', () async {
      await expectLater(
        mapbox(MockClient((_) async => throw http.ClientException('offline'))),
        fails(TravelFailure.network),
      );
      await expectLater(
        mapbox(MockClient((_) async => throw TimeoutException('slow'))),
        fails(TravelFailure.timeout),
      );
    });
    testWidgets('a request that never answers times out after 6 s (fake time)', (tester) async {
      expect(travelTimeout, const Duration(seconds: 6));
      Object? error;
      final never = Completer<http.Response>();
      mapbox(MockClient((_) => never.future)).then<void>((_) {}, onError: (Object e) {
        error = e;
      });
      await tester.pump(const Duration(seconds: 5));
      expect(error, isNull);
      await tester.pump(const Duration(seconds: 2));
      expect(error, isA<TravelException>().having((e) => e.failure, 'failure', TravelFailure.timeout));
    });
  });

  group('TomTom Routing', () {
    final ok = {
      'routes': [
        {'summary': {'lengthInMeters': 9000, 'travelTimeInSeconds': 1500, 'trafficDelayInSeconds': 120}},
      ],
    };
    test('car with traffic, lat,lon order and a future departAt', () async {
      final rec = Recorder();
      final depart = clockNow.add(const Duration(minutes: 30));
      final e = await tomtom(client(rec, 200, ok), depart: depart);
      expect(e.minutes, 25);
      expect(e.trafficAware, isTrue);
      expect(e.source, 'tomtom');
      final r = rec.requests.single;
      expect(r.method, 'GET');
      expect(r.url.host, 'api.tomtom.com');
      expect(r.url.path, '/routing/1/calculateRoute/28.6,77.2:28.6139,77.209/json');
      final q = r.url.queryParameters;
      expect(q['key'], 'KEY');
      expect(q['traffic'], 'true');
      expect(q['travelMode'], 'car');
      expect(q['routeType'], 'fastest');
      expect(DateTime.parse(q['departAt']!), depart.toUtc());
    });
    test('a departure that is now or past is left out (live traffic)', () async {
      final rec = Recorder();
      await tomtom(client(rec, 200, ok), depart: clockNow.subtract(const Duration(minutes: 5)));
      await tomtom(client(rec, 200, ok));
      expect(rec.requests.every((r) => !r.url.queryParameters.containsKey('departAt')), isTrue);
    });
    test('pedestrian and bicycle: no traffic, no departAt', () async {
      final rec = Recorder();
      final depart = clockNow.add(const Duration(hours: 1));
      final w = await tomtom(client(rec, 200, ok), mode: TravelMode.walking, depart: depart);
      final b = await tomtom(client(rec, 200, ok), mode: TravelMode.cycling, depart: depart);
      expect(w.trafficAware, isFalse);
      expect(b.trafficAware, isFalse);
      expect(rec.requests[0].url.queryParameters['travelMode'], 'pedestrian');
      expect(rec.requests[1].url.queryParameters['travelMode'], 'bicycle');
      expect(rec.requests.every((r) => r.url.queryParameters['traffic'] == 'false' && !r.url.queryParameters.containsKey('departAt')), isTrue);
    });
    test('failure mapping', () async {
      Future<TravelEstimate> with_(int status, Object body) => tomtom(client(Recorder(), status, body));
      await expectLater(with_(403, {'error': 'Forbidden'}), fails(TravelFailure.unauthorized));
      await expectLater(with_(401, {}), fails(TravelFailure.unauthorized));
      await expectLater(with_(429, {}), fails(TravelFailure.quota));
      await expectLater(with_(400, {'error': {'description': 'bad'}}), fails(TravelFailure.badRequest));
      await expectLater(with_(500, 'x'), fails(TravelFailure.server));
      await expectLater(with_(200, '<html>'), fails(TravelFailure.badResponse));
      await expectLater(with_(200, {'routes': []}), fails(TravelFailure.noRoute));
      await expectLater(with_(200, {'routes': [{'summary': {}}]}), fails(TravelFailure.badResponse));
      await expectLater(with_(200, {'routes': [{'summary': {'travelTimeInSeconds': -4}}]}), fails(TravelFailure.badResponse));
    });
  });

  group('Google Routes', () {
    final ok = {
      'routes': [
        {'duration': '1320s', 'staticDuration': '1100s', 'distanceMeters': 9000},
      ],
    };
    test('POST computeRoutes: key + field mask headers, TRAFFIC_AWARE, departureTime', () async {
      final rec = Recorder();
      final depart = clockNow.add(const Duration(minutes: 10));
      final e = await google(client(rec, 200, ok), depart: depart);
      expect(e.minutes, 22);
      expect(e.trafficAware, isTrue);
      expect(e.source, 'google');
      final r = rec.requests.single;
      expect(r.method, 'POST');
      expect(r.url.toString(), 'https://routes.googleapis.com/directions/v2:computeRoutes');
      expect(r.headers['X-Goog-Api-Key'], 'KEY');
      expect(r.headers['X-Goog-FieldMask'], contains('routes.duration'));
      expect(r.headers['content-type'], contains('application/json'));
      final body = jsonDecode(r.body) as Map;
      expect(body['travelMode'], 'DRIVE');
      expect(body['routingPreference'], 'TRAFFIC_AWARE');
      expect(DateTime.parse(body['departureTime'] as String), depart.toUtc());
      expect(body['origin'], {
        'location': {'latLng': {'latitude': 28.6, 'longitude': 77.2}},
      });
      expect(body['destination'], {
        'location': {'latLng': {'latitude': 28.6139, 'longitude': 77.209}},
      });
      // The key is a header, never part of the URL or the body.
      expect(r.url.toString(), isNot(contains('KEY')));
      expect(r.body, isNot(contains('KEY')));
    });
    test('walking and cycling: no routing preference, no departure time', () async {
      for (final m in [TravelMode.walking, TravelMode.cycling]) {
        final rec = Recorder();
        final e = await google(client(rec, 200, ok), mode: m, depart: clockNow.add(const Duration(hours: 1)));
        expect(e.trafficAware, isFalse);
        final body = jsonDecode(rec.requests.single.body) as Map;
        expect(body['travelMode'], m == TravelMode.walking ? 'WALK' : 'BICYCLE');
        expect(body.containsKey('routingPreference'), isFalse);
        expect(body.containsKey('departureTime'), isFalse);
      }
    });
    test('a past departure is omitted', () async {
      final rec = Recorder();
      await google(client(rec, 200, ok), depart: clockNow.subtract(const Duration(minutes: 3)));
      expect((jsonDecode(rec.requests.single.body) as Map).containsKey('departureTime'), isFalse);
    });
    test('fractional seconds parse', () async {
      final e = await google(client(Recorder(), 200, {'routes': [{'duration': '90.5s'}]}));
      expect(e.minutes, 2);
    });
    test('failure mapping', () async {
      Future<TravelEstimate> with_(int status, Object body) => google(client(Recorder(), status, body));
      Map<String, Object?> err(int code, String status, [String msg = '']) => {
        'error': {'code': code, 'status': status, 'message': msg},
      };
      await expectLater(with_(400, err(400, 'INVALID_ARGUMENT', 'API key not valid. Please pass a valid API key.')), fails(TravelFailure.unauthorized));
      await expectLater(with_(403, err(403, 'PERMISSION_DENIED')), fails(TravelFailure.unauthorized));
      await expectLater(with_(401, err(401, 'UNAUTHENTICATED')), fails(TravelFailure.unauthorized));
      await expectLater(with_(429, err(429, 'RESOURCE_EXHAUSTED')), fails(TravelFailure.quota));
      await expectLater(with_(400, err(400, 'INVALID_ARGUMENT', 'bad departure')), fails(TravelFailure.badRequest));
      await expectLater(with_(500, err(500, 'INTERNAL')), fails(TravelFailure.server));
      await expectLater(with_(200, '{'), fails(TravelFailure.badResponse));
      await expectLater(with_(200, {}), fails(TravelFailure.noRoute));
      await expectLater(with_(200, {'routes': [{'duration': 'soon'}]}), fails(TravelFailure.badResponse));
      await expectLater(with_(200, {'routes': [{}]}), fails(TravelFailure.badResponse));
    });
    test('socket-level errors become network failures', () async {
      await expectLater(
        google(MockClient((_) async => throw http.ClientException('dns'))),
        fails(TravelFailure.network),
      );
    });
  });

  group('FixedMinutes and factory', () {
    test('fixed minutes never touch the network', () async {
      const f = FixedMinutes(25);
      final e = await f.estimate(from: home, to: gym, mode: TravelMode.driving, departAt: clockNow);
      expect(e.minutes, 25);
      expect(e.trafficAware, isFalse);
      expect(e.source, 'fixed');
      expect((await const FixedMinutes(0).estimate(from: home, to: gym, mode: TravelMode.driving, departAt: clockNow)).minutes, 1);
      expect(const FixedMinutes().minutes, 20);
    });
    test('the factory builds each provider', () {
      expect(buildTravelProvider(TravelProviderId.fixed, fixedMinutes: 15), isA<FixedMinutes>());
      expect(buildTravelProvider(TravelProviderId.mapbox, key: 'k'), isA<MapboxDirections>());
      expect(buildTravelProvider(TravelProviderId.tomtom, key: 'k'), isA<TomTomRouting>());
      expect(buildTravelProvider(TravelProviderId.google, key: 'k'), isA<GoogleRoutes>());
    });
  });

  group('settings and keys', () {
    test('settings JSON is lenient', () {
      const s = TravelSettings(provider: TravelProviderId.google, mode: TravelMode.cycling, fixedMinutes: 30, consent: true, learnedMinutes: 24);
      final back = TravelSettings.fromJson(s.toJson());
      expect(back.provider, TravelProviderId.google);
      expect(back.mode, TravelMode.cycling);
      expect(back.fixedMinutes, 30);
      expect(back.consent, isTrue);
      expect(back.learnedMinutes, 24);
      final junk = TravelSettings.fromJson({'provider': 'nope', 'fixed_minutes': 99999, 'consent': 'yes'});
      expect(junk.provider, TravelProviderId.fixed);
      expect(junk.fixedMinutes, 240);
      expect(junk.consent, isFalse);
      expect(const TravelSettings().fixedMinutes, 20);
      expect(const TravelSettings().consent, isFalse); // opt-in only
    });
    test('the memory key store is per user and provider', () async {
      final k = MemoryApiKeyStore();
      await k.write('u', TravelProviderId.mapbox, 'abc');
      expect(await k.read('u', TravelProviderId.mapbox), 'abc');
      expect(await k.read('u', TravelProviderId.google), isNull);
      expect(await k.read('v', TravelProviderId.mapbox), isNull);
      await k.delete('u', TravelProviderId.mapbox);
      expect(await k.read('u', TravelProviderId.mapbox), isNull);
    });
    test('secure storage key names are scoped', () {
      expect(SecureApiKeyStore.name('u1', TravelProviderId.tomtom), 'travel_key_u1_tomtom');
    });
  });

  group('call budget', () {
    test('3 scheduled calls a day, then none until the next day', () async {
      final b = TravelCallBudget(MemoryCallBudgetStore());
      final day = DateTime(2026, 10, 8, 9);
      expect(await b.scheduledLeft('u', day), 3);
      for (var i = 0; i < 3; i++) {
        expect(await b.tryConsumeScheduled('u', day), isTrue);
      }
      expect(await b.tryConsumeScheduled('u', day), isFalse);
      expect(await b.scheduledLeft('u', day), 0);
      expect(await b.tryConsumeScheduled('u', DateTime(2026, 10, 9, 0, 1)), isTrue);
      expect(await b.tryConsumeScheduled('other', day), isTrue); // per user
    });
    test('on-demand calls do not use the scheduled budget', () async {
      final b = TravelCallBudget(MemoryCallBudgetStore(), maxOnDemandPerDay: 5);
      final day = DateTime(2026, 10, 8, 9);
      for (var i = 0; i < 5; i++) {
        expect(await b.tryConsumeOnDemand('u', day), isTrue);
      }
      expect(await b.tryConsumeOnDemand('u', day), isFalse); // safety cap
      expect(await b.scheduledLeft('u', day), 3);
      final c = await b.counts('u', day);
      expect((c.scheduled, c.onDemand), (0, 5));
    });
  });

  group('TravelService', () {
    late MemoryTravelSettingsStore settings;
    late MemoryApiKeyStore keys;
    late TravelCallBudget budget;
    late DateTime now;
    late Recorder rec;
    const uid = 'u1';

    TravelService svc(http.Client c) => TravelService(
      uid: () => uid,
      settingsStore: settings,
      keys: keys,
      budget: budget,
      client: c,
      clock: () => now,
    );

    final mapboxOk = {'code': 'Ok', 'routes': [{'duration': 1500}]};

    setUp(() async {
      settings = MemoryTravelSettingsStore();
      keys = MemoryApiKeyStore();
      budget = TravelCallBudget(MemoryCallBudgetStore());
      now = clockNow;
      rec = Recorder();
      await settings.save(uid, const TravelSettings(provider: TravelProviderId.mapbox, consent: true, fixedMinutes: 20));
      await keys.write(uid, TravelProviderId.mapbox, 'KEY');
    });

    test('fixed provider answers locally without any request', () async {
      await settings.save(uid, const TravelSettings(fixedMinutes: 18));
      final s = svc(MockClient((_) async => fail('no network for fixed minutes')));
      final e = await s.estimate(from: home, to: gym);
      expect((e.minutes, e.source, e.fallback), (18, 'fixed', false));
    });

    test('no opt-in: no request, coordinates stay on the phone', () async {
      await settings.save(uid, const TravelSettings(provider: TravelProviderId.mapbox, consent: false));
      final s = svc(client(rec, 200, mapboxOk));
      final e = await s.estimate(from: home, to: gym);
      expect(rec.requests, isEmpty);
      expect(e.fallback, isTrue);
      expect(e.failure, TravelFailure.noConsent);
      expect(e.minutes, 20);
    });

    test('no key, no origin: fallback without a request', () async {
      await keys.delete(uid, TravelProviderId.mapbox);
      final s = svc(client(rec, 200, mapboxOk));
      expect((await s.estimate(from: home, to: gym)).failure, TravelFailure.noKey);
      await keys.write(uid, TravelProviderId.mapbox, 'KEY');
      expect((await s.estimate(from: null, to: gym)).failure, TravelFailure.noOrigin);
      expect(rec.requests, isEmpty);
    });

    test('success: the provider answer, cached and remembered as learned minutes', () async {
      final s = svc(client(rec, 200, mapboxOk));
      final e = await s.estimate(from: home, to: gym);
      expect((e.minutes, e.trafficAware, e.source, e.fallback), (25, true, 'mapbox', false));
      expect(s.cachedToday()!.minutes, 25);
      expect(s.cachedAt, now);
      expect((await settings.load(uid)).learnedMinutes, 25);
    });

    test('failures fall back to the learned minutes, else the fixed minutes', () async {
      budget = TravelCallBudget(MemoryCallBudgetStore(), maxPerDay: 100);
      final bad = svc(client(rec, 401, {'message': 'nope'}));
      var e = await bad.estimate(from: home, to: gym);
      expect((e.minutes, e.source, e.fallback, e.failure), (20, 'fixed', true, TravelFailure.unauthorized));
      await settings.save(uid, (await settings.load(uid)).copyWith(learnedMinutes: 27));
      e = await bad.estimate(from: home, to: gym);
      expect((e.minutes, e.source), (27, 'learned'));
      final quota = svc(client(rec, 429, {}));
      expect((await quota.estimate(from: home, to: gym)).failure, TravelFailure.quota);
      final slow = svc(MockClient((_) async => throw TimeoutException('slow')));
      expect((await slow.estimate(from: home, to: gym)).failure, TravelFailure.timeout);
      final garbage = svc(client(rec, 200, 'not json'));
      expect((await garbage.estimate(from: home, to: gym)).failure, TravelFailure.badResponse);
      final dead = svc(MockClient((_) async => throw StateError('boom')));
      expect((await dead.estimate(from: home, to: gym)).fallback, isTrue);
    });

    test('at most 3 scheduled calls a day; then the cached answer; on demand still works', () async {
      final s = svc(client(rec, 200, mapboxOk));
      for (var i = 0; i < 3; i++) {
        await s.estimate(from: home, to: gym);
      }
      expect(rec.requests, hasLength(3));
      final fourth = await s.estimate(from: home, to: gym);
      expect(rec.requests, hasLength(3));
      expect(fourth.minutes, 25); // today's cached answer
      expect(fourth.fallback, isFalse);
      final demand = await s.estimate(from: home, to: gym, onDemand: true);
      expect(rec.requests, hasLength(4));
      expect(demand.source, 'mapbox');
    });

    test('budget used up with nothing cached -> fallback "budget"; resets next day', () async {
      final s1 = svc(client(rec, 500, 'x'));
      for (var i = 0; i < 3; i++) {
        await s1.estimate(from: home, to: gym);
      }
      final s2 = svc(client(rec, 200, mapboxOk)); // a fresh service, nothing cached
      final e = await s2.estimate(from: home, to: gym);
      expect(e.failure, TravelFailure.budget);
      now = DateTime(2026, 10, 9, 8);
      expect((await s2.estimate(from: home, to: gym)).source, 'mapbox');
    });

    test('only the two coordinates and the key leave the phone', () async {
      final s = svc(client(rec, 200, mapboxOk));
      await s.estimate(from: home, to: gym);
      final r = rec.requests.single;
      expect(r.url.host, 'api.mapbox.com');
      expect(r.body, isEmpty);
      expect(r.headers.keys.map((k) => k.toLowerCase()), isNot(contains('cookie')));
      expect(r.url.queryParameters.keys.toSet(), {'access_token', 'overview', 'alternatives'});
    });

    test('learned minutes are smoothed', () async {
      final s = svc(client(rec, 200, mapboxOk)); // 25 min
      await s.estimate(from: home, to: gym);
      await settings.save(uid, (await settings.load(uid)).copyWith(learnedMinutes: 19));
      await s.estimate(from: home, to: gym);
      expect((await settings.load(uid)).learnedMinutes, 21); // (19*2 + 25) / 3
    });

    test('the mode of the settings is used unless overridden', () async {
      await settings.save(uid, (await settings.load(uid)).copyWith(mode: TravelMode.walking));
      final s = svc(client(rec, 200, mapboxOk));
      await s.estimate(from: home, to: gym);
      await s.estimate(from: home, to: gym, mode: TravelMode.cycling, onDemand: true);
      expect(rec.requests[0].url.path, contains('/walking/'));
      expect(rec.requests[1].url.path, contains('/cycling/'));
    });
  });
}
