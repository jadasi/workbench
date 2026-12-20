import 'dart:convert';
import 'dart:io';

import 'package:even_g2_r1_poc/src/glass/hud_template.dart';
import 'package:even_g2_r1_poc/src/glass/hud_wire.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../tool/export_hud_tool_schema.dart';

void _walk(Object? v, void Function(Map<String, dynamic>) visit) {
  if (v is Map<String, dynamic>) {
    visit(v);
    for (final e in v.values) {
      _walk(e, visit);
    }
  } else if (v is List) {
    for (final e in v) {
      _walk(e, visit);
    }
  }
}

void main() {
  late List<dynamic> tools;
  setUpAll(() {
    final dir = Directory.systemTemp.createTempSync('hud_tool_schema');
    addTearDown(() => dir.deleteSync(recursive: true));
    final out = File('${dir.path}/schema.json');
    exportHudToolSchemaTo(out.path);
    tools = jsonDecode(out.readAsStringSync()) as List<dynamic>;
  });

  test('committed schema equals freshly generated output', () {
    final committed = File(defaultHudToolSchemaPath).readAsStringSync();
    expect(committed, renderHudToolSchemaJson());
  });

  test('seven tools with contract revision', () {
    expect(tools.map((t) => t['name']), [
      'hud_render',
      'hud_decide',
      'hud_update',
      'hud_preview',
      'hud_template_save',
      'hud_template_delete',
      'hud_render_template',
    ]);
    for (final t in tools) {
      expect(t['x-contract-revision'], hudContractRevision);
    }
  });

  test('no ref, oneOf, anyOf, allOf anywhere', () {
    for (final t in tools) {
      _walk(t, (m) {
        for (final k in const [r'$ref', 'oneOf', 'anyOf', 'allOf']) {
          expect(m.containsKey(k), isFalse, reason: k);
        }
      });
    }
  });

  test('type enums are subsets; render excludes choice and confirm', () {
    final withComponents = tools.where(
      (t) => (t['input_schema']['properties'] as Map).containsKey('components'),
    );
    expect(withComponents.length, 4);
    for (final t in withComponents) {
      final enumValues =
          (t['input_schema']['properties']['components']['items']['properties']['type']['enum']
                  as List)
              .cast<String>();
      expect(hudWireComponentTypes.toSet().containsAll(enumValues), isTrue);
      if (t['name'] == 'hud_render' || t['name'] == 'hud_template_save') {
        expect(enumValues, isNot(contains('choice')));
        expect(enumValues, isNot(contains('confirm')));
      } else {
        expect(enumValues, containsAll(['choice', 'confirm']));
      }
    }
  });

  test('optional property count per tool stays within the strict limit', () {
    // Anthropic strict-mode guidance caps optional parameters (24 at the time
    // of writing). It is checked per tool; the template tools (revision 9)
    // took the whole set past 24, so a deployment that sends every tool in
    // one strict request must re-verify this against current provider docs.
    for (final t in tools) {
      var optional = 0;
      _walk(t['input_schema'], (m) {
        final props = m['properties'];
        if (props is Map) {
          final req = ((m['required'] as List?) ?? const []).toSet();
          optional += props.keys.where((k) => !req.contains(k)).length;
        }
      });
      expect(optional, lessThanOrEqualTo(24), reason: t['name'] as String);
    }
  });

  test('template tool inputs convert to valid wire messages', () {
    final save = hudTemplateSaveToWire(<String, dynamic>{
      'name': 'gauge',
      'version': 1,
      'params': <String, dynamic>{
        'type': 'object',
        'properties': <String, dynamic>{
          'n': <String, dynamic>{'type': 'integer', 'default': 1},
        },
      },
      'root': <String>['v'],
      'components': <Map<String, dynamic>>[
        <String, dynamic>{
          'id': 'v',
          'type': 'data',
          'props': <String, dynamic>{'label': 'Level', 'value': r'${n}'},
        },
      ],
      'space': 'glance',
    });
    expect(parseHudWireInbound(save), isA<UiTemplateSaveMessage>());
    expect(save['body'], containsPair('space', 'glance'));
    final render = hudTemplateRenderToWire(<String, dynamic>{
      'documentId': 'g',
      'revision': 2,
      'template': 'gauge',
      'data': <String, dynamic>{'n': 4},
    });
    final parsed = parseHudWireInbound(render);
    expect(parsed, isA<UiTemplateRenderMessage>());
    expect((parsed! as UiTemplateRenderMessage).name, 'gauge');
    expect(
      parseHudWireInbound(
        hudTemplateDeleteToWire(<String, dynamic>{'name': 'gauge'}),
      ),
      isA<UiTemplateDeleteMessage>(),
    );
  });

  test('a hud_update input is a valid ui.update envelope', () {
    final input = <String, dynamic>{
      'documentId': 'status-card',
      'revision': 2,
      'patches': [
        {'id': 'stat', 'text': 'CPU 63%'},
        {'bind': 'metrics.queue', 'value': 4},
      ],
    };
    final parsed = parseHudWireInbound({'type': 'ui.update', ...input});
    expect(parsed, isA<UiUpdateMessage>());
    expect((parsed! as UiUpdateMessage).patches, hasLength(2));
  });
}
