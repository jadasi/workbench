/// Plans one compiled page as G2 text and image containers (Phase C2).
///
/// The text-only G2 path flattens a page into one full-screen text
/// container. When a page holds Tier 2 figures (`stat`, `spark`, `line`,
/// `bar`, `gauge`, `timeline`, `daystrip`, `qr`) or pictures (`image`) the planner instead lays the page out the
/// way the reference gallery does: each one gets image containers at its
/// cell rect, and the words around it go into text containers that never
/// overlap an image (CALIBRATION.md P4: images composite opaque over text).
///
/// Rules:
/// - Rows are grouped into bands that share the same image columns. A band
///   without images becomes one full-width text container; a band with
///   images gets one text container per free column span that holds text.
/// - A figure wider than 288 px is split into two image containers painted
///   from one canvas. Heights are capped at 144 px.
/// - At most four image containers. Figures and images that do not fit keep
///   their text fallback (an image's alt text), in document order (design
///   system §3 degradation step 4).
/// - A `contain` picture gets a container the size of the fitted picture,
///   centered in its cell rect, so a 4:3 picture takes one container instead
///   of two and never carries a letterbox. A `cover` picture fills its rect.
///   The planner never decodes: it relies on the dimensions the parser
///   already validated, and the raster isolate decodes.
/// - The document title anchors the last row, with `n/N` when paged.
/// - Container ids: event capture 0, text 1–8 (`hud-t1`…), image 11–14
///   (`hud-i1`…). Ids stay clear of `img-10`, which the visualizer pulse
///   and the page indicator use.
///
/// Returns null when the page has no figure to rasterize, holds a decision,
/// or the plan would break a firmware limit; the driver then keeps the
/// full-page text path.
///
/// Pure Dart, no Flutter imports.
library;

import 'dart:math' as math;
import 'dart:typed_data';

import '../protocol/g2_protocol.dart'
    show G2Bitmap, G2ImageContainer, G2TextContainer;
import 'g2_driver.dart' show g2ElementTextLines;
import 'glass_capabilities.dart';
import 'hud_figure_raster.dart';
import 'hud_image_raster.dart';
import 'hud_image_source.dart' show HudImageFit;
import 'page_layout.dart';

/// One image container of a plan and the figure it shows.
///
/// [sliceX] is the container's horizontal offset inside the figure's full
/// canvas ([figureWidth] × container height): a figure split across two
/// containers is painted once and each container sends its slice.
final class G2PlannedImage {
  const G2PlannedImage({
    required this.container,
    required this.element,
    required this.figureWidth,
    required this.sliceX,
  }) : prepainted = null;

  /// An image whose pixels were already painted (decision-frame chrome from
  /// a `GlassScene`): [levels] holds exactly `width × height` 4-bit levels
  /// for [container]. [element] is a placeholder naming the container.
  G2PlannedImage.prepainted({
    required this.container,
    required Uint8List levels,
  }) : element = LayoutElement(
         elementId: container.name,
         kind: LayoutElementKind.image,
         rect: const CellRect(column: 0, row: 0, columnSpan: 1, rowSpan: 1),
         pageIndex: 0,
       ),
       figureWidth = container.width,
       sliceX = 0,
       prepainted = levels;

  final G2ImageContainer container;
  final LayoutElement element;
  final int figureWidth;
  final int sliceX;

  /// Pre-painted levels, or null when the image is painted from [element].
  final Uint8List? prepainted;
}

/// A page as firmware containers. [texts] starts with the event-capture
/// container.
final class G2PagePlan {
  const G2PagePlan({required this.texts, required this.images});

  final List<G2TextContainer> texts;
  final List<G2PlannedImage> images;

  /// Identity of the pixels [buildG2PlanBitmaps] would paint: every image
  /// container's geometry plus a content key of its figure or picture. Two
  /// plans with the same key paint the same bitmaps, so a caller can reuse
  /// them, for example across in-place text ticks, instead of decoding and
  /// painting again.
  String get bitmapKey => <String>[
    for (final i in images)
      '${i.container.x},${i.container.y},${i.container.width},'
          '${i.container.height}|${i.figureWidth}|'
          '${i.prepainted == null ? _elementContentKey(i.element) : 'pre:${Object.hashAll(i.prepainted!)}'}',
  ].join(';');

  /// Geometry and identity of every container, without content. Two plans
  /// with the same shape can be applied as in-place updates instead of a
  /// page rebuild (when the hardware allows it).
  String get shapeKey => <String>[
    // Borders and padding are part of the shape: an in-place text upgrade
    // cannot change them, so a border change must rebuild the page.
    for (final t in texts)
      't${t.containerId}:${t.x},${t.y},${t.width},${t.height}'
          ':${t.borderWidth},${t.borderColor},${t.borderRadius},'
          '${t.paddingLength}',
    for (final i in images)
      'i${i.container.containerId}:${i.container.x},${i.container.y},'
          '${i.container.width},${i.container.height}',
  ].join('|');
}

const int _maxImages = 4;
const int _maxTexts = 8;
const int _maxImageWidth = 288;
const int _maxImageHeight = 144;
const int _minImageSide = 20;

/// Plans [pageIndex] of [layout] for [profile], or returns null to keep the
/// full-page text path.
G2PagePlan? planG2Page(
  PageLayout layout, {
  required int pageIndex,
  required GlassDeviceProfile profile,
}) {
  if (!profile.capabilities.bitmaps ||
      profile.cellWidthPixels <= 0 ||
      profile.cellHeightPixels <= 0) {
    return null;
  }
  final cellW = profile.cellWidthPixels;
  final cellH = profile.cellHeightPixels;
  final canvasW = profile.metrics.columnCount * cellW;
  final rows = profile.metrics.rowCount;

  final elements = layout.elementsOnPage(pageIndex)
    ..sort(
      (a, b) => a.rect.row != b.rect.row
          ? a.rect.row.compareTo(b.rect.row)
          : a.rect.column.compareTo(b.rect.column),
    );

  // Decision pages stay on the proven text path until in-place updates on
  // image pages are qualified on hardware (CALIBRATION.md P23): focus moves
  // must never rebuild a page full of images.
  if (elements.any(
    (e) => e.kind == LayoutElementKind.choice || e.decisionId != null,
  )) {
    return null;
  }

  // 1. Choose the figures and pictures that get image containers, in
  // document order, with the pixel box each one occupies.
  final placed = <_Placed>[];
  var imageSlots = 0;
  for (final element in elements) {
    final box = _imageBox(element, cellW, cellH, canvasW);
    if (box == null) {
      continue;
    }
    final slots = box.width > _maxImageWidth ? 2 : 1;
    if (imageSlots + slots > _maxImages) {
      continue; // Degrades to its text fallback.
    }
    // A figure that cannot be drawn keeps its text fallback. Pictures are
    // not painted here: that would decode them on the calling isolate, and
    // the parser already bounded their bytes and size.
    final figure = element.figure;
    if (figure != null &&
        rasterizeHudFigure(
              kind: element.kind,
              figure: figure,
              width: box.width > _maxImageWidth * 2
                  ? _maxImageWidth * 2
                  : box.width,
              height: box.height,
            ) ==
            null) {
      continue;
    }
    placed.add(box);
    imageSlots += slots;
  }
  if (placed.isEmpty) {
    return null;
  }
  final figureIds = <String>{for (final p in placed) p.element.elementId};

  // 2. Image containers.
  final images = <G2PlannedImage>[];
  for (final box in placed) {
    final width = box.width;
    final parts = width > _maxImageWidth ? 2 : 1;
    final partWidth = parts == 1 ? width : (width + 1) ~/ 2;
    for (var part = 0; part < parts; part++) {
      final sliceX = part * partWidth;
      final w = part == parts - 1 ? width - sliceX : partWidth;
      final index = images.length + 1;
      images.add(
        G2PlannedImage(
          container: G2ImageContainer(
            containerId: 10 + index,
            name: 'hud-i$index',
            x: box.x + sliceX,
            y: box.y,
            width: w,
            height: box.height,
          ),
          element: box.element,
          figureWidth: width,
          sliceX: sliceX,
        ),
      );
    }
  }

  // 3. Text containers in row bands, never overlapping an image.
  final textElements = <LayoutElement>[
    for (final e in elements)
      if (!figureIds.contains(e.elementId) && g2ElementTextLines(e).isNotEmpty)
        e,
  ];
  final footer = layout.footerText;
  final hasFooter = footer != null && footer.isNotEmpty;
  final contentRows = hasFooter ? rows - 1 : rows;

  // Image column intervals per row, as a key for banding.
  List<(int, int)> imageSpansAt(int row) {
    final spans = <(int, int)>[];
    for (final image in images) {
      final c = image.container;
      final top = c.y ~/ cellH;
      final bottom = (c.y + c.height + cellH - 1) ~/ cellH;
      if (row >= top && row < bottom) {
        spans.add((c.x, c.x + c.width));
      }
    }
    spans.sort((a, b) => a.$1.compareTo(b.$1));
    return spans;
  }

  final texts = <G2TextContainer>[G2TextContainer.eventCapture];
  var nextTextId = 1;
  bool addText(int x, int y, int width, int height, String content) {
    if (content.trim().isEmpty) {
      return true;
    }
    if (nextTextId > _maxTexts) {
      return false;
    }
    texts.add(
      G2TextContainer(
        containerId: nextTextId,
        name: 'hud-t$nextTextId',
        x: x,
        y: y,
        width: width,
        height: height,
        content: content,
      ),
    );
    nextTextId++;
    return true;
  }

  var row = 0;
  while (row < contentRows) {
    final key = imageSpansAt(row).toString();
    var end = row + 1;
    while (end < contentRows && imageSpansAt(end).toString() == key) {
      end++;
    }
    final spans = imageSpansAt(row);
    // Free horizontal spans of this band.
    final free = <(int, int)>[];
    var cursor = 0;
    for (final (start, stop) in spans) {
      if (start > cursor) {
        free.add((cursor, start));
      }
      if (stop > cursor) {
        cursor = stop;
      }
    }
    if (cursor < canvasW) {
      free.add((cursor, canvasW));
    }
    for (final (start, stop) in free) {
      final inside = <LayoutElement>[
        for (final e in textElements)
          if (e.rect.row >= row &&
              e.rect.row < end &&
              e.rect.column * cellW >= start &&
              e.rect.column * cellW < stop)
            e,
      ];
      if (inside.isEmpty) {
        continue;
      }
      final content = _bandText(inside, row, end);
      if (!addText(start, row * cellH, stop - start, (end - row) * cellH,
          content)) {
        return null;
      }
    }
    row = end;
  }
  if (hasFooter) {
    final indicator = layout.pageCount > 1
        ? '  ${pageIndex + 1}/${layout.pageCount}'
        : '';
    if (!addText(0, contentRows * cellH, canvasW, cellH, '$footer$indicator')) {
      return null;
    }
  }
  if (texts.length + images.length > 12) {
    return null;
  }
  return G2PagePlan(
    texts: List<G2TextContainer>.unmodifiable(texts),
    images: List<G2PlannedImage>.unmodifiable(images),
  );
}

/// One image box of a plan: the element and the pixel rect of its
/// container(s), before any split at 288 px.
final class _Placed {
  const _Placed(this.element, this.x, this.y, this.width, this.height);

  final LayoutElement element;
  final int x;
  final int y;
  final int width;
  final int height;
}

/// The pixel box of [element]'s image container(s), or null when it is not a
/// figure or picture the planner rasterizes (or is too small for a
/// container).
_Placed? _imageBox(LayoutElement element, int cellW, int cellH, int canvasW) {
  final figure = element.figure;
  final picture = element.image;
  final isFigure = figure != null && isRasterFigureKind(element.kind);
  final isPicture = element.kind == LayoutElementKind.image && picture != null;
  if (!isFigure && !isPicture) {
    return null;
  }
  final x = element.rect.column * cellW;
  final y = element.rect.row * cellH;
  var width = isFigure
      ? _figureWidth(element, cellW)
      : element.rect.columnSpan * cellW;
  if (x + width > canvasW) {
    width = canvasW - x;
  }
  var height = element.rect.rowSpan * cellH;
  if (height > _maxImageHeight) {
    height = _maxImageHeight;
  }
  // A QR code is square: its container never spends width it cannot use
  // (and never a second image slot).
  if (isFigure && element.kind == LayoutElementKind.qr && width > height) {
    width = height;
  }
  if (height < _minImageSide || width < _minImageSide) {
    return null;
  }
  if (isFigure) {
    return _Placed(element, x, y, width, height);
  }
  // A picture: contain sizes the container to the fitted picture, centered
  // in its rect; cover fills the rect.
  if (picture!.fit == HudImageFit.cover) {
    return _Placed(element, x, y, width, height);
  }
  final fitted = fitHudImageSize(
    srcWidth: picture.source.width,
    srcHeight: picture.source.height,
    boxWidth: width,
    boxHeight: height,
    fit: HudImageFit.contain,
  );
  final fittedWidth = math.max(fitted.width, _minImageSide);
  final fittedHeight = math.max(fitted.height, _minImageSide);
  return _Placed(
    element,
    x + (width - fittedWidth) ~/ 2,
    y + (height - fittedHeight) ~/ 2,
    fittedWidth,
    fittedHeight,
  );
}

/// Pixel width a figure's raster uses. A `stat` without a trend is a label
/// and a number: it never needs more than one image container, so it is
/// capped at 288 px instead of spending a second container on empty space.
int _figureWidth(LayoutElement element, int cellW) {
  final width = element.rect.columnSpan * cellW;
  if (element.kind == LayoutElementKind.stat &&
      (element.figure?.trend.length ?? 0) < 2 &&
      width > _maxImageWidth) {
    return _maxImageWidth;
  }
  return width;
}

/// A string that changes whenever the pixels painted for [element] could.
String _elementContentKey(LayoutElement element) {
  final picture = element.image;
  if (element.kind == LayoutElementKind.image && picture != null) {
    return 'img:${element.text ?? ''}:${picture.contentKey}';
  }
  final f = element.figure;
  if (f == null) {
    return element.kind.name;
  }
  return <String>[
    element.kind.name,
    f.label ?? '',
    f.value ?? '',
    f.unit ?? '',
    f.delta ?? '',
    f.trend.join(','),
    for (final s in f.series) '${s.name ?? ''}=${s.points.join(',')}',
    for (final b in f.bars) '${b.label}=${b.value}',
    f.orientation?.name ?? '',
    f.xLabel ?? '',
    f.yLabel ?? '',
    '${f.number}|${f.min}|${f.max}|${f.thresholds.join(',')}',
    for (final e in f.events) e.key,
    for (final s in f.spans) s.key,
    '${f.windowStart}|${f.windowEnd}|${f.now}',
    f.startLabel ?? '',
    f.endLabel ?? '',
    f.qrData ?? '',
  ].join('|');
}

/// The lines of [elements] for rows [top]..[bottom), each element starting
/// at its own row so vertical rhythm survives.
String _bandText(List<LayoutElement> elements, int top, int bottom) {
  final lines = List<String>.filled(bottom - top, '', growable: true);
  for (final element in elements) {
    final elementLines = g2ElementTextLines(element);
    for (var i = 0; i < elementLines.length && i < element.rect.rowSpan; i++) {
      final r = element.rect.row - top + i;
      if (r < 0 || r >= lines.length) {
        continue;
      }
      lines[r] = lines[r].isEmpty ? elementLines[i] : '${lines[r]} ${elementLines[i]}';
    }
  }
  while (lines.isNotEmpty && lines.last.isEmpty) {
    lines.removeLast();
  }
  return lines.join('\n');
}

/// The 4-bit BMP for every image of [plan], in order. Each figure or
/// picture is painted once at its full width; a figure split across two
/// containers sends one slice to each. A figure that fails to paint yields a
/// blank image rather than a missing one, so container order stays intact. A
/// picture that fails to decode paints its alt text.
List<Uint8List> buildG2PlanBitmaps(G2PagePlan plan) {
  final painted = <String, Uint8List?>{};
  return <Uint8List>[
    for (final image in plan.images)
      _sliceBitmap(
        painted.putIfAbsent(
          image.prepainted != null
              ? 'pre:${image.container.containerId}'
              : '${image.element.elementId}@${image.figureWidth}x'
                    '${image.container.height}',
          () => _paint(image),
        ),
        image,
      ),
  ];
}

/// Paints one planned image's full canvas: a picture through the image
/// raster (decode, fit, dither), a figure through the figure raster.
Uint8List? _paint(G2PlannedImage image) {
  final prepainted = image.prepainted;
  if (prepainted != null) {
    return prepainted;
  }
  final element = image.element;
  final picture = element.image;
  if (element.kind == LayoutElementKind.image && picture != null) {
    return rasterizeHudImage(
      image: picture,
      alt: element.text ?? '',
      width: image.figureWidth,
      height: image.container.height,
    );
  }
  return rasterizeHudFigure(
    kind: element.kind,
    figure: element.figure!,
    width: image.figureWidth,
    height: image.container.height,
  );
}

Uint8List _sliceBitmap(Uint8List? levels, G2PlannedImage image) {
  final c = image.container;
  final grayscale = List<int>.filled(c.width * c.height, 0);
  if (levels != null) {
    for (var y = 0; y < c.height; y++) {
      final source = y * image.figureWidth + image.sliceX;
      for (var x = 0; x < c.width; x++) {
        grayscale[y * c.width + x] = levels[source + x] * 17;
      }
    }
  }
  return G2Bitmap.build4Bit(width: c.width, height: c.height, grayscale: grayscale);
}
