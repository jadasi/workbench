import 'dart:convert';
import 'dart:io';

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

  test('four tools with contract revision', () {
    expect(tools.map((t) => t['name']), [
      'hud_render',
      'hud_decide',
      'hud_update',
      'hud_preview',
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
    for (final t in tools.where((t) => t['name'] != 'hud_update')) {
      final enumValues =
          (t['input_schema']['properties']['components']['items']['properties']['type']['enum']
                  as List)
              .cast<String>();
      expect(hudWireComponentTypes.toSet().containsAll(enumValues), isTrue);
      if (t['name'] == 'hud_render') {
        expect(enumValues, isNot(contains('choice')));
        expect(enumValues, isNot(contains('confirm')));
      } else {
        expect(enumValues, containsAll(['choice', 'confirm']));
      }
    }
  });

  test('optional property count stays within strict-mode limit', () {
    // Anthropic strict-mode guidance caps optional parameters (24 at the time
    // of writing). Re-verify this limit against current provider docs.
    var optional = 0;
    for (final t in tools) {
      _walk(t['input_schema'], (m) {
        final props = m['properties'];
        if (props is Map) {
          final req = ((m['required'] as List?) ?? const []).toSet();
          optional += props.keys.where((k) => !req.contains(k)).length;
        }
      });
    }
    expect(optional, lessThanOrEqualTo(24));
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
