// Contract revision 8 on the wire: the `space` field, `ui.event`, the
// `deferred` and `muted` statuses, and the `spaces` section of
// `ui.capabilities`, driven through the bridge router.
import 'package:even_g2_r1_poc/src/glass/display_arbiter.dart';
import 'package:even_g2_r1_poc/src/glass/glass_capabilities.dart';
import 'package:even_g2_r1_poc/src/glass/glass_driver.dart';
import 'package:even_g2_r1_poc/src/glass/glass_gesture.dart';
import 'package:even_g2_r1_poc/src/glass/hud_bridge_router.dart';
import 'package:even_g2_r1_poc/src/glass/hud_document.dart';
import 'package:even_g2_r1_poc/src/glass/hud_template.dart';
import 'package:even_g2_r1_poc/src/glass/hud_wire.dart';
import 'package:even_g2_r1_poc/src/glass/mock/mock_glass_driver.dart';
import 'package:even_g2_r1_poc/src/glass/seed.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../tool/hud_e2e_scenarios.dart';

final class _FakeOutbound implements HudBridgeOutbound {
  final List<(String, Map<String, Object?>)> feedback =
      <(String, Map<String, Object?>)>[];

  @override
  void sendFeedback(String endpointId, Map<String, Object?> message) =>
      feedback.add((endpointId, message));

  @override
  void sendDecision(
    String endpointId,
    Map<String, Object?> message, {
    required DateTime expiresAt,
    void Function(bool delivered)? onDelivery,
  }) {}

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
  var seedRevision = 0;

  Future<void> pump() => Future<void>.delayed(Duration.zero);

  HudDocument home(SeedWidgetView? widget, int pending) {
    seedRevision += 1;
    return seedDocument(
      snapshot: SeedSnapshot(
        now: clock,
        glassesConnected: true,
        ringConnected: false,
        phoneReady: true,
        capturing: true,
        agentsConnected: 2,
        decisionsQueued: pending,
      ),
      widget: widget,
      nonce: 'seed-$seedRevision',
    );
  }

  InputEvent gesture(GestureKind kind) => InputEvent(
    kind: kind,
    surface: InputSurface.glassTemple,
    occurredAt: clock,
  );

  setUp(() async {
    clock = DateTime.utc(2026, 1, 1, 12);
    driver = MockGlassDriver(clock: () => DateTime.utc(2026, 1, 1, 12));
    await driver.connect(const GlassTarget(driverId: 'preview'));
    arbiter = DisplayArbiter(
      driver: driver,
      now: () => clock,
      homeBuilder: home,
    );
    arbiter.start();
    await pump();
    arbiter.refreshHome();
    await pump();
    outbound = _FakeOutbound();
    router = HudBridgeRouter(outbound: outbound, now: () => clock);
    router.attachArbiter(arbiter);
    outbound.feedback.clear();
  });

  tearDown(() async {
    await router.dispose();
    await arbiter.dispose();
    await driver.dispose();
  });

  group('contract revision 8', () {
    test('the revision is 10 and statuses include deferred and muted', () {
      expect(hudContractRevision, 10);
      expect(
        HudRenderStatus.values.map((status) => status.name),
        containsAll(<String>['deferred', 'muted']),
      );
    });

    test('space parses on the document and round-trips', () {
      final parsed =
          parseHudWireInbound(
                widgetRenderJson(documentId: 'w', title: 'T', value: 'V'),
              )!
              as UiRenderMessage;
      expect(parsed.document.space, HudSpace.glance);
      expect(hudDocumentToJson(parsed.document)['space'], 'glance');
    });

    test('an unknown space is a machine-readable rejection', () {
      final json = widgetRenderJson(documentId: 'w', title: 'T', value: 'V');
      (json['doc']! as Map<String, Object?>)['space'] = 'sideways';
      expect(
        () => parseHudWireInbound(json),
        throwsA(
          isA<HudWireException>().having(
            (e) => e.code,
            'code',
            HudWireErrorCode.malformed,
          ),
        ),
      );
    });

    test('a glance document with a decision is rejected at the wire', () {
      final json = decisionRequestJson();
      (json['doc']! as Map<String, Object?>)['space'] = 'glance';
      expect(() => parseHudWireInbound(json), throwsA(isA<HudWireException>()));
    });
  });

  group('capabilities', () {
    test(
      'report spaces with yours/other/none owners and widget limits',
      () async {
        await router.handleInbound('ep-a', cardRenderJson());
        await router.handleInbound(
          'ep-b',
          alertRenderJson(documentId: 'alert'),
        );
        await pump();
        router.endpointReady('ep-a', resumed: true);
        router.endpointReady('ep-b', resumed: true);
        final a = outbound.of('ep-a', 'ui.capabilities').last;
        final b = outbound.of('ep-b', 'ui.capabilities').last;
        expect(a['contractRevision'], 10);
        final aSpaces = a['spaces']! as Map<String, Object?>;
        final bSpaces = b['spaces']! as Map<String, Object?>;
        Object? owner(Map<String, Object?> spaces, String space) =>
            (spaces[space]! as Map<String, Object?>)['owner'];
        // ep-b's alert holds the display; ep-a's focus card waits.
        expect(owner(aSpaces, 'interrupt'), 'other');
        expect(owner(bSpaces, 'interrupt'), 'yours');
        expect(owner(aSpaces, 'focus'), 'none');
        expect(owner(aSpaces, 'glance'), 'none');
        final glance = aSpaces['glance']! as Map<String, Object?>;
        expect(glance['maxWidgetsPerEndpoint'], 8);
        expect(glance['maxWidgetsTotal'], 24);
        expect(glance['widgetRefreshMinMs'], 8000);
        expect(glance['widgetsOwned'], 0);
        // No preferences or templates configured: no effect, nothing owned.
        expect((a['preferences']! as Map)['effect'], 'none');
        expect((a['templates']! as Map)['owned'], isEmpty);
      },
    );

    test('with no arbiter every space is reported free', () {
      final json = hudCapabilitiesJson(
        sliceMode: false,
        capabilities: const GlassCapabilities(textPages: true),
      );
      final spaces = json['spaces']! as Map<String, Object?>;
      for (final space in <String>['interrupt', 'focus', 'glance']) {
        expect((spaces[space]! as Map)['owner'], 'none');
      }
    });
  });

  group('widgets over the wire', () {
    test(
      'the first widget renders, the next is deferred then rendered',
      () async {
        await router.handleInbound(
          'ep-a',
          widgetRenderJson(documentId: 'w1', title: 'One', value: 'a'),
        );
        await router.handleInbound(
          'ep-a',
          widgetRenderJson(documentId: 'w2', title: 'Two', value: 'b'),
        );
        await pump();
        final statuses = outbound
            .of('ep-a', 'ui.rendered')
            .map((m) => '${m['documentId']}:${m['status']}')
            .toList();
        // `rendered` follows the (asynchronous) render; `deferred` is instant.
        expect(
          statuses,
          unorderedEquals(<String>['w1:rendered', 'w2:deferred']),
        );

        arbiter.onGesture(gesture(GestureKind.swipeDown));
        await pump();
        final after = outbound
            .of('ep-a', 'ui.rendered')
            .map((m) => '${m['documentId']}:${m['status']}')
            .toList();
        expect(after.last, 'w2:rendered');
      },
    );

    test(
      'ui.event goes to the owning endpoint only, with unscoped ids',
      () async {
        await router.handleInbound(
          'ep-a',
          widgetRenderJson(documentId: 'wa', title: 'A', value: 'a'),
        );
        await router.handleInbound(
          'ep-b',
          widgetRenderJson(documentId: 'wb', title: 'B', value: 'b'),
        );
        await pump();
        arbiter.onGesture(gesture(GestureKind.swipeDown));
        await pump();
        arbiter.onGesture(gesture(GestureKind.singleTap));
        await pump();
        expect(outbound.of('ep-a', 'ui.event'), isEmpty);
        final events = outbound.of('ep-b', 'ui.event');
        expect(events.map((e) => e['kind']), <Object?>['widget_focus', 'open']);
        expect(events.every((e) => e['documentId'] == 'wb'), isTrue);
        for (final (_, message) in outbound.feedback) {
          expect(message.toString(), isNot(contains(hudScopeSeparator)));
        }
      },
    );

    test('a dismiss and a list open reach the owner as ui.event', () async {
      await router.handleInbound('ep-a', cardRenderJson());
      await pump();
      arbiter.onGesture(gesture(GestureKind.doubleTap));
      await pump();
      final events = outbound.of('ep-a', 'ui.event');
      expect(events.single['kind'], 'dismiss');
      expect(events.single['documentId'], 'status-card');
      expect(events.single.containsKey('elementId'), isFalse);
    });

    test(
      'a refresh inside 8 s reports deferred, then rendered when applied',
      () async {
        await router.handleInbound(
          'ep-a',
          widgetRenderJson(documentId: 'w1', title: 'One', value: 'a'),
        );
        await pump();
        outbound.feedback.clear();
        clock = clock.add(const Duration(seconds: 2));
        await router.handleInbound(
          'ep-a',
          widgetRenderJson(
            documentId: 'w1',
            title: 'One',
            value: 'b',
            revision: 2,
          ),
        );
        await pump();
        expect(outbound.of('ep-a', 'ui.rendered').last['status'], 'deferred');
        clock = clock.add(const Duration(seconds: 7));
        arbiter.flushWidgets(clock);
        await pump();
        expect(outbound.of('ep-a', 'ui.rendered').last['status'], 'rendered');
      },
    );

    test('a widget refresh by ui.update inside 8 s is deferred', () async {
      await router.handleInbound(
        'ep-a',
        widgetRenderJson(documentId: 'w1', title: 'One', value: 'a'),
      );
      await pump();
      outbound.feedback.clear();
      clock = clock.add(const Duration(seconds: 2));
      await router.handleInbound('ep-a', <String, Object?>{
        'type': 'ui.update',
        'documentId': 'w1',
        'revision': 2,
        'patches': <Map<String, Object>>[
          <String, Object>{'id': 'value', 'text': 'b'},
        ],
      });
      await pump();
      expect(outbound.of('ep-a', 'ui.rendered').last['status'], 'deferred');
    });

    test('a deferred widget update gets rendered when it lands', () async {
      await router.handleInbound(
        'ep-a',
        widgetRenderJson(documentId: 'w1', title: 'One', value: 'a'),
      );
      await pump();
      clock = clock.add(const Duration(seconds: 2));
      await router.handleInbound('ep-a', <String, Object?>{
        'type': 'ui.update',
        'documentId': 'w1',
        'revision': 2,
        'patches': <Map<String, Object>>[
          <String, Object>{'id': 'value', 'text': 'b'},
        ],
      });
      await pump();
      outbound.feedback.clear();
      clock = clock.add(const Duration(seconds: 7));
      arbiter.flushWidgets(clock);
      await pump();
      expect(outbound.of('ep-a', 'ui.rendered').single['status'], 'rendered');
    });

    test('a widget over the limit is rejected with a reason', () async {
      for (var i = 0; i < 9; i++) {
        await router.handleInbound(
          'ep-a',
          widgetRenderJson(documentId: 'w$i', title: 'T', value: '$i'),
        );
      }
      await pump();
      final last = outbound.of('ep-a', 'ui.rendered').last;
      expect(last['status'], 'rejected');
      expect((last['warnings']! as List).single, contains('space-limit'));
    });

    test(
      'a dismissed document inside the cool-down reports deferred',
      () async {
        await router.handleInbound('ep-a', cardRenderJson());
        await pump();
        arbiter.onGesture(gesture(GestureKind.doubleTap));
        await pump();
        outbound.feedback.clear();
        await router.handleInbound('ep-a', cardRenderJson(revision: 2));
        await pump();
        expect(outbound.of('ep-a', 'ui.rendered').single['status'], 'deferred');
      },
    );
  });

  group('every endpoint down', () {
    test('the last endpoint going down expires a pending decision', () async {
      router.endpointReady('ep-a', resumed: false);
      await router.handleInbound('ep-a', decisionRequestJson());
      await pump();
      expect(arbiter.pendingDecisionCount, 1);
      router.endpointDisconnected('ep-a');
      await pump();
      expect(arbiter.pendingDecisionCount, 0);
      final text = arbiter.currentDocument!.blocks
          .whereType<HudTextBlock>()
          .single
          .text;
      expect(text, 'Decision · expired');
    });

    test('another endpoint still up keeps the decision', () async {
      router.endpointReady('ep-a', resumed: false);
      router.endpointReady('ep-b', resumed: false);
      await router.handleInbound('ep-a', decisionRequestJson());
      await pump();
      router.endpointDisconnected('ep-b');
      await pump();
      expect(arbiter.pendingDecisionCount, 1);
    });
  });

  group('mock scenarios', () {
    test('templates saves a widget template then renders it twice', () async {
      final registry = HudTemplateRegistry();
      final templated = HudBridgeRouter(
        outbound: outbound,
        now: () => clock,
        templates: registry,
      )..attachArbiter(arbiter);
      addTearDown(templated.dispose);
      final script = hudScenarioScript('templates')!;
      expect(script.length, 3);
      for (final step in script) {
        await templated.handleInbound('ep-a', step.message);
        await pump();
      }
      expect(
        outbound.of('ep-a', 'ui.template.result').single['status'],
        'saved',
      );
      expect(registry.ownedBy('ep-a').single.name, 'count-widget');
      expect(arbiter.widgetCountFor('h1'), 2);
      final rendered = outbound.of('ep-a', 'ui.rendered');
      expect(rendered.map((m) => m['documentId']), containsAll(<String>[
        'widget-tickets',
        'widget-builds',
      ]));
      expect(
        rendered.map((m) => m['status']),
        isNot(contains('rejected')),
      );
    });

    test('home publishes three widgets then refreshes the first', () async {
      final script = hudScenarioScript('home', liveTicks: 3)!;
      expect(script.length, 6);
      for (final step in script) {
        await router.handleInbound('ep-a', step.message);
      }
      await pump();
      expect(arbiter.widgetCountFor('h1'), 3);
      // Refreshes arrived faster than the 8 s limit, so they coalesced.
      final statuses = outbound
          .of('ep-a', 'ui.rendered')
          .map((m) => m['status'])
          .toList();
      expect(statuses, contains('deferred'));
    });

    test('charts: figures, then a QR code, then a multi-select', () async {
      final script = hudScenarioScript('charts')!;
      expect(script.length, 4);
      Future<String?> after(int index) async {
        await router.handleInbound('ep-a', script[index].message);
        await pump();
        return arbiter.currentDocument?.documentId
            .split(hudScopeSeparator)
            .last;
      }

      expect(await after(0), 'charts-doc');
      expect(await after(1), 'charts-doc');
      await after(2);
      expect(await after(3), 'multi-doc');
      expect(
        outbound.of('ep-a', 'ui.rendered').map((m) => m['status']),
        isNot(contains('rejected')),
      );
    });

    test(
      'spaces: focus, then an alert over it, then back, then home',
      () async {
        final script = hudScenarioScript('spaces')!;
        Future<String?> after(int index) async {
          await router.handleInbound('ep-a', script[index].message);
          await pump();
          return arbiter.currentDocument?.documentId
              .split(hudScopeSeparator)
              .last;
        }

        expect(await after(0), 'status-card');
        expect(await after(1), 'alert-doc');
        expect(await after(2), 'status-card', reason: 'focus returns');
        expect(await after(3), seedDocumentId);
      },
    );
  });
}
