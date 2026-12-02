// Models, repo-root discovery and the /admin/* HTTP client (CONTRACT.md ADDENDUM C).
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;

// ---------------------------------------------------------------- helpers
int _int(Object? v) => v is num ? v.toInt() : int.tryParse('$v') ?? 0;
bool _bool(Object? v) => v == true || v == 1 || v == 'true';
String _str(Object? v) => v == null ? '' : '$v';
String? _strOrNull(Object? v) => v == null || '$v'.isEmpty ? null : '$v';
Map<String, dynamic> _map(Object? v) => v is Map ? v.cast<String, dynamic>() : {};
List<Map<String, dynamic>> _list(Object? v) =>
    v is List ? v.whereType<Map>().map((e) => e.cast<String, dynamic>()).toList() : [];

/// "12s ago", "3 min ago", "2 h ago" - plain language for the tables.
String timeAgo(String iso, {DateTime? now}) {
  final t = DateTime.tryParse(iso);
  if (t == null) return iso.isEmpty ? 'never' : iso;
  final d = (now ?? DateTime.now()).toUtc().difference(t.toUtc());
  if (d.inSeconds < 5) return 'just now';
  if (d.inSeconds < 60) return '${d.inSeconds}s ago';
  if (d.inMinutes < 60) return '${d.inMinutes} min ago';
  if (d.inHours < 48) return '${d.inHours} h ago';
  return '${d.inDays} days ago';
}

// ----------------------------------------------------------------- models
class McpConfig {
  final bool enabled;
  final bool writesEnabled;
  final Map<String, bool> tools;
  const McpConfig({this.enabled = false, this.writesEnabled = false, this.tools = const {}});

  factory McpConfig.fromJson(Object? j) {
    final m = _map(j);
    return McpConfig(
      enabled: _bool(m['enabled']),
      writesEnabled: _bool(m['writes_enabled']),
      tools: _map(m['tools']).map((k, v) => MapEntry(k, _bool(v))),
    );
  }
  Map<String, dynamic> toJson() => {'enabled': enabled, 'writes_enabled': writesEnabled, 'tools': tools};

  McpConfig copyWith({bool? enabled, bool? writesEnabled, Map<String, bool>? tools}) => McpConfig(
    enabled: enabled ?? this.enabled,
    writesEnabled: writesEnabled ?? this.writesEnabled,
    tools: tools ?? this.tools,
  );
}

/// Tailscale ("Anywhere") info from /admin/status. state: running | needs_login | stopped | not_installed | unknown.
class TailscaleInfo {
  final bool installed;
  final String state, ip, dnsName, url, nameUrl;

  /// ADDENDUM U: Tailscale Funnel (public https address) - active flag and its URL.
  final bool funnelActive;
  final String funnelUrl;
  const TailscaleInfo({
    this.funnelActive = false,
    this.funnelUrl = '',
    this.installed = false,
    this.state = 'unknown',
    this.ip = '',
    this.dnsName = '',
    this.url = '',
    this.nameUrl = '',
  });
  bool get running => state == 'running';

  factory TailscaleInfo.fromJson(Object? j) {
    final m = _map(j), f = _map(m['funnel']);
    return TailscaleInfo(
      funnelActive: _bool(f['active']),
      funnelUrl: _str(f['url']),
      installed: _bool(m['installed']),
      state: m['state'] == null ? 'unknown' : _str(m['state']),
      ip: _str(m['ip']),
      dnsName: _str(m['dns_name']),
      url: _str(m['url']),
      nameUrl: _str(m['name_url']),
    );
  }
}

/// One address of this server: kind is 'lan' (Wi-Fi) or 'tailscale' (Anywhere).
class AddressInfo {
  final String kind, url;
  const AddressInfo(this.kind, this.url);
}

class ServerStatus {
  final TailscaleInfo tailscale;
  final List<AddressInfo> addresses;
  final bool running;
  final String version;
  final int uptimeS;
  final int port;
  final String lanUrl;
  final int devicesConnected;
  final McpConfig mcp;
  final bool apkPublished;
  final String apkVersion;
  final int apkBuild;
  final int feedbackNew;
  final int mediaBytes;

  /// Wi-Fi address (falls back to the older lan_url field).
  String get wifiUrl {
    for (final a in addresses) {
      if (a.kind == 'lan') return a.url;
    }
    return lanUrl;
  }

  /// Public (Funnel) https address, empty when Funnel is off.
  String get publicUrl {
    for (final a in addresses) {
      if (a.kind == 'public') return a.url;
    }
    return tailscale.funnelActive ? tailscale.funnelUrl : '';
  }

  /// Cloudflare tunnel address, empty when no tunnel is running.
  String get tunnelUrl {
    for (final a in addresses) {
      if (a.kind == 'tunnel') return a.url;
    }
    return '';
  }

  /// Anywhere address, only when Tailscale is running.
  String get anywhereUrl {
    for (final a in addresses) {
      if (a.kind == 'tailscale') return a.url;
    }
    return tailscale.running ? tailscale.url : '';
  }

  const ServerStatus({
    this.tailscale = const TailscaleInfo(),
    this.addresses = const [],
    this.feedbackNew = 0,
    this.mediaBytes = 0,
    this.running = true,
    this.version = '',
    this.uptimeS = 0,
    this.port = 8000,
    this.lanUrl = '',
    this.devicesConnected = 0,
    this.mcp = const McpConfig(),
    this.apkPublished = false,
    this.apkVersion = '',
    this.apkBuild = 0,
  });

  factory ServerStatus.fromJson(Object? j) {
    final m = _map(j), apk = _map(m['apk']);
    final addrs = m['addresses'];
    return ServerStatus(
      tailscale: TailscaleInfo.fromJson(m['tailscale']),
      addresses: [
        if (addrs is List)
          for (final a in addrs)
            if (a is Map && _str(a['url']).isNotEmpty) AddressInfo(_str(a['kind']), _str(a['url'])),
      ],
      running: m['running'] == null || _bool(m['running']),
      version: _str(m['version']),
      uptimeS: _int(m['uptime_s']),
      port: m['port'] == null ? 8000 : _int(m['port']),
      lanUrl: _str(m['lan_url']),
      devicesConnected: _int(m['devices_connected']),
      mcp: McpConfig.fromJson(m['mcp']),
      apkPublished: _bool(apk['published']),
      apkVersion: _str(apk['version']),
      apkBuild: _int(apk['build']),
      feedbackNew: _int(m['feedback_new']),
      mediaBytes: _int(m['media_bytes']),
    );
  }
}

/// Cloudflare quick tunnel. state: stopped | starting | running | error.
class TunnelInfo {
  final bool installed;
  final String state, url, startedAt, error;
  const TunnelInfo({this.installed = true, this.state = 'stopped', this.url = '', this.startedAt = '', this.error = ''});
  bool get running => state == 'running';
  bool get starting => state == 'starting';

  factory TunnelInfo.fromJson(Object? j) {
    final m = _map(j);
    return TunnelInfo(
      installed: m['installed'] == null ? true : _bool(m['installed']),
      state: m['state'] == null ? 'stopped' : _str(m['state']),
      url: _str(m['url']),
      startedAt: _str(m['started_at']),
      error: _str(m['error']),
    );
  }
}

/// ADDENDUM U: registration control. mode: open | invite | closed.
class RegistrationInfo {
  final String mode;

  /// false = the server picked the mode itself (default) and the owner has not chosen yet.
  final bool explicit, publicSeen;
  final int activeInvites;
  const RegistrationInfo({this.mode = 'open', this.explicit = true, this.publicSeen = false, this.activeInvites = 0});

  factory RegistrationInfo.fromJson(Object? j) {
    final m = _map(j);
    return RegistrationInfo(
      mode: m['mode'] == null ? 'open' : _str(m['mode']),
      explicit: m['explicit'] == null ? true : _bool(m['explicit']),
      publicSeen: _bool(m['public_seen']),
      activeInvites: _int(m['active_invites']),
    );
  }
}

/// One invite code. The full [code] only exists in the answer to "create" (shown once);
/// lists only carry [hint] (like "AB******"). status: active | used | revoked | expired.
class InviteInfo {
  final String id, hint, label, status, createdAt, expiresAt, usedBy, code;
  const InviteInfo({
    required this.id,
    this.hint = '',
    this.label = '',
    this.status = 'active',
    this.createdAt = '',
    this.expiresAt = '',
    this.usedBy = '',
    this.code = '',
  });

  bool get active => status == 'active';

  factory InviteInfo.fromJson(Map<String, dynamic> m) => InviteInfo(
    id: _str(m['id']),
    hint: _str(m['hint']),
    label: _str(m['label']),
    status: m['status'] == null ? 'active' : _str(m['status']),
    createdAt: _str(m['created_at']),
    expiresAt: _str(m['expires_at']),
    usedBy: _str(m['used_by']),
    code: _str(m['code']),
  );
}

class ClientInfo {
  final String id, kind, ip, userAgent, lastSeen, activity;
  final String? username;
  final int requests;
  const ClientInfo({
    required this.id,
    this.kind = 'other',
    this.username,
    this.ip = '',
    this.userAgent = '',
    this.lastSeen = '',
    this.activity = 'idle',
    this.requests = 0,
  });
  factory ClientInfo.fromJson(Map<String, dynamic> m) => ClientInfo(
    id: _str(m['id']),
    kind: _str(m['kind']).isEmpty ? 'other' : _str(m['kind']),
    username: _strOrNull(m['username']),
    ip: _str(m['ip']),
    userAgent: _str(m['user_agent']),
    lastSeen: _str(m['last_seen']),
    activity: _str(m['activity']).isEmpty ? 'idle' : _str(m['activity']),
    requests: _int(m['requests']),
  );
}

class UserInfo {
  final String id, username, createdAt, lastSeen;
  final int notes, sessions, routines;
  final bool disabled;

  /// ADDENDUM J: totals only (never which products).
  final int contribProducts, contribPhotos;
  final String lastContribAt;
  const UserInfo({
    required this.id,
    required this.username,
    this.createdAt = '',
    this.lastSeen = '',
    this.notes = 0,
    this.sessions = 0,
    this.routines = 0,
    this.disabled = false,
    this.contribProducts = 0,
    this.contribPhotos = 0,
    this.lastContribAt = '',
  });
  factory UserInfo.fromJson(Map<String, dynamic> m) => UserInfo(
    id: _str(m['id']),
    username: _str(m['username']),
    createdAt: _str(m['created_at']),
    lastSeen: _str(m['last_seen']),
    notes: _int(m['notes']),
    sessions: _int(m['sessions']),
    routines: _int(m['routines']),
    disabled: _bool(m['disabled']),
    contribProducts: _int(m['contrib_products']),
    contribPhotos: _int(m['contrib_photos']),
    lastContribAt: _str(m['last_contrib_at']),
  );
}

String _plural(int n, String one, String many) => n == 1 ? '1 $one' : '$n $many';

/// "Contributed 12 products, 31 photos" (numbers only - the server never says which products).
String contributionLabel(UserInfo u) => u.contribProducts == 0 && u.contribPhotos == 0
    ? 'No contributions to the product database yet'
    : 'Contributed ${_plural(u.contribProducts, 'product', 'products')}, '
          '${_plural(u.contribPhotos, 'photo', 'photos')}';

// ---------------------------------------------------- products (ADDENDUM J)
const productPhotoRoles = ['nutrition', 'ingredients', 'product'];
const productNutrientKeys = ['kcal', 'protein', 'carbs', 'fat', 'sugars', 'fiber', 'salt', 'sat_fat'];

double? _num(Object? v) {
  if (v is num) return v.isFinite ? v.toDouble() : null;
  if (v == null) return null;
  final d = double.tryParse('$v'.trim());
  return d != null && d.isFinite ? d : null;
}

class ProductInfo {
  final String barcode, name, brand, quantity, ingredientsText, source, createdAt, updatedAt;
  final double? servingSizeG;

  /// Per 100 g; keys from [productNutrientKeys], value null = unknown.
  final Map<String, double?> nutrients;
  final Map<String, bool> photos;
  const ProductInfo({
    required this.barcode,
    this.name = '',
    this.brand = '',
    this.quantity = '',
    this.servingSizeG,
    this.nutrients = const {},
    this.ingredientsText = '',
    this.source = '',
    this.photos = const {},
    this.createdAt = '',
    this.updatedAt = '',
  });

  double? get kcal => nutrients['kcal'];
  bool hasPhoto(String role) => photos[role] == true;
  int get photoCount => productPhotoRoles.where(hasPhoto).length;
  bool get hasNutrition => nutrients.values.any((v) => v != null);

  factory ProductInfo.fromJson(Map<String, dynamic> m) {
    final n = _map(m['nutrients']), p = _map(m['photos']);
    return ProductInfo(
      barcode: _str(m['barcode']),
      name: _str(m['name']),
      brand: _str(m['brand']),
      quantity: _str(m['quantity']),
      servingSizeG: _num(m['serving_size_g']),
      // nested "nutrients" (phone shape) or flat "<key>_100g" columns (table shape)
      nutrients: {for (final k in productNutrientKeys) k: _num(n.containsKey(k) ? n[k] : m['${k}_100g'])},
      ingredientsText: _str(m['ingredients_text']),
      source: _str(m['source']),
      photos: {
        for (final r in productPhotoRoles)
          r: p[r] is List ? (p[r] as List).isNotEmpty : _bool(p[r] ?? m['has_${r}_photo'] ?? m['photo_$r']),
      },
      createdAt: _str(m['created_at']),
      updatedAt: _str(m['updated_at']),
    );
  }

  /// PUT body (same shape as GET / POST /api/products).
  Map<String, dynamic> toEditJson() => {
    'barcode': barcode,
    'name': name,
    'brand': brand,
    'quantity': quantity,
    'serving_size_g': servingSizeG,
    'nutrients': {for (final k in productNutrientKeys) k: nutrients[k]},
    'ingredients_text': ingredientsText,
  };

  ProductInfo copyWith({
    String? name,
    String? brand,
    String? quantity,
    double? Function()? servingSizeG,
    Map<String, double?>? nutrients,
    String? ingredientsText,
    Map<String, bool>? photos,
  }) => ProductInfo(
    barcode: barcode,
    name: name ?? this.name,
    brand: brand ?? this.brand,
    quantity: quantity ?? this.quantity,
    servingSizeG: servingSizeG != null ? servingSizeG() : this.servingSizeG,
    nutrients: nutrients ?? this.nutrients,
    ingredientsText: ingredientsText ?? this.ingredientsText,
    source: source,
    photos: photos ?? this.photos,
    createdAt: createdAt,
    updatedAt: updatedAt,
  );
}

class ProductStats {
  final int products, withNutrition, withIngredients, photos;
  const ProductStats({this.products = 0, this.withNutrition = 0, this.withIngredients = 0, this.photos = 0});
  factory ProductStats.fromJson(Object? j) {
    final m = _map(j);
    return ProductStats(
      products: _int(m['products']),
      withNutrition: _int(m['with_nutrition']),
      withIngredients: _int(m['with_ingredients']),
      photos: _int(m['photos']),
    );
  }
}

class ProductPage {
  final List<ProductInfo> items;

  /// Total matches when the server says so, else null.
  final int? total;
  const ProductPage(this.items, [this.total]);
  factory ProductPage.fromJson(Object? r) {
    final raw = r is Map ? (r['items'] ?? r['products'] ?? r['results']) : r;
    final items = _list(raw).map(ProductInfo.fromJson).where((p) => p.barcode.isNotEmpty).toList();
    final t = r is Map ? (r['total'] ?? r['count']) : null;
    return ProductPage(items, t == null ? null : _int(t));
  }
}

/// Image type from the first bytes (the server sniffs the same way). Null = not an accepted image.
String? sniffImageMime(List<int> b) {
  if (b.length >= 3 && b[0] == 0xFF && b[1] == 0xD8 && b[2] == 0xFF) return 'image/jpeg';
  if (b.length >= 8 && b[0] == 0x89 && b[1] == 0x50 && b[2] == 0x4E && b[3] == 0x47) return 'image/png';
  if (b.length >= 12 &&
      String.fromCharCodes(b.sublist(0, 4)) == 'RIFF' &&
      String.fromCharCodes(b.sublist(8, 12)) == 'WEBP') {
    return 'image/webp';
  }
  return null;
}

const maxProductPhotoBytes = 8 * 1024 * 1024;

/// Plain-language check of an edited product against the server's limits; null = fine.
String? validateProduct(ProductInfo p) {
  if (p.name.length > 200) return 'The name is too long (200 characters at most).';
  if (p.brand.length > 100) return 'The brand is too long (100 characters at most).';
  if (p.quantity.length > 50) return 'The package size is too long (50 characters at most).';
  if (p.ingredientsText.length > 5000) return 'The ingredients text is too long (5000 characters at most).';
  final s = p.servingSizeG;
  if (s != null && (s < 0 || s > 5000)) return 'Serving size must be between 0 and 5000 g.';
  for (final e in p.nutrients.entries) {
    final v = e.value;
    if (v == null) continue;
    final max = e.key == 'kcal' ? 900 : 100;
    if (v < 0 || v > max) return '${nutrientLabel(e.key)} must be between 0 and $max per 100 g.';
  }
  return null;
}

String nutrientLabel(String k) => switch (k) {
  'kcal' => 'Calories (kcal)',
  'protein' => 'Protein (g)',
  'carbs' => 'Carbs (g)',
  'fat' => 'Fat (g)',
  'sugars' => 'Sugars (g)',
  'fiber' => 'Fibre (g)',
  'salt' => 'Salt (g)',
  'sat_fat' => 'Saturated fat (g)',
  _ => k,
};

String photoRoleLabel(String r) => switch (r) {
  'nutrition' => 'Nutrition table',
  'ingredients' => 'Ingredients',
  _ => 'Product',
};

class McpCall {
  final String time, tool, argsSummary;
  final bool ok;
  final int ms;
  const McpCall({this.time = '', this.tool = '', this.argsSummary = '', this.ok = true, this.ms = 0});
  factory McpCall.fromJson(Map<String, dynamic> m) => McpCall(
    time: _str(m['time']),
    tool: _str(m['tool']),
    argsSummary: _str(m['args_summary']),
    ok: m['ok'] == null || _bool(m['ok']),
    ms: _int(m['ms']),
  );
}

/// A stored photo / voice note / video (CONTRACT ADDENDUM I "MediaRef").
class MediaRef {
  final String id, kind, mime, createdAt;
  final int bytes;
  final int? durationS;
  const MediaRef({
    required this.id,
    this.kind = 'photo',
    this.mime = '',
    this.bytes = 0,
    this.durationS,
    this.createdAt = '',
  });
  factory MediaRef.fromJson(Map<String, dynamic> m) => MediaRef(
    id: _str(m['id']),
    kind: _str(m['kind']).isEmpty ? 'photo' : _str(m['kind']),
    mime: _str(m['mime']),
    bytes: _int(m['bytes']),
    durationS: m['duration_s'] == null ? null : _int(m['duration_s']),
    createdAt: _str(m['created_at']),
  );
  static List<MediaRef> listFrom(Object? v) => _list(v).map(MediaRef.fromJson).where((r) => r.id.isNotEmpty).toList();

  /// File extension for saving a temp copy (the default Windows app picks it by extension).
  String get extension {
    final mt = mime.toLowerCase().split(';').first.trim();
    const known = {
      'image/jpeg': 'jpg',
      'image/png': 'png',
      'image/webp': 'webp',
      'audio/mp4': 'm4a',
      'audio/m4a': 'm4a',
      'audio/x-m4a': 'm4a',
      'audio/aac': 'aac',
      'audio/mpeg': 'mp3',
      'audio/ogg': 'ogg',
      'audio/wav': 'wav',
      'video/mp4': 'mp4',
      'video/3gpp': '3gp',
      'video/quicktime': 'mov',
      'video/webm': 'webm',
    };
    return known[mt] ??
        switch (kind) {
          'voice' => 'm4a',
          'video' => 'mp4',
          _ => 'jpg',
        };
  }
}

/// "0:42", "1:05:09".
String formatDuration(Duration d) {
  final h = d.inHours, m = d.inMinutes % 60, s = d.inSeconds % 60;
  String two(int v) => v.toString().padLeft(2, '0');
  return h > 0 ? '$h:${two(m)}:${two(s)}' : '$m:${two(s)}';
}

/// "820 KB", "12.4 MB".
String formatBytes(int b) {
  if (b < 1024) return '$b bytes';
  if (b < 1024 * 1024) return '${(b / 1024).round()} KB';
  if (b < 1024 * 1024 * 1024) return '${(b / (1024 * 1024)).toStringAsFixed(1)} MB';
  return '${(b / (1024 * 1024 * 1024)).toStringAsFixed(2)} GB';
}

const feedbackStatuses = ['new', 'seen', 'done'];

class FeedbackItem {
  final String userId, username, id, kind, message, appVersion, createdAt, status;
  final String? screen;
  final List<MediaRef> voice;
  const FeedbackItem({
    required this.userId,
    required this.id,
    this.username = '',
    this.kind = 'other',
    this.message = '',
    this.voice = const [],
    this.appVersion = '',
    this.screen,
    this.createdAt = '',
    this.status = 'new',
  });
  factory FeedbackItem.fromJson(Map<String, dynamic> m) {
    final st = _str(m['status']).toLowerCase();
    final kind = _str(m['kind']).toLowerCase();
    return FeedbackItem(
      userId: _str(m['user_id']),
      username: _str(m['username']),
      id: _str(m['id']),
      kind: const ['idea', 'bug', 'other'].contains(kind) ? kind : 'other',
      message: _str(m['message']),
      voice: MediaRef.listFrom(m['voice']),
      appVersion: _str(m['app_version']),
      screen: _strOrNull(m['screen']),
      createdAt: _str(m['created_at']),
      status: feedbackStatuses.contains(st) ? st : 'new',
    );
  }
  FeedbackItem withStatus(String s) => FeedbackItem(
    userId: userId,
    username: username,
    id: id,
    kind: kind,
    message: message,
    voice: voice,
    appVersion: appVersion,
    screen: screen,
    createdAt: createdAt,
    status: s,
  );
}

/// Counts of what a purge would delete / did delete (CONTRACT ADDENDUM M).
class PurgePreview {
  final Map<String, int> counts;
  final int mediaFiles;
  const PurgePreview({this.counts = const {}, this.mediaFiles = 0});
  factory PurgePreview.fromJson(Map<String, dynamic> m) {
    final Object? src = m['counts'] is Map ? m['counts'] : (m['deleted'] is Map ? m['deleted'] : m);
    final out = <String, int>{};
    if (src is Map) {
      for (final e in src.entries) {
        final v = e.value;
        if (v is num && e.key != 'media_files') out['${e.key}'] = v.toInt();
      }
    }
    final mf = m['media_files'];
    return PurgePreview(counts: out, mediaFiles: mf is num ? mf.toInt() : 0);
  }
  int get total => counts.values.fold(0, (a, b) => a + b) + mediaFiles;

  /// "3 notes, 2 workouts, ..." (only non-zero), for the result message.
  String get summary {
    final parts = [
      for (final e in counts.entries)
        if (e.value > 0) '${e.value} ${e.key.replaceAll('_', ' ')}',
      if (mediaFiles > 0) '$mediaFiles media files',
    ];
    return parts.join(', ');
  }
}

// ------------------------------------------------- console (ADDENDUM L1)
int? _intOrNull(Object? v) => v == null ? null : (v is num ? v.toInt() : int.tryParse('$v'));

const logLevels = ['DEBUG', 'INFO', 'WARN', 'ERROR'];
const logCategories = ['http', 'vault', 'sync', 'update', 'tunnel', 'admin', 'food', 'system'];

/// 0 DEBUG .. 3 ERROR (unknown counts as INFO), for "this level and above" filters.
int logLevelRank(String level) {
  final i = logLevels.indexOf(level.toUpperCase() == 'WARNING' ? 'WARN' : level.toUpperCase());
  return i < 0 ? 1 : i;
}

/// One structured server event from GET /admin/logs `events`.
class LogEvent {
  final int seq;
  final String ts, level, cat, msg;
  final String? route, clientKind;
  final int? status, ms, bytesIn, bytesOut;
  const LogEvent({
    required this.seq,
    this.ts = '',
    this.level = 'INFO',
    this.cat = 'system',
    this.msg = '',
    this.route,
    this.status,
    this.ms,
    this.clientKind,
    this.bytesIn,
    this.bytesOut,
  });

  factory LogEvent.fromJson(Map<String, dynamic> m) {
    final lv = _str(m['level']).toUpperCase();
    return LogEvent(
      seq: _int(m['seq']),
      ts: _str(m['ts']),
      level: lv == 'WARNING' ? 'WARN' : (logLevels.contains(lv) ? lv : 'INFO'),
      cat: _str(m['cat']).isEmpty ? 'system' : _str(m['cat']),
      msg: _str(m['msg']),
      route: _strOrNull(m['route']),
      status: _intOrNull(m['status']),
      ms: _intOrNull(m['ms']),
      clientKind: _strOrNull(m['client_kind']),
      bytesIn: _intOrNull(m['bytes_in']),
      bytesOut: _intOrNull(m['bytes_out']),
    );
  }

  /// "21:27:18" in local time (falls back to the raw text).
  String get clock {
    final t = DateTime.tryParse(ts);
    if (t == null) return ts;
    final l = t.toLocal();
    String two(int v) => v.toString().padLeft(2, '0');
    return '${two(l.hour)}:${two(l.minute)}:${two(l.second)}';
  }

  /// One plain line, used for Copy / Export.
  String toLine() => '$ts  ${level.padRight(5)}  ${cat.padRight(6)}  $msg';

  /// Every field, one per line (the row-click detail).
  String toDetail() => [
    'seq: $seq',
    'time: $ts',
    'level: $level',
    'category: $cat',
    'message: $msg',
    if (route != null) 'route: $route',
    if (status != null) 'status: $status',
    if (ms != null) 'took: $ms ms',
    if (clientKind != null) 'client: $clientKind',
    if (bytesIn != null) 'bytes in: $bytesIn',
    if (bytesOut != null) 'bytes out: $bytesOut',
  ].join('\n');
}

/// GET /admin/logs. [hasEvents] is false on a server from before ADDENDUM L1 (only `lines`).
class LogPage {
  final List<String> lines;
  final List<LogEvent> events;
  final int nextSeq;
  final bool hasEvents;
  const LogPage({this.lines = const [], this.events = const [], this.nextSeq = 0, this.hasEvents = true});

  factory LogPage.fromJson(Object? j) {
    final m = _map(j), l = m['lines'];
    return LogPage(
      lines: l is List ? l.map(_str).toList() : const [],
      events: _list(m['events']).map(LogEvent.fromJson).toList(),
      nextSeq: _int(m['next_seq']),
      hasEvents: m.containsKey('events'),
    );
  }
}

/// One grouped server error (same fingerprint = same problem). [trace] only comes from the detail call.
class ServerErrorInfo {
  final String id, fingerprint, firstSeen, lastSeen, level, cat, message, route, trace;
  final int count;
  final int? status;
  final bool acked;
  const ServerErrorInfo({
    required this.id,
    this.fingerprint = '',
    this.firstSeen = '',
    this.lastSeen = '',
    this.count = 1,
    this.level = 'ERROR',
    this.cat = 'system',
    this.message = '',
    this.route = '',
    this.status,
    this.acked = false,
    this.trace = '',
  });

  factory ServerErrorInfo.fromJson(Map<String, dynamic> m) => ServerErrorInfo(
    id: _str(m['id']),
    fingerprint: _str(m['fingerprint']),
    firstSeen: _str(m['first_seen']),
    lastSeen: _str(m['last_seen']),
    count: m['count'] == null ? 1 : _int(m['count']),
    level: _str(m['level']).isEmpty ? 'ERROR' : _str(m['level']).toUpperCase(),
    cat: _str(m['cat']).isEmpty ? 'system' : _str(m['cat']),
    message: _str(m['message']),
    route: _str(m['route']),
    status: _intOrNull(m['status']),
    acked: _bool(m['acked']),
    trace: _str(m['trace']),
  );

  ServerErrorInfo withAcked() => ServerErrorInfo(
    id: id,
    fingerprint: fingerprint,
    firstSeen: firstSeen,
    lastSeen: lastSeen,
    count: count,
    level: level,
    cat: cat,
    message: message,
    route: route,
    status: status,
    acked: true,
    trace: trace,
  );

  /// Plain text ready to paste into a chat. The server already redacted message and trace.
  String report({String serverVersion = ''}) => [
    'GymBuddy server error report',
    if (serverVersion.isNotEmpty) 'Server version: $serverVersion',
    'Error: $message',
    'Level: $level   Category: $cat',
    if (route.isNotEmpty) 'Route: $route${status == null ? '' : ' (status $status)'}',
    'Seen $count time${count == 1 ? '' : 's'}: first $firstSeen, last $lastSeen',
    if (fingerprint.isNotEmpty) 'Fingerprint: $fingerprint',
    if (trace.isNotEmpty) ...['', 'Traceback:', trace.trimRight()],
  ].join('\n');
}

class ErrorList {
  final List<ServerErrorInfo> errors;
  final int unacked;
  const ErrorList({this.errors = const [], this.unacked = 0});
  factory ErrorList.fromJson(Object? j) {
    final m = _map(j);
    final errs = _list(m['errors']).map(ServerErrorInfo.fromJson).where((e) => e.id.isNotEmpty).toList();
    return ErrorList(errors: errs, unacked: m['unacked'] == null ? errs.where((e) => !e.acked).length : _int(m['unacked']));
  }
}

/// A request the server is answering right now.
class InFlightRequest {
  final String id, method, route, started, clientKind;
  final int elapsedMs, bytesIn;
  const InFlightRequest({
    this.id = '',
    this.method = '',
    this.route = '',
    this.started = '',
    this.clientKind = '',
    this.elapsedMs = 0,
    this.bytesIn = 0,
  });
  factory InFlightRequest.fromJson(Map<String, dynamic> m) => InFlightRequest(
    id: _str(m['id']),
    method: _str(m['method']),
    route: _str(m['route']),
    started: _str(m['started']),
    clientKind: _str(m['client_kind']),
    elapsedMs: _int(m['elapsed_ms']),
    bytesIn: _int(m['bytes_in']),
  );
}

/// One finished request (newest first in [ActivityInfo.recent]).
class RecentRequest {
  final String ts, method, route, clientKind;
  final int status, ms, bytesIn, bytesOut;
  const RecentRequest({
    this.ts = '',
    this.method = '',
    this.route = '',
    this.clientKind = '',
    this.status = 0,
    this.ms = 0,
    this.bytesIn = 0,
    this.bytesOut = 0,
  });
  factory RecentRequest.fromJson(Map<String, dynamic> m) => RecentRequest(
    ts: _str(m['ts']),
    method: _str(m['method']),
    route: _str(m['route']),
    clientKind: _str(m['client_kind']),
    status: _int(m['status']),
    ms: _int(m['ms']),
    bytesIn: _int(m['bytes_in']),
    bytesOut: _int(m['bytes_out']),
  );
}

class ActivityInfo {
  final List<InFlightRequest> inFlight;
  final List<RecentRequest> recent;

  /// Requests per minute, oldest first (30 values).
  final List<int> perMinute;
  final int totalRequests, totalErrors, totalBytesIn, totalBytesOut;
  final int vaultBytesLastHour, vaultItemsLastHour, apkDownloadsLastHour;
  final String tunnelState;
  const ActivityInfo({
    this.inFlight = const [],
    this.recent = const [],
    this.perMinute = const [],
    this.totalRequests = 0,
    this.totalErrors = 0,
    this.totalBytesIn = 0,
    this.totalBytesOut = 0,
    this.vaultBytesLastHour = 0,
    this.vaultItemsLastHour = 0,
    this.apkDownloadsLastHour = 0,
    this.tunnelState = 'unknown',
  });

  factory ActivityInfo.fromJson(Object? j) {
    final m = _map(j), t = _map(m['totals']), up = _map(m['uploads']), jobs = _map(m['jobs']);
    final pm = m['per_minute'];
    return ActivityInfo(
      inFlight: _list(m['in_flight']).map(InFlightRequest.fromJson).toList(),
      recent: _list(m['recent']).map(RecentRequest.fromJson).toList(),
      perMinute: pm is List ? pm.map(_int).toList() : const [],
      totalRequests: _int(t['requests']),
      totalErrors: _int(t['errors']),
      totalBytesIn: _int(t['bytes_in']),
      totalBytesOut: _int(t['bytes_out']),
      vaultBytesLastHour: _int(up['vault_bytes_last_hour']),
      vaultItemsLastHour: _int(up['vault_items_last_hour']),
      apkDownloadsLastHour: _int(jobs['apk_downloads_last_hour']),
      tunnelState: _map(jobs['tunnel'])['state'] == null ? 'unknown' : _str(_map(jobs['tunnel'])['state']),
    );
  }
}

/// GET /admin/stats. Null = the server could not measure it.
class ServerStats {
  final int uptimeS, pid, threads, devicesConnected;
  final double? cpuPct, rssMb, dbMb, vaultMb, mediaMb, diskFreeGb, hostCpuPct, hostRamUsedGb, hostRamTotalGb;
  const ServerStats({
    this.uptimeS = 0,
    this.pid = 0,
    this.threads = 0,
    this.devicesConnected = 0,
    this.cpuPct,
    this.rssMb,
    this.dbMb,
    this.vaultMb,
    this.mediaMb,
    this.diskFreeGb,
    this.hostCpuPct,
    this.hostRamUsedGb,
    this.hostRamTotalGb,
  });

  factory ServerStats.fromJson(Object? j) {
    final m = _map(j), h = _map(m['host']);
    return ServerStats(
      uptimeS: _int(m['uptime_s']),
      pid: _int(m['pid']),
      threads: _int(m['threads']),
      devicesConnected: _int(m['devices_connected']),
      cpuPct: _num(m['cpu_pct']),
      rssMb: _num(m['rss_mb']),
      dbMb: _num(m['db_mb']),
      vaultMb: _num(m['vault_mb']),
      mediaMb: _num(m['media_mb']),
      diskFreeGb: _num(m['disk_free_gb']),
      hostCpuPct: _num(h['cpu_pct']),
      hostRamUsedGb: _num(h['ram_used_gb']),
      hostRamTotalGb: _num(h['ram_total_gb']),
    );
  }
}

/// "3 d 4 h", "2 h 05 min", "4 min 10 s".
String formatUptime(int s) {
  final d = Duration(seconds: s < 0 ? 0 : s);
  if (d.inDays > 0) return '${d.inDays} d ${d.inHours % 24} h';
  if (d.inHours > 0) return '${d.inHours} h ${(d.inMinutes % 60).toString().padLeft(2, '0')} min';
  if (d.inMinutes > 0) return '${d.inMinutes} min ${d.inSeconds % 60} s';
  return '${d.inSeconds} s';
}

// ------------------------------------------------------------- repo paths
class RepoPaths {
  final String root;

  /// Optional override of server/data (same GYMBUDDY_DATA env var the server honours).
  final String? dataDir;
  const RepoPaths(this.root, {this.dataDir});
  String get serverDir => '$root\\server';
  String get venvPython => '$serverDir\\.venv\\Scripts\\python.exe';
  String get venvPythonW => '$serverDir\\.venv\\Scripts\\pythonw.exe';
  String get dataPath => (dataDir ?? '').trim().isEmpty ? '$serverDir\\data' : dataDir!.trim();
  String get adminTokenFile => '$dataPath\\admin_token';
  String get cliScript => '$serverDir\\gymbuddy_cli.py';
  String get cloudflaredExe => '$root\\tools\\cloudflared\\cloudflared.exe';
  String get mcpScript => '$serverDir\\gymbuddy_mcp.py';

  /// GYMBUDDY_ROOT, else walk up from each start dir until server/main.py exists.
  static String? findRoot({
    required Map<String, String> env,
    required List<String> startDirs,
    bool Function(String path)? exists,
  }) {
    final ex = exists ?? (p) => File(p).existsSync();
    bool isRoot(String d) => ex('$d\\server\\main.py');
    final envRoot = env['GYMBUDDY_ROOT']?.trim();
    if (envRoot != null && envRoot.isNotEmpty) {
      final r = envRoot.replaceAll('/', '\\').replaceAll(RegExp(r'\\+$'), '');
      if (isRoot(r)) return r;
    }
    for (final start in startDirs) {
      var dir = start.replaceAll('/', '\\').replaceAll(RegExp(r'\\+$'), '');
      while (dir.isNotEmpty) {
        if (isRoot(dir)) return dir;
        final cut = dir.lastIndexOf('\\');
        if (cut <= 0) break;
        dir = dir.substring(0, cut);
      }
    }
    return null;
  }

  /// Ready-to-paste Claude Desktop config (same shape as `gymbuddy mcp config`).
  String claudeDesktopConfig() => const JsonEncoder.withIndent('  ').convert({
    'mcpServers': {
      'gymbuddy': {
        'command': venvPython,
        'args': [mcpScript],
      },
    },
  });
  String claudeCodeCommand() => 'claude mcp add gymbuddy -- "$venvPython" "$mcpScript"';
}

// -------------------------------------------------------------- API layer
/// Plain-language error shown to the user.
class ApiException implements Exception {
  final String message;
  final int? status;
  const ApiException(this.message, [this.status]);
  @override
  String toString() => message;
}

abstract class AdminApi {
  String get baseUrl;
  Future<bool> health();
  Future<ServerStatus> status();
  Future<List<ClientInfo>> clients();
  Future<void> shutdown();
  Future<McpConfig> getMcp();
  Future<McpConfig> setMcp(McpConfig config);
  Future<List<McpCall>> mcpLog({int n = 100});
  Future<List<UserInfo>> users();
  Future<void> resetPassword(String userId, String password);
  Future<void> setDisabled(String userId, bool disabled);
  Future<String> backup();
  Future<List<String>> logs({int n = 200});

  // Cloudflare tunnel (v0.14)
  Future<TunnelInfo> tunnel();
  Future<TunnelInfo> startTunnel();
  Future<TunnelInfo> stopTunnel();

  // ADDENDUM U
  Future<RegistrationInfo> getRegistration();
  Future<RegistrationInfo> setRegistration(String mode);
  Future<List<InviteInfo>> invites();

  /// Creates an invite; the returned [InviteInfo.code] is shown to the owner once.
  Future<InviteInfo> createInvite({String label = '', int? expiresHours});
  Future<void> revokeInvite(String id);

  // ADDENDUM I
  Future<List<FeedbackItem>> feedback({String? userId, String? status});
  Future<void> setFeedbackStatus(String userId, String id, String status);

  /// ADDENDUM M: what a purge would delete (null [userId] = all users).
  Future<PurgePreview> purgePreview({String? userId});

  /// ADDENDUM M: deletes synced data (keeps users and feedback). Sends confirm=true.
  Future<PurgePreview> purge({String? userId});

  /// URL of a media file (needs [authHeaders]).
  String mediaUrl(String userId, String id);

  /// Headers for Image.network & friends (the admin key).
  Map<String, String> get authHeaders;

  /// Streams a media file to [destPath] and returns the file.
  Future<File> downloadMedia(String userId, String id, String destPath);

  // ADDENDUM J - shared product database
  Future<ProductStats> productStats();
  Future<ProductPage> products({String query = '', int limit = 50, int offset = 0});
  Future<ProductInfo> product(String barcode);
  Future<ProductInfo?> updateProduct(ProductInfo p);
  Future<void> deleteProduct(String barcode);
  Future<void> deleteProductPhoto(String barcode, String role);
  Future<void> replaceProductPhoto(String barcode, String role, List<int> bytes, String mime);

  /// URL of a product photo (needs [authHeaders]).
  String productPhotoUrl(String barcode, String role);

  // ADDENDUM L1 - server console. An older server answers 404 (or /admin/logs without `events`).
  /// Structured events newer than [since] (all levels; the GUI filters on screen).
  Future<LogPage> events({int n = 1000, int since = 0});
  Future<ErrorList> errors();

  /// One error with its (redacted) traceback.
  Future<ServerErrorInfo> errorDetail(String id);
  Future<void> ackError(String id);
  Future<void> ackAllErrors();
  Future<ActivityInfo> activity();
  Future<ServerStats> stats();
}

class HttpAdminApi implements AdminApi {
  @override
  final String baseUrl;
  final String tokenFile;
  final http.Client _client;
  final Duration timeout;
  String? _token;

  HttpAdminApi({
    required this.baseUrl,
    required this.tokenFile,
    http.Client? client,
    this.timeout = const Duration(seconds: 3),
  }) : _client = client ?? http.Client();

  String? _readToken() {
    try {
      final f = File(tokenFile);
      if (!f.existsSync()) return null;
      final t = f.readAsStringSync().trim();
      return t.isEmpty ? null : t;
    } catch (_) {
      return null;
    }
  }

  Future<Object?> _call(
    String method,
    String path, [
    Object? body,
    ({List<int> bytes, String mime})? raw,
    Duration? wait,
    void Function(Map<String, String> headers)? onHeaders,
  ]) async {
    _token ??= _readToken();
    if (_token == null) {
      throw const ApiException(
        "The server's admin key file (server\\data\\admin_token) is missing. "
        'An up-to-date server creates it when it starts: stop the old server where it was started, '
        'then press Start here.',
      );
    }
    final uri = Uri.parse('$baseUrl$path');
    final headers = {'X-Admin-Token': _token!, 'Content-Type': raw?.mime ?? 'application/json'};
    final Object payload = raw?.bytes ?? jsonEncode(body ?? {});
    http.Response r;
    try {
      r = await (switch (method) {
        'GET' => _client.get(uri, headers: headers),
        'PUT' => _client.put(uri, headers: headers, body: payload),
        'DELETE' => _client.delete(uri, headers: headers),
        _ => _client.post(uri, headers: headers, body: payload),
      }).timeout(wait ?? timeout);
    } on TimeoutException {
      throw const ApiException('The server did not answer in time.');
    } catch (_) {
      throw const ApiException("Can't reach the server on this computer.");
    }
    onHeaders?.call(r.headers);
    if (r.statusCode == 403) {
      _token = null; // re-read next time (server may have created a new key)
      throw const ApiException(
        "The server didn't accept this window's admin key. Try stopping and starting the server.",
        403,
      );
    }
    Object? data;
    try {
      data = r.body.isEmpty ? null : jsonDecode(r.body);
    } catch (_) {
      data = null;
    }
    if (r.statusCode >= 400) {
      final detail = data is Map && data['detail'] is String ? data['detail'] as String : '';
      if (r.statusCode == 404 && (detail.isEmpty || detail == 'Not Found')) {
        throw const ApiException(
          "This server version doesn't support that feature yet. Update the server and restart it.",
          404,
        );
      }
      throw ApiException(
        detail.isNotEmpty ? detail : 'The server reported a problem (code ${r.statusCode}).',
        r.statusCode,
      );
    }
    return data;
  }

  /// A raw admin-key call for the THIS-PC-only control routes (ADDENDUM C2: operators, pairing codes,
  /// panel approval, remote switches). Same errors as every other admin call.
  Future<Object?> adminCall(String method, String path, [Object? body]) => _call(method, path, body);

  @override
  Future<bool> health() async {
    try {
      final r = await _client.get(Uri.parse('$baseUrl/api/health')).timeout(timeout);
      return r.statusCode == 200 && _map(jsonDecode(r.body))['ok'] == true;
    } catch (_) {
      return false;
    }
  }

  @override
  Future<ServerStatus> status() async => ServerStatus.fromJson(await _call('GET', '/admin/status'));
  @override
  Future<TunnelInfo> tunnel() async => TunnelInfo.fromJson(await _call('GET', '/admin/tunnel'));
  @override
  Future<TunnelInfo> startTunnel() async => TunnelInfo.fromJson(await _call('POST', '/admin/tunnel/start'));
  @override
  Future<TunnelInfo> stopTunnel() async => TunnelInfo.fromJson(await _call('POST', '/admin/tunnel/stop'));
  @override
  Future<RegistrationInfo> getRegistration() async =>
      RegistrationInfo.fromJson(await _call('GET', '/admin/registration'));
  @override
  Future<RegistrationInfo> setRegistration(String mode) async =>
      RegistrationInfo.fromJson(await _call('POST', '/admin/registration', {'mode': mode}));

  @override
  Future<List<InviteInfo>> invites() async => _list(await _call('GET', '/admin/invites')).map(InviteInfo.fromJson).toList();

  @override
  Future<InviteInfo> createInvite({String label = '', int? expiresHours}) async => InviteInfo.fromJson(
    _map(await _call('POST', '/admin/invites', {if (label.isNotEmpty) 'label': label, 'expires_in_hours': ?expiresHours})),
  );

  @override
  Future<void> revokeInvite(String id) => _call('POST', '/admin/invites/${Uri.encodeComponent(id)}/revoke');

  @override
  Future<List<ClientInfo>> clients() async =>
      _list(await _call('GET', '/admin/clients')).map(ClientInfo.fromJson).toList();
  @override
  Future<void> shutdown() => _call('POST', '/admin/shutdown');
  @override
  Future<McpConfig> getMcp() async => McpConfig.fromJson(await _call('GET', '/admin/mcp'));
  @override
  Future<McpConfig> setMcp(McpConfig c) async {
    final r = await _call('POST', '/admin/mcp', c.toJson());
    return r is Map ? McpConfig.fromJson(r) : c;
  }

  @override
  Future<List<McpCall>> mcpLog({int n = 100}) async {
    final r = await _call('GET', '/admin/mcp/log?n=$n');
    return _list(r is Map ? r['calls'] ?? r['items'] : r).map(McpCall.fromJson).toList();
  }

  @override
  Future<List<UserInfo>> users() async => _list(await _call('GET', '/admin/users')).map(UserInfo.fromJson).toList();
  @override
  Future<void> resetPassword(String id, String password) =>
      _call('POST', '/admin/users/${Uri.encodeComponent(id)}/reset-password', {'password': password});
  @override
  Future<void> setDisabled(String id, bool disabled) =>
      _call('POST', '/admin/users/${Uri.encodeComponent(id)}/disabled', {'disabled': disabled});
  @override
  Future<String> backup() async => _str(_map(await _call('POST', '/admin/backup'))['path']);
  @override
  Future<List<String>> logs({int n = 200}) async {
    final l = _map(await _call('GET', '/admin/logs?n=$n'))['lines'];
    return l is List ? l.map(_str).toList() : [];
  }

  // ------------------------------------------------------------ ADDENDUM I
  static Object? _items(Object? r) => r is Map ? (r['items'] ?? r['feedback']) : r;

  String _query(Map<String, String?> q) {
    final parts = [
      for (final e in q.entries)
        if (e.value != null && e.value!.isNotEmpty) '${e.key}=${Uri.encodeQueryComponent(e.value!)}',
    ];
    return parts.isEmpty ? '' : '?${parts.join('&')}';
  }

  @override
  Future<List<FeedbackItem>> feedback({String? userId, String? status}) async {
    final r = await _call('GET', '/admin/feedback${_query({'user_id': userId, 'status': status})}');
    return _list(_items(r)).map(FeedbackItem.fromJson).toList();
  }

  @override
  Future<void> setFeedbackStatus(String userId, String id, String status) => _call(
    'POST',
    '/admin/feedback/${Uri.encodeComponent(userId)}/${Uri.encodeComponent(id)}/status',
    {'status': status},
  );

  @override
  Future<PurgePreview> purgePreview({String? userId}) async =>
      PurgePreview.fromJson(_map(await _call('GET', '/admin/purge/preview${_query({'user_id': userId})}')));

  @override
  Future<PurgePreview> purge({String? userId}) async => PurgePreview.fromJson(
    _map(
      await _call('POST', '/admin/purge', {
        'scope': userId == null ? 'all' : 'user',
        if (userId != null) 'user_id': int.tryParse(userId) ?? userId,
        'confirm': true,
      }),
    ),
  );

  @override
  String mediaUrl(String userId, String id) =>
      '$baseUrl/admin/media/${Uri.encodeComponent(userId)}/${Uri.encodeComponent(id)}';

  @override
  Map<String, String> get authHeaders {
    _token ??= _readToken();
    return _token == null ? const {} : {'X-Admin-Token': _token!};
  }

  @override
  Future<File> downloadMedia(String userId, String id, String destPath) async {
    final headers = authHeaders;
    if (headers.isEmpty) throw const ApiException("The server's admin key file is missing.");
    final http.StreamedResponse r;
    try {
      r = await _client
          .send(http.Request('GET', Uri.parse(mediaUrl(userId, id)))..headers.addAll(headers))
          .timeout(const Duration(seconds: 15));
    } on TimeoutException {
      throw const ApiException('The server did not answer in time.');
    } catch (_) {
      throw const ApiException("Can't reach the server on this computer.");
    }
    if (r.statusCode != 200) {
      await r.stream.drain<void>().catchError((_) {});
      if (r.statusCode == 403) _token = null;
      throw ApiException(switch (r.statusCode) {
        404 => 'This file is not on the server (yet). The phone uploads it on its next sync.',
        403 => "The server didn't accept this window's admin key.",
        _ => "Couldn't download the file (code ${r.statusCode}).",
      }, r.statusCode);
    }
    final file = File(destPath);
    final part = File('$destPath.part');
    try {
      await part.parent.create(recursive: true);
      final sink = part.openWrite();
      try {
        await r.stream.timeout(const Duration(seconds: 30)).pipe(sink);
      } finally {
        await sink.close().catchError((_) {});
      }
      if (file.existsSync()) file.deleteSync();
      return await part.rename(destPath);
    } catch (e) {
      try {
        if (part.existsSync()) part.deleteSync();
      } catch (_) {}
      throw ApiException("Couldn't save the file on this computer: $e");
    }
  }

  // ------------------------------------------------------------ ADDENDUM J
  static String _bc(String barcode) => '/admin/products/${Uri.encodeComponent(barcode)}';

  /// Single-product calls: the list endpoint exists, so a 404 means the product (or photo) is gone.
  Future<Object?> _productCall(
    String method,
    String path, {
    Object? body,
    ({List<int> bytes, String mime})? raw,
    String gone = 'This product is no longer in the database. It may have been deleted.',
  }) async {
    try {
      return await _call(method, path, body, raw, raw == null ? null : const Duration(seconds: 30));
    } on ApiException catch (e) {
      throw switch (e.status) {
        404 => ApiException(gone, 404),
        413 => const ApiException('That photo is too big. Use a photo under 8 MB.', 413),
        415 => const ApiException('That file is not a photo the server accepts (use JPEG, PNG or WebP).', 415),
        422 => ApiException(
          e.message.startsWith('The server reported a problem')
              ? 'The server did not accept these values. Check the numbers and try again.'
              : e.message,
          422,
        ),
        _ => e,
      };
    }
  }

  @override
  Future<ProductStats> productStats() async => ProductStats.fromJson(await _call('GET', '/admin/products/stats'));

  @override
  Future<ProductPage> products({String query = '', int limit = 50, int offset = 0}) async {
    int? total;
    final r = await _call(
      'GET',
      '/admin/products${_query({'query': query.trim(), 'limit': '$limit', 'offset': '$offset'})}',
      null,
      null,
      null,
      (h) => total = int.tryParse((h['x-total-count'] ?? '').trim()),
    );
    // The server sends a plain list and the total match count in the X-Total-Count header.
    final page = ProductPage.fromJson(r);
    return total == null ? page : ProductPage(page.items, total);
  }

  @override
  Future<ProductInfo> product(String barcode) async {
    final r = _map(await _productCall('GET', _bc(barcode)));
    return ProductInfo.fromJson(r['product'] is Map ? _map(r['product']) : r);
  }

  @override
  Future<ProductInfo?> updateProduct(ProductInfo p) async {
    final r = _map(await _productCall('PUT', _bc(p.barcode), body: p.toEditJson()));
    final m = r['product'] is Map ? _map(r['product']) : r;
    return m['barcode'] == null ? null : ProductInfo.fromJson(m);
  }

  @override
  Future<void> deleteProduct(String barcode) => _productCall('DELETE', _bc(barcode));

  @override
  Future<void> deleteProductPhoto(String barcode, String role) =>
      _productCall('DELETE', '${_bc(barcode)}/photo/${Uri.encodeComponent(role)}', gone: 'That photo is already gone.');

  @override
  Future<void> replaceProductPhoto(String barcode, String role, List<int> bytes, String mime) =>
      _productCall('PUT', '${_bc(barcode)}/photo/${Uri.encodeComponent(role)}', raw: (bytes: bytes, mime: mime));

  @override
  String productPhotoUrl(String barcode, String role) => '$baseUrl${_bc(barcode)}/photo/${Uri.encodeComponent(role)}';

  // ----------------------------------------------------------- ADDENDUM L1
  @override
  Future<LogPage> events({int n = 1000, int since = 0}) async =>
      LogPage.fromJson(await _call('GET', '/admin/logs?n=$n&level=DEBUG${since > 0 ? '&since=$since' : ''}'));

  @override
  Future<ErrorList> errors() async => ErrorList.fromJson(await _call('GET', '/admin/errors'));

  @override
  Future<ServerErrorInfo> errorDetail(String id) async {
    try {
      return ServerErrorInfo.fromJson(_map(await _call('GET', '/admin/errors/${Uri.encodeComponent(id)}')));
    } on ApiException catch (e) {
      throw e.status == 404 ? const ApiException('This error is no longer on the server.', 404) : e;
    }
  }

  @override
  Future<void> ackError(String id) => _call('POST', '/admin/errors/${Uri.encodeComponent(id)}/ack');

  @override
  Future<void> ackAllErrors() => _call('POST', '/admin/errors/ack_all');

  @override
  Future<ActivityInfo> activity() async => ActivityInfo.fromJson(await _call('GET', '/admin/activity'));

  @override
  Future<ServerStats> stats() async => ServerStats.fromJson(await _call('GET', '/admin/stats'));
}

/// Where temp copies of voice notes / videos go (inside the user's temp folder, never server/data).
String mediaTempPath(String userId, MediaRef m) {
  String safe(String s) => s.replaceAll(RegExp(r'[^A-Za-z0-9_-]'), '_');
  return '${Directory.systemTemp.path}\\gymbuddy_server_gui\\${safe(userId)}_${safe(m.id)}.${m.extension}';
}

/// Downloads once and reuses the temp copy when it is already complete.
Future<File> cachedMedia(AdminApi api, String userId, MediaRef m) async {
  final path = mediaTempPath(userId, m);
  final f = File(path);
  if (f.existsSync() && f.lengthSync() > 0 && (m.bytes <= 0 || f.lengthSync() == m.bytes)) return f;
  return api.downloadMedia(userId, m.id, path);
}
