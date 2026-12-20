import 'package:even_g2_r1_poc/src/glass/hud_figure_raster.dart';
import 'package:even_g2_r1_poc/src/glass/page_layout.dart';
import 'package:flutter_test/flutter_test.dart';

const _stat = LayoutFigureData(
  label: 'CPU',
  value: '42',
  unit: '%',
  delta: '+3',
  trend: <double>[20, 35, 30, 45, 60, 55, 40, 42],
);
const _spark = LayoutFigureData(
  label: 'Temp',
  series: <LayoutFigureSeries>[
    LayoutFigureSeries(points: <double>[34, 35, 36, 35.5, 36, 37]),
  ],
);
const _line = LayoutFigureData(
  xLabel: '-40 min',
  series: <LayoutFigureSeries>[
    LayoutFigureSeries(name: 'a', points: <double>[20, 35, 30, 45, 60]),
    LayoutFigureSeries(name: 'b', points: <double>[50, 52, 55, 58, 60]),
    LayoutFigureSeries(name: 'c', points: <double>[5, 9, 7, 8, 6]),
  ],
);
const _barRows = LayoutFigureData(
  bars: <LayoutFigureBar>[
    LayoutFigureBar(label: 'Disk', value: 64),
    LayoutFigureBar(label: 'Media', value: 41),
    LayoutFigureBar(label: 'Logs', value: 12),
  ],
  orientation: LayoutBarOrientation.horizontal,
);
const _barColumns = LayoutFigureData(
  bars: <LayoutFigureBar>[
    LayoutFigureBar(label: 'Mon', value: 3),
    LayoutFigureBar(label: 'Tue', value: 5),
    LayoutFigureBar(label: 'Wed', value: 2.5),
  ],
  orientation: LayoutBarOrientation.vertical,
);

const _cases = <(LayoutElementKind, LayoutFigureData)>[
  (LayoutElementKind.stat, _stat),
  (LayoutElementKind.spark, _spark),
  (LayoutElementKind.line, _line),
  (LayoutElementKind.bar, _barRows),
  (LayoutElementKind.bar, _barColumns),
];

void main() {
  group('rasterizeHudFigure (C2)', () {
    test('every figure kind paints ink within the 4-bit ladder', () {
      for (final (kind, figure) in _cases) {
        final levels = rasterizeHudFigure(
          kind: kind,
          figure: figure,
          width: 288,
          height: 128,
        );
        expect(levels, isNotNull, reason: '$kind');
        expect(levels!.length, 288 * 128);
        expect(levels.where((v) => v > 0).length, greaterThan(200),
            reason: '$kind painted almost nothing');
        expect(levels.every((v) => v <= 15), isTrue);
      }
    });

    test('is deterministic, so unchanged figures can skip a resend', () {
      for (final (kind, figure) in _cases) {
        final a = rasterizeHudFigure(
          kind: kind,
          figure: figure,
          width: 240,
          height: 96,
        );
        final b = rasterizeHudFigure(
          kind: kind,
          figure: figure,
          width: 240,
          height: 96,
        );
        expect(a, b, reason: '$kind');
      }
    });

    test('never throws at any legal image-container size', () {
      for (final (kind, figure) in _cases) {
        for (final w in const <int>[20, 33, 96, 144, 200, 288]) {
          for (final h in const <int>[20, 31, 64, 96, 144]) {
            rasterizeHudFigure(kind: kind, figure: figure, width: w, height: h);
          }
        }
      }
    });

    test('returns null for data it cannot draw, keeping the text fallback', () {
      expect(
        rasterizeHudFigure(
          kind: LayoutElementKind.spark,
          figure: const LayoutFigureData(
            series: <LayoutFigureSeries>[
              LayoutFigureSeries(points: <double>[1]),
            ],
          ),
          width: 200,
          height: 64,
        ),
        isNull,
      );
      expect(
        rasterizeHudFigure(
          kind: LayoutElementKind.stat,
          figure: const LayoutFigureData(label: 'no value'),
          width: 200,
          height: 64,
        ),
        isNull,
      );
      expect(
        rasterizeHudFigure(
          kind: LayoutElementKind.text,
          figure: _stat,
          width: 200,
          height: 64,
        ),
        isNull,
      );
      expect(
        rasterizeHudFigure(
          kind: LayoutElementKind.stat,
          figure: _stat,
          width: 19,
          height: 64,
        ),
        isNull,
      );
    });
  });
}
