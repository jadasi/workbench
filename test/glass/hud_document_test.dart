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
          HudConfirmBlock(
            elementId: id('c'),
            prompt: 'p',
            stakes: 'Amount 240.00',
          ),
        ],
      );
      final movedConfirm =
          confirm.withSelection('c', id('c-confirm'));
      final movedConfirmBlock =
          movedConfirm.blocks.single as HudConfirmBlock;
      expect(movedConfirmBlock.selectedOptionId, id('c-confirm'));
      // The arbiter rebuild must carry the stakes through.
      expect(movedConfirmBlock.stakes, 'Amount 240.00');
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

  group('HudEmphasis and revision (B0c additions)', () {
    test('text block carries optional emphasis, defaulting to null', () {
      final plain = HudTextBlock(elementId: id('t'), text: 'a');
      expect(plain.emphasis, isNull);

      final focused = HudTextBlock(
        elementId: id('t'),
        text: 'a',
        emphasis: HudEmphasis.focus,
      );
      expect(focused.emphasis, HudEmphasis.focus);
    });

    test('emphasis does not affect validation', () {
      // Two focus elements are a lint concern (MULTIPLE_FOCUS), not a
      // validation error; the document must still construct.
      final document = HudDocument(
        documentId: 'doc',
        blocks: <HudBlock>[
          HudTextBlock(
            elementId: id('a'),
            text: 'a',
            emphasis: HudEmphasis.focus,
          ),
          HudTextBlock(
            elementId: id('b'),
            text: 'b',
            emphasis: HudEmphasis.focus,
          ),
        ],
      );
      expect(document.blocks.length, 2);
    });

    test('document carries an optional revision', () {
      final document = HudDocument(
        documentId: 'doc',
        revision: 7,
        blocks: <HudBlock>[
          HudTextBlock(elementId: id('t'), text: 'hi'),
        ],
      );
      expect(document.revision, 7);
      expect(document.toString(), contains('revision: 7'));
    });

    test('revision defaults to null', () {
      final document = HudDocument(
        documentId: 'doc',
        blocks: <HudBlock>[
          HudTextBlock(elementId: id('t'), text: 'hi'),
        ],
      );
      expect(document.revision, isNull);
    });

    test('withSelection preserves revision and emphasis', () {
      final document = HudDocument(
        documentId: 'doc',
        revision: 3,
        blocks: <HudBlock>[
          HudTextBlock(
            elementId: id('t'),
            text: 'hi',
            emphasis: HudEmphasis.secondary,
          ),
          HudListBlock(
            elementId: id('list'),
            items: [
              HudListItem(itemId: id('i1'), text: 'one'),
              HudListItem(itemId: id('i2'), text: 'two'),
            ],
          ),
        ],
      );
      final updated = document.withSelection('list', id('i2'));
      expect(updated.revision, 3);
      final text = updated.blocks.whereType<HudTextBlock>().single;
      expect(text.emphasis, HudEmphasis.secondary);
    });
  });

  group('Tier 1 and Tier 2 block validation', () {
    HudDocument docWith(HudBlock block) =>
        HudDocument(documentId: 'doc', blocks: <HudBlock>[block]);

    test('header rejects empty title, control chars, blank icon ids', () {
      expect(
        () => docWith(
          HudHeaderBlock(elementId: id('h'), title: '   '),
        ),
        throwsA(isA<HudValidationException>()),
      );
      expect(
        () => docWith(
          HudHeaderBlock(elementId: id('h'), title: 'a\u0007b'),
        ),
        throwsA(isA<HudValidationException>()),
      );
      expect(
        () => docWith(
          HudHeaderBlock(elementId: id('h'), title: 'ok', statusIconIds: ['']),
        ),
        throwsA(isA<HudValidationException>()),
      );
      expect(
        docWith(
          HudHeaderBlock(
            elementId: id('h'),
            title: 'Status',
            statusIconIds: const ['battery', 'mic'],
            agent: 'Hermes',
          ),
        ).blocks.length,
        1,
      );
    });

    test('badge requires count or label, rejects negative count', () {
      expect(
        () => docWith(HudBadgeBlock(elementId: id('b'))),
        throwsA(isA<HudValidationException>()),
      );
      expect(
        () => docWith(HudBadgeBlock(elementId: id('b'), count: -1)),
        throwsA(isA<HudValidationException>()),
      );
      expect(
        () => docWith(HudBadgeBlock(elementId: id('b'), count: 3, label: 'x')),
        returnsNormally,
      );
      expect(docWith(HudBadgeBlock(elementId: id('b'), count: 3)).blocks, hasLength(1));
    });

    test('footer accepts empty hints and rejects control chars', () {
      expect(
        docWith(HudFooterBlock(elementId: id('f'))).blocks,
        hasLength(1),
      );
      expect(
        () => docWith(
          HudFooterBlock(
            elementId: id('f'),
            hints: const [HudFooterHint(gesture: 'tap', label: 'a\u0007b')],
          ),
        ),
        throwsA(isA<HudValidationException>()),
      );
    });

    test('stat rejects empty value and control chars in fields', () {
      expect(
        () => docWith(HudStatBlock(elementId: id('s'), value: ' ')),
        throwsA(isA<HudValidationException>()),
      );
      expect(
        () => docWith(
          HudStatBlock(elementId: id('s'), value: '42', unit: '\u0000'),
        ),
        throwsA(isA<HudValidationException>()),
      );
      expect(
        docWith(HudStatBlock(elementId: id('s'), value: '42', unit: '%')).blocks,
        hasLength(1),
      );
    });

    test('spark rejects empty series and invalid range', () {
      expect(
        () => docWith(HudSparkBlock(elementId: id('sp'), series: const [])),
        throwsA(isA<HudValidationException>()),
      );
      expect(
        () => docWith(
          HudSparkBlock(
            elementId: id('sp'),
            series: const [1, 2],
            range: const [5],
          ),
        ),
        throwsA(isA<HudValidationException>()),
      );
      expect(
        () => docWith(
          HudSparkBlock(
            elementId: id('sp'),
            series: const [1, 2],
            range: const [9, 1],
          ),
        ),
        throwsA(isA<HudValidationException>()),
      );
      expect(
        docWith(
          HudSparkBlock(
            elementId: id('sp'),
            series: const [1, 2],
            range: const [0, 9],
          ),
        ).blocks,
        hasLength(1),
      );
    });

    test('line enforces series bounds and non-empty points', () {
      expect(
        () => docWith(HudLineBlock(elementId: id('l'), series: const [])),
        throwsA(isA<HudValidationException>()),
      );
      expect(
        () => docWith(
          HudLineBlock(
            elementId: id('l'),
            series: List.generate(
              HudDocument.maximumLineSeries + 1,
              (i) => HudLineSeries(name: 's$i', points: const [1]),
            ),
          ),
        ),
        throwsA(isA<HudValidationException>()),
      );
      expect(
        () => docWith(
          HudLineBlock(
            elementId: id('l'),
            series: const [HudLineSeries(name: 's', points: [])],
          ),
        ),
        throwsA(isA<HudValidationException>()),
      );
      expect(
        docWith(
          HudLineBlock(
            elementId: id('l'),
            series: List.generate(
              HudDocument.maximumLineSeries,
              (i) => HudLineSeries(name: 's$i', points: const [1, 2]),
            ),
          ),
        ).blocks,
        hasLength(1),
      );
    });

    test('bar enforces entry bounds', () {
      expect(
        () => docWith(HudBarBlock(elementId: id('bar'), bars: const [])),
        throwsA(isA<HudValidationException>()),
      );
      expect(
        () => docWith(
          HudBarBlock(
            elementId: id('bar'),
            bars: List.generate(
              HudDocument.maximumBarEntries + 1,
              (i) => HudBarEntry(label: 'b$i', value: i.toDouble()),
            ),
          ),
        ),
        throwsA(isA<HudValidationException>()),
      );
      expect(
        docWith(
          HudBarBlock(
            elementId: id('bar'),
            bars: List.generate(
              HudDocument.maximumBarEntries,
              (i) => HudBarEntry(label: 'b$i', value: i.toDouble()),
            ),
          ),
        ).blocks,
        hasLength(1),
      );
    });

    test('figure labels count toward the text budget', () {
      final huge = 'x' * (HudDocument.maximumTextBytes + 1);
      expect(
        () => docWith(HudStatBlock(elementId: id('s'), value: '1', label: huge)),
        throwsA(isA<HudValidationException>()),
      );
    });
  });

  group('Container block validation', () {
    HudDocument docWith(HudBlock block) =>
        HudDocument(documentId: 'doc', blocks: <HudBlock>[block]);

    test('stack validates nested children', () {
      final document = docWith(
        HudStackBlock(
          elementId: id('s'),
          children: [
            HudTextBlock(elementId: id('a'), text: 'hello'),
            HudTextBlock(elementId: id('b'), text: 'world'),
          ],
        ),
      );
      expect(document.blocks.single, isA<HudStackBlock>());
    });

    test('stack, card, and tiles reject empty children', () {
      expect(
        () => docWith(HudStackBlock(elementId: id('s'), children: [])),
        throwsA(isA<HudValidationException>()),
      );
      expect(
        () => docWith(HudCardBlock(elementId: id('c'), children: [])),
        throwsA(isA<HudValidationException>()),
      );
      expect(
        () => docWith(HudTilesBlock(elementId: id('t'), children: [])),
        throwsA(isA<HudValidationException>()),
      );
    });

    test('row needs exactly two children', () {
      expect(
        () => docWith(
          HudRowBlock(
            elementId: id('r'),
            split: HudRowSplit.half,
            children: [HudTextBlock(elementId: id('a'), text: 'x')],
          ),
        ),
        throwsA(isA<HudValidationException>()),
      );
      expect(
        docWith(
          HudRowBlock(
            elementId: id('r'),
            split: HudRowSplit.half,
            children: [
              HudTextBlock(elementId: id('a'), text: 'x'),
              HudTextBlock(elementId: id('b'), text: 'y'),
            ],
          ),
        ).blocks,
        hasLength(1),
      );
    });

    test('tiles allow 1..4 children', () {
      HudTilesBlock tiles(int count) => HudTilesBlock(
        elementId: id('t'),
        children: List.generate(
          count,
          (i) => HudTextBlock(elementId: id('c$i'), text: '$i'),
        ),
      );
      expect(() => docWith(tiles(0)), throwsA(isA<HudValidationException>()));
      expect(() => docWith(tiles(5)), throwsA(isA<HudValidationException>()));
      expect(docWith(tiles(4)).blocks, hasLength(1));
    });

    test('container nesting beyond maximumContainerDepth is rejected', () {
      HudBlock nest(int levels) {
        if (levels == 0) {
          return HudTextBlock(elementId: id('leaf'), text: 'x');
        }
        return HudStackBlock(
          elementId: id('s$levels'),
          children: [nest(levels - 1)],
        );
      }
      // maximumContainerDepth container levels are allowed...
      expect(docWith(nest(HudDocument.maximumContainerDepth)).blocks, hasLength(1));
      // ...one level too deep is rejected.
      expect(
        () => docWith(nest(HudDocument.maximumContainerDepth + 1)),
        throwsA(isA<HudValidationException>()),
      );
    });

    test('nested element ids must be unique across the tree', () {
      expect(
        () => docWith(
          HudStackBlock(
            elementId: id('s'),
            children: [
              HudTextBlock(elementId: id('a'), text: 'x'),
              HudCardBlock(
                elementId: id('c'),
                children: [HudTextBlock(elementId: id('a'), text: 'y')],
              ),
            ],
          ),
        ),
        throwsA(isA<HudValidationException>()),
      );
    });

    test('card title rejects control characters and counts bytes', () {
      expect(
        () => docWith(
          HudCardBlock(
            elementId: id('c'),
            title: 'a\u0007b',
            children: [HudTextBlock(elementId: id('t'), text: 'x')],
          ),
        ),
        throwsA(isA<HudValidationException>()),
      );
      final huge = 'x' * (HudDocument.maximumTextBytes + 1);
      expect(
        () => docWith(
          HudCardBlock(
            elementId: id('c'),
            title: huge,
            children: [HudTextBlock(elementId: id('t'), text: 'x')],
          ),
        ),
        throwsA(isA<HudValidationException>()),
      );
    });

    test('total block count includes nested blocks', () {
      final children = List.generate(
        HudDocument.maximumBlocks,
        (i) => HudTextBlock(elementId: id('c$i'), text: '$i'),
      );
      // 1 stack + maximumBlocks children = one block over the limit.
      expect(
        () => docWith(HudStackBlock(elementId: id('s'), children: children)),
        throwsA(isA<HudValidationException>()),
      );
    });

    test('withSelection moves selection inside nested containers', () {
      final document = HudDocument(
        documentId: 'doc',
        dataModel: const {'k': 'v'},
        blocks: [
          HudStackBlock(
            elementId: id('s'),
            children: [
              HudCardBlock(
                elementId: id('c'),
                title: 'List',
                children: [
                  HudListBlock(
                    elementId: id('list'),
                    items: [
                      HudListItem(itemId: id('i1'), text: 'one'),
                      HudListItem(itemId: id('i2'), text: 'two'),
                    ],
                  ),
                ],
              ),
            ],
          ),
        ],
      );
      final updated = document.withSelection('list', id('i2'));
      final stack = updated.blocks.single as HudStackBlock;
      final card = stack.children.single as HudCardBlock;
      final list = card.children.single as HudListBlock;
      expect(list.selectedItemId, id('i2'));
      expect(updated.dataModel, {'k': 'v'});
    });

    test('withSelection still rejects unknown ids', () {
      final document = HudDocument(
        documentId: 'doc',
        blocks: [
          HudStackBlock(
            elementId: id('s'),
            children: [HudTextBlock(elementId: id('t'), text: 'x')],
          ),
        ],
      );
      expect(
        () => document.withSelection('missing', id('i')),
        throwsA(isA<HudValidationException>()),
      );
    });
  });

  group('Decision deadline fields and provenance (B0c slice 1)', () {
    HudDocument docWith(HudBlock block) =>
        HudDocument(documentId: 'doc', blocks: <HudBlock>[block]);

    final twoOptions = <HudChoiceOption>[
      HudChoiceOption(optionId: id('o1'), label: 'one'),
      HudChoiceOption(optionId: id('o2'), label: 'two'),
    ];

    test('confirm carries risk, ttl, nonce, and stakes; defaults safe', () {
      final plain = HudConfirmBlock(elementId: id('c'), prompt: 'p');
      expect(plain.risk, HudRisk.low);
      expect(plain.ttl, isNull);
      expect(plain.nonce, isNull);
      expect(plain.stakes, isNull);

      final full = HudConfirmBlock(
        elementId: id('c'),
        prompt: 'p',
        risk: HudRisk.high,
        ttl: const Duration(seconds: 55),
        nonce: 'n-1',
        stakes: 'Amount 240.00',
      );
      expect(full.risk, HudRisk.high);
      expect(full.ttl, const Duration(seconds: 55));
      expect(full.nonce, 'n-1');
      expect(full.stakes, 'Amount 240.00');
      expect(docWith(full).blocks, hasLength(1));
    });

    test('confirm stakes reject control characters', () {
      expect(
        () => docWith(
          HudConfirmBlock(
            elementId: id('c'),
            prompt: 'p',
            stakes: 'bad\u0007stakes',
          ),
        ),
        throwsA(isA<HudValidationException>()),
      );
    });

    test('choice carries ttl and nonce', () {
      final choice = HudChoiceBlock(
        elementId: id('c'),
        prompt: 'p',
        options: twoOptions,
        ttl: const Duration(seconds: 90),
        nonce: 'n-2',
      );
      expect(choice.ttl, const Duration(seconds: 90));
      expect(choice.nonce, 'n-2');
      expect(docWith(choice).blocks, hasLength(1));
    });

    test('decision ttl below 1s and blank nonce are rejected', () {
      expect(
        () => docWith(
          HudConfirmBlock(
            elementId: id('c'),
            prompt: 'p',
            ttl: const Duration(milliseconds: 500),
          ),
        ),
        throwsA(isA<HudValidationException>()),
      );
      expect(
        () => docWith(
          HudChoiceBlock(
            elementId: id('c'),
            prompt: 'p',
            options: twoOptions,
            ttl: Duration.zero,
          ),
        ),
        throwsA(isA<HudValidationException>()),
      );
      expect(
        () => docWith(
          HudConfirmBlock(
            elementId: id('c'),
            prompt: 'p',
            nonce: '   ',
          ),
        ),
        throwsA(isA<HudValidationException>()),
      );
      expect(
        () => docWith(
          HudChoiceBlock(
            elementId: id('c'),
            prompt: 'p',
            options: twoOptions,
            nonce: '',
          ),
        ),
        throwsA(isA<HudValidationException>()),
      );
    });

    test('withSelection preserves risk, ttl, and nonce', () {
      final confirm = HudDocument(
        documentId: 'doc',
        blocks: <HudBlock>[
          HudConfirmBlock(
            elementId: id('c'),
            prompt: 'p',
            risk: HudRisk.high,
            ttl: const Duration(seconds: 55),
            nonce: 'n-1',
          ),
        ],
      );
      final moved =
          confirm.withSelection('c', id('c-confirm'))
              .blocks
              .single as HudConfirmBlock;
      expect(moved.risk, HudRisk.high);
      expect(moved.ttl, const Duration(seconds: 55));
      expect(moved.nonce, 'n-1');

      final choice = HudDocument(
        documentId: 'doc',
        blocks: <HudBlock>[
          HudChoiceBlock(
            elementId: id('c'),
            prompt: 'p',
            options: twoOptions,
            ttl: const Duration(seconds: 90),
            nonce: 'n-2',
          ),
        ],
      );
      final movedChoice =
          choice.withSelection('c', id('o2'))
              .blocks
              .single as HudChoiceBlock;
      expect(movedChoice.ttl, const Duration(seconds: 90));
      expect(movedChoice.nonce, 'n-2');
    });

    test('footer provenance rejects control characters', () {
      expect(
        docWith(
          HudFooterBlock(
            elementId: id('f'),
            source: 'Host monitor',
            freshness: 'live',
          ),
        ).blocks,
        hasLength(1),
      );
      expect(
        () => docWith(
          HudFooterBlock(elementId: id('f'), source: 'a\u0007b'),
        ),
        throwsA(isA<HudValidationException>()),
      );
      expect(
        () => docWith(
          HudFooterBlock(elementId: id('f'), freshness: 'a\u0000b'),
        ),
        throwsA(isA<HudValidationException>()),
      );
    });

    test('footer provenance counts toward the text budget', () {
      final huge = 'x' * HudDocument.maximumTextBytes;
      expect(
        () => docWith(
          HudFooterBlock(elementId: id('f'), source: huge, freshness: 'y'),
        ),
        throwsA(isA<HudValidationException>()),
      );
    });
  });
}
