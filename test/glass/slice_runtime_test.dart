// B3 slice-runtime contract: ambient fallback document, lease ownership,
// ambient refresh rules, gesture forwarding, and clean teardown. Runs on
// the mock driver, no BLE.
import 'package:even_g2_r1_poc/src/glass/glass_driver.dart';
import 'package:even_g2_r1_poc/src/glass/hud_document.dart';
import 'package:even_g2_r1_poc/src/glass/mock/mock_glass_driver.dart';
import 'package:even_g2_r1_poc/src/glass/seed.dart';
import 'package:even_g2_r1_poc/src/glass/slice_runtime.dart';
import 'package:even_g2_r1_poc/src/protocol/g2_protocol.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late DateTime clock;
  late MockGlassDriver driver;
  late GlassSliceRuntime runtime;
  late List<G2GestureEvent> gestures;
  late List<String> logs;
  late SeedStatus Function() status;

  setUp(() {
    clock = DateTime.utc(2026, 1, 1, 12);
    driver = MockGlassDriver(clock: () => DateTime.utc(2026, 1, 1, 12));
    gestures = <G2GestureEvent>[];
    logs = <String>[];
    status = () =>
        const SeedStatus(glassesConnected: true, batteryLevel: 42);
    runtime = GlassSliceRuntime(
      driver: driver,
      handleGesture: (event) {
        gestures.add(event);
        return true;
      },
      seedStatus: () => status(),
      log: logs.add,
      clock: () => clock,
    );
  });

  tearDown(() async {
    await runtime.dispose();
    await driver.dispose();
  });

  group('seed document', () {
    SeedSnapshot snapshot({
      bool glasses = true,
      bool ring = false,
      bool capturing = true,
      int agents = 2,
      int queued = 1,
      int? battery = 42,
      String? wake,
    }) => SeedSnapshot(
      now: DateTime(2026, 1, 1, 9, 5),
      glassesConnected: glasses,
      ringConnected: ring,
      phoneReady: true,
      capturing: capturing,
      agentsConnected: agents,
      decisionsQueued: queued,
      glassesBatteryLevel: battery,
      wakePhrase: wake,
    );

    String status(HudDocument document) => document.blocks
        .whereType<HudTextBlock>()
        .firstWhere((block) => block.elementId.value == seedStatusElementId)
        .text;

    HudFooterBlock footer(HudDocument document) =>
        document.blocks.whereType<HudFooterBlock>().single;

    test('shows time, links, capture, agent counts, and a reach hint', () {
      final document = seedDocument(
        snapshot: snapshot(wake: 'Hey Bench'),
        nonce: 'n',
      );
      expect(document.documentId, seedDocumentId);
      expect(document.priority, HudPriority.p3Ambient);
      expect(status(document).split('\n'), <String>[
        '09:05',
        'Glasses on 42% · Ring off · Phone on',
        'Mics streaming · 2 connected · 1 queued',
      ]);
      expect(footer(document).source, 'Say "Hey Bench"');
    });

    test('every state carries a text label', () {
      final document = seedDocument(
        snapshot: snapshot(
          glasses: false,
          capturing: false,
          agents: 0,
          queued: 0,
          battery: null,
        ),
        nonce: 'n',
      );
      final lines = status(document).split('\n');
      expect(lines[1], contains('Glasses off'));
      expect(lines[2], 'Mics off · 0 connected · 0 queued');
      expect(footer(document).source, seedGenericReachHint);
    });

    test('the widget position rides in the footer when there are several',
        () {
      final widget = SeedWidgetView(
        document: HudDocument(
          documentId: 'w',
          space: HudSpace.glance,
          blocks: <HudBlock>[
            HudTextBlock(elementId: HudElementId.parse('v'), text: 'x'),
          ],
        ),
        position: 2,
        total: 3,
      );
      final document = seedDocument(
        snapshot: snapshot(),
        widget: widget,
        nonce: 'n',
      );
      expect(footer(document).freshness, '2 of 3 · swipe');
      final single = seedDocument(
        snapshot: snapshot(),
        widget: SeedWidgetView(
          document: widget.document,
          position: 1,
          total: 1,
        ),
        nonce: 'n',
      );
      expect(footer(single).freshness, isNull);
    });

    test('the clock text has a fixed width so a tick never reflows', () {
      expect(seedTimeText(DateTime(2026, 1, 1, 0, 0)), '00:00');
      expect(seedTimeText(DateTime(2026, 1, 1, 23, 59)), '23:59');
    });

    test('every chrome id is reserved under the seed prefix', () {
      final document = seedDocument(snapshot: snapshot(), nonce: 'n');
      for (final block in document.blocks) {
        expect(block.elementId.value, startsWith(seedElementPrefix));
      }
    });
  });

  group('runtime lifecycle', () {
    test('activate connects the driver and holds the lease with the seed',
        () async {
      await runtime.activate();

      expect(runtime.active, isTrue);
      expect(driver.state, GlassConnectionState.connected);
      expect(
        driver.lastOperationOfType(MockDriverOperationKind.acquireLease),
        isNotNull,
      );
      final document = runtime.arbiter!.currentDocument!;
      expect(document.documentId, seedDocumentId);
      // The first render waits for the asynchronous lease grant.
      await pumpEventQueue();
      expect(
        driver.lastOperationOfType(MockDriverOperationKind.renderPage),
        isNotNull,
      );
      // Regression (C1 hardware, build 213): the seed render raced the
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

  group('seed refresh rules', () {
    test('a link change updates the seed in place', () async {
      await runtime.activate();
      await pumpEventQueue();
      final renders = driver.operations
          .where((op) => op.kind == MockDriverOperationKind.renderPage)
          .length;
      status = () => const SeedStatus(
        glassesConnected: true,
        batteryLevel: 77,
        ringConnected: true,
        capturing: true,
        agentsConnected: 3,
      );
      runtime.refreshSeed();
      await pumpEventQueue();

      final texts = runtime.arbiter!.currentDocument!.blocks
          .whereType<HudTextBlock>()
          .map((block) => block.text)
          .join('|');
      expect(texts, contains('Glasses on 77% · Ring on'));
      expect(texts, contains('3 connected'));
      expect(
        driver.operations
            .where((op) => op.kind == MockDriverOperationKind.renderPage)
            .length,
        renders,
        reason: 'text-only changes never rebuild the page',
      );
    });

    test('the clock ticks in place when the minute changes', () async {
      await runtime.activate();
      await pumpEventQueue();
      clock = clock.add(const Duration(minutes: 1));
      runtime.refreshSeed();
      await pumpEventQueue();
      final status = runtime.arbiter!.currentDocument!.blocks
          .whereType<HudTextBlock>()
          .firstWhere((block) => block.elementId.value == seedStatusElementId);
      expect(status.text, startsWith(seedTimeText(clock)));
      expect(
        driver.lastOperationOfType(MockDriverOperationKind.updateText),
        isNotNull,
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
      runtime.refreshSeed();
      expect(runtime.arbiter!.currentDocument!.documentId, before);
      expect(before, 'bridge-doc');
    });

    test('refresh is inert before activation', () {
      runtime.refreshSeed();
      expect(runtime.arbiter, isNull);
      expect(logs.where((line) => line.contains('runtime_active')), isEmpty);
    });
  });
}
