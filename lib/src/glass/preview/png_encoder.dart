/// Minimal PNG encoder for preview goldens: 8-bit grayscale, no
/// dependencies, no dart:io.
///
/// Uses stored (uncompressed) deflate blocks inside a zlib stream, which the
/// PNG spec fully allows. Preview images are small; the size cost is
/// irrelevant and the encoder stays trivially auditable.
///
/// Pure Dart, no Flutter imports.
library;

import 'dart:typed_data';

/// Encodes [pixels] (one byte per pixel, 0..255, row-major, length
/// `width * height`) as a grayscale PNG.
Uint8List encodeGrayscalePng({
  required int width,
  required int height,
  required Uint8List pixels,
  Uint8List Function(Uint8List raw)? zlib,
}) {
  if (width <= 0 || height <= 0) {
    throw ArgumentError('PNG dimensions must be positive.');
  }
  if (pixels.length != width * height) {
    throw ArgumentError(
      'Expected ${width * height} pixels, received ${pixels.length}.',
    );
  }

  // Raw scanlines with filter type 0 (None) prefixed to each row.
  final raw = Uint8List(height * (width + 1));
  for (var row = 0; row < height; row++) {
    final rawOffset = row * (width + 1);
    raw[rawOffset] = 0;
    raw.setRange(rawOffset + 1, rawOffset + 1 + width, pixels, row * width);
  }

  // Callers with a real deflater (tests and tools on the Dart VM) pass
  // [zlib]; the default stays dependency-free with stored blocks.
  final idat = zlib == null ? _zlibStored(raw) : zlib(raw);

  final builder = BytesBuilder(copy: false);
  builder.add(_pngSignature);
  _addChunk(builder, 'IHDR', _ihdrPayload(width, height));
  _addChunk(builder, 'IDAT', idat);
  _addChunk(builder, 'IEND', Uint8List(0));
  return builder.toBytes();
}

const List<int> _pngSignature = <int>[
  0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A,
];

Uint8List _ihdrPayload(int width, int height) {
  final payload = ByteData(13);
  payload.setUint32(0, width);
  payload.setUint32(4, height);
  payload.setUint8(8, 8); // bit depth: 8
  payload.setUint8(9, 0); // color type: grayscale
  payload.setUint8(10, 0); // compression: deflate
  payload.setUint8(11, 0); // filter: adaptive (only filter 0 used)
  payload.setUint8(12, 0); // interlace: none
  return payload.buffer.asUint8List();
}

void _addChunk(BytesBuilder builder, String type, Uint8List data) {
  final length = ByteData(4);
  length.setUint32(0, data.length);
  builder.add(length.buffer.asUint8List());
  final typeBytes = type.codeUnits;
  builder.add(typeBytes);
  builder.add(data);

  final crc = ByteData(4);
  crc.setUint32(0, _crc32(<int>[...typeBytes, ...data]));
  builder.add(crc.buffer.asUint8List());
}

/// Wraps [data] in a zlib stream using stored deflate blocks.
Uint8List _zlibStored(Uint8List data) {
  const int maxBlock = 0xFFFF;
  final blocks = BytesBuilder(copy: false);
  if (data.isEmpty) {
    // One empty final stored block.
    blocks.add(<int>[0x01, 0x00, 0x00, 0xFF, 0xFF]);
  } else {
    var offset = 0;
    while (offset < data.length) {
      final remaining = data.length - offset;
      final length = remaining > maxBlock ? maxBlock : remaining;
      final isFinal = offset + length >= data.length;
      blocks.add(<int>[
        isFinal ? 0x01 : 0x00,
        length & 0xFF,
        (length >> 8) & 0xFF,
        ~length & 0xFF,
        ((~length >> 8) & 0xFF),
      ]);
      blocks.add(Uint8List.sublistView(data, offset, offset + length));
      offset += length;
    }
  }

  final output = BytesBuilder(copy: false);
  // zlib header: CMF (deflate, 32K window), FLG chosen so the 16-bit
  // header is a multiple of 31 (0x78 0x01 satisfies the check).
  output.add(<int>[0x78, 0x01]);
  output.add(blocks.toBytes());
  final adler = ByteData(4);
  adler.setUint32(0, _adler32(data));
  output.add(adler.buffer.asUint8List());
  return output.toBytes();
}

int _adler32(Uint8List data) {
  var a = 1;
  var b = 0;
  for (final byte in data) {
    a = (a + byte) % 65521;
    b = (b + a) % 65521;
  }
  return (b << 16) | a;
}

final List<int> _crcTable = _buildCrcTable();

List<int> _buildCrcTable() {
  final table = List<int>.filled(256, 0);
  for (var n = 0; n < 256; n++) {
    var c = n;
    for (var k = 0; k < 8; k++) {
      c = (c & 1) != 0 ? 0xEDB88320 ^ (c >> 1) : c >> 1;
    }
    table[n] = c;
  }
  return table;
}

int _crc32(List<int> data) {
  var crc = 0xFFFFFFFF;
  for (final byte in data) {
    crc = _crcTable[(crc ^ byte) & 0xFF] ^ (crc >> 8);
  }
  return (crc ^ 0xFFFFFFFF) & 0xFFFFFFFF;
}
