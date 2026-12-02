/// Traffic-aware travel time providers (ADDENDUM V). The user brings their own
/// API key. Each provider sends ONE request with the two coordinates and
/// nothing else; the HTTP client is injectable (tests use a fake) and every
/// call has a 6 s timeout.
///
///  - Mapbox Directions v5:
///    GET https://api.mapbox.com/directions/v5/mapbox/{driving-traffic|walking|cycling}/{lon},{lat};{lon},{lat}?access_token=KEY
///    answer: routes[0].duration (seconds). driving-traffic uses live traffic
///    (Mapbox has no future departure for it, so [departAt] is not sent).
///  - TomTom Routing:
///    GET https://api.tomtom.com/routing/1/calculateRoute/{lat},{lon}:{lat},{lon}/json?key=KEY&traffic=true&travelMode=car&departAt=ISO
///    answer: routes[0].summary.travelTimeInSeconds.
///  - Google Routes API:
///    POST https://routes.googleapis.com/directions/v2:computeRoutes with the
///    X-Goog-Api-Key and X-Goog-FieldMask headers, body travelMode DRIVE,
///    routingPreference TRAFFIC_AWARE, departureTime (RFC 3339, future only);
///    answer: routes[0].duration ("1320s").
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io' show SocketException;

import 'package:http/http.dart' as http;

import '../gym.dart' show LatLon;
import 'travel_models.dart';

/// Per-request timeout.
const travelTimeout = Duration(seconds: 6);

/// Shared plumbing: one request, timeout, status mapping.
abstract class HttpTravelProvider implements TravelTimeProvider {
  HttpTravelProvider({
    required this.apiKey,
    this.client,
    this.timeout = travelTimeout,
    DateTime Function()? clock,
  }) : clock = clock ?? DateTime.now;

  final String apiKey;
  final http.Client? client;
  final Duration timeout;
  final DateTime Function() clock;

  /// Performs the request with [c].
  Future<http.Response> send(http.Client c, Uri uri, {Object? body});

  /// Runs [call] on the injected client (or a short-lived real one) and maps
  /// transport problems to [TravelException].
  Future<http.Response> run(Future<http.Response> Function(http.Client c) call) async {
    final c = client ?? http.Client();
    try {
      return await call(c).timeout(timeout);
    } on TimeoutException {
      throw const TravelException(TravelFailure.timeout);
    } on SocketException catch (e) {
      throw TravelException(TravelFailure.network, e.message);
    } on http.ClientException catch (e) {
      throw TravelException(TravelFailure.network, e.message);
    } finally {
      if (client == null) c.close();
    }
  }

  /// Maps an HTTP error status to a failure (null = success, 2xx).
  TravelFailure? statusFailure(int code) {
    if (code >= 200 && code < 300) return null;
    if (code == 401 || code == 403) return TravelFailure.unauthorized;
    if (code == 429) return TravelFailure.quota;
    if (code >= 500) return TravelFailure.server;
    return TravelFailure.badRequest;
  }

  Object? decode(http.Response r) {
    try {
      return jsonDecode(utf8.decode(r.bodyBytes));
    } on FormatException {
      return null;
    }
  }

  /// Seconds -> whole minutes, rounded up, at least 1.
  static int minutesFromSeconds(num seconds) => (seconds / 60).ceil().clamp(1, 24 * 60);

  /// A departure strictly in the future (more than a minute ahead), or null:
  /// "now" is the providers' default and the only value that is always valid.
  DateTime? futureDeparture(DateTime departAt) {
    final d = departAt.toUtc();
    return d.isAfter(clock().toUtc().add(const Duration(minutes: 1))) ? d : null;
  }
}

// ------------------------------------------------------------------ Mapbox

class MapboxDirections extends HttpTravelProvider {
  MapboxDirections({required super.apiKey, super.client, super.timeout, super.clock});

  @override
  TravelProviderId get id => TravelProviderId.mapbox;

  static String profile(TravelMode m) => switch (m) {
    TravelMode.driving => 'driving-traffic',
    TravelMode.walking => 'walking',
    TravelMode.cycling => 'cycling',
  };

  Uri uriFor(LatLon from, LatLon to, TravelMode mode) => Uri(
    scheme: 'https',
    host: 'api.mapbox.com',
    path:
        '/directions/v5/mapbox/${profile(mode)}/'
        '${from.lon},${from.lat};${to.lon},${to.lat}',
    queryParameters: {'access_token': apiKey, 'overview': 'false', 'alternatives': 'false'},
  );

  @override
  Future<http.Response> send(http.Client c, Uri uri, {Object? body}) => c.get(uri);

  @override
  Future<TravelEstimate> estimate({
    required LatLon from,
    required LatLon to,
    required TravelMode mode,
    required DateTime departAt,
  }) async {
    final r = await run((c) => send(c, uriFor(from, to, mode)));
    final fail = statusFailure(r.statusCode);
    if (fail != null) throw TravelException(fail, 'HTTP ${r.statusCode}');
    final j = decode(r);
    if (j is! Map) throw const TravelException(TravelFailure.badResponse);
    final code = j['code'];
    if (code == 'NoRoute' || code == 'NoSegment') throw const TravelException(TravelFailure.noRoute);
    if (code != null && code != 'Ok') throw TravelException(TravelFailure.badRequest, '$code');
    final routes = j['routes'];
    final d = routes is List && routes.isNotEmpty && routes.first is Map
        ? (routes.first as Map)['duration']
        : null;
    if (d is! num || !d.isFinite || d < 0) throw const TravelException(TravelFailure.badResponse);
    return TravelEstimate(
      minutes: HttpTravelProvider.minutesFromSeconds(d),
      trafficAware: mode == TravelMode.driving,
      source: 'mapbox',
    );
  }
}

// ------------------------------------------------------------------ TomTom

class TomTomRouting extends HttpTravelProvider {
  TomTomRouting({required super.apiKey, super.client, super.timeout, super.clock});

  @override
  TravelProviderId get id => TravelProviderId.tomtom;

  static String travelMode(TravelMode m) => switch (m) {
    TravelMode.driving => 'car',
    TravelMode.walking => 'pedestrian',
    TravelMode.cycling => 'bicycle',
  };

  Uri uriFor(LatLon from, LatLon to, TravelMode mode, DateTime departAt) {
    final car = mode == TravelMode.driving;
    final future = car ? futureDeparture(departAt) : null;
    return Uri(
      scheme: 'https',
      host: 'api.tomtom.com',
      path: '/routing/1/calculateRoute/${from.lat},${from.lon}:${to.lat},${to.lon}/json',
      queryParameters: {
        'key': apiKey,
        'traffic': car ? 'true' : 'false',
        'travelMode': travelMode(mode),
        'routeType': 'fastest',
        'computeTravelTimeFor': 'all',
        'departAt': ?future?.toIso8601String(),
      },
    );
  }

  @override
  Future<http.Response> send(http.Client c, Uri uri, {Object? body}) => c.get(uri);

  @override
  Future<TravelEstimate> estimate({
    required LatLon from,
    required LatLon to,
    required TravelMode mode,
    required DateTime departAt,
  }) async {
    final r = await run((c) => send(c, uriFor(from, to, mode, departAt)));
    final fail = statusFailure(r.statusCode);
    if (fail != null) throw TravelException(fail, 'HTTP ${r.statusCode}');
    final j = decode(r);
    if (j is! Map) throw const TravelException(TravelFailure.badResponse);
    final routes = j['routes'];
    if (routes is! List || routes.isEmpty) throw const TravelException(TravelFailure.noRoute);
    final summary = routes.first is Map ? (routes.first as Map)['summary'] : null;
    final t = summary is Map ? summary['travelTimeInSeconds'] : null;
    if (t is! num || !t.isFinite || t < 0) throw const TravelException(TravelFailure.badResponse);
    return TravelEstimate(
      minutes: HttpTravelProvider.minutesFromSeconds(t),
      trafficAware: mode == TravelMode.driving,
      source: 'tomtom',
    );
  }
}

// ------------------------------------------------------------------ Google

class GoogleRoutes extends HttpTravelProvider {
  GoogleRoutes({required super.apiKey, super.client, super.timeout, super.clock});

  @override
  TravelProviderId get id => TravelProviderId.google;

  static final endpoint = Uri.parse('https://routes.googleapis.com/directions/v2:computeRoutes');

  /// Only what is needed: the duration (traffic-aware) and the static one.
  static const fieldMask = 'routes.duration,routes.staticDuration,routes.distanceMeters';

  static String travelMode(TravelMode m) => switch (m) {
    TravelMode.driving => 'DRIVE',
    TravelMode.walking => 'WALK',
    TravelMode.cycling => 'BICYCLE',
  };

  Map<String, String> get headers => {
    'Content-Type': 'application/json',
    'X-Goog-Api-Key': apiKey,
    'X-Goog-FieldMask': fieldMask,
  };

  Map<String, Object?> bodyFor(LatLon from, LatLon to, TravelMode mode, DateTime departAt) {
    Map<String, Object?> point(LatLon p) => {
      'location': {
        'latLng': {'latitude': p.lat, 'longitude': p.lon},
      },
    };
    final drive = mode == TravelMode.driving;
    final future = drive ? futureDeparture(departAt) : null;
    return {
      'origin': point(from),
      'destination': point(to),
      'travelMode': travelMode(mode),
      // routingPreference is only valid for DRIVE (and TWO_WHEELER).
      if (drive) 'routingPreference': 'TRAFFIC_AWARE',
      'departureTime': ?future?.toIso8601String(),
      'units': 'METRIC',
    };
  }

  @override
  Future<http.Response> send(http.Client c, Uri uri, {Object? body}) =>
      c.post(uri, headers: headers, body: jsonEncode(body));

  @override
  Future<TravelEstimate> estimate({
    required LatLon from,
    required LatLon to,
    required TravelMode mode,
    required DateTime departAt,
  }) async {
    final r = await run((c) => send(c, endpoint, body: bodyFor(from, to, mode, departAt)));
    final j = decode(r);
    var fail = statusFailure(r.statusCode);
    if (fail != null) {
      // Google answers a bad key with 400 + API_KEY_INVALID.
      final text = r.body.toLowerCase();
      if (r.statusCode == 400 && (text.contains('api_key_invalid') || text.contains('api key not valid'))) {
        fail = TravelFailure.unauthorized;
      } else if (j is Map && j['error'] is Map) {
        final status = (j['error'] as Map)['status'];
        if (status == 'RESOURCE_EXHAUSTED') fail = TravelFailure.quota;
        if (status == 'UNAUTHENTICATED' || status == 'PERMISSION_DENIED') {
          fail = TravelFailure.unauthorized;
        }
      }
      throw TravelException(fail, 'HTTP ${r.statusCode}');
    }
    if (j is! Map) throw const TravelException(TravelFailure.badResponse);
    final routes = j['routes'];
    if (routes is! List || routes.isEmpty) throw const TravelException(TravelFailure.noRoute);
    final d = routes.first is Map ? (routes.first as Map)['duration'] : null;
    final m = d is String ? RegExp(r'^(\d+(?:\.\d+)?)s$').firstMatch(d) : null;
    if (m == null) throw const TravelException(TravelFailure.badResponse);
    return TravelEstimate(
      minutes: HttpTravelProvider.minutesFromSeconds(double.parse(m[1]!)),
      trafficAware: mode == TravelMode.driving,
      source: 'google',
    );
  }
}

/// Builds the provider [id] with [key] (null for [TravelProviderId.fixed]).
TravelTimeProvider buildTravelProvider(
  TravelProviderId id, {
  String key = '',
  int fixedMinutes = 20,
  http.Client? client,
  DateTime Function()? clock,
  Duration timeout = travelTimeout,
}) => switch (id) {
  TravelProviderId.fixed => FixedMinutes(fixedMinutes),
  TravelProviderId.mapbox => MapboxDirections(apiKey: key, client: client, clock: clock, timeout: timeout),
  TravelProviderId.tomtom => TomTomRouting(apiKey: key, client: client, clock: clock, timeout: timeout),
  TravelProviderId.google => GoogleRoutes(apiKey: key, client: client, clock: clock, timeout: timeout),
};
