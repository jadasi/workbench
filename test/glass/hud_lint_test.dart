import 'package:even_g2_r1_poc/src/glass/glass_capabilities.dart';
import 'package:even_g2_r1_poc/src/glass/hud_compiler.dart';
import 'package:even_g2_r1_poc/src/glass/hud_document.dart';
import 'package:even_g2_r1_poc/src/glass/hud_lint.dart';
import 'package:even_g2_r1_poc/src/glass/hud_tokens.dart';
import 'package:even_g2_r1_poc/src/glass/page_layout.dart';
import 'package:flutter_test/flutter_test.dart';

HudElementId id(String value) => HudElementId.parse(value);

GlassDeviceProfile testProfile({int columns = 48, int rows = 8}) {
  return GlassDeviceProfile(
    deviceId: 'test',
    displayName: 'Test HUD',
    metrics: DeviceMetrics(columnCount: columns, rowCount: rows),
    capabilities: GlassCapabilities(textPages: true),
  );
}

HudDocument docWith(List<HudBlock> blocks) =>
    HudDocument(documentId: 'doc', blocks: blocks);

HudFooterBlock footerWithHints() => HudFooterBlock(
      elementId: id('f'),
      hints: const [HudFooterHint(gesture: 'tap', label: 'select')],
    );

List<HudLintFinding> findingsOf(HudLintCode code, HudLintReport report) =>
    report.findings.where((finding) => finding.code == code).toList();

void main() {
  group('HudLintCode wire names', () {
    test('match the design-system §8 codes exactly', () {
      expect(
        HudLintCode.values.map((code) => code.wireName).toList(),
        <String>[
          'MULTIPLE_FOCUS',
          'LIT_BUDGET',
          'TRUNCATED',
          'GLYPH_DROPPED',
          'CONTAINER_BUDGET',
          'FIGURE_DENSITY',
          'RAW_STYLE',
          'DECISION_EMBEDDED',
          'NO_FOOTER_ACTION',
          'IMAGE_UPDATE_RATE',
          'STALE_REVISION',
          'CHART_UNWARRANTED',
          'DUPLICATE_STATUS',
          'IMAGE_UNSTYLED',
        ],
      );
    });
  });

  group('lintDocument MULTIPLE_FOCUS', () {
    test('flags more than one focus element as an error', () {
      final report = lintDocument(
        docWith(<HudBlock>[
          HudTextBlock(
            elementId: id('a'),
            text: 'one',
            emphasis: HudEmphasis.focus,
          ),
          HudTextBlock(
            elementId: id('b'),
            text: 'two',
            emphasis: HudEmphasis.focus,
          ),
        ]),
      );
      final findings = findingsOf(HudLintCode.multipleFocus, report);
      expect(findings, hasLength(1));
      expect(findings.single.severity, HudLintSeverity.error);
      expect(findings.single.message, contains('a'));
      expect(findings.single.message, contains('b'));
      expect(report.hasErrors, isTrue);
    });

    test('allows a single focus element', () {
      final report = lintDocument(
        docWith(<HudBlock>[
          HudTextBlock(
            elementId: id('a'),
            text: 'one',
            emphasis: HudEmphasis.focus,
          ),
          HudTextBlock(elementId: id('b'), text: 'two'),
        ]),
      );
      expect(findingsOf(HudLintCode.multipleFocus, report), isEmpty);
    });

    test('sees focus through containers', () {
      final report = lintDocument(
        docWith(<HudBlock>[
          HudStackBlock(
            elementId: id('s'),
            children: <HudBlock>[
              HudTextBlock(
                elementId: id('a'),
                text: 'one',
                emphasis: HudEmphasis.focus,
              ),
              HudTextBlock(
                elementId: id('b'),
                text: 'two',
                emphasis: HudEmphasis.focus,
              ),
            ],
          ),
        ]),
      );
      expect(findingsOf(HudLintCode.multipleFocus, report), hasLength(1));
    });
  });

  group('lintDocument DECISION_EMBEDDED', () {
    test('flags a nested decision as an error', () {
      final report = lintDocument(
        docWith(<HudBlock>[
          HudStackBlock(
            elementId: id('s'),
            children: <HudBlock>[
              HudChoiceBlock(
                elementId: id('c'),
                prompt: 'Pick one',
                decisionId: 'd1',
                options: <HudChoiceOption>[
                  HudChoiceOption(optionId: HudElementId.parse('o1'), label: 'one'),
                  HudChoiceOption(optionId: HudElementId.parse('o2'), label: 'two'),
                ],
              ),
            ],
          ),
        ]),
      );
      final findings = findingsOf(HudLintCode.decisionEmbedded, report);
      expect(findings, hasLength(1));
      expect(findings.single.severity, HudLintSeverity.error);
      expect(findings.single.elementId, 'c');
    });

    test('flags a nested confirm as an error', () {
      final report = lintDocument(
        docWith(<HudBlock>[
          HudCardBlock(
            elementId: id('card'),
            children: <HudBlock>[
              HudConfirmBlock(
                elementId: id('k'),
                prompt: 'Sure?',
                decisionId: 'd2',
              ),
            ],
          ),
        ]),
      );
      expect(findingsOf(HudLintCode.decisionEmbedded, report), hasLength(1));
    });

    test('allows a top-level decision', () {
      final report = lintDocument(
        docWith(<HudBlock>[
          HudChoiceBlock(
            elementId: id('c'),
            prompt: 'Pick one',
            decisionId: 'd1',
            options: <HudChoiceOption>[
              HudChoiceOption(optionId: HudElementId.parse('o1'), label: 'one'),
              HudChoiceOption(optionId: HudElementId.parse('o2'), label: 'two'),
            ],
          ),
          footerWithHints(),
        ]),
      );
      expect(findingsOf(HudLintCode.decisionEmbedded, report), isEmpty);
    });
  });

  group('lintDocument NO_FOOTER_ACTION', () {
    test('warns for interactive content without hints', () {
      final report = lintDocument(
        docWith(<HudBlock>[
          HudListBlock(
            elementId: id('l'),
            items: <HudListItem>[
              HudListItem(itemId: HudElementId.parse('i1'), text: 'one'),
            ],
          ),
        ]),
      );
      final findings = findingsOf(HudLintCode.noFooterAction, report);
      expect(findings, hasLength(1));
      expect(findings.single.severity, HudLintSeverity.warning);
    });

    test('warns when the footer has no hints', () {
      final report = lintDocument(
        docWith(<HudBlock>[
          HudConfirmBlock(elementId: id('k'), prompt: 'Sure?'),
          HudFooterBlock(elementId: id('f')),
        ]),
      );
      expect(findingsOf(HudLintCode.noFooterAction, report), hasLength(1));
    });

    test('stays quiet with footer hints', () {
      final report = lintDocument(
        docWith(<HudBlock>[
          HudListBlock(
            elementId: id('l'),
            items: <HudListItem>[
              HudListItem(itemId: HudElementId.parse('i1'), text: 'one'),
            ],
          ),
          footerWithHints(),
        ]),
      );
      expect(findingsOf(HudLintCode.noFooterAction, report), isEmpty);
    });

    test('stays quiet without interactive content', () {
      final report = lintDocument(
        docWith(<HudBlock>[
          HudTextBlock(elementId: id('t'), text: 'hello'),
        ]),
      );
      expect(report.findings, isEmpty);
    });
  });

  group('lintDocument FIGURE_DENSITY', () {
    test('flags a line series denser than the pixel columns', () {
      final report = lintDocument(
        docWith(<HudBlock>[
          HudLineBlock(
            elementId: id('l'),
            series: <HudLineSeries>[
              HudLineSeries(
                name: 'dense',
                points: List<double>.filled(HudTokens.canvasWidth + 1, 1),
              ),
            ],
          ),
        ]),
      );
      final findings = findingsOf(HudLintCode.figureDensity, report);
      expect(findings, hasLength(1));
      expect(findings.single.severity, HudLintSeverity.warning);
      expect(findings.single.message, contains('dense'));
    });

    test('flags an over-dense spark', () {
      final report = lintDocument(
        docWith(<HudBlock>[
          HudSparkBlock(
            elementId: id('sp'),
            series: List<double>.filled(HudTokens.canvasWidth + 1, 1),
          ),
        ]),
      );
      expect(findingsOf(HudLintCode.figureDensity, report), hasLength(1));
    });

    test('stays quiet within the pixel columns', () {
      final report = lintDocument(
        docWith(<HudBlock>[
          HudLineBlock(
            elementId: id('l'),
            series: <HudLineSeries>[
              HudLineSeries(
                name: 'ok',
                points: List<double>.filled(HudTokens.canvasWidth, 1),
              ),
            ],
          ),
        ]),
      );
      expect(findingsOf(HudLintCode.figureDensity, report), isEmpty);
    });

    test('document validation rejects over-dense bars before lint runs', () {
      // FIGURE_DENSITY's bar clause is defense-in-depth: while the
      // document's hard cap (HudDocument.maximumBarEntries) matches the
      // lint limit, validation throws first and the warning never fires.
      // The lint branch activates if the cap rises with the raster
      // workstream.
      expect(
        () => docWith(<HudBlock>[
          HudBarBlock(
            elementId: id('b'),
            bars: <HudBarEntry>[
              for (var i = 0; i < HudDocument.maximumBarEntries + 1; i++)
                HudBarEntry(label: 'b$i', value: i.toDouble()),
            ],
          ),
        ]),
        throwsA(isA<HudValidationException>()),
      );
    });

    test('stays quiet at the bar limit', () {
      final report = lintDocument(
        docWith(<HudBlock>[
          HudBarBlock(
            elementId: id('b'),
            bars: <HudBarEntry>[
              for (var i = 0; i < maximumBarCount; i++)
                HudBarEntry(label: 'b$i', value: i.toDouble()),
            ],
          ),
        ]),
      );
      expect(findingsOf(HudLintCode.figureDensity, report), isEmpty);
    });
  });

  group('lintDocument GLYPH_DROPPED', () {
    test('warns for characters outside the firmware allowlist', () {
      final report = lintDocument(
        docWith(<HudBlock>[
          HudTextBlock(elementId: id('t'), text: 'hello, caf\u00e9 \u2713'),
        ]),
      );
      final findings = findingsOf(HudLintCode.glyphDropped, report);
      expect(findings, hasLength(1));
      expect(findings.single.severity, HudLintSeverity.warning);
      expect(findings.single.elementId, 't');
      // ',' is P13-verified; 'é' and '✓' are not.
      expect(findings.single.message, isNot(contains('U+002C')));
      expect(findings.single.message, contains('U+00E9'));
      expect(findings.single.message, contains('U+2713'));
    });

    test('stays quiet for allowlist-only text', () {
      final report = lintDocument(
        docWith(<HudBlock>[
          HudTextBlock(elementId: id('t'), text: 'CPU 42% free\nRAM OK'),
        ]),
      );
      // '%' is P13-verified, so this text is silent.
      expect(findingsOf(HudLintCode.glyphDropped, report), isEmpty);

      final unverified = lintDocument(
        docWith(<HudBlock>[
          HudTextBlock(elementId: id('t'), text: 'CPU <42> free'),
        ]),
      );
      expect(findingsOf(HudLintCode.glyphDropped, unverified), hasLength(1));
    });

    test('checks strings inside containers', () {
      final report = lintDocument(
        docWith(<HudBlock>[
          HudCardBlock(
            elementId: id('c'),
            title: 'Vitals',
            children: <HudBlock>[
              HudTextBlock(elementId: id('t'), text: 'temp 36 C \u2713'),
            ],
          ),
        ]),
      );
      final findings = findingsOf(HudLintCode.glyphDropped, report);
      expect(findings, hasLength(1));
      expect(findings.single.elementId, 't');
      expect(findings.single.message, contains('U+2713'));
    });
  });

  group('lintLayout TRUNCATED', () {
    test('warns with the dropped character count', () {
      final document = docWith(<HudBlock>[
        HudTextBlock(elementId: id('t'), text: 'word ' * 100),
      ]);
      final layout =
          HudCompiler(profile: testProfile()).compile(document);
      final report = lintLayout(document, layout);
      final findings = findingsOf(HudLintCode.truncated, report);
      expect(findings, isNotEmpty);
      expect(findings.single.severity, HudLintSeverity.warning);
      expect(findings.single.elementId, 't');
      expect(findings.single.message, contains('characters dropped'));
    });

    test('stays quiet when everything fits', () {
      final document = docWith(<HudBlock>[
        HudTextBlock(elementId: id('t'), text: 'short'),
      ]);
      final layout =
          HudCompiler(profile: testProfile()).compile(document);
      expect(findingsOf(HudLintCode.truncated, lintLayout(document, layout)),
          isEmpty);
    });
  });

  group('lintLayout CONTAINER_BUDGET', () {
    test('warns above the text container limit', () {
      final document = docWith(<HudBlock>[
        for (var i = 0; i < 9; i++)
          HudDividerBlock(elementId: id('d$i')),
      ]);
      final layout =
          HudCompiler(profile: testProfile(rows: 20)).compile(document);
      expect(layout.elements.length, 9);
      final findings = findingsOf(HudLintCode.containerBudget,
          lintLayout(document, layout));
      expect(findings, hasLength(1));
      expect(findings.single.severity, HudLintSeverity.warning);
      expect(findings.single.message, contains('9'));
    });

    test('stays quiet at the limit', () {
      final document = docWith(<HudBlock>[
        for (var i = 0; i < maximumTextContainers; i++)
          HudDividerBlock(elementId: id('d$i')),
      ]);
      final layout =
          HudCompiler(profile: testProfile(rows: 20)).compile(document);
      expect(
        findingsOf(HudLintCode.containerBudget, lintLayout(document, layout)),
        isEmpty,
      );
    });
  });
}
