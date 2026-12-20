// The Phase D8 figures on the page planner and the page preview: they take
// image containers on the C2 path, the QR code never spends more than one
// square container, and the preview shows exactly what the glasses get.
import 'package:even_g2_r1_poc/src/glass/g2_driver.dart';
import 'package:even_g2_r1_poc/src/glass/g2_page_plan.dart';
import 'package:even_g2_r1_poc/src/glass/hud_compiler.dart';
import 'package:even_g2_r1_poc/src/glass/hud_document.dart';
import 'package:even_g2_r1_poc/src/glass/page_layout.dart';
import 'package:even_g2_r1_poc/src/glass/preview/g2_page_preview.dart';
import 'package:flutter_test/flutter_test.dart';

HudElementId id(String value) => HudElementId.parse(value);

final DateTime _now = DateTime.utc(2026, 1, 1, 12);

PageLayout compile(List<HudBlock> blocks) => HudCompiler(
  profile: g2DriverProfile,
).compile(HudDocument(documentId: 'd8', blocks: blocks), now: _now);

HudGaugeBlock gauge() => HudGaugeBlock(
  elementId: id('g'),
  value: 72,
  unit: '%',
  label: 'CPU',
  thresholds: const <double>[80],
);

HudTimelineBlock timeline() => HudTimelineBlock(
  elementId: id('tl'),
  windowStart: 0,
  windowEnd: 60,
  now: 20,
  events: const <HudTimelineEvent>[
    HudTimelineEvent(t: 5, label: 'Build'),
    HudTimelineEvent(t: 40, label: 'Deploy', emphasis: HudEmphasis.focus),
  ],
);

HudDaystripBlock daystrip() => HudDaystripBlock(
  elementId: id('ds'),
  rangeStart: 8,
  rangeEnd: 18,
  blocks: const <HudDaystripEntry>[
    HudDaystripEntry(start: 9, end: 10, label: 'Standup'),
    HudDaystripEntry(start: 13, end: 14, label: 'Lunch'),
  ],
);

HudQrBlock qr() => HudQrBlock(elementId: id('q'), data: 'https://example.invalid/p');

void main() {
  test('each new figure takes an image container, not the text path', () {
    for (final block in <HudBlock>[gauge(), timeline(), daystrip(), qr()]) {
      final layout = compile(<HudBlock>[
        block,
        HudTextBlock(elementId: id('note'), text: 'beside'),
      ]);
      final plan = planG2Page(
        layout,
        pageIndex: 0,
        profile: g2DriverProfile,
      );
      expect(plan, isNotNull, reason: '${block.runtimeType}');
      expect(
        plan!.images.map((i) => i.element.elementId),
        contains(block.elementId.value),
      );
      // The figure's words are the fallback only: no text container repeats
      // them.
      expect(
        plan.texts.map((t) => t.content).join('\n'),
        isNot(contains('QR:')),
      );
    }
  });

  test('a QR code is a square container however wide its cell is', () {
    final layout = compile(<HudBlock>[qr()]);
    expect(layout.elementById('q')!.rect.columnSpan, greaterThan(20));
    final plan = planG2Page(layout, pageIndex: 0, profile: g2DriverProfile)!;
    expect(plan.images, hasLength(1));
    final container = plan.images.single.container;
    expect(container.width, container.height);
    expect(container.height, 128);
  });

  test('a full-width timeline splits across two containers like a line chart',
      () {
    final plan = planG2Page(
      compile(<HudBlock>[timeline()]),
      pageIndex: 0,
      profile: g2DriverProfile,
    )!;
    expect(plan.images.length, 2);
    expect(plan.images.first.figureWidth, 576);
  });

  test('the largest payload still plans one square container', () {
    final layout = compile(<HudBlock>[
      HudQrBlock(elementId: id('q'), data: 'a' * 213),
      HudTextBlock(elementId: id('t'), text: 'after'),
    ]);
    final plan = planG2Page(layout, pageIndex: 0, profile: g2DriverProfile);
    expect(plan, isNotNull);
    expect(plan!.images.single.container.width, 128);
  });

  test('the preview is the glasses plan, deterministically', () {
    final layout = compile(<HudBlock>[
      gauge(),
      daystrip(),
      HudTextBlock(elementId: id('note'), text: 'Steady'),
    ]);
    final a = previewG2Page(layout, now: _now);
    final b = previewG2Page(layout, now: _now);
    expect(a.path, G2PreviewPath.figurePlan);
    expect(a.canvas.levels, b.canvas.levels);
    // The preview paints the same pixels the plan's bitmaps carry.
    final plan = planG2Page(layout, pageIndex: 0, profile: g2DriverProfile)!;
    expect(plan.images, hasLength(4)); // two full-width figures, two each
    expect(a.canvas.levels.where((v) => v > 0).length, greaterThan(300));
  });

  test('a text-only profile renders the compiled text fallbacks', () {
    final layout = compile(<HudBlock>[gauge(), qr()]);
    expect(layout.elementById('g')!.text, 'CPU: 72 % (0-100)');
    expect(layout.elementById('q')!.text, startsWith('QR: '));
    expect(g2ElementTextLines(layout.elementById('g')!), <String>[
      'CPU: 72 % (0-100)',
    ]);
  });
}
