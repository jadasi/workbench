// Phase D1 shell contract: spaces, per-endpoint queues, the last-interacted
// endpoint, the dismiss cool-down, home-screen widgets (swipe navigation and
// the 8 s refresh limit), the seed's in-place updates, and ui.event.
import 'dart:typed_data';

import 'package:even_g2_r1_poc/src/glass/display_arbiter.dart';
import 'package:even_g2_r1_poc/src/glass/g2_driver.dart';
import 'package:even_g2_r1_poc/src/glass/g2_page_plan.dart';
import 'package:even_g2_r1_poc/src/glass/glass_driver.dart';
import 'package:even_g2_r1_poc/src/glass/glass_gesture.dart';
import 'package:even_g2_r1_poc/src/glass/hud_compiler.dart';
import 'package:even_g2_r1_poc/src/glass/hud_document.dart';
import 'package:even_g2_r1_poc/src/glass/hud_tokens.dart';
import 'package:even_g2_r1_poc/src/glass/mock/mock_glass_driver.dart';
import 'package:even_g2_r1_poc/src/glass/seed.dart';
import 'package:flutter_test/flutter_test.dart';

HudElementId id(String value) => HudElementId.parse(value);

Future<void> pump() => Future<void>.delayed(Duration.zero);

String scoped(String endpoint, String documentId) =>
    '$endpoint$hudScopeSeparator$documentId';

HudDocument textDoc(
  String documentId, {
  HudSpace? space,
  HudPriority priority = HudPriority.p2Standard,
  String text = 'hello',
  Duration? ttl,
  String blockId = 't',
}) => HudDocument(
  documentId: documentId,
  priority: priority,
  space: space,
  ttl: ttl,
  blocks: <HudBlock>[HudTextBlock(elementId: id(blockId), text: text)],
);

HudDocument listDoc(String documentId) => HudDocument(
  documentId: documentId,
  blocks: <HudBlock>[
    HudListBlock(
      elementId: id('l'),
      items: <HudListItem>[
        HudListItem(itemId: id('one'), text: 'One'),
        HudListItem(itemId: id('two'), text: 'Two'),
      ],
    ),
  ],
);

HudDocument widgetDoc(String documentId, String text) =>
    textDoc(documentId, space: HudSpace.glance, text: text, blockId: 'v');

HudDocument choiceDoc(String documentId, {HudSpace? space, Duration? ttl}) =>
    HudDocument(
      documentId: documentId,
      space: space,
      ttl: ttl,
      blocks: <HudBlock>[
        HudChoiceBlock(
          elementId: id('c'),
          prompt: 'Send it?',
          options: <HudChoiceOption>[
            HudChoiceOption(optionId: id('yes'), label: 'Yes'),
            HudChoiceOption(optionId: id('no'), label: 'No'),
          ],
          decisionId: 'd-$documentId',
        ),
      ],
    );

InputEvent gesture(GestureKind kind, DateTime at) =>
    InputEvent(kind: kind, surface: InputSurface.glassTemple, occurredAt: at);

void main() {
  late MockGlassDriver driver;
  late DateTime clock;
  late List<String> warnings;
  late DisplayArbiter arbiter;
  late int seedRevision;
  late bool capturing;

  HudDocument home(SeedWidgetView? widget, int pending) {
    seedRevision += 1;
    return seedDocument(
      snapshot: SeedSnapshot(
        now: clock,
        glassesConnected: true,
        ringConnected: false,
        phoneReady: true,
        capturing: capturing,
        agentsConnected: 1,
        decisionsQueued: pending,
      ),
      widget: widget,
      nonce: 'seed-$seedRevision',
    );
  }

  setUp(() async {
    clock = DateTime.utc(2026, 1, 1, 12, 30);
    seedRevision = 0;
    capturing = true;
    // The driver keeps its own fixed clock so the lease never lapses while
    // the test moves the arbiter's clock.
    driver = MockGlassDriver(clock: () => DateTime.utc(2026, 1, 1, 12));
    await driver.connect(const GlassTarget(driverId: 'mock'));
    warnings = <String>[];
    arbiter = DisplayArbiter(
      driver: driver,
      now: () => clock,
      onWarning: warnings.add,
      homeBuilder: home,
      maxQueued: 3,
    );
    arbiter.start();
    await pump();
    arbiter.refreshHome();
    await pump();
  });

  tearDown(() async {
    await arbiter.dispose();
    await driver.dispose();
  });

  String? shown() => arbiter.currentDocument?.documentId;

  int renderCount() => driver.operations
      .where((op) => op.kind == MockDriverOperationKind.renderPage)
      .length;

  int updateCount() => driver.operations
      .where((op) => op.kind == MockDriverOperationKind.updateText)
      .length;

  group('spaces', () {
    test('the seed is the home when nothing else is shown', () {
      expect(shown(), seedDocumentId);
    });

    test(
      'a focus document preempts the seed, even at ambient priority',
      () async {
        final outcome = arbiter.submit(
          textDoc(scoped('h1', 'a'), priority: HudPriority.p3Ambient),
        );
        await pump();
        expect(outcome, HudSubmitOutcome.rendering);
        expect(shown(), scoped('h1', 'a'));
      },
    );

    test(
      'interrupt beats focus; focus does not displace an interrupt',
      () async {
        arbiter.submit(textDoc(scoped('h1', 'work')));
        await pump();
        final alert = arbiter.submit(
          textDoc(scoped('h2', 'alert'), space: HudSpace.interrupt),
        );
        await pump();
        expect(alert, HudSubmitOutcome.rendering);
        expect(shown(), scoped('h2', 'alert'));
        final focus = arbiter.submit(textDoc(scoped('h1', 'work2')));
        expect(focus, HudSubmitOutcome.queued);
        expect(shown(), scoped('h2', 'alert'));
      },
    );

    test(
      'an explicit focus space clamps a p0 priority below interrupts',
      () async {
        arbiter.submit(
          textDoc(
            scoped('h1', 'work'),
            space: HudSpace.focus,
            priority: HudPriority.p0Interrupt,
          ),
        );
        await pump();
        final alert = arbiter.submit(
          textDoc(
            scoped('h2', 'alert'),
            space: HudSpace.interrupt,
            priority: HudPriority.p2Standard,
          ),
        );
        expect(alert, HudSubmitOutcome.rendering);
        expect(shown(), scoped('h2', 'alert'));
      },
    );

    test(
      'a decision is always an interrupt, whatever space it names',
      () async {
        arbiter.submit(textDoc(scoped('h1', 'work')));
        await pump();
        final decision = choiceDoc(scoped('h2', 'ask'), space: HudSpace.focus);
        expect(decision.effectiveSpace, HudSpace.interrupt);
        expect(arbiter.submit(decision), HudSubmitOutcome.rendering);
        expect(shown(), scoped('h2', 'ask'));
      },
    );

    test('a decision cannot be a glance widget', () {
      expect(
        () => choiceDoc('d', space: HudSpace.glance),
        throwsA(isA<HudValidationException>()),
      );
    });

    test('a preempted focus surface returns when the interrupt ends', () async {
      arbiter.submit(textDoc(scoped('h1', 'work')));
      await pump();
      arbiter.submit(textDoc(scoped('h2', 'alert'), space: HudSpace.interrupt));
      await pump();
      arbiter.dismiss(scoped('h2', 'alert'));
      await pump();
      expect(shown(), scoped('h1', 'work'));
    });

    test(
      'replacing the current document at a stronger tier leaves no copy',
      () async {
        arbiter.submit(textDoc(scoped('h1', 'doc')));
        await pump();
        arbiter.submit(textDoc(scoped('h1', 'doc'), space: HudSpace.interrupt));
        await pump();
        expect(arbiter.queuedCount, 0);
      },
    );

    test('a displaced decision keeps its original deadline', () async {
      final start = clock;
      arbiter.submit(
        choiceDoc(scoped('h1', 'ask'), ttl: const Duration(seconds: 30)),
      );
      await pump();
      clock = start.add(const Duration(seconds: 10));
      arbiter.submit(
        textDoc(
          scoped('h2', 'alert'),
          space: HudSpace.interrupt,
          priority: HudPriority.p0Interrupt,
        ),
      );
      await pump();
      expect(arbiter.pendingDecisionCount, 1, reason: 'still waiting');
      // The alert clears after the decision's deadline (t0 + 30 s).
      clock = start.add(const Duration(seconds: 35));
      arbiter.dismiss(scoped('h2', 'alert'));
      await pump();
      expect(shown(), seedDocumentId, reason: 'the decision must not return');
      expect(arbiter.pendingDecisionCount, 0);
    });

    test('a displaced decision returns with the time it had left', () async {
      final start = clock;
      arbiter.submit(
        choiceDoc(scoped('h1', 'ask'), ttl: const Duration(seconds: 30)),
      );
      await pump();
      clock = start.add(const Duration(seconds: 10));
      arbiter.submit(
        textDoc(
          scoped('h2', 'alert'),
          space: HudSpace.interrupt,
          priority: HudPriority.p0Interrupt,
        ),
      );
      await pump();
      clock = start.add(const Duration(seconds: 20));
      arbiter.dismiss(scoped('h2', 'alert'));
      await pump();
      expect(shown(), scoped('h1', 'ask'));
      expect(
        arbiter.currentLayout!.expiresAt,
        start.add(const Duration(seconds: 30)),
        reason: 'counted from the original submission, not from the return',
      );
    });

    test('a queued document counts its lifetime from submission', () async {
      final start = clock;
      arbiter.submit(textDoc(scoped('h1', 'current')));
      await pump();
      arbiter.submit(
        textDoc(scoped('h2', 'waiting'), ttl: const Duration(seconds: 30)),
      );
      clock = start.add(const Duration(seconds: 10));
      arbiter.dismiss(scoped('h1', 'current'));
      await pump();
      expect(
        arbiter.currentLayout!.expiresAt,
        start.add(const Duration(seconds: 30)),
      );
    });

    test('the seed returns when an agent surface ends', () async {
      arbiter.submit(textDoc(scoped('h1', 'a')));
      await pump();
      arbiter.dismiss(scoped('h1', 'a'));
      await pump();
      expect(shown(), seedDocumentId);
    });
  });

  group('per-endpoint queues', () {
    test('overflow on one endpoint never evicts another endpoint', () async {
      arbiter.submit(textDoc(scoped('h1', 'current')));
      await pump();
      arbiter.submit(textDoc(scoped('h2', 'b1')));
      for (var i = 0; i < 5; i++) {
        arbiter.submit(textDoc(scoped('h1', 'a$i')));
      }
      // maxQueued is 3 per endpoint: h1 keeps 3, h2 keeps its one.
      expect(arbiter.queuedCount, 4);
    });

    test('the endpoint the wearer last touched is served first', () async {
      arbiter.submit(listDoc(scoped('h2', 'mine')));
      await pump();
      arbiter.onGesture(gesture(GestureKind.swipeDown, clock));
      await pump();
      expect(arbiter.lastInteractedEndpoint, 'h2');
      // Another endpoint queues first, then the touched endpoint.
      arbiter.submit(textDoc(scoped('h1', 'older')));
      clock = clock.add(const Duration(seconds: 1));
      arbiter.submit(textDoc(scoped('h2', 'newer')));
      arbiter.dismiss(scoped('h2', 'mine'));
      await pump();
      expect(shown(), scoped('h2', 'newer'));
    });

    test(
      'without an interaction the older queued document goes first',
      () async {
        arbiter.submit(textDoc(scoped('h3', 'current')));
        await pump();
        arbiter.submit(textDoc(scoped('h1', 'older')));
        clock = clock.add(const Duration(seconds: 1));
        arbiter.submit(textDoc(scoped('h2', 'newer')));
        arbiter.dismiss(scoped('h3', 'current'));
        await pump();
        expect(shown(), scoped('h1', 'older'));
      },
    );
  });

  group('last-interacted endpoint wins a space', () {
    Future<void> touchH2() async {
      arbiter.submit(listDoc(scoped('h2', 'touch')));
      arbiter.submit(textDoc(scoped('h1', 'held')));
      await pump();
      arbiter.onGesture(gesture(GestureKind.swipeDown, clock));
      arbiter.dismiss(scoped('h2', 'touch'));
      await pump();
      expect(shown(), scoped('h1', 'held'));
      expect(arbiter.lastInteractedEndpoint, 'h2');
    }

    test(
      'its newest request takes the space; the displaced one waits',
      () async {
        await touchH2();
        final outcome = arbiter.submit(textDoc(scoped('h2', 'mine')));
        await pump();
        expect(outcome, HudSubmitOutcome.rendering);
        expect(shown(), scoped('h2', 'mine'));
        expect(arbiter.queuedCount, 1, reason: 'h1 keeps its place');
        arbiter.dismiss(scoped('h2', 'mine'));
        await pump();
        expect(shown(), scoped('h1', 'held'));
      },
    );

    test('an endpoint the wearer did not touch queues', () async {
      await touchH2();
      final outcome = arbiter.submit(textDoc(scoped('h3', 'other')));
      expect(outcome, HudSubmitOutcome.queued);
      expect(shown(), scoped('h1', 'held'));
    });

    test('without any interaction a second endpoint queues', () async {
      arbiter.submit(textDoc(scoped('h1', 'held')));
      await pump();
      final outcome = arbiter.submit(textDoc(scoped('h2', 'other')));
      expect(outcome, HudSubmitOutcome.queued);
    });

    test('a pending decision is never displaced by a tie', () async {
      await touchH2();
      arbiter.submit(choiceDoc(scoped('h1', 'ask')));
      await pump();
      arbiter.submit(choiceDoc(scoped('h2', 'ask2')));
      await pump();
      expect(shown(), scoped('h1', 'ask'));
    });
  });

  group('dismiss cool-down', () {
    test('a wearer dismiss keeps the same documentId out for 60 s', () async {
      arbiter.submit(textDoc(scoped('h1', 'note')));
      await pump();
      arbiter.onGesture(gesture(GestureKind.doubleTap, clock));
      await pump();
      expect(shown(), seedDocumentId);

      clock = clock.add(const Duration(seconds: 59));
      final early = arbiter.submit(textDoc(scoped('h1', 'note')));
      expect(early, HudSubmitOutcome.deferred);
      expect(shown(), seedDocumentId);

      clock = clock.add(const Duration(seconds: 2));
      final late = arbiter.submit(textDoc(scoped('h1', 'note')));
      await pump();
      expect(late, HudSubmitOutcome.rendering);
      expect(shown(), scoped('h1', 'note'));
    });

    test('a different documentId is not held back', () async {
      arbiter.submit(textDoc(scoped('h1', 'note')));
      await pump();
      arbiter.onGesture(gesture(GestureKind.doubleTap, clock));
      await pump();
      final other = arbiter.submit(textDoc(scoped('h1', 'other')));
      expect(other, HudSubmitOutcome.rendering);
    });

    test('an agent clear starts no cool-down', () async {
      arbiter.submit(textDoc(scoped('h1', 'note')));
      await pump();
      arbiter.dismiss(scoped('h1', 'note'));
      await pump();
      expect(
        arbiter.submit(textDoc(scoped('h1', 'note'))),
        HudSubmitOutcome.rendering,
      );
    });

    test('a decision is never held back by a dismiss', () async {
      arbiter.submit(choiceDoc(scoped('h1', 'ask')));
      await pump();
      arbiter.onGesture(gesture(GestureKind.doubleTap, clock));
      await pump();
      expect(shown(), seedDocumentId);
      expect(
        arbiter.submit(choiceDoc(scoped('h1', 'ask'))),
        HudSubmitOutcome.rendering,
      );
    });

    test('the cool-down is the owner-confirmed 60 s token', () {
      expect(HudTokens.dismissCooldownMs, 60000);
    });
  });

  group('home-screen widgets', () {
    test('widgets show only on the home screen, one at a time', () async {
      arbiter.submit(textDoc(scoped('h1', 'work')));
      await pump();
      final outcome = arbiter.submit(widgetDoc(scoped('h1', 'w1'), 'first'));
      expect(outcome, HudSubmitOutcome.deferred);
      expect(shown(), scoped('h1', 'work'));
      arbiter.dismiss(scoped('h1', 'work'));
      await pump();
      expect(shown(), seedDocumentId);
      final texts = arbiter.currentDocument!.blocks
          .whereType<HudTextBlock>()
          .map((block) => block.text);
      expect(texts, contains('first'));
    });

    test('the first widget renders on the home screen at once', () async {
      final outcome = arbiter.submit(widgetDoc(scoped('h1', 'w1'), 'first'));
      await pump();
      expect(outcome, HudSubmitOutcome.rendering);
      expect(arbiter.selectedWidgetId, scoped('h1', 'w1'));
    });

    test('a second widget is deferred; swipes move between widgets', () async {
      arbiter.submit(widgetDoc(scoped('h1', 'w1'), 'first'));
      await pump();
      final second = arbiter.submit(widgetDoc(scoped('h1', 'w2'), 'second'));
      await pump();
      expect(second, HudSubmitOutcome.deferred);
      expect(arbiter.selectedWidgetId, scoped('h1', 'w1'));

      arbiter.onGesture(gesture(GestureKind.swipeDown, clock));
      await pump();
      expect(arbiter.selectedWidgetId, scoped('h1', 'w2'));
      arbiter.onGesture(gesture(GestureKind.swipeUp, clock));
      await pump();
      expect(arbiter.selectedWidgetId, scoped('h1', 'w1'));
      // Cycles in both directions; nothing rotates by itself.
      arbiter.onGesture(gesture(GestureKind.swipeUp, clock));
      await pump();
      expect(arbiter.selectedWidgetId, scoped('h1', 'w2'));
    });

    test('widgets belong to projects: one endpoint owns several', () async {
      for (var i = 0; i < 3; i++) {
        arbiter.submit(widgetDoc(scoped('h1', 'p$i'), 'item $i'));
      }
      arbiter.submit(widgetDoc(scoped('h2', 'x'), 'other'));
      expect(arbiter.widgetCount, 4);
      expect(arbiter.widgetCountFor('h1'), 3);
      expect(arbiter.widgetCountFor('h2'), 1);
    });

    test(
      'tap opens the shown widget; the wearer touched its endpoint',
      () async {
        final events = <ArbiterEvent>[];
        final sub = arbiter.events.listen(events.add);
        arbiter.submit(widgetDoc(scoped('h1', 'w1'), 'first'));
        await pump();
        arbiter.onGesture(gesture(GestureKind.singleTap, clock));
        await pump();
        expect(events.single.kind, 'open');
        expect(events.single.documentId, scoped('h1', 'w1'));
        expect(arbiter.lastInteractedEndpoint, 'h1');
        await sub.cancel();
      },
    );

    test('double-tap on the home screen does nothing', () async {
      arbiter.submit(widgetDoc(scoped('h1', 'w1'), 'first'));
      await pump();
      final total = renderCount() + updateCount();
      final events = <ArbiterEvent>[];
      final sub = arbiter.events.listen(events.add);
      arbiter.onGesture(gesture(GestureKind.doubleTap, clock));
      await pump();
      expect(renderCount() + updateCount(), total, reason: 'no rebuild');
      expect(shown(), seedDocumentId);
      expect(events, isEmpty);
      await sub.cancel();
    });

    test('a swipe reports widget_focus to the newly shown widget', () async {
      final events = <ArbiterEvent>[];
      final sub = arbiter.events.listen(events.add);
      arbiter.submit(widgetDoc(scoped('h1', 'w1'), 'first'));
      arbiter.submit(widgetDoc(scoped('h2', 'w2'), 'second'));
      await pump();
      arbiter.onGesture(gesture(GestureKind.swipeDown, clock));
      await pump();
      expect(events.single.kind, 'widget_focus');
      expect(events.single.documentId, scoped('h2', 'w2'));
      await sub.cancel();
    });

    test('a widget refresh is limited to one per 8 s and coalesces', () async {
      expect(HudTokens.widgetRefreshMinMs, 8000);
      arbiter.submit(widgetDoc(scoped('h1', 'w1'), 'v0'));
      await pump();
      final base = renderCount() + updateCount();

      clock = clock.add(const Duration(seconds: 3));
      expect(
        arbiter.submit(widgetDoc(scoped('h1', 'w1'), 'v1')),
        HudSubmitOutcome.deferred,
      );
      clock = clock.add(const Duration(seconds: 2));
      expect(
        arbiter.submit(widgetDoc(scoped('h1', 'w1'), 'v2')),
        HudSubmitOutcome.deferred,
      );
      await pump();
      expect(renderCount() + updateCount(), base, reason: 'nothing sent yet');

      // Not due yet at 7 s, due at 8 s: only the latest value lands.
      clock = clock.add(const Duration(seconds: 2));
      arbiter.flushWidgets(clock);
      await pump();
      expect(renderCount() + updateCount(), base);
      clock = clock.add(const Duration(seconds: 3));
      arbiter.flushWidgets(clock);
      await pump();
      final texts = arbiter.currentDocument!.blocks
          .whereType<HudTextBlock>()
          .map((block) => block.text)
          .toList();
      expect(texts, contains('v2'));
      expect(texts, isNot(contains('v1')));
      // One refresh reached the glasses: the 8 s window restarted.
      expect(
        arbiter.submit(widgetDoc(scoped('h1', 'w1'), 'v3')),
        HudSubmitOutcome.deferred,
      );
    });

    test('a refresh after 8 s applies immediately, in place', () async {
      arbiter.submit(widgetDoc(scoped('h1', 'w1'), 'v0'));
      await pump();
      final renders = renderCount();
      clock = clock.add(const Duration(seconds: 9));
      final outcome = arbiter.submit(widgetDoc(scoped('h1', 'w1'), 'v1'));
      await pump();
      expect(outcome, HudSubmitOutcome.rendering);
      expect(renderCount(), renders, reason: 'same shape: text update only');
      expect(
        driver.lastOperationOfType(MockDriverOperationKind.updateText),
        isNotNull,
      );
    });

    test('limits: 8 widgets per endpoint, 24 in total', () async {
      for (var i = 0; i < 8; i++) {
        expect(
          arbiter.submit(widgetDoc(scoped('h1', 'w$i'), 'x')),
          isNot(HudSubmitOutcome.rejected),
        );
      }
      expect(
        arbiter.submit(widgetDoc(scoped('h1', 'w8'), 'x')),
        HudSubmitOutcome.rejected,
      );
      for (final endpoint in <String>['h2', 'h3']) {
        for (var i = 0; i < 8; i++) {
          arbiter.submit(widgetDoc(scoped(endpoint, 'w$i'), 'x'));
        }
      }
      expect(arbiter.widgetCount, 24);
      expect(
        arbiter.submit(widgetDoc(scoped('h4', 'w0'), 'x')),
        HudSubmitOutcome.rejected,
      );
      // Replacing an existing widget is not a new one.
      clock = clock.add(const Duration(seconds: 9));
      expect(
        arbiter.submit(widgetDoc(scoped('h1', 'w0'), 'y')),
        isNot(HudSubmitOutcome.rejected),
      );
    });

    test(
      'a widget may not use the seed\'s reserved ids or grow large',
      () async {
        expect(
          arbiter.submit(
            textDoc(
              scoped('h1', 'w'),
              space: HudSpace.glance,
              blockId: 'seed-status',
            ),
          ),
          HudSubmitOutcome.rejected,
        );
        final many = HudDocument(
          documentId: scoped('h1', 'big'),
          space: HudSpace.glance,
          blocks: <HudBlock>[
            for (var i = 0; i < HudTokens.widgetMaxBlocks + 1; i++)
              HudTextBlock(elementId: id('b$i'), text: 'x'),
          ],
        );
        expect(arbiter.submit(many), HudSubmitOutcome.rejected);
      },
    );

    test('clearing a widget removes it; ttl expires it', () async {
      arbiter.submit(widgetDoc(scoped('h1', 'w1'), 'first'));
      arbiter.submit(
        textDoc(
          scoped('h1', 'w2'),
          space: HudSpace.glance,
          blockId: 'v',
          ttl: const Duration(seconds: 5),
        ),
      );
      expect(arbiter.widgetCount, 2);
      arbiter.dismiss(scoped('h1', 'w1'));
      expect(arbiter.widgetCount, 1);
      arbiter.checkExpiry(clock.add(const Duration(seconds: 6)));
      expect(arbiter.widgetCount, 0);
    });

    test('dismissMatching frees a queued document\'s replay key', () async {
      HudDocument nonced(String documentId) => HudDocument(
        documentId: documentId,
        nonce: 'n1',
        blocks: <HudBlock>[HudTextBlock(elementId: id('t'), text: 'hi')],
      );
      arbiter.submit(textDoc(scoped('h1', 'first')));
      await pump();
      expect(
        arbiter.submit(nonced(scoped('h1', 'second'))),
        HudSubmitOutcome.queued,
      );
      arbiter.dismissMatching((documentId) => documentId.startsWith('h1'));
      await pump();
      // The endpoint restarted and sends the same document and nonce again:
      // the old replay key must not swallow it.
      expect(
        arbiter.submit(nonced(scoped('h1', 'second'))),
        isNot(HudSubmitOutcome.ignored),
      );
    });

    test('dismissMatching removes an endpoint\'s widgets only', () async {
      arbiter.submit(widgetDoc(scoped('h1', 'w1'), 'a'));
      arbiter.submit(widgetDoc(scoped('h2', 'w1'), 'b'));
      arbiter.dismissMatching((documentId) => documentId.startsWith('h1'));
      expect(arbiter.widgetCountFor('h1'), 0);
      expect(arbiter.widgetCountFor('h2'), 1);
    });

    test(
      'widget content is announced once, when it reaches the glasses',
      () async {
        final renders = <ArbiterRender>[];
        final sub = arbiter.renders.listen(renders.add);
        arbiter.submit(widgetDoc(scoped('h1', 'w1'), 'first'));
        await pump();
        final shownEvents = renders
            .where((r) => r.reason == ArbiterRenderReason.widgetShown)
            .toList();
        expect(shownEvents, hasLength(1));
        expect(shownEvents.single.document!.documentId, scoped('h1', 'w1'));
        await sub.cancel();
      },
    );
  });

  group('seed updates in place', () {
    test('a clock tick is a text update, never a rebuild', () async {
      final renders = renderCount();
      final updates = updateCount();
      clock = clock.add(const Duration(minutes: 1));
      arbiter.refreshHome();
      await pump();
      expect(renderCount(), renders);
      expect(updateCount(), updates + 1);
      final status = arbiter.currentDocument!.blocks
          .whereType<HudTextBlock>()
          .firstWhere((b) => b.elementId.value == seedStatusElementId);
      expect(status.text, startsWith('12:31\n'));
    });

    test('a capture change is a text update', () async {
      final renders = renderCount();
      capturing = false;
      arbiter.refreshHome();
      await pump();
      expect(renderCount(), renders);
      final status = arbiter.currentDocument!.blocks
          .whereType<HudTextBlock>()
          .firstWhere((b) => b.elementId.value == seedStatusElementId);
      expect(status.text, contains('Mics off'));
    });

    test('an unchanged seed sends nothing', () async {
      final total = renderCount() + updateCount();
      arbiter.refreshHome();
      await pump();
      expect(renderCount() + updateCount(), total);
    });

    test('a refresh never replaces an agent surface', () async {
      arbiter.submit(textDoc(scoped('h1', 'work')));
      await pump();
      arbiter.refreshHome();
      await pump();
      expect(shown(), scoped('h1', 'work'));
    });

    test('the seed shows no agent text', () {
      final texts = arbiter.currentDocument!.blocks
          .whereType<HudTextBlock>()
          .map((b) => b.text)
          .join('|');
      expect(texts, contains('12:30'));
      expect(texts, contains('Mics streaming · 1 connected · 0 queued'));
      final footer = arbiter.currentDocument!.blocks
          .whereType<HudFooterBlock>()
          .single;
      expect(footer.source, seedGenericReachHint);
    });
  });

  group('every endpoint down', () {
    test(
      'a pending decision is shown as expired, queued ones dropped',
      () async {
        arbiter.submit(choiceDoc(scoped('h1', 'ask')));
        await pump();
        arbiter.submit(choiceDoc(scoped('h2', 'ask2')));
        expect(arbiter.pendingDecisionCount, 2);
        arbiter.expirePendingDecisions();
        await pump();
        expect(arbiter.queuedCount, 0);
        final text = arbiter.currentDocument!.blocks
            .whereType<HudTextBlock>()
            .single
            .text;
        expect(text, 'Decision · expired');
        expect(arbiter.pendingDecisionCount, 0);
      },
    );
  });

  g2SeedTests();

  group('wearer events', () {
    test(
      'a dismiss is reported to the owner, a decision dismiss is not',
      () async {
        final events = <ArbiterEvent>[];
        final sub = arbiter.events.listen(events.add);
        arbiter.submit(textDoc(scoped('h1', 'note')));
        await pump();
        arbiter.onGesture(gesture(GestureKind.doubleTap, clock));
        await pump();
        expect(events.map((e) => e.kind), <String>['dismiss']);
        arbiter.submit(choiceDoc(scoped('h1', 'ask')));
        await pump();
        arbiter.onGesture(gesture(GestureKind.doubleTap, clock));
        await pump();
        expect(events, hasLength(1));
        await sub.cancel();
      },
    );

    test('a list tap reports open with the item id', () async {
      final events = <ArbiterEvent>[];
      final sub = arbiter.events.listen(events.add);
      arbiter.submit(listDoc(scoped('h1', 'menu')));
      await pump();
      arbiter.onGesture(gesture(GestureKind.singleTap, clock));
      await pump();
      expect(events.single.kind, 'open');
      expect(events.single.elementId, 'one');
      await sub.cancel();
    });

    test('paging reports page', () async {
      final events = <ArbiterEvent>[];
      final sub = arbiter.events.listen(events.add);
      arbiter.submit(
        HudDocument(
          documentId: scoped('h1', 'long'),
          blocks: <HudBlock>[
            HudTextBlock(
              elementId: id('t'),
              text: List.generate(30, (i) => 'line $i').join('\n'),
            ),
          ],
        ),
      );
      await pump();
      arbiter.onGesture(gesture(GestureKind.swipeDown, clock));
      await pump();
      expect(events.map((e) => e.kind), contains('page'));
      await sub.cancel();
    });
  });
}

/// Records page writes; the G2 seed path is firmware text.
final class _CountingSink implements G2PageSink {
  final List<G2SinkPage> pages = <G2SinkPage>[];
  int plans = 0;

  @override
  Future<void> showPage(G2SinkPage page) async => pages.add(page);

  @override
  Future<void> showPlan(G2PagePlan plan, List<Uint8List> bitmaps) async =>
      plans += 1;

  @override
  Future<void> showImage(G2SinkImage image) async {}

  @override
  Future<void> clearPage() async {}
}

void g2SeedTests() {
  group('seed on the G2 profile', () {
    SeedSnapshot at(int minute, {bool capturing = true}) => SeedSnapshot(
      now: DateTime(2026, 1, 1, 12, minute),
      glassesConnected: true,
      ringConnected: true,
      phoneReady: true,
      capturing: capturing,
      agentsConnected: 2,
      decisionsQueued: 0,
      glassesBatteryLevel: 88,
    );

    test('a tick keeps every container id and rectangle', () {
      final compiler = HudCompiler(profile: g2DriverProfile);
      final first = compiler.compile(
        seedDocument(snapshot: at(30), nonce: 'a'),
        now: DateTime(2026, 1, 1, 12, 30),
      );
      final second = compiler.compile(
        seedDocument(snapshot: at(31, capturing: false), nonce: 'b'),
        now: DateTime(2026, 1, 1, 12, 31),
      );
      expect(second.pageCount, first.pageCount);
      expect(
        second.elements.map(
          (e) => (
            e.elementId,
            e.rect.column,
            e.rect.row,
            e.rect.columnSpan,
            e.rect.rowSpan,
          ),
        ),
        first.elements.map(
          (e) => (
            e.elementId,
            e.rect.column,
            e.rect.row,
            e.rect.columnSpan,
            e.rect.rowSpan,
          ),
        ),
      );
    });

    test('the glasses driver accepts the tick as an in-place update', () async {
      final sink = _CountingSink();
      // The raster seed has its own tests (g2_seed_plan_test.dart); a null
      // paint here exercises the text-seed fallback.
      final g2 = G2GlassDriver(sink: sink, paintSeed: (layout, page) async => null);
      await g2.connect(const GlassTarget(driverId: 'g2'));
      final lease = await g2.acquireLease(
        holderId: 'test',
        duration: const Duration(seconds: 30),
      );
      final compiler = HudCompiler(profile: g2DriverProfile);
      await g2.renderPage(
        compiler.compile(
          seedDocument(snapshot: at(30), nonce: 'a'),
          now: DateTime(2026, 1, 1, 12, 30),
        ),
        leaseId: lease.lease!.leaseId,
      );
      final result = await g2.updateText(
        seedStatusElementId,
        '12:31\nGlasses on 88% · Ring on · Phone on\nMics streaming · 2 connected · 0 queued',
        leaseId: lease.lease!.leaseId,
      );
      expect(result.status, GlassOperationStatus.appliedInPlace);
      expect(sink.pages.last.text, contains('12:31'));
      await g2.dispose();
    });
  });
}
