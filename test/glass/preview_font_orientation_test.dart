// Pins the rasterized-glyph orientation of the bundled 8x8 preview font.
//
// `kFont8x8Basic` is byte-faithful to the upstream public-domain font8x8,
// which stores each scanline LSB-first (bit 0 = leftmost pixel). Both blit
// consumers — `hud_preview_renderer.dart` `_drawGlyph` (phone preview +
// goldens) and `calibration_probe.dart` `_paintText` (glasses raster path) —
// must iterate bits in that order. Blitting MSB-first (`1 << (7 - column)`)
// mirrors every glyph in the source, which is exactly the B0b P11 defect:
// shapes and layout stayed correct while letters/digits read flipped in
// place. These tests render directional glyphs through the real renderer and
// assert the true shapes, so any flip of the bit order fails loudly.
import 'package:even_g2_r1_poc/src/glass/page_layout.dart';
import 'package:even_g2_r1_poc/src/glass/preview/hud_preview_renderer.dart';
import 'package:flutter_test/flutter_test.dart';

/// Renders [text] as a single-cell page at scale 1 and returns the 8x8 glyph
/// pixel grid for the first character (true = ink).
///
/// With 8x8 cells, scale 1, and column/row 0 the glyph lands at pixel (16,
/// 16): content origin is 2 cells = 16 px, and an 8 px cell has no intra-cell
/// offset. The 1 px content border sits one pixel outside that box, so it
/// never contaminates the sampled region.
List<List<bool>> renderGlyphGrid(String text) {
  final layout = PageLayout(
    layoutId: 'orientation-test',
    documentId: 'orientation-test',
    metrics: const DeviceMetrics(columnCount: 1, rowCount: 1),
    pageCount: 1,
    elements: [
      LayoutElement(
        elementId: 'glyph',
        kind: LayoutElementKind.text,
        rect: const CellRect(column: 0, row: 0, columnSpan: 1, rowSpan: 1),
        pageIndex: 0,
        text: text,
      ),
    ],
    bindings: const [],
  );
  const renderer = HudPreviewRenderer(
    scale: 1,
    cellWidthPixels: 8,
    cellHeightPixels: 8,
  );
  final image = renderer.renderPage(layout);
  final grid = <List<bool>>[];
  for (var row = 0; row < 8; row++) {
    final line = <bool>[];
    for (var col = 0; col < 8; col++) {
      line.add(image.pixels[(16 + row) * image.width + (16 + col)] == 0);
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