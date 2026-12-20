import 'package:flutter_test/flutter_test.dart';
import 'package:even_g2_r1_poc/src/glass/glass_capabilities.dart';
import 'package:even_g2_r1_poc/src/glass/hud_wire.dart';

Map<String, dynamic> _renderWith(String type) => <String, dynamic>{
  'type': 'ui.render',
  'documentId': 'doc',
  'revision': 1,
  'doc': <String, Object?>{
    'documentId': 'doc',
    'blocks': <Map<String, Object?>>[
      <String, Object?>{'id': 'b', 'type': type, 'props': <String, Object?>{}},
    ],
  },
};

void main() {
  for (final type in hudWireComponentTypes) {
    test('parser recognizes advertised component "$type"', () {
      try {
        parseHudWireInbound(_renderWith(type));
      } on HudWireException catch (error) {
        expect(error.code, isNot(HudWireErrorCode.unknownBlockType));
      }
    });
  }

  test('parser rejects an unadvertised component type', () {
    expect(
      () => parseHudWireInbound(_renderWith('pie')),
      throwsA(
        isA<HudWireException>().having(
          (e) => e.code,
          'code',
          HudWireErrorCode.unknownBlockType,
        ),
      ),
    );
  });

  test('capabilities envelope has exactly the documented top-level keys', () {
    final json = hudCapabilitiesJson(
      sliceMode: true,
      capabilities: const GlassCapabilities(textPages: true),
    );
    expect(json.keys.toSet(), <String>{
      'type',
      'contractRevision',
      'sliceMode',
      'components',
      'display',
      'limits',
      'spaces',
      'preferences',
      'templates',
    });
  });
}
