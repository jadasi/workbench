import 'package:even_g2_r1_poc/src/glass/hud_document.dart';
import 'package:even_g2_r1_poc/src/glass/hud_lint.dart';
import 'package:even_g2_r1_poc/src/glass/hud_wire.dart';
import 'package:flutter_test/flutter_test.dart';

HudElementId id(String value) => HudElementId.parse(value);

HudDocument docWith(List<HudBlock> blocks) =>
    HudDocument(documentId: 'doc', blocks: blocks);

List<HudLintFinding> of(HudLintCode code, HudDocument doc) => lintDocument(
  doc,
).findings.where((finding) => finding.code == code).toList();

HudStatusBlock status(String elementId, String label) => HudStatusBlock(
  elementId: id(elementId),
  label: label,
  state: HudStatusState.active,
);

void main() {
  test('contract revision includes the C4c lint fields', () {
    // Revision 2 added lint path/fix/autoApplied; later revisions keep them.
    expect(hudContractRevision, greaterThanOrEqualTo(2));
  });

  group('CHART_UNWARRANTED', () {
    test('spark boundary', () {
      HudSparkBlock spark(List<double> s) =>
          HudSparkBlock(elementId: id('s'), series: s);
      expect(
        of(
          HudLintCode.chartUnwarranted,
          docWith([
            spark([1, 2]),
          ]),
        ),
        hasLength(1),
      );
      expect(
        of(
          HudLintCode.chartUnwarranted,
          docWith([
            spark([1, 2, 3]),
          ]),
        ),
        isEmpty,
      );
    });

    test('line boundary', () {
      HudLineBlock line(List<List<double>> all) => HudLineBlock(
        elementId: id('l'),
        series: [
          for (var i = 0; i < all.length; i++)
            HudLineSeries(name: 's$i', points: all[i]),
        ],
      );
      expect(
        of(
          HudLintCode.chartUnwarranted,
          docWith([
            line([
              [1, 2],
            ]),
          ]),
        ),
        hasLength(1),
      );
      expect(
        of(
          HudLintCode.chartUnwarranted,
          docWith([
            line([
              [1, 2],
              [1, 2, 3],
            ]),
          ]),
        ),
        isEmpty,
      );
    });

    test('bar boundary', () {
      HudBarBlock bars(int n) => HudBarBlock(
        elementId: id('b'),
        bars: [
          for (var i = 0; i < n; i++) HudBarEntry(label: 'x$i', value: 1.0 + i),
        ],
      );
      expect(
        of(HudLintCode.chartUnwarranted, docWith([bars(1)])),
        hasLength(1),
      );
      expect(of(HudLintCode.chartUnwarranted, docWith([bars(2)])), isEmpty);
    });
  });

  group('DUPLICATE_STATUS', () {
    test('same label case-insensitive fires, distinct does not', () {
      expect(
        of(
          HudLintCode.duplicateStatus,
          docWith([status('a', 'Build'), status('b', ' build ')]),
        ),
        hasLength(2),
      );
      expect(
        of(
          HudLintCode.duplicateStatus,
          docWith([status('a', 'Build'), status('b', 'Deploy')]),
        ),
        isEmpty,
      );
    });

    test('status equal to header title fires', () {
      final doc = docWith([
        HudHeaderBlock(elementId: id('h'), title: 'Deploy'),
        status('a', 'deploy'),
      ]);
      expect(of(HudLintCode.duplicateStatus, doc), hasLength(1));
    });
  });

  test('every document-level finding carries a fix', () {
    final doc = docWith([
      HudTextBlock(elementId: id('t1'), text: 'a', emphasis: HudEmphasis.focus),
      HudTextBlock(
        elementId: id('t2'),
        text: 'b\u{1F600}',
        emphasis: HudEmphasis.focus,
      ),
      HudSparkBlock(elementId: id('s'), series: const [1, 2]),
      status('a', 'Build'),
      status('b', 'Build'),
      HudChoiceBlock(
        elementId: id('c'),
        prompt: 'p',
        options: [
          HudChoiceOption(optionId: id('o'), label: 'O'),
          HudChoiceOption(optionId: id('p'), label: 'P'),
        ],
      ),
    ]);
    final findings = lintDocument(doc).findings;
    final codes = findings.map((f) => f.code).toSet();
    expect(
      codes,
      containsAll([
        HudLintCode.multipleFocus,
        HudLintCode.chartUnwarranted,
        HudLintCode.duplicateStatus,
        HudLintCode.noFooterAction,
        HudLintCode.glyphDropped,
      ]),
    );
    for (final finding in findings) {
      expect(finding.fix, isNotEmpty, reason: finding.code.wireName);
    }
  });

  test('JSON omits autoApplied when false and includes it when true', () {
    const plain = HudLintFinding(
      code: HudLintCode.multipleFocus,
      severity: HudLintSeverity.error,
      message: 'm',
    );
    final json = hudLintFindingToJson(plain);
    expect(json.containsKey('autoApplied'), isFalse);
    expect(json.containsKey('fix'), isFalse);
    expect(json.containsKey('path'), isFalse);
    const applied = HudLintFinding(
      code: HudLintCode.truncated,
      severity: HudLintSeverity.warning,
      message: 'm',
      fix: 'f',
      path: 'blocks[0]',
      autoApplied: true,
    );
    final appliedJson = hudLintFindingToJson(applied);
    expect(appliedJson['autoApplied'], true);
    expect(appliedJson['fix'], 'f');
    expect(appliedJson['path'], 'blocks[0]');
  });

  group('unknownProp suggestion', () {
    String messageFor(String prop) {
      try {
        parseHudDocumentJson({
          'documentId': 'd',
          'blocks': [
            {
              'type': 'status',
              'id': 's',
              'props': {prop: 'x', 'state': 'active'},
            },
          ],
        });
      } on HudWireException catch (error) {
        expect(error.code, HudWireErrorCode.unknownProp);
        return error.message;
      }
      fail('expected HudWireException');
    }

    test('near typo is suggested', () {
      expect(messageFor('lable'), contains('did you mean "label"?'));
    });

    test('far-off name is not', () {
      expect(messageFor('zzzzzzzz'), isNot(contains('did you mean')));
    });
  });
}
