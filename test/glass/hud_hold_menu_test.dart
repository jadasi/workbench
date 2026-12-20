// D7, contract revision 12: the hold menu. Hold opens one shell list over
// the current surface: the agent's `menuItems` first, then Home. Swipe
// moves focus, tap selects (not within 400 ms of opening), double-tap or
// hold closes, and 20 s idle closes. Nothing opens during a decision. A
// `med` item asks for a confirm row first. Agent renders wait under the
// menu; a decision closes it and wins.
import 'package:even_g2_r1_poc/src/glass/display_arbiter.dart';
import 'package:even_g2_r1_poc/src/glass/glass_driver.dart';
import 'package:even_g2_r1_poc/src/glass/glass_gesture.dart';
import 'package:even_g2_r1_poc/src/glass/hud_compiler.dart';
import 'package:even_g2_r1_poc/src/glass/hud_document.dart';
import 'package:even_g2_r1_poc/src/glass/hud_wire.dart';
import 'package:even_g2_r1_poc/src/glass/mock/mock_glass_driver.dart';
import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../tool/hud_e2e_scenarios.dart';

HudDocument _card({List<HudMenuItem> menu = const <HudMenuItem>[]}) =>
    HudDocument(
      documentId: 'card',
      title: 'Build',
      menuItems: menu,
      blocks: <HudBlock>[
        HudTextBlock(elementId: HudElementId.parse('t'), text: 'failed'),
      ],
    );

void main() {
  HudMenuItem item(String id, String label, [HudMenuRisk risk = HudMenuRisk.low]) =>
      HudMenuItem(itemId: HudElementId.parse(id), label: label, risk: risk);

  group('wire', () {
    test('revision 12 parses, limits, and round-trips menuItems', () {
      expect(hudContractRevision, 12);
      final parsed =
          parseHudWireInbound(menuCardRenderJson())! as UiRenderMessage;
      final menu = parsed.document.menuItems;
      expect(menu.map((m) => m.itemId.value), ['snooze', 'rerun']);
      expect(menu.last.risk, HudMenuRisk.med);
      final again = parseHudDocumentJson(hudDocumentToJson(parsed.document));
      expect(again.menuItems.map((m) => m.label), ['Snooze 10 min', 'Rerun build']);
    });

    test('rejects too many, long, duplicate, and high-risk items', () {
      Map<String, Object?> doc(List<Map<String, Object?>> items) => {
        'documentId': 'd',
        'menuItems': items,
        'blocks': [
          {'id': 't', 'type': 'text', 'props': {'text': 'x'}},
        ],
      };
      for (final items in <List<Map<String, Object?>>>[
        [for (var i = 0; i < 4; i++) {'id': 'i$i', 'label': 'L'}],
        [{'id': 'a', 'label': 'x' * 25}],
        [{'id': 'a', 'label': ''}],
        [{'id': 'a', 'label': 'A'}, {'id': 'a', 'label': 'B'}],
        [{'id': 'a', 'label': 'A', 'risk': 'high'}],
        [{'id': 'a', 'label': 'A', 'extra': 1}],
      ]) {
        expect(
          () => parseHudDocumentJson(doc(items)),
          throwsA(isA<HudWireException>()),
          reason: '$items',
        );
      }
    });

    test('a surface with menu items says hold more in its footer', () {
      final compiler = HudCompiler(profile: MockGlassDriver().profile);
      expect(
        compiler.compile(_card(menu: [item('a', 'Snooze')])).footerText,
        'Build · $hudMenuHint',
      );
      expect(compiler.compile(_card()).footerText, 'Build');
    });
  });

  group('arbiter', () {
    late MockGlassDriver driver;
    late DisplayArbiter arbiter;
    late List<ArbiterRender> renders;
    late List<ArbiterEvent> events;
    late DateTime clock;

    InputEvent g(GestureKind kind) => InputEvent(
      kind: kind,
      surface: InputSurface.glassTemple,
      occurredAt: clock,
    );

    void setUpArbiter(FakeAsync async) {
      clock = DateTime.utc(2026, 1, 1, 12);
      driver = MockGlassDriver(clock: () => clock);
      driver.connect(const GlassTarget(driverId: 'preview'));
      arbiter = DisplayArbiter(driver: driver, now: () => clock);
      renders = <ArbiterRender>[];
      events = <ArbiterEvent>[];
      arbiter.renders.listen(renders.add);
      arbiter.events.listen(events.add);
      arbiter.start();
      async.flushMicrotasks();
    }

    void later(FakeAsync async, Duration d) {
      clock = clock.add(d);
      async.elapse(d);
    }

    List<String> menuRows() {
      final layout = renders.last.layout;
      return layout.elements
          .expand((e) => e.subRows)
          .map((r) => r.label)
          .toList();
    }

    test('hold opens agent items then Home; low item sends ui.event menu', () {
      fakeAsync((async) {
        setUpArbiter(async);
        arbiter.submit(_card(menu: [item('snooze', 'Snooze 10 min')]));
        async.flushMicrotasks();
        arbiter.onGesture(g(GestureKind.longPress));
        async.flushMicrotasks();
        expect(arbiter.menuOpen, isTrue);
        expect(renders.last.reason, ArbiterRenderReason.menu);
        expect(renders.last.document!.documentId, hudMenuDocumentId);
        expect(menuRows(), ['Snooze 10 min', 'Home']);
        // A tap right after opening is the lifted finger: ignored.
        arbiter.onGesture(g(GestureKind.singleTap));
        async.flushMicrotasks();
        expect(arbiter.menuOpen, isTrue);
        later(async, const Duration(milliseconds: 500));
        arbiter.onGesture(g(GestureKind.singleTap));
        async.flushMicrotasks();
        expect(arbiter.menuOpen, isFalse);
        expect(events.single.kind, 'menu');
        expect(events.single.elementId, 'snooze');
        expect(events.single.documentId, 'card');
        expect(renders.last.document!.documentId, 'card');
        arbiter.dispose();
      });
    });

    test('a med item asks to confirm; Cancel is focused and sends nothing', () {
      fakeAsync((async) {
        setUpArbiter(async);
        arbiter.submit(
          _card(menu: [item('rerun', 'Rerun build', HudMenuRisk.med)]),
        );
        async.flushMicrotasks();
        arbiter.onGesture(g(GestureKind.longPress));
        later(async, const Duration(milliseconds: 500));
        arbiter.onGesture(g(GestureKind.singleTap));
        async.flushMicrotasks();
        expect(menuRows(), ['Cancel', 'Confirm Rerun build']);
        arbiter.onGesture(g(GestureKind.singleTap));
        async.flushMicrotasks();
        expect(arbiter.menuOpen, isFalse);
        expect(events, isEmpty);
        // Again, this time confirming.
        arbiter.onGesture(g(GestureKind.longPress));
        later(async, const Duration(milliseconds: 500));
        arbiter.onGesture(g(GestureKind.singleTap));
        arbiter.onGesture(g(GestureKind.swipeDown));
        arbiter.onGesture(g(GestureKind.singleTap));
        async.flushMicrotasks();
        expect(events.single.elementId, 'rerun');
        arbiter.dispose();
      });
    });

    test('Home dismisses the surface like double-tap', () {
      fakeAsync((async) {
        setUpArbiter(async);
        arbiter.submit(_card());
        async.flushMicrotasks();
        arbiter.onGesture(g(GestureKind.longPress));
        async.flushMicrotasks();
        expect(menuRows(), ['Home']);
        later(async, const Duration(milliseconds: 500));
        arbiter.onGesture(g(GestureKind.singleTap));
        async.flushMicrotasks();
        expect(arbiter.menuOpen, isFalse);
        expect(events.single.kind, 'dismiss');
        expect(arbiter.currentDocument?.documentId, isNot('card'));
        arbiter.dispose();
      });
    });

    test('double-tap, hold, and 20 s idle close without acting', () {
      fakeAsync((async) {
        setUpArbiter(async);
        arbiter.submit(_card(menu: [item('a', 'A')]));
        async.flushMicrotasks();
        for (final close in [GestureKind.doubleTap, GestureKind.longPress]) {
          arbiter.onGesture(g(GestureKind.longPress));
          async.flushMicrotasks();
          expect(arbiter.menuOpen, isTrue);
          arbiter.onGesture(g(close));
          async.flushMicrotasks();
          expect(arbiter.menuOpen, isFalse, reason: '$close');
          expect(renders.last.document!.documentId, 'card');
        }
        arbiter.onGesture(g(GestureKind.longPress));
        later(async, const Duration(seconds: 19));
        arbiter.onGesture(g(GestureKind.swipeDown)); // resets the timer
        later(async, const Duration(seconds: 19));
        expect(arbiter.menuOpen, isTrue);
        later(async, const Duration(seconds: 2));
        expect(arbiter.menuOpen, isFalse);
        expect(events, isEmpty);
        arbiter.dispose();
      });
    });

    test('hold does nothing on a decision or on a bare home screen', () {
      fakeAsync((async) {
        setUpArbiter(async);
        arbiter.onGesture(g(GestureKind.longPress));
        async.flushMicrotasks();
        expect(arbiter.menuOpen, isFalse, reason: 'nothing to show');
        arbiter.submit(
          parseHudDocumentJson(
            decisionRequestJson(ttlSeconds: 60)['doc']! as Map<String, dynamic>,
          ),
        );
        async.flushMicrotasks();
        final before = renders.length;
        arbiter.onGesture(g(GestureKind.longPress));
        async.flushMicrotasks();
        expect(arbiter.menuOpen, isFalse);
        expect(renders.length, before);
        arbiter.dispose();
      });
    });

    test('renders wait under the menu; a decision closes it and wins', () {
      fakeAsync((async) {
        setUpArbiter(async);
        arbiter.submit(_card(menu: [item('a', 'A')]));
        async.flushMicrotasks();
        arbiter.onGesture(g(GestureKind.longPress));
        async.flushMicrotasks();
        final shown = renders.length;
        arbiter.submit(
          HudDocument(
            documentId: 'card',
            revision: 2,
            menuItems: [item('a', 'A')],
            blocks: <HudBlock>[
              HudTextBlock(elementId: HudElementId.parse('t'), text: 'fixed'),
            ],
          ),
        );
        async.flushMicrotasks();
        expect(renders.length, shown, reason: 'held under the menu');
        arbiter.onGesture(g(GestureKind.doubleTap));
        async.flushMicrotasks();
        expect(
          renders.last.layout.elements.map((e) => e.text),
          contains('fixed'),
        );
        arbiter.onGesture(g(GestureKind.longPress));
        async.flushMicrotasks();
        arbiter.submit(
          parseHudDocumentJson(
            decisionRequestJson(ttlSeconds: 60)['doc']! as Map<String, dynamic>,
          ),
        );
        async.flushMicrotasks();
        expect(arbiter.menuOpen, isFalse);
        expect(renders.last.document!.hasDecision, isTrue);
        arbiter.dispose();
      });
    });
  });
}
