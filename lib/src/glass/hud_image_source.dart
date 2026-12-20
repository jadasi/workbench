/// Validated agent-supplied image bytes for the Tier 2 `image` component
/// (design system §5.2, Phase C2).
///
/// Agent bytes must never reach an unbounded decode. [HudImageSource] is the
/// only way to build the payload of a `HudImageBlock`, and it validates
/// everything that can be checked without decoding pixels:
///
/// - the source is a `data:image/png;base64,` or `data:image/jpeg;base64,`
///   URI (no URLs, no network fetch);
/// - the base64 text is bounded before it is decoded, and the decoded bytes
///   stay within [hudImageMaxEncodedBytes];
/// - the magic bytes match the declared type, and the width and height read
///   by hand from the PNG `IHDR` or the JPEG `SOFn` header stay within
///   [hudImageMaxPixels] and [hudImageMaxSide];
/// - a PNG's `IDAT` stream is dry-inflated into a counting sink that stops at
///   the size the header declares, so a tiny file cannot expand into a huge
///   buffer when the raster step decodes it.
///
/// Rejections are [HudImageException]s with a machine-readable
/// [HudImageRejection]. Messages are fixed text: they never echo agent bytes,
/// the URI, or the underlying decoder's message.
///
/// Pure Dart, no Flutter imports. The only `dart:io` use is the zlib filter
/// for the bounded dry inflate.
library;

import 'dart:convert';
import 'dart:io' show ZLibDecoder;
import 'dart:typed_data';

/// Largest decoded image payload, in bytes (256 KiB).
const int hudImageMaxEncodedBytes = 256 * 1024;

/// Largest source image area, in pixels.
const int hudImageMaxPixels = 4000000;

/// Largest width or height of a source image, in pixels.
const int hudImageMaxSide = 4096;

/// How the source image is fitted into its container (design system §5.2).
enum HudImageFit {
  /// Scale to fit inside the container, preserving aspect ratio.
  contain,

  /// Scale to fill the container and center-crop the overflow.
  cover,
}

/// Encoded format of a [HudImageSource].
enum HudImageFormat {
  png('image/png'),
  jpeg('image/jpeg');

  const HudImageFormat(this.mimeType);

  final String mimeType;
}

/// Why a candidate image was rejected.
enum HudImageRejection {
  /// The source is not a `data:image/png|jpeg;base64,` URI, or its base64
  /// text is not valid.
  invalidSource,

  /// The payload is larger than [hudImageMaxEncodedBytes].
  tooLarge,

  /// The bytes are not a well-formed PNG or JPEG of a supported kind.
  invalidFormat,

  /// The declared dimensions exceed [hudImageMaxPixels] or
  /// [hudImageMaxSide].
  dimensionsExceeded,
}

/// A candidate image failed validation. [message] is fixed text.
final class HudImageException implements Exception {
  const HudImageException(this.rejection, this.message);

  final HudImageRejection rejection;
  final String message;

  @override
  String toString() => 'HudImageException(${rejection.name}): $message';
}

const String _pngPrefix = 'data:image/png;base64,';
const String _jpegPrefix = 'data:image/jpeg;base64,';

/// Longest base64 text that can decode to [hudImageMaxEncodedBytes] bytes.
final int _maxBase64Characters = 4 * ((hudImageMaxEncodedBytes + 2) ~/ 3);

/// Validated encoded image bytes with their format and source size.
///
/// Instances cannot be built without passing validation, so every holder may
/// rely on the bytes being a bounded PNG or JPEG whose header declares
/// [width] by [height] pixels. Decoding still happens only in the raster
/// step, off the UI isolate.
final class HudImageSource {
  HudImageSource._(this.format, this.bytes, this.width, this.height)
    : fingerprint = _fnv1a(bytes, format.index);

  /// Parses and validates a `data:image/png;base64,...` or
  /// `data:image/jpeg;base64,...` URI. Throws [HudImageException].
  factory HudImageSource.fromDataUri(String uri) {
    final HudImageFormat format;
    final String payload;
    if (uri.startsWith(_pngPrefix)) {
      format = HudImageFormat.png;
      payload = uri.substring(_pngPrefix.length);
    } else if (uri.startsWith(_jpegPrefix)) {
      format = HudImageFormat.jpeg;
      payload = uri.substring(_jpegPrefix.length);
    } else {
      throw const HudImageException(
        HudImageRejection.invalidSource,
        'Image src must be a data:image/png;base64, or '
        'data:image/jpeg;base64, URI. URLs are never fetched.',
      );
    }
    // Bound the base64 text before allocating anything for it.
    if (payload.length > _maxBase64Characters) {
      throw const HudImageException(
        HudImageRejection.tooLarge,
        'Image is larger than $hudImageMaxEncodedBytes bytes.',
      );
    }
    final Uint8List bytes;
    try {
      bytes = base64.decode(payload);
    } on FormatException {
      throw const HudImageException(
        HudImageRejection.invalidSource,
        'Image src base64 payload is not valid base64.',
      );
    }
    return HudImageSource.fromBytes(bytes, format);
  }

  /// Validates raw [bytes] declared as [format]. Throws [HudImageException].
  factory HudImageSource.fromBytes(Uint8List bytes, HudImageFormat format) {
    if (bytes.length > hudImageMaxEncodedBytes) {
      throw const HudImageException(
        HudImageRejection.tooLarge,
        'Image is larger than $hudImageMaxEncodedBytes bytes.',
      );
    }
    final (int width, int height) = switch (format) {
      HudImageFormat.png => _readPngSize(bytes),
      HudImageFormat.jpeg => _readJpegSize(bytes),
    };
    if (width <= 0 || height <= 0) {
      throw const HudImageException(
        HudImageRejection.invalidFormat,
        'Image header declares a zero dimension.',
      );
    }
    if (width > hudImageMaxSide ||
        height > hudImageMaxSide ||
        width * height > hudImageMaxPixels) {
      throw const HudImageException(
        HudImageRejection.dimensionsExceeded,
        'Image is larger than $hudImageMaxPixels pixels or '
        '$hudImageMaxSide pixels on a side.',
      );
    }
    if (format == HudImageFormat.png) {
      _checkPngStream(bytes, width, height);
    }
    return HudImageSource._(format, Uint8List.fromList(bytes), width, height);
  }

  final HudImageFormat format;

  /// The validated encoded bytes (never decoded here).
  final Uint8List bytes;

  /// Source width declared by the header, in pixels.
  final int width;

  /// Source height declared by the header, in pixels.
  final int height;

  /// Stable content hash of [format] and [bytes], computed once. Two sources
  /// with the same fingerprint are treated as the same picture by raster
  /// caches.
  final int fingerprint;

  /// The `data:` URI form, as the wire carries it.
  String get dataUri =>
      '${switch (format) {
        HudImageFormat.png => _pngPrefix,
        HudImageFormat.jpeg => _jpegPrefix,
      }}${base64.encode(bytes)}';
}

/// FNV-1a over [seed] and [bytes]: a cheap stable content hash.
int _fnv1a(Uint8List bytes, int seed) {
  var hash = 0x811C9DC5 ^ seed;
  for (final byte in bytes) {
    hash = ((hash ^ byte) * 0x01000193) & 0xFFFFFFFF;
  }
  return hash;
}

HudImageException _badFormat(String message) =>
    HudImageException(HudImageRejection.invalidFormat, message);

// --- PNG ---------------------------------------------------------------------

const List<int> _pngSignature = <int>[137, 80, 78, 71, 13, 10, 26, 10];

int _u32(Uint8List b, int o) =>
    (b[o] << 24) | (b[o + 1] << 16) | (b[o + 2] << 8) | b[o + 3];

int _u16(Uint8List b, int o) => (b[o] << 8) | b[o + 1];

bool _chunkIs(Uint8List b, int o, String type) =>
    b[o] == type.codeUnitAt(0) &&
    b[o + 1] == type.codeUnitAt(1) &&
    b[o + 2] == type.codeUnitAt(2) &&
    b[o + 3] == type.codeUnitAt(3);

/// Reads width and height from the PNG `IHDR`, which must be the first
/// chunk, and checks the fields a decoder would trip on.
(int, int) _readPngSize(Uint8List b) {
  // Signature (8) + IHDR length/type (8) + IHDR data (13) + CRC (4).
  if (b.length < 33) {
    throw _badFormat('Image is too short to be a PNG.');
  }
  for (var i = 0; i < _pngSignature.length; i++) {
    if (b[i] != _pngSignature[i]) {
      throw _badFormat('Image bytes are not a PNG.');
    }
  }
  if (_u32(b, 8) != 13 || !_chunkIs(b, 12, 'IHDR')) {
    throw _badFormat('PNG does not start with a valid IHDR chunk.');
  }
  final depth = b[24];
  final colorType = b[25];
  final validDepths = switch (colorType) {
    0 => const <int>{1, 2, 4, 8, 16},
    2 || 4 || 6 => const <int>{8, 16},
    3 => const <int>{1, 2, 4, 8},
    _ => const <int>{},
  };
  if (!validDepths.contains(depth) || b[26] != 0 || b[27] != 0 || b[28] > 1) {
    throw _badFormat('PNG header declares an unsupported pixel format.');
  }
  return (_u32(b, 16), _u32(b, 20));
}

/// Walks the PNG chunk list with bounds checks, then dry-inflates the
/// concatenated `IDAT` data into a counting sink that stops at the size the
/// header allows. Nothing is kept.
void _checkPngStream(Uint8List b, int width, int height) {
  final channels = switch (b[25]) {
    0 || 3 => 1,
    4 => 2,
    2 => 3,
    _ => 4,
  };
  final bitsPerPixel = channels * b[24];
  final rowBytes = (width * bitsPerPixel + 7) ~/ 8;
  // Non-interlaced: one filter byte plus the row, for every row. Adam7
  // splits the image into seven passes, each with its own filter bytes and
  // rounding, which stays under twice that size.
  final declared = height * (1 + rowBytes);
  final limit = (b[28] == 1 ? declared * 2 : declared) + 64;

  final idat = BytesBuilder(copy: false);
  var offset = 33;
  var sawEnd = false;
  while (offset + 12 <= b.length) {
    final length = _u32(b, offset);
    final dataStart = offset + 8;
    if (length < 0 || dataStart + length + 4 > b.length) {
      throw _badFormat('PNG chunk runs past the end of the data.');
    }
    if (_chunkIs(b, offset + 4, 'IDAT')) {
      idat.add(Uint8List.sublistView(b, dataStart, dataStart + length));
    } else if (_chunkIs(b, offset + 4, 'IEND')) {
      sawEnd = true;
      break;
    }
    offset = dataStart + length + 4;
  }
  final stream = idat.takeBytes();
  if (!sawEnd || stream.isEmpty) {
    throw _badFormat('PNG has no image data or no IEND chunk.');
  }

  final sink = _CountingSink(limit);
  final conversion = ZLibDecoder().startChunkedConversion(sink);
  try {
    // Feed in small slices so the filter never holds a large output chunk.
    const slice = 8 * 1024;
    for (var i = 0; i < stream.length; i += slice) {
      final end = i + slice < stream.length ? i + slice : stream.length;
      conversion.add(Uint8List.sublistView(stream, i, end));
    }
    conversion.close();
  } on _InflateLimit {
    throw _badFormat('PNG image data expands beyond its declared size.');
  } on Object {
    throw _badFormat('PNG image data is not a valid zlib stream.');
  }
}

final class _InflateLimit implements Exception {
  const _InflateLimit();
}

/// Counts inflated bytes and throws once [limit] is exceeded.
final class _CountingSink implements Sink<List<int>> {
  _CountingSink(this.limit);

  final int limit;
  int _count = 0;

  @override
  void add(List<int> data) {
    _count += data.length;
    if (_count > limit) {
      throw const _InflateLimit();
    }
  }

  @override
  void close() {}
}

// --- JPEG --------------------------------------------------------------------

/// Reads width and height from the first `SOFn` marker by walking the
/// segments with bounds checks. Accepts baseline (SOF0), extended sequential
/// (SOF1), and progressive (SOF2) Huffman JPEGs.
(int, int) _readJpegSize(Uint8List b) {
  if (b.length < 4 || b[0] != 0xFF || b[1] != 0xD8) {
    throw _badFormat('Image bytes are not a JPEG.');
  }
  var pos = 2;
  while (pos < b.length) {
    if (b[pos] != 0xFF) {
      throw _badFormat('JPEG marker is missing.');
    }
    // Skip any run of 0xFF fill bytes.
    while (pos < b.length && b[pos] == 0xFF) {
      pos++;
    }
    if (pos >= b.length) {
      break;
    }
    final marker = b[pos];
    pos++;
    // Standalone markers carry no length: TEM, RSTn, SOI.
    if (marker == 0x01 || (marker >= 0xD0 && marker <= 0xD8)) {
      continue;
    }
    // EOI or the start of scan data before any frame header.
    if (marker == 0xD9 || marker == 0xDA || marker == 0x00) {
      throw _badFormat('JPEG has no frame header.');
    }
    if (pos + 2 > b.length) {
      break;
    }
    final length = _u16(b, pos);
    if (length < 2 || pos + length > b.length) {
      throw _badFormat('JPEG segment runs past the end of the data.');
    }
    final isFrame =
        marker >= 0xC0 &&
        marker <= 0xCF &&
        marker != 0xC4 &&
        marker != 0xC8 &&
        marker != 0xCC;
    if (isFrame) {
      if (marker != 0xC0 && marker != 0xC1 && marker != 0xC2) {
        throw _badFormat(
          'Only baseline and progressive Huffman JPEGs are supported.',
        );
      }
      // length, precision, height, width, component count.
      if (length < 8 || b[pos + 2] != 8) {
        throw _badFormat('JPEG frame header is unsupported.');
      }
      final components = b[pos + 7];
      if (components != 1 && components != 3 && components != 4) {
        throw _badFormat('JPEG component count is unsupported.');
      }
      return (_u16(b, pos + 5), _u16(b, pos + 3));
    }
    pos += length;
  }
  throw _badFormat('JPEG has no frame header.');
}
