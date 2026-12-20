// Guards for the proposed golden standard: the hardware-shaped scene model,
// its checks and cost model, the pixel icon set, and the glyph extension.
import 'package:even_g2_r1_poc/src/glass/hud_lint.dart';
import 'package:even_g2_r1_poc/src/glass/hud_tokens.dart';
import 'package:even_g2_r1_poc/src/glass/preview/glass_scene.dart';
import 'package:even_g2_r1_poc/src/glass/preview/hud_canvas.dart';
import 'package:even_g2_r1_poc/src/glass/preview/hud_atlas.dart';
import 'package:even_g2_r1_poc/src/glass/preview/hud_type.dart';
import 'package:even_g2_r1_poc/src/glass/preview/scene_gallery.dart';
import 'package:even_g2_r1_poc/src/protocol/g2_text_layout.dart';
import 'package:flutter_test/flutter_test.dart';

SceneImage _image(String id, PixelRect rect) => SceneImage(
  id: id,
  rect: rect,
  fallback: '',
  paint: (c, r) => c.fillRect(r.x, r.y, r.width, r.height, 1),
);

GlassScene _sceneWith({
  List<SceneText> texts = const [],
  List<SceneImage> images = const [],
}) => GlassScene(key: 'probe', summary: '', texts: texts, images: images);

Set<HudLintCode> _codes(GlassScene scene) =>
    scene.check().map((finding) => finding.code).toSet();

void main() {
  group('gallery', () {
    test('every scene passes the hardware limits and lint', () {
      for (final key in sceneGalleryKeys) {
        final findings = sceneGalleryScene(key).check();
        expect(findings, isEmpty, reason: '$key: ${findings.join('; ')}');
      }
    });

    test('keys are unique and cover the existing preview gallery', () {
      expect(sceneGalleryKeys.toSet().length, sceneGalleryKeys.length);
      for (final key in const [
        'status_dashboard',
        'agent_choice',
        'confirm_decision',
        'emphasis_hierarchy',
        'tiles_overview',
      ]) {
        expect(sceneGalleryKeys, contains(key));
      }
    });

    test('interactive scenes show gesture hints and one capture container', () {
      for (final key in sceneGalleryKeys) {
        final scene = sceneGalleryScene(key);
        if (!scene.interactive) {
          continue;
        }
        expect(scene.footerHints, greaterThan(0), reason: key);
        expect(
          scene.texts.where((t) => t.eventCapture),
          hasLength(1),
          reason: key,
        );
      }
    });

    test('decisions share one frame with focus on the safe answer', () {
      for (final key in const [
        'agent_choice',
        'confirm_decision',
        'confirm_high_risk',
      ]) {
        final scene = sceneGalleryScene(key);
        expect(scene.cursorImageId, 'cursor', reason: key);
        expect(
          scene.images.map((i) => i.id),
          isNot(contains('hdr-mark')),
          reason: key,
        );
        // Cursor-only focus: no border holds focus, the cursor image does.
        expect(scene.texts.where((t) => t.isFocus), isEmpty, reason: key);
        expect(
          scene.images.singleWhere((i) => i.focus).id,
          'cursor',
          reason: key,
        );
        expect(scene.cost().borderFocusMoveMs, isNull, reason: key);
      }
    });

    test('a focus move under cursor focus re-sends one small image', () {
      final cost = sceneGalleryScene('confirm_high_risk').cost();
      expect(cost.cursorFocusMoveMs, lessThan(200));
    });

    test('decision cursors start on Cancel', () {
      for (final key in const ['confirm_decision', 'confirm_high_risk']) {
        final scene = sceneGalleryScene(key);
        final cancel = scene.texts.singleWhere((text) => text.text == 'Cancel');
        final cursor = scene.images.singleWhere((i) => i.id == 'cursor');
        final canvas = scene.render();
        // The ▶ sits on the Cancel row: lit pixels at its vertical centre.
        final centre = cancel.rect.y + cancel.rect.height ~/ 2;
        var lit = false;
        for (var x = cursor.rect.x; x < cursor.rect.right; x++) {
          if (canvas.levelAt(x, centre) >= HudTokens.intensityFocus) {
            lit = true;
          }
        }
        expect(lit, isTrue, reason: key);
      }
    });
  });

  group('checks', () {
    test('more than four image containers is an error', () {
      final scene = _sceneWith(
        images: [
          for (var i = 0; i < 5; i++)
            _image('i$i', PixelRect(i * 64, 0, 40, 40)),
        ],
      );
      expect(_codes(scene), contains(HudLintCode.containerBudget));
    });

    test('images outside 20–288 × 20–144 are errors', () {
      expect(
        _codes(
          _sceneWith(images: [_image('tall', const PixelRect(0, 0, 40, 160))]),
        ),
        contains(HudLintCode.containerBudget),
      );
      expect(
        _codes(
          _sceneWith(images: [_image('tiny', const PixelRect(0, 0, 16, 16))]),
        ),
        contains(HudLintCode.containerBudget),
      );
    });

    test('an image overlapping a text container is an error', () {
      final scene = _sceneWith(
        texts: const [
          SceneText(id: 't', rect: PixelRect(0, 0, 200, 64), text: 'Hi'),
        ],
        images: [_image('i', const PixelRect(100, 0, 64, 64))],
      );
      expect(_codes(scene), contains(HudLintCode.containerBudget));
    });

    test('unverified symbols in firmware text are reported as dropped', () {
      final scene = _sceneWith(
        texts: const [
          SceneText(id: 't', rect: PixelRect(0, 0, 400, 32), text: 'Done ✓'),
        ],
      );
      expect(_codes(scene), contains(HudLintCode.glyphDropped));
    });

    test('text that wraps past its container is truncated', () {
      final scene = _sceneWith(
        texts: const [
          SceneText(
            id: 't',
            rect: PixelRect(0, 0, 120, 32),
            text: 'A sentence much wider than its box',
          ),
        ],
      );
      expect(_codes(scene), contains(HudLintCode.truncated));
    });

    test('two focus elements is an error', () {
      final scene = _sceneWith(
        texts: const [
          SceneText(
            id: 'a',
            rect: PixelRect(0, 0, 200, 40),
            text: 'A',
            borderWidth: 2,
            borderLevel: HudTokens.intensityFocus,
          ),
          SceneText(
            id: 'b',
            rect: PixelRect(0, 48, 200, 40),
            text: 'B',
            borderWidth: 2,
            borderLevel: HudTokens.intensityFocus,
          ),
        ],
      );
      expect(_codes(scene), contains(HudLintCode.multipleFocus));
    });

    test('lit area over the hard cap is a LIT_BUDGET error', () {
      final scene = _sceneWith(
        images: [
          SceneImage(
            id: 'flood',
            rect: const PixelRect(0, 0, 288, 144),
            fallback: '',
            paint: (c, r) => c.fillRect(
              r.x,
              r.y,
              r.width,
              r.height,
              HudTokens.intensityPrimary,
            ),
          ),
        ],
      );
      final findings = scene.check();
      expect(
        findings.where(
          (f) =>
              f.code == HudLintCode.litBudget &&
              f.severity == HudLintSeverity.error,
        ),
        isNotEmpty,
      );
    });

    test('images never paint outside their declared rect', () {
      final scene = _sceneWith(
        images: [
          SceneImage(
            id: 'spill',
            rect: const PixelRect(100, 100, 40, 40),
            fallback: '',
            paint: (c, r) => c.fillRect(0, 0, 576, 288, 9),
          ),
        ],
      );
      final canvas = scene.render();
      expect(canvas.levelAt(99, 120), 0);
      expect(canvas.levelAt(120, 120), 9);
      expect(canvas.levelAt(140, 120), 0);
    });
  });

  group('cost model', () {
    test('BMP sizes match the P5 hardware measurements', () {
      int bytes(int w, int h) => _image('i', PixelRect(0, 0, w, h)).bmpBytes;
      expect(bytes(64, 64), 2166);
      expect(bytes(288, 112), 16246);
      expect(bytes(288, 144), 20854);
    });

    test('transfer time uses the measured throughput', () {
      expect(
        SceneImage.transferMsFor(20854),
        HudTokens.imageAckOverheadMs +
            (20854 * 1000) ~/ HudTokens.imageBytesPerSecond,
      );
    });

    test('images are costed as the LZ4 bytes production sends', () {
      final scene = sceneGalleryScene('tiles_overview');
      final cost = scene.cost();
      expect(cost.imageBytes, lessThan(cost.rawImageBytes ~/ 4));
      // One acknowledged send per image: a round trip each plus the bytes.
      final canvas = scene.render();
      expect(
        cost.imageMs,
        scene.images.fold<int>(
          0,
          (sum, image) => sum + SceneImage.transferMsFor(image.sentBytes(canvas)),
        ),
      );
    });

    test('every gallery screen paints cold in about a second', () {
      for (final key in sceneGalleryKeys) {
        expect(
          sceneGalleryScene(key).cost().imageMs,
          lessThan(1200),
          reason: key,
        );
      }
    });
  });

  group('icons and glyphs', () {
    test('every atlas icon decodes at its size', () {
      for (final MapEntry(:key, :value) in atlasIcons.entries) {
        final canvas = HudCanvas(width: 40, height: 40);
        final name = key.split('@').first;
        canvas.icon(name, 0, 0, size: value.size);
        var lit = 0;
        for (var y = 0; y < 40; y++) {
          for (var x = 0; x < 40; x++) {
            if (canvas.levelAt(x, y) > 0) {
              lit += 1;
              expect(x < value.size && y < value.size, isTrue, reason: key);
            }
          }
        }
        expect(lit, greaterThan(0), reason: key);
      }
    });

    test('the firmware-preview face wraps conservatively', () {
      // The preview face must never be narrower than the measured firmware
      // font (g2_text_layout.dart), so a line that fits in the preview fits
      // on glass; and it stays within 12% so wrapping is not wasteful.
      const sample = 'The quick brown fox jumps over the lazy dog 0123456789';
      final firmware = G2TextLayout.history.textWidth(sample);
      final preview = measureType(HudFace.body, sample);
      expect(preview, greaterThanOrEqualTo(firmware));
      expect(preview, lessThanOrEqualTo(firmware * 1.12));
    });

    test('firmware text renders at the measured L8 (P12)', () {
      final scene = _sceneWith(
        texts: const [
          SceneText(id: 't', rect: PixelRect(0, 0, 300, 32), text: 'Hamburg'),
        ],
      );
      final canvas = scene.render();
      var brightest = 0;
      for (final level in canvas.levels) {
        if (level > brightest) {
          brightest = level;
        }
      }
      expect(brightest, HudTokens.firmwareTextLevel);
    });

    test('glyph extension rows are 8x8', () {
      for (final MapEntry(:key, :value) in hudGlyphExtension.entries) {
        expect(value, hasLength(8), reason: 'U+${key.toRadixString(16)}');
        for (final row in value) {
          expect(row.length, 8, reason: 'U+${key.toRadixString(16)}');
        }
      }
    });

    test('▶ points right (extension glyphs blit LSB-first too)', () {
      final canvas = HudCanvas(width: 16, height: 8);
      canvas.text('▶', 0, 0, 15);
      // The base column is lit top to bottom; the apex row reaches furthest.
      expect(canvas.levelAt(0, 0), 15);
      expect(canvas.levelAt(0, 6), 15);
      expect(canvas.levelAt(3, 3), 15);
      expect(canvas.levelAt(3, 0), 0);
    });

    test('PNG output uses the build4Bit palette (level * 17)', () {
      final canvas = HudCanvas(width: 1, height: 1)..setPixel(0, 0, 15);
      final png = canvas.toPng(scale: 1);
      // Stored-deflate PNG: the single pixel byte follows the filter byte.
      expect(png, contains(255));
    });
  });
}
