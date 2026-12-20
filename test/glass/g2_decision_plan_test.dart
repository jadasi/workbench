import 'dart:typed_data';

import 'package:even_g2_r1_poc/src/glass/g2_decision_plan.dart';
import 'package:even_g2_r1_poc/src/glass/g2_driver.dart';
import 'package:even_g2_r1_poc/src/glass/g2_page_plan.dart';
import 'package:even_g2_r1_poc/src/glass/glass_capabilities.dart';
import 'package:even_g2_r1_poc/src/glass/glass_driver.dart';
import 'package:even_g2_r1_poc/src/glass/hud_compiler.dart';
import 'package:even_g2_r1_poc/src/glass/hud_document.dart';
import 'package:even_g2_r1_poc/src/glass/page_layout.dart';
import 'package:even_g2_r1_poc/src/protocol/g2_protocol.dart';
import 'package:flutter_test/flutter_test.dart';

final DateTime _now = DateTime.utc(2026, 1, 1, 12);

HudElementId _id(String v) => HudElementId.parse(v);

PageLayout _choice({int options = 2, String? selected}) =>
    HudCompiler(profile: g2DriverProfile).compile(
      HudDocument(
        documentId: 'ask-doc',
        blocks: <HudBlock>[
          HudChoiceBlock(
            elementId: _id('ask'),
            agent: 'Hermes',
            prompt: 'Which summary length?',
            options: <HudChoiceOption>[
              for (var i = 0; i < options; i++)
                HudChoiceOption(optionId: _id('o$i'), label: 'Option $i'),
            ],
            selectedOptionId: selected == null ? null : _id(selected),
            decisionId: 'd1',
            ttl: const Duration(seconds: 42),
          ),
        ],
      ),
      now: _now,
    );

PageLayout _highRisk({String? selected}) =>
    HudCompiler(profile: g2DriverProfile).compile(
      HudDocument(
        documentId: 'pay-doc',
        blocks: <HudBlock>[
          HudConfirmBlock(
            elementId: _id('pay'),
            agent: 'Hermes',
            prompt: 'Pay vendor ending 4412',
            confirmLabel: 'Pay vendor',
            selectedOptionId: selected == null ? null : _id(selected),
            decisionId: 'd2',
            risk: HudRisk.high,
            stakes: 'Amount 240.00',
            ttl: const Duration(seconds: 55),
          ),
        ],
      ),
      now: _now,
    );

bool _overlaps(G2ImageContainer i, G2TextContainer t) =>
    i.x < t.x + t.width &&
    t.x < i.x + i.width &&
    i.y < t.y + t.height &&
    t.y < i.y + i.height;

void _expectValid(G2PagePlan plan) {
  G2Protocol().rebuildMultiContainerPage(
    texts: plan.texts,
    images: <G2ImageContainer>[for (final i in plan.images) i.container],
  );
  for (final image in plan.images) {
    for (final text in plan.texts.skip(1)) {
      expect(_overlaps(image.container, text), isFalse,
          reason: '${image.container.name} overlaps ${text.name}');
    }
  }
  for (final text in plan.texts) {
    expect(text.content, isNot(contains('▶')),
        reason: 'focus is the raster cursor, never answer text');
  }
}

/// Indexes of images whose bitmaps differ between two same-shape plans.
List<String> _changedImages(G2PagePlan a, G2PagePlan b) {
  final ba = buildG2PlanBitmaps(a);
  final bb = buildG2PlanBitmaps(b);
  return <String>[
    for (var i = 0; i < ba.length; i++)
      if (!_same(ba[i], bb[i])) a.images[i].container.name,
  ];
}

bool _same(Uint8List a, Uint8List b) {
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}

void main() {
  group('decision frame plan (C2)', () {
    test('inline, high-risk, and paged frames are firmware-valid', () {
      for (final layout in <PageLayout>[
        _choice(),
        _choice(options: 3),
        _highRisk(),
        _choice(options: 6),
      ]) {
        final plan = planG2DecisionPage(layout, pageIndex: 0, now: _now)!;
        _expectValid(plan);
        expect(plan.texts.first.isEventCapture, isTrue);
        expect(plan.images.length, lessThanOrEqualTo(4));
      }
    });

    test('inline answers keep their 1 px rule border', () {
      final plan = planG2DecisionPage(_choice(), pageIndex: 0, now: _now)!;
      final answers = plan.texts.where((t) => t.content.startsWith('Option'));
      expect(answers, hasLength(2));
      for (final a in answers) {
        expect(a.borderWidth, 1);
        expect(a.borderRadius, 8);
      }
    });

    test('a focus move keeps the shape and repaints only the cursor', () {
      final a = planG2DecisionPage(_choice(options: 3), pageIndex: 0, now: _now)!;
      final b = planG2DecisionPage(
        _choice(options: 3, selected: 'o2'),
        pageIndex: 0,
        now: _now,
      )!;
      expect(a.shapeKey, b.shapeKey);
      expect(
        a.texts.map((t) => t.content).toList(),
        b.texts.map((t) => t.content).toList(),
        reason: 'no text container changes on a focus move',
      );
      final changed = _changedImages(a, b);
      expect(changed, hasLength(1));
    });

    test('a countdown tick keeps the shape and repaints only the status', () {
      final layout = _choice();
      final a = planG2DecisionPage(layout, pageIndex: 0, now: _now)!;
      final b = planG2DecisionPage(
        layout,
        pageIndex: 0,
        now: _now.add(const Duration(seconds: 1)),
      )!;
      expect(a.shapeKey, b.shapeKey);
      final changed = _changedImages(a, b);
      expect(changed, hasLength(1));
      expect(changed.single, a.images.first.container.name,
          reason: 'the header status strip is the first image');
    });

    test('arming a high-risk confirm repaints only the cursor', () {
      final layout = _highRisk();
      final a = planG2DecisionPage(layout, pageIndex: 0, now: _now)!;
      final b = planG2DecisionPage(
        layout.withArmed('d2'),
        pageIndex: 0,
        now: _now,
      )!;
      expect(a.shapeKey, b.shapeKey);
      expect(_changedImages(a, b), hasLength(1));
      // A low-risk choice never shows the armed state.
      final c = _choice();
      expect(
        _changedImages(
          planG2DecisionPage(c, pageIndex: 0, now: _now)!,
          planG2DecisionPage(c.withArmed('d1'), pageIndex: 0, now: _now)!,
        ),
        isEmpty,
      );
    });

    test('paged lists keep one shape across windows', () {
      final first = planG2DecisionPage(_choice(options: 6), pageIndex: 0, now: _now)!;
      final last = planG2DecisionPage(
        _choice(options: 6, selected: 'o5'),
        pageIndex: 0,
        now: _now,
      )!;
      expect(first.shapeKey, last.shapeKey);
    });

    test('non-decision pages keep the text path', () {
      final text = HudCompiler(profile: g2DriverProfile).compile(
        HudDocument(
          documentId: 't',
          blocks: <HudBlock>[
            HudTextBlock(elementId: _id('t'), text: 'hello'),
          ],
        ),
        now: _now,
      );
      expect(planG2DecisionPage(text, pageIndex: 0, now: _now), isNull);
    });
  });

  group('G2 driver decision frames', () {
    GlassDeviceProfile profileWith({required bool decisions}) =>
        GlassDeviceProfile(
          deviceId: g2DriverProfile.deviceId,
          displayName: g2DriverProfile.displayName,
          metrics: g2DriverProfile.metrics,
          cellWidthPixels: g2DriverProfile.cellWidthPixels,
          cellHeightPixels: g2DriverProfile.cellHeightPixels,
          capabilities: GlassCapabilities(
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
            rasterDecisions: decisions,
          ),
        );

    Future<(G2GlassDriver, _Sink, String)> driverFor(bool decisions) async {
      final sink = _Sink();
      final driver = G2GlassDriver(
        sink: sink,
        profile: profileWith(decisions: decisions),
        clock: () => _now,
        countdownInterval: const Duration(milliseconds: 20),
        paintDecision: (layout, page, now) async {
          final plan = planG2DecisionPage(layout, pageIndex: page, now: now);
          return plan == null ? null : (plan, buildG2PlanBitmaps(plan));
        },
      );
      await driver.connect(const GlassTarget(driverId: 'g2'));
      final lease = (await driver.acquireLease(
        holderId: 'test',
        duration: const Duration(minutes: 1),
      )).lease!;
      return (driver, sink, lease.leaseId);
    }

    test('off by default: decisions stay on the text frame', () async {
      final (driver, sink, lease) = await driverFor(false);
      await driver.renderPage(_choice(), leaseId: lease);
      expect(sink.pages, hasLength(1));
      expect(sink.plans, isEmpty);
      await driver.dispose();
    });

    test('on: the frame goes out as a plan and the countdown ticks', () async {
      final (driver, sink, lease) = await driverFor(true);
      await driver.renderPage(_choice(), leaseId: lease);
      expect(sink.pages, isEmpty);
      expect(sink.plans, hasLength(1));
      await Future<void>.delayed(const Duration(milliseconds: 70));
      expect(sink.plans.length, greaterThan(1),
          reason: 'countdown re-sends the plan');
      expect(sink.plans.last.$1.shapeKey, sink.plans.first.$1.shapeKey);
      await driver.clearPage(leaseId: lease);
      final afterClear = sink.plans.length;
      await Future<void>.delayed(const Duration(milliseconds: 60));
      expect(sink.plans.length, afterClear, reason: 'clear stops the countdown');
      await driver.dispose();
    });
  });
}

final class _Sink implements G2PageSink {
  final List<G2SinkPage> pages = <G2SinkPage>[];
  final List<(G2PagePlan, List<Uint8List>)> plans =
      <(G2PagePlan, List<Uint8List>)>[];

  @override
  Future<void> showPage(G2SinkPage page) async => pages.add(page);

  @override
  Future<void> showImage(G2SinkImage image) async {}

  @override
  Future<void> clearPage() async {}

  @override
  Future<void> showPlan(G2PagePlan plan, List<Uint8List> bitmaps) async =>
      plans.add((plan, bitmaps));
}
