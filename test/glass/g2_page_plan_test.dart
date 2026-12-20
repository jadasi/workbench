import 'package:even_g2_r1_poc/src/glass/g2_driver.dart';
import 'package:even_g2_r1_poc/src/glass/g2_page_plan.dart';
import 'package:even_g2_r1_poc/src/glass/glass_capabilities.dart';
import 'package:even_g2_r1_poc/src/glass/hud_compiler.dart';
import 'package:even_g2_r1_poc/src/glass/hud_document.dart';
import 'package:even_g2_r1_poc/src/glass/page_layout.dart';
import 'package:even_g2_r1_poc/src/protocol/g2_protocol.dart';
import 'package:flutter_test/flutter_test.dart';

/// The G2 profile with raster figures on (the C2 path under test).
final GlassDeviceProfile rasterProfile = GlassDeviceProfile(
  deviceId: g2DriverProfile.deviceId,
  displayName: g2DriverProfile.displayName,
  metrics: g2DriverProfile.metrics,
  cellWidthPixels: g2DriverProfile.cellWidthPixels,
  cellHeightPixels: g2DriverProfile.cellHeightPixels,
  capabilities: const GlassCapabilities(
    textPages: true,
    bitmaps: true,
    choiceGestures: true,
    holdGestures: true,
    paging: true,
    leaseEnforcement: true,
    inPlaceTextUpdate: true,
    inPlaceImageUpdate: true,
    titleFooterRow: true,
    rasterFigures: true,
  ),
);

HudElementId _id(String v) => HudElementId.parse(v);

HudStatBlock _stat(String id, {List<double> trend = const <double>[]}) =>
    HudStatBlock(
      elementId: _id(id),
      label: 'CPU',
      value: '42',
      unit: '%',
      delta: '+3',
      trend: trend,
    );

PageLayout _compile(List<HudBlock> blocks, {String? title = 'Host'}) =>
    HudCompiler(profile: rasterProfile).compile(
      HudDocument(documentId: 'doc', title: title, blocks: blocks),
      now: DateTime.utc(2026),
    );

bool _overlaps(int ax, int ay, int aw, int ah, int bx, int by, int bw, int bh) =>
    ax < bx + bw && bx < ax + aw && ay < by + bh && by < ay + ah;

void _expectFirmwareValid(G2PagePlan plan) {
  // The protocol builder enforces the SDK limits (count, sizes, ids).
  G2Protocol().rebuildMultiContainerPage(
    texts: plan.texts,
    images: <G2ImageContainer>[for (final i in plan.images) i.container],
  );
  for (final image in plan.images) {
    final c = image.container;
    for (final text in plan.texts.skip(1)) {
      expect(
        _overlaps(c.x, c.y, c.width, c.height, text.x, text.y, text.width,
            text.height),
        isFalse,
        reason: 'image ${c.name} overlaps text ${text.name} (P4)',
      );
    }
  }
}

void main() {
  group('planG2Page (C2)', () {
    test('figures get image containers and words go around them', () {
      final layout = _compile(<HudBlock>[
        HudHeaderBlock(elementId: _id('h'), title: 'Host status'),
        _stat('cpu', trend: const <double>[20, 35, 30, 45, 60]),
        HudTextBlock(elementId: _id('note'), text: 'all systems nominal'),
      ]);
      final plan = planG2Page(layout, pageIndex: 0, profile: rasterProfile)!;
      _expectFirmwareValid(plan);
      expect(plan.texts.first.isEventCapture, isTrue);
      expect(plan.images, hasLength(2), reason: 'full-width trend stat splits');
      expect(plan.images.map((i) => i.element.elementId).toSet(), {'cpu'});
      final words = plan.texts.map((t) => t.content).join('\n');
      expect(words, contains('Host status'));
      expect(words, contains('all systems nominal'));
      expect(words, isNot(contains('CPU: 42')),
          reason: 'a rasterized figure does not repeat its text fallback');
    });

    test('the title anchors the last row with n/N when paged', () {
      final layout = _compile(<HudBlock>[
        for (var i = 0; i < 4; i++) _stat('s$i', trend: const <double>[1, 2, 3]),
      ]);
      expect(layout.pageCount, greaterThan(1));
      final plan = planG2Page(layout, pageIndex: 0, profile: rasterProfile)!;
      final last = plan.texts.last;
      expect(last.y, (rasterProfile.metrics.rowCount - 1) * 32);
      expect(last.content, 'Host  1/${layout.pageCount}');
    });

    test('a trendless stat uses one container; extra figures degrade', () {
      final layout = _compile(<HudBlock>[
        for (var i = 0; i < 5; i++) _stat('s$i'),
      ], title: null);
      for (var page = 0; page < layout.pageCount; page++) {
        final plan = planG2Page(layout, pageIndex: page, profile: rasterProfile);
        if (plan == null) {
          continue;
        }
        _expectFirmwareValid(plan);
        expect(plan.images.length, lessThanOrEqualTo(4));
        for (final image in plan.images) {
          expect(image.container.width, lessThanOrEqualTo(288));
          expect(image.figureWidth, 288);
        }
      }
    });

    test('keeps the text path for pages without figures or with decisions',
        () {
      final textOnly = _compile(<HudBlock>[
        HudTextBlock(elementId: _id('t'), text: 'hello'),
      ]);
      expect(planG2Page(textOnly, pageIndex: 0, profile: rasterProfile), isNull);

      final decision = _compile(<HudBlock>[
        _stat('cpu'),
        HudChoiceBlock(
          elementId: _id('ask'),
          prompt: 'Proceed?',
          options: <HudChoiceOption>[
            HudChoiceOption(optionId: _id('go'), label: 'Go'),
            HudChoiceOption(optionId: _id('halt'), label: 'Halt'),
          ],
          decisionId: 'd1',
        ),
      ]);
      for (var page = 0; page < decision.pageCount; page++) {
        final hasChoice = decision
            .elementsOnPage(page)
            .any((e) => e.kind == LayoutElementKind.choice);
        if (hasChoice) {
          expect(
            planG2Page(decision, pageIndex: page, profile: rasterProfile),
            isNull,
          );
        }
      }
    });

    test('the shape key ignores content, so a value tick keeps the shape', () {
      PageLayout withValue(String v) => _compile(<HudBlock>[
        HudTextBlock(elementId: _id('t'), text: 'load $v'),
        HudStatBlock(elementId: _id('cpu'), label: 'CPU', value: v),
      ]);
      final a = planG2Page(withValue('41'), pageIndex: 0, profile: rasterProfile)!;
      final b = planG2Page(withValue('63'), pageIndex: 0, profile: rasterProfile)!;
      expect(a.shapeKey, b.shapeKey);
      expect(a.texts.map((t) => t.content), isNot(b.texts.map((t) => t.content)));
    });
  });
}
