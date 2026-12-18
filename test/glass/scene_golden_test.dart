// Golden PNG tests for the direction B reference gallery (scene_gallery.dart):
// the approved G2 HUD visual standard (GOLDEN_STANDARD_PROPOSAL.md §10–11).
//
// Every scene renders through GlassScene and the generated atlas and must
// match test/glass/goldens/scenes/<key>.png byte for byte. Regenerate after
// an intentional change, then inspect the PNGs before accepting:
//
//   UPDATE_GOLDENS=1 flutter test test/glass/scene_golden_test.dart
import 'dart:io';
import 'dart:typed_data';

import 'package:even_g2_r1_poc/src/glass/preview/scene_gallery.dart';
import 'package:flutter_test/flutter_test.dart';

Uint8List _zlib(Uint8List raw) =>
    Uint8List.fromList(ZLibCodec(level: 9).encode(raw));

void main() {
  final update = Platform.environment['UPDATE_GOLDENS'] == '1';
  final dir = Directory('test/glass/goldens/scenes');

  for (final key in sceneGalleryKeys) {
    test('scene golden matches for $key', () {
      final scene = sceneGalleryScene(key);
      final canvas = scene.render();
      expect(scene.check(rendered: canvas), isEmpty, reason: key);
      final png = canvas.toPng(zlib: _zlib);
      final file = File('${dir.path}/$key.png');
      if (update) {
        dir.createSync(recursive: true);
        file.writeAsBytesSync(png);
        return;
      }
      expect(
        file.existsSync(),
        isTrue,
        reason: 'Missing ${file.path}; run with UPDATE_GOLDENS=1.',
      );
      expect(
        png,
        file.readAsBytesSync(),
        reason:
            'Golden mismatch for $key. If intentional, inspect the '
            'PNGs and rerun with UPDATE_GOLDENS=1.',
      );
    });
  }
}
