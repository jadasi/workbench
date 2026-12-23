/// Previews a compiled page exactly as the G2 glasses draw it (design
/// system §3, "preview == glass").
///
/// The preview takes the same decision path `G2GlassDriver._present` takes:
///
/// 1. a stand-alone decision, when the profile rasterizes decisions: the
///    gallery decision frame (`planG2DecisionPage`);
/// 2. the seed, when the profile rasterizes it: the home screen
///    (`planG2SeedPage`);
/// 3. a page with figures or pictures, when the profile rasterizes figures:
///    the figure plan (`planG2Page`);
/// 4. every other page: the full-page firmware text surface
///    (`flattenG2Page`).
///
/// Plans are drawn through the gallery's [GlassScene] painter, so firmware
/// text (Inter body face at `HudTokens.firmwareTextLevel`, borders, line
/// capacity) and image containers are painted by the same code the 24
/// reference goldens pin. Image containers are decoded from the very BMP
/// bytes the glasses receive (`buildG2PlanBitmaps`), so the preview cannot
/// drift from what is sent.
///
/// Pure Dart, no Flutter imports, deterministic for a fixed `now`.
library;

import 'dart:typed_data';

import '../../protocol/g2_display_text.dart';
import '../../protocol/g2_protocol.dart' show G2Protocol;
import '../g2_decision_plan.dart';
import '../g2_driver.dart';
import '../g2_page_plan.dart';
import '../g2_seed_plan.dart';
import '../glass_capabilities.dart';
import '../hud_tokens.dart';
import '../page_layout.dart';
import 'glass_scene.dart';
import 'hud_canvas.dart';

/// Which of the driver's four paths drew a preview.
enum G2PreviewPath {
  /// The decision frame (`rasterDecisions`).
  decisionFrame,

  /// The raster seed, the home screen (`rasterSeed`).
  seedFrame,

  /// Text and image containers around figures or pictures
  /// (`rasterFigures`).
  figurePlan,

  /// The full-page firmware text surface.
  fullPageText,
}

/// A preview canvas and the driver path that produced it.
final class G2PagePreview {
  const G2PagePreview({required this.canvas, required this.path});

  /// The 576×288 level canvas (0–15; 0 is off) the glasses would show.
  final HudCanvas canvas;

  final G2PreviewPath path;

  /// Grayscale PNG at integer [scale] (`level * 17`).
  Uint8List toPng({int scale = 1}) => canvas.toPng(scale: scale);
}

/// Renders page [pageIndex] of [layout] as the G2 glasses show it.
///
/// [now] anchors time-dependent content (the decision countdown); pass a
/// fixed value for byte-stable output.
G2PagePreview previewG2Page(
  PageLayout layout, {
  int pageIndex = 0,
  GlassDeviceProfile profile = g2DriverProfile,
  required DateTime now,
}) {
  if (profile.capabilities.rasterDecisions &&
      g2DecisionElement(layout, pageIndex) != null) {
    final plan = planG2DecisionPage(layout, pageIndex: pageIndex, now: now);
    if (plan != null) {
      final bitmaps = buildG2PlanBitmaps(plan);
      if (bitmaps.length == plan.images.length) {
        return G2PagePreview(
          canvas: _sceneOfPlan(plan, bitmaps).render(),
          path: G2PreviewPath.decisionFrame,
        );
      }
    }
  }
  if (profile.capabilities.rasterSeed && g2IsSeedLayout(layout)) {
    final plan = planG2SeedPage(layout, pageIndex: pageIndex);
    if (plan != null) {
      final bitmaps = buildG2PlanBitmaps(plan);
      if (bitmaps.length == plan.images.length) {
        return G2PagePreview(
          canvas: _sceneOfPlan(plan, bitmaps).render(),
          path: G2PreviewPath.seedFrame,
        );
      }
    }
  }
  if (profile.capabilities.rasterFigures) {
    final plan = planG2Page(layout, pageIndex: pageIndex, profile: profile);
    if (plan != null) {
      final bitmaps = buildG2PlanBitmaps(plan);
      if (bitmaps.length == plan.images.length) {
        return G2PagePreview(
          canvas: _sceneOfPlan(plan, bitmaps).render(),
          path: G2PreviewPath.figurePlan,
        );
      }
    }
  }
  final page = flattenG2Page(layout, pageIndex: pageIndex, profile: profile);
  return G2PagePreview(
    canvas: _fullPageText(page),
    path: G2PreviewPath.fullPageText,
  );
}

/// The canvas for a container plan exactly as the sink receives it, for the
/// headless simulator (`tool/sim`).
HudCanvas renderG2Plan(G2PagePlan plan, List<Uint8List> bitmaps) =>
    _sceneOfPlan(plan, bitmaps).render();

/// The canvas for a full-page text send.
HudCanvas renderG2SinkPage(G2SinkPage page) => _fullPageText(page);

/// Draws a firmware plan: text containers as firmware text with their
/// borders (the event-capture container shows nothing), image containers
/// blitted from the BMP bytes the glasses receive.
GlassScene _sceneOfPlan(G2PagePlan plan, List<Uint8List> bitmaps) {
  return GlassScene(
    key: 'g2_plan',
    summary: 'A G2 container plan as the glasses draw it.',
    texts: <SceneText>[
      for (final text in plan.texts)
        if (!text.isEventCapture)
          SceneText(
            id: text.name,
            rect: PixelRect(text.x, text.y, text.width, text.height),
            text: sanitizeG2DisplayText(text.content),
            borderWidth: text.borderWidth,
            borderLevel: text.borderColor,
            borderRadius: text.borderRadius,
            padding: text.paddingLength,
          ),
    ],
    images: <SceneImage>[
      for (var i = 0; i < plan.images.length; i++)
        _blitImage(
          id: plan.images[i].container.name,
          x: plan.images[i].container.x,
          y: plan.images[i].container.y,
          bmp: bitmaps[i],
        ),
    ],
  );
}

/// The full-page text container and, on a paged document, the stable
/// scrollbar image container the driver sends beside it.
///
/// The firmware container is 576×288 with no border and a 4 px inset
/// (`G2Protocol.fullPageTextPaddingLength`) and shows nine rows
/// (`g2DriverProfile.metrics.rowCount`). The gallery's text painter models a
/// 32 px line, so the inset is applied horizontally and the nine rows keep
/// the full height instead of losing the ninth to the vertical inset.
HudCanvas _fullPageText(G2SinkPage page) {
  final images = <SceneImage>[];
  if (page.pageCount > 1) {
    images.add(
      _blitImage(
        id: 'img-10',
        x: G2Protocol.fullPageIndicatorX,
        y: G2Protocol.fullPageIndicatorY,
        bmp: G2Protocol.detailPageIndicatorBitmap(
          pageIndex: page.pageIndex,
          pageCount: page.pageCount,
        ),
      ),
    );
  }
  return GlassScene(
    key: 'g2_full_page_text',
    summary: 'The full-page firmware text surface.',
    texts: <SceneText>[
      SceneText(
        id: 'poc-text',
        rect: const PixelRect(
          G2Protocol.fullPageTextPaddingLength,
          0,
          G2Protocol.fullPageTextWidth - 2 * G2Protocol.fullPageTextPaddingLength,
          HudTokens.canvasHeight,
        ),
        text: page.text,
      ),
    ],
    images: images,
  ).render();
}

/// An image container at ([x], [y]) whose pixels are the levels of [bmp], a
/// 4-bit BMP as `G2Bitmap.build4Bit` writes it. Pixels are opaque: a level 0
/// pixel blanks whatever lies under the container (CALIBRATION.md P4).
SceneImage _blitImage({
  required String id,
  required int x,
  required int y,
  required Uint8List bmp,
}) {
  final decoded = _decode4BitBmp(bmp);
  return SceneImage(
    id: id,
    rect: PixelRect(x, y, decoded.width, decoded.height),
    fallback: '',
    paint: (canvas, rect) {
      for (var row = 0; row < decoded.height; row++) {
        for (var column = 0; column < decoded.width; column++) {
          canvas.setPixel(
            rect.x + column,
            rect.y + row,
            decoded.levels[row * decoded.width + column],
          );
        }
      }
    },
  );
}

/// Decodes the 4-bit, bottom-up BMP the G2 image containers carry into one
/// level (0–15) per pixel, top row first.
({int width, int height, Uint8List levels}) _decode4BitBmp(Uint8List bmp) {
  final header = ByteData.sublistView(bmp);
  final dataOffset = header.getUint32(10, Endian.little);
  final width = header.getInt32(18, Endian.little);
  final height = header.getInt32(22, Endian.little);
  final paddedRowBytes = (((width + 1) ~/ 2) + 3) & ~3;
  final levels = Uint8List(width * height);
  for (var bitmapRow = 0; bitmapRow < height; bitmapRow++) {
    final rowStart = dataOffset + bitmapRow * paddedRowBytes;
    final y = height - 1 - bitmapRow;
    for (var x = 0; x < width; x++) {
      final packed = bmp[rowStart + x ~/ 2];
      levels[y * width + x] = x.isEven ? packed >> 4 : packed & 0x0f;
    }
  }
  return (width: width, height: height, levels: levels);
}
