// Payload tests for the design probes (GOLDEN_STANDARD_PROPOSAL.md §6):
// every probe payload is a valid G2 bitmap, and the P14 candidate encoders
// round-trip through reference decoders written from the format specs.
import 'dart:typed_data';

import 'package:even_g2_r1_poc/src/glass/calibration_probe.dart';
import 'package:even_g2_r1_poc/src/protocol/g2_protocol.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/g2_image_payload.dart';

Uint8List _lvglRleDecode(Uint8List input) {
  final out = BytesBuilder();
  var i = 0;
  while (i < input.length) {
    final ctrl = input[i++];
    if (ctrl & 0x80 != 0) {
      final count = ctrl & 0x7f;
      out.add(input.sublist(i, i + count));
      i += count;
    } else {
      out.add(List<int>.filled(ctrl, input[i++]));
    }
  }
  return out.takeBytes();
}

void main() {
  final samples = <String, Uint8List>{
    'stamp': CalibrationProbe.labeledStamp('t', ['MODE 1 RLE']).bitmap,
    'design-type': CalibrationProbe.designLegibilityPages().first.bitmap,
    'ramp': CalibrationProbe.intensityRamp().bitmap,
  };

  test('LVGL RLE round-trips probe bitmaps and compresses them', () {
    for (final MapEntry(:key, :value) in samples.entries) {
      final encoded = CalibrationProbe.lvglRleEncode(value);
      expect(_lvglRleDecode(encoded), value, reason: key);
    }
    final stamp = samples['stamp']!;
    expect(CalibrationProbe.lvglRleEncode(stamp).length,
        lessThan(stamp.length ~/ 4));
  });

  test('LZ4 block round-trips probe bitmaps and compresses them', () {
    for (final MapEntry(:key, :value) in samples.entries) {
      final encoded = CalibrationProbe.lz4BlockEncode(value);
      expect(lz4BlockDecode(encoded), value, reason: key);
    }
    final stamp = samples['stamp']!;
    expect(CalibrationProbe.lz4BlockEncode(stamp).length,
        lessThan(stamp.length ~/ 4));
  });

  test('design probe images are valid full-size G2 bitmaps', () {
    final images = <CalibrationImage>[
      CalibrationProbe.textLevelSwatches(),
      CalibrationProbe.labeledStamp('s', ['A']),
      ...CalibrationProbe.designLegibilityPages(),
      CalibrationProbe.designContrastPage(),
    ];
    for (final image in images) {
      expect(() => G2Bitmap.validateG2Image(image.bitmap), returnsNormally,
          reason: image.label);
      expect(image.bitmap.length, 20854, reason: image.label);
    }
  });

  test('punctuation lines index every candidate glyph', () {
    for (final line in CalibrationProbe.punctuationProbeLines) {
      for (var index = 1; index <= 7; index++) {
        expect(line, contains('$index'), reason: line);
      }
    }
  });

  test('encoded fragments carry the requested compress mode', () {
    final protocol = G2Protocol();
    final encoded = CalibrationProbe.lz4BlockEncode(samples['stamp']!);
    final fragments =
        protocol.calibrationEncodedImageFragments(encoded, compressMode: 2);
    expect(fragments, isNotEmpty);
    // Field 5 (compressMode) is varint-tagged 0x28 followed by the value.
    final bytes = fragments.first;
    var found = false;
    for (var i = 0; i + 1 < bytes.length; i++) {
      if (bytes[i] == 0x28 && bytes[i + 1] == 2) {
        found = true;
        break;
      }
    }
    expect(found, isTrue);
  });
}
