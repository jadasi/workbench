/// Rasterizes the Tier 2 `image` component for G2 image containers (design
/// system §5.2 and §2.3, Phase C2).
///
/// The agent supplies encoded PNG or JPEG bytes that `HudImageSource` already
/// bounded at parse time. This module is the only place they are decoded. It
/// runs inside the page planner's raster isolate, never on the UI isolate.
///
/// Pipeline, all integer or fixed-order arithmetic so the same bytes and box
/// always give the same pixels (a sender can skip an unchanged image):
///
/// 1. Decode with the explicit PNG or JPEG decoder (first frame only).
/// 2. Convert to 8-bit luminance, with alpha composited onto black (black is
///    transparent on the waveguide display).
/// 3. Fit into the box: `contain` letterboxes with black, `cover`
///    center-crops. Shrinking averages the covered source pixels; enlarging
///    interpolates bilinearly.
/// 4. Quantize to 16 levels with Floyd–Steinberg error diffusion. The design
///    system allows dithering only here, for `image`; figures never dither.
///
/// Output is 4-bit intensity levels (0–15), one byte per pixel, exactly like
/// `rasterizeHudFigure`, so `buildG2PlanBitmaps` paints both the same way.
/// A picture that cannot be decoded is never blank: its alt text is drawn
/// instead, so the wearer still learns what the page meant to show.
///
/// Pure Dart (`package:image` for decoding only), no Flutter imports.
library;

import 'dart:math' as math;
import 'dart:typed_data';

import 'package:image/image.dart' as img;

import 'hud_image_source.dart';
import 'hud_tokens.dart';
import 'page_layout.dart';
import 'preview/hud_canvas.dart';
import 'preview/hud_type.dart';

/// Size a [srcWidth]×[srcHeight] picture occupies in a [boxWidth]×[boxHeight]
/// box. `cover` always fills the box. `contain` scales to fit and keeps the
/// aspect ratio, so one side is the box's and the other may be smaller.
///
/// The planner uses the same function to size an image container to its
/// picture, so the raster step and the container agree exactly.
({int width, int height}) fitHudImageSize({
  required int srcWidth,
  required int srcHeight,
  required int boxWidth,
  required int boxHeight,
  required HudImageFit fit,
}) {
  if (fit == HudImageFit.cover) {
    return (width: boxWidth, height: boxHeight);
  }
  final scale = math.min(boxWidth / srcWidth, boxHeight / srcHeight);
  final width = (srcWidth * scale).round().clamp(1, boxWidth);
  final height = (srcHeight * scale).round().clamp(1, boxHeight);
  return (width: width, height: height);
}

/// Paints [image] into a [width]×[height] box and returns its intensity
/// levels (row-major, one byte per pixel, 0–15).
///
/// Never returns null: when the bytes cannot be decoded the result shows
/// [alt] as a label instead.
Uint8List rasterizeHudImage({
  required LayoutImageData image,
  required String alt,
  required int width,
  required int height,
}) {
  final luma = _decodeLuminance(image.source);
  if (luma == null) {
    return _altRaster(alt, width, height);
  }
  final source = image.source;
  final levels = Uint8List(width * height);
  if (image.fit == HudImageFit.cover) {
    // Crop the source to the box's aspect ratio around its center.
    final scale = math.max(width / source.width, height / source.height);
    final cropWidth = width / scale;
    final cropHeight = height / scale;
    final plane = _resample(
      luma,
      source.width,
      source.height,
      (source.width - cropWidth) / 2,
      (source.height - cropHeight) / 2,
      cropWidth,
      cropHeight,
      width,
      height,
    );
    _dither(plane, width, height, levels, width, 0, 0);
  } else {
    final fitted = fitHudImageSize(
      srcWidth: source.width,
      srcHeight: source.height,
      boxWidth: width,
      boxHeight: height,
      fit: HudImageFit.contain,
    );
    final plane = _resample(
      luma,
      source.width,
      source.height,
      0,
      0,
      source.width.toDouble(),
      source.height.toDouble(),
      fitted.width,
      fitted.height,
    );
    _dither(
      plane,
      fitted.width,
      fitted.height,
      levels,
      width,
      (width - fitted.width) ~/ 2,
      (height - fitted.height) ~/ 2,
    );
  }
  return levels;
}

// --- decode ----------------------------------------------------------------------

/// 8-bit luminance of [source], row-major at its declared size, or null when
/// the bytes do not decode to exactly that size.
Uint8List? _decodeLuminance(HudImageSource source) {
  try {
    final decoded = switch (source.format) {
      HudImageFormat.png => img.PngDecoder().decode(source.bytes, frame: 0),
      HudImageFormat.jpeg => img.JpegDecoder().decode(source.bytes),
    };
    if (decoded == null ||
        decoded.width != source.width ||
        decoded.height != source.height) {
      return null;
    }
    final rgba = decoded
        .convert(format: img.Format.uint8, numChannels: 4)
        .getBytes(order: img.ChannelOrder.rgba);
    final count = source.width * source.height;
    if (rgba.length < count * 4) {
      return null;
    }
    final luma = Uint8List(count);
    for (var i = 0, p = 0; i < count; i++, p += 4) {
      // Rec. 601 weights in integers, then alpha over black.
      final y = (299 * rgba[p] + 587 * rgba[p + 1] + 114 * rgba[p + 2]) ~/ 1000;
      luma[i] = (y * rgba[p + 3] + 127) ~/ 255;
    }
    return luma;
  } on Object {
    // A corrupt body behind a valid header, or a decoder limit.
    return null;
  }
}

/// The alt text as a label, top left, for a picture that failed to decode.
Uint8List _altRaster(String alt, int width, int height) {
  final canvas = HudCanvas(width: width, height: height);
  var text = alt.trim();
  // Trim to the box: the label atlas has no wrapping.
  while (text.length > 1 &&
      measureType(HudFace.label, text, tracking: 1.2, caps: true) > width - 8) {
    text = text.substring(0, text.length - 1);
  }
  canvas.label(text, 4, 14, level: HudTokens.intensitySecondary);
  return canvas.levels;
}

// --- resample --------------------------------------------------------------------

/// Source taps for every destination index along one axis.
final class _Taps {
  _Taps(this.starts, this.weights);

  final List<int> starts;
  final List<Float64List> weights;
}

/// Taps mapping [dst] samples onto the source span `[origin, origin + span)`
/// of a [srcSize]-sample axis. A span larger than the destination averages
/// every covered source sample (area weights); a smaller one interpolates
/// linearly between the two nearest.
_Taps _taps(double origin, double span, int dst, int srcSize) {
  final scale = span / dst;
  final starts = List<int>.filled(dst, 0);
  final weights = List<Float64List>.filled(dst, Float64List(0));
  for (var i = 0; i < dst; i++) {
    if (scale > 1) {
      final a = math.max(0.0, origin + i * scale);
      final b = math.min(srcSize.toDouble(), origin + (i + 1) * scale);
      final first = a.floor().clamp(0, srcSize - 1);
      final last = (b.ceil() - 1).clamp(first, srcSize - 1);
      final w = Float64List(last - first + 1);
      var total = 0.0;
      for (var j = first; j <= last; j++) {
        final overlap = math.min(b, j + 1.0) - math.max(a, j.toDouble());
        w[j - first] = overlap > 0 ? overlap : 0;
        total += w[j - first];
      }
      if (total <= 0) {
        w[0] = 1;
        total = 1;
      }
      for (var k = 0; k < w.length; k++) {
        w[k] /= total;
      }
      starts[i] = first;
      weights[i] = w;
    } else {
      final center = origin + (i + 0.5) * scale - 0.5;
      final j0 = center.floor();
      final f = center - j0;
      final a = j0.clamp(0, srcSize - 1);
      final c = (j0 + 1).clamp(0, srcSize - 1);
      if (a == c) {
        starts[i] = a;
        weights[i] = Float64List.fromList(<double>[1]);
      } else {
        starts[i] = a;
        weights[i] = Float64List.fromList(<double>[1 - f, f]);
      }
    }
  }
  return _Taps(starts, weights);
}

/// Resamples the source region `[cx, cx + cw) × [cy, cy + ch)` of [luma] to a
/// [dw]×[dh] plane of 0–255 values. Horizontal pass first, then vertical.
Float64List _resample(
  Uint8List luma,
  int sw,
  int sh,
  double cx,
  double cy,
  double cw,
  double ch,
  int dw,
  int dh,
) {
  final xs = _taps(cx, cw, dw, sw);
  final ys = _taps(cy, ch, dh, sh);
  // Only the source rows the vertical taps touch need a horizontal pass.
  var rowLo = sh;
  var rowHi = -1;
  for (var y = 0; y < dh; y++) {
    rowLo = math.min(rowLo, ys.starts[y]);
    rowHi = math.max(rowHi, ys.starts[y] + ys.weights[y].length - 1);
  }
  final rows = rowHi - rowLo + 1;
  final horizontal = Float64List(rows * dw);
  for (var r = 0; r < rows; r++) {
    final base = (rowLo + r) * sw;
    for (var x = 0; x < dw; x++) {
      final w = xs.weights[x];
      final start = base + xs.starts[x];
      var sum = 0.0;
      for (var k = 0; k < w.length; k++) {
        sum += luma[start + k] * w[k];
      }
      horizontal[r * dw + x] = sum;
    }
  }
  final out = Float64List(dw * dh);
  for (var y = 0; y < dh; y++) {
    final w = ys.weights[y];
    final first = ys.starts[y] - rowLo;
    for (var x = 0; x < dw; x++) {
      var sum = 0.0;
      for (var k = 0; k < w.length; k++) {
        sum += horizontal[(first + k) * dw + x] * w[k];
      }
      out[y * dw + x] = sum;
    }
  }
  return out;
}

// --- dither ----------------------------------------------------------------------

/// Floyd–Steinberg quantization of the [pw]×[ph] 0–255 [plane] to 16 levels
/// (each level is a multiple of 17), written into [out] (row stride
/// [stride]) at ([ox], [oy]). Left to right, integer error terms: the same
/// plane always dithers to the same levels, and error never leaves the
/// plane, so a letterbox stays pure black.
void _dither(
  Float64List plane,
  int pw,
  int ph,
  Uint8List out,
  int stride,
  int ox,
  int oy,
) {
  // Error buffers hold sixteenths of a gray level, padded one cell each side.
  var current = Int32List(pw + 2);
  var next = Int32List(pw + 2);
  for (var y = 0; y < ph; y++) {
    for (var x = 0; x < pw; x++) {
      final base = plane[y * pw + x].round();
      final value = (base + ((current[x + 1] + 8) >> 4)).clamp(0, 255);
      final level = ((value + 8) ~/ 17).clamp(0, 15);
      final error = value - level * 17;
      out[(oy + y) * stride + ox + x] = level;
      current[x + 2] += error * 7;
      next[x] += error * 3;
      next[x + 1] += error * 5;
      next[x + 2] += error;
    }
    final swap = current;
    current = next;
    next = swap;
    next.fillRange(0, next.length, 0);
  }
}
