import 'dart:convert';
import 'dart:io';

import 'package:even_g2_r1_poc/src/glass/hud_document.dart';
import 'package:even_g2_r1_poc/src/glass/hud_lint.dart';
import 'package:even_g2_r1_poc/src/glass/hud_patch.dart';
import 'package:even_g2_r1_poc/src/glass/hud_wire.dart';
import 'package:flutter_test/flutter_test.dart';

List<HudBlock> parse(List<Map<String, Object?>> blocks) {
  final result = parseHudWireInbound({
    'type': 'ui.render',
    'documentId': 'd',
    'revision': 1,
    'doc': {'documentId': 'd', 'revision': 1, 'blocks': blocks},
  });
  return (result as UiRenderMessage).document.blocks;
}

HudBlock one(String type, Map<String, Object?> props, {String id = 'c1'}) =>
    parse([
      {'id': id, 'type': type, 'props': props},
    ]).single;

Map<String, Object?> data(Map<String, Object?> props) => props;

void expectCode(void Function() body, HudWireErrorCode code) {
  expect(
    body,
    throwsA(isA<HudWireException>().having((e) => e.code, 'code', code)),
  );
}

List<Map<String, Object?>> entries(List<(String, num)> items) => [
  for (final (label, value) in items) {'label': label, 'value': value},
];

HudDocument docOf(HudBlock block) =>
    HudDocument(documentId: 'd', blocks: [block]);

bool unwarranted(HudBlock block) => lintDocument(
  docOf(block),
).findings.any((finding) => finding.code == HudLintCode.chartUnwarranted);

void main() {
  group('table', () {
    test('1 column is keyValue with empty values and keeps the id', () {
      final block = one('table', {
        'columns': ['Name'],
        'rows': [
          ['alpha'],
          ['beta'],
        ],
      }, id: 'tbl');
      expect(block, isA<HudKeyValueBlock>());
      final kv = block as HudKeyValueBlock;
      expect(kv.elementId.value, 'tbl');
      expect(kv.entries.map((e) => e.label), ['alpha', 'beta']);
      expect(kv.entries.map((e) => e.value), ['', '']);
    });

    test('2 columns is keyValue label/value', () {
      final block =
          one('table', {
                'columns': ['Name', 'Count'],
                'rows': [
                  ['alpha', 3],
                  ['beta', 1.5],
                ],
              })
              as HudKeyValueBlock;
      expect(block.entries.map((e) => e.label), ['alpha', 'beta']);
      expect(block.entries.map((e) => e.value), ['3', '1.5']);
    });

    for (final count in [3, 4]) {
      test('$count columns is one text block with header and rows', () {
        final columns = [for (var i = 0; i < count; i++) 'C$i'];
        final block =
            one('table', {
                  'columns': columns,
                  'rows': [
                    [for (var i = 0; i < count; i++) 'a$i'],
                    [for (var i = 0; i < count; i++) 'b$i'],
                  ],
                }, id: 'tbl')
                as HudTextBlock;
        expect(block.elementId.value, 'tbl');
        final lines = block.text.split('\n');
        expect(lines, hasLength(3));
        expect(lines.first, columns.join(' · '));
        expect(lines[1], [for (var i = 0; i < count; i++) 'a$i'].join(' · '));
      });
    }

    test('5 columns rejected', () {
      expectCode(
        () => one('table', {
          'columns': ['a', 'b', 'c', 'd', 'e'],
          'rows': [
            ['1', '2', '3', '4', '5'],
          ],
        }),
        HudWireErrorCode.invalidDocument,
      );
    });

    test('20 rows accepted, 21 rejected', () {
      List<List<String>> rows(int n) => [
        for (var i = 0; i < n; i++) ['k$i', 'v$i'],
      ];
      expect(
        one('table', {
          'columns': ['k', 'v'],
          'rows': rows(20),
        }),
        isA<HudKeyValueBlock>(),
      );
      expectCode(
        () => one('table', {
          'columns': ['k', 'v'],
          'rows': rows(21),
        }),
        HudWireErrorCode.invalidDocument,
      );
    });

    test('wrong cell count is malformed', () {
      expectCode(
        () => one('table', {
          'columns': ['a', 'b', 'c'],
          'rows': [
            ['1', '2'],
          ],
        }),
        HudWireErrorCode.malformed,
      );
    });

    test('numbers and booleans format compactly', () {
      final block =
          one('table', {
                'columns': ['a', 'b', 'c'],
                'rows': [
                  [12, 1.5, true],
                  [12.0, false, 'x'],
                ],
              })
              as HudTextBlock;
      final lines = block.text.split('\n');
      expect(lines[1], '12 · 1.5 · yes');
      expect(lines[2], '12 · no · x');
    });
  });

  group('checklist', () {
    Map<String, Object?> item(String id, String label, bool done) => {
      'id': id,
      'label': label,
      'done': done,
    };

    test('count line, glyphs, and component id', () {
      final block =
          one('checklist', {
                'items': [
                  item('a', 'Pack bag', true),
                  item('b', 'Charge glasses', false),
                  item('c', 'Lock door', true),
                ],
              }, id: 'chk')
              as HudTextBlock;
      expect(block.elementId.value, 'chk');
      expect(block.text.split('\n'), [
        '2 of 3 done',
        '● Pack bag',
        '○ Charge glasses',
        '● Lock door',
      ]);
    });

    test('title prefixes the count', () {
      final block =
          one('checklist', {
                'title': 'Trip',
                'items': [item('a', 'One', false)],
              })
              as HudTextBlock;
      expect(block.text.split('\n').first, 'Trip · 0 of 1 done');
    });

    test('unknown item key rejected', () {
      expectCode(
        () => one('checklist', {
          'items': [
            {'id': 'a', 'label': 'One', 'done': true, 'extra': 1},
          ],
        }),
        HudWireErrorCode.unknownProp,
      );
    });

    test('20 items accepted, 21 rejected', () {
      List<Map<String, Object?>> items(int n) => [
        for (var i = 0; i < n; i++) item('i$i', 'Item $i', false),
      ];
      expect(one('checklist', {'items': items(20)}), isA<HudTextBlock>());
      expectCode(
        () => one('checklist', {'items': items(21)}),
        HudWireErrorCode.invalidDocument,
      );
    });

    test('empty items rejected', () {
      expectCode(
        () => one('checklist', {'items': <Object?>[]}),
        HudWireErrorCode.malformed,
      );
    });
  });

  group('data', () {
    test('value only is a stat carrying unit, label, and delta', () {
      final block =
          one('data', {
                'value': 72,
                'unit': 'bpm',
                'label': 'Heart rate',
                'delta': '+2',
              }, id: 'dat')
              as HudStatBlock;
      expect(block.elementId.value, 'dat');
      expect(block.value, '72');
      expect(block.unit, 'bpm');
      expect(block.label, 'Heart rate');
      expect(block.delta, '+2');
      expect(block.trend, isEmpty);
    });

    test('series of 3 or more without value is a spark', () {
      final block = one('data', {
        'series': [1, 2, 3, 4],
        'label': 'Load',
      });
      expect(block, isA<HudSparkBlock>());
      expect((block as HudSparkBlock).series, [1, 2, 3, 4]);
      expect(unwarranted(block), isFalse);
    });

    test('series with value is a stat with trend', () {
      final block =
          one('data', {
                'value': 4,
                'series': [1, 2, 3, 4],
              })
              as HudStatBlock;
      expect(block.value, '4');
      expect(block.trend, [1, 2, 3, 4]);
    });

    test('hint stat without value shows the last value with trend', () {
      final block =
          one('data', {
                'hint': 'stat',
                'series': [1, 2, 3.5],
              })
              as HudStatBlock;
      expect(block.value, '3.5');
      expect(block.trend, [1, 2, 3.5]);
    });

    test('series of 2 is a stat with last value and empty trend', () {
      final block = one('data', {
        'series': [5, 9],
      });
      expect(block, isA<HudStatBlock>());
      expect((block as HudStatBlock).value, '9');
      expect(block.trend, isEmpty);
      expect(unwarranted(block), isFalse);
    });

    test('parts become horizontal bars with percentages summing to 100', () {
      final block =
          one('data', {
                'parts': entries([('Rent', 50), ('Food', 30), ('Fun', 20)]),
              })
              as HudBarBlock;
      expect(block.orientation, HudBarOrientation.horizontal);
      expect(block.bars.map((b) => b.label), [
        'Rent 50%',
        'Food 30%',
        'Fun 20%',
      ]);
      final sum = block.bars.fold<double>(0, (s, b) => s + b.value);
      expect(sum, closeTo(100, 0.001));
      expect(unwarranted(block), isFalse);
    });

    test('ranking of 8 keeps 6 bars with Other for the remainder', () {
      final block =
          one('data', {
                'ranking': entries([
                  ('a', 1),
                  ('b', 8),
                  ('c', 3),
                  ('d', 7),
                  ('e', 2),
                  ('f', 6),
                  ('g', 5),
                  ('h', 4),
                ]),
              })
              as HudBarBlock;
      expect(block.orientation, HudBarOrientation.horizontal);
      expect(block.bars, hasLength(hudRankingMaximumBars));
      expect(block.bars.map((b) => b.label), [
        'b',
        'd',
        'f',
        'g',
        'h',
        'Other',
      ]);
      // Other = 6th kept (3) folded with the rest (2 + 1).
      expect(block.bars.last.value, 6);
      final sum = block.bars.fold<double>(0, (s, b) => s + b.value);
      expect(sum, 36);
    });

    test('ranking of 4 is sorted descending', () {
      final block =
          one('data', {
                'ranking': entries([('a', 2), ('b', 9), ('c', 5), ('d', 1)]),
              })
              as HudBarBlock;
      expect(block.bars.map((b) => b.label), ['b', 'c', 'a', 'd']);
    });

    test('lines become a line block', () {
      final block = one('data', {
        'lines': [
          {
            'name': 'a',
            'points': [1, 2, 3, 4],
          },
        ],
        'label': 'Temp',
      });
      expect(block, isA<HudLineBlock>());
      expect((block as HudLineBlock).series, hasLength(1));
      expect(unwarranted(block), isFalse);
    });

    test('two shapes at once rejected', () {
      expectCode(
        () => one('data', {
          'series': [1, 2, 3],
          'ranking': entries([('a', 1)]),
        }),
        HudWireErrorCode.invalidDocument,
      );
    });

    test('no shape and no value rejected', () {
      expectCode(
        () => one('data', {'label': 'x'}),
        HudWireErrorCode.invalidDocument,
      );
    });

    test('invalid hint rejected', () {
      expectCode(
        () => one('data', {'value': 1, 'hint': 'pie'}),
        HudWireErrorCode.malformed,
      );
    });

    test('parts summing to zero rejected', () {
      expectCode(
        () => one('data', {
          'parts': entries([('a', 0), ('b', 0)]),
        }),
        HudWireErrorCode.invalidDocument,
      );
    });
  });

  group('catalog', () {
    test('new types are in hudWireComponentTypes', () {
      expect(
        hudWireComponentTypes,
        containsAll(['table', 'checklist', 'data']),
      );
    });

    test('new types are in the hud_render schema enum', () {
      final tools =
          jsonDecode(
                File(
                  'docs/glass-driver/agent/hud_tools.schema.json',
                ).readAsStringSync(),
              )
              as List<dynamic>;
      final render = tools.cast<Map<String, dynamic>>().firstWhere(
        (tool) => tool['name'] == 'hud_render',
      );
      final types =
          ((((render['input_schema'] as Map)['properties'] as Map)['components']
                      as Map)['items']
                  as Map)['properties']
              as Map;
      final names = (types['type'] as Map)['enum'] as List;
      expect(names, containsAll(['table', 'checklist', 'data']));
    });
  });

  group('ui.update text patch', () {
    HudDocument tableDoc(int columns) => HudDocument(
      documentId: 'd',
      blocks: [
        one('table', {
          'columns': [for (var i = 0; i < columns; i++) 'C$i'],
          'rows': [
            [for (var i = 0; i < columns; i++) 'v$i'],
          ],
        }, id: 'tbl'),
      ],
    );

    test('a 3-column table accepts a text patch by id', () {
      final result = applyHudPatches(
        document: tableDoc(3),
        patches: const [
          HudComponentTextPatch(componentId: 'tbl', text: 'new text'),
        ],
      );
      expect(result.warnings, isEmpty);
      expect(result.textUpdates, hasLength(1));
      expect((result.document.blocks.single as HudTextBlock).text, 'new text');
    });

    test('a 2-column table (keyValue) does not take a text patch', () {
      final result = applyHudPatches(
        document: tableDoc(2),
        patches: const [
          HudComponentTextPatch(componentId: 'tbl', text: 'new text'),
        ],
      );
      expect(result.warnings, isNotEmpty);
      expect(result.textUpdates, isEmpty);
    });
  });
}
