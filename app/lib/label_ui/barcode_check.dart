/// GS1 barcode checks for the scanner (ADDENDUM F2 / F1.0 RESULT): check
/// digits, UPC-A (12 digits) = EAN-13 with a leading 0, UPC-E expansion, and
/// the number PRINTED under the bars as read by the label OCR (an EAN-13 was
/// once mis-scanned as a different, also valid, UPC-A).
library;

final _digits = RegExp(r'^\d+$');

/// GS1 check digit for [body] (all digits except the check digit).
int gs1CheckDigit(String body) {
  var sum = 0;
  for (var i = 0; i < body.length; i++) {
    // weights 3,1,3,1,... from the RIGHT of the body
    final d = body.codeUnitAt(body.length - 1 - i) - 48;
    sum += i.isEven ? d * 3 : d;
  }
  return (10 - sum % 10) % 10;
}

/// True when [code] is EAN-8, UPC-A, EAN-13 or GTIN-14 with a correct check digit.
bool gs1Valid(String code) {
  if (!_digits.hasMatch(code)) return false;
  if (code.length != 8 && code.length != 12 && code.length != 13 && code.length != 14) return false;
  return gs1CheckDigit(code.substring(0, code.length - 1)) == code.codeUnitAt(code.length - 1) - 48;
}

/// UPC-E (8 digits: number system 0/1 + 6 + check) -> UPC-A (12), or null.
String? upcEToA(String code) {
  if (code.length != 8 || !_digits.hasMatch(code)) return null;
  final ns = code[0];
  if (ns != '0' && ns != '1') return null;
  final d = code.substring(1, 7);
  final check = code[7];
  final last = d[5];
  final body = switch (last) {
    '0' || '1' || '2' => '${d.substring(0, 2)}${last}0000${d.substring(2, 5)}',
    '3' => '${d.substring(0, 3)}00000${d.substring(3, 5)}',
    '4' => '${d.substring(0, 4)}00000${d[4]}',
    _ => '${d.substring(0, 5)}0000$last',
  };
  return '$ns$body$check';
}

/// A scanned product code is acceptable: digits, a GS1 length and a correct
/// check digit (8 digits: EAN-8 or UPC-E).
bool validProductBarcode(String code) {
  if (!_digits.hasMatch(code)) return false;
  if (gs1Valid(code)) return true;
  final a = upcEToA(code);
  return a != null && gs1Valid(a);
}

/// Other spellings of the same product: a 12-digit UPC-A and the 13-digit
/// EAN-13 with a leading 0 are one product (as the server treats them).
List<String> barcodeAliases(String code) {
  if (!_digits.hasMatch(code)) return const [];
  if (code.length == 12) return ['0$code'];
  if (code.length == 13 && code.startsWith('0')) return [code.substring(1)];
  return const [];
}

/// Same product number (identical, or UPC-A vs EAN-13 with a leading 0).
bool sameBarcode(String a, String b) => a == b || barcodeAliases(a).contains(b);

/// Lines of a label that carry other long numbers (licence, batch, phone).
final _notBarcode = RegExp(
  r'lic|fssai|batch|b\.?\s?no|lot|mrp|mfg|pkd|exp|best before|use by|customer|care|phone|tel|'
  r'call|toll|\+91|www|@|regd|fssc|iso',
  caseSensitive: false,
);

/// Product numbers printed on the label (OCR lines), most likely first.
/// A run of digits may be split by spaces, '|' or '-' (as under the bars:
/// "8 906144 570480", "8906144|5704807"). Only GS1-valid numbers count; a
/// 14-digit run whose first 13 digits are a valid EAN-13 counts as that
/// EAN-13 (OCR often adds a trailing mark).
List<String> printedBarcodes(Iterable<String> lines) {
  final out = <String>[];
  final run = RegExp(r'\d(?:[\d ]|[|\-](?=\d))*\d');
  for (final line in lines) {
    if (_notBarcode.hasMatch(line)) continue;
    for (final m in run.allMatches(line)) {
      final d = m.group(0)!.replaceAll(RegExp(r'[^\d]'), '');
      String? hit;
      if ((d.length == 8 || d.length == 12 || d.length == 13) && gs1Valid(d)) {
        hit = d;
      } else if (d.length == 14) {
        if (gs1Valid(d.substring(0, 13))) {
          hit = d.substring(0, 13);
        } else if (gs1Valid(d.substring(1))) {
          hit = d.substring(1);
        }
      }
      if (hit != null && !out.contains(hit)) out.add(hit);
    }
  }
  // longer numbers (EAN-13 / UPC-A) are the product code far more often than EAN-8
  out.sort((a, b) => b.length.compareTo(a.length));
  return out;
}

/// The printed number that disagrees with the scanned [scanned] code, if any
/// (none when the label shows the scanned number or nothing readable).
String? barcodeMismatch(String scanned, Iterable<String> lines) {
  final printed = printedBarcodes(lines).where((p) => p.length >= 12).toList();
  if (printed.isEmpty) return null;
  if (printed.any((p) => sameBarcode(p, scanned))) return null;
  return printed.first;
}

/// Scanner guard: accepts a code once it was read [needed] times (a single
/// stray read of a valid but wrong number is the F1.0 mis-scan). Codes that
/// fail the check digit are ignored.
class ScanVote {
  ScanVote({this.needed = 2});
  final int needed;
  final _seen = <String, int>{};

  /// Returns the accepted code, or null while still collecting.
  String? add(String raw) {
    final v = raw.trim();
    if (!validProductBarcode(v)) return null;
    // count aliases together (a UPC-A may come back as EAN-13 with a 0)
    final key = _seen.keys.firstWhere((k) => sameBarcode(k, v), orElse: () => v);
    final n = (_seen[key] ?? 0) + 1;
    _seen[key] = n;
    return n >= needed ? key : null;
  }

  void reset() => _seen.clear();
}
