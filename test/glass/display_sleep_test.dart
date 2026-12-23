import 'package:even_g2_r1_poc/src/glass/display_arbiter.dart';
import 'package:even_g2_r1_poc/src/glass/display_sleep.dart';
import 'package:even_g2_r1_poc/src/glass/glass_driver.dart';
import 'package:even_g2_r1_poc/src/glass/glass_gesture.dart';
import 'package:even_g2_r1_poc/src/glass/hud_document.dart';
import 'package:even_g2_r1_poc/src/glass/mock/mock_glass_driver.dart';
import 'package:flutter_test/flutter_test.dart';

HudElementId id(String value) => HudElementId.parse(value);

/// Lets pending microtasks (lease acquisition, driver events) settle.
Future<void> pump() => Future<void>.delayed(Duration.zero);

HudDocument textDoc({
  String documentId = 'text-doc',
  HudPriority priority = HudPriority.p2Standard,
  Duration? ttl,
}) {
  return HudDocument(
    documentId: documentId,
    priority: priority,
    ttl: ttl,
    blocks: <HudBlock>[
      HudTextBlock(elementId: id('t'), text: 'hello'),
    ],
  );
}

HudDocument choiceDoc({
  String documentId = 'choice-doc',
  HudPriority priority = HudPriority.p2Standard,
}) {
  return HudDocument(
    documentId: documentId,
    priority: priority,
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
      ),
    ],
  );
}

InputEvent tapAt(DateTime when) => InputEvent(
  kind: GestureKind.singleTap,
  surface: InputSurface.glassTemple,
  occurredAt: when,
);

void main() {
  group('HeadPoseWakeDetector', () {
    test('fires once after the debounce and latches until neutral', () {
      var fires = 0;
      final detector = HeadPoseWakeDetector(
        upThreshold: 0.22,
        consecutiveSamples: 3,
        onHeadUp: () => fires += 1,
      );
      // Neutral posture with z off its extreme (0.866, 0, 0.5): a chin lift
      // rotates the gravity vector so z rises. Three rising samples past the
      // threshold fire once; further lifted samples stay latched.
      detector.accept(0.866, 0, 0.5);
      detector.accept(0.866, 0, 0.5);
      detector.accept(0.44, 0, 0.9);
      detector.accept(0.42, 0, 0.91);
      detector.accept(0.4, 0, 0.92);
      expect(fires, 1);
      detector.accept(0.4, 0, 0.92);
      detector.accept(0.4, 0, 0.92);
      detector.accept(0.4, 0, 0.92);
      expect(fires, 1);
      // Back to neutral re-arms the detector.
      detector.accept(0.866, 0, 0.5);
      detector.accept(0.44, 0, 0.9);
      detector.accept(0.42, 0, 0.91);
      detector.accept(0.4, 0, 0.92);
      expect(fires, 2);
    });

    test('ignores wobble inside the hysteresis band and slow drift', () {
      var fires = 0;
      final detector = HeadPoseWakeDetector(
        upThreshold: 0.22,
        consecutiveSamples: 3,
        onHeadUp: () => fires += 1,
      );
      detector.accept(0, 0, 1);
      // A rise that never sustains three samples, then neutral again.
      detector.accept(0.3, 0, 0.95);
      detector.accept(0, 0, 1);
      detector.accept(0.3, 0, 0.95);
      detector.accept(0, 0, 1);
      expect(fires, 0);
      // Slow posture drift must not accumulate into a false wake: the
      // baseline tracks it.
      for (var i = 0; i < 50; i += 1) {
        detector.accept(0, 0, 1 - 0.002 * i);
      }
      expect(fires, 0);
    });

    test('polarity -1 fires when z falls instead', () {
      var fires = 0;
      final detector = HeadPoseWakeDetector(
        polarity: -1,
        upThreshold: 0.22,
        consecutiveSamples: 2,
        onHeadUp: () => fires += 1,
      );
      // Mirror of the +1 case: with polarity -1 the lift is a z fall.
      detector.accept(0.866, 0, 0.5);
      detector.accept(0.995, 0, 0.1);
      detector.accept(0.995, 0, 0.1);
      expect(fires, 1);
    });

    test('re-normalizes a scaled report so magnitude cannot fake a rise',
        () {
      var fires = 0;
      final detector = HeadPoseWakeDetector(
        upThreshold: 0.22,
        consecutiveSamples: 2,
        onHeadUp: () => fires += 1,
      );
      detector.accept(0, 0, 2); // Same direction, double magnitude.
      detector.accept(0, 0, 4);
      expect(fires, 0);
    });
  });

  group('arbiter display sleep', () {
    late MockGlassDriver driver;
    late DateTime clock;
    late List<String> warnings;
    late List<bool> sleepStates;

    DisplayArbiter buildArbiter(DisplaySleepPolicy policy) {
      final arbiter = DisplayArbiter(
        driver: driver,
        now: () => clock,
        onWarning: warnings.add,
        sleepPolicy: policy,
        onSleepChanged: sleepStates.add,
      );
      arbiter.start();
      return arbiter;
    }

    setUp(() async {
      clock = DateTime.utc(2026, 1, 1, 12);
      driver = MockGlassDriver(clock: () => clock);
      await driver.connect(const GlassTarget(driverId: 'mock'));
      warnings = <String>[];
      sleepStates = <bool>[];
    });

    tearDown(() async {
      await driver.dispose();
    });

    test('blanks the display after the idle timeout', () async {
      final arbiter = buildArbiter(
        const DisplaySleepPolicy(idleTimeout: Duration(milliseconds: 40)),
      );
      addTearDown(arbiter.dispose);
      await pump();
      arbiter.submit(textDoc());
      await pump();
      expect(arbiter.displaySleeping, isFalse);
      expect(
        driver.lastOperationOfType(MockDriverOperationKind.clearPage),
        isNull,
      );
      await Future<void>.delayed(const Duration(milliseconds: 80));
      expect(arbiter.displaySleeping, isTrue);
      expect(sleepStates, <bool>[true]);
      expect(
        driver.lastOperationOfType(MockDriverOperationKind.clearPage),
        isNotNull,
      );
      // The document state survives the blank.
      expect(arbiter.currentDocument?.documentId, 'text-doc');
    });

    test('a gesture wakes and repaints the current surface unchanged',
        () async {
      final arbiter = buildArbiter(
        const DisplaySleepPolicy(idleTimeout: Duration(milliseconds: 40)),
      );
      addTearDown(arbiter.dispose);
      await pump();
      arbiter.submit(textDoc());
      await pump();
      await Future<void>.delayed(const Duration(milliseconds: 80));
      expect(arbiter.displaySleeping, isTrue);

      arbiter.onGesture(tapAt(clock));
      await pump();
      expect(arbiter.displaySleeping, isFalse);
      expect(sleepStates, <bool>[true, false]);
      // Wake redraws the same document: a fresh render after the blank.
      final operations = driver.operations;
      final blankAt = operations.lastIndexWhere(
        (operation) =>
            operation.kind == MockDriverOperationKind.clearPage,
      );
      var renderAfter = -1;
      for (var i = blankAt + 1; i < operations.length; i += 1) {
        if (operations[i].kind == MockDriverOperationKind.renderPage) {
          renderAfter = i;
          break;
        }
      }
      expect(renderAfter, greaterThan(blankAt));
      expect(arbiter.currentDocument?.documentId, 'text-doc');
    });

    test('a pending decision keeps the display with the longer window',
        () async {
      final arbiter = buildArbiter(
        const DisplaySleepPolicy(
          idleTimeout: Duration(milliseconds: 40),
          decisionIdleTimeout: Duration(seconds: 30),
        ),
      );
      addTearDown(arbiter.dispose);
      await pump();
      arbiter.submit(choiceDoc());
      await pump();
      await Future<void>.delayed(const Duration(milliseconds: 80));
      // Past the plain idle window but inside the decision window.
      expect(arbiter.displaySleeping, isFalse);
      expect(
        driver.lastOperationOfType(MockDriverOperationKind.clearPage),
        isNull,
      );
    });

    test('sleep blocks state-advance renders and non-interrupt arrivals',
        () async {
      final arbiter = buildArbiter(
        const DisplaySleepPolicy(idleTimeout: Duration(milliseconds: 40)),
      );
      addTearDown(arbiter.dispose);
      await pump();
      arbiter.submit(textDoc(documentId: 'first'));
      await pump();
      await Future<void>.delayed(const Duration(milliseconds: 80));
      expect(arbiter.displaySleeping, isTrue);
      final rendersBefore =
          driver.operations
              .where((operation) =>
                  operation.kind == MockDriverOperationKind.renderPage)
              .length;

      // A focus-space arrival stays queued behind the blank.
      arbiter.submit(textDoc(documentId: 'second'));
      await pump();
      expect(
        driver.operations
            .where((operation) =>
                operation.kind == MockDriverOperationKind.renderPage)
            .length,
        rendersBefore,
      );

      // An interrupt (a decision) is attention: it reaches the glasses and
      // puts the display back on.
      arbiter.submit(choiceDoc());
      await pump();
      expect(arbiter.displaySleeping, isFalse);
      expect(
        driver.operations
            .where((operation) =>
                operation.kind == MockDriverOperationKind.renderPage)
            .length,
        rendersBefore + 1,
      );
    });

    test('disabling the policy wakes the display and stops the timer',
        () async {
      final arbiter = buildArbiter(
        const DisplaySleepPolicy(idleTimeout: Duration(milliseconds: 40)),
      );
      addTearDown(arbiter.dispose);
      await pump();
      arbiter.submit(textDoc());
      await pump();
      await Future<void>.delayed(const Duration(milliseconds: 80));
      expect(arbiter.displaySleeping, isTrue);
      arbiter.updateSleepPolicy(const DisplaySleepPolicy(enabled: false));
      await pump();
      expect(arbiter.displaySleeping, isFalse);
      expect(sleepStates, <bool>[true, false]);
      await Future<void>.delayed(const Duration(milliseconds: 80));
      expect(arbiter.displaySleeping, isFalse);
    });

    test('head-pose wake is gated by the policy', () async {
      final arbiter = buildArbiter(
        const DisplaySleepPolicy(
          idleTimeout: Duration(milliseconds: 40),
          headWakeEnabled: false,
        ),
      );
      addTearDown(arbiter.dispose);
      await pump();
      arbiter.submit(textDoc());
      await pump();
      await Future<void>.delayed(const Duration(milliseconds: 80));
      expect(arbiter.displaySleeping, isTrue);
      arbiter.noteHeadPoseUp();
      await pump();
      expect(arbiter.displaySleeping, isTrue);
      arbiter.updateSleepPolicy(
        const DisplaySleepPolicy(
          idleTimeout: Duration(milliseconds: 40),
        ).copyWith(headWakeEnabled: true),
      );
      arbiter.noteHeadPoseUp();
      await pump();
      expect(arbiter.displaySleeping, isFalse);
    });
  });
}
