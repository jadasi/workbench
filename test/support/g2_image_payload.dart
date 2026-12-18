// Test helpers for G2 image-update payloads: reassembles fragments and
// decodes LZ4 (compressMode 2) back to the BMP the firmware will render.
import 'dart:typed_data';

import 'package:even_g2_r1_poc/src/protocol/g2_protocol.dart';

/// Reference LZ4 block decoder, written from the LZ4 block format spec.
Uint8List lz4BlockDecode(Uint8List input) {
  final out = <int>[];
  var i = 0;
  int readLength(int base) {
    var value = base;
    if (base == 15) {
      int next;
      do {
        next = input[i++];
        value += next;
      } while (next == 255);
    }
    return value;
  }

  while (i < input.length) {
    final token = input[i++];
    final literals = readLength(token >> 4);
    out.addAll(input.sublist(i, i + literals));
    i += literals;
    if (i >= input.length) {
      break;
    }
    final offset = input[i] | (input[i + 1] << 8);
    i += 2;
    final matchLength = readLength(token & 0x0f) + 4;
    final start = out.length - offset;
    for (var k = 0; k < matchLength; k++) {
      out.add(out[start + k]);
    }
  }
  return Uint8List.fromList(out);
}

/// The decoded image payload of [fragments] plus its compress mode.
({Uint8List bmp, int compressMode}) decodeImageFragments(
  List<Uint8List> fragments,
) {
  final payload = BytesBuilder(copy: true);
  var compressMode = 0;
  for (final fragment in fragments) {
    final outer = ProtoReader(fragment).readFields();
    final inner = ProtoReader(outer[5]! as Uint8List).readFields();
    compressMode = (inner[5] as int?) ?? 0;
    payload.add(inner[8]! as Uint8List);
  }
  final bytes = payload.toBytes();
  return (
    bmp: compressMode == 2 ? lz4BlockDecode(bytes) : bytes,
    compressMode: compressMode,
  );
}
