// Renders the preview sample documents to PNG files for visual inspection,
// exactly as the G2 glasses would show them (the agent preview renderer).
//
// Usage:
//   dart run tool/render_hud_preview.dart [output-dir]
//
// Output defaults to `test/glass/goldens` so the tool and the golden test
// share one directory. The golden test (`test/glass/golden_png_test.dart`)
// regenerates with `UPDATE_GOLDENS=1 flutter test test/glass`; this tool is
// for quick eyeball checks against arbitrary output directories (for example
// a mktemp dir outside the repository).
//
// Pure Dart tool; file output only.
import 'dart:io';
import 'dart:typed_data';

import 'package:even_g2_r1_poc/src/glass/g2_driver.dart';
import 'package:even_g2_r1_poc/src/glass/hud_compiler.dart';
import 'package:even_g2_r1_poc/src/glass/hud_lint.dart';
import 'package:even_g2_r1_poc/src/glass/preview/g2_page_preview.dart';
import 'package:even_g2_r1_poc/src/glass/preview/preview_samples.dart';

Future<void> main(List<String> arguments) async {
  final outputDir =
      arguments.isEmpty ? 'test/glass/goldens' : arguments.first;
  final directory = Directory(outputDir);
  if (!directory.existsSync()) {
    directory.createSync(recursive: true);
  }

  // Fixed clock keeps layout ids and TTL anchoring deterministic.
  final fixedNow = DateTime.utc(2026, 1, 1, 12);
  final compiler = HudCompiler(profile: g2DriverProfile);

  for (final key in previewSampleKeys) {
    final document = previewSampleDocument(key);
    final layout = compiler.compile(document, now: fixedNow);
    final preview = previewG2Page(layout, now: fixedNow);
    final png = preview.canvas.toPng(
      zlib: (raw) => Uint8List.fromList(ZLibCodec(level: 9).encode(raw)),
    );
    final file = File('${directory.path}/$key.png');
    file.writeAsBytesSync(png);
    stdout.writeln(
      'wrote ${file.path} (${png.length} bytes, ${preview.path.name}, '
      '$layout)',
    );

    // Report design-system lint findings so gallery regressions surface as
    // readable codes, not just a PNG diff.
    final report = HudLintReport([
      ...lintDocument(document).findings,
      ...lintLayout(document, layout).findings,
    ]);
    for (final finding in report.findings) {
      stdout.writeln('  lint $finding');
    }
  }
}
