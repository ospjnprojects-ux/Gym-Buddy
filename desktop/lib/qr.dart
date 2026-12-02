// A small QR Code encoder (byte mode, error correction M) for the pairing QR in the Access tab (ADDENDUM C2).
// No package needed. Follows ISO/IEC 18004 the same way as Project Nayuki's reference encoder; the module
// matrix is checked against the Python `qrcode` library in test/qr_test.dart for every mask.
import 'package:flutter/material.dart';

const _eccPerBlockM = [
  -1, 10, 16, 26, 18, 24, 16, 18, 22, 22, 26, 30, 22, 22, 24, 24, 28, 28, 26, 26, 26, //
  26, 28, 28, 28, 28, 28, 28, 28, 28, 28, 28, 28, 28, 28, 28, 28, 28, 28, 28, 28,
];
const _blocksM = [
  -1, 1, 1, 1, 2, 2, 4, 4, 4, 5, 5, 5, 8, 9, 9, 10, 10, 11, 13, 14, 16, //
  17, 17, 18, 20, 21, 23, 25, 26, 28, 29, 31, 33, 35, 37, 38, 40, 43, 45, 47, 49,
];
const _formatBitsM = 0; // ECC level M in the format information

int _rawModules(int ver) {
  var r = (16 * ver + 128) * ver + 64;
  if (ver >= 2) {
    final n = ver ~/ 7 + 2;
    r -= (25 * n - 10) * n - 55;
    if (ver >= 7) r -= 36;
  }
  return r;
}

int _dataCodewords(int ver) => _rawModules(ver) ~/ 8 - _eccPerBlockM[ver] * _blocksM[ver];

int _gfMul(int x, int y) {
  var z = 0;
  for (var i = 7; i >= 0; i--) {
    z = ((z << 1) ^ ((z >> 7) * 0x11D)) & 0xFF;
    z ^= ((y >> i) & 1) * x;
  }
  return z;
}

List<int> _rsDivisor(int degree) {
  final r = List<int>.filled(degree, 0)..[degree - 1] = 1;
  var root = 1;
  for (var i = 0; i < degree; i++) {
    for (var j = 0; j < r.length; j++) {
      r[j] = _gfMul(r[j], root);
      if (j + 1 < r.length) r[j] ^= r[j + 1];
    }
    root = _gfMul(root, 0x02);
  }
  return r;
}

List<int> _rsRemainder(List<int> data, List<int> div) {
  final r = List<int>.filled(div.length, 0, growable: true);
  for (final b in data) {
    final f = b ^ r.removeAt(0);
    r.add(0);
    for (var i = 0; i < r.length; i++) {
      r[i] ^= _gfMul(div[i], f);
    }
  }
  return r;
}

/// The finished symbol: [size] x [size] modules, true = dark.
class QrCode {
  final int version, size, mask;
  final List<List<bool>> modules;
  QrCode._(this.version, this.size, this.mask, this.modules);

  bool dark(int x, int y) => modules[y][x];

  /// Encodes [bytes] (UTF-8 text) in byte mode, ECC level M, the smallest version 1-40 that fits.
  /// [forceMask] / [forceVersion] exist for the cross-check test only.
  static QrCode encode(List<int> bytes, {int? forceMask, int? forceVersion}) {
    var ver = forceVersion ?? 1;
    while (true) {
      final countBits = ver <= 9 ? 8 : 16;
      final need = 4 + countBits + bytes.length * 8;
      if (need <= _dataCodewords(ver) * 8) break;
      if (forceVersion != null || ver >= 40) throw ArgumentError('too much data for a QR code');
      ver++;
    }
    final bits = <int>[];
    void put(int v, int n) {
      for (var i = n - 1; i >= 0; i--) {
        bits.add((v >> i) & 1);
      }
    }

    put(0x4, 4);
    put(bytes.length, ver <= 9 ? 8 : 16);
    for (final b in bytes) {
      put(b, 8);
    }
    final cap = _dataCodewords(ver) * 8;
    put(0, (cap - bits.length).clamp(0, 4));
    put(0, (8 - bits.length % 8) % 8);
    for (var pad = 0xEC; bits.length < cap; pad ^= 0xEC ^ 0x11) {
      put(pad, 8);
    }
    final data = <int>[for (var i = 0; i < bits.length; i += 8) bits.sublist(i, i + 8).fold(0, (a, b) => a << 1 | b)];
    return _Builder(ver).build(_interleave(ver, data), forceMask);
  }

  static List<int> _interleave(int ver, List<int> data) {
    final numBlocks = _blocksM[ver], eccLen = _eccPerBlockM[ver];
    final raw = _rawModules(ver) ~/ 8;
    final numShort = numBlocks - raw % numBlocks;
    final shortLen = raw ~/ numBlocks;
    final div = _rsDivisor(eccLen);
    final blocks = <List<int>>[];
    var k = 0;
    for (var i = 0; i < numBlocks; i++) {
      final len = shortLen - eccLen + (i < numShort ? 0 : 1);
      final dat = data.sublist(k, k + len);
      k += len;
      final ecc = _rsRemainder(dat, div);
      blocks.add([...dat, if (i < numShort) 0, ...ecc]);
    }
    final out = <int>[];
    for (var i = 0; i < blocks[0].length; i++) {
      for (var j = 0; j < blocks.length; j++) {
        if (i != shortLen - eccLen || j >= numShort) out.add(blocks[j][i]);
      }
    }
    return out;
  }
}

class _Builder {
  final int ver, size;
  late final List<List<bool>> m = List.generate(size, (_) => List.filled(size, false));
  late final List<List<bool>> fn = List.generate(size, (_) => List.filled(size, false));
  _Builder(this.ver) : size = ver * 4 + 17;

  void _set(int x, int y, bool dark) {
    m[y][x] = dark;
    fn[y][x] = true;
  }

  List<int> _alignPositions() {
    if (ver == 1) return [];
    final n = ver ~/ 7 + 2;
    final step = ((ver * 8 + n * 3 + 5) ~/ (n * 4 - 4)) * 2;
    final r = <int>[6];
    for (var pos = size - 7; r.length < n; pos -= step) {
      r.insert(1, pos);
    }
    return r;
  }

  void _functionPatterns() {
    for (var i = 0; i < size; i++) {
      _set(6, i, i % 2 == 0);
      _set(i, 6, i % 2 == 0);
    }
    for (final (cx, cy) in [(3, 3), (size - 4, 3), (3, size - 4)]) {
      for (var dy = -4; dy <= 4; dy++) {
        for (var dx = -4; dx <= 4; dx++) {
          final d = dx.abs() > dy.abs() ? dx.abs() : dy.abs();
          final x = cx + dx, y = cy + dy;
          if (x >= 0 && x < size && y >= 0 && y < size) _set(x, y, d != 2 && d != 4);
        }
      }
    }
    final pos = _alignPositions();
    for (var i = 0; i < pos.length; i++) {
      for (var j = 0; j < pos.length; j++) {
        if ((i == 0 && j == 0) || (i == 0 && j == pos.length - 1) || (i == pos.length - 1 && j == 0)) continue;
        for (var dy = -2; dy <= 2; dy++) {
          for (var dx = -2; dx <= 2; dx++) {
            _set(pos[i] + dx, pos[j] + dy, (dx.abs() > dy.abs() ? dx.abs() : dy.abs()) != 1);
          }
        }
      }
    }
    _format(0);
    if (ver >= 7) {
      var rem = ver;
      for (var i = 0; i < 12; i++) {
        rem = (rem << 1) ^ ((rem >> 11) * 0x1F25);
      }
      final bits = ver << 12 | rem;
      for (var i = 0; i < 18; i++) {
        final b = (bits >> i) & 1 != 0;
        final a = size - 11 + i % 3, c = i ~/ 3;
        _set(a, c, b);
        _set(c, a, b);
      }
    }
  }

  void _format(int mask) {
    final data = _formatBitsM << 3 | mask;
    var rem = data;
    for (var i = 0; i < 10; i++) {
      rem = (rem << 1) ^ ((rem >> 9) * 0x537);
    }
    final bits = (data << 10 | rem) ^ 0x5412;
    bool bit(int i) => (bits >> i) & 1 != 0;
    for (var i = 0; i <= 5; i++) {
      _set(8, i, bit(i));
    }
    _set(8, 7, bit(6));
    _set(8, 8, bit(7));
    _set(7, 8, bit(8));
    for (var i = 9; i < 15; i++) {
      _set(14 - i, 8, bit(i));
    }
    for (var i = 0; i < 8; i++) {
      _set(size - 1 - i, 8, bit(i));
    }
    for (var i = 8; i < 15; i++) {
      _set(8, size - 15 + i, bit(i));
    }
    _set(8, size - 8, true);
  }

  void _codewords(List<int> data) {
    var i = 0;
    for (var right = size - 1; right >= 1; right -= 2) {
      if (right == 6) right = 5;
      for (var vert = 0; vert < size; vert++) {
        for (var j = 0; j < 2; j++) {
          final x = right - j;
          final up = ((right + 1) & 2) == 0;
          final y = up ? size - 1 - vert : vert;
          if (!fn[y][x] && i < data.length * 8) {
            m[y][x] = (data[i >> 3] >> (7 - (i & 7))) & 1 != 0;
            i++;
          }
        }
      }
    }
  }

  static bool _maskBit(int mask, int x, int y) => switch (mask) {
    0 => (x + y) % 2 == 0,
    1 => y % 2 == 0,
    2 => x % 3 == 0,
    3 => (x + y) % 3 == 0,
    4 => (x ~/ 3 + y ~/ 2) % 2 == 0,
    5 => x * y % 2 + x * y % 3 == 0,
    6 => (x * y % 2 + x * y % 3) % 2 == 0,
    _ => ((x + y) % 2 + x * y % 3) % 2 == 0,
  };

  void _applyMask(int mask) {
    for (var y = 0; y < size; y++) {
      for (var x = 0; x < size; x++) {
        if (!fn[y][x] && _maskBit(mask, x, y)) m[y][x] = !m[y][x];
      }
    }
  }

  /// Penalty rules 1 (runs), 2 (2x2 blocks), 3 (finder-like 1:1:3:1:1) and 4 (dark balance).
  int _penalty() {
    var p = 0;
    bool at(int x, int y, bool horizontal) => horizontal ? m[y][x] : m[x][y];
    for (final h in [true, false]) {
      for (var a = 0; a < size; a++) {
        var run = 1;
        for (var b = 1; b < size; b++) {
          if (at(b, a, h) == at(b - 1, a, h)) {
            run++;
            if (run == 5) {
              p += 3;
            } else if (run > 5) {
              p++;
            }
          } else {
            run = 1;
          }
        }
        for (var b = 0; b + 10 < size; b++) {
          final w = [for (var k = 0; k < 11; k++) at(b + k, a, h)];
          const f1 = [true, false, true, true, true, false, true, false, false, false, false];
          const f2 = [false, false, false, false, true, false, true, true, true, false, true];
          bool eq(List<bool> f) => List.generate(11, (k) => w[k] == f[k]).every((e) => e);
          if (eq(f1) || eq(f2)) p += 40;
        }
      }
    }
    for (var y = 0; y + 1 < size; y++) {
      for (var x = 0; x + 1 < size; x++) {
        final c = m[y][x];
        if (c == m[y][x + 1] && c == m[y + 1][x] && c == m[y + 1][x + 1]) p += 3;
      }
    }
    var dark = 0;
    for (final row in m) {
      for (final d in row) {
        if (d) dark++;
      }
    }
    final total = size * size;
    final k = ((dark * 20 - total * 10).abs() + total - 1) ~/ total - 1;
    return p + k * 10;
  }

  QrCode build(List<int> data, int? forceMask) {
    _functionPatterns();
    _codewords(data);
    var mask = forceMask ?? -1;
    if (mask < 0) {
      var best = 1 << 30;
      for (var i = 0; i < 8; i++) {
        _applyMask(i);
        _format(i);
        final pen = _penalty();
        if (pen < best) {
          best = pen;
          mask = i;
        }
        _applyMask(i); // undo (XOR)
      }
    }
    _applyMask(mask);
    _format(mask);
    return QrCode._(ver, size, mask, m);
  }
}

/// Draws a QR code, black on white with the standard 4-module quiet zone (white even in dark mode).
class QrView extends StatelessWidget {
  final QrCode code;
  final double size;
  const QrView({super.key, required this.code, this.size = 200});
  @override
  Widget build(BuildContext context) => SizedBox(
    width: size,
    height: size,
    child: CustomPaint(painter: _QrPainter(code)),
  );
}

class _QrPainter extends CustomPainter {
  final QrCode code;
  _QrPainter(this.code);
  @override
  void paint(Canvas canvas, Size s) {
    canvas.drawRect(Offset.zero & s, Paint()..color = Colors.white);
    final n = code.size + 8;
    final cell = s.width / n;
    final ink = Paint()
      ..color = Colors.black
      ..isAntiAlias = false;
    for (var y = 0; y < code.size; y++) {
      for (var x = 0; x < code.size; x++) {
        if (code.dark(x, y)) {
          canvas.drawRect(Rect.fromLTWH((x + 4) * cell, (y + 4) * cell, cell + 0.5, cell + 0.5), ink);
        }
      }
    }
  }

  @override
  bool shouldRepaint(_QrPainter old) => old.code != code;
}
