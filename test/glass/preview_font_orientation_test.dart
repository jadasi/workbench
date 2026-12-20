// Pins the rasterized-glyph orientation of the bundled 8x8 preview font.
//
// `kFont8x8Basic` is byte-faithful to the upstream public-domain font8x8,
// which stores each scanline LSB-first (bit 0 = leftmost pixel). Both blit
// consumers — `hud_canvas.dart` `HudCanvas.text` (phone preview + goldens)
// and `calibration_probe.dart` `_paintText` (glasses raster path) — must
// iterate bits in that order. Blitting MSB-first (`1 << (7 - column)`)
// mirrors every glyph in the source, which is exactly the B0b P11 defect:
// shapes and layout stayed correct while letters/digits read flipped in
// place. These tests draw directional glyphs through the real canvas and
// assert the true shapes, so any flip of the bit order fails loudly.
import 'package:even_g2_r1_poc/src/glass/preview/hud_canvas.dart';
import 'package:flutter_test/flutter_test.dart';

/// Draws [text] on a canvas and returns the 8x8 glyph pixel grid for the
/// first character (true = ink). The glyph is drawn at (8, 8), so its
/// advance trimming (`HudGlyph.left`) is undone by sampling from the
/// font's own left edge.
List<List<bool>> renderGlyphGrid(String text) {
  final canvas = HudCanvas();
  canvas.text(text, 8, 8, 15);
  final glyph = hudGlyph(text.runes.first);
  final grid = <List<bool>>[];
  for (var row = 0; row < 8; row++) {
    final line = <bool>[];
    for (var col = 0; col < 8; col++) {
      // The canvas trims leading blank columns; map back to font columns.
      final x = 8 + (col - glyph.left);
      line.add(col >= glyph.left && col <= glyph.right
          ? canvas.levelAt(x, 8 + row) == 15
          : false);
    }
    grid.add(line);
  }
  return grid;
}

void expectGlyph(List<List<bool>> actual, List<String> expected) {
  expect(actual, hasLength(expected.length));
  for (var row = 0; row < expected.length; row++) {
    final got = actual[row].map((ink) => ink ? '#' : '.').join();
    expect(
      got,
      expected[row],
      reason: 'glyph row $row is mirrored or malformed',
    );
  }
}

void main() {
  group('preview font glyph orientation', () {
    test('< renders as a left-pointing chevron (apex left at mid-height)', () {
      // Mirroring would turn this into '>', apex right.
      expectGlyph(renderGlyphGrid('<'), <String>[
        '...##...',
        '..##....',
        '.##.....',
        '##......',
        '.##.....',
        '..##....',
        '...##...',
        '........',
      ]);
    });

    test('/ renders bottom-left to top-right (not a backslash)', () {
      // Mirroring would turn this into '\'.
      expectGlyph(renderGlyphGrid('/'), <String>[
        '.....##.',
        '....##..',
        '...##...',
        '..##....',
        '.##.....',
        '##......',
        '#.......',
        '........',
      ]);
    });

    test('directional glyphs are not horizontally symmetric', () {
      // Sanity: '<' and '/' must differ from their own mirror image, so the
      // exact-grid orientation assertions above are meaningful (a mirrored
      // render could not accidentally match them).
      bool isPalindromeRows(List<List<bool>> grid) => grid.every(
            (row) => row.reversed.toList().toString() == row.toString(),
          );
      expect(isPalindromeRows(renderGlyphGrid('<')), isFalse);
      expect(isPalindromeRows(renderGlyphGrid('/')), isFalse);
    });
  });
}
