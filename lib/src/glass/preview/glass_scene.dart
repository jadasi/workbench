/// A hardware-shaped page plan for the golden standard: every pixel on a G2
/// page belongs to exactly one channel, and this model makes the channel
/// explicit.
///
/// - [SceneText] — a firmware text container: one font, one brightness, no
///   alignment, letters/digits/space plus the P13-verified symbols. It may
///   carry a border (width 0–5, level 0–15, radius 0–10): the cheapest
///   intensity channel on the page.
/// - [SceneImage] — an image container (20–288 × 20–144 px, 4 bpp): the
///   only place symbols, type scale, figures, and the full intensity ladder
///   exist. Costs BLE time in proportion to its bytes.
///
/// [GlassScene.check] enforces the firmware limits (≤8 text, ≤4 image,
/// image size, no text/image overlap) and the design-system lint that can be
/// evaluated on a plan (`GLYPH_DROPPED`, `TRUNCATED`, `CONTAINER_BUDGET`,
/// `MULTIPLE_FOCUS`, `NO_FOOTER_ACTION`, `LIT_BUDGET`). [GlassScene.cost]
/// reports the transfer budget: the LZ4 bytes each image actually sends
/// (P14) at the measured 7.2 KB/s.
///
/// Pure Dart, no Flutter imports.
library;

import 'dart:typed_data';

import '../../protocol/g2_display_text.dart';
import '../hud_lint.dart';
import '../hud_tokens.dart';
import '../../protocol/g2_lz4.dart';
import '../../protocol/g2_protocol.dart' show G2Bitmap;
import 'hud_canvas.dart';
import 'hud_type.dart';

/// A firmware text container.
final class SceneText {
  const SceneText({
    required this.id,
    required this.rect,
    required this.text,
    this.borderWidth = 0,
    this.borderLevel = HudTokens.intensityRule,
    this.borderRadius = 0,
    this.padding = 0,
    this.eventCapture = false,
  });

  final String id;
  final PixelRect rect;
  final String text;
  final int borderWidth;
  final int borderLevel;
  final int borderRadius;
  final int padding;

  /// The page's single event-capture container.
  final bool eventCapture;

  bool get isFocus =>
      borderWidth > 0 && borderLevel >= HudTokens.intensityFocus;
}

/// An image container painted by the phone.
final class SceneImage {
  const SceneImage({
    required this.id,
    required this.rect,
    required this.paint,
    required this.fallback,
    this.focus = false,
  });

  final String id;
  final PixelRect rect;

  /// Paints in canvas coordinates; drawing is clipped to [rect].
  final void Function(HudCanvas canvas, PixelRect rect) paint;

  /// What a text-only driver shows instead (design system §5.2): the screen
  /// must stay usable before or without this raster.
  final String fallback;

  /// True when this image holds the page's one `focus` element.
  final bool focus;

  /// Raw 4-bit BMP bytes, as `G2Bitmap.build4Bit` would encode it.
  int get bmpBytes {
    final packedRowBytes = (rect.width + 1) ~/ 2;
    final paddedRowBytes = (packedRowBytes + 3) & ~3;
    return HudTokens.imageBmpHeaderBytes + paddedRowBytes * rect.height;
  }

  /// The BMP of this image's pixels on [canvas].
  Uint8List bmp(HudCanvas canvas) {
    final grayscale = <int>[];
    for (var y = rect.y; y < rect.bottom; y++) {
      for (var x = rect.x; x < rect.right; x++) {
        grayscale.add(canvas.levelAt(x, y) * 17);
      }
    }
    return G2Bitmap.build4Bit(
      width: rect.width,
      height: rect.height,
      grayscale: grayscale,
    );
  }

  /// Bytes production sends for this image on [canvas]: the LZ4 block when
  /// it is smaller than the raw BMP (G2Protocol.updateImageFragments).
  int sentBytes(HudCanvas canvas) {
    final raw = bmp(canvas);
    final lz4 = g2Lz4BlockEncode(raw).length;
    return lz4 < raw.length ? lz4 : raw.length;
  }

  /// Send time for one image of [bytes] on direct BLE: the acknowledgement
  /// round trip plus the bytes at the measured rate (HudTokens).
  static int transferMsFor(int bytes) =>
      HudTokens.imageAckOverheadMs +
      (bytes * 1000) ~/ HudTokens.imageBytesPerSecond;
}

/// One gallery screen.
final class GlassScene {
  const GlassScene({
    required this.key,
    required this.summary,
    required this.texts,
    required this.images,
    this.interactive = false,
    this.footerHints = 0,
    this.cursorImageId,
  });

  /// Stable gallery key (`previewSampleKeys` member).
  final String key;

  /// One line: when to use this screen.
  final String summary;

  final List<SceneText> texts;
  final List<SceneImage> images;

  /// The screen collects input (list, choice, confirm).
  final bool interactive;

  /// Gesture hints shown in the footer.
  final int footerHints;

  /// The raster cursor column, when focus is drawn there. Moving focus then
  /// repaints only this image.
  final String? cursorImageId;

  /// Renders the scene to a fresh canvas.
  HudCanvas render() {
    final canvas = HudCanvas();
    for (final text in texts) {
      _paintText(canvas, text);
    }
    for (final image in images) {
      canvas.clipped(image.rect, () => image.paint(canvas, image.rect));
    }
    return canvas;
  }

  /// Hardware limits and design lint for this plan.
  List<HudLintFinding> check({HudCanvas? rendered}) {
    final findings = <HudLintFinding>[];
    void error(HudLintCode code, String message, [String? id]) => findings.add(
      HudLintFinding(
        code: code,
        severity: HudLintSeverity.error,
        message: message,
        elementId: id,
      ),
    );
    void warn(HudLintCode code, String message, [String? id]) => findings.add(
      HudLintFinding(
        code: code,
        severity: HudLintSeverity.warning,
        message: message,
        elementId: id,
      ),
    );

    if (texts.length > maximumTextContainers) {
      error(
        HudLintCode.containerBudget,
        '${texts.length} text containers; the firmware allows '
        '$maximumTextContainers.',
      );
    }
    if (images.length > maximumImageContainers) {
      error(
        HudLintCode.containerBudget,
        '${images.length} image containers; the firmware allows '
        '$maximumImageContainers.',
      );
    }
    const canvasRect = PixelRect(
      0,
      0,
      HudTokens.canvasWidth,
      HudTokens.canvasHeight,
    );
    for (final image in images) {
      final r = image.rect;
      if (r.width < 20 || r.width > 288 || r.height < 20 || r.height > 144) {
        error(
          HudLintCode.containerBudget,
          'Image ${r.width}x${r.height} is outside 20–288 × 20–144.',
          image.id,
        );
      }
      if (!canvasRect.contains(r)) {
        error(
          HudLintCode.containerBudget,
          'Image leaves the canvas.',
          image.id,
        );
      }
      for (final text in texts) {
        if (r.overlaps(text.rect)) {
          error(
            HudLintCode.containerBudget,
            'Image overlaps text container "${text.id}" (P4: images '
            'composite opaque over text).',
            image.id,
          );
        }
      }
    }
    final captures = texts.where((t) => t.eventCapture).length;
    if (interactive && captures != 1) {
      error(
        HudLintCode.containerBudget,
        'Interactive page needs exactly one event-capture text '
        'container (has $captures).',
      );
    }
    for (final text in texts) {
      if (!canvasRect.contains(text.rect)) {
        error(HudLintCode.containerBudget, 'Text leaves the canvas.', text.id);
      }
      if (text.borderWidth > 5 || text.borderRadius > 10 || text.padding > 32) {
        error(
          HudLintCode.rawStyle,
          'Border/padding outside firmware ranges.',
          text.id,
        );
      }
      if (text.borderWidth == 1 &&
          text.borderLevel < HudTokens.hairlineMinIntensity) {
        error(
          HudLintCode.rawStyle,
          '1 px border below the hairline floor.',
          text.id,
        );
      }
      final dropped = <String>{};
      for (final rune in text.text.runes) {
        if (!g2DisplayKeepsRune(rune)) {
          dropped.add(String.fromCharCode(rune));
        }
      }
      if (dropped.isNotEmpty) {
        warn(
          HudLintCode.glyphDropped,
          'Firmware text uses ${dropped.join(' ')}; the sanitizer drops '
          'them. Move symbols to raster.',
          text.id,
        );
      }
      final lines = wrapFirmwareText(text.text, _contentWidth(text));
      if (lines.length > firmwareLineCapacity(text)) {
        warn(
          HudLintCode.truncated,
          '${lines.length} lines in a container that shows '
          '${firmwareLineCapacity(text)}.',
          text.id,
        );
      }
    }
    final focusCount =
        texts.where((t) => t.isFocus).length +
        images.where((i) => i.focus).length;
    if (focusCount > 1) {
      error(
        HudLintCode.multipleFocus,
        '$focusCount focus elements; at most one per screen.',
      );
    }
    if (interactive && footerHints == 0) {
      warn(
        HudLintCode.noFooterAction,
        'Interactive page without gesture hints.',
      );
    }
    final canvas = rendered ?? render();
    final lit = canvas.litFraction();
    if (lit > HudTokens.litBudgetHardCap) {
      error(
        HudLintCode.litBudget,
        'Lit area ${(lit * 100).toStringAsFixed(1)}% at primary or '
        'brighter (cap ${(HudTokens.litBudgetHardCap * 100).round()}%).',
      );
    } else if (lit > HudTokens.litBudgetTarget) {
      warn(
        HudLintCode.litBudget,
        'Lit area ${(lit * 100).toStringAsFixed(1)}% at primary or '
        'brighter (target ${(HudTokens.litBudgetTarget * 100).round()}%).',
      );
    }
    return findings;
  }

  /// Transfer budget for a cold paint of this scene, with images sent as
  /// production sends them (LZ4).
  SceneCost cost({HudCanvas? rendered}) {
    final canvas = rendered ?? render();
    var rawBytes = 0;
    var imageBytes = 0;
    var imageMs = 0;
    for (final image in images) {
      rawBytes += image.bmpBytes;
      final sent = image.sentBytes(canvas);
      imageBytes += sent;
      // Each image is its own acknowledged send.
      imageMs += SceneImage.transferMsFor(sent);
    }
    var textBytes = 0;
    for (final text in texts) {
      textBytes += text.text.length;
    }
    int? borderFocusMoveMs;
    int? cursorFocusMoveMs;
    if (interactive) {
      // Borders change only through a rebuild, and a rebuild clears every
      // image (P17): settle, then every image again.
      if (texts.any((text) => text.isFocus)) {
        borderFocusMoveMs = HudTokens.rebuildSettleMs + imageMs;
      }
      for (final image in images) {
        if (image.id == cursorImageId) {
          cursorFocusMoveMs = SceneImage.transferMsFor(image.sentBytes(canvas));
        }
      }
    }
    return SceneCost(
      textContainers: texts.length,
      imageContainers: images.length,
      textBytes: textBytes,
      rawImageBytes: rawBytes,
      imageBytes: imageBytes,
      imageMs: imageMs,
      borderFocusMoveMs: borderFocusMoveMs,
      cursorFocusMoveMs: cursorFocusMoveMs,
    );
  }

  /// Blueprint overlay: text containers outlined in dashes, image containers
  /// bracketed, for review only (never a golden).
  Uint8List blueprintPng() {
    final canvas = render();
    for (final text in texts) {
      final r = text.rect;
      canvas.dashedHLine(r.x, r.y, r.width, HudTokens.intensityRule);
      canvas.dashedHLine(r.x, r.bottom - 1, r.width, HudTokens.intensityRule);
    }
    for (final image in images) {
      final r = image.rect;
      canvas.brackets(
        r.x,
        r.y,
        r.width,
        r.height,
        HudTokens.intensityRule,
        arm: 6,
        thickness: 1,
      );
    }
    return canvas.toPng();
  }
}

/// Cold-paint budget of one scene.
final class SceneCost {
  const SceneCost({
    required this.textContainers,
    required this.imageContainers,
    required this.textBytes,
    required this.rawImageBytes,
    required this.imageBytes,
    required this.imageMs,
    this.borderFocusMoveMs,
    this.cursorFocusMoveMs,
  });

  final int textContainers;
  final int imageContainers;
  final int textBytes;

  /// Image bytes before compression.
  final int rawImageBytes;

  /// Image bytes production sends (LZ4 where it is smaller).
  final int imageBytes;

  /// Image transfer at the measured 7.2 KB/s, excluding the 750 ms rebuild
  /// settle and text-update latency (unmeasured on direct BLE).
  final int imageMs;

  /// One focus move when focus is a text border: rebuild + settle + every
  /// image re-sent (P17: a rebuild clears images). Null when no border
  /// holds focus.
  final int? borderFocusMoveMs;

  /// One focus move when only the raster cursor column changes. Null when
  /// the page has no cursor column.
  final int? cursorFocusMoveMs;

  String _s(int ms) => '${(ms / 1000).toStringAsFixed(1)} s';

  @override
  String toString() =>
      '$textContainers text ($textBytes B) · '
      '$imageContainers image (${(imageBytes / 1024).toStringAsFixed(1)} KB '
      'LZ4 of ${(rawImageBytes / 1024).toStringAsFixed(1)} KB ≈ ${_s(imageMs)})'
      '${borderFocusMoveMs == null && cursorFocusMoveMs == null ? '' : ' · focus move:'}'
      '${borderFocusMoveMs == null ? '' : ' border ≈ ${_s(borderFocusMoveMs!)}'}'
      '${cursorFocusMoveMs == null ? '' : ' cursor ≈ ${_s(cursorFocusMoveMs!)}'}';
}

// --- Firmware text --------------------------------------------------------

/// Firmware text is previewed with Inter Regular 20 px ([HudFace.body]), which
/// matches the firmware font's measured advances (`g2_text_layout.dart`), at
/// the measured level ([HudTokens.firmwareTextLevel], P12).

int _contentWidth(SceneText text) =>
    text.rect.width - 2 * (text.borderWidth + text.padding);

/// Lines a container can show at [HudTokens.firmwareTextLinePx]; a
/// container at least 24 px tall always shows one.
int firmwareLineCapacity(SceneText text) {
  final inner = text.rect.height - 2 * (text.borderWidth + text.padding);
  final lines = inner ~/ HudTokens.firmwareTextLinePx;
  return lines < 1 && inner >= 24 ? 1 : lines;
}

/// Greedy word wrap with the firmware font's metrics.
List<String> wrapFirmwareText(String text, int widthPx) {
  final lines = <String>[];
  for (final paragraph in text.split('\n')) {
    var line = '';
    for (final word in paragraph.split(' ').where((w) => w.isNotEmpty)) {
      final candidate = line.isEmpty ? word : '$line $word';
      if (measureType(HudFace.body, candidate) <= widthPx || line.isEmpty) {
        line = candidate;
      } else {
        lines.add(line);
        line = word;
      }
    }
    lines.add(line);
  }
  return lines;
}

/// Cap height of the firmware-size face, used to centre a line in its box.
const int _bodyCapPx = 14;

void _paintText(HudCanvas canvas, SceneText text) {
  final r = text.rect;
  if (text.borderWidth > 0) {
    canvas.strokeRect(
      r.x,
      r.y,
      r.width,
      r.height,
      text.borderLevel,
      thickness: text.borderWidth,
      radius: text.borderRadius,
    );
  }
  final inset = text.borderWidth + text.padding;
  final lines = wrapFirmwareText(text.text, _contentWidth(text));
  final capacity = firmwareLineCapacity(text);
  final innerHeight = r.height - 2 * inset;
  // The firmware draws from the top of the content box; a one-line
  // container shorter than a full line box shows the line centred in it.
  final lineBox = innerHeight < HudTokens.firmwareTextLinePx
      ? innerHeight
      : HudTokens.firmwareTextLinePx;
  for (var i = 0; i < lines.length && i < capacity; i++) {
    final baseline =
        r.y +
        inset +
        i * HudTokens.firmwareTextLinePx +
        (lineBox + _bodyCapPx) ~/ 2;
    canvas.type(
      HudFace.body,
      lines[i],
      r.x + inset,
      baseline,
      HudTokens.firmwareTextLevel,
    );
  }
}
