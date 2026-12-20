import 'dart:typed_data';

import 'package:even_g2_r1_poc/src/glass/calibration_probe.dart';
import 'package:even_g2_r1_poc/src/protocol/g2_protocol.dart';
import 'package:flutter_test/flutter_test.dart';

const int _headerBytes = 14 + 40 + 64;

/// Unpacks the 4-bit palette indices of [bitmap] back into a top-down
/// pixel grid, mirroring `G2Bitmap.build4Bit`'s bottom-up row order.
List<List<int>> unpackIndices(Uint8List bitmap, int width, int height) {
  final packedRowBytes = (width + 1) ~/ 2;
  final paddedRowBytes = (packedRowBytes + 3) & ~3;
  final rows = <List<int>>[];
  for (var y = 0; y < height; y++) {
    final fileRow = height - 1 - y;
    final row = <int>[];
    for (var x = 0; x < width; x++) {
      final byte =
          bitmap[_headerBytes + fileRow * paddedRowBytes + x ~/ 2];
      row.add(x.isEven ? byte >> 4 : byte & 0x0f);
    }
    rows.add(row);
  }
  return rows;
}

void main() {
  group('CalibrationProbe.intensityRamp', () {
    test('is a valid 288x144 BMP with eight labeled bands', () {
      final image = CalibrationProbe.intensityRamp();
      final meta = G2Bitmap.validateG2Image(image.bitmap);
      expect(meta.width, CalibrationProbe.canvasWidth);
      expect(meta.height, CalibrationProbe.canvasHeight);
      expect(
        CalibrationProbe.rampLevels.length * CalibrationProbe.rampBandHeight,
        CalibrationProbe.canvasHeight,
      );

      final rows = unpackIndices(image.bitmap, meta.width, meta.height);
      // 8 bands of 18 px at rampLevels, brightest on top. The label gutter
      // (x < 40) carries the level stamp, so uniformity is checked right of
      // it.
      for (var band = 0; band < CalibrationProbe.rampLevels.length; band++) {
        final expected = CalibrationProbe.rampLevels[band];
        final top = band * CalibrationProbe.rampBandHeight;
        for (var dy = 0; dy < CalibrationProbe.rampBandHeight; dy++) {
          final row = rows[top + dy];
          expect(
            row.skip(40).every((value) => value == expected),
            isTrue,
            reason: 'band $band row $dy not uniform at $expected',
          );
        }
      }
      // Labels: dim bands get white ink, bright bands black ink.
      final dimBand = rows.sublist(
        6 * CalibrationProbe.rampBandHeight,
        7 * CalibrationProbe.rampBandHeight,
      );
      expect(
        dimBand
            .expand((row) => row.take(40))
            .where((value) => value == 15)
            .length,
        greaterThan(20),
        reason: 'L2 band label should carry white ink',
      );
      final brightBand = rows.take(CalibrationProbe.rampBandHeight);
      expect(
        brightBand
            .expand((row) => row.take(40))
            .where((value) => value == 0)
            .length,
        greaterThan(20),
        reason: 'L15 band label should carry black ink',
      );
      expect(
        meta.paletteIndices,
        CalibrationProbe.rampLevels.toSet().union(<int>{0, 15}).toList()
          ..sort(),
      );
    });
  });

  group('CalibrationProbe.strokeVisibility', () {
    test('contains the candidate ink levels and row labels', () {
      final image = CalibrationProbe.strokeVisibility();
      final meta = G2Bitmap.validateG2Image(image.bitmap);
      expect(
        meta.paletteIndices,
        <int>[0, 2, 4, 7, 11, 15],
        reason: 'white field (15) plus candidate ink levels including 0',
      );

      final rows = unpackIndices(image.bitmap, meta.width, meta.height);
      // Row 14 is the last one: L0 3 px at y = 2 + 14*9 = 128, stroke
      // centered in the 8 px cell at rows 130..132, x 76..279.
      expect(rows[131][100], 0);
      expect(rows[129][100], 15);
      expect(rows[133][100], 15);
      // The 'L0 3px' label puts black ink in the left gutter of those rows.
      final labelInk = rows
          .sublist(128, 136)
          .expand((row) => row.take(40))
          .where((value) => value == 0)
          .length;
      expect(labelInk, greaterThan(10), reason: 'row label missing');
    });
  });

  group('CalibrationProbe.safeArea', () {
    test('draws three borders with the candidate level only', () {
      final image = CalibrationProbe.safeArea();
      final meta = G2Bitmap.validateG2Image(image.bitmap);
      expect(meta.paletteIndices, <int>[7, 15]);
      final rows = unpackIndices(image.bitmap, meta.width, meta.height);
      // Inset-0 top border spans row 0; the inset-8 left border passes
      // through row 16; the inset-16 top border starts at column 16; the
      // inner field stays white.
      expect(rows[0].first, 7);
      expect(rows[0][16], 7);
      expect(rows[8][4], 15);
      expect(rows[16][8], 7);
      expect(rows[16][16], 7);
      expect(rows[20][20], 15);
    });
  });

  group('CalibrationProbe.rasterFont', () {
    test('renders ink on the white field', () {
      final image = CalibrationProbe.rasterFont();
      final meta = G2Bitmap.validateG2Image(image.bitmap);
      expect(meta.paletteIndices, <int>[0, 15]);
      final rows = unpackIndices(image.bitmap, meta.width, meta.height);
      final ink = rows.expand((row) => row).where((v) => v == 0).length;
      expect(ink, greaterThan(100));
    });
  });

  group('CalibrationProbe.transferTiles', () {
    test('emits four valid 144x72 tiles', () {
      final tiles = CalibrationProbe.transferTiles();
      expect(tiles, hasLength(4));
      for (var i = 0; i < tiles.length; i++) {
        final meta = G2Bitmap.validateG2Image(tiles[i].bitmap);
        expect(meta.width, 144);
        expect(meta.height, 72);
        expect(tiles[i].label, 'probe-5-transfer-tile-${i + 1}');
      }
    });
  });

  group('CalibrationProbe.transferSizeSweep', () {
    test('emits the three planned sizes, each stamped with its dimensions', () {
      final sweep = CalibrationProbe.transferSizeSweep();
      const expected = <(int, int)>[(64, 64), (288, 112), (288, 144)];
      expect(sweep, hasLength(expected.length));
      for (var i = 0; i < sweep.length; i++) {
        final (image, width, height) = sweep[i];
        expect((width, height), expected[i]);
        expect(image.label, 'probe-5-size-${width}x$height');
        final meta = G2Bitmap.validateG2Image(image.bitmap);
        expect(meta.width, width);
        expect(meta.height, height);
      }
      // The 64x64 stamp puts black ink in the top-left corner of the field.
      final (smallImage, _, _) = sweep.first;
      final rows = unpackIndices(smallImage.bitmap, 64, 64);
      final ink = rows
          .take(12)
          .expand((row) => row)
          .where((value) => value == 0)
          .length;
      expect(ink, greaterThan(10), reason: 'size stamp missing');
    });
  });

  group('CalibrationProbe.glyphProbeLines', () {
    test('every line carries numbered non-ASCII probe glyphs', () {
      expect(CalibrationProbe.glyphProbeLines, hasLength(4));
      for (final line in CalibrationProbe.glyphProbeLines) {
        expect(
          line.runes.any((rune) => rune > 127),
          isTrue,
          reason: 'line "$line" has no non-ASCII glyphs',
        );
        // Rerun-1 could not say WHICH glyph failed, so each glyph carries
        // its 1-based index.
        expect(
          RegExp(r'\d').hasMatch(line),
          isTrue,
          reason: 'line "$line" is not numbered',
        );
      }
      expect(CalibrationProbe.glyphProbeLines[2], contains('4░'));
    });
  });

  group('CalibrationProbe.mirrorOrientation', () {
    test('has one unambiguous reading: left block, right-pointing apex', () {
      final image = CalibrationProbe.mirrorOrientation();
      expect(image.label, 'probe-11-mirror-orientation');
      final meta = G2Bitmap.validateG2Image(image.bitmap);
      expect(meta.width, CalibrationProbe.canvasWidth);
      expect(meta.height, CalibrationProbe.canvasHeight);

      final rows = unpackIndices(image.bitmap, meta.width, meta.height);

      // Dark field with light ink (rerun-3b inversion): solid block strictly
      // in the top-left quadrant; the mirrored top-right corner stays dark.
      for (var y = 4; y < 28; y++) {
        expect(
          rows[y].skip(4).take(24).every((value) => value == 15),
          isTrue,
          reason: 'top-left block missing on row $y',
        );
      }
      for (var y = 4; y < 28; y++) {
        expect(
          rows[y].skip(260).every((value) => value == 0),
          isTrue,
          reason: 'top-right corner must be dark (row $y)',
        );
      }

      // Triangle: vertical edge at x=44 is tall, apex at x=150 is a point.
      int inkHeight(int x) => rows
          .take(90)
          .where((row) => row[x] == 15)
          .length;
      expect(inkHeight(44), greaterThan(50), reason: 'triangle edge short');
      expect(inkHeight(150), lessThanOrEqualTo(2), reason: 'apex not pointed');

      // Asymmetric digits painted somewhere in the lower-left band.
      final textInk = rows
          .skip(96)
          .take(16)
          .expand((row) => row.skip(44))
          .where((value) => value == 15)
          .length;
      expect(textInk, greaterThan(20), reason: '2345 stamp missing');
    });
  });

  group('P23 multi-container tiles', () {
    test('each tile is a valid 288x128 G2 bitmap and the variants differ', () {
      final bitmaps = <Uint8List>[];
      for (var i = 1; i <= 4; i++) {
        for (final updated in <bool>[false, true]) {
          final tile = CalibrationProbe.multiContainerTile(i, updated: updated);
          final meta = G2Bitmap.validateG2Image(tile.bitmap);
          expect(meta.width, CalibrationProbe.multiContainerTileWidth);
          expect(meta.height, CalibrationProbe.multiContainerTileHeight);
          bitmaps.add(tile.bitmap);
        }
      }
      for (var a = 0; a < bitmaps.length; a++) {
        for (var b = a + 1; b < bitmaps.length; b++) {
          expect(bitmaps[a], isNot(bitmaps[b]), reason: 'tiles $a and $b');
        }
      }
    });
  });
}
