// Phase D8 catalog (contract revision 10): the gauge, timeline, daystrip, and
// qr figures and the multi-select choice, through wire parsing and limits,
// round trips, the compiler's text fallbacks, and lint.
import 'dart:convert';

import 'package:even_g2_r1_poc/src/glass/g2_driver.dart';
import 'package:even_g2_r1_poc/src/glass/hud_compiler.dart';
import 'package:even_g2_r1_poc/src/glass/hud_document.dart';
import 'package:even_g2_r1_poc/src/glass/hud_lint.dart';
import 'package:even_g2_r1_poc/src/glass/hud_wire.dart';
import 'package:even_g2_r1_poc/src/glass/page_layout.dart';
import 'package:flutter_test/flutter_test.dart';

Map<String, dynamic> _doc(List<Map<String, dynamic>> blocks) => {
  'documentId': 'd8',
  'blocks': blocks,
};

Map<String, dynamic> _block(
  String id,
  String type,
  Map<String, dynamic> props, {
  String? bind,
}) => {'id': id, 'type': type, 'props': props, 'bind': ?bind};

HudDocument _parse(Map<String, dynamic> block) =>
    parseHudDocumentJson(_doc([block]));

void _rejects(Map<String, dynamic> block, [Pattern? message]) {
  expect(
    () => _parse(block),
    throwsA(
      anyOf(
        isA<HudWireException>(),
        isA<HudValidationException>(),
      ),
    ),
    reason: jsonEncode(block),
  );
  if (message != null) {
    Object? error;
    try {
      _parse(block);
    } on Object catch (caught) {
      error = caught;
    }
    expect('$error', contains(message));
  }
}

PageLayout _compile(HudDocument document) =>
    HudCompiler(profile: g2DriverProfile).compile(
      document,
      now: DateTime.utc(2026, 1, 1, 12),
    );

void main() {
  test('contract revision is 10 and the catalog lists the new figures', () {
    expect(hudContractRevision, 10);
    expect(
      hudWireComponentTypes,
      containsAll(<String>['gauge', 'timeline', 'daystrip', 'qr']),
    );
  });

  group('gauge', () {
    test('parses with defaults, round trips, and keeps thresholds', () {
      final document = _parse(
        _block('g', 'gauge', {
          'value': 72,
          'thresholds': [60, 80],
          'label': 'CPU',
          'unit': '%',
        }),
      );
      final gauge = document.blocks.single as HudGaugeBlock;
      expect(gauge.min, 0);
      expect(gauge.max, 100);
      expect(gauge.thresholds, [60, 80]);
      final again = parseHudDocumentJson(hudDocumentToJson(document));
      expect((again.blocks.single as HudGaugeBlock).thresholds, [60, 80]);
    });

    test('rejects bad ranges, thresholds, and extra props', () {
      _rejects(_block('g', 'gauge', {'value': 1, 'min': 5, 'max': 5}));
      _rejects(_block('g', 'gauge', {'value': 'x'}));
      _rejects(_block('g', 'gauge', {'value': 1, 'thresholds': [0]}));
      _rejects(_block('g', 'gauge', {'value': 1, 'thresholds': [100]}));
      _rejects(_block('g', 'gauge', {'value': 1, 'thresholds': [50, 40]}));
      _rejects(
        _block('g', 'gauge', {
          'value': 1,
          'thresholds': [10, 20, 30, 40, 50],
        }),
        'maximum is ${HudDocument.maximumGaugeThresholds}',
      );
      _rejects(_block('g', 'gauge', {'value': 1, 'color': 'red'}), 'color');
    });

    test('compiles to a gauge element with a text fallback', () {
      final layout = _compile(
        _parse(
          _block('g', 'gauge', {
            'value': 72,
            'unit': '%',
            'label': 'CPU',
            'thresholds': [80],
          }),
        ),
      );
      final element = layout.elementById('g')!;
      expect(element.kind, LayoutElementKind.gauge);
      expect(element.text, 'CPU: 72 % (0-100)');
      expect(element.figure!.number, 72);
      expect(element.figure!.thresholds, [80]);
    });
  });

  group('timeline', () {
    Map<String, dynamic> timeline({
      List<Map<String, dynamic>>? events,
      List<num> window = const [0, 60],
    }) => _block('tl', 'timeline', {
      'events':
          events ??
          [
            {'t': 40, 'label': 'Deploy', 'emphasis': 'focus'},
            {'t': 5, 'label': 'Build'},
          ],
      'window': window,
      'now': 20,
      'startLabel': '-20m',
      'endLabel': '+40m',
    });

    test('parses, sorts for the layout, and round trips', () {
      final document = _parse(timeline());
      final layout = _compile(document);
      final element = layout.elementById('tl')!;
      expect(element.kind, LayoutElementKind.timeline);
      expect(element.figure!.events.map((e) => e.label), ['Build', 'Deploy']);
      expect(element.figure!.events.last.emphasis, LayoutFigureEmphasis.focus);
      expect(element.text, 'Build, Deploy (2)');
      final again = parseHudDocumentJson(hudDocumentToJson(document));
      expect((again.blocks.single as HudTimelineBlock).events, hasLength(2));
    });

    test('limits: events, window, labels, now', () {
      _rejects(timeline(window: [10, 10]));
      _rejects(timeline(window: [1, 2, 3]));
      _rejects(timeline(events: const []));
      _rejects(
        timeline(
          events: [
            for (var i = 0; i < 9; i++) {'t': i, 'label': 'e$i'},
          ],
        ),
        'maximum is ${HudDocument.maximumTimelineEvents}'.replaceAll(
          'maximum is ',
          '1..',
        ),
      );
      _rejects(timeline(events: [{'t': 99, 'label': 'late'}]), 'outside');
      _rejects(timeline(events: [{'t': 1, 'label': 'x' * 25}]), '24');
      _rejects(timeline(events: [{'t': 1, 'label': 'ok', 'size': 3}]));
      final bad = timeline();
      (bad['props'] as Map<String, dynamic>)['now'] = 61;
      _rejects(bad, 'now');
    });
  });

  group('daystrip', () {
    Map<String, dynamic> strip({
      List<Map<String, dynamic>>? blocks,
      List<num> range = const [8, 18],
    }) => _block('ds', 'daystrip', {
      'range': range,
      'blocks':
          blocks ??
          [
            {'start': 9.5, 'end': 10.25, 'label': 'Standup'},
            {'start': 9, 'end': 11, 'label': 'Review', 'emphasis': 'focus'},
          ],
      'now': 12,
    });

    test('parses and compiles with 24-hour times in the fallback', () {
      final document = _parse(strip());
      final element = _compile(document).elementById('ds')!;
      expect(element.kind, LayoutElementKind.daystrip);
      expect(element.text, '9:00 Review, 9:30 Standup');
      expect(element.figure!.spans.map((s) => s.label), ['Review', 'Standup']);
      expect(element.figure!.windowStart, 8);
      final again = parseHudDocumentJson(hudDocumentToJson(document));
      expect((again.blocks.single as HudDaystripBlock).blocks, hasLength(2));
    });

    test('limits: range of hours, blocks inside the range, count', () {
      _rejects(strip(range: [-1, 10]));
      _rejects(strip(range: [8, 25]));
      _rejects(strip(range: [10, 10]));
      _rejects(strip(blocks: [{'start': 7, 'end': 9, 'label': 'early'}]));
      _rejects(strip(blocks: [{'start': 9, 'end': 9, 'label': 'empty'}]));
      _rejects(strip(blocks: const []));
      _rejects(
        strip(
          blocks: [
            for (var i = 0; i < 13; i++)
              {'start': 9, 'end': 10, 'label': 'b$i'},
          ],
        ),
      );
    });
  });

  group('qr', () {
    test('parses and compiles with the payload as the fallback', () {
      final document = _parse(
        _block('q', 'qr', {'data': 'https://example.invalid/a'}),
      );
      final element = _compile(document).elementById('q')!;
      expect(element.kind, LayoutElementKind.qr);
      expect(element.figure!.qrData, 'https://example.invalid/a');
      expect(element.text, 'QR: https://example.invalid/a');
    });

    test('limits: non-empty and at most 213 UTF-8 bytes', () {
      _rejects(_block('q', 'qr', {'data': ''}));
      expect(
        () => _parse(_block('q', 'qr', {'data': 'a' * 213})),
        returnsNormally,
      );
      _rejects(_block('q', 'qr', {'data': 'a' * 214}), '213');
      // Bytes, not characters: 72 three-byte characters are 216 bytes.
      _rejects(_block('q', 'qr', {'data': '€' * 72}), '216');
      _rejects(_block('q', 'qr', {'data': 'x', 'label': 'Scan'}), 'label');
    });
  });

  group('lint', () {
    test('FIGURE_DENSITY: timeline labels, daystrip lanes, dense qr', () {
      HudLintReport lint(Map<String, dynamic> block) =>
          lintDocument(_parse(block));
      final crowded = lint(
        _block('tl', 'timeline', {
          'window': [0, 10],
          'events': [
            for (var i = 0; i < 7; i++) {'t': i, 'label': 'e$i'},
          ],
        }),
      );
      expect(crowded.findings.single.code, HudLintCode.figureDensity);
      final stacked = lint(
        _block('ds', 'daystrip', {
          'range': [8, 18],
          'blocks': [
            for (var i = 0; i < 4; i++)
              {'start': 9, 'end': 10, 'label': 'b$i'},
          ],
        }),
      );
      expect(stacked.findings.single.code, HudLintCode.figureDensity);
      final dense = lint(_block('q', 'qr', {'data': 'a' * 63}));
      expect(dense.findings.single.code, HudLintCode.figureDensity);
      expect(lint(_block('q', 'qr', {'data': 'a' * 62})).findings, isEmpty);
      expect(
        lint(
          _block('tl', 'timeline', {
            'window': [0, 10],
            'events': [
              for (var i = 0; i < 6; i++) {'t': i, 'label': 'e$i'},
            ],
          }),
        ).findings,
        isEmpty,
      );
    });
  });

  group('multi-select wire', () {
    Map<String, dynamic> multi([Map<String, dynamic> extra = const {}]) =>
        _block('pick', 'choice', {
          'prompt': 'Which sources?',
          'options': [
            {'optionId': 'a', 'label': 'Alpha'},
            {'optionId': 'b', 'label': 'Beta'},
            {'optionId': 'c', 'label': 'Gamma'},
          ],
          'decisionId': 'd-multi',
          'multiple': true,
          ...extra,
        });

    test('parses multiple, limits, and checked options; round trips', () {
      final document = _parse(
        multi({
          'minSelected': 1,
          'maxSelected': 2,
          'checkedOptionIds': ['b'],
        }),
      );
      final block = document.blocks.single as HudChoiceBlock;
      expect(block.multiple, isTrue);
      expect(block.minSelected, 1);
      expect(block.maxSelected, 2);
      expect(block.checkedOptionIds.map((id) => id.value), ['b']);
      final again =
          parseHudDocumentJson(hudDocumentToJson(document)).blocks.single
              as HudChoiceBlock;
      expect(again.maxSelected, 2);
      expect(again.checkedOptionIds.single.value, 'b');
    });

    test('rejects impossible limits and unchecked-form misuse', () {
      _rejects(multi({'minSelected': 4}));
      _rejects(multi({'maxSelected': 4}));
      _rejects(multi({'maxSelected': 0}));
      _rejects(multi({'minSelected': 2, 'maxSelected': 1}));
      _rejects(multi({'checkedOptionIds': ['zzz']}));
      _rejects(multi({'checkedOptionIds': ['a', 'a']}));
      _rejects(multi({'maxSelected': 1, 'checkedOptionIds': ['a', 'b']}));
      // Without multiple the limits mean nothing, so they are refused.
      _rejects(multi({'multiple': false, 'minSelected': 1}));
      // A multi-select is a decision: it needs a decisionId.
      final noDecision = multi();
      (noDecision['props'] as Map<String, dynamic>).remove('decisionId');
      _rejects(noDecision, 'decisionId');
    });

    test('high-risk multi-select is unrepresentable', () {
      // A choice carries no risk, and a confirm cannot be multiple.
      _rejects(multi({'risk': 'high'}), 'risk');
      _rejects(
        _block('ok', 'confirm', {
          'prompt': 'Sure?',
          'decisionId': 'd',
          'multiple': true,
        }),
        'multiple',
      );
    });

    test('compiles options plus a Done row with checkbox state', () {
      final layout = _compile(
        _parse(
          multi({
            'minSelected': 2,
            'checkedOptionIds': ['b'],
          }),
        ),
      );
      final element = layout.elementById('pick')!;
      expect(element.subRows.map((r) => r.label), [
        'Alpha',
        'Beta',
        'Gamma',
        'Done (pick 1 more)',
      ]);
      expect(element.subRows.map((r) => r.checked), [false, true, false, null]);
      expect(element.kind, LayoutElementKind.choice); // 4 rows with Done
      final five = _compile(
        _parse(
          _block('pick', 'choice', {
            'prompt': 'Which?',
            'options': [
              for (final id in ['a', 'b', 'c', 'd'])
                {'optionId': id, 'label': id.toUpperCase()},
            ],
            'decisionId': 'd5',
            'multiple': true,
          }),
        ),
      );
      expect(five.elementById('pick')!.kind, LayoutElementKind.list);
      // Text drivers show the checked state as dots.
      expect(
        g2ElementTextLines(element).join('\n'),
        contains('○ Alpha'),
      );
      expect(g2ElementTextLines(element).join('\n'), contains('● Beta'));
    });
  });

  group('stat bind wire', () {
    test('a stat may bind into the data model and omit its value', () {
      final document = parseHudDocumentJson({
        'documentId': 's',
        'dataModel': {
          'cpu': {'load': 42},
        },
        'blocks': [
          _block(
            'load',
            'stat',
            {'label': 'CPU', 'unit': '%'},
            bind: 'cpu.load',
          ),
        ],
      });
      final stat = document.blocks.single as HudStatBlock;
      expect(stat.value, '42');
      expect(document.binds, {'load': 'cpu.load'});
      expect(
        parseHudDocumentJson(hudDocumentToJson(document)).binds,
        {'load': 'cpu.load'},
      );
    });

    test('a bound stat with no data and no value is rejected; other '
        'figures still cannot bind', () {
      expect(
        () => parseHudDocumentJson({
          'documentId': 's',
          'blocks': [_block('load', 'stat', {}, bind: 'cpu.load')],
        }),
        throwsA(isA<HudWireException>()),
      );
      expect(
        () => parseHudDocumentJson({
          'documentId': 's',
          'blocks': [
            _block('g', 'gauge', {'value': 1}, bind: 'x.y'),
          ],
        }),
        throwsA(
          isA<HudWireException>().having(
            (e) => e.code,
            'code',
            HudWireErrorCode.invalidBind,
          ),
        ),
      );
    });
  });
}
