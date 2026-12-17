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
}
