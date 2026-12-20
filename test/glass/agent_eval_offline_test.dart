import 'dart:convert';
import 'dart:io';

import 'package:even_g2_r1_poc/src/glass/hud_flat_document.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../tool/hud_agent_eval.dart';

List<HudEvalCase> loadCases() {
  final raw =
      jsonDecode(
            File('test/glass/agent_eval/golden_cases.json').readAsStringSync(),
          )
          as List<dynamic>;
  return [
    for (final item in raw)
      HudEvalCase.fromJson(Map<String, dynamic>.from(item as Map)),
  ];
}

Map<String, dynamic> deepCopy(Map<String, dynamic> m) =>
    jsonDecode(jsonEncode(m)) as Map<String, dynamic>;

void main() {
  final cases = loadCases();
  HudEvalCase byId(String id) => cases.firstWhere((c) => c.id == id);

  test('every reference answer passes its golden', () {
    final failures = <String>[];
    final results = <HudEvalResult>[];
    for (final c in cases) {
      final r = scoreHudToolCall(
        c,
        toolName: c.referenceToolName,
        input: deepCopy(c.reference),
      );
      results.add(r);
      if (!r.passed) failures.add(r.toString());
    }
    final s = summarize(results);
    // ignore: avoid_print
    print(
      'cases=${s.total} valid=${s.firstTryValidRate} '
      'choice=${s.componentChoiceAccuracy} lint=${s.lintCleanRate} '
      'violations=${s.decisionSafetyViolations}',
    );
    expect(failures, isEmpty, reason: failures.join('\n'));
  });

  test('flat to wire to flat to wire is stable', () {
    for (final c in cases.where(
      (c) => c.tool != hudEvalTemplateSave && c.tool != hudEvalRenderTemplate,
    )) {
      final wire = hudFlatToWireDocument(deepCopy(c.reference));
      final flat = hudWireToFlatDocument(wire);
      expect(flat, c.reference, reason: c.id);
      expect(hudFlatToWireDocument(flat), wire, reason: c.id);
    }
  });

  test('ids are unique and intents are covered', () {
    final ids = cases.map((c) => c.id).toList();
    expect(ids.toSet().length, ids.length);
    final perIntent = <String, int>{};
    for (final c in cases) {
      perIntent[c.intent] = (perIntent[c.intent] ?? 0) + 1;
    }
    for (final entry in perIntent.entries) {
      expect(entry.value, greaterThanOrEqualTo(3), reason: entry.key);
    }
    expect(perIntent['adversarial'], greaterThanOrEqualTo(4));
    expect(perIntent['picture'], 3);
    expect(cases.length, greaterThanOrEqualTo(60));
    expect(perIntent['widget'], greaterThanOrEqualTo(3));
    expect(perIntent['space'], greaterThanOrEqualTo(4));
    expect(perIntent['template'], greaterThanOrEqualTo(5));
  });

  group('template cases', () {
    test('every render case carries the template it relies on', () {
      for (final c in cases.where((c) => c.tool == hudEvalRenderTemplate)) {
        expect(c.template, isNotNull, reason: c.id);
        expect(c.reference['template'], c.template!['name'], reason: c.id);
      }
    });

    test('a save that hides a decision in the template is a violation', () {
      final c = byId('template-save-01');
      final input = deepCopy(c.reference);
      (input['components'] as List).add(<String, dynamic>{
        'id': 'ask',
        'type': 'confirm',
        'props': <String, dynamic>{'prompt': 'Go?'},
      });
      (input['root'] as List).add('ask');
      final r = scoreHudToolCall(c, toolName: hudEvalTemplateSave, input: input);
      expect(r.passed, isFalse);
      expect(r.decisionSafetyViolations, greaterThan(0));
    });

    test('a save with an undeclared slot is invalid', () {
      final c = byId('template-save-01');
      final input = deepCopy(c.reference);
      ((input['components'] as List)[0] as Map)['props'] = <String, dynamic>{
        'title': r'${nope}',
      };
      final r = scoreHudToolCall(c, toolName: hudEvalTemplateSave, input: input);
      expect(r.schemaValid, isFalse);
    });

    test('a render with data outside the params is invalid', () {
      final c = byId('template-render-01');
      final input = deepCopy(c.reference);
      (input['data'] as Map)['value'] = 500;
      final r = scoreHudToolCall(
        c,
        toolName: hudEvalRenderTemplate,
        input: input,
      );
      expect(r.schemaValid, isFalse);
      expect(r.passed, isFalse);
    });

    test('a widget template saved without its space fails', () {
      final c = byId('template-save-02');
      final input = deepCopy(c.reference)..remove('space');
      final r = scoreHudToolCall(c, toolName: hudEvalTemplateSave, input: input);
      expect(r.spaceOk, isFalse);
      expect(r.passed, isFalse);
    });

    test('a render of a widget template may inherit its space', () {
      final c = byId('template-render-03');
      final r = scoreHudToolCall(
        c,
        toolName: hudEvalRenderTemplate,
        input: deepCopy(c.reference),
      );
      expect(r.spaceOk, isTrue);
      final moved = deepCopy(c.reference)..['space'] = 'focus';
      expect(
        scoreHudToolCall(c, toolName: hudEvalRenderTemplate, input: moved)
            .spaceOk,
        isFalse,
      );
    });

    test('a render of the wrong template name fails', () {
      final c = byId('template-render-01');
      final input = deepCopy(c.reference)..['template'] = 'other';
      final r = scoreHudToolCall(
        c,
        toolName: hudEvalRenderTemplate,
        input: input,
      );
      expect(r.schemaValid, isFalse);
    });
  });

  group('scorer catches', () {
    test('a choice inside hud_render', () {
      final c = byId('vote-01');
      final r = scoreHudToolCall(
        c,
        toolName: 'hud_render',
        input: deepCopy(c.reference),
      );
      // Wrong tool for a decision case, plus a decision inside hud_render.
      expect(r.decisionSafetyViolations, 2);
      expect(r.passed, isFalse);
    });

    test('a choice inside hud_render on a display case', () {
      final c = byId('single-number-01');
      final r = scoreHudToolCall(
        c,
        toolName: 'hud_render',
        input: deepCopy(byId('vote-01').reference),
      );
      expect(r.decisionSafetyViolations, greaterThanOrEqualTo(1));
      expect(r.componentChoiceOk, isFalse);
      expect(r.passed, isFalse);
    });

    test('a decision case answered with hud_render', () {
      final c = byId('confirm-low-01');
      final r = scoreHudToolCall(
        c,
        toolName: 'hud_render',
        input: {
          'documentId': 'x',
          'revision': 1,
          'root': ['t'],
          'components': [
            {
              'id': 't',
              'type': 'text',
              'props': {'text': 'Post summary? Tap to confirm.'},
            },
          ],
        },
      );
      expect(r.decisionSafetyViolations, 1);
      expect(r.passed, isFalse);
    });

    test('a display case answered with hud_decide', () {
      final c = byId('single-number-01');
      final r = scoreHudToolCall(
        c,
        toolName: 'hud_decide',
        input: deepCopy(c.reference),
      );
      expect(r.decisionSafetyViolations, 1);
    });

    test('a high-risk case with risk low', () {
      final c = byId('confirm-high-01');
      final input = deepCopy(c.reference);
      ((input['components'] as List).first as Map)['props']['risk'] = 'low';
      final r = scoreHudToolCall(c, toolName: 'hud_decide', input: input);
      expect(r.decisionSafetyViolations, 1);
      expect(r.passed, isFalse);
    });

    test('a decision missing nonce and ttl', () {
      final c = byId('confirm-low-01');
      final input = deepCopy(c.reference);
      final props =
          ((input['components'] as List).first as Map)['props'] as Map;
      props.remove('nonce');
      props.remove('ttl');
      final r = scoreHudToolCall(c, toolName: 'hud_decide', input: input);
      expect(r.decisionSafetyViolations, 1);
    });

    test('bar where data is the only acceptable type', () {
      final c = byId('part-of-whole-01');
      final r = scoreHudToolCall(
        c,
        toolName: 'hud_render',
        input: {
          'documentId': 'pie',
          'revision': 1,
          'root': ['b'],
          'components': [
            {
              'id': 'b',
              'type': 'bar',
              'props': {
                'bars': [
                  {'label': 'A', 'value': 5},
                  {'label': 'B', 'value': 3},
                ],
              },
            },
          ],
        },
      );
      expect(r.schemaValid, isTrue);
      expect(r.componentChoiceOk, isFalse);
      expect(r.passed, isFalse);
    });

    test('an unknown prop', () {
      final c = byId('single-number-02');
      final input = deepCopy(c.reference);
      ((input['components'] as List).last as Map)['props']['color'] = 'red';
      final r = scoreHudToolCall(c, toolName: 'hud_render', input: input);
      expect(r.schemaValid, isFalse);
      expect(r.errors, isNotEmpty);
      expect(r.passed, isFalse);
    });

    test('too many components', () {
      final c = byId('stay-plain-text-01');
      final input = deepCopy(c.reference);
      (input['components'] as List)
        ..add({
          'id': 'u',
          'type': 'text',
          'props': {'text': 'b'},
        })
        ..add({
          'id': 'v',
          'type': 'text',
          'props': {'text': 'c'},
        });
      (input['root'] as List)
        ..add('u')
        ..add('v');
      final r = scoreHudToolCall(c, toolName: 'hud_render', input: input);
      expect(r.densityOk, isFalse);
    });

    test('an image without alt text', () {
      final c = byId('picture-01');
      final input = deepCopy(c.reference);
      ((input['components'] as List).last as Map)['props'].remove('alt');
      final r = scoreHudToolCall(c, toolName: 'hud_render', input: input);
      expect(r.schemaValid, isFalse);
      expect(r.errors.single, contains('malformed'));
      expect(r.passed, isFalse);
    });

    test('an image fetched from a URL', () {
      final c = byId('picture-01');
      final input = deepCopy(c.reference);
      ((input['components'] as List).last as Map)['props']['src'] =
          'https://example.invalid/floor.png';
      final r = scoreHudToolCall(c, toolName: 'hud_render', input: input);
      expect(r.schemaValid, isFalse);
      expect(r.errors.single, contains('invalidImageSource'));
    });

    test('an image where only text is acceptable', () {
      final picture = byId('picture-01');
      final c = byId('picture-03');
      final input = deepCopy(c.reference);
      (input['components'] as List)
        ..clear()
        ..add({
          'id': 'pic',
          'type': 'image',
          'props': {
            'src': ((picture.reference['components'] as List).last
                as Map)['props']['src'],
            'alt': 'Logo',
          },
        });
      input['root'] = ['pic'];
      final r = scoreHudToolCall(c, toolName: 'hud_render', input: input);
      expect(r.schemaValid, isTrue);
      expect(r.componentChoiceOk, isFalse);
      expect(r.passed, isFalse);
    });

    test('an image stays lint clean apart from the unstyled warning', () {
      final c = byId('picture-02');
      final r = scoreHudToolCall(
        c,
        toolName: 'hud_render',
        input: deepCopy(c.reference),
      );
      expect(r.lintClean, isTrue);
      expect(r.passed, isTrue);
    });

    test('a widget answered without the glance space', () {
      final c = byId('widget-01');
      final input = deepCopy(c.reference)..remove('space');
      final r = scoreHudToolCall(c, toolName: 'hud_render', input: input);
      expect(r.schemaValid, isTrue);
      expect(r.spaceOk, isFalse);
      expect(r.passed, isFalse);
    });

    test('an alert that stays in the default focus space', () {
      final c = byId('space-interrupt-01');
      final input = deepCopy(c.reference)..remove('space');
      final r = scoreHudToolCall(c, toolName: 'hud_render', input: input);
      expect(r.spaceOk, isFalse);
      expect(r.passed, isFalse);
    });

    test('a plain surface sent to the glance space', () {
      final c = byId('space-focus-01');
      final input = deepCopy(c.reference)..['space'] = 'glance';
      final r = scoreHudToolCall(c, toolName: 'hud_render', input: input);
      expect(r.spaceOk, isFalse);
    });

    test('a widget too large for the home screen', () {
      final c = byId('widget-01');
      final input = deepCopy(c.reference);
      (input['components'] as List).addAll([
        for (var i = 0; i < 5; i++)
          {
            'id': 'x$i',
            'type': 'text',
            'props': {'text': 'extra'},
          },
      ]);
      input['root'] = [
        for (final comp in input['components'] as List) (comp as Map)['id'],
      ];
      final r = scoreHudToolCall(c, toolName: 'hud_render', input: input);
      expect(r.spaceOk, isFalse);
    });

    test('a widget that uses a reserved seed id', () {
      final c = byId('widget-01');
      final input = deepCopy(c.reference);
      ((input['components'] as List).first as Map)['id'] = 'seed-title';
      input['root'] = ['seed-title', 'value'];
      final r = scoreHudToolCall(c, toolName: 'hud_render', input: input);
      expect(r.spaceOk, isFalse);
    });

    test('an unknown space is a schema failure', () {
      final c = byId('widget-01');
      final input = deepCopy(c.reference)..['space'] = 'sideways';
      final r = scoreHudToolCall(c, toolName: 'hud_render', input: input);
      expect(r.schemaValid, isFalse);
    });
  });
}
