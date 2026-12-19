/// LZ4 block encoder for G2 image transfers.
///
/// Stock firmware 2.5.0.14 renders an image-update payload whose field 5
/// `compressMode` is 2 and whose bytes are one LZ4 block (no frame header) of
/// the 4-bit BMP (CALIBRATION.md design probe P14). Modes 1 and zlib payloads
/// do not render. Measured (P22, recorded 2026-12-18): a dense
/// 20,854-byte page compresses to 4,993 bytes and writes in 757 ms
/// instead of 2,873 ms at the 8/40 ms pacing P22 measured (production now
/// paces 0/40 ms; CALIBRATION.md).
///
/// Greedy single-pass encoder: a 4-byte hash table, matches up to 64 KiB
/// back, and the LZ4 end-of-block rules (the last 5 bytes are literals and
/// no match starts within the last 12 bytes).
///
/// Pure Dart, no Flutter imports.
library;

import 'dart:typed_data';

/// `compressMode` value for an LZ4 block payload.
const int g2ImageCompressModeLz4 = 2;

/// `compressMode` value for a raw BMP payload.
const int g2ImageCompressModeRaw = 0;

/// Encodes [input] as one LZ4 block.
Uint8List g2Lz4BlockEncode(Uint8List input) {
  final out = BytesBuilder(copy: false);
  final table = <int, int>{};
  final length = input.length;
  var anchor = 0;
  var i = 0;
  int read32(int p) =>
      input[p] |
      (input[p + 1] << 8) |
      (input[p + 2] << 16) |
      (input[p + 3] << 24);
  void writeLength(int value) {
    while (value >= 255) {
      out.addByte(255);
      value -= 255;
    }
    out.addByte(value);
  }

  while (i + 12 <= length) {
    final key = read32(i);
    final candidate = table[key];
    table[key] = i;
    if (candidate == null || i - candidate > 0xffff) {
      i += 1;
      continue;
    }
    var matchLength = 4;
    while (i + matchLength < length - 5 &&
        input[candidate + matchLength] == input[i + matchLength]) {
      matchLength += 1;
    }
    final literals = i - anchor;
    final extra = matchLength - 4;
    out.addByte(
      ((literals < 15 ? literals : 15) << 4) | (extra < 15 ? extra : 15),
    );
    if (literals >= 15) {
      writeLength(literals - 15);
    }
    out.add(Uint8List.sublistView(input, anchor, i));
    final offset = i - candidate;
    out.add(<int>[offset & 0xff, offset >> 8]);
    if (extra >= 15) {
      writeLength(extra - 15);
    }
    i += matchLength;
    anchor = i;
  }
  final literals = length - anchor;
  out.addByte((literals < 15 ? literals : 15) << 4);
  if (literals >= 15) {
    writeLength(literals - 15);
  }
  out.add(Uint8List.sublistView(input, anchor, length));
  return out.takeBytes();
}
