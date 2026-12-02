/// The local ring of problem reports (ADDENDUM D2-A): at most 200 entries and
/// about 1 MB, kept in memory and written to one JSON file in the app's
/// private support folder. Adding never waits for the disk (the write is
/// queued and coalesced), never throws, and a broken file reads as empty.
/// Also holds the 'Send problem reports' setting.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'diag_report.dart';

const maxReports = 200, maxRingBytes = 1024 * 1024;

/// The same fingerprint within this window counts as a repeat, not a new entry.
const repeatWindow = Duration(seconds: 10);

/// 'Send problem reports'.
enum SendMode {
  off,

  /// Default: a plain prompt after an error.
  ask,
  always;

  static SendMode parse(Object? v) => values.firstWhere((m) => m.name == v, orElse: () => ask);
}

const sendModeLabels = {SendMode.off: 'Off', SendMode.ask: 'Ask each time', SendMode.always: 'Always'};

class DiagPrefs {
  static const kMode = 'diag_send_mode';
  static final mode = ValueNotifier<SendMode>(SendMode.ask);
  static bool _loaded = false;

  static Future<SendMode> load() async {
    if (_loaded) return mode.value;
    try {
      mode.value = SendMode.parse((await SharedPreferences.getInstance()).getString(kMode));
      _loaded = true;
    } catch (_) {}
    return mode.value;
  }

  static Future<void> set(SendMode m) async {
    mode.value = m;
    _loaded = true;
    try {
      await (await SharedPreferences.getInstance()).setString(kMode, m.name);
    } catch (_) {}
  }

  static void resetForTests() {
    mode.value = SendMode.ask;
    _loaded = false;
  }
}

/// The app's private diagnostics folder (null when the platform has none).
Future<Directory?> defaultDiagDir() async {
  try {
    final d = Directory(p.join((await getApplicationSupportDirectory()).path, 'diagnostics'));
    if (!d.existsSync()) await d.create(recursive: true);
    return d;
  } catch (_) {
    return null;
  }
}

class DiagStore {
  /// [dir] null = memory only (tests).
  DiagStore({this.dir, DateTime Function()? clock}) : clock = clock ?? DateTime.now;

  final Future<Directory?> Function()? dir;
  DateTime Function() clock;
  final changes = ValueNotifier<int>(0);

  /// Oldest first.
  final _items = <DiagReport>[];
  Future<void>? _loading;
  bool _loaded = false;
  Future<void>? _writing;
  bool _again = false;

  /// Newest first.
  List<DiagReport> get all => List.unmodifiable(_items.reversed);

  int get length => _items.length;

  Future<File?> _file() async {
    final d = await dir?.call();
    return d == null ? null : File(p.join(d.path, 'reports.json'));
  }

  /// Reads the file once; later calls return at once.
  Future<void> load() => _loading ??= _load();

  Future<void> _load() async {
    try {
      final f = await _file();
      if (f != null && f.existsSync()) {
        final j = jsonDecode(await f.readAsString());
        final read = [
          for (final e in (j is Map ? j['reports'] as List? : null) ?? const []) ?DiagReport.fromJson(e),
        ];
        final have = {for (final r in _items) r.clientId};
        _items.insertAll(0, read.where((r) => !have.contains(r.clientId)));
        _trim();
      }
    } catch (_) {}
    _loaded = true;
    changes.value++;
  }

  bool get loaded => _loaded;

  /// Adds [r] (or counts it as a repeat of the same fingerprint seen within
  /// [repeatWindow]) and returns the stored entry. Synchronous in memory.
  DiagReport add(DiagReport r) {
    final now = clock();
    for (var i = _items.length - 1; i >= 0; i--) {
      final o = _items[i];
      if (now.difference(o.occurredAt).abs() > repeatWindow) break;
      if (o.fingerprint == r.fingerprint && o.kind == r.kind && r.kind != kindManual) {
        o.repeats++;
        _changed();
        return o;
      }
    }
    _items.add(r);
    _trim();
    _changed();
    return r;
  }

  int _bytes() => _items.fold(0, (n, r) => n + r.stack.length + r.message.length + 600 + r.breadcrumbs.length * 80);

  /// Over 200 entries or ~1 MB: drop the oldest entries, those NOT waiting
  /// to be sent first.
  void _trim() {
    while (_items.length > maxReports || (_items.length > 1 && _bytes() > maxRingBytes)) {
      final i = _items.indexWhere((r) => r.state != DiagState.queued);
      _items.removeAt(i < 0 ? 0 : i);
    }
  }

  DiagReport? byId(String id) {
    for (final r in _items) {
      if (r.clientId == id) return r;
    }
    return null;
  }

  /// Oldest first, at most [limit].
  List<DiagReport> queued(int limit) => _items.where((r) => r.state == DiagState.queued).take(limit).toList();

  void setState(Iterable<String> ids, DiagState s) {
    final set = ids.toSet();
    for (final r in _items) {
      if (set.contains(r.clientId)) {
        r.state = s;
        if (s == DiagState.sent) r.sentAt = clock().toUtc();
      }
    }
    _changed();
  }

  void clear() {
    _items.clear();
    _changed();
  }

  /// An entry was changed in place (facts filled in later).
  void touch() => _changed();

  void _changed() {
    changes.value++;
    _persist();
  }

  /// Coalesced background write (tmp file + rename).
  void _persist() {
    if (dir == null) return;
    if (_writing != null) {
      _again = true;
      return;
    }
    _writing = _write().whenComplete(() {
      _writing = null;
      if (_again) {
        _again = false;
        _persist();
      }
    });
  }

  Future<void> _write() async {
    try {
      await load();
      final f = await _file();
      if (f == null) return;
      final tmp = File('${f.path}.part');
      await tmp.writeAsString(jsonEncode({'v': 1, 'reports': [for (final r in _items) r.toJson()]}), flush: true);
      await tmp.rename(f.path);
    } catch (_) {}
  }

  /// Waits for pending writes (tests, app pause).
  Future<void> flush() async {
    while (_writing != null) {
      await _writing;
    }
  }
}
