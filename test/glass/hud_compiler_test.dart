import 'package:even_g2_r1_poc/src/glass/glass_capabilities.dart';
import 'package:even_g2_r1_poc/src/glass/glass_gesture.dart';
import 'package:even_g2_r1_poc/src/glass/hud_compiler.dart';
import 'package:even_g2_r1_poc/src/glass/hud_document.dart';
import 'package:even_g2_r1_poc/src/glass/page_layout.dart';
import 'package:flutter_test/flutter_test.dart';

HudElementId id(String value) => HudElementId.parse(value);

final DateTime fixedNow = DateTime.utc(2026, 1, 1, 12);

GlassDeviceProfile profileWithout({
  bool paging = false,
  bool choiceGestures = false,
  int columns = 48,
  int rows = 8,
}) {
  return GlassDeviceProfile(
    deviceId: 'test',
    displayName: 'Test HUD',
    metrics: DeviceMetrics(columnCount: columns, rowCount: rows),
    capabilities: GlassCapabilities(
      textPages: true,
      paging: paging,
      choiceGestures: choiceGestures,
    ),
  );
}

void main() {
  group('wrapTextCells', () {
    const metrics = MonospaceGlyphMetrics(maxColumns: 10);

    test('wraps on word boundaries', () {
      final lines = wrapTextCells('alpha beta gamma', 10, metrics);
      expect(lines, <String>['alpha beta', 'gamma']);
    });

    test('preserves explicit newlines and blank paragraphs', () {
      final lines = wrapTextCells('one\n\ntwo', 10, metrics);
      expect(lines, <String>['one', '', 'two']);
    });

    test('hard-splits over-long words and glues fragments', () {
      final lines = wrapTextCells('abcdefghij klm', 10, metrics);
      expect(lines, <String>['abcdefghij', 'klm']);
    });

    test('hard-split fragments glue without inserted spaces', () {
      // 15 chars at width 10: head 10 chars, remainder 5 chars glues with
      // the next word without an inserted space at the split point.
      final lines = wrapTextCells('abcdefghijklmno pq', 10, metrics);
      expect(lines, <String>['abcdefghij', 'klmno pq']);
    });

    test('never exceeds the cell limit', () {
      final text = 'word ' * 40;
      for (final line in wrapTextCells(text, 12, metrics)) {
        expect(line.length, lessThanOrEqualTo(12));
      }
    });
  });

  group('HudCompiler text flow', () {
    test('wraps text within the page grid', () {
      final compiler = HudCompiler(profile: previewTestProfile);
      final layout = compiler.compile(
        HudDocument(
          documentId: 'doc',
          blocks: <HudBlock>[
            HudTextBlock(
              elementId: id('t'),
              text: 'word ' * 30, // 150 chars -> 4 lines at 48 columns
            ),
          ],
        ),
        now: fixedNow,
      );
      expect(layout.pageCount, 1);
      final element = layout.elementById('t')!;
      final lines = element.text!.split('\n');
      expect(lines.length, greaterThan(1));
      for (final line in lines) {
        expect(line.runes.length, lessThanOrEqualTo(48));
      }
    });

    test('pages long text across pages on a paging device', () {
      final compiler = HudCompiler(profile: previewTestProfile);
      final lines = List.generate(20, (i) => 'line $i');
      final layout = compiler.compile(
        HudDocument(
          documentId: 'doc',
          blocks: <HudBlock>[
            HudTextBlock(elementId: id('t'), text: lines.join('\n')),
          ],
        ),
        now: fixedNow,
      );
      // 8 rows per page: pages of 8, 8, 4 lines.
      expect(layout.pageCount, 3);
      expect(layout.elementsOnPage(0), hasLength(1));
      expect(layout.elementsOnPage(2).single.text, 'line 16\nline 17\n'
          'line 18\nline 19');
    });

    test('truncates with an ellipsis on a non-paging device', () {
      final compiler = HudCompiler(profile: profileWithout());
      final lines = List.generate(20, (i) => 'line $i');
      final layout = compiler.compile(
        HudDocument(
          documentId: 'doc',
          blocks: <HudBlock>[
            HudTextBlock(elementId: id('t'), text: lines.join('\n')),
          ],
        ),
        now: fixedNow,
      );
      expect(layout.pageCount, 1);
      final element = layout.elementById('t')!;
      expect(element.truncated, isTrue);
      final rendered = element.text!.split('\n');
      expect(rendered, hasLength(8));
      expect(rendered.last, endsWith('...'));
    });
  });

  group('HudCompiler composite blocks', () {
    test('maps status states one-to-one', () {
      final compiler = HudCompiler(profile: previewTestProfile);
      final layout = compiler.compile(
        HudDocument(
          documentId: 'doc',
          blocks: <HudBlock>[
            for (final state in HudStatusState.values)
              HudStatusBlock(
                elementId: id('s-${state.name}'),
                label: state.name,
                state: state,
              ),
          ],
        ),
        now: fixedNow,
      );
      for (final state in HudStatusState.values) {
        final element = layout.elementById('s-${state.name}')!;
        expect(element.kind, LayoutElementKind.status);
        expect(
          element.status,
          switch (state) {
            HudStatusState.neutral => LayoutStatusState.neutral,
            HudStatusState.active => LayoutStatusState.active,
            HudStatusState.success => LayoutStatusState.success,
            HudStatusState.warning => LayoutStatusState.warning,
            HudStatusState.critical => LayoutStatusState.critical,
          },
        );
      }
    });

    test('key/value block keeps label and value rows', () {
      final compiler = HudCompiler(profile: previewTestProfile);
      final layout = compiler.compile(
        HudDocument(
          documentId: 'doc',
          blocks: <HudBlock>[
            HudKeyValueBlock(
              elementId: id('kv'),
              entries: const <HudKeyValueEntry>[
                HudKeyValueEntry(label: 'Battery', value: '82%'),
                HudKeyValueEntry(label: 'Link', value: 'BLE'),
              ],
            ),
          ],
        ),
        now: fixedNow,
      );
      final element = layout.elementById('kv')!;
      expect(element.kind, LayoutElementKind.keyValues);
      expect(element.subRows, hasLength(2));
      expect(element.subRows.first.label, 'Battery');
      expect(element.subRows.first.value, '82%');
    });

    test('choice block emits prompt and option elements with bindings', () {
      final compiler = HudCompiler(profile: previewTestProfile);
      final layout = compiler.compile(
        HudDocument(
          documentId: 'doc',
          blocks: <HudBlock>[
            HudChoiceBlock(
              elementId: id('c'),
              prompt: 'Send it?',
              options: <HudChoiceOption>[
                HudChoiceOption(
                  optionId: HudElementId.parse('yes'),
                  label: 'Yes',
                ),
                HudChoiceOption(
                  optionId: HudElementId.parse('no'),
                  label: 'No',
                ),
              ],
              decisionId: 'd1',
            ),
          ],
        ),
        now: fixedNow,
      );
      expect(layout.elementById('c-prompt'), isNotNull);
      final choice = layout.elementById('c')!;
      expect(choice.kind, LayoutElementKind.choice);
      expect(choice.decisionId, 'd1');
      expect(choice.focusItemId, 'yes');
      expect(
        layout.bindings,
        containsAll(<GestureBinding>[
          GestureBinding(
            kind: GestureKind.swipeUp,
            action: LayoutAction.moveSelectionUp,
            targetElementId: 'c',
          ),
          GestureBinding(
            kind: GestureKind.swipeDown,
            action: LayoutAction.moveSelectionDown,
            targetElementId: 'c',
          ),
          GestureBinding(
            kind: GestureKind.singleTap,
            action: LayoutAction.selectFocused,
            targetElementId: 'c',
          ),
          const GestureBinding(
            kind: GestureKind.doubleTap,
            action: LayoutAction.dismiss,
          ),
        ]),
      );
    });

    test('confirm block defaults focus to cancel', () {
      final compiler = HudCompiler(profile: previewTestProfile);
      final layout = compiler.compile(
        HudDocument(
          documentId: 'doc',
          blocks: <HudBlock>[
            HudConfirmBlock(elementId: id('c'), prompt: 'Delete?'),
          ],
        ),
        now: fixedNow,
      );
      final element = layout.elementById('c')!;
      expect(element.focusItemId, 'c-cancel');
      expect(
        element.subRows.map((row) => row.itemId),
        containsAll(<String>['c-confirm', 'c-cancel']),
      );
    });

    test('list window centers on selection and flags truncation', () {
      final compiler = HudCompiler(
        profile: profileWithout(paging: true, rows: 4),
      );
      final layout = compiler.compile(
        HudDocument(
          documentId: 'doc',
          blocks: <HudBlock>[
            HudListBlock(
              elementId: id('l'),
              items: <HudListItem>[
                for (var i = 1; i <= 10; i++)
                  HudListItem(itemId: id('i$i'), text: 'item $i'),
              ],
              selectedItemId: id('i8'),
            ),
          ],
        ),
        now: fixedNow,
      );
      final element = layout.elementById('l')!;
      expect(element.subRows, hasLength(4));
      expect(element.truncated, isTrue);
      // Window anchored around item 8: items 6..9 (start clamped to count-space).
      expect(element.subRows.map((row) => row.itemId), <String>[
        'i6', 'i7', 'i8', 'i9',
      ]);
      expect(element.focusItemId, 'i8');
    });

    test('full list fits without truncation', () {
      final compiler = HudCompiler(profile: previewTestProfile);
      final layout = compiler.compile(
        HudDocument(
          documentId: 'doc',
          blocks: <HudBlock>[
            HudListBlock(
              elementId: id('l'),
              items: <HudListItem>[
                for (var i = 1; i <= 6; i++)
                  HudListItem(itemId: id('i$i'), text: 'item $i'),
              ],
            ),
          ],
        ),
        now: fixedNow,
      );
      final element = layout.elementById('l')!;
      expect(element.subRows, hasLength(6));
      expect(element.truncated, isFalse);
    });
  });

  group('HudCompiler document-level output', () {
    test('TTL becomes an absolute expiry and title becomes the footer', () {
      final compiler = HudCompiler(profile: previewTestProfile);
      final layout = compiler.compile(
        HudDocument(
          documentId: 'doc',
          title: 'Briefing',
          ttl: const Duration(seconds: 30),
          blocks: <HudBlock>[
            HudTextBlock(elementId: id('t'), text: 'hi'),
          ],
        ),
        now: fixedNow,
      );
      expect(layout.expiresAt, fixedNow.add(const Duration(seconds: 30)));
      expect(layout.footerText, 'Briefing');
      expect(layout.documentId, 'doc');
      expect(layout.layoutId, startsWith('doc@'));
    });

    test('documents without ttl carry no expiry', () {
      final compiler = HudCompiler(profile: previewTestProfile);
      final layout = compiler.compile(
        HudDocument(
          documentId: 'doc',
          blocks: <HudBlock>[
            HudTextBlock(elementId: id('t'), text: 'hi'),
          ],
        ),
        now: fixedNow,
      );
      expect(layout.expiresAt, isNull);
    });

    test('invalid documents still throw from the document constructor', () {
      expect(
        () => HudDocument(
          documentId: 'doc',
          blocks: <HudBlock>[
            HudTextBlock(elementId: id('t'), text: 'a\u0000b'),
          ],
        ),
        throwsA(isA<HudValidationException>()),
      );
    });
  });

  group('HudCompiler Tier 1 and Tier 2 blocks', () {
    PageLayout compileDoc(HudDocument document,
            {bool paging = false}) =>
        HudCompiler(profile: profileWithout(paging: paging))
            .compile(document, now: fixedNow);

    test('header compiles to one row with title and agent', () {
      final layout = compileDoc(
        HudDocument(
          documentId: 'doc',
          blocks: <HudBlock>[
            HudHeaderBlock(
              elementId: id('h'),
              title: 'Status',
              agent: 'Hermes',
            ),
          ],
        ),
      );
      final element = layout.elements.single;
      expect(element.kind, LayoutElementKind.header);
      expect(element.text, 'Status · Hermes');
      expect(element.rect.rowSpan, 1);
    });

    test('header without agent is just the title', () {
      final layout = compileDoc(
        HudDocument(
          documentId: 'doc',
          blocks: <HudBlock>[
            HudHeaderBlock(elementId: id('h'), title: 'Status'),
          ],
        ),
      );
      expect(layout.elements.single.text, 'Status');
    });

    test('badge renders count or label', () {
      final withCount = compileDoc(
        HudDocument(
          documentId: 'doc',
          blocks: <HudBlock>[
            HudBadgeBlock(elementId: id('b'), count: 3),
          ],
        ),
      );
      expect(withCount.elements.single.kind, LayoutElementKind.badge);
      expect(withCount.elements.single.text, '[3]');

      final withLabel = compileDoc(
        HudDocument(
          documentId: 'doc',
          blocks: <HudBlock>[
            HudBadgeBlock(elementId: id('b'), label: 'new'),
          ],
        ),
      );
      expect(withLabel.elements.single.text, 'new');
    });

    test('footer joins hints and skips empty hint bars', () {
      final layout = compileDoc(
        HudDocument(
          documentId: 'doc',
          blocks: <HudBlock>[
            HudFooterBlock(
              elementId: id('f'),
              hints: const [
                HudFooterHint(gesture: 'tap', label: 'select'),
                HudFooterHint(gesture: '2×tap', label: 'back'),
              ],
            ),
          ],
        ),
      );
      expect(layout.elements.single.kind, LayoutElementKind.footer);
      expect(layout.elements.single.text, 'tap select · 2×tap back');

      final empty = compileDoc(
        HudDocument(
          documentId: 'doc',
          blocks: <HudBlock>[
            HudFooterBlock(elementId: id('f')),
          ],
        ),
      );
      expect(empty.elements, isEmpty);
    });

    test('stat text fallback is label: value unit delta', () {
      final layout = compileDoc(
        HudDocument(
          documentId: 'doc',
          blocks: <HudBlock>[
            HudStatBlock(
              elementId: id('s'),
              value: '42',
              unit: '%',
              label: 'CPU',
              delta: '+3',
            ),
          ],
        ),
      );
      final element = layout.elements.single;
      expect(element.kind, LayoutElementKind.stat);
      expect(element.text, 'CPU: 42 % +3');
    });

    test('stat without label or unit is just the value', () {
      final layout = compileDoc(
        HudDocument(
          documentId: 'doc',
          blocks: <HudBlock>[
            HudStatBlock(elementId: id('s'), value: '42'),
          ],
        ),
      );
      expect(layout.elements.single.text, '42');
    });

    test('spark fallback summarizes range and sample count', () {
      final layout = compileDoc(
        HudDocument(
          documentId: 'doc',
          blocks: <HudBlock>[
            HudSparkBlock(
              elementId: id('sp'),
              label: 'temp',
              series: const [1, 5, 9, 3, 2],
            ),
          ],
        ),
      );
      final element = layout.elements.single;
      expect(element.kind, LayoutElementKind.spark);
      expect(element.text, 'temp: 1-9 (5)');
    });

    test('line fallback summarizes each series', () {
      final layout = compileDoc(
        HudDocument(
          documentId: 'doc',
          blocks: <HudBlock>[
            HudLineBlock(
              elementId: id('l'),
              series: const [
                HudLineSeries(name: 'A', points: [0, 10, 4]),
                HudLineSeries(name: 'B', points: [2.5, 3]),
              ],
            ),
          ],
        ),
      );
      final element = layout.elements.single;
      expect(element.kind, LayoutElementKind.line);
      expect(element.text, 'A: 0-10 (3); B: 2.5-3 (2)');
    });

    test('bar fallback names the highest bar', () {
      final layout = compileDoc(
        HudDocument(
          documentId: 'doc',
          blocks: <HudBlock>[
            HudBarBlock(
              elementId: id('bar'),
              bars: const [
                HudBarEntry(label: 'A', value: 3),
                HudBarEntry(label: 'B', value: 7),
                HudBarEntry(label: 'C', value: 1),
              ],
            ),
          ],
        ),
      );
      final element = layout.elements.single;
      expect(element.kind, LayoutElementKind.bar);
      expect(element.text, 'B: 7 (highest of 3)');
    });

    test('long header lines ellipsize to one row', () {
      final layout = compileDoc(
        HudDocument(
          documentId: 'doc',
          blocks: <HudBlock>[
            HudHeaderBlock(elementId: id('h'), title: 'word ' * 30),
          ],
        ),
      );
      final element = layout.elements.single;
      expect(element.text!.length, lessThanOrEqualTo(48));
      expect(element.text, endsWith('...'));
    });
  });

  group('HudCompiler containers', () {
    PageLayout compileDoc(HudDocument document) =>
        HudCompiler(profile: profileWithout()).compile(document, now: fixedNow);

    test('stack children compile in order', () {
      final layout = compileDoc(
        HudDocument(
          documentId: 'doc',
          blocks: <HudBlock>[
            HudStackBlock(
              elementId: id('s'),
              children: <HudBlock>[
                HudTextBlock(elementId: id('a'), text: 'alpha'),
                HudStatusBlock(
                  elementId: id('b'),
                  label: 'beta',
                  state: HudStatusState.active,
                ),
              ],
            ),
          ],
        ),
      );
      expect(layout.elements.map((element) => element.elementId), <String>[
        'a',
        'b',
      ]);
    });

    test('card emits its title then children', () {
      final layout = compileDoc(
        HudDocument(
          documentId: 'doc',
          blocks: <HudBlock>[
            HudCardBlock(
              elementId: id('c'),
              title: 'Vitals',
              children: <HudBlock>[
                HudStatBlock(elementId: id('s'), value: '72', unit: 'bpm'),
              ],
            ),
          ],
        ),
      );
      expect(layout.elements.map((element) => element.elementId), <String>[
        'c-title',
        's',
      ]);
      expect(layout.elements.first.kind, LayoutElementKind.text);
      expect(layout.elements.first.text, 'Vitals');
    });

    test('row and tiles degrade to sequential order', () {
      final row = compileDoc(
        HudDocument(
          documentId: 'doc',
          blocks: <HudBlock>[
            HudRowBlock(
              elementId: id('r'),
              split: HudRowSplit.half,
              children: <HudBlock>[
                HudTextBlock(elementId: id('a'), text: 'left'),
                HudTextBlock(elementId: id('b'), text: 'right'),
              ],
            ),
          ],
        ),
      );
      expect(row.elements.map((element) => element.elementId), <String>[
        'a',
        'b',
      ]);

      final tiles = compileDoc(
        HudDocument(
          documentId: 'doc',
          blocks: <HudBlock>[
            HudTilesBlock(
              elementId: id('t'),
              children: <HudBlock>[
                HudTextBlock(elementId: id('a'), text: '1'),
                HudTextBlock(elementId: id('b'), text: '2'),
                HudTextBlock(elementId: id('c'), text: '3'),
              ],
            ),
          ],
        ),
      );
      expect(tiles.elements.map((element) => element.elementId), <String>[
        'a',
        'b',
        'c',
      ]);
    });

    test('nested containers flatten recursively', () {
      final layout = compileDoc(
        HudDocument(
          documentId: 'doc',
          blocks: <HudBlock>[
            HudStackBlock(
              elementId: id('s'),
              children: <HudBlock>[
                HudCardBlock(
                  elementId: id('c'),
                  children: <HudBlock>[
                    HudStackBlock(
                      elementId: id('inner'),
                      children: <HudBlock>[
                        HudTextBlock(elementId: id('x'), text: 'deep'),
                      ],
                    ),
                  ],
                ),
              ],
            ),
          ],
        ),
      );
      expect(layout.elements.map((element) => element.elementId), <String>[
        'x',
      ]);
    });
  });

  group('HudCompiler choice paging (design system §5.5)', () {
    PageLayout compileDoc(HudDocument document) =>
        HudCompiler(profile: profileWithout()).compile(document, now: fixedNow);

    HudChoiceBlock choiceWithOptions(int count, {String? selected}) =>
        HudChoiceBlock(
          elementId: id('c'),
          prompt: 'Pick one',
          decisionId: 'decision-1',
          options: <HudChoiceOption>[
            for (var i = 1; i <= count; i++)
              HudChoiceOption(optionId: id('o$i'), label: 'option $i'),
          ],
          selectedOptionId: selected == null ? null : id(selected),
        );

    test('four options render inline as a choice', () {
      final layout = compileDoc(
        HudDocument(documentId: 'doc', blocks: [choiceWithOptions(4)]),
      );
      final element = layout.elements
          .firstWhere((element) => element.elementId == 'c');
      expect(element.kind, LayoutElementKind.choice);
      expect(element.subRows, hasLength(4));
      expect(element.truncated, isFalse);
      expect(element.decisionId, 'decision-1');
    });

    test('five options render as a firmware list with decision state', () {
      final layout = compileDoc(
        HudDocument(documentId: 'doc', blocks: [choiceWithOptions(5)]),
      );
      final element = layout.elements
          .firstWhere((element) => element.elementId == 'c');
      expect(element.kind, LayoutElementKind.list);
      expect(element.decisionId, 'decision-1');
      expect(element.focusItemId, isNotNull);
    });

    test('eight options page a window around the selection', () {
      final layout = compileDoc(
        HudDocument(
          documentId: 'doc',
          blocks: [choiceWithOptions(8, selected: 'o8')],
        ),
      );
      final element = layout.elements
          .firstWhere((element) => element.elementId == 'c');
      expect(element.kind, LayoutElementKind.list);
      // The selection window is centred on the selected item and the
      // hidden neighbours are flagged as truncated.
      expect(element.subRows, isNotEmpty);
      expect(element.subRows.length, lessThan(8));
      expect(element.truncated, isTrue);
      expect(element.focusItemId, 'o8');
    });

    test('confirm stays an inline choice', () {
      final layout = compileDoc(
        HudDocument(
          documentId: 'doc',
          blocks: [
            HudConfirmBlock(
              elementId: id('k'),
              prompt: 'Sure?',
              decisionId: 'decision-2',
            ),
          ],
        ),
      );
      final element = layout.elements
          .firstWhere((element) => element.elementId == 'k');
      expect(element.kind, LayoutElementKind.choice);
      expect(element.subRows, hasLength(2));
    });

    test('more than eight options are rejected by validation', () {
      expect(
        () => HudDocument(
          documentId: 'doc',
          blocks: [choiceWithOptions(HudDocument.maximumOptions + 1)],
        ),
        throwsA(
          isA<HudValidationException>().having(
            (error) => error.message,
            'message',
            contains('maximum'),
          ),
        ),
      );
    });
  });
}
