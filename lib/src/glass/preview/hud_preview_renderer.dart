/// Renders compiled [PageLayout]s to monochrome pixel buffers and PNGs for
/// golden tests and design review — no hardware, no Flutter bindings.
///
/// The renderer is deliberately dumb: it draws what the layout says, using
/// the public-domain 8x8 preview font. Shape differences (not color) carry
/// state, mirroring the monochrome glass constraint.
///
/// Pure Dart, no Flutter imports.
library;

import 'dart:typed_data';

import '../page_layout.dart';
import 'png_encoder.dart';
import 'preview_font.dart';

/// A monochrome pixel buffer: one byte per pixel, 0 (ink) or 255 (paper).
final class PreviewImage {
  const PreviewImage({
    required this.width,
    required this.height,
    required this.pixels,
  });

  final int width;
  final int height;
  final Uint8List pixels;
}

/// Renders page layouts to preview PNGs.
final class HudPreviewRenderer {
  const HudPreviewRenderer({
    this.scale = 2,
    this.cellWidthPixels = 12,
    this.cellHeightPixels = 16,
  });

  /// Output magnification (glyph pixels are [scale]x[scale] blocks).
  final int scale;

  /// Cell geometry in unscaled pixels; must be at least 8x8 to fit glyphs.
  final int cellWidthPixels;
  final int cellHeightPixels;

  static const int _ink = 0;
  static const int _paper = 255;

  /// Renders [pageIndex] (default 0) of [layout] to a pixel buffer.
  PreviewImage renderPage(PageLayout layout, {int pageIndex = 0}) {
    assert(cellWidthPixels >= 8 && cellHeightPixels >= 8);
    final columns = layout.metrics.columnCount;
    final rows = layout.metrics.rowCount;
    final hasFooter = layout.footerText != null || layout.pageCount > 1;

    // Layout: 1-cell margin, border line, content grid, optional footer row.
    final totalCellsX = columns + 4;
    final totalCellsY = rows + (hasFooter ? 5 : 4);
    final width = totalCellsX * cellWidthPixels * scale;
    final height = totalCellsY * cellHeightPixels * scale;
    // Paper background; ink is 0.
    final pixels = Uint8List(width * height);
    for (var i = 0; i < pixels.length; i++) {
      pixels[i] = _paper;
    }

    final contentX = 2 * cellWidthPixels * scale;
    final contentY = 2 * cellHeightPixels * scale;
    final contentW = columns * cellWidthPixels * scale;
    final contentH = rows * cellHeightPixels * scale;

    void setPixel(int x, int y, int value) {
      if (x < 0 || y < 0 || x >= width || y >= height) {
        return;
      }
      pixels[y * width + x] = value;
    }

    void fillRect(int x, int y, int w, int h, int value) {
      for (var dy = 0; dy < h; dy++) {
        for (var dx = 0; dx < w; dx++) {
          setPixel(x + dx, y + dy, value);
        }
      }
    }

    // Border around the content area.
    final borderW = scale;
    fillRect(contentX - borderW, contentY - borderW, contentW + 2 * borderW, borderW, _ink);
    fillRect(contentX - borderW, contentY + contentH, contentW + 2 * borderW, borderW, _ink);
    fillRect(contentX - borderW, contentY - borderW, borderW, contentH + 2 * borderW, _ink);
    fillRect(contentX + contentW, contentY - borderW, borderW, contentH + 2 * borderW, _ink);

    int cellX(int column) => contentX + column * cellWidthPixels * scale;
    int cellY(int row) => contentY + row * cellHeightPixels * scale;

    /// Draws [text] starting at cell (column, row); when [invert] is true,
    /// the row band behind the text is filled with ink and glyphs are paper.
    void drawText(
      String text,
      int column,
      int row, {
      bool invert = false,
      int? maxColumns,
    }) {
      var value = text;
      final limit = maxColumns ?? columns - column;
      if (limit <= 0) {
        return;
      }
      if (value.runes.length > limit) {
        final kept = String.fromCharCodes(value.runes.take(limit - 1));
        value = '$kept.';
      }
      if (invert) {
        fillRect(
          cellX(column),
          cellY(row),
          limit * cellWidthPixels * scale,
          cellHeightPixels * scale,
          _ink,
        );
      }
      var cursor = column;
      for (final rune in value.runes) {
        _drawGlyph(
          rune,
          cellX(cursor),
          cellY(row) + ((cellHeightPixels - 8) * scale) ~/ 2,
          invert ? _paper : _ink,
          setPixel,
        );
        cursor += 1;
      }
    }

    void drawGlyphBlock(String glyph, int column, int row, {bool invert = false}) {
      _drawGlyph(
        glyph.runes.first,
        cellX(column) + ((cellWidthPixels - 8) * scale) ~/ 2,
        cellY(row) + ((cellHeightPixels - 8) * scale) ~/ 2,
        invert ? _paper : _ink,
        setPixel,
      );
    }

    // Elements.
    for (final element in layout.elementsOnPage(pageIndex)) {
      final row = element.rect.row;
      switch (element.kind) {
        case LayoutElementKind.text:
        case LayoutElementKind.header:
        case LayoutElementKind.badge:
        case LayoutElementKind.footer:
        case LayoutElementKind.stat:
        case LayoutElementKind.spark:
        case LayoutElementKind.line:
        case LayoutElementKind.bar:
          final lines = (element.text ?? '').split('\n');
          for (var i = 0; i < lines.length; i++) {
            drawText(lines[i], element.rect.column, row + i);
          }
        case LayoutElementKind.keyValues:
          var labelWidth = 0;
          for (final subRow in element.subRows) {
            if (subRow.label.length > labelWidth) {
              labelWidth = subRow.label.length;
            }
          }
          labelWidth = labelWidth.clamp(1, 16);
          for (var i = 0; i < element.subRows.length; i++) {
            final subRow = element.subRows[i];
            drawText(subRow.label, element.rect.column, row + i);
            drawText(
              subRow.value ?? '',
              element.rect.column + labelWidth + 1,
              row + i,
            );
          }
        case LayoutElementKind.status:
          _drawStatusMarker(
            element.status ?? LayoutStatusState.neutral,
            element.rect.column,
            row,
            drawGlyphBlock,
            fillRect,
            cellX,
            cellY,
          );
          drawText(
            element.text ?? '',
            element.rect.column + 2,
            row,
          );
        case LayoutElementKind.progress:
          final hasLabel = element.text != null && element.text!.isNotEmpty;
          if (hasLabel) {
            drawText(element.text!, element.rect.column, row);
          }
          final barRow = row + (hasLabel ? 1 : 0);
          final percent = ((element.progress ?? 0) * 100).round();
          final trackCells =
              (columns - element.rect.column - '$percent%'.length - 2)
                  .clamp(4, 24);
          final filled = ((element.progress ?? 0) * trackCells).round();
          // Track outline.
          final trackX = cellX(element.rect.column);
          final trackY = cellY(barRow);
          final trackW = trackCells * cellWidthPixels * scale;
          final trackH = cellHeightPixels * scale;
          _outlineRect(trackX, trackY, trackW, trackH, _ink, fillRect);
          if (filled > 0) {
            fillRect(
              trackX + scale,
              trackY + scale,
              filled * cellWidthPixels * scale - scale,
              trackH - 2 * scale,
              _ink,
            );
          }
          drawText('$percent%', element.rect.column + trackCells + 1, barRow);
        case LayoutElementKind.list:
        case LayoutElementKind.choice:
          // Fixed decision frame (design system §5.3, §6): the prompt
          // rides in the frame element's text above the stacked answers;
          // the selected row carries the text-path cursor.
          final promptLines =
              (element.text == null || element.text!.isEmpty)
                  ? const <String>[]
                  : element.text!.split('\n');
          var answerRow = row;
          for (final promptLine in promptLines) {
            drawText(promptLine, element.rect.column, answerRow);
            answerRow += 1;
          }
          for (var i = 0; i < element.subRows.length; i++) {
            final subRow = element.subRows[i];
            if (subRow.selected) {
              drawText('> ${subRow.label}', element.rect.column, answerRow + i, invert: true);
            } else {
              drawText('  ${subRow.label}', element.rect.column, answerRow + i);
            }
          }
          if (element.truncated && element.subRows.isNotEmpty) {
            // Mark that the window hides more items.
            final lastRow = answerRow + element.subRows.length - 1;
            drawText(
              '...',
              columns - 3,
              lastRow,
            );
          }
        case LayoutElementKind.icon:
          final iconId = element.iconId ?? '';
          drawGlyphBlock(
            iconId.isNotEmpty ? iconId[0].toUpperCase() : '?',
            element.rect.column,
            row,
          );
          if (iconId.isNotEmpty) {
            drawText(iconId, element.rect.column + 2, row);
          }
        case LayoutElementKind.divider:
          fillRect(
            cellX(element.rect.column),
            cellY(row) + (cellHeightPixels * scale) ~/ 2,
            element.rect.columnSpan * cellWidthPixels * scale,
            scale,
            _ink,
          );
        case LayoutElementKind.image:
          _outlineRect(
            cellX(element.rect.column),
            cellY(row),
            element.rect.columnSpan * cellWidthPixels * scale,
            element.rect.rowSpan * cellHeightPixels * scale,
            _ink,
            fillRect,
          );
      }
    }

    // Footer row: title + page indicator (one cell below the border).
    if (hasFooter) {
      final footerRow = rows + 2;
      if (layout.footerText != null && layout.footerText!.isNotEmpty) {
        drawText(layout.footerText!, 0, footerRow);
      }
      if (layout.pageCount > 1) {
        final indicator = '${pageIndex + 1}/${layout.pageCount}';
        drawText(
          indicator,
          columns - indicator.length,
          footerRow,
        );
      }
    }

    return PreviewImage(width: width, height: height, pixels: pixels);
  }

  /// Renders [pageIndex] (default 0) of [layout] as PNG bytes.
  Uint8List renderPng(PageLayout layout, {int pageIndex = 0}) {
    final image = renderPage(layout, pageIndex: pageIndex);
    return encodeGrayscalePng(
      width: image.width,
      height: image.height,
      pixels: image.pixels,
    );
  }

  void _drawGlyph(
    int rune,
    int x,
    int y,
    int value,
    void Function(int, int, int) setPixel,
  ) {
    if (rune < 0 || rune >= kFont8x8GlyphCount) {
      rune = 0x3F; // '?'
    }
    final base = rune * kFont8x8Height;
    for (var row = 0; row < kFont8x8Height; row++) {
      final byte = kFont8x8Basic[base + row];
      for (var column = 0; column < 8; column++) {
        // Font rows are stored LSB-first (bit 0 = leftmost pixel); blitting
        // MSB-first mirrors every glyph.
        if ((byte & (1 << column)) != 0) {
          setPixel(x + column * scale, y + row * scale, value);
          if (scale > 1) {
            // Fill the scale block.
            for (var dy = 1; dy < scale; dy++) {
              for (var dx = 1; dx < scale; dx++) {
                setPixel(x + column * scale + dx, y + row * scale + dy, value);
              }
            }
          }
        }
      }
    }
  }

  void _drawStatusMarker(
    LayoutStatusState state,
    int column,
    int row,
    void Function(String, int, int, {bool invert}) drawGlyphBlock,
    void Function(int, int, int, int, int) fillRect,
    int Function(int) cellX,
    int Function(int) cellY,
  ) {
    switch (state) {
      case LayoutStatusState.neutral:
        _outlineRect(
          cellX(column),
          cellY(row) + 2 * scale,
          8 * scale,
          8 * scale,
          _ink,
          fillRect,
        );
      case LayoutStatusState.active:
        fillRect(cellX(column) + 2 * scale, cellY(row) + 2 * scale, 8 * scale, 8 * scale, _ink);
      case LayoutStatusState.success:
        drawGlyphBlock('+', column, row);
      case LayoutStatusState.warning:
        drawGlyphBlock('!', column, row);
      case LayoutStatusState.critical:
        fillRect(cellX(column), cellY(row), cellWidthPixels * scale, cellHeightPixels * scale, _ink);
        drawGlyphBlock('!', column, row, invert: true);
    }
  }

  void _outlineRect(
    int x,
    int y,
    int w,
    int h,
    int value,
    void Function(int, int, int, int, int) fillRect,
  ) {
    fillRect(x, y, w, scale, value);
    fillRect(x, y + h - scale, w, scale, value);
    fillRect(x, y, scale, h, value);
    fillRect(x + w - scale, y, scale, h, value);
  }
}
