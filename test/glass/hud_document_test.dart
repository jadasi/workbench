import 'package:even_g2_r1_poc/src/glass/hud_document.dart';
import 'package:flutter_test/flutter_test.dart';

HudElementId id(String value) => HudElementId.parse(value);

void main() {
  group('HudElementId', () {
    test('accepts letter-start ids with digits, dash, underscore', () {
      expect(id('a').value, 'a');
      expect(id('elem-1_2').value, 'elem-1_2');
      expect(id('A' * 64).value.length, 64);
    });

    test('rejects empty, digit-start, illegal characters, overlong ids', () {
      expect(() => id(''), throwsA(isA<HudValidationException>()));
      expect(() => id('1abc'), throwsA(isA<HudValidationException>()));
      expect(() => id('a.b'), throwsA(isA<HudValidationException>()));
      expect(() => id('a b'), throwsA(isA<HudValidationException>()));
      expect(() => id('a' * 65), throwsA(isA<HudValidationException>()));
    });
  });

  group('HudDocument validation', () {
    test('rejects empty blocks', () {
      expect(
        () => HudDocument(documentId: 'doc', blocks: const []),
        throwsA(isA<HudValidationException>()),
      );
    });

    test('rejects empty documentId', () {
      expect(
        () => HudDocument(
          documentId: '  ',
          blocks: <HudBlock>[
            HudTextBlock(elementId: id('t'), text: 'hi'),
          ],
        ),
        throwsA(isA<HudValidationException>()),
      );
    });

    test('rejects duplicate element ids', () {
      expect(
        () => HudDocument(
          documentId: 'doc',
          blocks: <HudBlock>[
            HudTextBlock(elementId: id('t'), text: 'a'),
            HudTextBlock(elementId: id('t'), text: 'b'),
          ],
        ),
        throwsA(isA<HudValidationException>()),
      );
    });

    test('rejects control characters in text', () {
      expect(
        () => HudDocument(
          documentId: 'doc',
          blocks: <HudBlock>[
            HudTextBlock(elementId: id('t'), text: 'a\u0007b'),
          ],
        ),
        throwsA(isA<HudValidationException>()),
      );
    });

    test('allows tab and newline inside text', () {
      final document = HudDocument(
        documentId: 'doc',
        blocks: <HudBlock>[
          HudTextBlock(elementId: id('t'), text: 'line1\nline2'),
        ],
      );
      expect(document.blocks, hasLength(1));
    });

    test('rejects text over the byte budget', () {
      final long = 'x' * (HudDocument.maximumTextBytes + 1);
      expect(
        () => HudDocument(
          documentId: 'doc',
          blocks: <HudBlock>[HudTextBlock(elementId: id('t'), text: long)],
        ),
        throwsA(isA<HudValidationException>()),
      );
    });

    test('rejects too many blocks', () {
      final blocks = <HudBlock>[
        for (var i = 0; i <= HudDocument.maximumBlocks; i++)
          HudStatusBlock(elementId: id('s$i'), label: 's', state: HudStatusState.neutral),
      ];
      expect(
        () => HudDocument(documentId: 'doc', blocks: blocks),
        throwsA(isA<HudValidationException>()),
      );
    });

    test('rejects choice with fewer than 2 or more than max options', () {
      expect(
        () => HudDocument(
          documentId: 'doc',
          blocks: <HudBlock>[
            HudChoiceBlock(
              elementId: id('c'),
              prompt: 'p',
              options: <HudChoiceOption>[
                HudChoiceOption(optionId: id('o1'), label: 'one'),
              ],
            ),
          ],
        ),
        throwsA(isA<HudValidationException>()),
      );
      final tooMany = <HudChoiceOption>[
        for (var i = 0; i <= HudDocument.maximumOptions; i++)
          HudChoiceOption(optionId: id('o$i'), label: 'option $i'),
      ];
      expect(
        () => HudDocument(
          documentId: 'doc',
          blocks: <HudBlock>[
            HudChoiceBlock(elementId: id('c'), prompt: 'p', options: tooMany),
          ],
        ),
        throwsA(isA<HudValidationException>()),
      );
    });

    test('rejects list with more than max items', () {
      final items = <HudListItem>[
        for (var i = 0; i <= HudDocument.maximumListItems; i++)
          HudListItem(itemId: id('i$i'), text: 'item $i'),
      ];
      expect(
        () => HudDocument(
          documentId: 'doc',
          blocks: <HudBlock>[HudListBlock(elementId: id('l'), items: items)],
        ),
        throwsA(isA<HudValidationException>()),
      );
    });

    test('rejects selection ids outside the block', () {
      expect(
        () => HudDocument(
          documentId: 'doc',
          blocks: <HudBlock>[
            HudListBlock(
              elementId: id('l'),
              items: <HudListItem>[
                HudListItem(itemId: id('i1'), text: 'a'),
              ],
              selectedItemId: id('nope'),
            ),
          ],
        ),
        throwsA(isA<HudValidationException>()),
      );
      expect(
        () => HudDocument(
          documentId: 'doc',
          blocks: <HudBlock>[
            HudConfirmBlock(
              elementId: id('c'),
              prompt: 'p',
              selectedOptionId: id('c-other'),
            ),
          ],
        ),
        throwsA(isA<HudValidationException>()),
      );
    });

    test('rejects progress outside 0..1 and ttl below 1s', () {
      expect(
        () => HudDocument(
          documentId: 'doc',
          blocks: <HudBlock>[
            HudProgressBlock(elementId: id('p'), fraction: 1.5),
          ],
        ),
        throwsA(isA<HudValidationException>()),
      );
      expect(
        () => HudDocument(
          documentId: 'doc',
          ttl: const Duration(milliseconds: 500),
          blocks: <HudBlock>[
            HudTextBlock(elementId: id('t'), text: 'hi'),
          ],
        ),
        throwsA(isA<HudValidationException>()),
      );
    });
  });

  group('HudDocument.withSelection', () {
    test('moves list selection and keeps the original intact', () {
      final original = HudDocument(
        documentId: 'doc',
        blocks: <HudBlock>[
          HudListBlock(
            elementId: id('l'),
            items: <HudListItem>[
              HudListItem(itemId: id('i1'), text: 'a'),
              HudListItem(itemId: id('i2'), text: 'b'),
            ],
          ),
        ],
      );
      final moved = original.withSelection('l', id('i2'));
      final block = moved.blocks.single as HudListBlock;
      expect(block.selectedItemId, id('i2'));
      expect(
        (original.blocks.single as HudListBlock).selectedItemId,
        isNull,
      );
      expect(moved.documentId, original.documentId);
    });

    test('moves choice and confirm selection', () {
      final choice = HudDocument(
        documentId: 'doc',
        blocks: <HudBlock>[
          HudChoiceBlock(
            elementId: id('c'),
            prompt: 'p',
            options: <HudChoiceOption>[
              HudChoiceOption(optionId: id('o1'), label: 'one'),
              HudChoiceOption(optionId: id('o2'), label: 'two'),
            ],
            decisionId: 'd1',
          ),
        ],
      );
      final movedChoice = choice.withSelection('c', id('o2'));
      final movedBlock = movedChoice.blocks.single as HudChoiceBlock;
      expect(movedBlock.selectedOptionId, id('o2'));
      expect(movedBlock.decisionId, 'd1');

      final confirm = HudDocument(
        documentId: 'doc',
        blocks: <HudBlock>[
          HudConfirmBlock(elementId: id('c'), prompt: 'p'),
        ],
      );
      final movedConfirm =
          confirm.withSelection('c', id('c-confirm'));
      expect(
        (movedConfirm.blocks.single as HudConfirmBlock).selectedOptionId,
        id('c-confirm'),
      );
    });

    test('throws for unknown block id and non-interactive blocks', () {
      final document = HudDocument(
        documentId: 'doc',
        blocks: <HudBlock>[
          HudTextBlock(elementId: id('t'), text: 'hi'),
        ],
      );
      expect(
        () => document.withSelection('t', id('x')),
        throwsA(isA<HudValidationException>()),
      );
      expect(
        () => document.withSelection('missing', id('x')),
        throwsA(isA<HudValidationException>()),
      );
    });
  });
}
