/// Direction B type and icons on a [HudCanvas]: Inter faces and Phosphor
/// duotone icons from the generated 4-bit atlas (`hud_atlas.dart`).
///
/// Coverage (0..15) scales the requested level, so an anti-aliased edge
/// lands on the panel's own 16 levels. Pixels combine by maximum: drawing
/// never darkens what is already lit.
///
/// Pure Dart, no Flutter imports.
library;

import 'dart:convert';
import 'dart:typed_data';

import '../hud_tokens.dart';
import 'hud_atlas.dart';
import 'hud_canvas.dart';

/// The direction B type roles.
enum HudFace {
  /// Inter Regular 20 px: the firmware font's measured metrics. Used to
  /// preview firmware text and nowhere else.
  body(atlasFaceBody),

  /// Inter SemiBold 11 px, tracked caps: raster labels.
  label(atlasFaceLabel),

  /// Inter SemiBold 15 px: compact raster values in chrome (countdowns).
  status(atlasFaceStatus),

  /// Inter Regular 24 px: raster values.
  value(atlasFaceValue),

  /// Inter Display Light 64 px: hero numerals.
  hero(atlasFaceHero);

  const HudFace(this.atlas);

  final AtlasFace atlas;
}

final Map<String, Uint8List> _decoded = <String, Uint8List>{};

Uint8List _levels(String data, int count) => _decoded.putIfAbsent(data, () {
  final packed = base64Decode(data);
  final out = Uint8List(count);
  for (var i = 0; i < count; i++) {
    final byte = packed[i >> 1];
    out[i] = i.isEven ? byte >> 4 : byte & 0x0f;
  }
  return out;
});

String _transform(String text, {required bool caps}) =>
    caps ? text.toUpperCase() : text;

/// Width of [text] in [face], in pixels.
int measureType(
  HudFace face,
  String text, {
  double tracking = 0,
  bool caps = false,
}) {
  final atlas = face.atlas;
  final value = _transform(text, caps: caps);
  var pen16 = 0;
  String? previous;
  for (final rune in value.runes) {
    final ch = String.fromCharCode(rune);
    final glyph = atlas.glyphs[ch] ?? atlas.glyphs[' ']!;
    if (previous != null) {
      pen16 += atlas.kerning['$previous$ch'] ?? 0;
      pen16 += (tracking * 16).round();
    }
    pen16 += glyph.advance16;
    previous = ch;
  }
  return (pen16 + 8) >> 4;
}

/// HUD drawing in direction B.
extension HudType on HudCanvas {
  /// Draws [text] with its baseline at [baseline]; returns the advance.
  int type(
    HudFace face,
    String text,
    int x,
    int baseline,
    int level, {
    double tracking = 0,
    bool caps = false,
  }) {
    final atlas = face.atlas;
    final value = _transform(text, caps: caps);
    var pen16 = x * 16;
    String? previous;
    for (final rune in value.runes) {
      final ch = String.fromCharCode(rune);
      final glyph = atlas.glyphs[ch] ?? atlas.glyphs[' ']!;
      if (previous != null) {
        pen16 += atlas.kerning['$previous$ch'] ?? 0;
        pen16 += (tracking * 16).round();
      }
      if (glyph.width > 0) {
        _blend(
          _levels(glyph.data, glyph.width * glyph.height),
          glyph.width,
          glyph.height,
          ((pen16 + 8) >> 4) + glyph.left,
          baseline + glyph.top,
          level,
        );
      }
      pen16 += glyph.advance16;
      previous = ch;
    }
    return ((pen16 + 8) >> 4) - x;
  }

  /// Raster label: 11 px semibold tracked caps.
  int label(
    String text,
    int x,
    int baseline, {
    int level = HudTokens.intensitySecondary,
  }) =>
      type(HudFace.label, text, x, baseline, level, tracking: 1.2, caps: true);

  /// Draws icon [name] (Phosphor duotone or `gesture-*`) at [size] with its
  /// top-left at ([x],[y]): body layer at [body], meaning layer at [ink].
  void icon(
    String name,
    int x,
    int y, {
    int size = 20,
    int ink = HudIconTone.ink,
    int body = HudIconTone.body,
  }) {
    final icon = atlasIcons['$name@$size'];
    if (icon == null) {
      throw ArgumentError.value('$name@$size', 'icon', 'Not in the atlas.');
    }
    final count = size * size;
    _blend(_levels(icon.body, count), size, size, x, y, body);
    _blend(_levels(icon.ink, count), size, size, x, y, ink);
  }

  void _blend(
    Uint8List coverage,
    int width,
    int height,
    int x,
    int y,
    int level,
  ) {
    for (var row = 0; row < height; row++) {
      for (var column = 0; column < width; column++) {
        final c = coverage[row * width + column];
        if (c == 0) {
          continue;
        }
        final px = x + column;
        final py = y + row;
        if (px < 0 || py < 0 || px >= this.width || py >= this.height) {
          continue;
        }
        final v = (c * level + 7) ~/ 15;
        if (v > levelAt(px, py)) {
          setPixel(px, py, v);
        }
      }
    }
  }
}

/// Icon tones (P21 column D, owner-chosen 2026-12-18): meaning ink at the
/// top of the ladder over a near-dark body.
abstract final class HudIconTone {
  const HudIconTone._();

  static const int ink = HudTokens.intensityFocus;
  static const int body = HudTokens.intensityGhost;
}
