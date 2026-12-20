/// Rasterizes Tier 2 figures (`stat`, `spark`, `line`, `bar`, and the D8
/// `gauge`, `timeline`, `daystrip`, `qr`) for G2 image containers (design
/// system §5.2, Phases C2 and D8).
///
/// The agent supplies data and a figure kind; the phone paints it in house
/// style with the same marks, type atlas, and tokens as the reference
/// gallery (`preview/hud_marks.dart`, `preview/hud_type.dart`), so the phone
/// preview and the glasses cannot drift apart. Every figure keeps its text
/// fallback in the compiled layout; this module only produces the raster.
///
/// Output is 4-bit intensity levels (0–15) for one image container whose
/// top-left is the canvas origin. Painting never leaves the canvas.
/// Deterministic: the same element and size always give the same pixels, so
/// a sender can skip re-sending an unchanged figure.
///
/// Pure Dart, no Flutter imports.
library;

import 'dart:typed_data';

import 'hud_figure_catalog_raster.dart';
import 'hud_tokens.dart';
import 'page_layout.dart';
import 'preview/hud_canvas.dart';
import 'preview/hud_marks.dart';
import 'preview/hud_type.dart';

const int _primary = HudTokens.intensityPrimary;
const int _secondary = HudTokens.intensitySecondary;
const int _rule = HudTokens.intensityRule;
const int _ghost = HudTokens.intensityGhost;
const int _dot = HudTokens.textureDotMinPx;

/// True when [kind] is a figure this module rasterizes.
bool isRasterFigureKind(LayoutElementKind kind) => switch (kind) {
  LayoutElementKind.stat ||
  LayoutElementKind.spark ||
  LayoutElementKind.line ||
  LayoutElementKind.bar ||
  LayoutElementKind.gauge ||
  LayoutElementKind.timeline ||
  LayoutElementKind.daystrip ||
  LayoutElementKind.qr => true,
  _ => false,
};

/// Paints [figure] as [kind] into a fresh [width]×[height] canvas and
/// returns its intensity levels (row-major, one byte per pixel, 0–15).
///
/// Returns null when [kind] is not a raster figure or the data cannot be
/// drawn (for example a spark with fewer than two points); the caller then
/// keeps the element's text fallback.
Uint8List? rasterizeHudFigure({
  required LayoutElementKind kind,
  required LayoutFigureData figure,
  required int width,
  required int height,
}) {
  if (width < 20 || height < 20) {
    return null;
  }
  final canvas = HudCanvas(width: width, height: height);
  final area = PixelRect(0, 0, width, height);
  final painted = switch (kind) {
    LayoutElementKind.stat => _paintStat(canvas, area, figure),
    LayoutElementKind.spark => _paintSpark(canvas, area, figure),
    LayoutElementKind.line => _paintLine(canvas, area, figure),
    LayoutElementKind.bar => _paintBar(canvas, area, figure),
    LayoutElementKind.gauge => paintGauge(canvas, area, figure),
    LayoutElementKind.timeline => paintTimeline(canvas, area, figure),
    LayoutElementKind.daystrip => paintDaystrip(canvas, area, figure),
    LayoutElementKind.qr => paintQr(canvas, area, figure),
    _ => false,
  };
  return painted ? canvas.levels : null;
}

// --- stat ------------------------------------------------------------------------

bool _paintStat(HudCanvas c, PixelRect r, LayoutFigureData f) {
  final value = f.value;
  if (value == null || value.isEmpty) {
    return false;
  }
  final label = f.label;
  var top = r.y;
  if (label != null && label.isNotEmpty) {
    c.label(label, r.x, top + 12);
    top += 16;
  }
  final baseline = top + 26;
  var x = r.x + c.type(HudFace.value, value, r.x, baseline, _primary);
  final unit = f.unit;
  if (unit != null && unit.isNotEmpty) {
    x += 6;
    x += c.label(unit, x, baseline - 1);
  }
  final delta = f.delta;
  if (delta != null && delta.isNotEmpty) {
    x += 12;
    final trendIcon = delta.startsWith('-') || delta.startsWith('−')
        ? 'trend-down'
        : delta.startsWith('+')
        ? 'trend-up'
        : null;
    if (trendIcon != null && x + 20 <= r.right) {
      c.icon(trendIcon, x, baseline - 18);
      x += 24;
    }
    c.label(delta, x, baseline - 2);
  }
  final trend = f.trend;
  final sparkTop = baseline + 10;
  if (trend.length >= 2 && r.bottom - sparkTop >= 24) {
    hudSpark(
      c,
      trend,
      PixelRect(r.x, sparkTop, r.width - 8, r.bottom - sparkTop - 2),
    );
  }
  return true;
}

// --- spark -----------------------------------------------------------------------

bool _paintSpark(HudCanvas c, PixelRect r, LayoutFigureData f) {
  final points = f.series.isEmpty ? f.trend : f.series.first.points;
  if (points.length < 2) {
    return false;
  }
  var top = r.y;
  final label = f.label;
  if (label != null && label.isNotEmpty) {
    c.label(label, r.x, top + 12);
    top += 18;
  }
  if (r.bottom - top < 16) {
    return false;
  }
  hudSpark(c, points, PixelRect(r.x, top, r.width - 8, r.bottom - top - 2));
  return true;
}

// --- line ------------------------------------------------------------------------

/// Up to three series separated by intensity and dash, never colour
/// (design system §5.2): solid primary, dashed secondary, dotted rule.
const List<(int level, int dash)> _seriesStyles = <(int, int)>[
  (_primary, 0),
  (_secondary, 6),
  (_rule + 3, 3),
];

bool _paintLine(HudCanvas c, PixelRect r, LayoutFigureData f) {
  final series = <List<double>>[
    for (final s in f.series)
      if (s.points.length >= 2) s.points,
  ].take(_seriesStyles.length).toList(growable: false);
  if (series.isEmpty) {
    return false;
  }
  var lo = double.infinity;
  var hi = double.negativeInfinity;
  for (final points in series) {
    for (final v in points) {
      if (v < lo) lo = v;
      if (v > hi) hi = v;
    }
  }
  if (hi == lo) {
    hi += 1;
    lo -= 1;
  }
  final hasAxis = f.xLabel != null && f.xLabel!.isNotEmpty;
  final plot = PixelRect(
    r.x,
    r.y + 6,
    r.width - 8,
    r.height - 6 - (hasAxis ? 18 : 4),
  );
  if (plot.height < 16) {
    return false;
  }
  // Ghost grid at the top, middle, and a rule baseline.
  for (final step in const <int>[0, 2, 4]) {
    final y = plot.y + (step * (plot.height - 1)) ~/ 4;
    if (step == 4) {
      c.hLine(plot.x, y, plot.width, _rule);
    } else {
      c.dashedHLine(
        plot.x,
        y,
        plot.width,
        _ghost,
        dash: _dot,
        gap: 6,
        thickness: _dot,
      );
    }
  }
  // Each series maps onto the shared range: hudSpark scales to its own
  // min/max, so give each series a sub-rect matching its share of the range.
  for (var i = series.length - 1; i >= 0; i--) {
    final points = series[i];
    var sLo = points.reduce((a, b) => a < b ? a : b);
    var sHi = points.reduce((a, b) => a > b ? a : b);
    if (sHi == sLo) {
      sHi += (hi - lo) * 0.01;
    }
    final usable = plot.height - 6;
    final topY = plot.y + ((hi - sHi) / (hi - lo) * usable).round();
    final bottomY = plot.y + ((hi - sLo) / (hi - lo) * usable).round() + 6;
    final (level, dash) = _seriesStyles[i];
    hudSpark(
      c,
      points,
      PixelRect(plot.x, topY, plot.width, (bottomY - topY).clamp(7, plot.height)),
      level: level,
      baseline: false,
      dash: dash,
    );
  }
  if (hasAxis) {
    c.label(f.xLabel!, plot.x, r.bottom - 4, level: _rule + 2);
  }
  final yLabel = f.yLabel;
  if (yLabel != null && yLabel.isNotEmpty) {
    final w = measureType(HudFace.label, yLabel, tracking: 1.2, caps: true);
    c.label(yLabel, plot.right - w, r.bottom - 4, level: _rule + 2);
  }
  return true;
}

// --- bar -------------------------------------------------------------------------

bool _paintBar(HudCanvas c, PixelRect r, LayoutFigureData f) {
  final bars = f.bars;
  if (bars.isEmpty) {
    return false;
  }
  var max = 0.0;
  for (final bar in bars) {
    if (bar.value > max) max = bar.value;
  }
  if (max <= 0) {
    max = 1;
  }
  return f.orientation == LayoutBarOrientation.vertical
      ? _paintColumns(c, r, bars, max)
      : _paintRows(c, r, bars, max);
}

/// Horizontal bars, one per row: label, dashed ghost track, filled bar
/// (the largest at primary, the rest secondary), value at the end.
bool _paintRows(
  HudCanvas c,
  PixelRect r,
  List<LayoutFigureBar> bars,
  double max,
) {
  final rowHeight = r.height ~/ bars.length;
  if (rowHeight < 12) {
    return false;
  }
  var labelWidth = 0;
  for (final bar in bars) {
    final w = measureType(HudFace.label, bar.label, tracking: 1.2, caps: true);
    if (w > labelWidth) labelWidth = w;
  }
  labelWidth = labelWidth.clamp(0, r.width ~/ 3);
  const valueWidth = 44;
  final trackX = r.x + labelWidth + 8;
  final track = r.width - labelWidth - 8 - valueWidth;
  if (track < 24) {
    return false;
  }
  for (var i = 0; i < bars.length; i++) {
    final bar = bars[i];
    final level = bar.value == max ? _primary : _secondary;
    final mid = r.y + i * rowHeight + rowHeight ~/ 2;
    c.label(bar.label, r.x, mid + 4, level: _secondary);
    c.dashedHLine(
      trackX,
      mid - 1,
      track,
      _ghost,
      dash: _dot,
      gap: 4,
      thickness: _dot,
    );
    final length = ((bar.value.clamp(0, max) / max) * track).round();
    c.fillRect(trackX, mid - 3, length, 6, level);
    c.label(_formatValue(bar.value), trackX + track + 8, mid + 4, level: level);
  }
  return true;
}

/// Vertical bars: columns on a rule baseline with the label below.
bool _paintColumns(
  HudCanvas c,
  PixelRect r,
  List<LayoutFigureBar> bars,
  double max,
) {
  final slot = r.width ~/ bars.length;
  if (slot < 12) {
    return false;
  }
  const labelBand = 16;
  const valueBand = 14;
  final baseY = r.bottom - labelBand;
  final usable = baseY - r.y - valueBand;
  if (usable < 12) {
    return false;
  }
  c.hLine(r.x, baseY, r.width, _rule);
  final barWidth = (slot * 0.5).round().clamp(4, 24);
  for (var i = 0; i < bars.length; i++) {
    final bar = bars[i];
    final level = bar.value == max ? _primary : _secondary;
    final height = ((bar.value.clamp(0, max) / max) * usable).round();
    final x = r.x + i * slot + (slot - barWidth) ~/ 2;
    c.fillRect(x, baseY - height, barWidth, height, level);
    final value = _formatValue(bar.value);
    final vw = measureType(HudFace.label, value, tracking: 1.2, caps: true);
    c.label(value, x + (barWidth - vw) ~/ 2, baseY - height - 4, level: level);
    final lw = measureType(HudFace.label, bar.label, tracking: 1.2, caps: true);
    c.label(
      bar.label,
      r.x + i * slot + (slot - lw) ~/ 2,
      r.bottom - 3,
      level: _secondary,
    );
  }
  return true;
}

String _formatValue(double value) {
  if (value == value.roundToDouble()) {
    return value.toInt().toString();
  }
  return value.toStringAsFixed(1);
}
