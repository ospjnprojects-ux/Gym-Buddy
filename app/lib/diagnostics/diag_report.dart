/// One problem report (ADDENDUM D2-A): the wire shape of POST /api/diagnostics
/// plus the phone-only send state. Every text field is redacted when the
/// report is BUILT ([DiagReport.build]), so what is stored, shown, copied and
/// sent is the same text.
library;

import 'dart:convert';

import 'package:uuid/uuid.dart';

import 'breadcrumbs.dart';
import 'redact.dart';

const kindError = 'error', kindCrash = 'crash', kindManual = 'manual';
const maxMessage = 500, maxStack = 8000, maxReportBytes = 32 * 1024;

/// Where a report stands on this phone.
enum DiagState {
  /// Kept on this phone only (no consent to send it).
  local,

  /// The user agreed: waiting for the sender (offline queue).
  queued,

  /// The server answered accepted / duplicate.
  sent,

  /// The server refused it (400/413/422): never retried.
  rejected;

  static DiagState parse(Object? v) => values.firstWhere((s) => s.name == v, orElse: () => local);
}

String _cap(String s, int n) => s.length <= n ? s : s.substring(0, n);

/// FNV-1a 64 as 16 hex characters (pure Dart, stable across runs).
String fnv64(String s) {
  var h = BigInt.parse('cbf29ce484222325', radix: 16);
  final prime = BigInt.parse('100000001b3', radix: 16);
  final mask = (BigInt.one << 64) - BigInt.one;
  for (final b in utf8.encode(s)) {
    h = ((h ^ BigInt.from(b)) * prime) & mask;
  }
  return h.toRadixString(16).padLeft(16, '0');
}

/// The first frame of THIS app in [stack] ('package:gymbuddy/...'), without
/// line/column numbers so the same bug keeps one fingerprint across builds:
/// 'FeedbackCompose._send (package:gymbuddy/feedback_screen.dart)'. Falls
/// back to the first frame, then ''.
String topAppFrame(String stack) {
  final lines = stack.split('\n').map((l) => l.trim()).where((l) => l.isNotEmpty).toList();
  String clean(String l) => l
      .replaceFirst(RegExp(r'^#\d+\s+'), '')
      .replaceAll(RegExp(r':\d+(:\d+)?\)'), ')')
      .replaceAll(RegExp(r'\s+'), ' ');
  for (final l in lines) {
    if (l.contains('package:gymbuddy/')) return clean(l);
  }
  // Kotlin / Java frames: the first com.gymbuddy frame.
  for (final l in lines) {
    if (l.contains('com.gymbuddy.')) return clean(l);
  }
  return lines.isEmpty ? '' : clean(lines.first);
}

/// error type + top app frame + screen (ADDENDUM D2-A).
String fingerprintOf(String errorType, String stack, String screen) =>
    fnv64('$errorType|${topAppFrame(stack)}|$screen');

class DiagReport {
  DiagReport({
    String? clientId,
    required this.fingerprint,
    required this.kind,
    required this.appVersion,
    required this.build,
    this.android = '',
    this.deviceModel = '',
    this.screen = '',
    required this.errorType,
    this.message = '',
    this.stack = '',
    List<Crumb>? breadcrumbs,
    this.freeMb,
    this.totalMb,
    required this.occurredAt,
    this.state = DiagState.local,
    this.repeats = 0,
    this.sentAt,
  }) : clientId = clientId ?? const Uuid().v4(),
       breadcrumbs = breadcrumbs ?? [];

  /// Builds a report from raw values: redacts and caps every text, computes
  /// the fingerprint. The only way capture code makes a report.
  factory DiagReport.build({
    String? clientId,
    required String kind,
    required String errorType,
    required String message,
    required String stack,
    required String screen,
    required List<Crumb> breadcrumbs,
    required DateTime occurredAt,
    String appVersion = '',
    int build = 0,
    String android = '',
    String deviceModel = '',
    int? freeMb,
    int? totalMb,
  }) {
    final type = _cap(cleanCrumb(errorType), 80);
    final st = _cap(redact(stack), maxStack);
    final sc = cleanCrumb(screen);
    return DiagReport(
      clientId: clientId,
      fingerprint: fingerprintOf(type, st, sc),
      kind: kind,
      appVersion: _cap(cleanCrumb(appVersion), 20),
      build: build,
      android: _cap(cleanCrumb(android), 20),
      deviceModel: _cap(cleanCrumb(deviceModel), 60),
      screen: sc,
      errorType: type.isEmpty ? 'Error' : type,
      message: _cap(redact(message), maxMessage),
      stack: st,
      breadcrumbs: breadcrumbs.length > maxBreadcrumbs
          ? breadcrumbs.sublist(breadcrumbs.length - maxBreadcrumbs)
          : List.of(breadcrumbs),
      freeMb: freeMb,
      totalMb: totalMb,
      occurredAt: occurredAt.toUtc(),
    );
  }

  final String clientId, fingerprint, kind;
  String appVersion, android, deviceModel;
  int build;
  final String screen, errorType, message;
  String stack;
  final List<Crumb> breadcrumbs;
  int? freeMb, totalMb;
  final DateTime occurredAt;
  DiagState state;

  /// The same fingerprint again within a few seconds (counted, not stored).
  int repeats;
  DateTime? sentAt;

  /// Exactly what POST /api/diagnostics receives for this report (<= 32 KB:
  /// the stack is cut first, then breadcrumbs).
  Map<String, Object?> toWire() {
    Map<String, Object?> w(String stack, List<Crumb> crumbs) => {
      'client_id': clientId,
      'fingerprint': fingerprint,
      'kind': kind,
      'app_version': appVersion,
      'build': build,
      'android': android,
      'device_model': deviceModel,
      'screen': screen,
      'error_type': errorType,
      'message': message,
      'stack': stack,
      'breadcrumbs': [for (final c in crumbs) c.toJson()],
      'memory': {'free_mb': freeMb, 'total_mb': totalMb},
      'occurred_at': occurredAt.toUtc().toIso8601String(),
    };
    var st = stack, crumbs = breadcrumbs;
    var out = w(st, crumbs);
    while (utf8.encode(jsonEncode(out)).length > maxReportBytes) {
      if (st.length > 200) {
        st = st.substring(0, st.length ~/ 2);
      } else if (crumbs.isNotEmpty) {
        crumbs = crumbs.sublist(1);
      } else {
        break;
      }
      out = w(st, crumbs);
    }
    return out;
  }

  /// Stored form: the wire plus phone-only fields.
  Map<String, Object?> toJson() => {
    ...toWire(),
    'stack': stack,
    'breadcrumbs': [for (final c in breadcrumbs) c.toJson()],
    'state': state.name,
    'repeats': repeats,
    if (sentAt != null) 'sent_at': sentAt!.toUtc().toIso8601String(),
  };

  static DiagReport? fromJson(Object? j) {
    if (j is! Map) return null;
    final id = j['client_id'], fp = j['fingerprint'], at = DateTime.tryParse('${j['occurred_at']}');
    if (id is! String || fp is! String || at == null) return null;
    final mem = j['memory'];
    int? asInt(Object? v) => v is num ? v.toInt() : null;
    return DiagReport(
      clientId: id,
      fingerprint: fp,
      kind: '${j['kind'] ?? kindError}',
      appVersion: '${j['app_version'] ?? ''}',
      build: asInt(j['build']) ?? 0,
      android: '${j['android'] ?? ''}',
      deviceModel: '${j['device_model'] ?? ''}',
      screen: '${j['screen'] ?? ''}',
      errorType: '${j['error_type'] ?? 'Error'}',
      message: '${j['message'] ?? ''}',
      stack: '${j['stack'] ?? ''}',
      breadcrumbs: [
        for (final c in (j['breadcrumbs'] as List?) ?? const []) ?Crumb.fromJson(c),
      ],
      freeMb: mem is Map ? asInt(mem['free_mb']) : null,
      totalMb: mem is Map ? asInt(mem['total_mb']) : null,
      occurredAt: at.toUtc(),
      state: DiagState.parse(j['state']),
      repeats: asInt(j['repeats']) ?? 0,
      sentAt: DateTime.tryParse('${j['sent_at']}')?.toUtc(),
    );
  }

  /// Plain text for Copy (redacted like everything else; ready to paste).
  String toPlainText() {
    final b = StringBuffer()
      ..writeln('Gym Buddy problem report')
      ..writeln('kind: $kind   id: $clientId')
      ..writeln('fingerprint: $fingerprint')
      ..writeln('app: $appVersion (build $build)   Android: $android   device: $deviceModel')
      ..writeln('screen: $screen')
      ..writeln('when: ${occurredAt.toUtc().toIso8601String()}${repeats > 0 ? '   (+$repeats repeats)' : ''}')
      ..writeln('memory: free ${freeMb ?? '?'} MB of ${totalMb ?? '?'} MB')
      ..writeln('error: $errorType')
      ..writeln('message: $message')
      ..writeln('breadcrumbs:');
    for (final c in breadcrumbs) {
      b.writeln('  ${c.t.toUtc().toIso8601String()}  ${c.kind}  ${c.name}');
    }
    b
      ..writeln('stack:')
      ..writeln(stack);
    return b.toString();
  }
}
