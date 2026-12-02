// The pairing QR encoder must produce exactly the modules of a reference encoder. samples/qr_reference.txt
// was made with the Python `qrcode` library (ECC M, byte mode) for versions 1, 5, 8 and 12 and all 8 masks.
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:gymbuddy_server_gui/qr.dart';

List<int> _hex(String h) => [for (var i = 0; i < h.length; i += 2) int.parse(h.substring(i, i + 2), radix: 16)];

void main() {
  final lines = File('test/samples/qr_reference.txt').readAsLinesSync().where((l) => l.isNotEmpty).toList();

  test('reference file is there', () => expect(lines, hasLength(32)));

  for (final line in lines) {
    final p = line.split('|');
    final data = _hex(p[0]), ver = int.parse(p[1]), mask = int.parse(p[2]);
    test('version $ver mask $mask (${data.length} bytes) matches the reference', () {
      final q = QrCode.encode(data, forceMask: mask, forceVersion: ver);
      final want = p[3].split(',');
      expect(q.size, want.length);
      final got = [for (var y = 0; y < q.size; y++) [for (var x = 0; x < q.size; x++) q.dark(x, y) ? '1' : '0'].join()];
      expect(got, want);
    });
  }

  test('automatic version and mask: smallest version that fits', () {
    final payload = utf8.encode('{"v":1,"addresses":["http://192.168.1.20:8000"],"code":"ABCDEFGHJK"}');
    final q = QrCode.encode(payload);
    final ref = lines.firstWhere((l) => l.startsWith(_hexOf(payload)));
    expect(q.version, int.parse(ref.split('|')[1]));
    expect(q.mask, inInclusiveRange(0, 7));
    expect(() => QrCode.encode(List.filled(3000, 65)), throwsArgumentError);
  });
}

String _hexOf(List<int> b) => b.map((x) => x.toRadixString(16).padLeft(2, '0')).join();
