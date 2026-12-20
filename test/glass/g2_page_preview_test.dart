import 'dart:convert';
import 'dart:typed_data';

import 'package:even_g2_r1_poc/src/glass/g2_decision_plan.dart';
import 'package:even_g2_r1_poc/src/glass/g2_driver.dart';
import 'package:even_g2_r1_poc/src/glass/g2_page_plan.dart';
import 'package:even_g2_r1_poc/src/glass/glass_capabilities.dart';
import 'package:even_g2_r1_poc/src/glass/hud_compiler.dart';
import 'package:even_g2_r1_poc/src/glass/hud_document.dart';
import 'package:even_g2_r1_poc/src/glass/hud_figure_raster.dart';
import 'package:even_g2_r1_poc/src/glass/hud_tokens.dart';
import 'package:even_g2_r1_poc/src/glass/page_layout.dart';
import 'package:even_g2_r1_poc/src/glass/preview/g2_page_preview.dart';
import 'package:even_g2_r1_poc/src/glass/preview/hud_canvas.dart';
import 'package:even_g2_r1_poc/src/websocket/voice_websocket_hud_bridge.dart';
import 'package:flutter_test/flutter_test.dart';

final DateTime _now = DateTime.utc(2026, 1, 1, 12);

HudElementId _id(String v) => HudElementId.parse(v);

PageLayout _compile(HudDocument document) =>
    HudCompiler(profile: g2DriverProfile).compile(document, now: _now);

HudDocument _decisionDocument() => HudDocument(
  documentId: 'ask-doc',
  blocks: <HudBlock>[
    HudChoiceBlock(
      elementId: _id('ask'),
      agent: 'Hermes',
      prompt: 'Which summary length?',
      options: <HudChoiceOption>[
        for (var i = 0; i < 3; i++)
          HudChoiceOption(optionId: _id('o$i'), label: 'Option $i'),
      ],
      selectedOptionId: _id('o1'),
      decisionId: 'd1',
      ttl: const Duration(seconds: 42),
    ),
  ],
);

HudDocument _figureDocument() => HudDocument(
  documentId: 'fig-doc',
  title: 'Host',
  blocks: <HudBlock>[
    HudStatBlock(
      elementId: _id('cpu'),
      label: 'CPU',
      value: '42',
      unit: '%',
      delta: '+3',
      trend: const <double>[1, 3, 2, 5, 4, 7, 6],
    ),
    HudTextBlock(elementId: _id('note'), text: 'Steady load'),
  ],
);

HudDocument _textDocument() => HudDocument(
  documentId: 'text-doc',
  title: 'Notes',
  blocks: <HudBlock>[
    HudTextBlock(elementId: _id('a'), text: 'Build passed on all targets'),
    HudTextBlock(elementId: _id('b'), text: 'Deploy waits for review'),
  ],
);

int _litIn(HudCanvas canvas, PixelRect rect, {int atLeast = 1}) {
  var lit = 0;
  for (var y = rect.y; y < rect.bottom; y++) {
    for (var x = rect.x; x < rect.right; x++) {
      if (canvas.levelAt(x, y) >= atLeast) {
        lit++;
      }
    }
  }
  return lit;
}

void main() {
  group('previewG2Page', () {
    test('a decision previews as the gallery decision frame', () {
      final layout = _compile(_decisionDocument());
      final preview = previewG2Page(layout, now: _now);
      expect(preview.path, G2PreviewPath.decisionFrame);
      expect(preview.canvas.width, 576);
      expect(preview.canvas.height, 288);

      // Exactly what the driver sends: the scene, painted once.
      final scene = g2DecisionScene(layout, pageIndex: 0, now: _now)!;
      final reference = scene.render();
      expect(preview.canvas.levels, reference.levels);

      // The cursor dot sits in the cursor column; the footer glyphs are lit
      // where the plan puts their image containers.
      final cursor = scene.images.firstWhere((i) => i.id == scene.cursorImageId);
      expect(_litIn(preview.canvas, cursor.rect), greaterThan(0));
      final footer = scene.images.where((i) => i.rect.y >= 240);
      expect(footer, isNotEmpty);
      for (final image in footer) {
        expect(_litIn(preview.canvas, image.rect), greaterThan(0));
      }

      // Firmware text is previewed at L8 and the chrome is brighter.
      final plan = planG2DecisionPage(layout, pageIndex: 0, now: _now)!;
      expect(plan.images, isNotEmpty);
      final levels = <int>{...preview.canvas.levels};
      expect(levels, contains(HudTokens.firmwareTextLevel));
      expect(levels.any((l) => l > HudTokens.firmwareTextLevel), isTrue);
    });

    test('a focus move repaints only the cursor column', () {
      HudDocument focusOn(String option) => HudDocument(
        documentId: 'ask-doc',
        blocks: <HudBlock>[
          HudChoiceBlock(
            elementId: _id('ask'),
            agent: 'Hermes',
            prompt: 'Which summary length?',
            options: <HudChoiceOption>[
              for (var i = 0; i < 3; i++)
                HudChoiceOption(optionId: _id('o$i'), label: 'Option $i'),
            ],
            selectedOptionId: _id(option),
            decisionId: 'd1',
            ttl: const Duration(seconds: 42),
          ),
        ],
      );
      final a = previewG2Page(_compile(focusOn('o0')), now: _now);
      final b = previewG2Page(_compile(focusOn('o2')), now: _now);
      final scene = g2DecisionScene(
        _compile(focusOn('o0')),
        pageIndex: 0,
        now: _now,
      )!;
      final cursor = scene.images.firstWhere((i) => i.id == scene.cursorImageId);
      for (var y = 0; y < 288; y++) {
        for (var x = 0; x < 576; x++) {
          if (a.canvas.levelAt(x, y) != b.canvas.levelAt(x, y)) {
            expect(
              cursor.rect.contains(PixelRect(x, y, 1, 1)),
              isTrue,
              reason: 'pixel $x,$y changed outside the cursor column',
            );
          }
        }
      }
      expect(a.canvas.levels, isNot(b.canvas.levels));
    });

    test('a figure document previews with its figure raster', () {
      final layout = _compile(_figureDocument());
      final preview = previewG2Page(layout, now: _now);
      expect(preview.path, G2PreviewPath.figurePlan);

      final plan = planG2Page(
        layout,
        pageIndex: 0,
        profile: g2DriverProfile,
      )!;
      expect(plan.images, isNotEmpty);
      final image = plan.images.first;
      final container = image.container;
      final expected = rasterizeHudFigure(
        kind: image.element.kind,
        figure: image.element.figure!,
        width: image.figureWidth,
        height: container.height,
      )!;
      var compared = 0;
      for (var y = 0; y < container.height; y++) {
        for (var x = 0; x < container.width; x++) {
          expect(
            preview.canvas.levelAt(container.x + x, container.y + y),
            expected[y * image.figureWidth + image.sliceX + x],
            reason: 'figure pixel $x,$y',
          );
          compared++;
        }
      }
      expect(compared, container.width * container.height);
      final rect = PixelRect(
        container.x,
        container.y,
        container.width,
        container.height,
      );
      expect(_litIn(preview.canvas, rect), greaterThan(0));

      // The words around the figure are firmware text at L8.
      expect(<int>{...preview.canvas.levels}, contains(8));
    });

    test('a plain document previews as the full-page text surface', () {
      final layout = _compile(_textDocument());
      final preview = previewG2Page(layout, now: _now);
      expect(preview.path, G2PreviewPath.fullPageText);
      // Firmware text only: the face is antialiased up to the measured text
      // level and never brighter.
      final levels = <int>{...preview.canvas.levels};
      expect(levels, contains(HudTokens.firmwareTextLevel));
      expect(
        levels.every((l) => l <= HudTokens.firmwareTextLevel),
        isTrue,
      );
      // The firmware container keeps its 4 px inset: nothing is lit in it.
      for (var y = 0; y < 288; y++) {
        for (var x = 0; x < 4; x++) {
          expect(preview.canvas.levelAt(x, y), 0, reason: 'inset pixel $x,$y');
        }
      }
      expect(
        _litIn(preview.canvas, const PixelRect(0, 0, 576, 288)),
        greaterThan(0),
      );
    });

    test('is deterministic for a fixed clock', () {
      final layout = _compile(_figureDocument());
      final a = previewG2Page(layout, now: _now).toPng();
      final b = previewG2Page(layout, now: _now).toPng();
      expect(a, b);
    });

    test('a capability-less profile falls back to the text surface', () {
      final layout = _compile(_decisionDocument());
      final preview = previewG2Page(
        layout,
        now: _now,
        profile: GlassDeviceProfile(
          deviceId: g2DriverProfile.deviceId,
          displayName: g2DriverProfile.displayName,
          metrics: g2DriverProfile.metrics,
          cellWidthPixels: g2DriverProfile.cellWidthPixels,
          cellHeightPixels: g2DriverProfile.cellHeightPixels,
          capabilities: const GlassCapabilities(
            textPages: true,
            bitmaps: true,
            paging: true,
          ),
        ),
      );
      expect(preview.path, G2PreviewPath.fullPageText);
    });
  });

  group('renderPreviewDataUri', () {
    Uint8List decode(String uri) {
      const prefix = 'data:image/png;base64,';
      expect(uri, startsWith(prefix));
      return base64Decode(uri.substring(prefix.length));
    }

    test('answers a 576x288 grayscale PNG data URI', () async {
      final uri = await renderPreviewDataUri(_decisionDocument());
      final png = decode(uri!);
      expect(png.take(8).toList(), <int>[
        0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, //
      ]);
      final header = ByteData.sublistView(png);
      expect(header.getUint32(16), 576);
      expect(header.getUint32(20), 288);
      expect(png[24], 8); // bit depth
      expect(png[25], 0); // grayscale
    });
  });
}
