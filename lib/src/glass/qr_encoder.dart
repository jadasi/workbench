/// A small QR Code (ISO/IEC 18004, Model 2) encoder for the HUD `qr`
/// figure (design system §5.2, Phase D8).
///
/// Scope is deliberately narrow so it stays auditable: byte mode only,
/// error-correction level M only, versions 1 to 10 (up to [qrMaxBytes]
/// bytes, 57 x 57 modules at most). The smallest version that fits is
/// chosen, and the mask is the lowest-penalty one by the standard's four
/// rules. The module matrix is verified against an independent encoder in
/// `test/glass/qr_encoder_test.dart`.
///
/// Pure Dart, no Flutter imports.
library;

import 'dart:convert';
import 'dart:typed_data';

/// The most bytes a QR symbol this encoder can produce carries (version 10,
/// level M, byte mode).
const int qrMaxBytes = 213;

/// Highest version this encoder produces.
const int qrMaxVersion = 10;

/// Side of a version's symbol in modules.
int qrSizeForVersion(int version) => 17 + 4 * version;

/// An encoded QR symbol: a square module matrix, true = dark.
final class QrCode {
  QrCode._(this.version, this.mask, this._modules);

  /// Symbol version, 1..[qrMaxVersion].
  final int version;

  /// Mask pattern chosen, 0..7.
  final int mask;

  final List<Uint8List> _modules;

  /// Modules per side.
  int get size => qrSizeForVersion(version);

  /// True when the module at column [x], row [y] is dark. Outside the
  /// symbol is light (the quiet zone).
  bool isDark(int x, int y) =>
      x >= 0 && y >= 0 && x < size && y < size && _modules[y][x] != 0;
}

/// Encodes [text] (UTF-8, byte mode, level M), or returns null when it needs
/// more than [qrMaxBytes] bytes or is empty.
///
/// [forceMask] pins the mask (tests only); null picks the lowest penalty.
QrCode? encodeQr(String text, {int? forceMask}) =>
    encodeQrBytes(utf8.encode(text), forceMask: forceMask);

/// Byte-level [encodeQr].
QrCode? encodeQrBytes(List<int> data, {int? forceMask}) {
  if (data.isEmpty || data.length > qrMaxBytes) {
    return null;
  }
  var version = 1;
  while (data.length > _byteCapacity(version)) {
    version += 1;
  }
  final codewords = _interleavedCodewords(version, data);
  final size = qrSizeForVersion(version);
  final builder = _Builder(version, size)..drawFunctionPatterns();
  builder.drawCodewords(codewords);

  var bestMask = forceMask ?? 0;
  if (forceMask == null) {
    var bestPenalty = 1 << 30;
    for (var mask = 0; mask < 8; mask++) {
      builder
        ..applyMask(mask)
        ..drawFormat(mask);
      final penalty = builder.penalty();
      builder.applyMask(mask); // XOR again: undo.
      if (penalty < bestPenalty) {
        bestPenalty = penalty;
        bestMask = mask;
      }
    }
  }
  builder
    ..applyMask(bestMask)
    ..drawFormat(bestMask);
  return QrCode._(version, bestMask, builder.modules);
}

// --- Tables (level M) ------------------------------------------------------------

/// Error-correction codewords per block, by version (index 0 = version 1).
const List<int> _eccPerBlock = <int>[10, 16, 26, 18, 24, 16, 18, 22, 22, 26];

/// Blocks in group 1 and 2 as (count, data codewords each), by version.
const List<(int, int, int, int)> _blocks = <(int, int, int, int)>[
  (1, 16, 0, 0),
  (1, 28, 0, 0),
  (1, 44, 0, 0),
  (2, 32, 0, 0),
  (2, 43, 0, 0),
  (4, 27, 0, 0),
  (4, 31, 0, 0),
  (2, 38, 2, 39),
  (3, 36, 2, 37),
  (4, 43, 1, 44),
];

/// Alignment pattern centre coordinates, by version.
const List<List<int>> _alignment = <List<int>>[
  <int>[],
  <int>[6, 18],
  <int>[6, 22],
  <int>[6, 26],
  <int>[6, 30],
  <int>[6, 34],
  <int>[6, 22, 38],
  <int>[6, 24, 42],
  <int>[6, 26, 46],
  <int>[6, 28, 50],
];

int _dataCodewords(int version) {
  final (n1, d1, n2, d2) = _blocks[version - 1];
  return n1 * d1 + n2 * d2;
}

int _byteCapacity(int version) {
  final headerBits = 4 + (version >= 10 ? 16 : 8);
  return (_dataCodewords(version) * 8 - headerBits) ~/ 8;
}

// --- Reed-Solomon over GF(256), polynomial 0x11D ---------------------------------

final Uint8List _exp = _buildExp();
final Uint8List _log = _buildLog();

Uint8List _buildExp() {
  final table = Uint8List(512);
  var x = 1;
  for (var i = 0; i < 255; i++) {
    table[i] = x;
    x <<= 1;
    if (x & 0x100 != 0) {
      x ^= 0x11D;
    }
  }
  for (var i = 255; i < 512; i++) {
    table[i] = table[i - 255];
  }
  return table;
}

Uint8List _buildLog() {
  final table = Uint8List(256);
  for (var i = 0; i < 255; i++) {
    table[_exp[i]] = i;
  }
  return table;
}

int _multiply(int a, int b) =>
    a == 0 || b == 0 ? 0 : _exp[_log[a] + _log[b]];

/// The Reed-Solomon error-correction codewords for [data]: the remainder of
/// `data * x^ecCount` divided by the generator polynomial of degree
/// [ecCount]. Exposed for the known-answer test.
Uint8List qrReedSolomon(List<int> data, int ecCount) {
  // Generator polynomial coefficients, highest degree first, monic.
  var generator = Uint8List(ecCount);
  generator[ecCount - 1] = 1;
  var root = 1;
  for (var i = 0; i < ecCount; i++) {
    for (var j = 0; j < ecCount; j++) {
      generator[j] = _multiply(generator[j], root);
      if (j + 1 < ecCount) {
        generator[j] ^= generator[j + 1];
      }
    }
    root = _multiply(root, 2);
  }
  final result = Uint8List(ecCount);
  for (final byte in data) {
    final factor = byte ^ result[0];
    result.setRange(0, ecCount - 1, result, 1);
    result[ecCount - 1] = 0;
    for (var i = 0; i < ecCount; i++) {
      result[i] ^= _multiply(generator[i], factor);
    }
  }
  return result;
}

// --- Codewords -------------------------------------------------------------------

Uint8List _interleavedCodewords(int version, List<int> payload) {
  final capacity = _dataCodewords(version);
  // Bit stream: mode 0100, byte count, bytes, terminator, byte padding.
  final bits = <int>[];
  void put(int value, int count) {
    for (var i = count - 1; i >= 0; i--) {
      bits.add((value >> i) & 1);
    }
  }

  put(0x4, 4);
  put(payload.length, version >= 10 ? 16 : 8);
  for (final byte in payload) {
    put(byte, 8);
  }
  final totalBits = capacity * 8;
  final terminator = totalBits - bits.length;
  put(0, terminator < 4 ? terminator : 4);
  while (bits.length % 8 != 0) {
    bits.add(0);
  }
  final data = Uint8List(capacity);
  for (var i = 0; i < bits.length; i++) {
    data[i >> 3] |= bits[i] << (7 - (i & 7));
  }
  for (var i = bits.length ~/ 8, pad = 0; i < capacity; i++, pad++) {
    data[i] = pad.isEven ? 0xEC : 0x11;
  }

  // Split into blocks and compute each block's error correction.
  final (n1, d1, n2, d2) = _blocks[version - 1];
  final ecCount = _eccPerBlock[version - 1];
  final dataBlocks = <Uint8List>[];
  var offset = 0;
  for (var i = 0; i < n1 + n2; i++) {
    final length = i < n1 ? d1 : d2;
    dataBlocks.add(Uint8List.sublistView(data, offset, offset + length));
    offset += length;
  }
  final ecBlocks = <Uint8List>[
    for (final block in dataBlocks) qrReedSolomon(block, ecCount),
  ];
  final out = <int>[];
  final longest = n2 > 0 ? d2 : d1;
  for (var i = 0; i < longest; i++) {
    for (final block in dataBlocks) {
      if (i < block.length) {
        out.add(block[i]);
      }
    }
  }
  for (var i = 0; i < ecCount; i++) {
    for (final block in ecBlocks) {
      out.add(block[i]);
    }
  }
  return Uint8List.fromList(out);
}

// --- Matrix ----------------------------------------------------------------------

final class _Builder {
  _Builder(this.version, this.size)
    : modules = List<Uint8List>.generate(size, (_) => Uint8List(size)),
      _function = List<Uint8List>.generate(size, (_) => Uint8List(size));

  final int version;
  final int size;
  final List<Uint8List> modules;
  final List<Uint8List> _function;

  void _setFunction(int x, int y, bool dark) {
    modules[y][x] = dark ? 1 : 0;
    _function[y][x] = 1;
  }

  void drawFunctionPatterns() {
    // Timing patterns.
    for (var i = 0; i < size; i++) {
      _setFunction(6, i, i.isEven);
      _setFunction(i, 6, i.isEven);
    }
    // Finders with separators.
    _finder(3, 3);
    _finder(size - 4, 3);
    _finder(3, size - 4);
    // Alignment patterns, skipping the three finder corners.
    final centres = _alignment[version - 1];
    for (var i = 0; i < centres.length; i++) {
      for (var j = 0; j < centres.length; j++) {
        final corner =
            (i == 0 && j == 0) ||
            (i == 0 && j == centres.length - 1) ||
            (i == centres.length - 1 && j == 0);
        if (!corner) {
          _alignmentPattern(centres[i], centres[j]);
        }
      }
    }
    // Reserve the format areas (real bits are drawn per mask) and the
    // version areas.
    drawFormat(0);
    _drawVersion();
  }

  void _finder(int cx, int cy) {
    for (var dy = -4; dy <= 4; dy++) {
      for (var dx = -4; dx <= 4; dx++) {
        final distance = dx.abs() > dy.abs() ? dx.abs() : dy.abs();
        final x = cx + dx;
        final y = cy + dy;
        if (x >= 0 && x < size && y >= 0 && y < size) {
          _setFunction(x, y, distance != 2 && distance != 4);
        }
      }
    }
  }

  void _alignmentPattern(int cx, int cy) {
    for (var dy = -2; dy <= 2; dy++) {
      for (var dx = -2; dx <= 2; dx++) {
        final distance = dx.abs() > dy.abs() ? dx.abs() : dy.abs();
        _setFunction(cx + dx, cy + dy, distance != 1);
      }
    }
  }

  void _drawVersion() {
    if (version < 7) {
      return;
    }
    var remainder = version;
    for (var i = 0; i < 12; i++) {
      remainder = (remainder << 1) ^ ((remainder >> 11) * 0x1F25);
    }
    final bits = (version << 12) | remainder;
    for (var i = 0; i < 18; i++) {
      final dark = (bits >> i) & 1 != 0;
      final a = size - 11 + i % 3;
      final b = i ~/ 3;
      _setFunction(a, b, dark);
      _setFunction(b, a, dark);
    }
  }

  /// Format information for level M (indicator bits 00) and [mask].
  void drawFormat(int mask) {
    final data = mask; // (00 << 3) | mask
    var remainder = data;
    for (var i = 0; i < 10; i++) {
      remainder = (remainder << 1) ^ ((remainder >> 9) * 0x537);
    }
    final bits = ((data << 10) | remainder) ^ 0x5412;
    bool bit(int i) => (bits >> i) & 1 != 0;
    for (var i = 0; i <= 5; i++) {
      _setFunction(8, i, bit(i));
    }
    _setFunction(8, 7, bit(6));
    _setFunction(8, 8, bit(7));
    _setFunction(7, 8, bit(8));
    for (var i = 9; i < 15; i++) {
      _setFunction(14 - i, 8, bit(i));
    }
    for (var i = 0; i < 8; i++) {
      _setFunction(size - 1 - i, 8, bit(i));
    }
    for (var i = 8; i < 15; i++) {
      _setFunction(8, size - 15 + i, bit(i));
    }
    _setFunction(8, size - 8, true); // The always-dark module.
  }

  void drawCodewords(Uint8List codewords) {
    var index = 0;
    final totalBits = codewords.length * 8;
    for (var right = size - 1; right >= 1; right -= 2) {
      if (right == 6) {
        right = 5;
      }
      for (var vert = 0; vert < size; vert++) {
        for (var j = 0; j < 2; j++) {
          final x = right - j;
          final upward = ((right + 1) & 2) == 0;
          final y = upward ? size - 1 - vert : vert;
          if (_function[y][x] == 0 && index < totalBits) {
            modules[y][x] =
                (codewords[index >> 3] >> (7 - (index & 7))) & 1;
            index++;
          }
        }
      }
    }
  }

  /// XORs [mask] over the data modules (call twice to undo).
  void applyMask(int mask) {
    for (var y = 0; y < size; y++) {
      for (var x = 0; x < size; x++) {
        final invert = switch (mask) {
          0 => (x + y) % 2 == 0,
          1 => y % 2 == 0,
          2 => x % 3 == 0,
          3 => (x + y) % 3 == 0,
          4 => (x ~/ 3 + y ~/ 2) % 2 == 0,
          5 => x * y % 2 + x * y % 3 == 0,
          6 => (x * y % 2 + x * y % 3) % 2 == 0,
          _ => ((x + y) % 2 + x * y % 3) % 2 == 0,
        };
        if (invert && _function[y][x] == 0) {
          modules[y][x] ^= 1;
        }
      }
    }
  }

  /// The standard's four-rule penalty score of the current matrix.
  int penalty() {
    var score = 0;
    // Rule 1: runs of five or more; rule 3: finder-like 1:1:3:1:1 plus four
    // light modules on one side. Rows then columns.
    for (var pass = 0; pass < 2; pass++) {
      bool at(int a, int b) =>
          (pass == 0 ? modules[a][b] : modules[b][a]) != 0;
      for (var a = 0; a < size; a++) {
        var run = 1;
        for (var b = 1; b < size; b++) {
          if (at(a, b) == at(a, b - 1)) {
            run++;
            if (run == 5) {
              score += 3;
            } else if (run > 5) {
              score += 1;
            }
          } else {
            run = 1;
          }
        }
        for (var b = 0; b + 11 <= size; b++) {
          bool matches(List<int> pattern) {
            for (var k = 0; k < 11; k++) {
              if ((at(a, b + k) ? 1 : 0) != pattern[k]) {
                return false;
              }
            }
            return true;
          }

          if (matches(const <int>[1, 0, 1, 1, 1, 0, 1, 0, 0, 0, 0])) {
            score += 40;
          }
          if (matches(const <int>[0, 0, 0, 0, 1, 0, 1, 1, 1, 0, 1])) {
            score += 40;
          }
        }
      }
    }
    // Rule 2: 2 x 2 blocks of one colour.
    for (var y = 0; y + 1 < size; y++) {
      for (var x = 0; x + 1 < size; x++) {
        final v = modules[y][x];
        if (modules[y][x + 1] == v &&
            modules[y + 1][x] == v &&
            modules[y + 1][x + 1] == v) {
          score += 3;
        }
      }
    }
    // Rule 4: dark/light balance in steps of 5 percent from 50.
    var dark = 0;
    for (final row in modules) {
      for (final m in row) {
        dark += m;
      }
    }
    final total = size * size;
    final deviation = (dark * 100 ~/ total - 50).abs();
    score += (deviation ~/ 5) * 10;
    return score;
  }
}
