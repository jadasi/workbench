/// Painters for the Phase D8 figures `gauge`, `timeline`, `daystrip`, and
/// `qr` (design system §5.2), called from `hud_figure_raster.dart`.
///
/// Same house style as the C2 figures: tokens only, 4-bit intensity levels
/// on a [HudCanvas], no dithering, outlines for emphasis, labels in the raster
/// label face. Each painter returns false when its data or the container is
/// too small to draw legibly; the caller then keeps the text fallback.
/// Painting never leaves the canvas (the canvas clips every pixel), and the
/// result depends only on the figure data and the size, so an unchanged
/// figure can skip a resend.
///
/// The `qr` figure is the one deliberate exception to "outline, don't fill":
/// a code needs solid modules on a lit field to scan, so it is drawn as a
/// primary-level field with unlit dark modules, never dithered, with modules
/// of at least 2 px.
///
/// Pure Dart, no Flutter imports.
library;

import 'hud_tokens.dart';
import 'page_layout.dart';
import 'preview/hud_canvas.dart';
import 'preview/hud_marks.dart';
import 'preview/hud_type.dart';
import 'qr_encoder.dart';

const int _focus = HudTokens.intensityFocus;
const int _primary = HudTokens.intensityPrimary;
const int _secondary = HudTokens.intensitySecondary;
const int _rule = HudTokens.intensityRule;
const int _dot = HudTokens.textureDotMinPx;

/// Smallest module size of a QR figure in pixels.
const int hudQrMinModulePx = 2;

/// Quiet-zone widths tried in order, in modules (the standard asks for 4).
const List<int> _quietZones = <int>[4, 2];

/// Runs [paint] clipped to [r], so a mark can never leave its container
/// even when a label is wider than a narrow figure.
bool _clipped(HudCanvas c, PixelRect r, bool Function() paint) {
  var painted = false;
  c.clipped(r, () => painted = paint());
  return painted;
}

int _levelFor(LayoutFigureEmphasis emphasis) => switch (emphasis) {
  LayoutFigureEmphasis.focus => _focus,
  LayoutFigureEmphasis.primary => _primary,
  LayoutFigureEmphasis.secondary => _secondary,
};

int _labelWidth(String text) =>
    measureType(HudFace.label, text, tracking: 1.2, caps: true);

/// [text] cut with `..` so it fits [maxWidth] px in the label face, or empty
/// when not even two characters fit.
String _fitLabel(String text, int maxWidth) {
  if (_labelWidth(text) <= maxWidth) {
    return text;
  }
  var cut = text.length;
  while (cut > 1) {
    cut -= 1;
    final candidate = '${text.substring(0, cut)}..';
    if (_labelWidth(candidate) <= maxWidth) {
      return candidate;
    }
  }
  return '';
}

String _number(double value) {
  if (value == value.roundToDouble()) {
    return value.toInt().toString();
  }
  return value.toStringAsFixed(1);
}

// --- gauge -------------------------------------------------------------------------

/// A value on a horizontal track: outlined track, filled to the value,
/// threshold ticks across it, the reading above, range ends below. The value
/// is clamped to the range; a reading at or past the top threshold shows a
/// warning mark, so the state never rides on brightness alone.
bool paintGauge(HudCanvas c, PixelRect r, LayoutFigureData f) =>
    _clipped(c, r, () => _paintGauge(c, r, f));

bool _paintGauge(HudCanvas c, PixelRect r, LayoutFigureData f) {
  final value = f.number;
  final min = f.min;
  final max = f.max;
  if (value == null || min == null || max == null || !(max > min)) {
    return false;
  }
  final trackWidth = r.width - 8;
  const trackHeight = 10;
  if (trackWidth < 24 || r.height < 20) {
    return false;
  }
  final reading = r.height >= 56;
  final trackTop = reading
      ? r.y + 36
      : r.y + (r.height - trackHeight) ~/ 2;
  final inner = trackWidth - 4;
  int xAt(double v) =>
      r.x + 2 + (((v - min) / (max - min)).clamp(0.0, 1.0) * inner).round();
  final fillEnd = xAt(value);

  if (reading) {
    final baseline = r.y + 24;
    var x = r.x + c.type(HudFace.value, _number(value), r.x, baseline, _primary);
    final unit = f.unit;
    if (unit != null && unit.isNotEmpty) {
      x += 6;
      x += c.label(unit, x, baseline - 1);
    }
    final thresholds = f.thresholds;
    if (thresholds.isNotEmpty && value >= thresholds.last && x + 28 <= r.right) {
      c.icon('warning', x + 8, r.y + 4);
    }
    final label = f.label;
    if (label != null && label.isNotEmpty) {
      final room = r.right - 8 - (x + 40) - 4;
      final fitted = _fitLabel(label, room);
      if (fitted.isNotEmpty) {
        c.label(fitted, r.right - 8 - _labelWidth(fitted), baseline - 1);
      }
    }
  }

  c.strokeRect(r.x, trackTop, trackWidth, trackHeight, _secondary);
  if (fillEnd > r.x + 2) {
    c.fillRect(r.x + 2, trackTop + 2, fillEnd - r.x - 2, trackHeight - 4, _primary);
  }
  for (final threshold in f.thresholds) {
    final x = xAt(threshold);
    // Outside the track the tick is a secondary mark; inside a filled part
    // it cuts a dark notch so it stays visible.
    c.fillRect(x, trackTop - 4, _dot, 4, _secondary);
    c.fillRect(x, trackTop + trackHeight, _dot, 4, _secondary);
    c.fillRect(
      x,
      trackTop + 2,
      _dot,
      trackHeight - 4,
      x < fillEnd ? 0 : _secondary,
    );
  }
  final endsTop = trackTop + trackHeight + 6;
  if (r.bottom - endsTop >= 11) {
    final low = _number(min);
    final high = _number(max);
    c.label(low, r.x, endsTop + 9, level: _rule + 2);
    c.label(high, r.x + trackWidth - _labelWidth(high), endsTop + 9, level: _rule + 2);
  }
  return true;
}

// --- timeline ------------------------------------------------------------------------

/// Events on an axis: a disc per event (size and level by emphasis), labels
/// alternating above and below, an optional dotted "now" line, and the
/// window's own end labels. A label that would collide with the previous one
/// on its side is dropped; the marker stays.
bool paintTimeline(HudCanvas c, PixelRect r, LayoutFigureData f) =>
    _clipped(c, r, () => _paintTimeline(c, r, f));

bool _paintTimeline(HudCanvas c, PixelRect r, LayoutFigureData f) {
  final start = f.windowStart;
  final end = f.windowEnd;
  if (start == null || end == null || !(end > start) || f.events.isEmpty) {
    return false;
  }
  if (r.height < 28 || r.width < 60) {
    return false;
  }
  final startLabel = f.startLabel ?? '';
  final endLabel = f.endLabel ?? '';
  final hasEnds = (startLabel.isNotEmpty || endLabel.isNotEmpty) &&
      r.height >= 44;
  final bottomBand = hasEnds ? 14 : 0;
  final twoSided = r.height - bottomBand >= 72;
  final axisY = twoSided
      ? r.y + (r.height - bottomBand) ~/ 2
      : r.bottom - bottomBand - 10;
  final left = r.x + 6;
  final span = r.width - 8 - 12;
  int xAt(double t) =>
      left + (((t - start) / (end - start)).clamp(0.0, 1.0) * span).round();

  final now = f.now;
  if (now != null && now >= start && now <= end) {
    final x = xAt(now);
    for (var y = r.y; y < r.bottom - bottomBand; y += _dot * 3) {
      c.fillRect(x, y, _dot, _dot, _rule);
    }
  }
  c.hLine(r.x, axisY, r.width - 8, _rule, thickness: 2);

  final aboveBaseline = axisY - 12;
  final canLabelAbove = aboveBaseline - 8 >= r.y;
  final belowBaseline = axisY + 19;
  final canLabelBelow = twoSided && belowBaseline + 2 <= r.bottom - bottomBand;
  final above = <(int, int)>[];
  final below = <(int, int)>[];
  var index = 0;
  for (final event in f.events) {
    final x = xAt(event.t);
    final level = _levelFor(event.emphasis);
    final radius = switch (event.emphasis) {
      LayoutFigureEmphasis.focus => 5.0,
      LayoutFigureEmphasis.primary => 4.0,
      LayoutFigureEmphasis.secondary => 3.0,
    };
    hudDisc(c, x + 0.5, axisY + 1.0, radius, level);
    final side = twoSided && canLabelBelow && index.isOdd ? below : above;
    final isAbove = identical(side, above);
    if ((isAbove && canLabelAbove) || (!isAbove && canLabelBelow)) {
      final label = _fitLabel(event.label, 110);
      if (label.isNotEmpty) {
        final width = _labelWidth(label);
        var x0 = x - width ~/ 2;
        if (x0 < r.x) x0 = r.x;
        if (x0 + width > r.right - 8) x0 = r.right - 8 - width;
        final clear = side.every((s) => x0 >= s.$2 + 6 || x0 + width + 6 <= s.$1);
        if (clear) {
          c.label(label, x0, isAbove ? aboveBaseline : belowBaseline, level: level);
          side.add((x0, x0 + width));
        }
      }
    }
    index += 1;
  }
  if (hasEnds) {
    if (startLabel.isNotEmpty) {
      c.label(startLabel, r.x, r.bottom - 3, level: _rule + 2);
    }
    if (endLabel.isNotEmpty) {
      c.label(
        endLabel,
        r.right - 8 - _labelWidth(endLabel),
        r.bottom - 3,
        level: _rule + 2,
      );
    }
  }
  return true;
}

// --- daystrip ------------------------------------------------------------------------

/// Assigns each of [spans] (in start order) to the first lane whose last
/// block has ended, returning the lane index per span in the same order.
List<int> assignDaystripLanes(List<LayoutFigureSpan> spans) {
  final laneEnds = <double>[];
  final lanes = <int>[];
  for (final span in spans) {
    final lane = laneEnds.indexWhere((end) => end <= span.start);
    if (lane < 0) {
      laneEnds.add(span.end);
      lanes.add(laneEnds.length - 1);
    } else {
      laneEnds[lane] = span.end;
      lanes.add(lane);
    }
  }
  return lanes;
}

/// Hour ticks used on the day strip, finest first.
const List<int> _hourSteps = <int>[1, 2, 3, 4, 6, 12];

/// Calendar blocks over a range of hours: outlined blocks in up to three
/// lanes (the focus block gets a heavy outline), an hour axis with ticks,
/// and an optional dotted "now" line. Labels sit inside blocks wide enough
/// to hold them.
bool paintDaystrip(HudCanvas c, PixelRect r, LayoutFigureData f) =>
    _clipped(c, r, () => _paintDaystrip(c, r, f));

bool _paintDaystrip(HudCanvas c, PixelRect r, LayoutFigureData f) {
  final start = f.windowStart;
  final end = f.windowEnd;
  if (start == null || end == null || !(end > start) || f.spans.isEmpty) {
    return false;
  }
  if (r.height < 36 || r.width < 80) {
    return false;
  }
  final axisY = r.bottom - 14;
  final areaTop = r.y + 2;
  final areaHeight = axisY - 3 - areaTop;
  const gap = 3;
  const minLane = 12;
  final spans = <LayoutFigureSpan>[...f.spans]
    ..sort((a, b) => a.start.compareTo(b.start));
  final lanes = assignDaystripLanes(spans);
  var laneCount = 0;
  for (final lane in lanes) {
    if (lane + 1 > laneCount) laneCount = lane + 1;
  }
  final maxLanes = (areaHeight + gap) ~/ (minLane + gap);
  final drawn = [3, laneCount, maxLanes].reduce((a, b) => a < b ? a : b);
  if (drawn < 1) {
    return false;
  }
  var laneHeight = (areaHeight - (drawn - 1) * gap) ~/ drawn;
  if (laneHeight > 26) laneHeight = 26;
  final pixelsPerHour = (r.width - 8) / (end - start);
  int xAt(double hour) => r.x + ((hour - start) * pixelsPerHour).round();

  // Axis and hour ticks.
  c.hLine(r.x, axisY, r.width - 8, _rule);
  var step = _hourSteps.last;
  for (final candidate in _hourSteps) {
    if (candidate * pixelsPerHour >= 26) {
      step = candidate;
      break;
    }
  }
  for (var hour = (start / step).ceil() * step; hour <= end; hour += step) {
    final x = xAt(hour.toDouble());
    c.vLine(x, axisY, 4, _rule);
    final text = '${hour % 24}';
    final w = _labelWidth(text);
    var tx = x - w ~/ 2;
    if (tx < r.x) tx = r.x;
    if (tx + w > r.right) tx = r.right - w;
    c.label(text, tx, r.bottom - 2, level: _rule + 2);
  }

  final now = f.now;
  if (now != null && now >= start && now <= end) {
    final x = xAt(now);
    for (var y = areaTop; y < axisY; y += _dot * 3) {
      c.fillRect(x, y, _dot, _dot, _secondary);
    }
  }
  for (var i = 0; i < spans.length; i++) {
    final lane = lanes[i];
    if (lane >= drawn) {
      continue;
    }
    final span = spans[i];
    final level = _levelFor(span.emphasis);
    final y = areaTop + lane * (laneHeight + gap);
    final x0 = xAt(span.start);
    var width = xAt(span.end) - x0;
    if (width < 4) width = 4;
    c.strokeRect(
      x0,
      y,
      width,
      laneHeight,
      level,
      thickness: span.emphasis == LayoutFigureEmphasis.focus ? 2 : 1,
      radius: 3,
    );
    if (width >= 28) {
      final label = _fitLabel(span.label, width - 10);
      if (label.isNotEmpty) {
        c.label(label, x0 + 5, y + laneHeight ~/ 2 + 4, level: level);
      }
    }
  }
  return true;
}

// --- qr --------------------------------------------------------------------------------

/// A QR code: a primary-level field (quiet zone included) with unlit dark
/// modules, at the largest whole-pixel module size that fits (at least
/// [hudQrMinModulePx]). Anchored at the top-left of the canvas.
bool paintQr(HudCanvas c, PixelRect r, LayoutFigureData f) =>
    _clipped(c, r, () => _paintQr(c, r, f));

bool _paintQr(HudCanvas c, PixelRect r, LayoutFigureData f) {
  final data = f.qrData;
  if (data == null || data.isEmpty) {
    return false;
  }
  final code = encodeQr(data);
  if (code == null) {
    return false;
  }
  final side = r.width < r.height ? r.width : r.height;
  for (final quiet in _quietZones) {
    final modules = code.size + 2 * quiet;
    final module = side ~/ modules;
    if (module < hudQrMinModulePx) {
      continue;
    }
    c.fillRect(r.x, r.y, modules * module, modules * module, _primary);
    for (var y = 0; y < code.size; y++) {
      for (var x = 0; x < code.size; x++) {
        if (code.isDark(x, y)) {
          c.fillRect(
            r.x + (quiet + x) * module,
            r.y + (quiet + y) * module,
            module,
            module,
            0,
          );
        }
      }
    }
    return true;
  }
  return false;
}

/// Pixel side of the square a QR figure for [data] occupies at the largest
/// legal module size inside [side] px, or null when it cannot be drawn.
int? hudQrPixelSide(String data, int side) {
  final code = encodeQr(data);
  if (code == null) {
    return null;
  }
  for (final quiet in _quietZones) {
    final modules = code.size + 2 * quiet;
    final module = side ~/ modules;
    if (module >= hudQrMinModulePx) {
      return modules * module;
    }
  }
  return null;
}
