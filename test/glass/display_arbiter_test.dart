import 'dart:async';

import 'package:even_g2_r1_poc/src/glass/display_arbiter.dart';
import 'package:even_g2_r1_poc/src/glass/glass_capabilities.dart';
import 'package:even_g2_r1_poc/src/glass/glass_driver.dart';
import 'package:even_g2_r1_poc/src/glass/glass_gesture.dart';
import 'package:even_g2_r1_poc/src/glass/hud_document.dart';
import 'package:even_g2_r1_poc/src/glass/hud_patch.dart';
import 'package:even_g2_r1_poc/src/glass/hud_wire.dart';
import 'package:even_g2_r1_poc/src/glass/mock/mock_glass_driver.dart';
import 'package:even_g2_r1_poc/src/glass/page_layout.dart';
import 'package:flutter_test/flutter_test.dart';

HudElementId id(String value) => HudElementId.parse(value);

/// Lets pending microtasks (lease acquisition, driver events) settle.
Future<void> pump() => Future<void>.delayed(Duration.zero);

HudDocument choiceDoc({
  String documentId = 'choice-doc',
  String? nonce,
  HudPriority priority = HudPriority.p2Standard,
  Duration? ttl,
  String decisionId = 'decision-1',
}) {
  return HudDocument(
    documentId: documentId,
    nonce: nonce,
    priority: priority,
    ttl: ttl,
    title: 'Choice',
    blocks: <HudBlock>[
      HudChoiceBlock(
        elementId: id('c'),
        prompt: 'Send it?',
        options: <HudChoiceOption>[
          HudChoiceOption(optionId: id('yes'), label: 'Yes'),
          HudChoiceOption(optionId: id('no'), label: 'No'),
        ],
        decisionId: decisionId,
      ),
    ],
  );
}

HudDocument textDoc({
  String documentId = 'text-doc',
  String? nonce,
  HudPriority priority = HudPriority.p2Standard,
  Duration? ttl,
  int lines = 3,
}) {
  return HudDocument(
    documentId: documentId,
    nonce: nonce,
    priority: priority,
    ttl: ttl,
    blocks: <HudBlock>[
      HudTextBlock(
        elementId: id('t'),
        text: List.generate(lines, (i) => 'line $i').join('\n'),
      ),
    ],
  );
}

HudDocument confirmDoc({
  String documentId = 'confirm-doc',
  String? nonce,
  HudRisk risk = HudRisk.low,
  String decisionId = 'decision-9',
  Duration? ttl,
}) {
  return HudDocument(
    documentId: documentId,
    nonce: nonce,
    ttl: ttl,
    blocks: <HudBlock>[
      HudConfirmBlock(
        elementId: id('c'),
        prompt: 'Delete everything?',
        decisionId: decisionId,
        risk: risk,
      ),
    ],
  );
}

void main() {
  late MockGlassDriver driver;
  late DateTime clock;
  late List<String> warnings;
  late DisplayArbiter arbiter;

  setUp(() async {
    clock = DateTime.utc(2026, 1, 1, 12);
    driver = MockGlassDriver(clock: () => clock);
    await driver.connect(const GlassTarget(driverId: 'mock'));
    warnings = <String>[];
    arbiter = DisplayArbiter(
      driver: driver,
      now: () => clock,
      onWarning: warnings.add,
    );
    arbiter.start();
    await pump(); // lease acquisition settles
  });

  tearDown(() async {
    await arbiter.dispose();
    await driver.dispose();
  });

  group('basic rendering', () {
    test('acquires a lease on start and renders the first document', () {
      expect(arbiter.lease, isNotNull);
      arbiter.submit(textDoc());
      expect(arbiter.currentLayout, isNotNull);
      expect(driver.currentLayout, isNotNull);
      expect(driver.lastOperationOfType(MockDriverOperationKind.renderPage),
          isNotNull);
    });

    test('renders without a lease only when the driver does not enforce',
        () async {
      final unleased = MockGlassDriver(
        enforceLeases: false,
        clock: () => clock,
      );
      await unleased.connect(const GlassTarget(driverId: 'mock'));
      final bare = DisplayArbiter(
        driver: unleased,
        now: () => clock,
        onWarning: warnings.add,
      );
      bare.start();
      bare.submit(textDoc());
      await pumpEventQueue();
      expect(unleased.currentLayout, isNotNull);
      bare.dispose();
      await unleased.dispose();
    });

    test('emits render events with the initial reason', () async {
      final renders = <ArbiterRender>[];
      final subscription = arbiter.renders.listen(renders.add);
      arbiter.submit(textDoc());
      await pump();
      expect(renders, hasLength(1));
      expect(renders.single.reason, ArbiterRenderReason.initial);
      await subscription.cancel();
    });

    test('ignores submissions before start', () {
      final fresh = DisplayArbiter(
        driver: driver,
        now: () => clock,
        onWarning: warnings.add,
      );
      fresh.submit(textDoc());
      expect(warnings, isNotEmpty);
      expect(fresh.currentLayout, isNull);
      fresh.dispose();
    });
  });

  group('dedupe and replacement', () {
    test('ignores duplicate (documentId, nonce) submissions', () {
      arbiter.submit(textDoc(documentId: 'doc', nonce: 'n1'));
      arbiter.submit(textDoc(documentId: 'doc', nonce: 'n1'));
      expect(warnings, contains('duplicate submission ignored: doc#n1'));
      expect(
        driver.operations
            .where((op) => op.kind == MockDriverOperationKind.renderPage),
        hasLength(1),
      );
    });

    test('re-renders without a nonce are never deduped', () async {
      // C1 hardware (build 216): nonce-less ui.render documents all shared
      // the key `id#`, so 119 of 120 rebuilds were ignored.
      final renders = <ArbiterRender>[];
      final subscription = arbiter.renders.listen(renders.add);
      for (var i = 0; i < 5; i++) {
        arbiter.submit(textDoc(documentId: 'doc', lines: 2 + i % 2));
      }
      await pump();
      expect(renders, hasLength(5));
      expect(
        warnings.where((w) => w.startsWith('duplicate submission')),
        isEmpty,
      );
      await subscription.cancel();
    });

    test('same documentId with a new nonce replaces in place', () async {
      final renders = <ArbiterRender>[];
      final subscription = arbiter.renders.listen(renders.add);
      arbiter.submit(textDoc(documentId: 'doc', nonce: 'n1', lines: 2));
      arbiter.submit(textDoc(documentId: 'doc', nonce: 'n2', lines: 3));
      await pump();
      expect(renders, hasLength(2));
      expect(renders.last.reason, ArbiterRenderReason.replacement);
      await subscription.cancel();
    });
  });

  group('priority and queueing', () {
    test('higher priority preempts the current document', () async {
      final renders = <ArbiterRender>[];
      final subscription = arbiter.renders.listen(renders.add);
      arbiter.submit(textDoc(documentId: 'standard', priority: HudPriority.p2Standard));
      arbiter.submit(textDoc(documentId: 'urgent', priority: HudPriority.p1Urgent));
      await pump();
      expect(arbiter.currentDocument!.documentId, 'urgent');
      expect(renders.last.reason, ArbiterRenderReason.preemption);
      await subscription.cancel();
    });

    test('lower priority documents queue instead of preempting', () {
      arbiter.submit(textDoc(documentId: 'standard', priority: HudPriority.p2Standard));
      arbiter.submit(textDoc(documentId: 'ambient', priority: HudPriority.p3Ambient));
      expect(arbiter.currentDocument!.documentId, 'standard');
      expect(arbiter.queuedCount, 1);
    });

    test('queue is bounded and drops the lowest-priority tail', () {
      final bounded = DisplayArbiter(
        driver: driver,
        now: () => clock,
        maxQueued: 2,
        onWarning: warnings.add,
      );
      bounded.start();
      bounded.submit(textDoc(documentId: 'standard', priority: HudPriority.p2Standard));
      for (var i = 0; i < 5; i++) {
        bounded.submit(textDoc(
          documentId: 'ambient-$i',
          priority: HudPriority.p3Ambient,
        ));
      }
      expect(bounded.queuedCount, 2);
      expect(
        warnings.any((warning) => warning.contains('queue overflow')),
        isTrue,
      );
      bounded.dispose();
    });

    test('resubmitting a queued document replaces its queue slot', () {
      arbiter.submit(textDoc(documentId: 'standard', priority: HudPriority.p2Standard));
      arbiter.submit(textDoc(documentId: 'ambient', priority: HudPriority.p3Ambient));
      arbiter.submit(textDoc(documentId: 'ambient', priority: HudPriority.p3Ambient));
      expect(arbiter.queuedCount, 1);
    });
  });

  group('expiry', () {
    test('TTL expiry falls back to the fallback document', () async {
      final fallback = textDoc(documentId: 'fallback');
      final withFallback = DisplayArbiter(
        driver: driver,
        now: () => clock,
        fallbackDocument: fallback,
        onWarning: warnings.add,
      );
      withFallback.start();
      await pump();
      final renders = <ArbiterRender>[];
      final subscription = withFallback.renders.listen(renders.add);
      withFallback.submit(
        textDoc(documentId: 'short', ttl: const Duration(seconds: 5)),
      );
      await pump();
      clock = clock.add(const Duration(seconds: 6));
      withFallback.checkExpiry(clock);
      await pump();
      expect(withFallback.currentDocument!.documentId, 'fallback');
      expect(renders.last.reason, ArbiterRenderReason.expiryFallback);
      await subscription.cancel();
      withFallback.dispose();
    });

    test('TTL expiry clears the page when there is no fallback', () async {
      arbiter.submit(
        textDoc(documentId: 'short', ttl: const Duration(seconds: 5)),
      );
      await pump();
      clock = clock.add(const Duration(seconds: 6));
      arbiter.checkExpiry(clock);
      await pump();
      expect(arbiter.currentDocument, isNull);
      expect(driver.currentLayout, isNull);
      expect(driver.lastOperationOfType(MockDriverOperationKind.clearPage),
          isNotNull);
    });

    test('a decision block TTL cancels the decision before document TTL',
        () async {
      // The compiler folds the decision block's own TTL into the layout's
      // expiresAt, so the decision cancels at its own deadline even when
      // the document would live longer.
      arbiter.submit(
        HudDocument(
          documentId: 'decision-ttl',
          ttl: const Duration(minutes: 5),
          title: 'Choice',
          blocks: <HudBlock>[
            HudChoiceBlock(
              elementId: id('c'),
              prompt: 'Send it?',
              options: <HudChoiceOption>[
                HudChoiceOption(optionId: id('yes'), label: 'Yes'),
                HudChoiceOption(optionId: id('no'), label: 'No'),
              ],
              decisionId: 'decision-1',
              ttl: const Duration(seconds: 10),
            ),
          ],
        ),
      );
      await pump();
      expect(arbiter.currentDocument, isNotNull);

      clock = clock.add(const Duration(seconds: 11));
      arbiter.checkExpiry(clock);
      await pump();
      expect(arbiter.currentDocument, isNull);
      expect(arbiter.currentDecisionNonce, isNull);
    });

    test('decision responses carry the block nonce for correlation',
        () async {
      final decisions = <ArbiterDecision>[];
      final sub = arbiter.decisions.listen(decisions.add);
      addTearDown(sub.cancel);
      arbiter.submit(
        HudDocument(
          documentId: 'nonce-doc',
          nonce: 'doc-nonce',
          title: 'Choice',
          blocks: <HudBlock>[
            HudChoiceBlock(
              elementId: id('c'),
              prompt: 'Send it?',
              options: <HudChoiceOption>[
                HudChoiceOption(optionId: id('yes'), label: 'Yes'),
                HudChoiceOption(optionId: id('no'), label: 'No'),
              ],
              decisionId: 'decision-1',
              nonce: 'decision-nonce',
            ),
          ],
        ),
      );
      await pump();
      expect(arbiter.currentDecisionNonce, 'decision-nonce');

      final tap = InputEvent(
        kind: GestureKind.singleTap,
        surface: InputSurface.glassTemple,
        occurredAt: clock,
      );
      arbiter.onGesture(tap);
      await pump();

      expect(decisions, hasLength(1));
      expect(decisions.single.decisionId, 'decision-1');
      expect(decisions.single.nonce, 'decision-nonce');
    });

    test('a decision without a block nonce reports a null nonce', () async {
      final decisions = <ArbiterDecision>[];
      final sub = arbiter.decisions.listen(decisions.add);
      addTearDown(sub.cancel);
      arbiter.submit(choiceDoc());
      await pump();
      expect(arbiter.currentDecisionNonce, isNull);

      final tap = InputEvent(
        kind: GestureKind.singleTap,
        surface: InputSurface.glassTemple,
        occurredAt: clock,
      );
      arbiter.onGesture(tap);
      await pump();

      expect(decisions, hasLength(1));
      expect(decisions.single.nonce, isNull);
    });

    test('expired queue entries are pruned', () {
      arbiter.submit(textDoc(documentId: 'standard', priority: HudPriority.p2Standard));
      arbiter.submit(
        textDoc(
          documentId: 'doomed',
          priority: HudPriority.p3Ambient,
          ttl: const Duration(seconds: 2),
        ),
      );
      expect(arbiter.queuedCount, 1);
      clock = clock.add(const Duration(seconds: 3));
      arbiter.checkExpiry(clock);
      expect(arbiter.queuedCount, 0);
    });
  });

  group('gestures', () {
    test('swipe moves selection and recompiles with selectionMove reason',
        () async {
      final renders = <ArbiterRender>[];
      final subscription = arbiter.renders.listen(renders.add);
      arbiter.submit(choiceDoc());
      await pump();
      expect(arbiter.currentLayout!.elementById('c')!.focusItemId, 'yes');

      arbiter.onGesture(
        InputEvent(
          kind: GestureKind.swipeDown,
          surface: InputSurface.glassTemple,
          occurredAt: clock,
        ),
      );
      await pump();
      expect(arbiter.currentLayout!.elementById('c')!.focusItemId, 'no');
      expect(renders.last.reason, ArbiterRenderReason.selectionMove);
      await subscription.cancel();
    });

    test('selection moves across the full item list, not just the window',
        () {
      arbiter.submit(
        HudDocument(
          documentId: 'long-list',
          blocks: <HudBlock>[
            HudListBlock(
              elementId: id('l'),
              items: <HudListItem>[
                for (var i = 1; i <= 10; i++)
                  HudListItem(itemId: id('i$i'), text: 'item $i'),
              ],
            ),
          ],
        ),
      );
      // First item focused; two steps down still lands inside the list.
      arbiter.onGesture(
        InputEvent(
          kind: GestureKind.swipeDown,
          surface: InputSurface.glassTemple,
          occurredAt: clock,
        ),
      );
      arbiter.onGesture(
        InputEvent(
          kind: GestureKind.swipeDown,
          surface: InputSurface.glassTemple,
          occurredAt: clock,
        ),
      );
      expect(arbiter.currentLayout!.elementById('l')!.focusItemId, 'i3');
    });

    test('single tap on a choice emits a decision', () async {
      final decisions = <ArbiterDecision>[];
      final subscription = arbiter.decisions.listen(decisions.add);
      arbiter.submit(choiceDoc());
      await pump();
      arbiter.onGesture(
        InputEvent(
          kind: GestureKind.singleTap,
          surface: InputSurface.glassTemple,
          occurredAt: clock,
        ),
      );
      await pump();
      expect(decisions, hasLength(1));
      expect(decisions.single.decisionId, 'decision-1');
      expect(decisions.single.choiceId, 'yes');
      expect(decisions.single.confirmed, isFalse);
      await subscription.cancel();
    });

    test('confirm decisions require moving focus to confirm', () async {
      final decisions = <ArbiterDecision>[];
      final subscription = arbiter.decisions.listen(decisions.add);
      arbiter.submit(
        HudDocument(
          documentId: 'confirm-doc',
          blocks: <HudBlock>[
            HudConfirmBlock(elementId: id('c'), prompt: 'Delete?', decisionId: 'd9'),
          ],
        ),
      );
      await pump();
      // Default focus is cancel: tapping confirms nothing.
      arbiter.onGesture(
        InputEvent(
          kind: GestureKind.singleTap,
          surface: InputSurface.glassTemple,
          occurredAt: clock,
        ),
      );
      await pump();
      expect(decisions.single.choiceId, 'c-cancel');
      expect(decisions.single.confirmed, isFalse);
      // One answer per decision: the receipt replaced it, so ask again.
      expect(
        arbiter.currentLayout!.elements.map((e) => e.text).join(' '),
        contains('Cancel · sending'),
      );
      arbiter.submit(
        HudDocument(
          documentId: 'confirm-doc',
          nonce: 'ask-again',
          blocks: <HudBlock>[
            HudConfirmBlock(elementId: id('c'), prompt: 'Delete?', decisionId: 'd9'),
          ],
        ),
      );
      await pump();

      // Move focus to confirm, then tap.
      arbiter.onGesture(
        InputEvent(
          kind: GestureKind.swipeDown,
          surface: InputSurface.glassTemple,
          occurredAt: clock,
        ),
      );
      await pump();
      arbiter.onGesture(
        InputEvent(
          kind: GestureKind.singleTap,
          surface: InputSurface.glassTemple,
          occurredAt: clock,
        ),
      );
      await pump();
      expect(decisions, hasLength(2));
      expect(decisions.last.choiceId, 'c-confirm');
      expect(decisions.last.confirmed, isTrue);
      await subscription.cancel();
    });

    test('double tap dismisses to the fallback', () async {
      final fallback = textDoc(documentId: 'fallback');
      final withFallback = DisplayArbiter(
        driver: driver,
        now: () => clock,
        fallbackDocument: fallback,
        onWarning: warnings.add,
      );
      withFallback.start();
      await pump();
      withFallback.submit(choiceDoc());
      await pump();
      withFallback.onGesture(
        InputEvent(
          kind: GestureKind.doubleTap,
          surface: InputSurface.glassTemple,
          occurredAt: clock,
        ),
      );
      await pump();
      expect(withFallback.currentDocument!.documentId, 'fallback');
      withFallback.dispose();
    });

    test('gestures from the driver event stream reach arbitration', () async {
      arbiter.submit(choiceDoc());
      await pump();
      await driver.injectGesture(GestureKind.swipeDown);
      await pump();
      expect(arbiter.currentLayout!.elementById('c')!.focusItemId, 'no');
    });

    test('gestures without a rendered layout are ignored', () {
      arbiter.onGesture(
        InputEvent(
          kind: GestureKind.singleTap,
          surface: InputSurface.glassTemple,
          occurredAt: clock,
        ),
      );
      expect(warnings, isEmpty);
    });
  });

  group('paging', () {
    test('swipe down advances the visible page', () async {
      arbiter.submit(textDoc(lines: 20));
      await pump();
      expect(arbiter.currentLayout!.pageCount, greaterThan(1));
      expect(arbiter.visiblePageIndex, 0);
      arbiter.onGesture(
        InputEvent(
          kind: GestureKind.swipeDown,
          surface: InputSurface.glassTemple,
          occurredAt: clock,
        ),
      );
      await pump();
      expect(arbiter.visiblePageIndex, 1);
      expect(driver.visiblePageIndex, 1);
    });

    test('swipe up does not go below page zero', () async {
      arbiter.submit(textDoc(lines: 20));
      await pump();
      arbiter.onGesture(
        InputEvent(
          kind: GestureKind.swipeUp,
          surface: InputSurface.glassTemple,
          occurredAt: clock,
        ),
      );
      await pump();
      expect(arbiter.visiblePageIndex, 0);
    });
  });

  group('hold-to-focus and the high-risk gate (design system §6 v3.1)', () {
    late List<ArbiterDecision> decisions;
    late StreamSubscription<ArbiterDecision> decisionSub;

    InputEvent tap() => InputEvent(
      kind: GestureKind.singleTap,
      surface: InputSurface.glassTemple,
      occurredAt: clock,
    );

    InputEvent hold() => InputEvent(
      kind: GestureKind.longPress,
      surface: InputSurface.glassTemple,
      occurredAt: clock,
    );

    InputEvent swipeDown() => InputEvent(
      kind: GestureKind.swipeDown,
      surface: InputSurface.glassTemple,
      occurredAt: clock,
    );

    setUp(() {
      decisions = <ArbiterDecision>[];
      decisionSub = arbiter.decisions.listen(decisions.add);
    });

    tearDown(() async {
      await decisionSub.cancel();
    });

    // A hold-capable profile: the compiler emits the primary gesture branch
    // (hold = focus, swipe = pages) instead of the degraded swipe-selection.
    Future<DisplayArbiter> holdCapableArbiter() async {
      final profile = GlassDeviceProfile(
        deviceId: 'hold-test',
        displayName: 'Hold HUD',
        metrics: DeviceMetrics(columnCount: 48, rowCount: 8),
        capabilities: GlassCapabilities(
          textPages: true,
          choiceGestures: true,
          holdGestures: true,
        ),
      );
      final holdDriver = MockGlassDriver(profile: profile, clock: () => clock);
      await holdDriver.connect(const GlassTarget(driverId: 'hold-test'));
      final holdArbiter = DisplayArbiter(
        driver: holdDriver,
        now: () => clock,
        onWarning: warnings.add,
      );
      holdArbiter.start();
      await pump();
      addTearDown(() async {
        await holdArbiter.dispose();
        await holdDriver.dispose();
      });
      return holdArbiter;
    }

    test('hold moves focus to confirm and arms the decision', () async {
      final holdArbiter = await holdCapableArbiter();
      holdArbiter.submit(confirmDoc(risk: HudRisk.high));
      await pump();

      holdArbiter.onGesture(hold());
      await pump();
      expect(
        holdArbiter.currentLayout!.elementById('c')!.focusItemId,
        'c-confirm',
      );
    });

    test('hold-then-tap answers a high-risk confirm', () async {
      final holdArbiter = await holdCapableArbiter();
      final holdDecisions = <ArbiterDecision>[];
      final holdSub = holdArbiter.decisions.listen(holdDecisions.add);
      addTearDown(holdSub.cancel);
      holdArbiter.submit(confirmDoc(risk: HudRisk.high));
      await pump();

      holdArbiter.onGesture(hold());
      await pump();
      holdArbiter.onGesture(tap());
      await pump();

      expect(holdDecisions, hasLength(1));
      expect(holdDecisions.single.decisionId, 'decision-9');
      expect(holdDecisions.single.choiceId, 'c-confirm');
      expect(holdDecisions.single.confirmed, isTrue);
    });

    test('a stray tap on a high-risk confirm is ignored', () async {
      arbiter.submit(confirmDoc(risk: HudRisk.high));
      await pump();

      arbiter.onGesture(tap());
      await pump();

      expect(decisions, isEmpty);
      expect(
        warnings,
        contains('high-risk tap ignored without hold-to-focus: decision-9'),
      );
    });

    test('a low-risk confirm answers on a single tap', () async {
      arbiter.submit(confirmDoc(risk: HudRisk.low));
      await pump();

      arbiter.onGesture(tap());
      await pump();

      expect(decisions, hasLength(1));
      expect(decisions.single.decisionId, 'decision-9');
    });

    test('one swipe alone does not satisfy the degraded-branch gate',
        () async {
      arbiter.submit(confirmDoc(risk: HudRisk.high));
      await pump();

      arbiter.onGesture(swipeDown());
      await pump();
      arbiter.onGesture(tap());
      await pump();

      expect(decisions, isEmpty);
    });

    test('two consecutive swipes satisfy the degraded-branch gate', () async {
      arbiter.submit(confirmDoc(risk: HudRisk.high));
      await pump();

      arbiter.onGesture(swipeDown());
      await pump();
      arbiter.onGesture(swipeDown());
      await pump();
      arbiter.onGesture(tap());
      await pump();

      expect(decisions, hasLength(1));
      expect(decisions.single.confirmed, isTrue);
    });

    test('two swipes stamp the armed state for the cursor ring', () async {
      // Hold is reserved for a future menu (owner, 2026-12-20): the swipe
      // streak arms, and pixel drivers draw the armed cursor from the
      // layout. One swipe never shows armed.
      arbiter.submit(confirmDoc(risk: HudRisk.high));
      await pump();
      arbiter.onGesture(swipeDown());
      await pump();
      expect(arbiter.currentLayout?.armedDecisionId, isNull);
      arbiter.onGesture(swipeDown());
      await pump();
      expect(arbiter.currentLayout?.armedDecisionId, 'decision-9');
    });

    test('an ignored tap breaks the swipe streak', () async {
      arbiter.submit(confirmDoc(risk: HudRisk.high));
      await pump();

      arbiter.onGesture(swipeDown());
      await pump();
      arbiter.onGesture(tap()); // ignored: resets the streak
      await pump();
      arbiter.onGesture(swipeDown());
      await pump();
      arbiter.onGesture(tap()); // streak is 1 again: still ignored
      await pump();

      expect(decisions, isEmpty);
    });

    test('a document replacement disarms a claimed decision', () async {
      arbiter.submit(confirmDoc(risk: HudRisk.high));
      await pump();
      arbiter.onGesture(hold());
      await pump();

      // Replacement renders the same decision again: the claim ends with the
      // previous layout, so a tap alone cannot answer.
      arbiter.submit(confirmDoc(risk: HudRisk.high, nonce: 'next'));
      await pump();
      arbiter.onGesture(tap());
      await pump();

      expect(decisions, isEmpty);
    });

    test('expiry disarms a claimed decision', () async {
      arbiter.submit(
        confirmDoc(risk: HudRisk.high, ttl: const Duration(seconds: 5)),
      );
      await pump();
      arbiter.onGesture(hold());
      await pump();

      arbiter.checkExpiry(clock.add(const Duration(seconds: 6)));
      await pump();

      arbiter.submit(confirmDoc(risk: HudRisk.high, documentId: 'fresh'));
      await pump();
      arbiter.onGesture(tap());
      await pump();

      expect(decisions, isEmpty);
    });
  });

  group('ui.update patches', () {
    UiUpdateMessage update({
      String documentId = 'text-doc',
      int revision = 2,
      required List<HudWirePatch> patches,
    }) => UiUpdateMessage(
      documentId: documentId,
      revision: revision,
      patches: patches,
    );

    HudDocument boundDoc() => HudDocument(
      documentId: 'bound-doc',
      dataModel: const {
        'metrics': {'temp': 42},
      },
      binds: const {'temp': 'metrics.temp'},
      blocks: <HudBlock>[
        HudTextBlock(elementId: id('temp'), text: '42'),
      ],
    );

    test('a text patch updates in place without rebuilding the page',
        () async {
      arbiter.submit(textDoc());
      await pump();
      final rendersBefore =
          driver.operations
              .where((op) => op.kind == MockDriverOperationKind.renderPage)
              .length;

      final outcome = await arbiter.applyUpdate(
        update(patches: [
          const HudComponentTextPatch(componentId: 't', text: 'tick'),
        ]),
      );
      await pump();

      expect(outcome.applied, isTrue);
      expect(outcome.warnings, isEmpty);
      expect(outcome.textUpdates, [
        const HudTextUpdate(elementId: 't', text: 'tick'),
      ]);
      final updateOp =
          driver.lastOperationOfType(MockDriverOperationKind.updateText);
      expect(updateOp, isNotNull);
      expect(updateOp!.detail, contains('element=t'));
      // The page was never rebuilt: no new renderPage operation.
      expect(
        driver.operations
            .where((op) => op.kind == MockDriverOperationKind.renderPage)
            .length,
        rendersBefore,
      );
      // The current document advanced, so later patches see the new state.
      final text = arbiter.currentDocument!.blocks.single as HudTextBlock;
      expect(text.text, 'tick');
    });

    test('a data patch re-resolves bound components through updateText',
        () async {
      arbiter.submit(boundDoc());
      await pump();

      final outcome = await arbiter.applyUpdate(
        update(
          documentId: 'bound-doc',
          patches: [const HudDataPatch(path: 'metrics.temp', value: 43)],
        ),
      );
      await pump();

      expect(outcome.applied, isTrue);
      expect(outcome.textUpdates, [
        const HudTextUpdate(elementId: 'temp', text: '43'),
      ]);
      expect(
        driver.lastOperationOfType(MockDriverOperationKind.updateText)!.detail,
        contains('element=temp'),
      );
      final temp =
          arbiter.currentDocument!.blocks.single as HudTextBlock;
      expect(temp.text, '43');
    });

    test('an update for a non-current document is a no-op with a warning',
        () async {
      arbiter.submit(textDoc());
      await pump();

      final outcome = await arbiter.applyUpdate(
        update(
          documentId: 'other-doc',
          patches: [
            const HudComponentTextPatch(componentId: 't', text: 'x'),
          ],
        ),
      );
      await pump();

      expect(outcome.applied, isFalse);
      expect(
        driver.lastOperationOfType(MockDriverOperationKind.updateText),
        isNull,
      );
      expect(
        warnings.any((warning) => warning.contains('non-current')),
        isTrue,
      );
      // The current document did not move.
      expect(arbiter.currentDocument!.documentId, 'text-doc');
    });

    test('a driver rejection becomes a warning but the model still advances',
        () async {
      arbiter.submit(textDoc());
      await pump();
      final longLine = 'x' * 100; // far beyond the 48-column metric

      final outcome = await arbiter.applyUpdate(
        update(patches: [
          const HudComponentTextPatch(componentId: 't', text: 'ignored'),
          HudComponentTextPatch(componentId: 't', text: longLine),
        ]),
      );
      await pump();

      expect(outcome.applied, isTrue);
      expect(
        outcome.warnings.map((warning) => warning.code),
        contains(HudPatchWarningCode.driverUpdateRejected),
      );
      // Only the fitting patch reached the driver as accepted.
      expect(outcome.textUpdates, hasLength(1));
      expect(outcome.textUpdates.single.text, 'ignored');
      // The document model still advanced to the last patch's text; the
      // next full render would show it.
      final text = arbiter.currentDocument!.blocks.single as HudTextBlock;
      expect(text.text, longLine);
    });

    test('an unknown component warns without touching the driver', () async {
      arbiter.submit(textDoc());
      await pump();

      final outcome = await arbiter.applyUpdate(
        update(patches: [
          const HudComponentTextPatch(componentId: 'ghost', text: 'x'),
        ]),
      );
      await pump();

      expect(outcome.applied, isTrue);
      expect(outcome.warnings.single.code,
          HudPatchWarningCode.unknownComponent);
      expect(
        driver.lastOperationOfType(MockDriverOperationKind.updateText),
        isNull,
      );
    });

    test('an empty patch list applies without driver traffic', () async {
      arbiter.submit(textDoc());
      await pump();
      final rendersBefore =
          driver.operations
              .where((op) => op.kind == MockDriverOperationKind.renderPage)
              .length;

      final outcome = await arbiter.applyUpdate(
        update(revision: 3, patches: const []),
      );
      await pump();

      expect(outcome.applied, isTrue);
      expect(outcome.textUpdates, isEmpty);
      expect(outcome.warnings, isEmpty);
      expect(arbiter.currentDocument!.revision, 3);
      expect(
        driver.operations
            .where((op) => op.kind == MockDriverOperationKind.renderPage)
            .length,
        rendersBefore,
      );
    });
  });

  group('answer receipts, hold wrap, one-page swipe selection', () {
    InputEvent gesture(GestureKind kind) => InputEvent(
      kind: kind,
      surface: InputSurface.glassTemple,
      occurredAt: clock,
    );

    Future<(DisplayArbiter, List<ArbiterDecision>)> make({
      bool holdCapable = false,
      Duration receiptHold = const Duration(milliseconds: 50),
      HudDocument? fallback,
    }) async {
      final profile = holdCapable
          ? GlassDeviceProfile(
              deviceId: 'receipt-test',
              displayName: 'Receipt HUD',
              metrics: DeviceMetrics(columnCount: 48, rowCount: 8),
              capabilities: GlassCapabilities(
                textPages: true,
                choiceGestures: true,
                holdGestures: true,
              ),
            )
          : null;
      final d = profile == null
          ? MockGlassDriver(clock: () => clock)
          : MockGlassDriver(profile: profile, clock: () => clock);
      await d.connect(const GlassTarget(driverId: 'receipt-test'));
      final a = DisplayArbiter(
        driver: d,
        now: () => clock,
        onWarning: warnings.add,
        receiptHold: receiptHold,
        fallbackDocument: fallback,
      );
      a.start();
      await pump();
      final decisions = <ArbiterDecision>[];
      final sub = a.decisions.listen(decisions.add);
      addTearDown(() async {
        await sub.cancel();
        await a.dispose();
        await d.dispose();
      });
      return (a, decisions);
    }

    String text(DisplayArbiter a) =>
        a.currentLayout?.elements.map((e) => e.text).join(' ') ?? '';

    Future<void> answerFirstOption(DisplayArbiter a) async {
      a.onGesture(gesture(GestureKind.singleTap));
      await pump();
    }

    test('choice answer shows the option label as sending', () async {
      final (a, decisions) = await make();
      a.submit(choiceDoc());
      await pump();
      await answerFirstOption(a);
      expect(decisions.single.choiceId, 'yes');
      expect(text(a), contains('Yes · sending'));
      expect(a.currentDocument?.documentId, 'choice-doc');
    });

    test(
      'delivered report shows sent, then falls back after the hold',
      () async {
        final fallback = textDoc(documentId: 'fallback');
        final (a, _) = await make(fallback: fallback);
        a.submit(choiceDoc());
        await pump();
        await answerFirstOption(a);
        a.reportDecisionDelivery('choice-doc', 'decision-1', delivered: true);
        await pump();
        expect(text(a), contains('Yes · sent'));
        expect(text(a), isNot(contains('sending')));
        await Future<void>.delayed(const Duration(milliseconds: 150));
        await pump();
        expect(a.currentDocument?.documentId, 'fallback');
        expect(text(a), isNot(contains('Yes')));
      },
    );

    test('a preference removal never takes the answer receipt', () async {
      final (a, _) = await make(receiptHold: const Duration(seconds: 5));
      a.submit(choiceDoc());
      await pump();
      await answerFirstOption(a);
      expect(text(a), contains('Yes · sending'));
      final removed = a.removeDocumentsWhere((_) => true);
      await pump();
      expect(removed, isEmpty);
      expect(text(a), contains('Yes · sending'));
      a.reportDecisionDelivery('choice-doc', 'decision-1', delivered: true);
      await pump();
      expect(text(a), contains('Yes · sent'));
    });

    test('undelivered report shows not delivered', () async {
      final (a, _) = await make();
      a.submit(choiceDoc());
      await pump();
      await answerFirstOption(a);
      a.reportDecisionDelivery('choice-doc', 'decision-1', delivered: false);
      await pump();
      expect(text(a), contains('Yes · not delivered'));
      await Future<void>.delayed(const Duration(milliseconds: 150));
      await pump();
      expect(text(a), isNot(contains('Yes')));
    });

    test('mismatched document or decision reports are ignored', () async {
      final (a, _) = await make();
      a.submit(choiceDoc());
      await pump();
      await answerFirstOption(a);
      a.reportDecisionDelivery('choice-doc', 'other', delivered: true);
      a.reportDecisionDelivery('other-doc', 'decision-1', delivered: true);
      await pump();
      expect(text(a), contains('Yes · sending'));
      // The right report still settles afterwards.
      a.reportDecisionDelivery('choice-doc', 'decision-1', delivered: true);
      await pump();
      expect(text(a), contains('Yes · sent'));
    });

    test('a second report after settling is ignored', () async {
      final (a, _) = await make(receiptHold: const Duration(seconds: 5));
      a.submit(choiceDoc());
      await pump();
      await answerFirstOption(a);
      a.reportDecisionDelivery('choice-doc', 'decision-1', delivered: true);
      a.reportDecisionDelivery('choice-doc', 'decision-1', delivered: false);
      await pump();
      expect(text(a), contains('Yes · sent'));
    });

    test(
      'a receipt with no report becomes not delivered at the deadline',
      () async {
        final (a, _) = await make(
          receiptHold: const Duration(milliseconds: 400),
        );
        a.submit(choiceDoc(ttl: const Duration(seconds: 1)));
        await pump();
        await answerFirstOption(a);
        expect(text(a), contains('Yes · sending'));
        await Future<void>.delayed(const Duration(milliseconds: 1200));
        await pump();
        expect(text(a), contains('Yes · not delivered'));
        await Future<void>.delayed(const Duration(milliseconds: 500));
        await pump();
        expect(text(a), isNot(contains('Yes')));
      },
    );

    test('a confirm answer shows the confirm label', () async {
      final (a, decisions) = await make();
      a.submit(confirmDoc());
      await pump();
      a.onGesture(gesture(GestureKind.swipeDown));
      await pump();
      await answerFirstOption(a);
      expect(decisions.single.choiceId, 'c-confirm');
      expect(text(a), contains('Confirm · sending'));
    });

    test('a cancel answer shows the cancel label', () async {
      final (a, decisions) = await make();
      a.submit(confirmDoc());
      await pump();
      await answerFirstOption(a);
      expect(decisions.single.choiceId, 'c-cancel');
      expect(text(a), contains('Cancel · sending'));
    });

    test('hold cycles focus and wraps on a hold-capable profile', () async {
      final (a, decisions) = await make(holdCapable: true);
      a.submit(choiceDoc());
      await pump();
      a.onGesture(gesture(GestureKind.longPress));
      await pump();
      a.onGesture(gesture(GestureKind.singleTap));
      await pump();
      expect(decisions.last.choiceId, 'no');
    });

    test('hold twice wraps back to the first option', () async {
      final (a, decisions) = await make(holdCapable: true);
      a.submit(choiceDoc());
      await pump();
      a.onGesture(gesture(GestureKind.longPress));
      await pump();
      a.onGesture(gesture(GestureKind.longPress));
      await pump();
      a.onGesture(gesture(GestureKind.singleTap));
      await pump();
      expect(decisions.last.choiceId, 'yes');
    });

    test('swipe selection still clamps at the edge', () async {
      final (a, decisions) = await make(holdCapable: true);
      a.submit(choiceDoc());
      await pump();
      for (var i = 0; i < 3; i++) {
        a.onGesture(gesture(GestureKind.swipeDown));
        await pump();
      }
      a.onGesture(gesture(GestureKind.singleTap));
      await pump();
      expect(decisions.last.choiceId, 'no');
    });

    test('one-page hold-capable swipe moves selection', () async {
      final (a, decisions) = await make(holdCapable: true);
      a.submit(choiceDoc());
      await pump();
      a.onGesture(gesture(GestureKind.swipeDown));
      await pump();
      a.onGesture(gesture(GestureKind.swipeUp));
      await pump();
      a.onGesture(gesture(GestureKind.swipeDown));
      await pump();
      a.onGesture(gesture(GestureKind.singleTap));
      await pump();
      expect(decisions.single.choiceId, 'no');
    });

    test(
      'two swipes never arm a high-risk confirm when hold is proven',
      () async {
        final (a, decisions) = await make(holdCapable: true);
        a.submit(confirmDoc(risk: HudRisk.high));
        await pump();
        a.onGesture(gesture(GestureKind.swipeDown));
        await pump();
        a.onGesture(gesture(GestureKind.swipeDown));
        await pump();
        a.onGesture(gesture(GestureKind.singleTap));
        await pump();
        expect(decisions, isEmpty);
        expect(
          warnings,
          contains('high-risk tap ignored without hold-to-focus: decision-9'),
        );
      },
    );

    test('hold after swipes arms by claim and wraps focus to cancel', () async {
      final (a, decisions) = await make(holdCapable: true);
      a.submit(confirmDoc(risk: HudRisk.high));
      await pump();
      a.onGesture(gesture(GestureKind.swipeDown));
      await pump();
      a.onGesture(gesture(GestureKind.longPress));
      await pump();
      a.onGesture(gesture(GestureKind.singleTap));
      await pump();
      // The hold claim armed the decision; its wrap moved focus from
      // confirm back to cancel, so the tap answers cancel.
      expect(decisions, hasLength(1));
      expect(decisions.single.choiceId, 'c-cancel');
      expect(decisions.single.confirmed, isFalse);
    });
  });

  group('review regressions', () {
    test('a ui.update in flight never overwrites a newer document', () async {
      arbiter.submit(textDoc());
      await pump();
      final pending = arbiter.applyUpdate(
        UiUpdateMessage(
          documentId: 'text-doc',
          revision: 2,
          patches: [const HudComponentTextPatch(componentId: 't', text: 'x')],
        ),
      );
      // A different document takes the glasses while the update awaits.
      arbiter.submit(
        textDoc(documentId: 'urgent-doc', priority: HudPriority.p1Urgent),
      );
      await pending;
      await pump();
      expect(arbiter.currentDocument?.documentId, 'urgent-doc');
    });

    test('a stale answer receipt never overwrites a reused document id',
        () async {
      final d = MockGlassDriver(clock: () => clock);
      await d.connect(const GlassTarget(driverId: 'mock'));
      final a = DisplayArbiter(
        driver: d,
        now: () => clock,
        receiptHold: const Duration(milliseconds: 50),
      )..start();
      await pump();
      addTearDown(() async {
        await a.dispose();
        await d.dispose();
      });
      a.submit(choiceDoc(ttl: const Duration(seconds: 1)));
      await pump();
      a.onGesture(
        InputEvent(
          kind: GestureKind.singleTap,
          surface: InputSurface.glassTemple,
          occurredAt: clock,
        ),
      );
      await pump();
      // The agent reuses the id for a new document before the deadline.
      a.submit(textDoc(documentId: 'choice-doc'));
      await pump();
      await Future<void>.delayed(const Duration(milliseconds: 1300));
      await pump();
      final shown =
          a.currentLayout?.elements.map((e) => e.text).join(' ') ?? '';
      expect(shown, isNot(contains('not delivered')));
      expect(shown, contains('line 0'));
    });
  });
}
