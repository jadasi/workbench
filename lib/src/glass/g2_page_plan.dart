/// Plans one compiled page as G2 text and image containers (Phase C2).
///
/// The text-only G2 path flattens a page into one full-screen text
/// container. When a page holds Tier 2 figures (`stat`, `spark`, `line`,
/// `bar`) the planner instead lays the page out the way the reference
/// gallery does: each figure gets image containers at its cell rect, and
/// the words around it go into text containers that never overlap an image
/// (CALIBRATION.md P4: images composite opaque over text).
///
/// Rules:
/// - Rows are grouped into bands that share the same image columns. A band
///   without images becomes one full-width text container; a band with
///   images gets one text container per free column span that holds text.
/// - A figure wider than 288 px is split into two image containers painted
///   from one canvas. Heights are capped at 144 px.
/// - At most four image containers. Figures that do not fit keep their text
///   fallback, in document order (design system §3 degradation step 4).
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

import 'dart:typed_data';

import '../protocol/g2_protocol.dart'
    show G2Bitmap, G2ImageContainer, G2TextContainer;
import 'g2_driver.dart' show g2ElementTextLines;
import 'glass_capabilities.dart';
import 'hud_figure_raster.dart';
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
  });

  final G2ImageContainer container;
  final LayoutElement element;
  final int figureWidth;
  final int sliceX;
}

/// A page as firmware containers. [texts] starts with the event-capture
/// container.
final class G2PagePlan {
  const G2PagePlan({required this.texts, required this.images});

  final List<G2TextContainer> texts;
  final List<G2PlannedImage> images;

  /// Geometry and identity of every container, without content. Two plans
  /// with the same shape can be applied as in-place updates instead of a
  /// page rebuild (when the hardware allows it).
  String get shapeKey => <String>[
    for (final t in texts)
      't${t.containerId}:${t.x},${t.y},${t.width},${t.height}',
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

  // 1. Choose the figures that get image containers, in document order.
  final figures = <LayoutElement>[];
  var imageSlots = 0;
  for (final element in elements) {
    final figure = element.figure;
    if (figure == null || !isRasterFigureKind(element.kind)) {
      continue;
    }
    final widthPx = _figureWidth(element, cellW);
    final heightPx = element.rect.rowSpan * cellH;
    if (heightPx < _minImageSide || widthPx < _minImageSide) {
      continue;
    }
    final slots = widthPx > _maxImageWidth ? 2 : 1;
    if (imageSlots + slots > _maxImages) {
      continue; // Degrades to its text fallback.
    }
    // A figure that cannot be drawn keeps its text fallback.
    if (rasterizeHudFigure(
          kind: element.kind,
          figure: figure,
          width: widthPx > _maxImageWidth * 2 ? _maxImageWidth * 2 : widthPx,
          height: heightPx > _maxImageHeight ? _maxImageHeight : heightPx,
        ) ==
        null) {
      continue;
    }
    figures.add(element);
    imageSlots += slots;
  }
  if (figures.isEmpty) {
    return null;
  }
  final figureIds = <String>{for (final f in figures) f.elementId};

  // 2. Image containers.
  final images = <G2PlannedImage>[];
  for (final element in figures) {
    final x = element.rect.column * cellW;
    final y = element.rect.row * cellH;
    var width = _figureWidth(element, cellW);
    if (x + width > canvasW) {
      width = canvasW - x;
    }
    var height = element.rect.rowSpan * cellH;
    if (height > _maxImageHeight) {
      height = _maxImageHeight;
    }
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
            x: x + sliceX,
            y: y,
            width: w,
            height: height,
          ),
          element: element,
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

/// The 4-bit BMP for every image of [plan], in order. Each figure is
/// painted once at its full width; a figure split across two containers
/// sends one slice to each. A figure that fails to paint yields a blank
/// image rather than a missing one, so container order stays intact.
List<Uint8List> buildG2PlanBitmaps(G2PagePlan plan) {
  final painted = <String, Uint8List?>{};
  return <Uint8List>[
    for (final image in plan.images)
      _sliceBitmap(
        painted.putIfAbsent(
          '${image.element.elementId}@${image.figureWidth}x'
              '${image.container.height}',
          () => rasterizeHudFigure(
            kind: image.element.kind,
            figure: image.element.figure!,
            width: image.figureWidth,
            height: image.container.height,
          ),
        ),
        image,
      ),
  ];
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
