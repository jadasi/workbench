// Phase C0 bridge router: per-endpoint isolation over one shared arbiter,
// driven in-process with the mock glasses driver and an injected clock.
import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:even_g2_r1_poc/src/glass/display_arbiter.dart';
import 'package:even_g2_r1_poc/src/glass/glass_driver.dart';
import 'package:even_g2_r1_poc/src/glass/glass_gesture.dart';
import 'package:even_g2_r1_poc/src/glass/hud_bridge_router.dart';
import 'package:even_g2_r1_poc/src/glass/hud_wire.dart';
import 'package:even_g2_r1_poc/src/glass/mock/mock_glass_driver.dart';
import 'package:even_g2_r1_poc/src/websocket/voice_websocket_client.dart'
    show isVoiceWebSocketHudType;

import '../../tool/hud_e2e_scenarios.dart';

final class _FakeOutbound implements HudBridgeOutbound {
  final List<(String, Map<String, Object?>)> feedback =
      <(String, Map<String, Object?>)>[];
  final List<(String, Map<String, Object?>, DateTime)> decisions =
      <(String, Map<String, Object?>, DateTime)>[];

  @override
  void sendFeedback(String endpointId, Map<String, Object?> message) =>
      feedback.add((endpointId, message));

  /// The delivery callbacks the router passed, in send order.
  final List<void Function(bool delivered)?> deliveries =
      <void Function(bool delivered)?>[];

  @override
  void sendDecision(
    String endpointId,
    Map<String, Object?> message, {
    required DateTime expiresAt,
    void Function(bool delivered)? onDelivery,
  }) {
    decisions.add((endpointId, message, expiresAt));
    deliveries.add(onDelivery);
  }

  List<Map<String, Object?>> of(String endpointId, String type) => [
    for (final (id, message) in feedback)
      if (id == endpointId && message['type'] == type) message,
  ];
}

void main() {
  late DateTime clock;
  late MockGlassDriver driver;
  late DisplayArbiter arbiter;
  late _FakeOutbound outbound;
  late HudBridgeRouter router;
  late List<String> previewed;

  Future<void> pump() => Future<void>.delayed(Duration.zero);

  Future<(MockGlassDriver, DisplayArbiter)> makeArbiter({
    void Function(String message)? onWarning,
  }) async {
    final d = MockGlassDriver(clock: () => clock);
    await d.connect(const GlassTarget(driverId: 'preview'));
    final a = DisplayArbiter(driver: d, now: () => clock, onWarning: onWarning);
    a.start();
    await pump();
    return (d, a);
  }

  setUp(() async {
    clock = DateTime.utc(2026, 1, 1, 12);
    final made = await makeArbiter();
    driver = made.$1;
    arbiter = made.$2;
    outbound = _FakeOutbound();
    previewed = <String>[];
    router = HudBridgeRouter(
      outbound: outbound,
      now: () => clock,
      preview: (document) async {
        previewed.add(document.documentId);
        return '/synthetic-tmp/preview.png';
      },
    );
    router.attachArbiter(arbiter);
    outbound.feedback.clear();
  });

  tearDown(() async {
    await router.dispose();
    await arbiter.dispose();
    await driver.dispose();
  });

  test('same documentId on two endpoints is isolated and unscoped', () async {
    await router.handleInbound('ep-a', cardRenderJson());
    await router.handleInbound('ep-b', cardRenderJson());
    await pump();

    // ep-a is current; ep-b is queued behind it (same priority).
    expect(
      arbiter.currentDocument!.documentId,
      // Scoped by an opaque router token, never the endpoint id.
      'h1${hudScopeSeparator}status-card',
    );
    expect(arbiter.queuedCount, 1);
    expect(
      outbound.of('ep-a', 'ui.rendered').single['documentId'],
      'status-card',
    );
    // Contract revision 7: the waiting document is reported as queued.
    final queued = outbound.of('ep-b', 'ui.rendered');
    expect(queued.single['status'], 'queued');
    expect(queued.single['documentId'], 'status-card');

    // Clearing ep-a must not remove ep-b's document; it takes the glass.
    await router.handleInbound('ep-a', clearJson('status-card'));
    await pump();
    expect(
      arbiter.currentDocument!.documentId,
      'h2${hudScopeSeparator}status-card',
    );
    final b = outbound.of('ep-b', 'ui.rendered');
    expect(b, hasLength(2));
    expect(b.last['documentId'], 'status-card');
    expect(b.last['status'], 'rendered',
        reason: 'a queued document still reports rendered when it shows');
    expect(outbound.of('ep-a', 'ui.rendered').length, 2);

    for (final (_, message) in outbound.feedback) {
      expect(message.toString(), isNot(contains(hudScopeSeparator)));
    }
  });

  test('a fresh server session restarts the revision sequence', () async {
    router.endpointReady('ep-a', resumed: false);
    await router.handleInbound('ep-a', cardRenderJson(revision: 7));
    await pump();
    expect(outbound.of('ep-a', 'ui.rendered').last['status'], 'rendered');

    // The agent's server restarts and begins again at revision 1.
    router.endpointDisconnected('ep-a');
    router.endpointReady('ep-a', resumed: false);
    await router.handleInbound('ep-a', cardRenderJson(revision: 1));
    await pump();
    expect(outbound.of('ep-a', 'ui.rendered').last['status'], 'rendered');
    expect(
      arbiter.currentDocument!.documentId,
      endsWith('${hudScopeSeparator}status-card'),
    );
  });

  test('a fresh server session takes its orphaned documents down', () async {
    // C1 hardware (build 215): a TTL-less document from a dead server
    // session stayed current, so the restarted agent's new card queued
    // behind it forever and every ui.update hit a non-current document.
    router.endpointReady('ep-a', resumed: false);
    await router.handleInbound('ep-a', pagedTextJson(revision: 3));
    await pump();
    expect(arbiter.currentDocument!.documentId, endsWith('paged-doc'));

    router.endpointDisconnected('ep-a');
    router.endpointReady('ep-a', resumed: false);
    await pump();
    await router.handleInbound('ep-a', cardRenderJson(revision: 1));
    await router.handleInbound('ep-a', statTickJson(revision: 2));
    await pump();
    expect(arbiter.currentDocument!.documentId, endsWith('status-card'));
    final rendered = outbound.of('ep-a', 'ui.rendered');
    expect(rendered.last['status'], isNot('rejected'));
    expect(arbiter.queuedCount, 0);
  });

  test('every re-render of one document id is acknowledged', () async {
    router.endpointReady('ep-a', resumed: false);
    // Paced like the hardware stress run: each render completes before the
    // next arrives (renders that overlap share one acknowledgement).
    for (var i = 1; i <= 4; i++) {
      await router.handleInbound(
        'ep-a',
        cardRenderJson(revision: i, statText: 'Rebuild $i'),
      );
      await pumpEventQueue();
    }
    final rendered = outbound.of('ep-a', 'ui.rendered');
    expect(rendered, hasLength(4));
    expect(rendered.every((m) => m['status'] == 'rendered'), isTrue);
  });

  test('a resumed connection keeps its documents', () async {
    router.endpointReady('ep-a', resumed: false);
    await router.handleInbound('ep-a', pagedTextJson(revision: 3));
    await pump();
    router.endpointDisconnected('ep-a');
    router.endpointReady('ep-a', resumed: true);
    await pump();
    expect(arbiter.currentDocument!.documentId, endsWith('paged-doc'));
  });

  test('a resumed connection keeps the revision history', () async {
    router.endpointReady('ep-a', resumed: false);
    await router.handleInbound('ep-a', cardRenderJson(revision: 7));
    await pump();

    router.endpointDisconnected('ep-a');
    router.endpointReady('ep-a', resumed: true);
    // A replayed older event after resume is still stale.
    await router.handleInbound('ep-a', cardRenderJson(revision: 6));
    await pump();
    expect(outbound.of('ep-a', 'ui.rendered').last['status'], 'rejected');
  });

  test('revision sequences are per endpoint', () async {
    await router.handleInbound('ep-a', cardRenderJson(revision: 5));
    await router.handleInbound('ep-b', cardRenderJson(revision: 1));
    await pump();

    final b = outbound.feedback.where(
      (e) => e.$1 == 'ep-b' && e.$2['type'] == 'ui.rendered',
    );
    expect(b.where((e) => e.$2['status'] == 'rejected'), isEmpty);
    // ep-b's revision 1 was accepted (queued behind ep-a), not stale.
    expect(arbiter.queuedCount, 1);
    // ep-a itself still treats a lower revision as stale.
    await router.handleInbound('ep-a', cardRenderJson(revision: 4));
    expect(outbound.of('ep-a', 'ui.rendered').last['status'], 'rejected');
  });

  test(
    'decision resolved on glass is sent only to the owning endpoint',
    () async {
      await router.handleInbound('ep-a', decisionRequestJson(ttlSeconds: 30));
      final submitTime = clock;
      await pump();
      await driver.injectGesture(GestureKind.singleTap);
      await pump();

      expect(outbound.decisions.length, 1);
      final (endpointId, message, expiresAt) = outbound.decisions.single;
      expect(endpointId, 'ep-a');
      expect(message['type'], 'decision.response');
      expect(message['decisionId'], 'decision-1');
      expect(message['nonce'], 'nonce-1');
      expect(expiresAt, submitTime.add(const Duration(seconds: 30)));
      expect(outbound.feedback.where((e) => e.$1 == 'ep-b'), isEmpty);
    },
  );

  test(
    'slice mode off rejects HUD envelopes and never touches the driver',
    () async {
      router.attachArbiter(null);
      outbound.feedback.clear();
      final opsBefore = driver.operations.length;

      final envelopes = <Map<String, dynamic>>[
        cardRenderJson(),
        statTickJson(),
        clearJson('status-card'),
        decisionRequestJson(),
      ];
      for (final envelope in envelopes) {
        expect(await router.handleInbound('ep-a', envelope), isTrue);
      }
      final rendered = outbound.of('ep-a', 'ui.rendered');
      expect(rendered.length, 4);
      for (final message in rendered) {
        expect(message['status'], 'rejected');
        expect(
          (message['warnings']! as List).first,
          startsWith('sliceModeOff'),
        );
      }
      expect(driver.operations.length, opsBefore);

      expect(await router.handleInbound('ep-a', previewJson()), isTrue);
      expect(outbound.of('ep-a', 'ui.preview.result').length, 1);
      expect(previewed, <String>['preview-doc']);
      expect(driver.operations.length, opsBefore);
    },
  );

  test(
    'capabilities are sent on ready and on attach, not after disconnect',
    () async {
      router.attachArbiter(null);
      outbound.feedback.clear();

      router.endpointReady('ep-a');
      router.endpointReady('ep-b');
      final first = outbound.of('ep-a', 'ui.capabilities').single;
      expect(first['sliceMode'], isFalse);
      expect(first['contractRevision'], hudContractRevision);
      expect(first['components'], hudWireComponentTypes);

      router.endpointDisconnected('ep-b');
      outbound.feedback.clear();
      router.attachArbiter(arbiter);

      final a = outbound.of('ep-a', 'ui.capabilities').single;
      expect(a['sliceMode'], isTrue);
      expect(a['contractRevision'], hudContractRevision);
      expect(a['components'], hudWireComponentTypes);
      expect(outbound.of('ep-b', 'ui.capabilities'), isEmpty);
    },
  );

  test('removeEndpoint removes only that endpoint documents', () async {
    await router.handleInbound('ep-a', cardRenderJson());
    await router.handleInbound('ep-b', cardRenderJson());
    await router.handleInbound('ep-a', cardRenderJson(documentId: 'second'));
    await pump();
    expect(arbiter.queuedCount, 2);

    await router.removeEndpoint('ep-a');
    await pump();

    expect(router.endpointIds, <String>['ep-b']);
    expect(
      arbiter.currentDocument!.documentId,
      'h2${hudScopeSeparator}status-card',
    );
    expect(arbiter.queuedCount, 0);
  });

  test('a non-HUD type returns false and sends nothing', () async {
    final handled = await router.handleInbound('ep-a', <String, dynamic>{
      'type': 'message.progress',
      'payload': <String, Object>{'text': 'synthetic'},
    });
    expect(handled, isFalse);
    expect(outbound.feedback, isEmpty);
    expect(outbound.decisions, isEmpty);
  });

  test('a malformed HUD envelope is rejected with feedback', () async {
    final handled = await router.handleInbound('ep-a', <String, dynamic>{
      'type': 'ui.render',
      'documentId': 'broken-doc',
      'revision': 1,
    });
    expect(handled, isTrue);
    final message = outbound.of('ep-a', 'ui.rendered').single;
    expect(message['documentId'], 'broken-doc');
    expect(message['status'], 'rejected');
    expect(arbiter.currentDocument, isNull);
  });

  test('enqueueInbound keeps render before update for one endpoint', () async {
    router.enqueueInbound('ep-a', cardRenderJson());
    router.enqueueInbound('ep-a', statTickJson());
    for (var i = 0; i < 10; i++) {
      await pump();
    }

    final rendered = outbound.of('ep-a', 'ui.rendered');
    expect(rendered.length, 2);
    expect(rendered.map((m) => m['status']), everyElement('rendered'));
    expect(
      driver.lastOperationOfType(MockDriverOperationKind.updateText),
      isNotNull,
    );
  });

  test('a replacement arbiter routes renders to the owning endpoint', () async {
    router.attachArbiter(null);
    await arbiter.dispose();
    final (driver2, arbiter2) = await makeArbiter();
    addTearDown(() async {
      await arbiter2.dispose();
      await driver2.dispose();
    });
    outbound.feedback.clear();

    router.attachArbiter(arbiter2);
    await router.handleInbound('ep-b', cardRenderJson(documentId: 'fresh'));
    await pump();

    expect(arbiter2.currentDocument!.documentId, 'h1${hudScopeSeparator}fresh');
    final message = outbound.of('ep-b', 'ui.rendered').single;
    expect(message['documentId'], 'fresh');
    expect(message['status'], 'rendered');
    expect(outbound.of('ep-a', 'ui.rendered'), isEmpty);
  });

  test('a new arbiter restarts revision sequences', () async {
    await router.handleInbound('ep-a', cardRenderJson(revision: 3));
    await pump();
    expect(outbound.of('ep-a', 'ui.rendered').last['status'], 'rendered');

    router.attachArbiter(null);
    await arbiter.dispose();
    final (driver2, arbiter2) = await makeArbiter();
    addTearDown(() async {
      await arbiter2.dispose();
      await driver2.dispose();
    });
    router.attachArbiter(arbiter2);
    outbound.feedback.clear();

    await router.handleInbound('ep-a', cardRenderJson(revision: 3));
    await pump();
    final rendered = outbound.of('ep-a', 'ui.rendered').single;
    expect(rendered['status'], 'rendered');
    expect(rendered['documentId'], 'status-card');
    expect(arbiter2.currentDocument, isNotNull);
  });

  test('patch warnings never expose the endpoint id or scope', () async {
    final warnings = <String>[];
    final logs = <String>[];
    final (driver2, arbiter2) = await makeArbiter(onWarning: warnings.add);
    addTearDown(() async {
      await arbiter2.dispose();
      await driver2.dispose();
    });
    final local = _FakeOutbound();
    final scoped = HudBridgeRouter(
      outbound: local,
      now: () => clock,
      log: logs.add,
    );
    addTearDown(scoped.dispose);
    scoped.attachArbiter(arbiter2);

    await scoped.handleInbound('ep-a', cardRenderJson());
    await pump();
    await scoped.handleInbound('ep-a', <String, Object?>{
      'type': 'ui.update',
      'documentId': 'status-card',
      'revision': 2,
      'patches': <Map<String, Object>>[
        <String, Object>{'id': 'no-such-component', 'text': 'x'},
      ],
    });
    await scoped.handleInbound('ep-a', <String, Object?>{
      'type': 'ui.update',
      'documentId': 'status-card',
      'revision': 3,
      'patches': <Map<String, Object>>[
        <String, Object>{'id': 'head', 'text': 'x'},
      ],
    });
    await pump();

    final messages = [for (final (_, m) in local.feedback) m];
    expect(messages, isNotEmpty);
    // The patches must have produced warnings for this test to mean much.
    expect(
      messages.where((m) => (m['warnings'] as List?)?.isNotEmpty ?? false),
      isNotEmpty,
    );
    for (final (id, message) in local.feedback) {
      expect(id, 'ep-a');
      final encoded = jsonEncode(message);
      expect(encoded, isNot(contains(hudScopeSeparator)));
      expect(encoded, isNot(contains('ep-a')));
    }
    for (final line in [...logs, ...warnings]) {
      expect(line, isNot(contains('ep-a')));
      expect(line, isNot(contains('ep-b')));
    }
  });

  test('at most one preview is in flight per endpoint', () async {
    final gate = Completer<String>();
    var calls = 0;
    final logs = <String>[];
    final local = _FakeOutbound();
    final gated = HudBridgeRouter(
      outbound: local,
      now: () => clock,
      log: logs.add,
      preview: (document) {
        calls++;
        return calls == 1
            ? gate.future
            : Future<String>.value('/synthetic-tmp/preview.png');
      },
    );
    addTearDown(gated.dispose);

    gated.enqueueInbound('ep-a', previewJson());
    gated.enqueueInbound('ep-a', previewJson());
    await pump();
    expect(calls, 1);
    expect(logs.where((l) => l.contains('preview_dropped_busy')), hasLength(1));
    expect(local.of('ep-a', 'ui.preview.result'), isEmpty);

    gate.complete('/synthetic-tmp/preview.png');
    for (var i = 0; i < 5; i++) {
      await pump();
    }
    expect(local.of('ep-a', 'ui.preview.result'), hasLength(1));

    gated.enqueueInbound('ep-a', previewJson());
    for (var i = 0; i < 5; i++) {
      await pump();
    }
    expect(calls, 2);
    expect(local.of('ep-a', 'ui.preview.result'), hasLength(2));
    expect(logs.where((l) => l.contains('preview_dropped_busy')), hasLength(1));
  });

  test('router and client agree on the HUD type set', () {
    final types = <Object?>[
      'ui.render',
      'ui.update',
      'ui.clear',
      'ui.preview',
      'decision.request',
      'ui.rendered',
      'ui.capabilities',
      'ui.preview.result',
      'decision.response',
      'message.progress',
      'ui.bogus',
      null,
      7,
    ];
    for (final type in types) {
      expect(
        isHudWireType(type),
        isVoiceWebSocketHudType(type),
        reason: 'type $type',
      );
    }
    expect(isHudWireType('ui.render'), isTrue);
    expect(isHudWireType('ui.rendered'), isFalse);
  });
  test(
    'a delivery callback updates the receipt on the owning document only',
    () async {
      await router.handleInbound('ep-a', decisionRequestJson(ttlSeconds: 30));
      await router.handleInbound(
        'ep-b',
        decisionRequestJson(decisionId: 'decision-2', nonce: 'nonce-2'),
      );
      await pump();
      final scoped = arbiter.currentDocument!.documentId;
      await driver.injectGesture(GestureKind.singleTap);
      await pump();

      expect(outbound.deliveries, hasLength(1));
      final onDelivery = outbound.deliveries.single;
      expect(onDelivery, isNotNull);
      String shown() =>
          arbiter.currentLayout?.elements.map((e) => e.text).join(' ') ?? '';
      expect(arbiter.currentDocument!.documentId, scoped);
      expect(shown(), contains('Go · sending'));

      onDelivery!(true);
      await pump();
      expect(arbiter.currentDocument!.documentId, scoped);
      expect(shown(), contains('Go · sent'));
      // The other endpoint's queued decision was not touched.
      expect(arbiter.queuedCount, 1);
      expect(outbound.decisions.single.$1, 'ep-a');
    },
  );

  test('an undelivered callback shows not delivered', () async {
    await router.handleInbound('ep-a', decisionRequestJson(ttlSeconds: 30));
    await pump();
    await driver.injectGesture(GestureKind.singleTap);
    await pump();
    outbound.deliveries.single!(false);
    await pump();
    expect(
      arbiter.currentLayout!.elements.map((e) => e.text).join(' '),
      contains('Go · not delivered'),
    );
  });
}
