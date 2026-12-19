import 'package:even_g2_r1_poc/src/glass/hud_document.dart';
import 'package:even_g2_r1_poc/src/glass/hud_flat_document.dart';
import 'package:even_g2_r1_poc/src/glass/hud_wire.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../tool/hud_e2e_scenarios.dart';

Map<String, dynamic> flatDoc(
  List<String> root,
  List<Map<String, dynamic>> components,
) => {'documentId': 'doc-1', 'root': root, 'components': components};

HudFlatErrorCode codeOf(Map<String, dynamic> flat) {
  try {
    hudFlatToWireDocument(flat);
  } on HudFlatDocumentException catch (e) {
    return e.code;
  }
  fail('expected HudFlatDocumentException');
}

Map<String, dynamic> t(String id, [List<String>? children]) => {
  'id': id,
  'type': children == null ? 'text' : 'stack',
  'props': {'text': 'x'},
  'children': ?children,
};

void main() {
  group('errors', () {
    test('malformed', () {
      expect(codeOf({'documentId': 'd'}), HudFlatErrorCode.malformed);
      expect(
        codeOf({...flatDoc([], []), 'bogus': 1}),
        HudFlatErrorCode.malformed,
      );
    });
    test('duplicateId', () {
      expect(
        codeOf(flatDoc(['a'], [t('a'), t('a')])),
        HudFlatErrorCode.duplicateId,
      );
    });
    test('unknownChild', () {
      expect(
        codeOf(
          flatDoc(
            ['a'],
            [
              t('a', ['zz']),
            ],
          ),
        ),
        HudFlatErrorCode.unknownChild,
      );
    });
    test('childrenOnLeaf', () {
      final leaf = {
        'id': 'a',
        'type': 'text',
        'children': ['b'],
      };
      expect(
        codeOf(flatDoc(['a'], [leaf, t('b')])),
        HudFlatErrorCode.childrenOnLeaf,
      );
    });
    test('multipleParents', () {
      expect(
        codeOf(
          flatDoc(
            ['a', 'b'],
            [
              t('a', ['c']),
              t('b', ['c']),
              t('c'),
            ],
          ),
        ),
        HudFlatErrorCode.multipleParents,
      );
    });
    test('cycle reachable from root is a second parent', () {
      expect(
        codeOf(
          flatDoc(
            ['a'],
            [
              t('a', ['b']),
              t('b', ['a']),
            ],
          ),
        ),
        HudFlatErrorCode.multipleParents,
      );
    });
    test('detached cycle', () {
      expect(
        codeOf(
          flatDoc(
            ['r'],
            [
              t('r'),
              t('a', ['b']),
              t('b', ['a']),
            ],
          ),
        ),
        HudFlatErrorCode.cycle,
      );
    });
    test('orphan', () {
      expect(codeOf(flatDoc(['a'], [t('a'), t('b')])), HudFlatErrorCode.orphan);
    });
    test('depthExceeded', () {
      final ids = ['c0', 'c1', 'c2', 'c3'];
      final comps = [
        for (var i = 0; i < 4; i++) t(ids[i], [if (i < 3) ids[i + 1]]),
      ];
      expect(codeOf(flatDoc(['c0'], comps)), HudFlatErrorCode.depthExceeded);
      expect(HudDocument.maximumContainerDepth, 3);
    });
  });

  test('nested card in stack in tiles converts and parses', () {
    final flat = {
      'documentId': 'doc-1',
      'revision': 1,
      'title': 'Nested',
      'root': ['grid'],
      'components': [
        {
          'id': 'grid',
          'type': 'tiles',
          'children': ['col'],
        },
        {
          'id': 'col',
          'type': 'stack',
          'children': ['card1'],
        },
        {
          'id': 'card1',
          'type': 'card',
          'props': {'title': 'Card'},
          'children': ['t1'],
        },
        {
          'id': 't1',
          'type': 'text',
          'props': {'text': 'hello'},
        },
      ],
    };
    final doc = hudFlatToWireDocument(flat);
    expect(
      (((doc['blocks'] as List).first as Map)['props'] as Map)['children'],
      isA<List>(),
    );
    final parsed = parseHudWireInbound({
      'type': 'ui.render',
      'documentId': 'doc-1',
      'revision': 1,
      'doc': doc,
    });
    expect(parsed, isNotNull);
    expect(hudWireToFlatDocument(doc), flat);
  });

  test('wire to flat to wire is identity for scenario documents', () {
    final envelopes = <Map<String, Object?>>[
      cardRenderJson(),
      decisionRequestJson(),
      listWindowJson(),
      previewJson(),
      pagedTextJson(),
    ];
    for (final env in envelopes) {
      final doc = Map<String, dynamic>.from(env['doc']! as Map);
      final back = hudFlatToWireDocument(hudWireToFlatDocument(doc));
      expect(back, doc, reason: '${env['type']}');
    }
  });

  group('hud_decide decision defaults', () {
    Map<String, dynamic> decide({String? componentNonce}) => {
      'documentId': 'deploy-ask',
      'revision': 3,
      'decisionId': 'approve-deploy',
      'ttl': 60,
      'root': ['ask'],
      'components': [
        {
          'id': 'ask',
          'type': 'confirm',
          'props': {
            'prompt': 'Deploy now?',
            'risk': 'low',
            'nonce': ?componentNonce,
          },
        },
      ],
    };

    test('top-level decisionId and a derived nonce reach the decision', () {
      final doc = hudFlatToWireDocument(decide());
      final props = (doc['blocks'] as List).single['props'] as Map;
      expect(props['decisionId'], 'approve-deploy');
      expect(props['nonce'], 'deploy-ask-r3');
      expect(doc.containsKey('decisionId'), isFalse);
      expect(doc['ttl'], 60);
      final parsed = parseHudWireInbound({
        'type': 'decision.request',
        'documentId': 'deploy-ask',
        'revision': 3,
        'doc': doc,
      });
      expect(parsed, isA<DecisionRequestMessage>());
    });

    test('an explicit component nonce is kept', () {
      final doc = hudFlatToWireDocument(decide(componentNonce: 'n-1'));
      final props = (doc['blocks'] as List).single['props'] as Map;
      expect(props['nonce'], 'n-1');
    });

    test('several decisions get distinct ids', () {
      final flat = decide()
        ..['root'] = ['ask', 'pick']
        ..['components'] = [
          ...(decide()['components'] as List),
          {
            'id': 'pick',
            'type': 'choice',
            'props': {
              'prompt': 'Which region?',
              'options': [
                {'optionId': 'a', 'label': 'A'},
                {'optionId': 'b', 'label': 'B'},
              ],
            },
          },
        ];
      final applied = hudFlatApplyDecisionDefaults(flat);
      final ids = [
        for (final c in applied['components'] as List)
          (c as Map)['props']['decisionId'],
      ];
      expect(ids, ['approve-deploy-ask', 'approve-deploy-pick']);
    });
  });
}
