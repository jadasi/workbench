/// The shared HUD compiler: semantic [HudDocument] -> physical [PageLayout].
///
/// One compiler, parameterized by [GlassDeviceProfile], sits between the
/// arbiter and every driver. It owns wrapping, paging, selection windows,
/// truncation, and gesture-binding emission, so drivers stay thin executors
/// and capability gaps degrade before the wire.
///
/// Pure Dart, no Flutter imports.
library;

import 'glass_capabilities.dart';
import 'glass_gesture.dart';
import 'hud_document.dart';
import 'page_layout.dart';

/// Wraps [text] into lines of at most [maxCells] cells, honoring explicit
/// newlines and word boundaries. Words longer than the limit are hard-split
/// at the cell boundary and glued to the following fragment (no inserted
/// space).
///
/// Top-level so device adapters (and the G2 full-page path during migration)
/// can reuse the exact same wrapping decisions.
List<String> wrapTextCells(String text, int maxCells, GlyphMetrics metrics) {
  if (maxCells <= 0) {
    return const [];
  }
  final lines = <String>[];
  for (final paragraph in text.split('\n')) {
    if (paragraph.isEmpty) {
      lines.add('');
      continue;
    }
    // Tokenize: hard-split over-long words, marking continuation fragments
    // so they glue without a space.
    final tokens = <_Token>[];
    for (final word in paragraph.split(' ')) {
      if (word.isEmpty) {
        continue;
      }
      var rest = word;
      var first = true;
      while (metrics.textWidthCells(rest) > maxCells) {
        final head = _fitPrefix(rest, maxCells, metrics);
        tokens.add(_Token(head, glue: !first));
        rest = rest.substring(head.length);
        first = false;
      }
      if (rest.isNotEmpty) {
        tokens.add(_Token(rest, glue: !first));
      }
    }
    // Greedy word packing.
    final current = StringBuffer();
    var currentWidth = 0;
    for (final token in tokens) {
      final separator = token.glue && currentWidth > 0 ? 0 : 1;
      final tokenWidth = metrics.textWidthCells(token.text);
      if (currentWidth == 0) {
        current.write(token.text);
        currentWidth = tokenWidth;
      } else if (currentWidth + separator + tokenWidth <= maxCells) {
        if (separator == 1) {
          current.write(' ');
        }
        current.write(token.text);
        currentWidth += separator + tokenWidth;
      } else {
        lines.add(current.toString());
        current
          ..clear()
          ..write(token.text);
        currentWidth = tokenWidth;
      }
    }
    if (currentWidth > 0) {
      lines.add(current.toString());
    }
  }
  return lines;
}

final class _Token {
  const _Token(this.text, {required this.glue});

  final String text;
  final bool glue;
}

String _fitPrefix(String value, int maxCells, GlyphMetrics metrics) {
  var end = 1;
  var width = metrics.textWidthCells(value.substring(0, 1));
  while (end < value.length) {
    final nextWidth =
        width + metrics.textWidthCells(value.substring(end, end + 1));
    if (nextWidth > maxCells) {
      break;
    }
    width = nextWidth;
    end += 1;
  }
  return value.substring(0, end);
}

/// Compiles semantic documents into physical page layouts.
final class HudCompiler {
  const HudCompiler({required this.profile});

  final GlassDeviceProfile profile;

  /// Compiles [document]. [now] anchors TTL expiry and the layout id; pass a
  /// fixed value in tests for deterministic output.
  ///
  /// Never throws for content that passed [HudDocument.validate]: structures
  /// the device cannot render are degraded (paged, windowed, or truncated
  /// with an ellipsis marker) according to [GlassCapabilities].
  PageLayout compile(HudDocument document, {DateTime? now}) {
    final clock = now ?? DateTime.now();
    final metrics = profile.resolveGlyphMetrics();
    final columns = profile.metrics.columnCount;
    final rows = profile.metrics.rowCount;
    final paging = profile.capabilities.paging;

    final elements = <LayoutElement>[];
    final bindings = <GestureBinding>[];
    // Zero-based visible page index; pageCount is the total count.
    var pageIndex = 0;
    var pageCount = 1;
    var cursor = 0;
    String? focusElementId;
    String? interactiveElementId;
    var hasInteractive = false;

    void newPage() {
      pageIndex += 1;
      pageCount += 1;
      cursor = 0;
    }

    int availableRows() => rows - cursor;

    /// Ensures [needed] rows are available, breaking to a new page when the
    /// device supports paging. Returns false when the content must be
    /// truncated instead.
    bool reserve(int needed) {
      if (availableRows() >= needed) {
        return true;
      }
      if (paging && needed <= rows) {
        newPage();
        return true;
      }
      return false;
    }

    void addTextElement(
      String elementId,
      List<String> lines, {
      bool truncated = false,
    }) {
      elements.add(
        LayoutElement(
          elementId: elementId,
          kind: LayoutElementKind.text,
          rect: CellRect(
            column: 0,
            row: cursor,
            columnSpan: columns,
            rowSpan: lines.length,
          ),
          pageIndex: pageIndex,
          text: lines.join('\n'),
          truncated: truncated,
        ),
      );
      cursor += lines.length;
    }

    for (var blockIndex = 0; blockIndex < document.blocks.length;
        blockIndex++) {
      final block = document.blocks[blockIndex];
      final isLast = blockIndex == document.blocks.length - 1;

      switch (block) {
        case HudTextBlock():
          final lines = wrapTextCells(block.text, columns, metrics);
          var lineIndex = 0;
          while (lineIndex < lines.length) {
            var space = availableRows();
            if (space <= 0) {
              if (!paging) {
                break;
              }
              newPage();
              space = rows;
            }
            final take =
                space < lines.length - lineIndex ? space : lines.length - lineIndex;
            final chunk = lines.sublist(lineIndex, lineIndex + take);
            final hasMore = lineIndex + take < lines.length;
            addTextElement(
              block.elementId.value,
              hasMore ? _ellipsizeLast(chunk, columns, metrics) : chunk,
              truncated: hasMore,
            );
            lineIndex += take;
            if (hasMore && !paging) {
              break;
            }
          }

        case HudKeyValueBlock():
          final labelWidth = block.entries
              .map((entry) => metrics.textWidthCells(entry.label))
              .fold<int>(0, (a, b) => a > b ? a : b)
              .clamp(1, 16);
          final valueWidth = columns - labelWidth - 1;
          final subRows = <LayoutSubRow>[];
          var anyWrapped = false;
          for (final entry in block.entries) {
            final valueLines =
                wrapTextCells(entry.value, valueWidth, metrics);
            if (valueLines.length > 1) {
              anyWrapped = true;
            }
            subRows.add(
              LayoutSubRow(
                itemId: entry.label,
                label: entry.label,
                value: valueLines.first,
              ),
            );
          }
          final needed = subRows.length;
          if (!reserve(needed)) {
            final space = availableRows();
            if (space <= 0) {
              break;
            }
            elements.add(
              LayoutElement(
                elementId: block.elementId.value,
                kind: LayoutElementKind.keyValues,
                rect: CellRect(
                  column: 0,
                  row: cursor,
                  columnSpan: columns,
                  rowSpan: space,
                ),
                pageIndex: pageIndex,
                subRows: subRows.take(space).toList(growable: false),
                truncated: true,
              ),
            );
            cursor += space;
            break;
          }
          elements.add(
            LayoutElement(
              elementId: block.elementId.value,
              kind: LayoutElementKind.keyValues,
              rect: CellRect(
                column: 0,
                row: cursor,
                columnSpan: columns,
                rowSpan: needed,
              ),
              pageIndex: pageIndex,
              subRows: subRows,
              truncated: anyWrapped,
            ),
          );
          cursor += needed;

        case HudStatusBlock():
          if (!reserve(1)) {
            break;
          }
          elements.add(
            LayoutElement(
              elementId: block.elementId.value,
              kind: LayoutElementKind.status,
              rect: CellRect(
                column: 0,
                row: cursor,
                columnSpan: columns,
                rowSpan: 1,
              ),
              pageIndex: pageIndex,
              text: block.label,
              status: _mapStatus(block.state),
            ),
          );
          cursor += 1;

        case HudProgressBlock():
          final needed = block.label == null ? 1 : 2;
          if (!reserve(needed)) {
            break;
          }
          elements.add(
            LayoutElement(
              elementId: block.elementId.value,
              kind: LayoutElementKind.progress,
              rect: CellRect(
                column: 0,
                row: cursor,
                columnSpan: columns,
                rowSpan: needed,
              ),
              pageIndex: pageIndex,
              text: block.label,
              progress: block.fraction,
            ),
          );
          cursor += needed;

        case HudListBlock():
          hasInteractive = true;
          interactiveElementId = block.elementId.value;
          focusElementId ??= block.elementId.value;
          final selectedIndex = block.selectedItemId == null
              ? 0
              : block.items.indexWhere(
                  (item) => item.itemId == block.selectedItemId,
                );
          final window = _selectionWindow(
            count: block.items.length,
            selectedIndex: selectedIndex,
            available: availableRows(),
            paging: paging,
          );
          if (window.space <= 0) {
            break;
          }
          final selected = block.selectedItemId ?? block.items.first.itemId;
          final subRows = <LayoutSubRow>[];
          for (
            var i = window.start;
            i < window.start + window.space && i < block.items.length;
            i++
          ) {
            final item = block.items[i];
            subRows.add(
              LayoutSubRow(
                itemId: item.itemId.value,
                label: item.text,
                selected: item.itemId == selected,
              ),
            );
          }
          elements.add(
            LayoutElement(
              elementId: block.elementId.value,
              kind: LayoutElementKind.list,
              rect: CellRect(
                column: 0,
                row: cursor,
                columnSpan: columns,
                rowSpan: window.space,
              ),
              pageIndex: pageIndex,
              subRows: subRows,
              focusItemId: selected.value,
              truncated: window.truncated,
            ),
          );
          cursor += window.space;

        case HudChoiceBlock():
        case HudConfirmBlock():
          hasInteractive = true;
          interactiveElementId = block.elementId.value;
          focusElementId ??= block.elementId.value;
          final String prompt;
          final List<HudChoiceOption> options;
          final String? selectedOptionValue;
          final String? decisionValue;
          if (block is HudConfirmBlock) {
            prompt = block.prompt;
            options = <HudChoiceOption>[
              HudChoiceOption(
                optionId:
                    HudElementId.parse('${block.elementId.value}-confirm'),
                label: block.confirmLabel,
              ),
              HudChoiceOption(
                optionId:
                    HudElementId.parse('${block.elementId.value}-cancel'),
                label: block.cancelLabel,
              ),
            ];
            selectedOptionValue = block.selectedOptionId?.value;
            decisionValue = block.decisionId;
          } else {
            final choice = block as HudChoiceBlock;
            prompt = choice.prompt;
            options = choice.options;
            selectedOptionValue = choice.selectedOptionId?.value;
            decisionValue = choice.decisionId;
          }
          final String selectedId;
          if (selectedOptionValue != null) {
            selectedId = selectedOptionValue;
          } else if (block is HudConfirmBlock) {
            // Safe decision default: focus cancels, so an accidental tap or
            // a timeout never confirms.
            selectedId = '${block.elementId.value}-cancel';
          } else {
            selectedId = options.first.optionId.value;
          }
          final promptLines = wrapTextCells(prompt, columns, metrics);
          if (!reserve(promptLines.length + 1)) {
            break;
          }
          addTextElement(
            '${block.elementId.value}-prompt',
            promptLines,
          );
          final window = _selectionWindow(
            count: options.length,
            selectedIndex: options.indexWhere(
              (option) => option.optionId.value == selectedId,
            ),
            available: availableRows(),
            paging: paging,
          );
          if (window.space <= 0) {
            break;
          }
          final subRows = <LayoutSubRow>[];
          for (
            var i = window.start;
            i < window.start + window.space && i < options.length;
            i++
          ) {
            final option = options[i];
            subRows.add(
              LayoutSubRow(
                itemId: option.optionId.value,
                label: option.label,
                selected: option.optionId.value == selectedId,
              ),
            );
          }
          elements.add(
            LayoutElement(
              elementId: block.elementId.value,
              kind: LayoutElementKind.choice,
              rect: CellRect(
                column: 0,
                row: cursor,
                columnSpan: columns,
                rowSpan: window.space,
              ),
              pageIndex: pageIndex,
              subRows: subRows,
              focusItemId: selectedId,
              decisionId: decisionValue,
              truncated: window.truncated,
            ),
          );
          cursor += window.space;

        case HudIconBlock():
          if (!reserve(1)) {
            break;
          }
          elements.add(
            LayoutElement(
              elementId: block.elementId.value,
              kind: LayoutElementKind.icon,
              rect: CellRect(
                column: 0,
                row: cursor,
                columnSpan: columns,
                rowSpan: 1,
              ),
              pageIndex: pageIndex,
              iconId: block.iconId,
            ),
          );
          cursor += 1;

        case HudDividerBlock():
          if (!reserve(1)) {
            break;
          }
          elements.add(
            LayoutElement(
              elementId: block.elementId.value,
              kind: LayoutElementKind.divider,
              rect: CellRect(
                column: 0,
                row: cursor,
                columnSpan: columns,
                rowSpan: 1,
              ),
              pageIndex: pageIndex,
            ),
          );
          cursor += 1;
      }

      // One blank separator row between blocks when space allows.
      if (!isLast && availableRows() > 1) {
        cursor += 1;
      }
    }

    // Gesture bindings. Element-scoped bindings take resolution priority
    // over global ones (see PageLayout.resolve).
    if (hasInteractive && profile.capabilities.choiceGestures) {
      bindings.add(
        GestureBinding(
          kind: GestureKind.swipeUp,
          action: LayoutAction.moveSelectionUp,
          targetElementId: interactiveElementId,
        ),
      );
      bindings.add(
        GestureBinding(
          kind: GestureKind.swipeDown,
          action: LayoutAction.moveSelectionDown,
          targetElementId: interactiveElementId,
        ),
      );
      bindings.add(
        GestureBinding(
          kind: GestureKind.singleTap,
          action: LayoutAction.selectFocused,
          targetElementId: interactiveElementId,
        ),
      );
    }
    if (pageCount > 1 && paging) {
      bindings.add(
        const GestureBinding(
          kind: GestureKind.swipeUp,
          action: LayoutAction.previousPage,
        ),
      );
      bindings.add(
        const GestureBinding(
          kind: GestureKind.swipeDown,
          action: LayoutAction.nextPage,
        ),
      );
    }
    if (profile.capabilities.choiceGestures) {
      bindings.add(
        const GestureBinding(
          kind: GestureKind.doubleTap,
          action: LayoutAction.dismiss,
        ),
      );
    }

    return PageLayout(
      layoutId:
          '${document.documentId}@${clock.toUtc().millisecondsSinceEpoch}',
      documentId: document.documentId,
      metrics: profile.metrics,
      pageCount: pageCount,
      elements: List.unmodifiable(elements),
      bindings: List.unmodifiable(bindings),
      focusElementId: focusElementId,
      expiresAt: document.ttl == null ? null : clock.add(document.ttl!),
      footerText: document.title,
    );
  }
}

LayoutStatusState _mapStatus(HudStatusState state) => switch (state) {
  HudStatusState.neutral => LayoutStatusState.neutral,
  HudStatusState.active => LayoutStatusState.active,
  HudStatusState.success => LayoutStatusState.success,
  HudStatusState.warning => LayoutStatusState.warning,
  HudStatusState.critical => LayoutStatusState.critical,
};

/// A visible window of items around the selection.
final class _SelectionWindow {
  const _SelectionWindow({
    required this.start,
    required this.space,
    required this.truncated,
  });

  final int start;
  final int space;
  final bool truncated;
}

_SelectionWindow _selectionWindow({
  required int count,
  required int selectedIndex,
  required int available,
  required bool paging,
}) {
  if (available <= 0) {
    return const _SelectionWindow(start: 0, space: 0, truncated: true);
  }
  final space = available.clamp(1, count);
  if (count <= space) {
    return _SelectionWindow(start: 0, space: count, truncated: false);
  }
  if (!paging) {
    return _SelectionWindow(start: 0, space: space, truncated: true);
  }
  final anchor = selectedIndex < 0 ? 0 : selectedIndex;
  final start = (anchor - space ~/ 2).clamp(0, count - space);
  return _SelectionWindow(start: start, space: space, truncated: true);
}

List<String> _ellipsizeLast(List<String> lines, int maxCells, GlyphMetrics metrics) {
  if (lines.isEmpty) {
    return lines;
  }
  final result = List<String>.of(lines);
  final last = result[result.length - 1];
  final budget = maxCells - 1;
  if (budget <= 0) {
    result[result.length - 1] = '...';
    return result;
  }
  var end = 0;
  var width = 0;
  while (end < last.length) {
    final nextWidth = width + metrics.textWidthCells(last.substring(end, end + 1));
    if (nextWidth > budget) {
      break;
    }
    width = nextWidth;
    end += 1;
  }
  result[result.length - 1] = '${last.substring(0, end)}...';
  return result;
}
