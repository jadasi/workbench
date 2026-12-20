// bind on stat values (Phase D8, contract revision 10): a data patch updates
// the stat; on a raster page only that figure's image repaints and the page
// shape stays stable.
import 'dart:typed_data';

import 'package:even_g2_r1_poc/src/glass/display_arbiter.dart';
import 'package:even_g2_r1_poc/src/glass/g2_driver.dart';
import 'package:even_g2_r1_poc/src/glass/g2_page_plan.dart';
import 'package:even_g2_r1_poc/src/glass/glass_capabilities.dart';
import 'package:even_g2_r1_poc/src/glass/glass_driver.dart';
import 'package:even_g2_r1_poc/src/glass/hud_compiler.dart';
import 'package:even_g2_r1_poc/src/glass/hud_document.dart';
import 'package:even_g2_r1_poc/src/glass/hud_patch.dart';
import 'package:even_g2_r1_poc/src/glass/hud_wire.dart';
import 'package:even_g2_r1_poc/src/glass/mock/mock_glass_driver.dart';
import 'package:even_g2_r1_poc/src/glass/page_layout.dart';
import 'package:even_g2_r1_poc/src/protocol/g2_protocol.dart';
import 'package:flutter_test/flutter_test.dart';

HudElementId id(String value) => HudElementId.parse(value);

HudDocument dashboard({int load = 42}) => HudDocument(
  documentId: 'dash',
  dataModel: <String, Object?>{
    'cpu': <String, Object?>{'load': load, 'name': 'Host'},
  },
  binds: const <String, String>{
    'load': 'cpu.load',
    'caption': 'cpu.load',
  },
  blocks: <HudBlock>[
    HudStatBlock(
      elementId: id('load'),
      label: 'CPU',
      value: '$load',
      unit: '%',
      delta: '+3',
      trend: const <double>[10, 20, 15, 30],
    ),
    HudTextBlock(elementId: id('caption'), text: '$load'),
    HudSparkBlock(
      elementId: id('hist'),
      series: const <double>[1, 4, 2, 6, 3],
      label: 'History',
    ),
  ],
);

final class _RasterSink implements G2PageSink {
  final List<(G2PagePlan, List<Uint8List>)> plans =
      <(G2PagePlan, List<Uint8List>)>[];

  @override
  Future<void> showPlan(G2PagePlan plan, List<Uint8List> bitmaps) async =>
      plans.add((plan, bitmaps));

  @override
  Future<void> showPage(G2SinkPage page) async {}

  @override
  Future<void> showImage(G2SinkImage image) async {}

  @override
  Future<void> clearPage() async {}
}

bool _same(Uint8List a, Uint8List b) {
  if (a.length != b.length) {
    return false;
  }
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) {
      return false;
    }
  }
  return true;
}

void main() {
  group('patch layer', () {
    test('a data patch updates the bound stat and the bound text', () {
      final result = applyHudPatches(
        document: dashboard(),
        patches: <HudWirePatch>[HudDataPatch(path: 'cpu.load', value: 87)],
      );
      expect(result.warnings, isEmpty);
      expect(
        result.figureUpdates,
        const <HudFigureUpdate>[HudFigureUpdate(elementId: 'load', value: '87')],
      );
      expect(result.textUpdates.single.elementId, 'caption');
      final stat = result.document.blocks.first as HudStatBlock;
      expect(stat.value, '87');
      // Everything else about the stat is kept: the shape is stable.
      expect(stat.label, 'CPU');
      expect(stat.unit, '%');
      expect(stat.delta, '+3');
      expect(stat.trend, const <double>[10, 20, 15, 30]);
      expect(result.document.binds, dashboard().binds);
    });

    test('a path bound only to a stat is not reported as unbound', () {
      final document = HudDocument(
        documentId: 'solo',
        dataModel: const <String, Object?>{'n': 1},
        binds: const <String, String>{'s': 'n'},
        blocks: <HudBlock>[HudStatBlock(elementId: id('s'), value: '1')],
      );
      final result = applyHudPatches(
        document: document,
        patches: <HudWirePatch>[HudDataPatch(path: 'n', value: 2.5)],
      );
      expect(result.warnings, isEmpty);
      expect(result.figureUpdates.single.value, '2.5');
      expect(result.textUpdates, isEmpty);
    });
  });

  group('arbiter and mock driver', () {
    test('the stat repaints in place: no page rebuild', () async {
      final clock = DateTime.utc(2026, 1, 1, 12);
      final driver = MockGlassDriver(clock: () => clock);
      await driver.connect(const GlassTarget(driverId: 'mock'));
      final arbiter = DisplayArbiter(driver: driver, now: () => clock)
        ..start();
      await Future<void>.delayed(Duration.zero);
      arbiter.submit(dashboard());
      await Future<void>.delayed(Duration.zero);
      final renders = driver.operations
          .where((op) => op.kind == MockDriverOperationKind.renderPage)
          .length;

      final outcome = await arbiter.applyUpdate(
        UiUpdateMessage(
          documentId: 'dash',
          revision: 2,
          patches: <HudWirePatch>[HudDataPatch(path: 'cpu.load', value: 87)],
        ),
      );
      expect(outcome.applied, isTrue);
      expect(outcome.figureUpdates.single.elementId, 'load');
      expect(outcome.textUpdates.single.elementId, 'caption');
      expect(outcome.warnings, isEmpty);
      expect(
        driver.operations
            .where((op) => op.kind == MockDriverOperationKind.renderPage)
            .length,
        renders,
        reason: 'an update never rebuilds the page',
      );
      expect(
        driver.operations
            .where((op) => op.kind == MockDriverOperationKind.updateFigureValue)
            .length,
        1,
      );
      final element = driver.currentLayout!.elementById('load')!;
      expect(element.figure!.value, '87');
      expect(element.text, 'CPU: 87 % +3');
      expect(arbiter.currentLayout!.elementById('load')!.figure!.value, '42',
          reason: 'the compiled layout stays the gesture context');
      await arbiter.dispose();
      await driver.dispose();
    });

    test('an unknown stat is rejected as a warning, not a crash', () async {
      final driver = MockGlassDriver();
      await driver.connect(const GlassTarget(driverId: 'mock'));
      final lease = (await driver.acquireLease(
        holderId: 't',
        duration: const Duration(minutes: 1),
      )).lease!;
      final result = await driver.updateFigureValue(
        'ghost',
        '1',
        leaseId: lease.leaseId,
      );
      expect(result.status, GlassOperationStatus.rejectedUnknownElement);
      await driver.dispose();
    });
  });

  group('G2 driver on a raster page', () {
    late DateTime clock;
    late GlassDeviceProfile profile;

    setUp(() {
      clock = DateTime.utc(2026, 1, 1, 12);
      profile = GlassDeviceProfile(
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
    });

    test('only the stat image changes; shape and the other figure stay',
        () async {
      final sink = _RasterSink();
      final driver = G2GlassDriver(
        sink: sink,
        profile: profile,
        clock: () => clock,
      );
      await driver.connect(const GlassTarget(driverId: 'g2'));
      final lease = (await driver.acquireLease(
        holderId: 'test',
        duration: const Duration(minutes: 1),
      )).lease!;
      final layout = HudCompiler(profile: profile).compile(
        dashboard(),
        now: clock,
      );
      await driver.renderPage(layout, leaseId: lease.leaseId);
      expect(sink.plans, hasLength(1));
      final (planBefore, before) = sink.plans.single;
      expect(planBefore.images.length, greaterThanOrEqualTo(2));

      final result = await driver.updateFigureValue(
        'load',
        '87',
        leaseId: lease.leaseId,
      );
      expect(result.status, GlassOperationStatus.appliedInPlace);
      expect(sink.plans, hasLength(2));
      final (planAfter, after) = sink.plans.last;
      expect(planAfter.shapeKey, planBefore.shapeKey,
          reason: 'the container shape never changes');
      expect(after.length, before.length);
      final changed = <String>[
        for (var i = 0; i < before.length; i++)
          if (!_same(before[i], after[i]))
            planAfter.images[i].element.elementId,
      ];
      expect(changed, isNotEmpty);
      expect(changed.toSet(), <String>{'load'},
          reason: 'only the stat figure repaints');
      for (var i = 0; i < before.length; i++) {
        G2Bitmap.validateG2Image(after[i]);
      }
      await driver.dispose();
    });

    test('a value that no longer fits its row is rejected', () async {
      final sink = _RasterSink();
      final driver = G2GlassDriver(
        sink: sink,
        profile: profile,
        clock: () => clock,
      );
      await driver.connect(const GlassTarget(driverId: 'g2'));
      final lease = (await driver.acquireLease(
        holderId: 'test',
        duration: const Duration(minutes: 1),
      )).lease!;
      await driver.renderPage(
        HudCompiler(profile: profile).compile(dashboard(), now: clock),
        leaseId: lease.leaseId,
      );
      final result = await driver.updateFigureValue(
        'load',
        '9' * 80,
        leaseId: lease.leaseId,
      );
      expect(result.status, GlassOperationStatus.rejectedTooLarge);
      expect(sink.plans, hasLength(1));
      await driver.dispose();
    });
  });
}
