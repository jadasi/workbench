// Phase D8 painters: gauge, timeline, daystrip, qr. Determinism, bounds at
// every legal container size, no dithering, and the QR module grid.
import 'package:even_g2_r1_poc/src/glass/hud_figure_catalog_raster.dart';
import 'package:even_g2_r1_poc/src/glass/hud_figure_raster.dart';
import 'package:even_g2_r1_poc/src/glass/hud_tokens.dart';
import 'package:even_g2_r1_poc/src/glass/page_layout.dart';
import 'package:even_g2_r1_poc/src/glass/preview/hud_canvas.dart';
import 'package:even_g2_r1_poc/src/glass/qr_encoder.dart';
import 'package:flutter_test/flutter_test.dart';

const _gauge = LayoutFigureData(
  label: 'CPU',
  unit: '%',
  number: 82,
  min: 0,
  max: 100,
  thresholds: <double>[60, 80],
);
const _timeline = LayoutFigureData(
  events: <LayoutFigureEvent>[
    LayoutFigureEvent(t: 0, label: 'Build'),
    LayoutFigureEvent(
      t: 20,
      label: 'Deploy to production',
      emphasis: LayoutFigureEmphasis.focus,
    ),
    LayoutFigureEvent(
      t: 45,
      label: 'Smoke test',
      emphasis: LayoutFigureEmphasis.secondary,
    ),
    LayoutFigureEvent(t: 90, label: 'Release'),
  ],
  windowStart: 0,
  windowEnd: 90,
  now: 30,
  startLabel: '-30m',
  endLabel: '+60m',
);
const _daystrip = LayoutFigureData(
  spans: <LayoutFigureSpan>[
    LayoutFigureSpan(start: 9, end: 10, label: 'Standup'),
    LayoutFigureSpan(
      start: 9.5,
      end: 11,
      label: 'Design review',
      emphasis: LayoutFigureEmphasis.focus,
    ),
    LayoutFigureSpan(start: 9.75, end: 10.5, label: 'Call'),
    LayoutFigureSpan(start: 9.8, end: 10.4, label: 'Hidden lane'),
    LayoutFigureSpan(
      start: 13,
      end: 14.5,
      label: 'Lunch',
      emphasis: LayoutFigureEmphasis.secondary,
    ),
  ],
  windowStart: 8,
  windowEnd: 18,
  now: 12,
);
const _qr = LayoutFigureData(qrData: 'https://example.invalid/pair');

const _cases = <(LayoutElementKind, LayoutFigureData)>[
  (LayoutElementKind.gauge, _gauge),
  (LayoutElementKind.timeline, _timeline),
  (LayoutElementKind.daystrip, _daystrip),
  (LayoutElementKind.qr, _qr),
];

void main() {
  test('every new figure kind is a raster kind and paints ink', () {
    for (final (kind, figure) in _cases) {
      expect(isRasterFigureKind(kind), isTrue, reason: '$kind');
      final levels = rasterizeHudFigure(
        kind: kind,
        figure: figure,
        width: 288,
        height: 128,
      );
      expect(levels, isNotNull, reason: '$kind');
      expect(levels!.length, 288 * 128);
      expect(levels.where((v) => v > 0).length, greaterThan(150));
      expect(levels.every((v) => v <= HudTokens.intensityMax), isTrue);
    }
  });

  test('painting is deterministic', () {
    for (final (kind, figure) in _cases) {
      for (final size in const <(int, int)>[(288, 96), (576, 128), (144, 64)]) {
        final a = rasterizeHudFigure(
          kind: kind,
          figure: figure,
          width: size.$1,
          height: size.$2,
        );
        final b = rasterizeHudFigure(
          kind: kind,
          figure: figure,
          width: size.$1,
          height: size.$2,
        );
        expect(a, b, reason: '$kind $size');
      }
    }
  });

  test('never throws and never paints outside its rect at any legal size', () {
    // Paint into a rect inset in a larger canvas, then require the frame
    // around the rect to stay dark.
    const pad = 6;
    final widths = <int>[20, 33, 60, 96, 144, 200, 288, 400, 576];
    final heights = <int>[20, 24, 31, 40, 64, 96, 128, 144];
    for (final (kind, figure) in _cases) {
      for (final w in widths) {
        for (final h in heights) {
          final canvas = HudCanvas(width: w + 2 * pad, height: h + 2 * pad);
          final rect = PixelRect(pad, pad, w, h);
          switch (kind) {
            case LayoutElementKind.gauge:
              paintGauge(canvas, rect, figure);
            case LayoutElementKind.timeline:
              paintTimeline(canvas, rect, figure);
            case LayoutElementKind.daystrip:
              paintDaystrip(canvas, rect, figure);
            default:
              paintQr(canvas, rect, figure);
          }
          for (var y = 0; y < canvas.height; y++) {
            for (var x = 0; x < canvas.width; x++) {
              final inside =
                  x >= pad && x < pad + w && y >= pad && y < pad + h;
              if (!inside && canvas.levelAt(x, y) != 0) {
                fail('$kind ${w}x$h painted outside its rect at ($x,$y)');
              }
            }
          }
          // The public entry point agrees on the same size.
          rasterizeHudFigure(kind: kind, figure: figure, width: w, height: h);
        }
      }
    }
  });

  test('too-small containers and undrawable data keep the text fallback', () {
    expect(
      rasterizeHudFigure(
        kind: LayoutElementKind.qr,
        figure: _qr,
        width: 40,
        height: 40,
      ),
      isNull,
    );
    expect(
      rasterizeHudFigure(
        kind: LayoutElementKind.qr,
        figure: const LayoutFigureData(),
        width: 128,
        height: 128,
      ),
      isNull,
    );
    expect(
      rasterizeHudFigure(
        kind: LayoutElementKind.gauge,
        figure: const LayoutFigureData(label: 'no number'),
        width: 200,
        height: 64,
      ),
      isNull,
    );
    expect(
      rasterizeHudFigure(
        kind: LayoutElementKind.timeline,
        figure: const LayoutFigureData(windowStart: 0, windowEnd: 1),
        width: 288,
        height: 96,
      ),
      isNull,
    );
    expect(
      rasterizeHudFigure(
        kind: LayoutElementKind.daystrip,
        figure: _daystrip,
        width: 60,
        height: 96,
      ),
      isNull,
    );
  });

  group('gauge', () {
    List<int> fillRowOf(double value) {
      final f = LayoutFigureData(
        number: value,
        min: 0,
        max: 100,
        thresholds: const <double>[],
      );
      final levels = rasterizeHudFigure(
        kind: LayoutElementKind.gauge,
        figure: f,
        width: 288,
        height: 32,
      )!;
      // Track centre row of the 32 px (track-only) layout.
      final y = (32 - 10) ~/ 2 + 5;
      return <int>[for (var x = 0; x < 288; x++) levels[y * 288 + x]];
    }

    int lit(List<int> row) => row.where((v) => v >= HudTokens.intensityPrimary).length;

    test('the fill grows with the value and clamps to the range', () {
      expect(lit(fillRowOf(0)), 0);
      expect(lit(fillRowOf(50)), closeTo(138, 2));
      expect(lit(fillRowOf(100)), closeTo(276, 2));
      expect(fillRowOf(250), fillRowOf(100));
      expect(fillRowOf(-5), fillRowOf(0));
    });

    test('a reading at the top threshold gets the warning mark', () {
      LayoutFigureData at(double v) => LayoutFigureData(
        number: v,
        min: 0,
        max: 100,
        unit: '%',
        thresholds: const <double>[60, 80],
      );
      final calm = rasterizeHudFigure(
        kind: LayoutElementKind.gauge,
        figure: at(40),
        width: 288,
        height: 64,
      )!;
      final hot = rasterizeHudFigure(
        kind: LayoutElementKind.gauge,
        figure: at(85),
        width: 288,
        height: 64,
      )!;
      int topLit(List<int> l) => <int>[
        for (var y = 0; y < 30; y++)
          for (var x = 60; x < 140; x++) l[y * 288 + x],
      ].where((v) => v > 0).length;
      expect(topLit(hot), greaterThan(topLit(calm)));
    });
  });

  group('qr', () {
    test('solid two-level modules, no dithering, on the largest grid', () {
      final code = encodeQr('https://example.invalid/pair')!;
      final levels = rasterizeHudFigure(
        kind: LayoutElementKind.qr,
        figure: _qr,
        width: 128,
        height: 128,
      )!;
      expect(
        levels.toSet(),
        <int>{0, HudTokens.intensityPrimary},
        reason: 'QR levels must be solid, never dithered',
      );
      // v3 is 29 modules; with a 4-module quiet zone that is 37 modules,
      // 3 px each in 128 px.
      const quiet = 4;
      final module = 128 ~/ (code.size + 2 * quiet);
      expect(module, greaterThanOrEqualTo(hudQrMinModulePx));
      for (var y = 0; y < code.size; y++) {
        for (var x = 0; x < code.size; x++) {
          // Every pixel of a module has the module's colour.
          final expected = code.isDark(x, y) ? 0 : HudTokens.intensityPrimary;
          for (var dy = 0; dy < module; dy++) {
            for (var dx = 0; dx < module; dx++) {
              final px = (quiet + x) * module + dx;
              final py = (quiet + y) * module + dy;
              expect(levels[py * 128 + px], expected, reason: '($x,$y)');
            }
          }
        }
      }
      // The quiet zone is lit.
      expect(levels[0], HudTokens.intensityPrimary);
    });

    test('modules never fall below 2 px; the quiet zone gives way first', () {
      // Version 9 (53 modules) in 128 px: 4-module quiet = 61 -> 2 px;
      // version 10 (57): 65 modules -> 1 px, so a 2-module quiet zone.
      final v10 = 'a' * 213;
      expect(encodeQr(v10)!.version, 10);
      final side = hudQrPixelSide(v10, 128);
      expect(side, isNotNull);
      expect(side, (57 + 4) * 2);
      expect(hudQrPixelSide(v10, 100), isNull);
      expect(
        rasterizeHudFigure(
          kind: LayoutElementKind.qr,
          figure: LayoutFigureData(qrData: v10),
          width: 100,
          height: 100,
        ),
        isNull,
      );
      for (var length = 1; length <= 213; length += 7) {
        final data = 'q' * length;
        final px = hudQrPixelSide(data, 128);
        expect(px, isNotNull, reason: '$length bytes');
        final code = encodeQr(data)!;
        expect(px! ~/ (code.size + 4), greaterThanOrEqualTo(hudQrMinModulePx));
      }
    });

    test('lit area stays inside the screen budget', () {
      final canvas = HudCanvas();
      paintQr(canvas, const PixelRect(0, 0, 128, 128), _qr);
      expect(
        canvas.litFraction(),
        lessThan(HudTokens.litBudgetTarget),
      );
    });
  });
}
