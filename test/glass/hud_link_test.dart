// Contract revision 11: links. A list row with a url, and the `link`
// composition, open on the phone when the wearer selects them: the arbiter
// hands the url to the phone and still reports `ui.event open` to the owner.
// The `qr` component is gone.
import 'package:even_g2_r1_poc/src/glass/display_arbiter.dart';
import 'package:even_g2_r1_poc/src/glass/glass_driver.dart';
import 'package:even_g2_r1_poc/src/glass/glass_gesture.dart';
import 'package:even_g2_r1_poc/src/glass/hud_document.dart';
import 'package:even_g2_r1_poc/src/glass/hud_wire.dart';
import 'package:even_g2_r1_poc/src/glass/mock/mock_glass_driver.dart';
import 'package:flutter_test/flutter_test.dart';

Map<String, dynamic> _doc(List<Map<String, dynamic>> blocks) => {
  'documentId': 'links',
  'revision': 1,
  'blocks': blocks,
};

HudDocument _parse(List<Map<String, dynamic>> blocks) =>
    parseHudDocumentJson(_doc(blocks));

Map<String, dynamic> _link(Map<String, dynamic> props) => {
  'id': 'docs',
  'type': 'link',
  'props': props,
};

Map<String, dynamic> _list(String url) => {
  'id': 'rows',
  'type': 'list',
  'props': {
    'items': [
      {'itemId': 'plain', 'text': 'Plain row'},
      {'itemId': 'web', 'text': 'Release notes', 'url': url},
    ],
  },
};

void main() {
  test('revision 11+ lists link and drops qr', () {
    expect(hudContractRevision, greaterThanOrEqualTo(11));
    expect(hudWireComponentTypes, contains('link'));
    expect(hudWireComponentTypes, isNot(contains('qr')));
    expect(
      () => _parse([
        {
          'id': 'q',
          'type': 'qr',
          'props': {'data': 'x'},
        },
      ]),
      throwsA(isA<HudWireException>()),
    );
  });

  test('link expands to a one-row list that keeps the url', () {
    final document = _parse([
      _link({'url': 'https://example.invalid/docs', 'label': 'Open docs'}),
    ]);
    final list = document.blocks.single as HudListBlock;
    expect(list.elementId.value, 'docs');
    expect(list.items.single.itemId.value, 'open');
    expect(list.items.single.text, 'Open docs');
    expect(list.items.single.url, 'https://example.invalid/docs');
    final bare = _parse([
      _link({'url': 'https://example.invalid/docs'}),
    ]).blocks.single as HudListBlock;
    expect(bare.items.single.text, 'Open on phone');
  });

  test('a list row url round-trips through the wire', () {
    final document = _parse([_list('https://example.invalid/notes')]);
    final again = parseHudDocumentJson(hudDocumentToJson(document));
    final items = (again.blocks.single as HudListBlock).items;
    expect(items.first.url, isNull);
    expect(items.last.url, 'https://example.invalid/notes');
  });

  test('only absolute http(s) addresses without credentials are links', () {
    for (final bad in <String>[
      'javascript:alert(1)',
      'file:///etc/hosts',
      'intent://scan/#Intent;end',
      'tel:5550100',
      '/relative/path',
      'https://',
      'https://user:secret@example.invalid/',
    ]) {
      expect(
        () => _parse([_list(bad)]),
        throwsA(anything),
        reason: bad,
      );
    }
    expect(
      () => _parse([_list('https://example.invalid/${'a' * 2100}')]),
      throwsA(anything),
    );
    expect(
      () => _parse([_list('http://example.invalid/lan')]),
      returnsNormally,
    );
  });

  group('selecting a link row', () {
    late MockGlassDriver driver;
    late DisplayArbiter arbiter;
    final opened = <(String, String)>[];
    final events = <ArbiterEvent>[];
    final clock = DateTime.utc(2026, 1, 1, 12);

    Future<void> pump() => Future<void>.delayed(Duration.zero);

    InputEvent gesture(GestureKind kind) => InputEvent(
      kind: kind,
      surface: InputSurface.glassTemple,
      occurredAt: clock,
    );

    setUp(() async {
      opened.clear();
      events.clear();
      driver = MockGlassDriver(clock: () => clock);
      await driver.connect(const GlassTarget(driverId: 'preview'));
      arbiter = DisplayArbiter(
        driver: driver,
        now: () => clock,
        onOpenOnPhone: (url, label) => opened.add((url, label)),
      );
      arbiter.events.listen(events.add);
      arbiter.start();
      await pump();
    });

    tearDown(() async {
      await arbiter.dispose();
      await driver.dispose();
    });

    test('hands the url to the phone and reports open', () async {
      arbiter.submit(
        _parse([
          _link({'url': 'https://example.invalid/docs', 'label': 'Docs'}),
        ]),
      );
      await pump();
      arbiter.onGesture(gesture(GestureKind.singleTap));
      await pump();
      expect(opened, [('https://example.invalid/docs', 'Docs')]);
      expect(events.map((e) => (e.kind, e.elementId)), [('open', 'open')]);
    });

    test('an ordinary row opens nothing on the phone', () async {
      arbiter.submit(_parse([_list('https://example.invalid/notes')]));
      await pump();
      arbiter.onGesture(gesture(GestureKind.singleTap));
      await pump();
      expect(opened, isEmpty);
      expect(events.single.elementId, 'plain');
      arbiter.onGesture(gesture(GestureKind.swipeDown));
      await pump();
      arbiter.onGesture(gesture(GestureKind.singleTap));
      await pump();
      expect(opened.single.$1, 'https://example.invalid/notes');
    });
  });
}
