/// THE redaction of problem reports (ADDENDUM D2-A). Every text that goes into
/// a report (message, stack, breadcrumb names, native crash text) passes
/// through [redact] and nothing else: one place, one test file.
///
/// Removed: server addresses (URLs, IPs, host names with a port or a common
/// suffix, localhost), file paths (Android, Windows, file://), e-mail
/// addresses, bearer tokens and `key=value` secrets, UUIDs and long hex ids,
/// long random-looking tokens, numbers that look like barcodes or phone
/// numbers (8+ digits, also printed as "8906144 570480"), non-Latin text
/// (Telugu food names) and quoted text that is not a Dart type name (error
/// messages quote the value that failed: that value is user content).
/// Kept: Dart frames (`package:gymbuddy/x.dart:12:3`), type names, short
/// numbers (line numbers, indexes, HTTP status).
library;

final _rules = <(RegExp, String Function(Match))>[
  // Secrets first, before anything can split them.
  (RegExp(r'\bbearer\s+[^\s' "'" r'",;]+', caseSensitive: false), (_) => 'Bearer <token>'),
  (
    RegExp(
      r'\b(access_token|refresh_token|token|api[_-]?key|secret|password|passwd|pin|authorization|cookie|session_id)'
      r'(\s*[=:]\s*)("?)(?!Bearer <token>)[^\s' "'" r'",;&]+',
      caseSensitive: false,
    ),
    (m) => '${m[1]}${m[2]}${m[3]}<redacted>',
  ),
  // Paths and addresses.
  (RegExp(r'\bfile:/{1,3}[^\s' "'" r'"<>()]*', caseSensitive: false), (_) => '<path>'),
  (RegExp(r'\b[a-z][a-z0-9+.\-]*://[^\s' "'" r'"<>()]+', caseSensitive: false), (_) => '<url>'),
  (RegExp(r'(?<![\w.+\-])[\w.+\-]+@[\w\-]+(?:\.[\w\-]+)+'), (_) => '<email>'),
  (RegExp(r'\b[A-Za-z]:[\\/][^\s' "'" r'"<>(),;]*'), (_) => '<path>'),
  (RegExp(r'(?<![\w:.\-/])/(?:[\w.\-@~+]+/)+[\w.\-@~+]*'), (_) => '<path>'),
  (RegExp(r'\[[0-9a-fA-F:]{2,}\](?::\d{1,5})?'), (_) => '<addr>'),
  (RegExp(r'(?<![\w.])\d{1,3}(?:\.\d{1,3}){3}(?::\d{1,5})?(?![\w.])'), (_) => '<addr>'),
  (RegExp(r'\blocalhost(?::\d{1,5})?\b', caseSensitive: false), (_) => '<addr>'),
  (
    RegExp(
      r'(?<![\w\-.])(?:[a-z0-9](?:[a-z0-9\-]*[a-z0-9])?\.)+'
      r'(?:com|net|org|io|dev|app|in|co|local|lan|home|cloud|xyz|me|info|internal)\b(?::\d{1,5})?',
      caseSensitive: false,
    ),
    (_) => '<addr>',
  ),
  // Ids and tokens.
  (RegExp(r'\b[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}\b'), (_) => '<id>'),
  (RegExp(r'\b(?:0x)?[0-9a-fA-F]{16,}\b'), (_) => '<id>'),
  // Linear on long runs: match the whole run, decide in the callback.
  (
    RegExp(r'(?<![\w\-])[A-Za-z0-9_\-]{24,}(?![\w\-])'),
    (m) => _digit.hasMatch(m[0]!) && _letter.hasMatch(m[0]!) ? '<token>' : m[0]!,
  ),
  // Barcode-like / phone-like numbers (EAN-8 .. EAN-14 and longer).
  (RegExp(r'(?<![\d.])\d{6,8} \d{5,7}(?![\d.])'), (_) => '<num>'),
  (RegExp(r'(?<![\d.])\+?\d{8,}(?!\d)'), (_) => '<num>'),
  // User text: anything non-Latin (Telugu names) ...
  (RegExp(r'[^\x00-\x7F]+(?:\s+[^\x00-\x7F]+)*'), (_) => '<text>'),
  // ... and quoted values that are not a Dart type / identifier.
  (RegExp(r"'([^'\n]{0,200})'|" r'"([^"\n]{0,200})"'), (m) {
    final inner = m[1] ?? m[2] ?? '';
    final q = m[0]![0];
    return _typeLike.hasMatch(inner) ? m[0]! : '$q<text>$q';
  }),
];

final _digit = RegExp(r'\d'), _letter = RegExp('[A-Za-z]');

/// `String`, `Map<String, int>?`, `foo_bar`, `<id>` (already redacted).
final _typeLike = RegExp(r'^(?:<\w+>|[A-Za-z_$][\w$.]*(?:<[\w$<>, ?.]*>)?\??)?$');

/// Removes everything that could identify the user, the phone's files or the
/// server from [s]. Pure, never throws (worst case returns a fixed marker).
String redact(String s) {
  if (s.isEmpty) return s;
  try {
    var out = s;
    for (final (re, fn) in _rules) {
      out = out.replaceAllMapped(re, fn);
    }
    return out;
  } catch (_) {
    return '<redaction failed>';
  }
}
