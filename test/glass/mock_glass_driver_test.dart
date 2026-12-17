import 'dart:typed_data';

import 'package:even_g2_r1_poc/src/glass/glass_capabilities.dart';
import 'package:even_g2_r1_poc/src/glass/glass_driver.dart';
import 'package:even_g2_r1_poc/src/glass/glass_gesture.dart';
import 'package:even_g2_r1_poc/src/glass/hud_compiler.dart';
import 'package:even_g2_r1_poc/src/glass/hud_document.dart';
import 'package:even_g2_r1_poc/src/glass/mock/mock_glass_driver.dart';
import 'package:even_g2_r1_poc/src/glass/page_layout.dart';
import 'package:flutter_test/flutter_test.dart';

HudElementId id(String value) => HudElementId.parse(value);

void main() {
  late MockGlassDriver driver;
  late DateTime clock;

  setUp(() async {
    clock = DateTime.utc(2026, 1, 1, 12);
    driver = MockGlassDriver(clock: () => clock);
  });

  tearDown(() async {
    await driver.dispose();
  });

  PageLayout simpleLayout() {
    return HudCompiler(profile: previewTestProfile).compile(
      HudDocument(
        documentId: 'doc',
        blocks: <HudBlock>[
          HudTextBlock(elementId: id('t'), text: 'hello'),
        ],
      ),
      now: clock,
    );
  }

  Future<GlassLease> lease(String holderId) async {
    final result = await driver.acquireLease(
      holderId: holderId,
      duration: const Duration(seconds: 30),
    );
    expect(result.status, GlassLeaseStatus.granted);
    return result.lease!;
  }

  group('lifecycle', () {
    test('connect emits connecting then connected', () async {
      final states = <GlassConnectionState>[];
      driver.events.listen((event) {
        if (event is GlassConnectionEvent) {
          states.add(event.state);
        }
      });
      await driver.connect(const GlassTarget(driverId: 'mock'));
      // Event delivery is asynchronous; let both emissions land.
      await Future<void>.delayed(Duration.zero);
      expect(driver.state, GlassConnectionState.connected);
      expect(states, <GlassConnectionState>[
        GlassConnectionState.connecting,
        GlassConnectionState.connected,
      ]);
    });

    test('rendering while disconnected fails', () async {
      final result = await driver.renderPage(simpleLayout());
      expect(result.status, GlassOperationStatus.rejectedNoLease);
    });

    test('disconnect clears the rendered layout', () async {
      await driver.connect(const GlassTarget(driverId: 'mock'));
      final held = await lease('app');
      await driver.renderPage(simpleLayout(), leaseId: held.leaseId);
      expect(driver.currentLayout, isNotNull);
      await driver.disconnect();
      expect(driver.currentLayout, isNull);
      expect(driver.state, GlassConnectionState.disconnected);
    });
  });

  group('leases', () {
    test('render without a held lease is rejected', () async {
      await driver.connect(const GlassTarget(driverId: 'mock'));
      final result = await driver.renderPage(simpleLayout());
      expect(result.status, GlassOperationStatus.rejectedNoLease);
      expect(driver.currentLayout, isNull);
    });

    test('render with a foreign lease is rejected', () async {
      await driver.connect(const GlassTarget(driverId: 'mock'));
      await lease('app');
      final result = await driver.renderPage(
        simpleLayout(),
        leaseId: 'mock-lease-999',
      );
      expect(result.status, GlassOperationStatus.rejectedNoLease);
    });

    test('expired lease rejects renders', () async {
      await driver.connect(const GlassTarget(driverId: 'mock'));
      final held = await lease('app');
      clock = clock.add(const Duration(seconds: 31));
      final result = await driver.renderPage(simpleLayout(), leaseId: held.leaseId);
      expect(result.status, GlassOperationStatus.rejectedLeaseExpired);
    });

    test('another holder cannot acquire a live lease', () async {
      await lease('app');
      final result = await driver.acquireLease(
        holderId: 'other',
        duration: const Duration(seconds: 30),
      );
      expect(result.status, GlassLeaseStatus.rejectedHeldByOther);
    });

    test('the same holder re-acquiring renews', () async {
      await lease('app');
      final result = await driver.acquireLease(
        holderId: 'app',
        duration: const Duration(seconds: 30),
      );
      expect(result.status, GlassLeaseStatus.renewed);
    });

    test('renew and release validate the holder', () async {
      final held = await lease('app');
      final wrongHolder = await driver.renewLease(held.leaseId, 'other');
      expect(wrongHolder.status, GlassLeaseStatus.rejectedHeldByOther);
      final unknown = await driver.renewLease('mock-lease-404', 'app');
      expect(unknown.status, GlassLeaseStatus.notFound);
      final released = await driver.releaseLease(held.leaseId, 'app');
      expect(released.status, GlassLeaseStatus.released);
      final afterRelease = await driver.releaseLease(held.leaseId, 'app');
      expect(afterRelease.status, GlassLeaseStatus.notFound);
    });
  });

  group('page operations', () {
    test('renderPage stores the layout and resets the visible page', () async {
      await driver.connect(const GlassTarget(driverId: 'mock'));
      final held = await lease('app');
      final layout = HudCompiler(profile: previewTestProfile).compile(
        HudDocument(
          documentId: 'doc',
          blocks: <HudBlock>[
            HudTextBlock(
              elementId: id('t'),
              text: List.generate(20, (i) => 'line $i').join('\n'),
            ),
          ],
        ),
        now: clock,
      );
      expect(layout.pageCount, greaterThan(1));
      await driver.renderPage(layout, leaseId: held.leaseId);
      expect(driver.currentLayout!.layoutId, layout.layoutId);
      expect(driver.visiblePageIndex, 0);
    });

    test('showPage out of range is a no-op success', () async {
      await driver.connect(const GlassTarget(driverId: 'mock'));
      final held = await lease('app');
      await driver.renderPage(simpleLayout(), leaseId: held.leaseId);
      final result = await driver.showPage(5, leaseId: held.leaseId);
      expect(result.isApplied, isTrue);
      expect(driver.visiblePageIndex, 0);
    });

    test('clearPage removes the layout', () async {
      await driver.connect(const GlassTarget(driverId: 'mock'));
      final held = await lease('app');
      await driver.renderPage(simpleLayout(), leaseId: held.leaseId);
      final result = await driver.clearPage(leaseId: held.leaseId);
      expect(result.isApplied, isTrue);
      expect(driver.currentLayout, isNull);
    });
  });

  group('in-place updates', () {
    test('updateText replaces element text in place', () async {
      await driver.connect(const GlassTarget(driverId: 'mock'));
      final held = await lease('app');
      await driver.renderPage(simpleLayout(), leaseId: held.leaseId);
      final result = await driver.updateText(
        't',
        'world',
        leaseId: held.leaseId,
      );
      expect(result.status, GlassOperationStatus.appliedInPlace);
      expect(driver.currentLayout!.elementById('t')!.text, 'world');
    });

    test('updateText rejects unknown elements', () async {
      await driver.connect(const GlassTarget(driverId: 'mock'));
      final held = await lease('app');
      await driver.renderPage(simpleLayout(), leaseId: held.leaseId);
      final result = await driver.updateText(
        'missing',
        'x',
        leaseId: held.leaseId,
      );
      expect(result.status, GlassOperationStatus.rejectedUnknownElement);
    });

    test('updateText rejects text that does not fit the element rect',
        () async {
      await driver.connect(const GlassTarget(driverId: 'mock'));
      final held = await lease('app');
      await driver.renderPage(simpleLayout(), leaseId: held.leaseId);
      // 't' occupies one row; two rows do not fit.
      final tooManyRows = await driver.updateText(
        't',
        'one\ntwo',
        leaseId: held.leaseId,
      );
      expect(tooManyRows.status, GlassOperationStatus.rejectedTooLarge);
      // Longer than the page width does not fit either.
      final tooWide = await driver.updateText(
        't',
        'x' * (previewTestProfile.metrics.columnCount + 1),
        leaseId: held.leaseId,
      );
      expect(tooWide.status, GlassOperationStatus.rejectedTooLarge);
      // The layout is unchanged after rejections.
      expect(driver.currentLayout!.elementById('t')!.text, 'hello');
    });

    test('updateImage is unsupported when the profile lacks the capability',
        () async {
      await driver.connect(const GlassTarget(driverId: 'mock'));
      final held = await lease('app');
      await driver.renderPage(simpleLayout(), leaseId: held.leaseId);
      final result = await driver.updateImage(
        't',
        GlassImageData(width: 8, height: 8, grayscale: Uint8List(64)),
        leaseId: held.leaseId,
      );
      expect(result.status, GlassOperationStatus.unsupported);
    });

    test('in-place updates require a lease', () async {
      await driver.connect(const GlassTarget(driverId: 'mock'));
      await driver.renderPage(simpleLayout(), leaseId: null);
      // Render was rejected; nothing to update.
      final result = await driver.updateText('t', 'x');
      expect(result.status, GlassOperationStatus.rejectedNoLease);
    });
  });

  group('gesture injection', () {
    test('attributes gestures against the rendered layout', () async {
      await driver.connect(const GlassTarget(driverId: 'mock'));
      final held = await lease('app');
      await driver.renderPage(
        HudCompiler(profile: previewTestProfile).compile(
          HudDocument(
            documentId: 'doc',
            blocks: <HudBlock>[
              HudChoiceBlock(
                elementId: id('c'),
                prompt: 'Pick',
                options: <HudChoiceOption>[
                  HudChoiceOption(optionId: id('a'), label: 'A'),
                  HudChoiceOption(optionId: id('b'), label: 'B'),
                ],
              ),
            ],
          ),
          now: clock,
        ),
        leaseId: held.leaseId,
      );
      final events = <GlassGestureEvent>[];
      driver.events.listen((event) {
        if (event is GlassGestureEvent) {
          events.add(event);
        }
      });
      await driver.injectGesture(
        GestureKind.singleTap,
        surface: InputSurface.pairedRing,
        rawType: 0,
        rawName: 'single_tap',
      );
      expect(events, hasLength(1));
      expect(events.single.gesture.surface, InputSurface.pairedRing);
      expect(events.single.targetElementId, 'c');
      expect(events.single.action, LayoutAction.selectFocused);
    });

    test('records operations for auditing', () async {
      await driver.connect(const GlassTarget(driverId: 'mock'));
      await driver.keepAlive();
      final kinds = driver.operations
          .map((operation) => operation.kind)
          .toList(growable: false);
      expect(kinds, <MockDriverOperationKind>[
        MockDriverOperationKind.connect,
        MockDriverOperationKind.keepAlive,
      ]);
    });
  });

  group('unleased mode', () {
    test('enforceLeases false applies renders without a lease', () async {
      final lax = MockGlassDriver(enforceLeases: false, clock: () => clock);
      await lax.connect(const GlassTarget(driverId: 'mock'));
      final result = await lax.renderPage(simpleLayout());
      expect(result.isApplied, isTrue);
      expect(lax.currentLayout, isNotNull);
      await lax.dispose();
    });
  });
}
