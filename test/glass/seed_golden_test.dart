// Golden PNGs for the seed (Phase D0): what the glasses show on the home
// screen with nothing else up. Synthetic states only; regenerate after an
// intentional change with:
//
//   UPDATE_GOLDENS=1 flutter test test/glass/seed_golden_test.dart
import 'dart:io';
import 'dart:typed_data';

import 'package:even_g2_r1_poc/src/glass/g2_driver.dart';
import 'package:even_g2_r1_poc/src/glass/hud_compiler.dart';
import 'package:even_g2_r1_poc/src/glass/hud_document.dart';
import 'package:even_g2_r1_poc/src/glass/preview/g2_page_preview.dart';
import 'package:even_g2_r1_poc/src/glass/seed.dart';
import 'package:flutter_test/flutter_test.dart';

final DateTime fixedNow = DateTime.utc(2026, 1, 1, 9, 41);

Uint8List _zlib(Uint8List raw) =>
    Uint8List.fromList(ZLibCodec(level: 9).encode(raw));

HudDocument _widget(String title, String value) => HudDocument(
  documentId: 'widget',
  space: HudSpace.glance,
  blocks: <HudBlock>[
    HudTextBlock(elementId: HudElementId.parse('title'), text: title),
    HudTextBlock(elementId: HudElementId.parse('value'), text: value),
  ],
);

SeedSnapshot _snapshot({
  bool glasses = true,
  bool ring = true,
  bool capturing = true,
  int agents = 2,
  int queued = 0,
  String? wake,
}) => SeedSnapshot(
  now: fixedNow,
  glassesConnected: glasses,
  ringConnected: ring,
  phoneReady: true,
  capturing: capturing,
  agentsConnected: agents,
  decisionsQueued: queued,
  glassesBatteryLevel: glasses ? 86 : null,
  wakePhrase: wake,
);

void main() {
  final update = Platform.environment['UPDATE_GOLDENS'] == '1';
  final dir = Directory('test/glass/goldens/seed');

  final states = <String, HudDocument>{
    'seed_idle': seedDocument(
      snapshot: _snapshot(queued: 1, wake: 'Hey Bench'),
      nonce: 'n',
    ),
    'seed_every_endpoint_down': seedDocument(
      snapshot: _snapshot(agents: 0, ring: false, capturing: false),
      nonce: 'n',
    ),
    'seed_widget': seedDocument(
      snapshot: _snapshot(),
      widget: SeedWidgetView(
        document: _widget('Build', 'passing, 41 tests'),
        position: 2,
        total: 3,
      ),
      nonce: 'n',
    ),
  };

  for (final entry in states.entries) {
    test('golden matches for ${entry.key}', () {
      final layout = HudCompiler(
        profile: g2DriverProfile,
      ).compile(entry.value, now: fixedNow);
      final png = previewG2Page(
        layout,
        now: fixedNow,
      ).canvas.toPng(zlib: _zlib);
      final file = File('${dir.path}/${entry.key}.png');
      if (update) {
        dir.createSync(recursive: true);
        file.writeAsBytesSync(png);
        return;
      }
      expect(file.existsSync(), isTrue, reason: 'Run with UPDATE_GOLDENS=1.');
      expect(png, file.readAsBytesSync(), reason: entry.key);
    });
  }
}
