/// Shared raster marks for the G2 HUD: the anti-aliased disc and the
/// sparkline. The reference gallery (`scene_gallery.dart`) and the glasses
/// figure rasterizer (`hud_figure_raster.dart`) both paint with these, so
/// the phone preview and the glasses cannot drift apart.
///
/// Pure Dart, no Flutter imports.
library;

import '../hud_tokens.dart';
import 'hud_canvas.dart';

/// An anti-aliased filled disc (cursor dots, state dots, page dots).
void hudDisc(HudCanvas c, double cx, double cy, double r, int level) {
  for (var y = (cy - r - 1).floor(); y <= (cy + r + 1).ceil(); y++) {
    for (var x = (cx - r - 1).floor(); x <= (cx + r + 1).ceil(); x++) {
      final dx = x + 0.5 - cx;
      final dy = y + 0.5 - cy;
      final d = (dx * dx + dy * dy);
      final coverage = (r + 0.5 - _hudSqrt(d)).clamp(0.0, 1.0);
      final v = (coverage * level).round();
      if (v > 0 &&
          x >= 0 &&
          y >= 0 &&
          x < c.width &&
          y < c.height &&
          v > c.levelAt(x, y)) {
        c.setPixel(x, y, v);
      }
    }
  }
}

double _hudSqrt(double v) {
  if (v <= 0) {
    return 0;
  }
  var x = v;
  for (var i = 0; i < 12; i++) {
    x = 0.5 * (x + v / x);
  }
  return x;
}

/// Sparkline: 2 px data line with an end marker and a dotted ghost baseline.
void hudSpark(
  HudCanvas c,
  List<double> series,
  PixelRect r, {
  int level = HudTokens.intensityPrimary,
  bool baseline = true,
  int dash = 0,
}) {
  var lo = series.reduce((a, b) => a < b ? a : b);
  var hi = series.reduce((a, b) => a > b ? a : b);
  if (hi == lo) {
    hi += 1;
    lo -= 1;
  }
  if (baseline) {
    c.dashedHLine(
      r.x,
      r.bottom - HudTokens.textureDotMinPx,
      r.width,
      HudTokens.intensityGhost,
      dash: HudTokens.textureDotMinPx,
      gap: 4,
      thickness: HudTokens.textureDotMinPx,
    );
  }
  int px(int i) => r.x + (i * (r.width - 3)) ~/ (series.length - 1);
  int py(double v) => r.y + ((hi - v) / (hi - lo) * (r.height - 6)).round();
  for (var i = 0; i < series.length - 1; i++) {
    final x0 = px(i);
    final x1 = px(i + 1);
    final y0 = py(series[i]);
    final y1 = py(series[i + 1]);
    final steps = (x1 - x0).abs() > (y1 - y0).abs()
        ? (x1 - x0).abs()
        : (y1 - y0).abs();
    for (var s = 0; s <= steps; s++) {
      final x = x0 + (steps == 0 ? 0 : (s * (x1 - x0)) ~/ steps);
      if (dash > 0 && (x ~/ dash).isOdd) {
        continue;
      }
      final y = y0 + (steps == 0 ? 0 : (s * (y1 - y0)) ~/ steps);
      c.fillRect(x, y, HudTokens.dataLineMinPx, HudTokens.dataLineMinPx, level);
    }
  }
  hudDisc(c, px(series.length - 1) + 1.0, py(series.last) + 1.0, 3, level);
}
