/// Saved server addresses (Wi-Fi, Cloudflare tunnel, Tailscale) and the automatic
/// choice between them (ADDENDUM S). Every server call asks [ServerAddresses.active]
/// for its base URL: the last working address is tried first, then the other
/// saved ones, each with a 3 s timeout. Nothing here ever talks to a host the
/// user did not save (or that the user's own server listed and that passes the
/// same kind check).
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

import 'api.dart';
import 'server_target.dart';

enum AddressKind { lan, tailscale, public, manual, tunnel }

String kindLabel(AddressKind k) => switch (k) {
  AddressKind.lan => 'Wi-Fi',
  AddressKind.tailscale => 'Anywhere',
  AddressKind.public => 'Anywhere, no app needed',
  AddressKind.manual => 'Other',
  AddressKind.tunnel => 'Anywhere (tunnel)',
};

/// Kind of a base URL by its host (unparsable -> manual).
AddressKind kindOfUrl(String url) {
  final t = parseServerUrl(url, allowPublic: true).target;
  if (t == null) return AddressKind.manual;
  if (t.isTunnel) return AddressKind.tunnel;
  if (t.isFunnel) return AddressKind.public;
  if (t.isTailscale) return AddressKind.tailscale;
  if (t.isLan) return AddressKind.lan;
  return AddressKind.manual;
}

/// Automatic order (ADDENDUM U, 0.13.2): the last working address, then
/// Wi-Fi, then the Cloudflare tunnel, then public (Funnel), then Tailscale
/// IP, then other. Stable inside a kind.
List<SavedAddress> orderForProbing(List<SavedAddress> l, String? lastWorking) {
  int rank(AddressKind k) => switch (k) {
    AddressKind.lan => 0,
    AddressKind.tunnel => 1,
    AddressKind.public => 2,
    AddressKind.tailscale => 3,
    AddressKind.manual => 4,
  };
  final rest = [for (final a in l) if (a.url != lastWorking) a];
  final indexed = [for (var i = 0; i < rest.length; i++) (i, rest[i])]
    ..sort((a, b) {
      final c = rank(a.$2.kind).compareTo(rank(b.$2.kind));
      return c != 0 ? c : a.$1.compareTo(b.$1);
    });
  return [
    for (final a in l)
      if (a.url == lastWorking) a,
    for (final e in indexed) e.$2,
  ];
}

class SavedAddress {
  const SavedAddress(this.kind, this.url);
  final AddressKind kind;
  final String url;

  Map<String, String> toJson() => {'kind': kind.name, 'url': url};

  static SavedAddress? tryJson(Object? j) {
    if (j is! Map) return null;
    final url = j['url'];
    if (url is! String || url.trim().isEmpty) return null;
    final k = AddressKind.values.where((e) => e.name == j['kind']);
    final n = normalizeUrl(url);
    return SavedAddress(k.isEmpty ? kindOfUrl(n) : k.first, n);
  }

  String get hostPort => hostPortOf(url) ?? url;

  @override
  bool operator ==(Object other) =>
      other is SavedAddress && other.url == url && other.kind == kind;
  @override
  int get hashCode => Object.hash(url, kind);
}

/// Where the list and the last working address live.
abstract class AddressStore {
  Future<List<SavedAddress>> load();
  Future<void> save(List<SavedAddress> list);
  Future<String?> lastWorking();
  Future<void> setLastWorking(String? url);
}

/// In-memory store for tests.
class MemoryAddressStore implements AddressStore {
  MemoryAddressStore([List<SavedAddress> initial = const [], this._last]) : _list = [...initial];
  List<SavedAddress> _list;
  String? _last;

  @override
  Future<List<SavedAddress>> load() async => [..._list];
  @override
  Future<void> save(List<SavedAddress> list) async => _list = [...list];
  @override
  Future<String?> lastWorking() async => _last;
  @override
  Future<void> setLastWorking(String? url) async => _last = url;
}

/// shared_preferences store. Older installs only have "server_url": it
/// becomes the first saved address. "server_url" is kept in sync with the
/// preferred (first) address.
class PrefsAddressStore implements AddressStore {
  static const _kList = 'server_addresses';
  static const _kLast = 'server_last_working';
  static const _kLegacy = 'server_url';

  @override
  Future<List<SavedAddress>> load() async {
    final p = await SharedPreferences.getInstance();
    final raw = p.getString(_kList);
    if (raw != null) {
      try {
        final j = jsonDecode(raw);
        if (j is List) return j.map(SavedAddress.tryJson).nonNulls.toList();
      } catch (_) {}
    }
    final legacy = normalizeUrl(p.getString(_kLegacy) ?? '');
    return legacy.isEmpty ? [] : [SavedAddress(kindOfUrl(legacy), legacy)];
  }

  @override
  Future<void> save(List<SavedAddress> list) async {
    final p = await SharedPreferences.getInstance();
    await p.setString(_kList, jsonEncode([for (final a in list) a.toJson()]));
    if (list.isEmpty) {
      await p.remove(_kLegacy);
    } else {
      await p.setString(_kLegacy, list.first.url);
    }
  }

  @override
  Future<String?> lastWorking() async => (await SharedPreferences.getInstance()).getString(_kLast);

  @override
  Future<void> setLastWorking(String? url) async {
    final p = await SharedPreferences.getInstance();
    url == null ? await p.remove(_kLast) : await p.setString(_kLast, url);
  }
}

/// No saved address answered. [message] is shown to the user as is.
class NoServerReachable implements Exception {
  NoServerReachable(this.message);
  final String message;
  @override
  String toString() => message;
}

/// Result of the per-address Test button.
class AddressTest {
  const AddressTest(this.ok, this.message);
  final bool ok;
  final String message;
}

typedef AddressProbe = Future<ProbeResult> Function(String baseUrl, Duration timeout);

/// True when the interface names look like a phone on mobile data only
/// (a cellular interface and no Wi-Fi/Ethernet one).
bool isMobileDataFromInterfaces(Iterable<String> names) {
  final n = names.map((e) => e.toLowerCase()).toList();
  final wifi = n.any((e) => e.startsWith('wlan') || e.startsWith('eth'));
  final cell = n.any(
    (e) => e.startsWith('rmnet') || e.startsWith('ccmni') || e.startsWith('pdp') || e.startsWith('v4-rmnet'),
  );
  return cell && !wifi;
}

Future<bool> _detectMobileData() async {
  try {
    final ifs = await NetworkInterface.list(includeLoopback: false, includeLinkLocal: false);
    return isMobileDataFromInterfaces(ifs.map((i) => i.name));
  } catch (_) {
    return false;
  }
}

/// Shown under the saved addresses and in 'cannot reach' messages. Neutral
/// since 0.13.2 (the server may be published through a Cloudflare tunnel,
/// Tailscale Funnel or Tailscale): [neutralHint] from server_target.dart.
const addressHint = neutralHint;

class ServerAddresses {
  static AddressStore store = PrefsAddressStore();

  /// Connect timeout per address.
  static Duration connectTimeout = const Duration(seconds: 3);

  /// How long a verified choice is reused before it is checked again.
  static Duration ttl = const Duration(seconds: 60);
  static Duration failureTtl = const Duration(seconds: 10);
  static DateTime Function() now = DateTime.now;
  static Future<bool> Function() onMobileData = _detectMobileData;
  static AddressProbe probe = _defaultProbe;

  /// Bumped whenever the list or the address in use changes (UI refresh).
  static final changes = ValueNotifier<int>(0);

  static String? _active;
  static DateTime? _activeAt;
  static Future<String>? _inflight;
  static DateTime? _failedAt;
  static String _failedSig = '';

  static Future<ProbeResult> _defaultProbe(String baseUrl, Duration timeout) async {
    final t = parseServerUrl(baseUrl, allowPublic: true).target;
    if (t == null) return ProbeResult.unreachable;
    return Api.probeServer(t, timeout: timeout);
  }

  /// Forgets the cached choice (and failure), not the saved data.
  static void invalidate() {
    _active = null;
    _activeAt = null;
    _failedAt = null;
    _inflight = null;
  }

  /// Test helper: back to a clean state.
  static void resetForTests() {
    invalidate();
    store = PrefsAddressStore();
    connectTimeout = const Duration(seconds: 3);
    ttl = const Duration(seconds: 60);
    failureTtl = const Duration(seconds: 10);
    now = DateTime.now;
    onMobileData = _detectMobileData;
    probe = _defaultProbe;
  }

  static void _changed() => changes.value++;

  static Future<List<SavedAddress>> list() => store.load();

  /// The preferred (first) address, or ''.
  static Future<String> preferred() async {
    final l = await list();
    return l.isEmpty ? '' : l.first.url;
  }

  static Future<String?> lastWorking() => store.lastWorking();

  /// The address currently used: the verified choice, else the last working
  /// one, else the preferred one. Null when nothing is saved.
  static Future<String?> inUse() async {
    final l = await list();
    if (l.isEmpty) return null;
    final urls = l.map((a) => a.url).toSet();
    if (_active != null && urls.contains(_active)) return _active;
    final last = await store.lastWorking();
    if (last != null && urls.contains(last)) return last;
    return l.first.url;
  }

  /// Adds [url] (normalized). [preferred] puts it first. Returns the saved entry.
  static Future<SavedAddress?> add(String url, {AddressKind? kind, bool preferred = false}) async {
    final n = normalizeUrl(url);
    if (n.isEmpty) return null;
    final l = await list();
    final i = l.indexWhere((a) => a.url == n);
    final entry = i >= 0 ? l[i] : SavedAddress(kind ?? kindOfUrl(n), n);
    var changed = false;
    if (i < 0) {
      preferred ? l.insert(0, entry) : l.add(entry);
      changed = true;
    } else if (preferred && i != 0) {
      l
        ..removeAt(i)
        ..insert(0, entry);
      changed = true;
    }
    if (changed) {
      await store.save(l);
      if (preferred) await store.setLastWorking(null);
      invalidate();
      _changed();
    }
    return entry;
  }

  static Future<void> setPreferred(String url) async {
    await add(url, preferred: true);
  }

  static Future<void> remove(String url) async {
    final l = await list();
    final n = normalizeUrl(url);
    final before = l.length;
    l.removeWhere((a) => a.url == n);
    if (l.length == before) return;
    await store.save(l);
    if (await store.lastWorking() == n) await store.setLastWorking(null);
    invalidate();
    _changed();
  }

  /// Base URL for the next server call. Does not block the UI (async); with
  /// a single saved address nothing is probed. Throws [NoServerReachable]
  /// when several are saved and none answers.
  static Future<String> active() async {
    final l = await list();
    if (l.isEmpty) throw Exception('Set the server URL first');
    if (l.length == 1) return l.first.url;
    if (_active != null && _activeAt != null && l.any((a) => a.url == _active)) {
      if (now().difference(_activeAt!) < ttl) return _active!;
    }
    final sig = l.map((a) => a.url).join('|');
    if (_failedAt != null && _failedSig == sig && now().difference(_failedAt!) < failureTtl) {
      throw NoServerReachable(await unreachableMessage());
    }
    return _inflight ??= _resolve(l, sig).whenComplete(() => _inflight = null);
  }

  /// Probes the saved addresses in order (last working first), remembering
  /// the first one that answers.
  static Future<String> _resolve(List<SavedAddress> l, String sig) async {
    final last = await store.lastWorking();
    final urls = [for (final a in orderForProbing(l, last)) a.url];
    for (final u in urls) {
      ProbeResult r;
      try {
        r = await probe(u, connectTimeout);
      } catch (_) {
        r = ProbeResult.unreachable;
      }
      if (r == ProbeResult.ok) {
        final changedAddr = _active != u;
        await store.setLastWorking(u);
        _active = u;
        _activeAt = now();
        _failedAt = null;
        if (changedAddr) _changed();
        return u;
      }
    }
    _active = null;
    _failedAt = now();
    _failedSig = sig;
    throw NoServerReachable(await unreachableMessage());
  }

  /// Health of the saved server(s) for the login screen status line.
  static Future<ProbeResult> check() async {
    final l = await list();
    if (l.isEmpty) return ProbeResult.unreachable;
    if (l.length == 1) {
      final r = await probe(l.first.url, connectTimeout);
      if (r == ProbeResult.ok) await store.setLastWorking(l.first.url);
      return r;
    }
    invalidate();
    try {
      await active();
      return ProbeResult.ok;
    } on NoServerReachable {
      return ProbeResult.unreachable;
    }
  }

  static Future<String> unreachableMessage() async {
    final mobile = await onMobileData();
    return mobile
        ? 'Cannot reach your GymBuddy server. You are on mobile data. $addressHint'
        : 'Cannot reach your GymBuddy server. Check that the laptop is on and the server is '
              'running. $addressHint';
  }

  /// The Test button: health check of one address with the reason.
  static Future<AddressTest> test(String url) async {
    ProbeResult r;
    try {
      r = await probe(url, connectTimeout);
    } catch (_) {
      r = ProbeResult.unreachable;
    }
    switch (r) {
      case ProbeResult.ok:
        return const AddressTest(true, 'Works - GymBuddy server answered');
      case ProbeResult.notGymBuddy:
        return const AddressTest(false, 'Something answered, but it is not a GymBuddy server');
      case ProbeResult.unreachable:
        final k = kindOfUrl(url);
        return AddressTest(
          false,
          switch (k) {
            AddressKind.lan => 'No answer within ${connectTimeout.inSeconds} s. Is the phone on the same Wi-Fi '
                'and the server running?',
            AddressKind.public => 'No answer within ${connectTimeout.inSeconds} s. Is the server running on the laptop '
                'and is Tailscale Funnel turned on?',
            AddressKind.tailscale => 'No answer within ${connectTimeout.inSeconds} s. '
                'Open the Tailscale app on your phone if this address does not connect.',
            AddressKind.tunnel || AddressKind.manual => 'No answer within ${connectTimeout.inSeconds} s. $addressHint',
          },
        );
    }
  }

  /// After a successful connection to [baseUrl]: asks GET /api/addresses
  /// (3 s, failures ignored) and saves the server's addresses of the other
  /// kind. Only a "lan" entry on a home-network host, a "tailscale" entry
  /// on a Tailscale host, a "public" entry on an https *.ts.net host and a
  /// "tunnel" entry on an https *.trycloudflare.com host are accepted.
  /// A quick tunnel gets a new random name on every start, so when the
  /// server lists a tunnel, saved tunnel addresses it no longer lists are
  /// replaced (refreshed automatically after connecting on home Wi-Fi).
  /// Returns how many were added.
  static Future<int> learn(String baseUrl, {Duration? timeout}) async {
    final t = timeout ?? connectTimeout;
    final client = http.Client();
    try {
      final base = normalizeUrl(baseUrl);
      final req = http.Request('GET', Uri.parse('$base/api/addresses'))
        ..followRedirects = false
        ..headers.addAll(await Api.headers());
      final r = await http.Response.fromStream(await client.send(req).timeout(t)).timeout(t);
      if (r.statusCode != 200 || r.bodyBytes.length > 16 * 1024) return 0;
      final j = jsonDecode(r.body);
      final entries = j is Map ? j['addresses'] : null;
      if (entries is! List) return 0;
      final mine = kindOfUrl(base);
      var added = 0;
      final tunnels = <String>{};
      for (final e in entries) {
        if (e is! Map || e['url'] is! String) continue;
        final p = parseServerUrl(e['url'] as String, allowPublic: true);
        final target = p.target;
        if (target == null || !p.ok) continue;
        final AddressKind k;
        if (e['kind'] == 'tunnel' && target.isTunnel) {
          k = AddressKind.tunnel;
          tunnels.add(target.baseUrl);
        } else if (e['kind'] == 'public' && target.isFunnel) {
          k = AddressKind.public;
        } else if (e['kind'] == 'tailscale' && target.isTailscale && !target.isFunnel) {
          k = AddressKind.tailscale;
        } else if (e['kind'] == 'lan' && target.isLan) {
          k = AddressKind.lan;
        } else {
          continue;
        }
        if (k == mine) continue;
        final before = (await list()).length;
        await add(target.baseUrl, kind: k);
        if ((await list()).length > before) added++;
      }
      // Old quick-tunnel names the server no longer lists are dead: drop
      // them (never the address this connection is using).
      if (tunnels.isNotEmpty) {
        for (final a in await list()) {
          if (a.kind == AddressKind.tunnel && !tunnels.contains(a.url) && a.url != base) await remove(a.url);
        }
      }
      return added;
    } catch (_) {
      return 0;
    } finally {
      client.close();
    }
  }
}
