// Golden PNG tests for the HUD preview pipeline.
//
// Renders every preview sample through the compiler and the preview renderer
// and compares the bytes against the checked-in goldens in
// `test/glass/goldens/`. Regenerate after an intentional layout change:
//
//   UPDATE_GOLDENS=1 flutter test test/glass/golden_png_test.dart
//
// The goldens are committed review artifacts: a diff means the compiled
// layout changed, so inspect the PNGs before accepting.
import 'dart:io';

import 'package:even_g2_r1_poc/src/glass/glass_capabilities.dart';
import 'package:even_g2_r1_poc/src/glass/hud_compiler.dart';
import 'package:even_g2_r1_poc/src/glass/preview/hud_preview_renderer.dart';
import 'package:even_g2_r1_poc/src/glass/preview/preview_samples.dart';
import 'package:flutter_test/flutter_test.dart';

/// Fixed clock keeps layout ids and TTL anchoring deterministic, so goldens
/// are byte-stable across runs.
final DateTime fixedNow = DateTime.utc(2026, 1, 1, 12);

void main() {
  final goldensEnabled = Platform.environment['UPDATE_GOLDENS'] == '1';
  final goldenDir = Directory('test/glass/goldens');

  test('golden directory exists', () {
    expect(
      goldenDir.existsSync(),
      isTrue,
      reason: 'Missing ${goldenDir.path}; run with UPDATE_GOLDENS=1 to '
          'create it.',
    );
  });

  for (final key in previewSampleKeys) {
    test('golden matches for $key', () {
      final document = previewSampleDocument(key);
      final layout = HudCompiler(profile: previewTestProfile).compile(
        document,
        now: fixedNow,
      );
      final renderer = HudPreviewRenderer(
        scale: 2,
        cellWidthPixels: previewTestProfile.cellWidthPixels,
        cellHeightPixels: previewTestProfile.cellHeightPixels,
      );
      final png = renderer.renderPng(layout, pageIndex: 0);

      // Sanity: a real PNG signature.
      expect(
        png.take(8).toList(),
        <int>[0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A],
        reason: '$key did not render a PNG',
      );

      final file = File('${goldenDir.path}/$key.png');
      if (goldensEnabled) {
        file.writeAsBytesSync(png);
        return;
      }
      expect(
        file.existsSync(),
        isTrue,
        reason: 'Missing golden ${file.path}; run with UPDATE_GOLDENS=1.',
      );
      final expected = file.readAsBytesSync();
      expect(
        png,
        expected,
        reason: 'Golden mismatch for $key (${png.length} bytes rendered, '
            '${expected.length} bytes on disk). If the layout change is '
            'intentional, inspect the PNGs and rerun with UPDATE_GOLDENS=1.',
      );
    });
  }
}
