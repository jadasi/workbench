// B4 hardware-free E2E: the full phone-side HUD wire path runs in-process
// over the shared scenario builders (`tool/hud_e2e_scenarios.dart`) —
// inbound envelope -> revision registry -> arbiter -> mock driver, and the
// outbound feedback (`ui.rendered`, `ui.preview.result`,
// `decision.response`) back into a captured list. No loopback sockets:
// the known-flaky real-socket tests stay out of this suite.
import 'package:flutter_test/flutter_test.dart';
import 'package:even_g2_r1_poc/src/glass/display_arbiter.dart';
import 'package:even_g2_r1_poc/src/glass/glass_driver.dart';
import 'package:even_g2_r1_poc/src/glass/glass_gesture.dart';
import 'package:even_g2_r1_poc/src/glass/hud_document.dart';
import 'package:even_g2_r1_poc/src/glass/hud_session.dart';
import 'package:even_g2_r1_poc/src/glass/mock/mock_glass_driver.dart';

import '../../tool/hud_e2e_scenarios.dart';

void main() {
  late DateTime clock;
  late MockGlassDriver driver;
  late DisplayArbiter arbiter;
  late HudSession session;
  late List<Map<String, Object?>> outbound;
  late List<String> warnings;
  late List<String> previewed;

  Future<void> pump() => Future<void>.delayed(Duration.zero);

  /// Number of driver operations of [kind] so far.
  int opCount(MockDriverOperationKind kind) => driver.operations
      .where((operation) => operation.kind == kind)
      .length;

  /// The last outbound `ui.rendered` envelope for [documentId], or null.
  Map<String, Object?>? lastRendered(String documentId) {
    for (final message in outbound.reversed) {
      if (message['type'] == 'ui.rendered' &&
          message['documentId'] == documentId) {
        return message;
      }
    }
    return null;
  }

  setUp(() async {
    clock = DateTime.utc(2026, 1, 1, 12);
    driver = MockGlassDriver(clock: () => clock);
    await driver.connect(const GlassTarget(driverId: 'preview'));
    warnings = <String>[];
    outbound = <Map<String, Object?>>[];
    previewed = <String>[];
    arbiter = DisplayArbiter(
      driver: driver,
      now: () => clock,
      onWarning: warnings.add,
    );
    arbiter.start();
    session = HudSession(
      arbiter: arbiter,
      send: outbound.add,
      preview: (HudDocument document) async {
        previewed.add(document.documentId);
        return '${systemTempDir()}/preview-${document.documentId}.png';
      },
      onWarning: warnings.add,
    );
    session.start();
    await pump(); // lease acquisition settles
  });

  tearDown(() async {
    await session.dispose();
    await arbiter.dispose();
    await driver.dispose();
  });

  group('render + feedback', () {
    test('ui.render renders the card and reports ui.rendered', () async {
      final handled = await session.handleInbound(cardRenderJson());

      expect(handled, isTrue);
      await pump();
      expect(driver.lastOperationOfType(MockDriverOperationKind.renderPage),
          isNotNull);
      final feedback = lastRendered('status-card')!;
      expect(feedback['status'], 'rendered');
      expect(feedback['warnings'], isEmpty);
    });

    test('a ui.update tick patches text in place without a new page',
        () async {
      await session.handleInbound(cardRenderJson());
      await pump();
      expect(opCount(MockDriverOperationKind.renderPage), 1);

      final handled = await session.handleInbound(statTickJson());

      expect(handled, isTrue);
      await pump();
      // The tick must never rebuild the page (design system §3).
      expect(opCount(MockDriverOperationKind.renderPage), 1);
      final update =
          driver.lastOperationOfType(MockDriverOperationKind.updateText);
      expect(update, isNotNull);
      expect(update!.detail, contains('element=stat'));
      final feedback = lastRendered('status-card')!;
      expect(feedback['status'], 'rendered');
    });

    test('a patch past the text limit is rejected with feedback', () async {
      await session.handleInbound(cardRenderJson());
      await pump();
      outbound.clear();

      final handled = await session.handleInbound(<String, dynamic>{
        'type': 'ui.update',
        'documentId': 'status-card',
        'revision': 5,
        'patches': <Map<String, dynamic>>[
          <String, dynamic>{'id': 'stat', 'text': 'x' * 5000},
        ],
      });

      expect(handled, isTrue);
      await pump();
      final feedback = lastRendered('status-card')!;
      expect(feedback['status'], 'rejected');
      // The glasses still show the last good document.
      expect(arbiter.currentDocument?.documentId, 'status-card');
    });

    test('a stale revision is dropped with rejected feedback', () async {
      await session.handleInbound(cardRenderJson(revision: 2));
      await pump();

      final handled = await session.handleInbound(cardRenderJson(revision: 1));

      expect(handled, isTrue);
      await pump();
      // Nothing re-rendered: the stale render never reached the arbiter.
      expect(opCount(MockDriverOperationKind.renderPage), 1);
      final feedback = lastRendered('status-card')!;
      expect(feedback['status'], 'rejected');
      final lint = feedback['lint']! as List<Object?>;
      expect(
        lint.any(
          (entry) =>
              (entry! as Map)['code'] == 'STALE_REVISION',
        ),
        isTrue,
      );
    });

    test('an unknown bridge type is not a HUD message', () async {
      final handled = await session.handleInbound(<String, dynamic>{
        'type': 'agent.message',
        'payload': <String, Object>{'text': 'synthetic'},
      });
      expect(handled, isFalse);
      expect(outbound, isEmpty);
    });

    test('a malformed envelope is rejected with feedback, not thrown',
        () async {
      final handled = await session.handleInbound(<String, dynamic>{
        'type': 'ui.render',
        'documentId': 'broken-doc',
        'revision': 1,
      });

      expect(handled, isTrue);
      final feedback = lastRendered('broken-doc')!;
      expect(feedback['status'], 'rejected');
      expect(feedback['warnings'], isNotEmpty);
    });
  });

  group('decision flow', () {
    test('choice selection emits decision.response with the block nonce',
        () async {
      await session.handleInbound(decisionRequestJson());
      await pump();

      // previewTestProfile has no hold delivery: swipe cycles selection,
      // tap answers. One swipe lands on the second option.
      await driver.injectGesture(GestureKind.swipeDown);
      await pump();
      await driver.injectGesture(GestureKind.singleTap);
      await pump();

      final response = outbound.lastWhere(
        (message) => message['type'] == 'decision.response',
      );
      expect(response['decisionId'], 'decision-1');
      expect(response['nonce'], 'nonce-1');
      expect(response['choiceId'], 'halt');
      expect(response['confirmed'], isFalse);
    });

    test('a late gesture after expiry never emits a response', () async {
      await session.handleInbound(decisionRequestJson(ttlSeconds: 30));
      await pump();
      await driver.injectGesture(GestureKind.singleTap);
      await pump();
      expect(
        outbound
            .where((message) => message['type'] == 'decision.response')
            .length,
        1,
      );

      // After the decision expires, its surface is gone: a late gesture
      // must not resurrect a response for the expired decision.
      clock = clock.add(const Duration(seconds: 31));
      arbiter.checkExpiry(clock);
      await pump();
      await driver.injectGesture(GestureKind.singleTap);
      await pump();
      expect(
        outbound
            .where((message) => message['type'] == 'decision.response')
            .length,
        1,
      );
    });

    test('TTL expiry releases the decision without a response', () async {
      await session.handleInbound(decisionRequestJson(ttlSeconds: 30));
      await pump();
      expect(arbiter.currentLayout, isNotNull);

      clock = clock.add(const Duration(seconds: 31));
      arbiter.checkExpiry(clock);
      await pump();

      expect(
        outbound.where(
          (message) => message['type'] == 'decision.response',
        ),
        isEmpty,
      );
    });
  });

  group('clear + preview', () {
    test('ui.clear releases the surface and resets the revision sequence',
        () async {
      await session.handleInbound(cardRenderJson());
      await pump();

      final handled = await session.handleInbound(
        clearJson('status-card'),
      );

      expect(handled, isTrue);
      await pump();
      expect(arbiter.currentLayout, isNull);
      expect(
        driver.lastOperationOfType(MockDriverOperationKind.clearPage),
        isNotNull,
      );

      // A cleared document starts a fresh revision sequence: revision 1
      // of the same id is accepted again.
      await session.handleInbound(cardRenderJson());
      await pump();
      expect(arbiter.currentLayout, isNotNull);
      expect(lastRendered('status-card')!['status'], 'rendered');
    });

    test('ui.clear for a non-current document is a no-op warning', () async {
      await session.handleInbound(cardRenderJson());
      await pump();

      await session.handleInbound(clearJson('other-doc'));
      await pump();

      expect(arbiter.currentLayout, isNotNull);
      expect(warnings.any((w) => w.contains('other-doc')), isTrue);
    });

    test('ui.preview renders on the phone and never touches the glasses',
        () async {
      final handled = await session.handleInbound(previewJson());

      expect(handled, isTrue);
      await pump();
      expect(previewed, <String>['preview-doc']);
      expect(opCount(MockDriverOperationKind.renderPage), 0);
      final result = outbound.singleWhere(
        (message) => message['type'] == 'ui.preview.result',
      );
      expect(result['png'], contains('preview-preview-doc.png'));
    });
  });

  group('paging', () {
    test('a document taller than the window pages with a swipe', () async {
      await session.handleInbound(pagedTextJson(lineCount: 10));
      await pump();
      final layout = arbiter.currentLayout!;
      expect(layout.pageCount, greaterThan(1));
      expect(opCount(MockDriverOperationKind.renderPage), 1);

      // No interactive element on this document, so swipe pages.
      await driver.injectGesture(GestureKind.swipeDown);
      await pump();
      expect(opCount(MockDriverOperationKind.renderPage), 1);
      expect(
        driver.lastOperationOfType(MockDriverOperationKind.showPage),
        isNotNull,
      );
    });
  });
}

/// Synthetic temp directory for the preview seam; never a real path.
String systemTempDir() => '/synthetic-tmp';
