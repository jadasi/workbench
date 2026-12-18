/// A 576x288 intensity canvas (levels 0..15, 0 = off = transparent) with the
/// drawing primitives the G2 HUD standard is built from.
///
/// This is the medium as the glass sees it: black is see-through, lit pixels
/// glow at one of 16 levels. PNG output writes `level * 17` grayscale — the
/// same palette `G2Bitmap.build4Bit` sends — so a golden's raster regions
/// match the bytes an image container carries.
///
/// Every literal intensity or size comes from [HudTokens]; callers pass
/// levels, never raw colours.
///
/// Pure Dart, no Flutter imports.
library;

import 'dart:typed_data';

import '../hud_tokens.dart';
import 'png_encoder.dart';
import 'preview_font.dart';

/// An axis-aligned pixel rectangle.
final class PixelRect {
  const PixelRect(this.x, this.y, this.width, this.height);

  final int x;
  final int y;
  final int width;
  final int height;

  int get right => x + width;
  int get bottom => y + height;

  bool overlaps(PixelRect other) =>
      x < other.right &&
      other.x < right &&
      y < other.bottom &&
      other.y < bottom;

  bool contains(PixelRect other) =>
      other.x >= x &&
      other.y >= y &&
      other.right <= right &&
      other.bottom <= bottom;

  PixelRect inset(int by) =>
      PixelRect(x + by, y + by, width - 2 * by, height - 2 * by);

  @override
  String toString() => '($x,$y ${width}x$height)';
}

/// Two-ink pixel art: `#` is the structure ink, `+` the body ink, `.` off.
final class PixelArt {
  const PixelArt(this.rows);

  final List<String> rows;

  int get width => rows.isEmpty ? 0 : rows.first.length;
  int get height => rows.length;
}

/// Mutable intensity canvas.
final class HudCanvas {
  HudCanvas({
    this.width = HudTokens.canvasWidth,
    this.height = HudTokens.canvasHeight,
  }) : levels = Uint8List(width * height);

  final int width;
  final int height;

  /// One byte per pixel, 0..15.
  final Uint8List levels;

  PixelRect? _clip;

  /// Restricts drawing to [rect] while [draw] runs (image containers cannot
  /// paint outside their declared geometry).
  void clipped(PixelRect rect, void Function() draw) {
    final previous = _clip;
    _clip = rect;
    try {
      draw();
    } finally {
      _clip = previous;
    }
  }

  void setPixel(int x, int y, int level) {
    if (x < 0 || y < 0 || x >= width || y >= height) {
      return;
    }
    final clip = _clip;
    if (clip != null &&
        (x < clip.x || y < clip.y || x >= clip.right || y >= clip.bottom)) {
      return;
    }
    levels[y * width + x] = level.clamp(0, HudTokens.intensityMax);
  }

  int levelAt(int x, int y) => levels[y * width + x];

  void fillRect(int x, int y, int w, int h, int level) {
    for (var dy = 0; dy < h; dy++) {
      for (var dx = 0; dx < w; dx++) {
        setPixel(x + dx, y + dy, level);
      }
    }
  }

  void hLine(int x, int y, int length, int level, {int thickness = 1}) =>
      fillRect(x, y, length, thickness, level);

  void vLine(int x, int y, int length, int level, {int thickness = 1}) =>
      fillRect(x, y, thickness, length, level);

  /// Outline of [w]x[h] at ([x],[y]) with [thickness] px strokes; [radius]
  /// trims the corners like a firmware border radius.
  void strokeRect(
    int x,
    int y,
    int w,
    int h,
    int level, {
    int thickness = 1,
    int radius = 0,
  }) {
    for (var t = 0; t < thickness; t++) {
      final r = radius > t ? radius - t : 0;
      hLine(x + t + r, y + t, w - 2 * t - 2 * r, level);
      hLine(x + t + r, y + h - 1 - t, w - 2 * t - 2 * r, level);
      vLine(x + t, y + t + r, h - 2 * t - 2 * r, level);
      vLine(x + w - 1 - t, y + t + r, h - 2 * t - 2 * r, level);
      // Quarter-circle corners: plot each arc pixel once (midpoint circle).
      if (r > 0) {
        final left = x + t + r;
        final top = y + t + r;
        final right = x + w - 1 - t - r;
        final bottom = y + h - 1 - t - r;
        var px = r;
        var py = 0;
        var error = 1 - r;
        while (px >= py) {
          for (final (dx, dy) in <(int, int)>[(px, py), (py, px)]) {
            setPixel(left - dx, top - dy, level);
            setPixel(right + dx, top - dy, level);
            setPixel(left - dx, bottom + dy, level);
            setPixel(right + dx, bottom + dy, level);
          }
          py += 1;
          if (error < 0) {
            error += 2 * py + 1;
          } else {
            px -= 1;
            error += 2 * (py - px) + 1;
          }
        }
      }
    }
  }

  /// Viewfinder corner brackets: four L-shaped corners of [arm] px.
  void brackets(
    int x,
    int y,
    int w,
    int h,
    int level, {
    int arm = 8,
    int thickness = 2,
  }) {
    hLine(x, y, arm, level, thickness: thickness);
    vLine(x, y, arm, level, thickness: thickness);
    hLine(x + w - arm, y, arm, level, thickness: thickness);
    vLine(x + w - thickness, y, arm, level, thickness: thickness);
    hLine(x, y + h - thickness, arm, level, thickness: thickness);
    vLine(x, y + h - arm, arm, level, thickness: thickness);
    hLine(x + w - arm, y + h - thickness, arm, level, thickness: thickness);
    vLine(x + w - thickness, y + h - arm, arm, level, thickness: thickness);
  }

  /// A regular dashed horizontal line: [dash] on, [gap] off. Regular pitch
  /// is texture, not dither (design system §2.3).
  void dashedHLine(
    int x,
    int y,
    int length,
    int level, {
    int dash = 2,
    int gap = 2,
    int thickness = 1,
  }) {
    for (var i = 0; i < length; i += dash + gap) {
      final run = (i + dash > length) ? length - i : dash;
      fillRect(x + i, y, run, thickness, level);
    }
  }

  /// A segmented meter: [segments] cells of [cell] px with [gap] px gaps;
  /// lit cells at [onLevel], unlit at [offLevel] (outlined when
  /// [outlineOff]).
  void segmentMeter(
    int x,
    int y,
    int segments,
    int lit, {
    required int cell,
    required int height,
    required int gap,
    required int onLevel,
    required int offLevel,
    bool outlineOff = false,
  }) {
    for (var i = 0; i < segments; i++) {
      final sx = x + i * (cell + gap);
      if (i < lit) {
        fillRect(sx, y, cell, height, onLevel);
      } else if (outlineOff) {
        strokeRect(sx, y, cell, height, offLevel);
      } else {
        fillRect(sx, y, cell, height, offLevel);
      }
    }
  }

  /// Draws two-ink [art] at ([x],[y]) scaled by [scale].
  void art(
    PixelArt art,
    int x,
    int y, {
    required int ink,
    required int body,
    int scale = 1,
  }) {
    for (var row = 0; row < art.height; row++) {
      final line = art.rows[row];
      for (var column = 0; column < line.length; column++) {
        final char = line.codeUnitAt(column);
        final level = char == 0x23 /* # */
            ? ink
            : char == 0x2B /* + */
                ? body
                : -1;
        if (level < 0) {
          continue;
        }
        fillRect(x + column * scale, y + row * scale, scale, scale, level);
      }
    }
  }

  // --- Text ---------------------------------------------------------------

  /// Draws [text] with the 8x8 face (plus the HUD glyph extension) at
  /// [scale], proportional advance, [tracking] extra px between glyphs.
  /// Returns the advance width in pixels.
  int text(
    String text,
    int x,
    int y,
    int level, {
    int scale = 1,
    int tracking = 0,
  }) {
    var cursor = x;
    for (final rune in text.runes) {
      final glyph = hudGlyph(rune);
      for (var row = 0; row < 8; row++) {
        final bits = glyph.rows[row];
        for (var column = glyph.left; column <= glyph.right; column++) {
          if ((bits & (1 << column)) != 0) {
            fillRect(
              cursor + (column - glyph.left) * scale,
              y + row * scale,
              scale,
              scale,
              level,
            );
          }
        }
      }
      cursor += glyph.advance * scale + tracking;
    }
    return cursor - x - (text.isEmpty ? 0 : tracking);
  }

  /// Measures [text] as [text] would draw it.
  static int measure(String text, {int scale = 1, int tracking = 0}) {
    var width = 0;
    var count = 0;
    for (final rune in text.runes) {
      width += hudGlyph(rune).advance * scale + tracking;
      count += 1;
    }
    return count == 0 ? 0 : width - tracking;
  }

  // --- Output -------------------------------------------------------------

  /// Fraction of the canvas lit at [atLeast] or brighter.
  double litFraction({int atLeast = HudTokens.intensityPrimary}) {
    var lit = 0;
    for (final level in levels) {
      if (level >= atLeast) {
        lit += 1;
      }
    }
    return lit / levels.length;
  }

  /// Grayscale PNG at integer [scale] (nearest neighbour), `level * 17`.
  /// [tint] true writes the PNG as the panel's green-on-black is not
  /// representable in grayscale; goldens stay grayscale.
  Uint8List toPng({int scale = 2, Uint8List Function(Uint8List raw)? zlib}) {
    final outWidth = width * scale;
    final outHeight = height * scale;
    final pixels = Uint8List(outWidth * outHeight);
    for (var y = 0; y < outHeight; y++) {
      final sourceRow = (y ~/ scale) * width;
      final outRow = y * outWidth;
      for (var x = 0; x < outWidth; x++) {
        pixels[outRow + x] = levels[sourceRow + x ~/ scale] * 17;
      }
    }
    return encodeGrayscalePng(
      width: outWidth,
      height: outHeight,
      pixels: pixels,
      zlib: zlib,
    );
  }
}

/// One renderable glyph: 8 LSB-first scanlines plus its ink extent.
final class HudGlyph {
  HudGlyph(this.rows) {
    var minColumn = 8;
    var maxColumn = -1;
    for (final bits in rows) {
      for (var column = 0; column < 8; column++) {
        if ((bits & (1 << column)) != 0) {
          if (column < minColumn) minColumn = column;
          if (column > maxColumn) maxColumn = column;
        }
      }
    }
    if (maxColumn < 0) {
      // Space: a fixed 4 px advance at 1x.
      left = 0;
      right = -1;
      advance = 4;
    } else {
      left = minColumn;
      right = maxColumn;
      advance = maxColumn - minColumn + 2;
    }
  }

  final List<int> rows;
  late final int left;
  late final int right;

  /// Advance at 1x: ink width + 1 px gap.
  late final int advance;
}

final Map<int, HudGlyph> _glyphCache = <int, HudGlyph>{};

/// The glyph for [rune]: the font8x8 basic table for ASCII, the HUD
/// extension for the field-verified symbol set, `?` otherwise.
HudGlyph hudGlyph(int rune) {
  return _glyphCache.putIfAbsent(rune, () {
    final extension = hudGlyphExtension[rune];
    if (extension != null) {
      return HudGlyph(_rowsToBits(extension));
    }
    var code = rune;
    if (code < 0x20 || code >= kFont8x8GlyphCount) {
      code = 0x3F;
    }
    final base = code * kFont8x8Height;
    return HudGlyph(<int>[
      for (var row = 0; row < kFont8x8Height; row++) kFont8x8Basic[base + row],
    ]);
  });
}

List<int> _rowsToBits(List<String> rows) => <int>[
      for (final row in rows)
        () {
          var bits = 0;
          for (var column = 0; column < row.length; column++) {
            if (row[column] == '#') {
              bits |= 1 << column; // LSB-first, like font8x8.
            }
          }
          return bits;
        }(),
    ];

/// Hand-drawn 8x8 bitmaps for the symbols the HUD uses beyond ASCII. The set
/// mirrors the field-verified firmware glyphs (CALIBRATION.md P7) so a
/// symbol means the same thing in raster and, once the allowlist is
/// extended, in firmware text.
const Map<int, List<String>> hudGlyphExtension = <int, List<String>>{
  0x25CF: [ // ● filled circle
    '........',
    '..####..',
    '.######.',
    '.######.',
    '.######.',
    '.######.',
    '..####..',
    '........',
  ],
  0x25CB: [ // ○ circle
    '........',
    '..####..',
    '.#....#.',
    '.#....#.',
    '.#....#.',
    '.#....#.',
    '..####..',
    '........',
  ],
  0x25B6: [ // ▶ play / cursor
    '.#......',
    '.##.....',
    '.###....',
    '.####...',
    '.###....',
    '.##.....',
    '.#......',
    '........',
  ],
  0x25B7: [ // ▷ hollow cursor
    '.#......',
    '.##.....',
    '.#.#....',
    '.#..#...',
    '.#.#....',
    '.##.....',
    '.#......',
    '........',
  ],
  0x25A0: [ // ■ filled square
    '........',
    '.######.',
    '.######.',
    '.######.',
    '.######.',
    '.######.',
    '.######.',
    '........',
  ],
  0x25A1: [ // □ square
    '........',
    '.######.',
    '.#....#.',
    '.#....#.',
    '.#....#.',
    '.#....#.',
    '.######.',
    '........',
  ],
  0x2713: [ // ✓ check
    '........',
    '......##',
    '.....##.',
    '##..##..',
    '.####...',
    '..##....',
    '........',
    '........',
  ],
  0x00B7: [ // · middle dot
    '........',
    '........',
    '........',
    '.##.....',
    '.##.....',
    '........',
    '........',
    '........',
  ],
  0x2026: [ // … ellipsis
    '........',
    '........',
    '........',
    '........',
    '........',
    '........',
    '#.#.#...',
    '........',
  ],
  0x2191: [ // ↑
    '...#....',
    '..###...',
    '.#.#.#..',
    '...#....',
    '...#....',
    '...#....',
    '...#....',
    '........',
  ],
  0x2193: [ // ↓
    '...#....',
    '...#....',
    '...#....',
    '...#....',
    '.#.#.#..',
    '..###...',
    '...#....',
    '........',
  ],
  0x2190: [ // ←
    '........',
    '..#.....',
    '.#......',
    '#######.',
    '.#......',
    '..#.....',
    '........',
    '........',
  ],
  0x2192: [ // →
    '........',
    '....#...',
    '.....#..',
    '#######.',
    '.....#..',
    '....#...',
    '........',
    '........',
  ],
  0x25B2: [ // ▲
    '........',
    '...#....',
    '..###...',
    '.#####..',
    '#######.',
    '........',
    '........',
    '........',
  ],
  0x25BC: [ // ▼
    '........',
    '#######.',
    '.#####..',
    '..###...',
    '...#....',
    '........',
    '........',
    '........',
  ],
  0x00D7: [ // × (for 2×tap)
    '........',
    '........',
    '.#...#..',
    '..#.#...',
    '...#....',
    '..#.#...',
    '.#...#..',
    '........',
  ],
};
