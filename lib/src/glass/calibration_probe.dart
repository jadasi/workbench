/// Pure-Dart payload builders for the B0b calibration probe
/// (PHASE_B_PLAN.md B0b). Every builder is deterministic and hardware-free,
/// so the probe payloads are unit-tested before they ever reach BLE.
///
/// The G2 canvas is 576x288, 4-bit greyscale with 0 = black and 15 = white;
/// image containers are capped at 288x144. Builders emit full 4-bit BMPs via
/// `G2Bitmap.build4Bit`, matching the existing test-drawing path.
///
/// Pure Dart, no Flutter imports.
library;

import 'dart:convert';
import 'dart:typed_data';

import '../protocol/g2_lz4.dart';
import '../protocol/g2_protocol.dart';
import 'design_probe_assets.dart';
import 'preview/hud_canvas.dart';
import 'preview/preview_font.dart';

/// One calibration image with a stable probe label for logs and notes.
final class CalibrationImage {
  const CalibrationImage({required this.label, required this.bitmap});

  final String label;
  final Uint8List bitmap;
}

/// Payload builders for the B0b probe steps.
abstract final class CalibrationProbe {
  /// Full image-container canvas size used by the ramp and stroke probes.
  static const int canvasWidth = 288;
  static const int canvasHeight = 144;

  /// Rerun-1 feedback: 16 one-step bands read as a smooth gradient and the
  /// brightest bands blended together, and the owner asked for bigger steps
  /// that favor the dim ("transparent") end. The labeled ramp therefore uses
  /// 8 wider steps clustered toward the dim end, each stamped with its level
  /// so a band is identifiable on the glasses alone.
  static const List<int> rampLevels = <int>[15, 11, 8, 6, 4, 2, 1, 0];

  /// Horizontal band height of the labeled ramp: the 8 [rampLevels] bands
  /// fill the 144 px canvas (list `.length` is not a const expression).
  static const int rampBandHeight = 18;

  /// Probe step 1: 8 horizontal bands at [rampLevels] (brightest on top),
  /// each labeled with its 4-bit level in contrasting ink.
  static CalibrationImage intensityRamp() {
    final pixels = List<int>.filled(canvasWidth * canvasHeight, 0);
    for (var band = 0; band < rampLevels.length; band++) {
      final level = rampLevels[band];
      final value = level * 17;
      final top = band * rampBandHeight;
      for (var y = top; y < top + rampBandHeight; y++) {
        for (var x = 0; x < canvasWidth; x++) {
          pixels[y * canvasWidth + x] = value;
        }
      }
      // Dim bands get white ink with a black halo; brighter bands the
      // reverse, so every label stays legible on its own background.
      final onDark = level <= 6;
      _drawTextHalo(
        pixels,
        'L$level',
        1,
        top + (rampBandHeight - 8) ~/ 2,
        ink: onDark ? _white : 0,
        halo: onDark ? 0 : _white,
      );
    }
    return CalibrationImage(
      label: 'probe-1-intensity-ramp',
      bitmap: G2Bitmap.build4Bit(
        width: canvasWidth,
        height: canvasHeight,
        grayscale: pixels,
      ),
    );
  }

  /// Candidate ink levels for the stroke chart. Level 15 on a white field
  /// is invisible by construction, so the rerun chart drops it; the five
  /// visible candidates stay.
  static const List<int> strokeLevels = <int>[11, 7, 4, 2, 0];

  /// Rerun-1 feedback: "5 groupings of strokes but only the thickest 3 are
  /// legible" could not be mapped to widths, so every stroke row now carries
  /// an `L<level> <thickness>px` label: 5 levels x 3 thicknesses = 15 rows
  /// at a 9 px pitch (2 px margin + 15 x 9 = 137 <= 144).
  static CalibrationImage strokeVisibility() {
    final pixels = List<int>.filled(canvasWidth * canvasHeight, _white);
    var y = 2;
    for (final level in strokeLevels) {
      final ink = level * 17;
      for (final thickness in <int>[1, 2, 3]) {
        _paintText(pixels, 'L$level ${thickness}px', 1, y, 4, 0);
        final strokeTop = y + (8 - thickness) ~/ 2;
        for (var dy = 0; dy < thickness; dy++) {
          for (var x = 76; x < canvasWidth - 8; x++) {
            pixels[(strokeTop + dy) * canvasWidth + x] = ink;
          }
        }
        y += 9;
      }
    }
    return CalibrationImage(
      label: 'probe-2-stroke-visibility',
      bitmap: G2Bitmap.build4Bit(
        width: canvasWidth,
        height: canvasHeight,
        grayscale: pixels,
      ),
    );
  }

  /// Probe step 6: three 1 px borders at 0/8/16 px insets, so edge
  /// visibility against the safe area is judged in one frame. All borders
  /// use the same mid level (7) so only geometry varies.
  static CalibrationImage safeArea() {
    final pixels = List<int>.filled(canvasWidth * canvasHeight, _white);
    for (final inset in <int>[0, 8, 16]) {
      _drawRectBorder(pixels, inset, 7 * 17);
    }
    return CalibrationImage(
      label: 'probe-6-safe-area',
      bitmap: G2Bitmap.build4Bit(
        width: canvasWidth,
        height: canvasHeight,
        grayscale: pixels,
      ),
    );
  }

  /// Probe step 8: the bundled 8x8 preview font rendered at 1x/2x/3x on a
  /// white field, for raster-font legibility at the three sizes.
  static CalibrationImage rasterFont() {
    final pixels = List<int>.filled(canvasWidth * canvasHeight, _white);
    var y = 2;
    for (final scale in <int>[1, 2, 3]) {
      // Short line: at 3x every glyph costs 27 px, so the full 288 px
      // width fits nine characters.
      y = _drawText(pixels, 'AGHM 0123', scale, y);
      y += 2 * scale;
    }
    return CalibrationImage(
      label: 'probe-8-raster-font',
      bitmap: G2Bitmap.build4Bit(
        width: canvasWidth,
        height: canvasHeight,
        grayscale: pixels,
      ),
    );
  }

  /// Probe step 5: four sequential 144x72 tiles, each stamped with its
  /// index, for sustained-transfer timing.
  static List<CalibrationImage> transferTiles() {
    return <CalibrationImage>[
      for (var i = 0; i < 4; i++)
        CalibrationImage(
          label: 'probe-5-transfer-tile-${i + 1}',
          bitmap: _tile(i + 1),
        ),
    ];
  }

  /// Probe step 5 size comparison (PHASE_B_PLAN.md B0b item 5): one image
  /// per planned size, each stamped with its dimensions. Run 1 only sent
  /// identical 144x72 tiles, so the wearer saw "all four tiles the same
  /// size"; the sweep separates transfer time from image size.
  static List<(CalibrationImage, int, int)> transferSizeSweep() {
    const sizes = <(int, int)>[(64, 64), (288, 112), (288, 144)];
    return <(CalibrationImage, int, int)>[
      for (final size in sizes)
        (_sizeStamp(size.$1, size.$2), size.$1, size.$2),
    ];
  }

  /// Probe step 7: raw (un-sanitized) glyph probe lines. Box-drawing,
  /// arrows, blocks, and bullets that the conservative app sanitizer would
  /// replace; the probe page bypasses sanitization on purpose.
  ///
  /// Rerun-1 feedback ("4 for each except just 2 blocks") could not say
  /// WHICH glyphs failed, so every glyph carries its 1-based index.
  static const List<String> glyphProbeLines = <String>[
    'box 1─ 2│ 3┌ 4┐ 5└ 6┘',
    'arrow 1→ 2← 3↑ 4↓',
    'block 1█ 2▓ 3▒ 4░',
    'bullet 1• 2· 3□ 4■',
  ];

  static const int _white = 255;

  static void _drawRectBorder(List<int> pixels, int inset, int ink) {
    final left = inset;
    final right = canvasWidth - 1 - inset;
    final top = inset;
    final bottom = canvasHeight - 1 - inset;
    for (var x = left; x <= right; x++) {
      pixels[top * canvasWidth + x] = ink;
      pixels[bottom * canvasWidth + x] = ink;
    }
    for (var y = top; y <= bottom; y++) {
      pixels[y * canvasWidth + left] = ink;
      pixels[y * canvasWidth + right] = ink;
    }
  }

  /// Draws [text] with the 8x8 preview font in black ink; returns the row
  /// (in pixels) just below the drawn line.
  static int _drawText(List<int> pixels, String text, int scale, int y) {
    _paintText(pixels, text, scale, y, 4, 0);
    return y + 8 * scale;
  }

  /// Draws [text] with the 8x8 font at [scale] in [ink] starting at pixel
  /// (x, y); out-of-canvas pixels are skipped.
  static void _paintText(
    List<int> pixels,
    String text,
    int scale,
    int y,
    int x0,
    int ink,
  ) {
    var x = x0;
    for (final rune in text.runes) {
      if (rune >= kFont8x8GlyphCount) {
        continue;
      }
      final base = rune * kFont8x8Height;
      for (var row = 0; row < kFont8x8Height; row++) {
        final byte = kFont8x8Basic[base + row];
        for (var column = 0; column < 8; column++) {
          // Font rows are stored LSB-first (bit 0 = leftmost pixel), matching
          // the upstream font8x8 convention; blitting MSB-first mirrors every
          // glyph.
          if ((byte & (1 << column)) == 0) {
            continue;
          }
          for (var dy = 0; dy < scale; dy++) {
            for (var dx = 0; dx < scale; dx++) {
              final py = y + row * scale + dy;
              final px = x + column * scale + dx;
              if (py < 0 || py >= canvasHeight || px < 0 || px >= canvasWidth) {
                continue;
              }
              pixels[py * canvasWidth + px] = ink;
            }
          }
        }
      }
      x += 8 * scale + scale;
    }
  }

  /// Draws [text] in [ink] outlined by a one-pixel [halo] on all eight
  /// sides, so labels stay legible on any band level.
  static void _drawTextHalo(
    List<int> pixels,
    String text,
    int scale,
    int y, {
    required int ink,
    required int halo,
    int x = 4,
  }) {
    for (var dy = -scale; dy <= scale; dy++) {
      for (var dx = -scale; dx <= scale; dx++) {
        if (dy == 0 && dx == 0) {
          continue;
        }
        _paintText(pixels, text, scale, y + dy, x + dx, halo);
      }
    }
    _paintText(pixels, text, scale, y, x, ink);
  }

  /// A white field stamped with its own `WxH` dimensions in the top-left
  /// corner, for the P5 size comparison.
  static CalibrationImage _sizeStamp(int width, int height) {
    final pixels = List<int>.filled(width * height, _white);
    _drawText(pixels, '${width}x$height', 1, 2);
    return CalibrationImage(
      label: 'probe-5-size-${width}x$height',
      bitmap: G2Bitmap.build4Bit(
        width: width,
        height: height,
        grayscale: pixels,
      ),
    );
  }

  /// Probe step 11 (added after the 2026-12-18 rerun): horizontal-orientation
  /// check. The rerun showed rasterized labels and size stamps appearing
  /// mirrored while layout and order stayed correct. This image has exactly
  /// one unambiguous reading:
  ///
  /// - solid block in the TOP-LEFT corner,
  /// - right-pointing triangle (vertical edge left, apex right),
  /// - text `2345` (every digit is clearly asymmetric).
  ///
  /// Block right + triangle pointing left + text reversed → whole-image
  /// horizontal mirror. Block left + triangle right + text mirrored in
  /// place → per-glyph artifact. All normal → no reproducible mirroring.
  ///
  /// Inverted to a dark field on 2026-12-18 (rerun-3b): near-white images
  /// stopped painting mid-session while dark-field images (the P1/P10
  /// ramps) kept rendering on the identical send path. The mirror reading
  /// is polarity-independent, so the dark field removes the paint failure
  /// without changing what the probe measures.
  static CalibrationImage mirrorOrientation() {
    final pixels = List<int>.filled(canvasWidth * canvasHeight, 0);
    // Top-left reference block.
    for (var y = 4; y < 28; y++) {
      for (var x = 4; x < 28; x++) {
        pixels[y * canvasWidth + x] = _white;
      }
    }
    // Right-pointing triangle: vertical edge at x=44, apex at x=150.
    const left = 44;
    const right = 150;
    const centerY = 40;
    const halfSpan = 28;
    for (var x = left; x <= right; x++) {
      final ratio = (right - x) / (right - left);
      final span = (ratio * halfSpan).round();
      for (var y = centerY - span; y <= centerY + span; y++) {
        if (y >= 0 && y < canvasHeight) {
          pixels[y * canvasWidth + x] = _white;
        }
      }
    }
    // Asymmetric digits, large enough to read at a glance.
    _paintText(pixels, '2345', 2, 96, 44, _white);
    return CalibrationImage(
      label: 'probe-11-mirror-orientation',
      bitmap: G2Bitmap.build4Bit(
        width: canvasWidth,
        height: canvasHeight,
        grayscale: pixels,
      ),
    );
  }

  static Uint8List _tile(int index) {
    const width = 144;
    const height = 72;
    final pixels = List<int>.filled(width * height, _white);
    _drawText(pixels, '$index', 3, 4);
    return G2Bitmap.build4Bit(width: width, height: height, grayscale: pixels);
  }

  // --- Design probes (GOLDEN_STANDARD_PROPOSAL.md §6) ------------------------

  /// Levels a firmware-text glyph is compared against (P12): the sun-legible
  /// bands plus the rule level.
  static const List<int> textLevelSwatchLevels = <int>[15, 11, 8, 6, 4];

  /// P12: raster text rows at [textLevelSwatchLevels], each a word in the
  /// 8x8 face at 2x plus a solid bar. The page puts firmware text beside
  /// it; the wearer names the row whose brightness matches the text.
  static CalibrationImage textLevelSwatches() {
    final canvas = HudCanvas(width: canvasWidth, height: canvasHeight);
    for (var i = 0; i < textLevelSwatchLevels.length; i++) {
      final level = textLevelSwatchLevels[i];
      final y = 6 + i * 28;
      canvas.text('L$level Text', 8, y, level, scale: 2);
      canvas.fillRect(200, y + 2, 72, 12, level);
    }
    return CalibrationImage(
      label: 'probe-12-text-level',
      bitmap: _bitmapFromLevels(canvas.levels, canvasWidth, canvasHeight),
    );
  }

  /// P13: punctuation and symbol candidates for the firmware-text allowlist.
  /// Every glyph carries its 1-based index (the P7 convention) so the wearer
  /// can report exactly which ones are missing.
  static const List<String> punctuationProbeLines = <String>[
    'p1 1. 2, 3: 4; 5? 6! 7%',
    "p2 1- 2/ 3( 4) 5' 6\" 7+",
    'p3 1@ 2# 3& 4* 5= 6_ 7~',
    'p4 1● 2○ 3▶ 4▷ 5✓ 6… 7×',
    'p5 1– 2— 3° 4± 5€ 6\$ 7·',
  ];

  /// A 288x144 frame with [lines] in the 8x8 face at 2x, for probes whose
  /// result is "did this image render and does it say what it should".
  static CalibrationImage labeledStamp(String label, List<String> lines) {
    final canvas = HudCanvas(width: canvasWidth, height: canvasHeight);
    canvas.strokeRect(0, 0, canvasWidth, canvasHeight, 11, thickness: 2);
    for (var i = 0; i < lines.length; i++) {
      canvas.text(lines[i], 12, 14 + i * 26, 15, scale: 2);
    }
    return CalibrationImage(
      label: label,
      bitmap: _bitmapFromLevels(canvas.levels, canvasWidth, canvasHeight),
    );
  }

  /// C2 probe P23 tile size: a 2×2 grid of these fills the body below a
  /// 32 px header text container.
  static const int multiContainerTileWidth = 288;
  static const int multiContainerTileHeight = 128;

  /// C2 probe P23: one image-container tile with a bordered frame and a big
  /// [index], so the wearer can name which containers are standing. The
  /// [updated] variant inverts the frame and adds `NEW`, to show that only
  /// that one container changed.
  static CalibrationImage multiContainerTile(int index, {bool updated = false}) {
    const w = multiContainerTileWidth;
    const h = multiContainerTileHeight;
    final canvas = HudCanvas(width: w, height: h);
    if (updated) {
      canvas.fillRect(0, 0, w, h, 6);
    }
    canvas.strokeRect(4, 4, w - 8, h - 8, 15, thickness: 3);
    canvas.text('$index', 24, 24, 15, scale: 8);
    canvas.text(updated ? 'TILE $index NEW' : 'TILE $index', 110, 52, 15,
        scale: 2);
    return CalibrationImage(
      label: 'p23-tile-$index${updated ? '-new' : ''}',
      bitmap: _bitmapFromLevels(canvas.levels, w, h),
    );
  }

  /// C2 soak probe P25: a bordered tile stamped with update number [n], so
  /// every update is new content and the wearer can see it advance.
  static Uint8List soakTile(int n, {int width = 288, int height = 96}) {
    final canvas = HudCanvas(width: width, height: height);
    canvas.strokeRect(2, 2, width - 4, height - 4, 11, thickness: 2);
    canvas.text('P25', 12, 12, 11, scale: 2);
    canvas.text('$n', 12, 36, 15, scale: 6);
    return _bitmapFromLevels(canvas.levels, width, height);
  }

  /// P20: the two pre-rendered legibility pages (modern sans vs the 8x8 face,
  /// duotone icons, lit strokes, textures, focus indicators).
  static List<CalibrationImage> designLegibilityPages() => <CalibrationImage>[
    CalibrationImage(
      label: 'probe-20-type',
      bitmap: _bitmapFromPacked(designProbeTypePage),
    ),
    CalibrationImage(
      label: 'probe-20-icons',
      bitmap: _bitmapFromPacked(designProbeIconPage),
    ),
  ];

  /// P21: icon contrast pairs and the round-2 gesture glyphs.
  static CalibrationImage designContrastPage() => CalibrationImage(
    label: 'probe-21-contrast',
    bitmap: _bitmapFromPacked(designProbeContrastPage),
  );

  static Uint8List _bitmapFromPacked(String base64Levels) {
    final packed = base64Decode(base64Levels);
    final levels = Uint8List(packed.length * 2);
    for (var i = 0; i < packed.length; i++) {
      levels[2 * i] = packed[i] >> 4;
      levels[2 * i + 1] = packed[i] & 0x0f;
    }
    return _bitmapFromLevels(levels, canvasWidth, canvasHeight);
  }

  static Uint8List _bitmapFromLevels(List<int> levels, int width, int height) =>
      G2Bitmap.build4Bit(
        width: width,
        height: height,
        grayscale: <int>[for (final level in levels) level * 17],
      );

  /// LVGL `lv_rle` encoding with a 1-byte block: a control byte with the
  /// high bit set copies `ctrl & 0x7f` literal bytes; otherwise the next
  /// byte repeats `ctrl` times. Candidate for P14 `compressMode` 1.
  static Uint8List lvglRleEncode(Uint8List input) {
    final out = BytesBuilder(copy: false);
    var i = 0;
    while (i < input.length) {
      var run = 1;
      while (i + run < input.length &&
          input[i + run] == input[i] &&
          run < 127) {
        run += 1;
      }
      if (run >= 3) {
        out.add(<int>[run, input[i]]);
        i += run;
        continue;
      }
      final start = i;
      while (i < input.length && i - start < 127) {
        var ahead = 1;
        while (i + ahead < input.length &&
            input[i + ahead] == input[i] &&
            ahead < 3) {
          ahead += 1;
        }
        if (ahead >= 3) {
          break;
        }
        i += 1;
      }
      out.addByte(0x80 | (i - start));
      out.add(Uint8List.sublistView(input, start, i));
    }
    return out.takeBytes();
  }

  /// LZ4 block encoding as the firmware accepts it with `compressMode` 2
  /// (P14). Delegates to the production encoder.
  static Uint8List lz4BlockEncode(Uint8List input) => g2Lz4BlockEncode(input);
}
