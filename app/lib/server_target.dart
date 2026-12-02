/// Pure (Flutter-free) validation + connect-flow logic for QR connect
/// (ADDENDUM E). A scanned QR is UNTRUSTED input: the login password is
/// later sent to whatever address we save, so we only accept a plain
/// http(s) URL, prefer home-network hosts, require the GymBuddy health
/// answer and an explicit user confirmation before saving.
library;

/// A validated server address: scheme + host + port only.
class ServerTarget {
  ServerTarget._(this.scheme, this.host, this.port, this.explicitPort);

  final String scheme; // http | https
  final String host; // lower-case, IPv6 without brackets
  final int port; // effective port (80/443 when not given)
  final bool explicitPort;

  /// Base URL to store, e.g. "http://192.168.1.5:8000" (no trailing slash).
  String get baseUrl =>
      Uri(scheme: scheme, host: host, port: explicitPort ? port : null).toString();

  /// "192.168.1.5:8000" / "[fd00::1]:8000" for the UI.
  String get hostPort => '${host.contains(':') ? '[$host]' : host}:$port';

  bool get isLan => isLanHost(host);

  /// A Tailscale address (100.64.0.0/10 or *.ts.net): a private tailnet,
  /// so it gets no "not a home network" warning (ADDENDUM S).
  bool get isTailscale => isTailscaleHost(host);

  /// A Tailscale Funnel address (https://*.ts.net, ADDENDUM U): reachable
  /// from anywhere without the Tailscale app, so it is its own "public" kind.
  bool get isFunnel => scheme == 'https' && host.endsWith('.ts.net') && isTailscaleHost(host);

  /// A Cloudflare quick tunnel (https://NAME.trycloudflare.com, 0.13.2):
  /// reachable from anywhere; only accepted over https.
  bool get isTunnel => scheme == 'https' && isCloudflareTunnelHost(host);

  @override
  String toString() => baseUrl;
}

enum ServerUrlError { empty, tooLong, notUrl, badScheme, noHost, credentials, badPort, notLan, tunnelNeedsHttps }

class ServerUrlResult {
  const ServerUrlResult._(this.target, this.error);
  final ServerTarget? target;
  final ServerUrlError? error;
  bool get ok => error == null;

  /// Short human message for the UI (never echoes the raw text back).
  String get message => switch (error) {
    null => 'OK',
    ServerUrlError.empty => 'The QR code is empty',
    ServerUrlError.tooLong => 'That QR code is not a GymBuddy server address',
    ServerUrlError.notUrl => 'That QR code is not a web address',
    ServerUrlError.badScheme => 'Only http:// or https:// server addresses are allowed',
    ServerUrlError.noHost => 'The address has no host',
    ServerUrlError.credentials => 'Addresses with a username/password are not allowed',
    ServerUrlError.badPort => 'The address has an invalid port',
    ServerUrlError.notLan => '${target?.host ?? 'This host'} is not on your home network',
    ServerUrlError.tunnelNeedsHttps => 'Tunnel addresses must start with https://',
  };
}

final _ipv4 = RegExp(r'^(\d{1,3})\.(\d{1,3})\.(\d{1,3})\.(\d{1,3})$');
final _hostname = RegExp(r'^[a-z0-9]([a-z0-9-]*[a-z0-9])?(\.[a-z0-9]([a-z0-9-]*[a-z0-9])?)*$');

/// True for home-network / localhost-style hosts: 10/8, 172.16/12,
/// 192.168/16, 127/8, "localhost", "*.local", and IPv6 loopback,
/// unique-local (fc00::/7) and link-local (fe80::/10).
bool isLanHost(String rawHost) {
  final host = rawHost.toLowerCase();
  final m = _ipv4.firstMatch(host);
  if (m != null) {
    final o = [for (var i = 1; i <= 4; i++) int.parse(m.group(i)!)];
    if (o.any((x) => x > 255)) return false;
    return o[0] == 10 ||
        (o[0] == 172 && o[1] >= 16 && o[1] <= 31) ||
        (o[0] == 192 && o[1] == 168) ||
        o[0] == 127;
  }
  if (host.contains(':')) {
    if (host == '::1') return true;
    final first = int.tryParse(host.split(':').first, radix: 16);
    if (first == null) return false;
    return (first & 0xfe00) == 0xfc00 || (first & 0xffc0) == 0xfe80;
  }
  if (host == 'localhost') return true;
  return host.endsWith('.local') && host.length > '.local'.length && _hostname.hasMatch(host);
}

/// True for Tailscale hosts: IPv4 100.64.0.0/10 (100.64.0.0 to
/// 100.127.255.255), the tailnet IPv6 range fd7a:115c:a1e0::/48 and MagicDNS
/// names ending in ".ts.net".
bool isTailscaleHost(String rawHost) {
  final host = rawHost.toLowerCase();
  final m = _ipv4.firstMatch(host);
  if (m != null) {
    final o = [for (var i = 1; i <= 4; i++) int.parse(m.group(i)!)];
    if (o.any((x) => x > 255)) return false;
    return o[0] == 100 && o[1] >= 64 && o[1] <= 127;
  }
  if (host.contains(':')) return host.startsWith('fd7a:115c:a1e0:');
  return host.endsWith('.ts.net') && host.length > '.ts.net'.length && _hostname.hasMatch(host);
}

/// True for Cloudflare quick-tunnel hosts: "NAME.trycloudflare.com"
/// (a lookalike such as "trycloudflare.com.evil.net" is not one).
bool isCloudflareTunnelHost(String rawHost) {
  final host = rawHost.toLowerCase();
  const suffix = '.trycloudflare.com';
  return host.endsWith(suffix) && host.length > suffix.length && _hostname.hasMatch(host);
}

/// Parses a scanned (or typed) server address. Only scheme+host+port are
/// kept; any path/query/fragment ("/", "/download") is dropped.
/// Non-LAN hosts fail with [ServerUrlError.notLan] unless [allowPublic]
/// (the user explicitly confirmed); the target is still returned so the
/// UI can name the host in that warning. A Cloudflare tunnel host is only
/// accepted over https (the password goes there): over http it fails with
/// [ServerUrlError.tunnelNeedsHttps] even when [allowPublic]; over https it
/// is the user's own server like a Funnel address (no home-network warning).
ServerUrlResult parseServerUrl(String raw, {bool allowPublic = false}) {
  final text = raw.trim();
  if (text.isEmpty) return const ServerUrlResult._(null, ServerUrlError.empty);
  if (text.length > 2048) return const ServerUrlResult._(null, ServerUrlError.tooLong);
  if (RegExp(r'[\s\x00-\x1f\x7f]').hasMatch(text)) {
    return const ServerUrlResult._(null, ServerUrlError.notUrl);
  }
  final Uri u;
  try {
    u = Uri.parse(text);
  } on FormatException {
    return const ServerUrlResult._(null, ServerUrlError.notUrl);
  }
  if (!u.hasScheme) return const ServerUrlResult._(null, ServerUrlError.notUrl);
  final scheme = u.scheme.toLowerCase();
  if (scheme != 'http' && scheme != 'https') {
    return const ServerUrlResult._(null, ServerUrlError.badScheme);
  }
  if (!u.hasAuthority || u.host.isEmpty) {
    return const ServerUrlResult._(null, ServerUrlError.noHost);
  }
  if (u.userInfo.isNotEmpty) return const ServerUrlResult._(null, ServerUrlError.credentials);
  final host = u.host.toLowerCase();
  if (!host.contains(':') && !_hostname.hasMatch(host)) {
    return const ServerUrlResult._(null, ServerUrlError.noHost);
  }
  if (u.hasPort && (u.port < 1 || u.port > 65535)) {
    return const ServerUrlResult._(null, ServerUrlError.badPort);
  }
  final t = ServerTarget._(scheme, host, u.port, u.hasPort);
  if (isCloudflareTunnelHost(host)) {
    return scheme == 'https'
        ? ServerUrlResult._(t, null)
        : ServerUrlResult._(t, ServerUrlError.tunnelNeedsHttps);
  }
  if (!t.isLan && !t.isTailscale && !allowPublic) return ServerUrlResult._(t, ServerUrlError.notLan);
  return ServerUrlResult._(t, null);
}

/// The neutral 'not reachable from away' hint (0.13.2): no longer assumes
/// Tailscale, the server may be published through a Cloudflare tunnel.
const neutralHint = 'Check that the server and the tunnel are running.';

/// The /api/health answer must be exactly a GymBuddy server.
bool isGymBuddyHealth(Object? json) =>
    json is Map && json['ok'] == true && json['server'] == 'gymbuddy';

enum ProbeResult { ok, notGymBuddy, unreachable }

enum ConnectStatus { connected, cancelled, invalid, notGymBuddy, unreachable }

class ConnectResult {
  const ConnectResult(this.status, this.message, [this.target]);
  final ConnectStatus status;
  final String message;
  final ServerTarget? target;
  bool get connected => status == ConnectStatus.connected;

  /// Worth offering "Scan QR again" for.
  bool get canRetry => status != ConnectStatus.connected && status != ConnectStatus.cancelled;
}

/// The scan -> validate -> health check -> confirm -> save sequence, with
/// every side effect injected so it can be unit tested.
class ConnectFlow {
  ConnectFlow({
    required this.probe,
    required this.confirmPublic,
    required this.confirmConnect,
    required this.save,
  });

  final Future<ProbeResult> Function(ServerTarget target) probe;

  /// Extra warning for a host that is not on the home network.
  final Future<bool> Function(ServerTarget target) confirmPublic;

  /// The mandatory "Connect to <host:port>?" dialog.
  final Future<bool> Function(ServerTarget target) confirmConnect;
  final Future<void> Function(String baseUrl) save;

  Future<ConnectResult> run(String raw) async {
    var parsed = parseServerUrl(raw);
    if (parsed.error == ServerUrlError.notLan) {
      final t = parsed.target!;
      if (!await confirmPublic(t)) {
        return ConnectResult(ConnectStatus.cancelled, 'Not connected', t);
      }
      parsed = parseServerUrl(raw, allowPublic: true);
    }
    final t = parsed.target;
    if (!parsed.ok || t == null) return ConnectResult(ConnectStatus.invalid, parsed.message);
    switch (await probe(t)) {
      case ProbeResult.unreachable:
        return ConnectResult(
          ConnectStatus.unreachable,
          t.isLan
              ? 'Cannot reach ${t.hostPort}. Is the GymBuddy server running and is this phone on the same Wi-Fi?'
              : t.isTailscale && !t.isFunnel
              ? 'Cannot reach ${t.hostPort}. Is the GymBuddy server running and is Tailscale on in the Tailscale app on this phone?'
              : 'Cannot reach ${t.hostPort}. $neutralHint',
          t,
        );
      case ProbeResult.notGymBuddy:
        return ConnectResult(
          ConnectStatus.notGymBuddy,
          '${t.hostPort} is not a GymBuddy server',
          t,
        );
      case ProbeResult.ok:
        break;
    }
    if (!await confirmConnect(t)) {
      return ConnectResult(ConnectStatus.cancelled, 'Not connected', t);
    }
    await save(t.baseUrl);
    return ConnectResult(ConnectStatus.connected, 'Connected to ${t.hostPort}', t);
  }
}

/// "192.168.1.5:8000" for a stored base URL, or null when none/invalid.
String? hostPortOf(String baseUrl) {
  if (baseUrl.trim().isEmpty) return null;
  final r = parseServerUrl(baseUrl, allowPublic: true);
  return r.target?.hostPort;
}

/// First launch: open the scanner automatically once when no server is saved.
bool shouldAutoScan({required String savedUrl, required bool alreadyAutoScanned}) =>
    savedUrl.trim().isEmpty && !alreadyAutoScanned;

/// Errors that mean "the server could not be reached" (vs. the server
/// answering with an error), so the UI can offer "Scan QR again".
bool looksUnreachable(Object e) {
  final s = '$e'.toLowerCase();
  return s.contains('socketexception') ||
      s.contains('timeoutexception') ||
      s.contains('clientexception') ||
      s.contains('connection') ||
      s.contains('cannot reach') ||
      s.contains('failed host lookup') ||
      s.contains('network is unreachable') ||
      s.contains('set the server url');
}
