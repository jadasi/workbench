// Multi-select choice (Phase D8, contract revision 10): tap toggles the
// focused option, swipe moves focus, a final Done row submits; the answer
// carries choiceIds; the decision frame shows checkboxes in the cursor
// column only.
import 'dart:async';
import 'dart:typed_data';

import 'package:even_g2_r1_poc/src/glass/display_arbiter.dart';
import 'package:even_g2_r1_poc/src/glass/g2_decision_plan.dart';
import 'package:even_g2_r1_poc/src/glass/g2_driver.dart';
import 'package:even_g2_r1_poc/src/glass/g2_page_plan.dart';
import 'package:even_g2_r1_poc/src/glass/glass_driver.dart';
import 'package:even_g2_r1_poc/src/glass/glass_gesture.dart';
import 'package:even_g2_r1_poc/src/glass/hud_compiler.dart';
import 'package:even_g2_r1_poc/src/glass/hud_document.dart';
import 'package:even_g2_r1_poc/src/glass/hud_wire.dart';
import 'package:even_g2_r1_poc/src/glass/mock/mock_glass_driver.dart';
import 'package:even_g2_r1_poc/src/glass/page_layout.dart';
import 'package:even_g2_r1_poc/src/glass/preview/scene_gallery.dart';
import 'package:flutter_test/flutter_test.dart';

HudElementId id(String value) => HudElementId.parse(value);

Future<void> pump() => Future<void>.delayed(Duration.zero);

HudDocument multiDoc({
  int minSelected = 0,
  int? maxSelected,
  List<String> checked = const <String>[],
  int options = 3,
}) => HudDocument(
  documentId: 'multi-doc',
  blocks: <HudBlock>[
    HudChoiceBlock(
      elementId: id('pick'),
      agent: 'Hermes',
      prompt: 'Which sources?',
      options: <HudChoiceOption>[
        for (var i = 0; i < options; i++)
          HudChoiceOption(
            optionId: id('o$i'),
            label: 'Source ${String.fromCharCode(65 + i)}',
          ),
      ],
      decisionId: 'd-multi',
      nonce: 'n-1',
      multiple: true,
      minSelected: minSelected,
      maxSelected: maxSelected,
      checkedOptionIds: <HudElementId>[for (final c in checked) id(c)],
    ),
  ],
);

void main() {
  late MockGlassDriver driver;
  late DateTime clock;
  late List<String> warnings;
  late DisplayArbiter arbiter;
  late List<ArbiterDecision> decisions;
  late List<ArbiterRender> renders;

  setUp(() async {
    clock = DateTime.utc(2026, 1, 1, 12);
    driver = MockGlassDriver(clock: () => clock);
    await driver.connect(const GlassTarget(driverId: 'mock'));
    warnings = <String>[];
    decisions = <ArbiterDecision>[];
    renders = <ArbiterRender>[];
    arbiter = DisplayArbiter(
      driver: driver,
      now: () => clock,
      onWarning: warnings.add,
    );
    arbiter.decisions.listen(decisions.add);
    arbiter.renders.listen(renders.add);
    arbiter.start();
    await pump();
  });

  tearDown(() async {
    await arbiter.dispose();
    await driver.dispose();
  });

  void gesture(GestureKind kind) => arbiter.onGesture(
    InputEvent(
      kind: kind,
      surface: InputSurface.glassTemple,
      occurredAt: clock,
    ),
  );

  LayoutElement pick() => arbiter.currentLayout!.elementById('pick')!;
  List<bool?> checks() => pick().subRows.map((r) => r.checked).toList();

  test('swipe moves focus through the options to Done; tap toggles', () async {
    arbiter.submit(multiDoc());
    await pump();
    expect(pick().focusItemId, 'o0');
    expect(checks(), <bool?>[false, false, false, null]);

    gesture(GestureKind.singleTap); // toggle o0 on
    await pump();
    expect(checks(), <bool?>[true, false, false, null]);
    expect(pick().focusItemId, 'o0', reason: 'toggling keeps focus');
    expect(renders.last.reason, ArbiterRenderReason.selectionMove);

    gesture(GestureKind.swipeDown);
    gesture(GestureKind.swipeDown);
    gesture(GestureKind.swipeDown);
    await pump();
    expect(pick().focusItemId, 'pick-done');

    gesture(GestureKind.swipeUp);
    gesture(GestureKind.swipeUp);
    await pump();
    expect(pick().focusItemId, 'o1');
    gesture(GestureKind.singleTap);
    await pump();
    expect(checks(), <bool?>[true, true, false, null]);
    gesture(GestureKind.singleTap); // toggle o1 off again
    await pump();
    expect(checks(), <bool?>[true, false, false, null]);
    expect(decisions, isEmpty, reason: 'only Done answers');
  });

  test('Done submits the checked ids in option order, with the nonce', () async {
    arbiter.submit(multiDoc(checked: <String>['o2']));
    await pump();
    // Check o0 as well, in the opposite order to the option order.
    gesture(GestureKind.singleTap);
    await pump();
    for (var i = 0; i < 3; i++) {
      gesture(GestureKind.swipeDown);
    }
    await pump();
    gesture(GestureKind.singleTap); // Done
    await pump();
    expect(decisions, hasLength(1));
    final decision = decisions.single;
    expect(decision.decisionId, 'd-multi');
    expect(decision.choiceIds, <String>['o0', 'o2']);
    expect(decision.choiceId, isEmpty);
    expect(decision.confirmed, isFalse);
    expect(decision.nonce, 'n-1');
    expect(decision.documentId, 'multi-doc');
    // The receipt replaces the decision, like any answer.
    expect(
      arbiter.currentLayout!.elements.map((e) => e.text).join(' '),
      contains('2 selected · sending'),
    );
    final json = decisionResponseJson(
      decisionId: decision.decisionId,
      nonce: decision.nonce ?? '',
      choiceId: decision.choiceId,
      confirmed: decision.confirmed,
      choiceIds: decision.choiceIds,
    );
    expect(json['choiceIds'], <String>['o0', 'o2']);
    expect(json['choiceId'], '');
  });

  test('a single choice answer has no choiceIds on the wire', () {
    final json = decisionResponseJson(
      decisionId: 'd',
      nonce: 'n',
      choiceId: 'yes',
      confirmed: false,
    );
    expect(json.containsKey('choiceIds'), isFalse);
  });

  test('maxSelected refuses a further check but allows unchecking', () async {
    arbiter.submit(multiDoc(maxSelected: 2));
    await pump();
    gesture(GestureKind.singleTap); // o0
    gesture(GestureKind.swipeDown);
    gesture(GestureKind.singleTap); // o1
    gesture(GestureKind.swipeDown);
    await pump();
    gesture(GestureKind.singleTap); // o2 would be the third
    await pump();
    expect(checks(), <bool?>[true, true, false, null]);
    expect(warnings.last, contains('maximum reached'));
    gesture(GestureKind.swipeUp);
    gesture(GestureKind.singleTap); // uncheck o1
    gesture(GestureKind.swipeDown);
    gesture(GestureKind.singleTap); // now o2 fits
    await pump();
    expect(checks(), <bool?>[true, false, true, null]);
  });

  test('Done below minSelected is ignored and says how many are missing',
      () async {
    arbiter.submit(multiDoc(minSelected: 2));
    await pump();
    expect(pick().subRows.last.label, 'Done (pick 2 more)');
    for (var i = 0; i < 3; i++) {
      gesture(GestureKind.swipeDown);
    }
    await pump();
    gesture(GestureKind.singleTap);
    await pump();
    expect(decisions, isEmpty);
    expect(warnings.last, contains('Done ignored'));
    // Check two options, then Done answers.
    for (var i = 0; i < 3; i++) {
      gesture(GestureKind.swipeUp);
    }
    gesture(GestureKind.singleTap);
    gesture(GestureKind.swipeDown);
    gesture(GestureKind.singleTap);
    await pump();
    expect(pick().subRows.last.label, 'Done');
    gesture(GestureKind.swipeDown);
    gesture(GestureKind.swipeDown);
    gesture(GestureKind.singleTap);
    await pump();
    expect(decisions.single.choiceIds, <String>['o0', 'o1']);
  });

  test('Done with nothing checked answers an empty list when min is 0',
      () async {
    arbiter.submit(multiDoc());
    await pump();
    for (var i = 0; i < 3; i++) {
      gesture(GestureKind.swipeDown);
    }
    gesture(GestureKind.singleTap);
    await pump();
    expect(decisions.single.choiceIds, isEmpty);
    expect(
      arbiter.currentLayout!.elements.map((e) => e.text).join(' '),
      contains('None selected'),
    );
  });

  group('decision frame', () {
    PageLayout compile(HudDocument document) =>
        HudCompiler(profile: g2DriverProfile).compile(
          document,
          now: clock,
        );

    List<Uint8List> bitmapsOf(HudDocument document) {
      final plan = planG2DecisionPage(
        compile(document),
        pageIndex: 0,
        now: clock,
      );
      expect(plan, isNotNull);
      return buildG2PlanBitmaps(plan!);
    }

    int differing(List<Uint8List> a, List<Uint8List> b) {
      expect(a.length, b.length);
      var count = 0;
      for (var i = 0; i < a.length; i++) {
        if (!_same(a[i], b[i])) count++;
      }
      return count;
    }

    test('a toggle changes only the cursor image', () {
      final plain = bitmapsOf(multiDoc());
      final toggled = bitmapsOf(multiDoc(checked: <String>['o1']));
      expect(differing(plain, toggled), 1);
    });

    test('a focus move changes only the cursor image', () {
      final first = multiDoc();
      final moved = first.withSelection('pick', id('o1'));
      expect(differing(bitmapsOf(first), bitmapsOf(moved)), 1);
    });

    test('checked and unchecked rows paint different boxes', () {
      final scene = (List<bool?> checked) => decisionFrameScene(
        agent: 'Hermes',
        prompt: 'Which sources?',
        answers: const <String>['A', 'B', 'Done'],
        focused: 0,
        checked: checked,
      );
      final off = scene(<bool?>[false, false, null]).render();
      final on = scene(<bool?>[true, false, null]).render();
      var differs = false;
      for (var i = 0; i < off.levels.length; i++) {
        differs |= off.levels[i] != on.levels[i];
      }
      expect(differs, isTrue);
    });

    test('without checked the scene is the original single-choice frame', () {
      final a = decisionFrameScene(
        agent: 'Hermes',
        prompt: 'Pick one',
        answers: const <String>['A', 'B'],
        focused: 1,
      ).render();
      final b = decisionFrameScene(
        agent: 'Hermes',
        prompt: 'Pick one',
        answers: const <String>['A', 'B'],
        focused: 1,
        checked: null,
      ).render();
      expect(a.levels, b.levels);
    });

    test('eight options page through the list window with checkboxes', () {
      final doc = multiDoc(options: 8, checked: <String>['o5']);
      final layout = compile(doc);
      final plan = planG2DecisionPage(layout, pageIndex: 0, now: clock);
      expect(plan, isNotNull);
    });
  });
}

bool _same(Uint8List a, Uint8List b) {
  if (a.length != b.length) {
    return false;
  }
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) {
      return false;
    }
  }
  return true;
}
