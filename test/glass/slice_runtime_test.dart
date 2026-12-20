// B3 slice-runtime contract: ambient fallback document, lease ownership,
// ambient refresh rules, gesture forwarding, and clean teardown. Runs on
// the mock driver, no BLE.
import 'package:even_g2_r1_poc/src/glass/glass_driver.dart';
import 'package:even_g2_r1_poc/src/glass/hud_document.dart';
import 'package:even_g2_r1_poc/src/glass/mock/mock_glass_driver.dart';
import 'package:even_g2_r1_poc/src/glass/slice_runtime.dart';
import 'package:even_g2_r1_poc/src/protocol/g2_protocol.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late DateTime clock;
  late MockGlassDriver driver;
  late GlassSliceRuntime runtime;
  late List<G2GestureEvent> gestures;
  late List<String> logs;
  late AmbientStatusSnapshot Function() status;

  setUp(() {
    clock = DateTime.utc(2026, 1, 1, 12);
    driver = MockGlassDriver(clock: () => clock);
    gestures = <G2GestureEvent>[];
    logs = <String>[];
    status = () => (connected: true, batteryLevel: 42, charging: false);
    runtime = GlassSliceRuntime(
      driver: driver,
      handleGesture: (event) {
        gestures.add(event);
        return true;
      },
      ambientStatus: () => status(),
      log: logs.add,
      clock: () => clock,
    );
  });

  tearDown(() async {
    await runtime.dispose();
    await driver.dispose();
  });

  group('ambient status document', () {
    test('renders link state and battery level', () {
      final document = ambientStatusDocument(
        status: (connected: true, batteryLevel: 42, charging: true),
      );
      expect(document.documentId, ambientStatusDocumentId);
      expect(document.priority, HudPriority.p3Ambient);
      final text = document.blocks
          .whereType<HudTextBlock>()
          .single;
      expect(text.text, '42% · charging');
      final link = document.blocks.whereType<HudStatusBlock>().single;
      expect(link.state, HudStatusState.active);
    });

    test('unknown battery and disconnected link degrade, never crash', () {
      final document = ambientStatusDocument(
        status: (connected: false, batteryLevel: null, charging: null),
      );
      expect(
        document.blocks.whereType<HudTextBlock>().single.text,
        'battery unknown',
      );
      expect(
        document.blocks.whereType<HudStatusBlock>().single.state,
        HudStatusState.neutral,
      );
    });
  });

  group('runtime lifecycle', () {
    test('activate connects the driver and holds the lease with ambient',
        () async {
      await runtime.activate();

      expect(runtime.active, isTrue);
      expect(driver.state, GlassConnectionState.connected);
      expect(
        driver.lastOperationOfType(MockDriverOperationKind.acquireLease),
        isNotNull,
      );
      final document = runtime.arbiter!.currentDocument!;
      expect(document.documentId, ambientStatusDocumentId);
      // The first render waits for the asynchronous lease grant.
      await pumpEventQueue();
      expect(
        driver.lastOperationOfType(MockDriverOperationKind.renderPage),
        isNotNull,
      );
      // Regression (C1 hardware, build 213): the ambient render raced the
      // lease and was rejected with no retry, leaving the glasses blank.
      expect(
        logs.where((line) => line.contains('render rejected')),
        isEmpty,
      );
    });

    test('deactivate releases the channel and forwarding goes inert',
        () async {
      await runtime.activate();
      // Let lease acquisition settle so stop() sees the held lease.
      await Future<void>.delayed(Duration.zero);
      await runtime.deactivate();

      expect(runtime.active, isFalse);
      expect(runtime.arbiter, isNull);
      expect(
        driver.lastOperationOfType(MockDriverOperationKind.releaseLease),
        isNotNull,
      );
      expect(
        runtime.feedGesture(
          const G2GestureEvent(type: 0, source: 1, name: 'singleTap'),
        ),
        isFalse,
      );
      expect(gestures, isEmpty);
    });

    test('feedGesture forwards to the driver seam while active', () async {
      await runtime.activate();
      final event = const G2GestureEvent(
        type: 2,
        source: 1,
        name: 'swipeDown',
      );
      expect(runtime.feedGesture(event), isTrue);
      expect(gestures, <G2GestureEvent>[event]);
    });
  });

  group('ambient refresh rules', () {
    test('refresh re-submits ambient with a fresh nonce', () async {
      await runtime.activate();
      final first = runtime.arbiter!.currentDocument!.nonce;
      status = () => (connected: true, batteryLevel: 77, charging: false);
      runtime.refreshAmbient();

      final current = runtime.arbiter!.currentDocument!;
      expect(current.nonce, isNot(first));
      expect(
        current.blocks.whereType<HudTextBlock>().single.text,
        '77%',
      );
    });

    test('refresh never replaces a HUD document that owns the surface',
        () async {
      await runtime.activate();
      runtime.arbiter!.submit(
        HudDocument(
          documentId: 'bridge-doc',
          priority: HudPriority.p2Standard,
          nonce: 'bridge-1',
          blocks: <HudBlock>[
            HudTextBlock(
              elementId: HudElementId.parse('t'),
              text: 'agent content',
            ),
          ],
        ),
      );
      final before = runtime.arbiter!.currentDocument!.documentId;
      runtime.refreshAmbient();
      expect(runtime.arbiter!.currentDocument!.documentId, before);
      expect(before, 'bridge-doc');
    });

    test('refresh is inert before activation', () {
      runtime.refreshAmbient();
      expect(runtime.arbiter, isNull);
      expect(logs.where((line) => line.contains('runtime_active')), isEmpty);
    });
  });
}
