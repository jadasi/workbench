// QR encoder (Phase D8): known-answer tests against an independent
// encoder (module matrices in `qr_vectors.json`, generated offline with
// segno 1.6 at level M, byte mode) plus the classic Reed-Solomon vector.
import 'dart:convert';
import 'dart:io';

import 'package:even_g2_r1_poc/src/glass/qr_encoder.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('Reed-Solomon matches the published HELLO WORLD 1-M vector', () {
    const data = <int>[
      32, 91, 11, 120, 209, 114, 220, 77, 67, 64, 236, 17, 236, 17, 236, 17, //
    ];
    expect(qrReedSolomon(data, 10), <int>[
      196, 35, 39, 119, 235, 215, 231, 226, 93, 23, //
    ]);
  });

  final vectors =
      (jsonDecode(File('test/glass/qr_vectors.json').readAsStringSync())
              as List<dynamic>)
          .cast<Map<String, dynamic>>();

  for (final vector in vectors) {
    final text = vector['text'] as String;
    test('matches the reference matrix for ${text.length}-char input', () {
      // Compared at the reference mask: penalty tie-breaks differ between
      // encoders and every mask yields a valid symbol. The vectors came
      // from segno 1.6 with its zero-bit padding quirk fixed (it appends a
      // spurious 0x00 byte when the stream is already byte aligned); the
      // Reed-Solomon vector above pins the standard padding.
      final qr = encodeQr(text, forceMask: vector['mask'] as int)!;
      expect(qr.version, vector['version']);
      final rows = (vector['rows'] as List<dynamic>).cast<String>();
      expect(qr.size, rows.length);
      for (var y = 0; y < qr.size; y++) {
        final mine = [
          for (var x = 0; x < qr.size; x++) qr.isDark(x, y) ? '1' : '0',
        ].join();
        expect(mine, rows[y], reason: 'row $y');
      }
    });
  }

  test('capacity: 213 bytes fit, 214 and empty do not', () {
    expect(encodeQr('a' * 213)!.version, 10);
    expect(encodeQr('a' * 214), isNull);
    expect(encodeQr(''), isNull);
  });

  test('picks the smallest version at each capacity edge', () {
    const capacities = <int>[14, 26, 42, 62, 84, 106, 122, 152, 180, 213];
    for (var i = 0; i < capacities.length; i++) {
      expect(encodeQr('a' * capacities[i])!.version, i + 1);
      if (i + 1 < capacities.length) {
        expect(encodeQr('a' * (capacities[i] + 1))!.version, i + 2);
      }
    }
  });

  test('is deterministic and a forced mask changes the symbol', () {
    final a = encodeQr('https://example.invalid/x')!;
    final b = encodeQr('https://example.invalid/x')!;
    expect(
      [for (var i = 0; i < a.size; i++) a.isDark(i, 9)],
      [for (var i = 0; i < b.size; i++) b.isDark(i, 9)],
    );
    final other = encodeQr(
      'https://example.invalid/x',
      forceMask: (a.mask + 1) % 8,
    )!;
    var differs = false;
    for (var y = 0; y < a.size; y++) {
      for (var x = 0; x < a.size; x++) {
        differs |= a.isDark(x, y) != other.isDark(x, y);
      }
    }
    expect(differs, isTrue);
  });
}
