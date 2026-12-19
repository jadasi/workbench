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
  bool holdGestures = false,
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
      holdGestures: holdGestures,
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

    test('choice block emits one fixed frame element with bindings', () {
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
      // The fixed decision frame (design system §5.3, §6) is one element:
      // the prompt rides in its text above the stacked answers.
      expect(layout.elementById('c-prompt'), isNull);
      final choice = layout.elementById('c')!;
      expect(choice.kind, LayoutElementKind.choice);
      expect(choice.text, 'Send it?');
      expect(choice.subRows, hasLength(2));
      expect(choice.rect.rowSpan, 3); // 1 prompt row + 2 answers.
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

    test('hold-capable profile binds hold to focus; one page lets swipe move focus', () {
      final compiler = HudCompiler(
        profile: profileWithout(choiceGestures: true, holdGestures: true),
      );
      final layout = compiler.compile(
        HudDocument(
          documentId: 'doc',
          blocks: <HudBlock>[
            HudChoiceBlock(
              elementId: id('c'),
              prompt: 'Send it?',
              options: <HudChoiceOption>[
                HudChoiceOption(optionId: id('yes'), label: 'Yes'),
                HudChoiceOption(optionId: id('no'), label: 'No'),
              ],
              decisionId: 'd1',
            ),
          ],
        ),
        now: fixedNow,
      );
      expect(
        layout.bindings,
        containsAll(<GestureBinding>[
          GestureBinding(
            kind: GestureKind.longPress,
            action: LayoutAction.claimFocus,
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
      // One page: nothing to page, so swipe moves focus too (owner,
      // 2026-12-19). These swipes never arm a high-risk confirm.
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
        ]),
      );
      expect(layout.pageCount, 1);
    });

    test('degraded profile keeps swipe selection and never binds hold', () {
      final compiler = HudCompiler(profile: previewTestProfile);
      final layout = compiler.compile(
        HudDocument(
          documentId: 'doc',
          blocks: <HudBlock>[
            HudChoiceBlock(
              elementId: id('c'),
              prompt: 'Send it?',
              options: <HudChoiceOption>[
                HudChoiceOption(optionId: id('yes'), label: 'Yes'),
                HudChoiceOption(optionId: id('no'), label: 'No'),
              ],
              decisionId: 'd1',
            ),
          ],
        ),
        now: fixedNow,
      );
      expect(
        layout.bindings
            .where((binding) => binding.kind == GestureKind.longPress),
        isEmpty,
      );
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
        ]),
      );
    });

    test('hold-capable profile does not bind hold without a decision', () {
      final compiler = HudCompiler(
        profile: profileWithout(choiceGestures: true, holdGestures: true),
      );
      final layout = compiler.compile(
        HudDocument(
          documentId: 'doc',
          blocks: <HudBlock>[
            HudTextBlock(elementId: id('t'), text: 'hello'),
          ],
        ),
        now: fixedNow,
      );
      expect(
        layout.bindings
            .where((binding) => binding.action == LayoutAction.claimFocus),
        isEmpty,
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

  group('HudCompiler figure data (B0c slice 4)', () {
    PageLayout compileDoc(HudDocument document) =>
        HudCompiler(profile: profileWithout()).compile(document, now: fixedNow);

    test('stat carries value, unit, label, delta, and trend data', () {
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
              trend: const [40, 41, 42],
            ),
          ],
        ),
      );
      final element = layout.elements.single;
      final figure = element.figure;
      expect(figure, isNotNull);
      expect(figure!.value, '42');
      expect(figure.unit, '%');
      expect(figure.label, 'CPU');
      expect(figure.delta, '+3');
      expect(figure.trend, <double>[40, 41, 42]);
      // The text fallback stays for text-only drivers.
      expect(element.text, 'CPU: 42 % +3');
    });

    test('spark carries one unnamed series with its label', () {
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
      final figure = element.figure!;
      expect(figure.label, 'temp');
      expect(figure.series, <LayoutFigureSeries>[
        const LayoutFigureSeries(points: [1, 5, 9, 3, 2]),
      ]);
      expect(element.text, 'temp: 1-9 (5)');
    });

    test('line carries named series and axis hints', () {
      final layout = compileDoc(
        HudDocument(
          documentId: 'doc',
          blocks: <HudBlock>[
            HudLineBlock(
              elementId: id('l'),
              xLabel: 'minutes',
              yLabel: 'percent',
              series: const [
                HudLineSeries(name: 'A', points: [0, 10, 4]),
                HudLineSeries(name: 'B', points: [2.5, 3]),
              ],
            ),
          ],
        ),
      );
      final element = layout.elements.single;
      final figure = element.figure!;
      expect(figure.xLabel, 'minutes');
      expect(figure.yLabel, 'percent');
      expect(figure.series, <LayoutFigureSeries>[
        const LayoutFigureSeries(name: 'A', points: [0, 10, 4]),
        const LayoutFigureSeries(name: 'B', points: [2.5, 3]),
      ]);
      expect(element.text, 'A: 0-10 (3); B: 2.5-3 (2)');
    });

    test('bar carries every bar and the orientation', () {
      final layout = compileDoc(
        HudDocument(
          documentId: 'doc',
          blocks: <HudBlock>[
            HudBarBlock(
              elementId: id('bar'),
              orientation: HudBarOrientation.horizontal,
              bars: const [
                HudBarEntry(label: 'A', value: 3),
                HudBarEntry(label: 'B', value: 7),
              ],
            ),
          ],
        ),
      );
      final element = layout.elements.single;
      final figure = element.figure!;
      expect(figure.bars, <LayoutFigureBar>[
        const LayoutFigureBar(label: 'A', value: 3),
        const LayoutFigureBar(label: 'B', value: 7),
      ]);
      expect(figure.orientation, LayoutBarOrientation.horizontal);
      expect(element.text, 'B: 7 (highest of 2)');
    });

    test('vertical bars map to the vertical layout orientation', () {
      final layout = compileDoc(
        HudDocument(
          documentId: 'doc',
          blocks: <HudBlock>[
            HudBarBlock(
              elementId: id('bar'),
              orientation: HudBarOrientation.vertical,
              bars: const [HudBarEntry(label: 'A', value: 1)],
            ),
          ],
        ),
      );
      expect(
        layout.elements.single.figure!.orientation,
        LayoutBarOrientation.vertical,
      );
    });

    test('non-figure elements carry no figure data', () {
      final layout = compileDoc(
        HudDocument(
          documentId: 'doc',
          blocks: <HudBlock>[
            HudTextBlock(elementId: id('t'), text: 'plain text'),
            HudProgressBlock(
              elementId: id('p'),
              fraction: 0.5,
              label: 'Sync',
            ),
          ],
        ),
      );
      for (final element in layout.elements) {
        expect(element.figure, isNull);
      }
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

    test('tiles degrade to sequential order', () {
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

  group('HudCompiler row packing (B0c slice 2)', () {
    PageLayout compileDoc(
      HudDocument document, {
      bool paging = false,
      int columns = 48,
      int rows = 8,
    }) =>
        HudCompiler(
          profile: profileWithout(paging: paging, columns: columns, rows: rows),
        ).compile(document, now: fixedNow);

    HudRowBlock row({
      HudRowSplit split = HudRowSplit.half,
      required List<HudBlock> children,
    }) =>
        HudRowBlock(
          elementId: id('r'),
          split: split,
          children: children,
        );

    test('half split packs children side by side in one row band', () {
      final layout = compileDoc(
        HudDocument(
          documentId: 'doc',
          blocks: <HudBlock>[
            row(
              children: <HudBlock>[
                HudTextBlock(elementId: id('a'), text: 'left'),
                HudTextBlock(elementId: id('b'), text: 'right'),
              ],
            ),
          ],
        ),
      );
      expect(layout.elements.map((element) => element.elementId), <String>[
        'a',
        'b',
      ]);
      expect(
        layout.elements.map((element) => element.rect.column),
        <int>[0, 24],
      );
      expect(
        layout.elements.map((element) => element.rect.columnSpan),
        <int>[24, 24],
      );
      expect(
        layout.elements.map((element) => element.rect.row),
        <int>[0, 0],
      );
      expect(layout.pageCount, 1);
    });

    test('third and two-thirds splits divide the band proportionally', () {
      final thirds = compileDoc(
        HudDocument(
          documentId: 'doc',
          blocks: <HudBlock>[
            row(
              split: HudRowSplit.third,
              children: <HudBlock>[
                HudTextBlock(elementId: id('a'), text: 'left'),
                HudTextBlock(elementId: id('b'), text: 'right'),
              ],
            ),
          ],
        ),
      );
      expect(
        thirds.elements.map((element) => element.rect.columnSpan),
        <int>[16, 32],
      );
      expect(thirds.elements[1].rect.column, 16);

      final twoThirds = compileDoc(
        HudDocument(
          documentId: 'doc',
          blocks: <HudBlock>[
            row(
              split: HudRowSplit.twoThirds,
              children: <HudBlock>[
                HudTextBlock(elementId: id('a'), text: 'left'),
                HudTextBlock(elementId: id('b'), text: 'right'),
              ],
            ),
          ],
        ),
      );
      expect(
        twoThirds.elements.map((element) => element.rect.columnSpan),
        <int>[32, 16],
      );
      expect(twoThirds.elements[1].rect.column, 32);
    });

    test('band height is the taller child and later content starts after it',
        () {
      final layout = compileDoc(
        HudDocument(
          documentId: 'doc',
          blocks: <HudBlock>[
            row(
              children: <HudBlock>[
                HudTextBlock(elementId: id('a'), text: 'one\ntwo'),
                HudTextBlock(elementId: id('b'), text: 'right'),
              ],
            ),
            HudStatusBlock(
              elementId: id('s'),
              label: 'after',
              state: HudStatusState.active,
            ),
          ],
        ),
      );
      final status = layout.elements.firstWhere(
        (element) => element.elementId == 's',
      );
      // Band height 2, plus the top-level separator row between blocks.
      expect(status.rect.row, 3);
      expect(
        layout.elements
            .firstWhere((element) => element.elementId == 'a')
            .rect
            .rowSpan,
        2,
      );
      expect(
        layout.elements
            .firstWhere((element) => element.elementId == 'b')
            .rect
            .rowSpan,
        1,
      );
    });

    test('interactive children degrade the row to stack order', () {
      final layout = compileDoc(
        HudDocument(
          documentId: 'doc',
          blocks: <HudBlock>[
            row(
              children: <HudBlock>[
                HudTextBlock(elementId: id('a'), text: 'left'),
                HudListBlock(
                  elementId: id('l'),
                  items: <HudListItem>[
                    HudListItem(itemId: id('i1'), text: 'item'),
                  ],
                ),
              ],
            ),
          ],
        ),
      );
      // Degraded rows keep full-width bands and stack order.
      expect(
        layout.elements.map((element) => element.rect.column),
        <int>[0, 0],
      );
      expect(
        layout.elements.map((element) => element.rect.columnSpan),
        <int>[48, 48],
      );
      expect(
        layout.elements.map((element) => element.rect.row),
        <int>[0, 2],
      );
    });

    test('bands narrower than the minimum usable width degrade', () {
      final layout = compileDoc(
        HudDocument(
          documentId: 'doc',
          blocks: <HudBlock>[
            row(
              children: <HudBlock>[
                HudTextBlock(elementId: id('a'), text: 'l'),
                HudTextBlock(elementId: id('b'), text: 'r'),
              ],
            ),
          ],
        ),
        columns: 3,
      );
      // Half of 3 columns is a 1-cell band, below the 2-cell minimum.
      expect(
        layout.elements.map((element) => element.rect.columnSpan),
        <int>[3, 3],
      );
      expect(
        layout.elements.map((element) => element.rect.row),
        <int>[0, 2],
      );
    });

    test('the band pages as an atomic unit', () {
      final layout = compileDoc(
        HudDocument(
          documentId: 'doc',
          blocks: <HudBlock>[
            HudTextBlock(elementId: id('t'), text: 'one\ntwo\nthree'),
            row(
              children: <HudBlock>[
                HudTextBlock(elementId: id('a'), text: 'left\nleft2'),
                HudTextBlock(elementId: id('b'), text: 'right'),
              ],
            ),
          ],
        ),
        paging: true,
        rows: 4,
      );
      expect(layout.pageCount, 2);
      final left = layout.elements
          .firstWhere((element) => element.elementId == 'a');
      final right = layout.elements
          .firstWhere((element) => element.elementId == 'b');
      // The band moved whole to the next page; both children share it.
      expect(left.pageIndex, 1);
      expect(right.pageIndex, 1);
      expect(left.rect.row, 0);
      expect(right.rect.row, 0);
      expect(right.rect.column, 24);
    });

    test('a band that cannot page degrades and children truncate', () {
      final layout = compileDoc(
        HudDocument(
          documentId: 'doc',
          blocks: <HudBlock>[
            HudTextBlock(elementId: id('t'), text: 'top'),
            row(
              children: <HudBlock>[
                HudTextBlock(elementId: id('a'), text: 'one\ntwo'),
                HudTextBlock(elementId: id('b'), text: 'right'),
              ],
            ),
          ],
        ),
        rows: 3,
      );
      // Band height 2 exceeds the remaining 1 row without paging, so the
      // row degrades; the left child truncates and the right drops.
      final left = layout.elements
          .firstWhere((element) => element.elementId == 'a');
      expect(left.truncated, isTrue);
      expect(left.text, 'one...');
      expect(
        layout.elements.any((element) => element.elementId == 'b'),
        isFalse,
      );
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

  group('HudCompiler fixed decision frame (B0c slice 5)', () {
    PageLayout compileDoc(HudDocument document, {bool paging = false}) =>
        HudCompiler(profile: profileWithout(paging: paging)).compile(
          document,
          now: fixedNow,
        );

    test('confirm frame keeps prompt, answers, and cancel focus in one rect', () {
      final layout = compileDoc(
        HudDocument(
          documentId: 'doc',
          blocks: <HudBlock>[
            HudConfirmBlock(
              elementId: id('k'),
              prompt: 'Delete?',
              decisionId: 'd1',
            ),
          ],
        ),
      );
      // One frame element: no separate prompt element, no answer elements.
      expect(layout.elements, hasLength(1));
      final frame = layout.elements.single;
      expect(frame.elementId, 'k');
      expect(frame.kind, LayoutElementKind.choice);
      expect(frame.text, 'Delete?');
      expect(frame.subRows.map((row) => row.itemId), <String>[
        'k-confirm',
        'k-cancel',
      ]);
      // Safe default: focus starts on cancel.
      expect(frame.focusItemId, 'k-cancel');
      expect(frame.rect.rowSpan, 3); // 1 prompt row + 2 answers.
      expect(frame.decisionId, 'd1');
    });

    test('stakes ride above the prompt inside the frame rect', () {
      final layout = compileDoc(
        HudDocument(
          documentId: 'doc',
          blocks: <HudBlock>[
            HudConfirmBlock(
              elementId: id('k'),
              prompt: 'Pay vendor ending 4412',
              decisionId: 'd1',
              risk: HudRisk.high,
              stakes: 'Amount 240.00',
            ),
          ],
        ),
      );
      final frame = layout.elements.single;
      // Text fallback for the subject-band hero: stakes first, prompt below.
      expect(frame.text, 'Amount 240.00\nPay vendor ending 4412');
      expect(frame.subRows, hasLength(2));
      expect(frame.rect.rowSpan, 4); // 1 stakes + 1 prompt + 2 answers.
    });

    test('wrapped stakes stay inside the frame rect', () {
      final layout = compileDoc(
        HudDocument(
          documentId: 'doc',
          blocks: <HudBlock>[
            HudConfirmBlock(
              elementId: id('k'),
              prompt: 'Pay?',
              stakes: 'word ' * 20, // wraps across several rows at 48 cols
            ),
          ],
        ),
      );
      final frame = layout.elements.single;
      final lines = frame.text!.split('\n');
      expect(lines.length, greaterThan(2)); // wrapped stakes + prompt.
      expect(frame.rect.rowSpan, lines.length + 2);
      expect(frame.subRows, hasLength(2));
    });

    test('empty stakes add no frame rows', () {
      final layout = compileDoc(
        HudDocument(
          documentId: 'doc',
          blocks: <HudBlock>[
            HudConfirmBlock(
              elementId: id('k'),
              prompt: 'Delete?',
              stakes: '',
            ),
          ],
        ),
      );
      final frame = layout.elements.single;
      expect(frame.text, 'Delete?');
      expect(frame.rect.rowSpan, 3);
    });

    test('a wrapped prompt stays inside the frame rect', () {
      final layout = compileDoc(
        HudDocument(
          documentId: 'doc',
          blocks: <HudBlock>[
            HudChoiceBlock(
              elementId: id('c'),
              prompt: 'word ' * 20, // wraps across several rows at 48 cols
              options: <HudChoiceOption>[
                HudChoiceOption(optionId: id('a'), label: 'A'),
                HudChoiceOption(optionId: id('b'), label: 'B'),
              ],
            ),
          ],
        ),
      );
      final frame = layout.elements.single;
      final promptLines = frame.text!.split('\n');
      expect(promptLines.length, greaterThan(1));
      expect(frame.rect.rowSpan, promptLines.length + 2);
      expect(frame.subRows, hasLength(2));
    });

    test('paged choices keep the frame with a windowed answer stack', () {
      final layout = compileDoc(
        HudDocument(
          documentId: 'doc',
          blocks: <HudBlock>[
            HudChoiceBlock(
              elementId: id('c'),
              prompt: 'Pick one',
              decisionId: 'd1',
              options: <HudChoiceOption>[
                for (var i = 1; i <= 8; i++)
                  HudChoiceOption(optionId: id('o$i'), label: 'option $i'),
              ],
              selectedOptionId: id('o8'),
            ),
          ],
        ),
        paging: true,
      );
      final frame = layout.elements.single;
      expect(frame.kind, LayoutElementKind.list);
      expect(frame.text, 'Pick one');
      expect(frame.subRows, isNotEmpty);
      expect(frame.subRows.length, lessThan(8));
      expect(frame.truncated, isTrue);
      expect(frame.focusItemId, 'o8');
      expect(frame.rect.rowSpan, 1 + frame.subRows.length);
    });

    test('content after a decision starts below the frame', () {
      final layout = compileDoc(
        HudDocument(
          documentId: 'doc',
          blocks: <HudBlock>[
            HudConfirmBlock(
              elementId: id('k'),
              prompt: 'Delete?',
              decisionId: 'd1',
            ),
            HudTextBlock(elementId: id('t'), text: 'after'),
          ],
        ),
      );
      final frame = layout.elementById('k')!;
      final after = layout.elementById('t')!;
      // One blank separator row sits between adjacent top-level blocks.
      expect(after.rect.row, frame.rect.row + frame.rect.rowSpan + 1);
    });
  });

  group('HudCompiler decision status strip and provenance (B0c slice 1)', () {
    PageLayout compileDoc(HudDocument document) =>
        HudCompiler(profile: profileWithout()).compile(document, now: fixedNow);

    HudDocument decisionDoc({
      Duration? documentTtl,
      required HudBlock decision,
      HudBlock? footer,
    }) {
      final blocks = <HudBlock>[
        HudHeaderBlock(elementId: id('h'), title: 'Hermes asks'),
        decision,
        ?footer,
      ];
      return HudDocument(
        documentId: 'doc',
        blocks: blocks,
        ttl: documentTtl,
      );
    }

    HudConfirmBlock highRiskConfirm({Duration? ttl}) => HudConfirmBlock(
      elementId: id('c'),
      prompt: 'Pay vendor',
      risk: HudRisk.high,
      ttl: ttl,
    );

    test('high-risk confirm adds the risk tag and countdown to the header', () {
      final layout = compileDoc(
        decisionDoc(decision: highRiskConfirm(ttl: const Duration(seconds: 55))),
      );
      final header = layout.elementById('h')!;
      expect(header.kind, LayoutElementKind.header);
      expect(header.rect.rowSpan, 2);
      expect(header.text, 'Hermes asks\nHigh risk 0:55');
    });

    test('low and medium risk carry the countdown without a risk tag', () {
      for (final risk in <HudRisk>[HudRisk.low, HudRisk.medium]) {
        final layout = compileDoc(
          decisionDoc(
            decision: HudConfirmBlock(
              elementId: id('c'),
              prompt: 'p',
              risk: risk,
              ttl: const Duration(seconds: 30),
            ),
          ),
        );
        final header = layout.elementById('h')!;
        expect(header.rect.rowSpan, 2);
        expect(header.text, 'Hermes asks\n0:30');
      }
    });

    test('countdown formats minutes and seconds', () {
      final layout = compileDoc(
        decisionDoc(decision: highRiskConfirm(ttl: const Duration(seconds: 90))),
      );
      expect(layout.elementById('h')!.text, 'Hermes asks\nHigh risk 1:30');
    });

    test('decision ttl wins over the document ttl', () {
      final layout = compileDoc(
        decisionDoc(
          documentTtl: const Duration(minutes: 5),
          decision: highRiskConfirm(ttl: const Duration(seconds: 42)),
        ),
      );
      expect(layout.elementById('h')!.text, 'Hermes asks\nHigh risk 0:42');
    });

    test('decision block ttl is the effective page deadline', () {
      // The compiler folds the decision block's own ttl into the layout's
      // expiresAt so the frame countdown and the arbiter expiry agree.
      final layout = compileDoc(
        decisionDoc(
          documentTtl: const Duration(minutes: 5),
          decision: highRiskConfirm(ttl: const Duration(seconds: 42)),
        ),
      );
      expect(
        layout.expiresAt,
        fixedNow.add(const Duration(seconds: 42)),
      );
    });

    test('document ttl is the deadline when no decision carries one', () {
      final layout = compileDoc(
        decisionDoc(
          documentTtl: const Duration(seconds: 60),
          decision: highRiskConfirm(),
        ),
      );
      expect(
        layout.expiresAt,
        fixedNow.add(const Duration(seconds: 60)),
      );
    });

    test('decision elements carry the owning agent name', () {
      final confirmLayout = compileDoc(
        decisionDoc(
          decision: HudConfirmBlock(
            elementId: id('c'),
            prompt: 'Pay vendor',
            risk: HudRisk.high,
            agent: 'hermes',
          ),
        ),
      );
      expect(confirmLayout.elementById('c')!.agent, 'hermes');

      final choiceLayout = compileDoc(
        decisionDoc(
          decision: HudChoiceBlock(
            elementId: id('c'),
            prompt: 'p',
            options: <HudChoiceOption>[
              HudChoiceOption(optionId: id('o1'), label: 'one'),
              HudChoiceOption(optionId: id('o2'), label: 'two'),
            ],
            agent: 'atlas',
          ),
        ),
      );
      expect(choiceLayout.elementById('c')!.agent, 'atlas');
    });

    test('decision elements without an agent carry null', () {
      final layout = compileDoc(
        decisionDoc(decision: highRiskConfirm()),
      );
      expect(layout.elementById('c')!.agent, isNull);
    });

    test('decision without a ttl falls back to the document ttl', () {
      final layout = compileDoc(
        decisionDoc(
          documentTtl: const Duration(seconds: 42),
          decision: highRiskConfirm(),
        ),
      );
      expect(layout.elementById('h')!.text, 'Hermes asks\nHigh risk 0:42');
    });

    test('choice countdown works without a confirm', () {
      final layout = compileDoc(
        decisionDoc(
          decision: HudChoiceBlock(
            elementId: id('c'),
            prompt: 'p',
            options: <HudChoiceOption>[
              HudChoiceOption(optionId: id('o1'), label: 'one'),
              HudChoiceOption(optionId: id('o2'), label: 'two'),
            ],
            ttl: const Duration(seconds: 90),
          ),
        ),
      );
      expect(layout.elementById('h')!.text, 'Hermes asks\n1:30');
    });

    test('a plain expiring document keeps the header to one row', () {
      final layout = compileDoc(
        HudDocument(
          documentId: 'doc',
          ttl: const Duration(seconds: 42),
          blocks: <HudBlock>[
            HudHeaderBlock(elementId: id('h'), title: 'Status'),
            HudTextBlock(elementId: id('t'), text: 'hi'),
          ],
        ),
      );
      final header = layout.elementById('h')!;
      expect(header.rect.rowSpan, 1);
      expect(header.text, 'Status');
    });

    test('a high-risk decision without a deadline still shows the risk tag', () {
      final layout = compileDoc(
        decisionDoc(decision: highRiskConfirm()),
      );
      final header = layout.elementById('h')!;
      expect(header.rect.rowSpan, 2);
      expect(header.text, 'Hermes asks\nHigh risk');
    });

    test('a low-risk decision without a deadline keeps one header row', () {
      final layout = compileDoc(
        decisionDoc(
          decision: HudConfirmBlock(elementId: id('c'), prompt: 'p'),
        ),
      );
      final header = layout.elementById('h')!;
      expect(header.rect.rowSpan, 1);
      expect(header.text, 'Hermes asks');
    });

    test('header status icons reach the layout element', () {
      final layout = compileDoc(
        HudDocument(
          documentId: 'doc',
          blocks: <HudBlock>[
            HudHeaderBlock(
              elementId: id('h'),
              title: 'Status',
              statusIconIds: const ['battery', 'mic'],
            ),
          ],
        ),
      );
      final header = layout.elements.single;
      expect(header.statusIcons, <String>['battery', 'mic']);
      expect(header.text, 'Status');
    });

    test('provenance footer renders source and freshness', () {
      final layout = compileDoc(
        HudDocument(
          documentId: 'doc',
          blocks: <HudBlock>[
            HudFooterBlock(
              elementId: id('f'),
              source: 'Host monitor',
              freshness: 'live',
            ),
          ],
        ),
      );
      final footer = layout.elements.single;
      expect(footer.kind, LayoutElementKind.footer);
      expect(footer.text, 'Host monitor · live');
    });

    test('provenance footer accepts source only or freshness only', () {
      final sourceOnly = compileDoc(
        HudDocument(
          documentId: 'doc',
          blocks: <HudBlock>[
            HudFooterBlock(elementId: id('f'), source: 'Storage agent'),
          ],
        ),
      );
      expect(sourceOnly.elements.single.text, 'Storage agent');

      final freshnessOnly = compileDoc(
        HudDocument(
          documentId: 'doc',
          blocks: <HudBlock>[
            HudFooterBlock(elementId: id('f'), freshness: '5 min ago'),
          ],
        ),
      );
      expect(freshnessOnly.elements.single.text, '5 min ago');
    });

    test('hints win over provenance when both are set', () {
      final layout = compileDoc(
        HudDocument(
          documentId: 'doc',
          blocks: <HudBlock>[
            HudFooterBlock(
              elementId: id('f'),
              hints: const [
                HudFooterHint(gesture: 'tap', label: 'select'),
              ],
              source: 'Host monitor',
              freshness: 'live',
            ),
          ],
        ),
      );
      expect(layout.elements.single.text, 'tap select');
    });
  });
}
