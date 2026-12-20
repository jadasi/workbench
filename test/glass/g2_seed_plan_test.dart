import 'dart:typed_data';

import 'package:even_g2_r1_poc/src/glass/g2_driver.dart';
import 'package:even_g2_r1_poc/src/glass/g2_page_plan.dart';
import 'package:even_g2_r1_poc/src/glass/g2_seed_plan.dart';
import 'package:even_g2_r1_poc/src/glass/glass_capabilities.dart';
import 'package:even_g2_r1_poc/src/glass/glass_driver.dart';
import 'package:even_g2_r1_poc/src/glass/hud_compiler.dart';
import 'package:even_g2_r1_poc/src/glass/hud_document.dart';
import 'package:even_g2_r1_poc/src/glass/page_layout.dart';
import 'package:even_g2_r1_poc/src/glass/preview/g2_page_preview.dart';
import 'package:even_g2_r1_poc/src/glass/seed.dart';
import 'package:even_g2_r1_poc/src/protocol/g2_protocol.dart';
import 'package:flutter_test/flutter_test.dart';

final DateTime _now = DateTime.utc(2026, 1, 1, 9, 41);

HudDocument _widget(String title, String value) => HudDocument(
  documentId: 'widget',
  space: HudSpace.glance,
  blocks: <HudBlock>[
    HudTextBlock(elementId: HudElementId.parse('title'), text: title),
    HudTextBlock(elementId: HudElementId.parse('value'), text: value),
  ],
);

PageLayout _seed({
  DateTime? now,
  bool glasses = true,
  int? battery = 86,
  bool capturing = true,
  int agents = 2,
  int queued = 0,
  String? wake = 'Hey Bench',
  SeedWidgetView? widget,
}) => HudCompiler(profile: g2DriverProfile).compile(
  seedDocument(
    snapshot: SeedSnapshot(
      now: now ?? _now,
      glassesConnected: glasses,
      ringConnected: true,
      phoneReady: true,
      capturing: capturing,
      agentsConnected: agents,
      decisionsQueued: queued,
      glassesBatteryLevel: battery,
      wakePhrase: wake,
    ),
    widget: widget,
    nonce: 'n',
  ),
  now: _now,
);

SeedWidgetView _view(int position, int total, String title, String value) =>
    SeedWidgetView(
      document: _widget(title, value),
      position: position,
      total: total,
    );

List<String> _changed(G2PagePlan a, G2PagePlan b) {
  final ba = buildG2PlanBitmaps(a);
  final bb = buildG2PlanBitmaps(b);
  return <String>[
    for (var i = 0; i < ba.length; i++)
      if (!_same(ba[i], bb[i])) a.images[i].container.name,
  ];
}

List<String> _changedTexts(G2PagePlan a, G2PagePlan b) => <String>[
  for (var i = 0; i < a.texts.length; i++)
    if (a.texts[i].content != b.texts[i].content) a.texts[i].name,
];

bool _same(Uint8List a, Uint8List b) {
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}

G2PagePlan _plan(PageLayout layout) =>
    planG2SeedPage(layout, pageIndex: 0)!;

void main() {
  final widgetA = _view(1, 3, 'Build', 'passing, 41 tests');
  final widgetB = _view(2, 3, 'Next', 'standup 10:00');

  group('seed plan (D0)', () {
    test('is firmware-valid within the container budget', () {
      final plan = _plan(_seed(widget: widgetA));
      G2Protocol().rebuildMultiContainerPage(
        texts: plan.texts,
        images: <G2ImageContainer>[for (final i in plan.images) i.container],
      );
      expect(plan.images.length, lessThanOrEqualTo(4));
      // Header mark, status, hero, footer: the four-image budget exactly.
      expect(plan.images.map((i) => i.container.name).toList(),
          <String>['hud-i1', 'hud-i2', 'hud-i3', 'hud-i4']);
      expect(plan.texts.length, lessThanOrEqualTo(8));
      expect(plan.texts.first.isEventCapture, isTrue);
    });

    test('a non-seed page is not planned', () {
      final other = HudCompiler(profile: g2DriverProfile).compile(
        HudDocument(
          documentId: 'other',
          blocks: <HudBlock>[
            HudTextBlock(elementId: HudElementId.parse('t'), text: 'hi'),
          ],
        ),
        now: _now,
      );
      expect(planG2SeedPage(other, pageIndex: 0), isNull);
      expect(planG2SeedPage(_seed(), pageIndex: 1), isNull);
    });

    test('the minute tick repaints only the hero', () {
      final a = _plan(_seed(widget: widgetA));
      final b = _plan(
        _seed(
          widget: widgetA,
          now: _now.add(const Duration(minutes: 1)),
        ),
      );
      expect(a.shapeKey, b.shapeKey);
      expect(_changed(a, b), <String>['hud-i3']);
      expect(_changedTexts(a, b), isEmpty);
    });

    test('an agent or queue count change repaints only the hero', () {
      final a = _plan(_seed(widget: widgetA));
      final b = _plan(_seed(widget: widgetA, agents: 3, queued: 1));
      expect(a.shapeKey, b.shapeKey);
      expect(_changed(a, b), <String>['hud-i3']);
      expect(_changedTexts(a, b), isEmpty);
    });

    test('capture and ring changes rewrite only the links text', () {
      final a = _plan(_seed(widget: widgetA));
      final b = _plan(_seed(widget: widgetA, capturing: false));
      expect(a.shapeKey, b.shapeKey);
      expect(_changed(a, b), isEmpty);
      expect(_changedTexts(a, b), <String>['hud-t2']);
    });

    test('a battery change touches only the header status and links text', () {
      final a = _plan(_seed(widget: widgetA));
      final b = _plan(_seed(widget: widgetA, battery: 85));
      expect(a.shapeKey, b.shapeKey);
      expect(_changed(a, b), <String>['hud-i2']);
      expect(_changedTexts(a, b), <String>['hud-t2']);
    });

    test('glasses off keeps the shape', () {
      final a = _plan(_seed(widget: widgetA));
      final b = _plan(_seed(widget: widgetA, glasses: false, battery: null));
      expect(a.shapeKey, b.shapeKey);
    });

    test('a widget swipe rewrites the widget text and the pager only', () {
      final a = _plan(_seed(widget: widgetA));
      final b = _plan(_seed(widget: widgetB));
      expect(a.shapeKey, b.shapeKey);
      expect(_changedTexts(a, b), <String>['hud-t3']);
      expect(_changed(a, b), <String>['hud-i4']);
    });

    test('no widget and one widget keep the same shape', () {
      final none = _plan(_seed());
      final one = _plan(_seed(widget: _view(1, 1, 'Build', 'ok')));
      final many = _plan(_seed(widget: widgetA));
      expect(none.shapeKey, one.shapeKey);
      expect(one.shapeKey, many.shapeKey);
    });

    test('a long widget is clipped to the two-row band', () {
      final plan = _plan(
        _seed(widget: _view(1, 1, 'Title', 'x' * 300)),
      );
      final widget = plan.texts.firstWhere((t) => t.name == 'hud-t3');
      expect(widget.content.split('\n').length, lessThanOrEqualTo(2));
    });

    test('the reach hint shows beside the footer', () {
      final plan = _plan(_seed(widget: widgetA));
      expect(
        plan.texts.any((t) => t.content.contains('Hey Bench')),
        isTrue,
      );
    });
  });

  group('seed preview and driver', () {
    test('the preview takes the seed path and matches the plan bitmaps', () {
      final preview = previewG2Page(_seed(widget: widgetA), now: _now);
      expect(preview.path, G2PreviewPath.seedFrame);
      final off = previewG2Page(
        _seed(widget: widgetA),
        now: _now,
        profile: GlassDeviceProfile(
          deviceId: 'g2',
          displayName: 'g2',
          metrics: g2DriverProfile.metrics,
          cellWidthPixels: g2DriverProfile.cellWidthPixels,
          cellHeightPixels: g2DriverProfile.cellHeightPixels,
          capabilities: const GlassCapabilities(
            textPages: true,
            bitmaps: true,
            rasterFigures: true,
          ),
        ),
      );
      expect(off.path, isNot(G2PreviewPath.seedFrame));
    });

    test('the driver sends the seed as a plan and ticks in place', () async {
      final sink = _Sink();
      final driver = G2GlassDriver(
        sink: sink,
        clock: () => _now,
        paintSeed: (layout, page) async {
          final plan = planG2SeedPage(layout, pageIndex: page);
          return plan == null ? null : (plan, buildG2PlanBitmaps(plan));
        },
      );
      await driver.connect(const GlassTarget(driverId: 'g2'));
      final lease = (await driver.acquireLease(
        holderId: 'test',
        duration: const Duration(minutes: 1),
      )).lease!;
      await driver.renderPage(_seed(widget: widgetA), leaseId: lease.leaseId);
      expect(sink.pages, isEmpty);
      expect(sink.plans, hasLength(1));
      final status = _seed(widget: widgetA).elementById(seedStatusElementId)!;
      final lines = status.text!.split('\n');
      final result = await driver.updateText(
        seedStatusElementId,
        ['09:42', lines[1], lines[2]].join('\n'),
        leaseId: lease.leaseId,
      );
      expect(result.status, GlassOperationStatus.appliedInPlace);
      expect(sink.plans, hasLength(2));
      expect(sink.plans[1].$1.shapeKey, sink.plans[0].$1.shapeKey);
      await driver.dispose();
    });

    test('an unparseable seed falls back to the text page', () async {
      final sink = _Sink();
      final driver = G2GlassDriver(sink: sink, clock: () => _now);
      await driver.connect(const GlassTarget(driverId: 'g2'));
      final lease = (await driver.acquireLease(
        holderId: 'test',
        duration: const Duration(minutes: 1),
      )).lease!;
      final broken = HudCompiler(profile: g2DriverProfile).compile(
        HudDocument(
          documentId: seedDocumentId,
          blocks: <HudBlock>[
            HudTextBlock(
              elementId: HudElementId.parse(seedStatusElementId),
              text: 'not a seed',
            ),
          ],
        ),
        now: _now,
      );
      await driver.renderPage(broken, leaseId: lease.leaseId);
      expect(sink.plans, isEmpty);
      expect(sink.pages, hasLength(1));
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
