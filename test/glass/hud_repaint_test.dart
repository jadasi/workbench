// Found on hardware (2026-12-20): Agent HUD came on before the lenses
// connected, every page render was rejected, nothing repainted when the
// lenses came up, and the wearer's first tap answered a decision that was
// not on the glasses. Now a rejected render marks the display stale: a
// gesture only repaints, and repaint() (called when the lenses connect)
// draws the current surface again without touching its state.
import 'package:even_g2_r1_poc/src/glass/display_arbiter.dart';
import 'package:even_g2_r1_poc/src/glass/glass_driver.dart';
import 'package:even_g2_r1_poc/src/glass/glass_gesture.dart';
import 'package:even_g2_r1_poc/src/glass/hud_document.dart';
import 'package:even_g2_r1_poc/src/glass/hud_wire.dart';
import 'package:even_g2_r1_poc/src/glass/mock/mock_glass_driver.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../tool/hud_e2e_scenarios.dart';

void main() {
  late MockGlassDriver driver;
  late DisplayArbiter arbiter;
  final decisions = <Object>[];
  final renders = <ArbiterRender>[];
  final clock = DateTime.utc(2026, 1, 1, 12);

  Future<void> pump() => Future<void>.delayed(Duration.zero);

  InputEvent tap() => InputEvent(
    kind: GestureKind.singleTap,
    surface: InputSurface.glassTemple,
    occurredAt: clock,
  );

  setUp(() async {
    decisions.clear();
    renders.clear();
    driver = MockGlassDriver(clock: () => clock, enforceLeases: false);
    await driver.connect(const GlassTarget(driverId: 'preview'));
    arbiter = DisplayArbiter(driver: driver, now: () => clock);
    arbiter.decisions.listen(decisions.add);
    arbiter.renders.listen(renders.add);
    arbiter.start();
    await pump();
  });

  tearDown(() async {
    await arbiter.dispose();
    await driver.dispose();
  });

  test('a tap never answers a decision the glasses did not show', () async {
    await driver.disconnect();
    arbiter.submit(
      parseHudDocumentJson(
        decisionRequestJson(ttlSeconds: 60)['doc']! as Map<String, dynamic>,
      ),
    );
    await pump();
    expect(arbiter.displayStale, isTrue);
    await driver.connect(const GlassTarget(driverId: 'preview'));
    arbiter.onGesture(tap());
    await pump();
    expect(decisions, isEmpty, reason: 'the tap only repainted');
    expect(renders.last.reason, ArbiterRenderReason.repaint);
    expect(arbiter.displayStale, isFalse);
    arbiter.onGesture(tap());
    await pump();
    expect(decisions, hasLength(1), reason: 'now visible, so it answers');
  });

  test('repaint after reconnect draws the current surface again', () async {
    await driver.disconnect();
    arbiter.submit(
      HudDocument(
        documentId: 'card',
        blocks: <HudBlock>[
          HudTextBlock(elementId: HudElementId.parse('t'), text: 'hello'),
        ],
      ),
    );
    await pump();
    expect(arbiter.displayStale, isTrue);
    await driver.connect(const GlassTarget(driverId: 'preview'));
    arbiter.repaint();
    await pump();
    expect(arbiter.displayStale, isFalse);
    expect(renders.last.reason, ArbiterRenderReason.repaint);
    expect(renders.last.document!.documentId, 'card');
    expect(driver.currentLayout?.documentId, 'card');
  });
}
