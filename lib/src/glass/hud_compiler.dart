/// The shared HUD compiler: semantic [HudDocument] -> physical [PageLayout].
///
/// One compiler, parameterized by [GlassDeviceProfile], sits between the
/// arbiter and every driver. It owns wrapping, paging, selection windows,
/// truncation, and gesture-binding emission, so drivers stay thin executors
/// and capability gaps degrade before the wire.
///
/// Containers compose (design system §5.4): stack and card children render
/// sequentially, tiles degrade to stack order until the image-container
/// workstream lands, and rows pack their two children into side-by-side
/// column bands (B0c convergence).
///
/// Gesture bindings follow the §6 v3.1 model in one of two capability-gated
/// branches: hold = focus on surfaces with proven hold delivery, swipe =
/// focus cycling everywhere else.
///
/// Pure Dart, no Flutter imports.
library;

import 'glass_capabilities.dart';
import 'glass_gesture.dart';
import 'hud_document.dart';
import 'page_layout.dart';
import 'seed.dart' show seedDocumentId, seedElementPrefix;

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

/// Footer hint on a surface whose agent added hold-menu items.
const String hudMenuHint = 'hold more';

/// The home widget panel: the right two thirds of the pixel home screen
/// (348 px of 576, seven firmware rows above the footer).
const int homePanelColumns = 29;
const int homePanelRows = 7;

/// Compiles semantic documents into physical page layouts.
final class HudCompiler {
  const HudCompiler({required this.profile, this.blockSeparators = true});

  final GlassDeviceProfile profile;

  /// Whether a blank row separates top-level blocks when there is room.
  final bool blockSeparators;

  /// Compiles [document]. [now] anchors TTL expiry and the layout id; pass a
  /// fixed value in tests for deterministic output.
  ///
  /// Never throws for content that passed [HudDocument.validate]: structures
  /// the device cannot render are degraded (paged, windowed, or truncated
  /// with an ellipsis marker) according to [GlassCapabilities].
  PageLayout compile(HudDocument document, {DateTime? now}) {
    final clock = now ?? DateTime.now();
    if (profile.capabilities.rasterSeed &&
        document.documentId == seedDocumentId) {
      final split = _compileHome(document, clock);
      if (split != null) {
        return split;
      }
    }
    final packed = _compile(document, clock, keepSeparators: false);
    if (packed.pageCount <= 1) {
      // A document that fits on one page packs tight: dropping a separator
      // to avoid a second page beats keeping the rhythm.
      return packed;
    }
    // Already paged: keep every separator row, breaking to a new page when
    // only the separator would fit, so each page reads the same way.
    return _compile(document, clock, keepSeparators: true);
  }

  /// Splits the seed into its column and the widget panel. Null when no
  /// widget is showing.
  PageLayout? _compileHome(HudDocument document, DateTime clock) {
    bool isChrome(HudBlock block) =>
        block.elementId.value.startsWith(seedElementPrefix);
    final widget = <HudBlock>[
      for (final block in document.blocks)
        if (!isChrome(block)) block,
    ];
    if (widget.isEmpty) {
      return null;
    }
    HudDocument part(List<HudBlock> blocks) => HudDocument(
      documentId: seedDocumentId,
      priority: document.priority,
      nonce: document.nonce,
      blocks: blocks,
    );
    final chrome = _compile(
      part(<HudBlock>[
        for (final block in document.blocks)
          if (isChrome(block)) block,
      ]),
      clock,
      keepSeparators: false,
    );
    final panel = HudCompiler(
      profile: GlassDeviceProfile(
        deviceId: profile.deviceId,
        displayName: profile.displayName,
        metrics: const DeviceMetrics(
          columnCount: homePanelColumns,
          rowCount: homePanelRows,
        ),
        capabilities: profile.capabilities,
        cellWidthPixels: profile.cellWidthPixels,
        cellHeightPixels: profile.cellHeightPixels,
      ),
      blockSeparators: false,
    )._compile(part(widget), clock, keepSeparators: false);
    final status = chrome.elements.where((e) => e.elementId != _seedFooterId);
    final below = status.fold<int>(
      0,
      (row, e) => e.rect.endRow > row ? e.rect.endRow : row,
    );
    var end = below;
    final stacked = <LayoutElement>[
      for (final e in panel.elementsOnPage(0))
        _moved(e, below + e.rect.row),
    ];
    for (final e in stacked) {
      if (e.rect.endRow > end) end = e.rect.endRow;
    }
    return PageLayout(
      layoutId: chrome.layoutId,
      documentId: chrome.documentId,
      metrics: chrome.metrics,
      // A widget that needs a second page is too tall for the home screen.
      pageCount: panel.pageCount,
      elements: List.unmodifiable(<LayoutElement>[
        ...status,
        ...stacked,
        for (final e in chrome.elements)
          if (e.elementId == _seedFooterId) _moved(e, end),
      ]),
      bindings: chrome.bindings,
      expiresAt: chrome.expiresAt,
      panel: panel,
    );
  }

  static const String _seedFooterId = '${seedElementPrefix}footer';

  static LayoutElement _moved(LayoutElement e, int row) => LayoutElement(
    elementId: e.elementId,
    kind: e.kind,
    rect: CellRect(
      column: e.rect.column,
      row: row,
      columnSpan: e.rect.columnSpan,
      rowSpan: e.rect.rowSpan,
    ),
    pageIndex: 0,
    text: e.text,
    subRows: e.subRows,
    status: e.status,
    progress: e.progress,
    iconId: e.iconId,
    statusIcons: e.statusIcons,
    figure: e.figure,
    image: e.image,
    agent: e.agent,
    truncated: e.truncated,
  );

  PageLayout _compile(
    HudDocument document,
    DateTime clock, {
    required bool keepSeparators,
  }) {
    // Decision pre-pass (design system §6): the fixed decision frame always
    // shows the agent and a countdown, and the header status strip carries
    // the high-risk tag. Only documents that contain a decision block get a
    // countdown; a plain expiring document keeps its ttl as pure page
    // lifecycle.
    final decisionStatus = _decisionStatusText(document);
    // The decision block's own TTL is the effective deadline when present:
    // the countdown shown in the frame must match when the arbiter actually
    // expires the decision (design system §6: timeout means cancel).
    final decisionDeadline = _decisionDeadline(document);
    final effectiveTtl = decisionDeadline ?? document.ttl;
    // A driver that draws the title on the last grid row needs that row
    // kept free, or the last content row of every page is lost under it.
    // A surface with agent menu items says so in its footer (contract
    // revision 12): "hold more" tells the wearer the hold menu has options.
    final title = document.menuItems.isEmpty
        ? document.title
        : [
            if (document.title != null && document.title!.isNotEmpty)
              document.title!,
            hudMenuHint,
          ].join(' · ');
    final reservedRows = profile.capabilities.titleFooterRow &&
            title != null &&
            title.isNotEmpty
        ? 1
        : 0;
    final run = _CompileRun(
      profile: profile,
      decisionStatus: decisionStatus,
      reservedRows: reservedRows,
    );

    final blocks = document.blocks;
    for (var blockIndex = 0; blockIndex < blocks.length; blockIndex++) {
      run.compileBlock(blocks[blockIndex], 0, run.columns);
      // One blank separator row between top-level blocks when space allows.
      if (blockSeparators &&
          blockIndex != blocks.length - 1 &&
          run.availableRows() > 1) {
        run.cursor += 1;
      } else if (blockSeparators &&
          keepSeparators &&
          blockIndex != blocks.length - 1 &&
          run.availableRows() == 1 &&
          run.paging &&
          decisionStatus == null) {
        // Only the separator would fit: start the next block on a new page
        // instead of butting it against this one. Decision documents never
        // page for spacing, so the decision frame keeps its packing.
        run.newPage();
      }
    }

    // Gesture bindings (design system §6 v3.4: tap = select, swipe = focus,
    // double-tap = back; hold is reserved for a future menu, so G2 sets
    // holdGestures false and takes the swipe branch below. Historic v3.1:
    // tap = select, hold = focus,
    // double-tap = back, swipe = pages). Element-scoped bindings take
    // resolution priority over global ones (see PageLayout.resolve).
    //
    // Two branches, selected by the holdGestures capability:
    // - Hold delivery proven: hold claims focus (scoped), swipe pages
    //   (global bindings below). When there is only one page, swipe also
    //   moves focus (scoped), because there is nothing to page (owner,
    //   2026-12-19). Swipes never arm a high-risk confirm in this branch.
    // - Hold delivery unproven (default): swipe cycles focus (scoped, and
    //   therefore wins over paging while interactive), the degraded branch
    //   of §6.
    final bindings = <GestureBinding>[];
    if (run.hasInteractive && profile.capabilities.choiceGestures) {
      if (profile.capabilities.holdGestures) {
        bindings.add(
          GestureBinding(
            kind: GestureKind.longPress,
            action: LayoutAction.claimFocus,
            targetElementId: run.interactiveElementId,
          ),
        );
        if (run.pageCount <= 1) {
          bindings.add(
            GestureBinding(
              kind: GestureKind.swipeUp,
              action: LayoutAction.moveSelectionUp,
              targetElementId: run.interactiveElementId,
            ),
          );
          bindings.add(
            GestureBinding(
              kind: GestureKind.swipeDown,
              action: LayoutAction.moveSelectionDown,
              targetElementId: run.interactiveElementId,
            ),
          );
        }
      } else {
        bindings.add(
          GestureBinding(
            kind: GestureKind.swipeUp,
            action: LayoutAction.moveSelectionUp,
            targetElementId: run.interactiveElementId,
          ),
        );
        bindings.add(
          GestureBinding(
            kind: GestureKind.swipeDown,
            action: LayoutAction.moveSelectionDown,
            targetElementId: run.interactiveElementId,
          ),
        );
      }
      bindings.add(
        GestureBinding(
          kind: GestureKind.singleTap,
          action: LayoutAction.selectFocused,
          targetElementId: run.interactiveElementId,
        ),
      );
    }
    if (run.pageCount > 1 && profile.capabilities.paging) {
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
      pageCount: run.pageCount,
      elements: List.unmodifiable(run.elements),
      bindings: List.unmodifiable(bindings),
      focusElementId: run.focusElementId,
      expiresAt: effectiveTtl == null ? null : clock.add(effectiveTtl),
      footerText: title,
    );
  }
}

/// Mutable compile state for one [HudCompiler.compile] run.
///
/// The cursor walks down the page; [elements] collects the physical output.
/// Side-by-side row bands (design system §5.4) compile their children into
/// temporary element sinks so the band height can be measured before the
/// real emission, and degrade to stack order whenever packing cannot honor
/// the device contract.
final class _CompileRun {
  _CompileRun({
    required this.profile,
    required this.decisionStatus,
    int reservedRows = 0,
  })  : metrics = profile.resolveGlyphMetrics(),
        columns = profile.metrics.columnCount,
        rows = profile.metrics.rowCount - reservedRows,
        paging = profile.capabilities.paging;

  final GlassDeviceProfile profile;
  final String? decisionStatus;
  final GlyphMetrics metrics;
  final int columns;
  final int rows;
  final bool paging;

  /// Reassigned during row-band dry runs; callers only read it after the
  /// final compile, so the swap is invisible above this class.
  List<LayoutElement> elements = <LayoutElement>[];

  var cursor = 0;
  // Zero-based visible page index; pageCount is the total count.
  var pageIndex = 0;
  var pageCount = 1;
  String? focusElementId;
  String? interactiveElementId;
  var hasInteractive = false;

  int availableRows() => rows - cursor;

  /// Rows a Tier 2 figure occupies. One text-fallback row unless the
  /// driver rasterizes figures (C2), in which case the raster gets room
  /// for its marks: never more than four rows (128 px fits one 144 px
  /// image container).
  int _figureRows(HudBlock block) {
    if (!profile.capabilities.rasterFigures) {
      return 1;
    }
    final wanted = switch (block) {
      HudStatBlock(:final trend) => trend.length >= 2 ? 3 : 2,
      HudSparkBlock() => 2,
      HudLineBlock() => 4,
      HudBarBlock(:final orientation, :final bars) =>
        orientation == HudBarOrientation.vertical
            ? 4
            : bars.length.clamp(2, 4),
      HudGaugeBlock() => 2,
      HudTimelineBlock() => 3,
      HudDaystripBlock() => 3,
      // An image gets the full 128 px an image container can show.
      HudImageBlock() => 4,
      _ => 1,
    };
    return wanted > rows ? rows : wanted;
  }

  void newPage() {
    pageIndex += 1;
    pageCount += 1;
    cursor = 0;
  }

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
    int column = 0,
    int? width,
  }) {
    elements.add(
      LayoutElement(
        elementId: elementId,
        kind: LayoutElementKind.text,
        rect: CellRect(
          column: column,
          row: cursor,
          columnSpan: width ?? columns,
          rowSpan: lines.length,
        ),
        pageIndex: pageIndex,
        text: lines.join('\n'),
        truncated: truncated,
      ),
    );
    cursor += lines.length;
  }

  /// Dispatches [block] into the column band ([column], [width]).
  void compileBlock(HudBlock block, int column, int width) {
    switch (block) {
      case HudStackBlock(:final children):
        compileSequential(children, column, width);
      case HudCardBlock(:final children, :final title):
        // The card border is a raster/pixel concern (design system §5.4);
        // the text path renders the synthesized title plus children.
        compileSequential(
          <HudBlock>[
            if (title != null)
              HudTextBlock(
                elementId: HudElementId.parse(
                  _childElementId(block.elementId.value, 'title'),
                ),
                text: title,
                style: HudTextStyle.title,
              ),
            ...children,
          ],
          column,
          width,
        );
      case HudRowBlock():
        compileRowBand(block, column, width);
      case HudTilesBlock(:final children):
        // Each tile maps to at most one image container (design system §2.2)
        // and the image-container workstream has not landed yet, so tiles
        // degrade to stack order per the compiler's degradation contract.
        compileSequential(children, column, width);
      default:
        compileLeaf(block, column, width);
    }
  }

  /// Compiles [children] top-to-bottom inside the band, keeping one blank
  /// separator row between adjacent children when space allows.
  void compileSequential(List<HudBlock> children, int column, int width) {
    for (var i = 0; i < children.length; i++) {
      compileBlock(children[i], column, width);
      if (i != children.length - 1 && availableRows() > 1) {
        cursor += 1;
      }
    }
  }

  /// Packs a row's two children into side-by-side column bands sharing one
  /// row band (design system §5.4). The band is atomic: it pages as a unit
  /// and its height is the taller child. Any child that cannot honor the
  /// band contract degrades the whole row to stack order.
  void compileRowBand(HudRowBlock block, int column, int width) {
    final children = block.children;
    if (children.length != 2) {
      // Validation rejects other counts; degrade defensively anyway.
      compileSequential(children, column, width);
      return;
    }
    final leftWidth = switch (block.split) {
      HudRowSplit.half => width ~/ 2,
      HudRowSplit.third => width ~/ 3,
      HudRowSplit.twoThirds => (width * 2) ~/ 3,
    };
    final rightWidth = width - leftWidth;
    if (leftWidth < _minimumBandWidth ||
        rightWidth < _minimumBandWidth ||
        _containsInteractive(children[0]) ||
        _containsInteractive(children[1])) {
      // Static side-by-side content only: interactive content keeps the
      // full-width decision/list machinery, and bands narrower than
      // [_minimumBandWidth] cells cannot wrap usefully.
      compileSequential(children, column, width);
      return;
    }

    // Measure both children against a full-page budget in throwaway sinks.
    // A child that overflows the page or pages on its own degrades the row.
    final savedElements = elements;
    final savedCursor = cursor;
    final savedPageIndex = pageIndex;
    final savedPageCount = pageCount;
    int? measureBandHeight(HudBlock child, int bandWidth) {
      elements = <LayoutElement>[];
      cursor = 0;
      compileBlock(child, 0, bandWidth);
      final height = cursor;
      return pageIndex == savedPageIndex ? height : null;
    }

    final dryLeft = measureBandHeight(children[0], leftWidth);
    final dryRight = measureBandHeight(children[1], rightWidth);
    elements = savedElements;
    cursor = savedCursor;
    pageIndex = savedPageIndex;
    pageCount = savedPageCount;

    if (dryLeft == null || dryRight == null) {
      compileSequential(children, column, width);
      return;
    }
    final bandHeight = dryLeft > dryRight ? dryLeft : dryRight;
    if (!reserve(bandHeight)) {
      // No page space and no paging: stack order lets the children truncate
      // through their own reserve paths.
      compileSequential(children, column, width);
      return;
    }

    final bandRow = cursor;
    compileBlock(children[0], column, leftWidth);
    final leftHeight = cursor - bandRow;
    // The right child shares the band's start row and its own column band.
    cursor = bandRow;
    compileBlock(children[1], column + leftWidth, rightWidth);
    final rightHeight = cursor - bandRow;
    cursor = bandRow + (leftHeight > rightHeight ? leftHeight : rightHeight);
  }

  /// Compiles one non-container block inside the column band ([column],
  /// [width]). Every element is placed at the band column with the band
  /// span; the cursor walks down rows within the band.
  void compileLeaf(HudBlock block, int column, int width) {
    switch (block) {
      case HudTextBlock():
        final lines = wrapTextCells(block.text, width, metrics);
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
            hasMore ? _ellipsizeLast(chunk, width, metrics) : chunk,
            truncated: hasMore,
            column: column,
            width: width,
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
        final valueWidth = width - labelWidth - 1;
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
                column: column,
                row: cursor,
                columnSpan: width,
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
              column: column,
              row: cursor,
              columnSpan: width,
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
              column: column,
              row: cursor,
              columnSpan: width,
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
              column: column,
              row: cursor,
              columnSpan: width,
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
              column: column,
              row: cursor,
              columnSpan: width,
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
        final String? agentValue;
        // Checked option ids of a multi-select choice (Phase D8); null for
        // every other decision.
        Set<String>? checkedValues;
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
          agentValue = block.agent;
        } else {
          final choice = block as HudChoiceBlock;
          prompt = choice.prompt;
          if (choice.multiple) {
            // The `Done` row is the last focusable row; it submits, never
            // answers.
            checkedValues = <String>{
              for (final id in choice.checkedOptionIds) id.value,
            };
            final missing = choice.minSelected - checkedValues.length;
            options = <HudChoiceOption>[
              ...choice.options,
              HudChoiceOption(
                optionId: HudElementId.parse(choice.doneOptionId),
                label: missing > 0 ? 'Done (pick $missing more)' : 'Done',
              ),
            ];
          } else {
            options = choice.options;
          }
          selectedOptionValue = choice.selectedOptionId?.value;
          decisionValue = choice.decisionId;
          agentValue = choice.agent;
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
        // Stakes (design system §6 high-risk target: the stakes are the
        // largest thing on screen) ride above the prompt inside the frame.
        // The pixel-driver subject-band hero rendering waits on the image
        // path; this is the defined text fallback.
        final stakesLines =
            block is HudConfirmBlock &&
                block.stakes != null &&
                block.stakes!.isNotEmpty
            ? wrapTextCells(block.stakes!, width, metrics)
            : const <String>[];
        final promptLines = wrapTextCells(prompt, width, metrics);
        if (!reserve(stakesLines.length + promptLines.length + 1)) {
          break;
        }
        // The fixed decision frame (design system §5.3, §6): prompt and
        // stacked answers render as one layout, identical for every
        // decision. The prompt rows belong to the frame rect below; the
        // selected answer carries the cursor (focusItemId). Pixel drivers
        // restyle the frame (subject band, borders, dot cursor); text
        // drivers render the prompt above the answers.
        final frameRow = cursor;
        cursor += stakesLines.length + promptLines.length;
        final window = _selectionWindow(
          count: options.length,
          selectedIndex: options.indexWhere(
            (option) => option.optionId.value == selectedId,
          ),
          available: availableRows(),
          paging: paging,
        );
        final frameLines = <String>[...stakesLines, ...promptLines];
        if (window.space <= 0) {
          // Unreachable after reserve(stakes + prompt + 1), but degrade to
          // a prompt-only frame rather than dropping the prompt.
          elements.add(
            LayoutElement(
              elementId: block.elementId.value,
              kind: LayoutElementKind.choice,
              rect: CellRect(
                column: column,
                row: frameRow,
                columnSpan: width,
                rowSpan: frameLines.length,
              ),
              pageIndex: pageIndex,
              text: frameLines.join('\n'),
              decisionId: decisionValue,
              agent: agentValue,
              truncated: true,
            ),
          );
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
              checked:
                  checkedValues != null &&
                      i < options.length - 1
                  ? checkedValues.contains(option.optionId.value)
                  : null,
            ),
          );
        }
        elements.add(
          LayoutElement(
            elementId: block.elementId.value,
            // Design system §5.5: choices with 5..8 options render as a
            // firmware list (the decision machinery still applies);
            // <=4 options render inline as a choice. Confirm blocks are
            // always two options and stay choices.
            kind: block is HudChoiceBlock && options.length > 4
                ? LayoutElementKind.list
                : LayoutElementKind.choice,
            rect: CellRect(
              column: column,
              row: frameRow,
              columnSpan: width,
              rowSpan: frameLines.length + window.space,
            ),
            pageIndex: pageIndex,
            text: frameLines.join('\n'),
            subRows: subRows,
            focusItemId: selectedId,
            decisionId: decisionValue,
            agent: agentValue,
            decisionPrompt: prompt,
            stakes: block is HudConfirmBlock ? block.stakes : null,
            decisionRisk: block is HudConfirmBlock ? block.risk.name : null,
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
              column: column,
              row: cursor,
              columnSpan: width,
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
              column: column,
              row: cursor,
              columnSpan: width,
              rowSpan: 1,
            ),
            pageIndex: pageIndex,
          ),
        );
        cursor += 1;

      case HudHeaderBlock():
        final needed = decisionStatus == null ? 1 : 2;
        if (!reserve(needed)) {
          break;
        }
        final titleLine = block.agent == null
            ? block.title
            : '${block.title} · ${block.agent}';
        // The status strip renders as a second header line on text paths;
        // pixel drivers may restyle it into the right-aligned strip of the
        // fixed decision frame (design system §5.3, §6).
        final String? status = decisionStatus;
        final headerText = status == null
            ? _fitLine(titleLine, width, metrics)
            : '${_fitLine(titleLine, width, metrics)}\n'
                '${_fitLine(status, width, metrics)}';
        elements.add(
          LayoutElement(
            elementId: block.elementId.value,
            kind: LayoutElementKind.header,
            rect: CellRect(
              column: column,
              row: cursor,
              columnSpan: width,
              rowSpan: needed,
            ),
            pageIndex: pageIndex,
            text: headerText,
            statusIcons: block.statusIconIds,
          ),
        );
        cursor += needed;

      case HudBadgeBlock():
        if (!reserve(1)) {
          break;
        }
        final badgeText = block.count != null
            ? '[${block.count}]'
            : block.label ?? '';
        elements.add(
          LayoutElement(
            elementId: block.elementId.value,
            kind: LayoutElementKind.badge,
            rect: CellRect(
              column: column,
              row: cursor,
              columnSpan: width,
              rowSpan: 1,
            ),
            pageIndex: pageIndex,
            text: badgeText,
          ),
        );
        cursor += 1;

      case HudFooterBlock():
        if (block.hints.isNotEmpty) {
          if (!reserve(1)) {
            break;
          }
          final hintText = block.hints
              .map((hint) => '${hint.gesture} ${hint.label}')
              .join(' · ');
          elements.add(
            LayoutElement(
              elementId: block.elementId.value,
              kind: LayoutElementKind.footer,
              rect: CellRect(
                column: column,
                row: cursor,
                columnSpan: width,
                rowSpan: 1,
              ),
              pageIndex: pageIndex,
              text: _fitLine(hintText, width, metrics),
            ),
          );
          cursor += 1;
        } else if (block.source != null || block.freshness != null) {
          // Read-only provenance footer: who produced the page and how
          // fresh it is (design system §5.1 scene contract).
          if (!reserve(1)) {
            break;
          }
          final provenanceText = <String>[
            if (block.source != null) block.source!,
            if (block.freshness != null) block.freshness!,
          ].join(' · ');
          elements.add(
            LayoutElement(
              elementId: block.elementId.value,
              kind: LayoutElementKind.footer,
              rect: CellRect(
                column: column,
                row: cursor,
                columnSpan: width,
                rowSpan: 1,
              ),
              pageIndex: pageIndex,
              text: _fitLine(provenanceText, width, metrics),
            ),
          );
          cursor += 1;
        }
        // No hints and no provenance: auto-generation from available
        // actions is pending; an empty hint bar renders nothing rather
        // than a placeholder.

      case HudStatBlock():
        final figureRows = _figureRows(block);
        if (!reserve(figureRows)) {
          break;
        }
        final statText = statFallbackText(
          LayoutFigureData(
            label: block.label,
            value: block.value,
            unit: block.unit,
            delta: block.delta,
          ),
        );
        elements.add(
          LayoutElement(
            elementId: block.elementId.value,
            kind: LayoutElementKind.stat,
            rect: CellRect(
              column: column,
              row: cursor,
              columnSpan: width,
              rowSpan: figureRows,
            ),
            pageIndex: pageIndex,
            text: _fitLine(statText, width, metrics),
            // Design system §5.2: the agent supplies data, the phone
            // renders in house style; [text] above is the text fallback.
            figure: LayoutFigureData(
              label: block.label,
              value: block.value,
              unit: block.unit,
              delta: block.delta,
              trend: block.trend,
            ),
          ),
        );
        cursor += figureRows;

      case HudSparkBlock():
        final figureRows = _figureRows(block);
        if (!reserve(figureRows)) {
          break;
        }
        final sparkMin = block.series.reduce((a, b) => a < b ? a : b);
        final sparkMax = block.series.reduce((a, b) => a > b ? a : b);
        final sparkLabel =
            block.label == null ? '' : '${block.label}: ';
        elements.add(
          LayoutElement(
            elementId: block.elementId.value,
            kind: LayoutElementKind.spark,
            rect: CellRect(
              column: column,
              row: cursor,
              columnSpan: width,
              rowSpan: figureRows,
            ),
            pageIndex: pageIndex,
            text: _fitLine(
              '$sparkLabel${_formatNumber(sparkMin)}-'
              '${_formatNumber(sparkMax)} (${block.series.length})',
              width,
              metrics,
            ),
            // Design system §5.2: a sparkline is one unnamed series.
            figure: LayoutFigureData(
              label: block.label,
              series: <LayoutFigureSeries>[
                LayoutFigureSeries(points: block.series),
              ],
            ),
          ),
        );
        cursor += figureRows;

      case HudLineBlock():
        final figureRows = _figureRows(block);
        if (!reserve(figureRows)) {
          break;
        }
        final lineSummaries = block.series.map((series) {
          final seriesMin = series.points.reduce((a, b) => a < b ? a : b);
          final seriesMax = series.points.reduce((a, b) => a > b ? a : b);
          return '${series.name}: ${_formatNumber(seriesMin)}-'
              '${_formatNumber(seriesMax)} (${series.points.length})';
        }).join('; ');
        elements.add(
          LayoutElement(
            elementId: block.elementId.value,
            kind: LayoutElementKind.line,
            rect: CellRect(
              column: column,
              row: cursor,
              columnSpan: width,
              rowSpan: figureRows,
            ),
            pageIndex: pageIndex,
            text: _fitLine(lineSummaries, width, metrics),
            // Design system §5.2: named series plus axis hints; multiple
            // series separate by intensity and dash pattern, never colour.
            figure: LayoutFigureData(
              series: <LayoutFigureSeries>[
                for (final series in block.series)
                  LayoutFigureSeries(name: series.name, points: series.points),
              ],
              xLabel: block.xLabel,
              yLabel: block.yLabel,
            ),
          ),
        );
        cursor += figureRows;

      case HudBarBlock():
        final figureRows = _figureRows(block);
        if (!reserve(figureRows)) {
          break;
        }
        final topBar =
            block.bars.reduce((a, b) => a.value >= b.value ? a : b);
        elements.add(
          LayoutElement(
            elementId: block.elementId.value,
            kind: LayoutElementKind.bar,
            rect: CellRect(
              column: column,
              row: cursor,
              columnSpan: width,
              rowSpan: figureRows,
            ),
            pageIndex: pageIndex,
            text: _fitLine(
              '${topBar.label}: ${_formatNumber(topBar.value)} '
              '(highest of ${block.bars.length})',
              width,
              metrics,
            ),
            // Design system §5.2: every bar rides along, not just the top
            // one; the text fallback above names the highest bar only.
            figure: LayoutFigureData(
              bars: <LayoutFigureBar>[
                for (final bar in block.bars)
                  LayoutFigureBar(label: bar.label, value: bar.value),
              ],
              orientation: switch (block.orientation) {
                HudBarOrientation.horizontal =>
                  LayoutBarOrientation.horizontal,
                HudBarOrientation.vertical =>
                  LayoutBarOrientation.vertical,
              },
            ),
          ),
        );
        cursor += figureRows;

      case HudGaugeBlock():
        final figureRows = _figureRows(block);
        if (!reserve(figureRows)) {
          break;
        }
        final gaugeUnit = block.unit == null ? '' : ' ${block.unit}';
        elements.add(
          LayoutElement(
            elementId: block.elementId.value,
            kind: LayoutElementKind.gauge,
            rect: CellRect(
              column: column,
              row: cursor,
              columnSpan: width,
              rowSpan: figureRows,
            ),
            pageIndex: pageIndex,
            text: _fitLine(
              '${block.label == null ? '' : '${block.label}: '}'
              '${_formatNumber(block.value)}$gaugeUnit '
              '(${_formatNumber(block.min)}-${_formatNumber(block.max)})',
              width,
              metrics,
            ),
            figure: LayoutFigureData(
              label: block.label,
              unit: block.unit,
              number: block.value,
              min: block.min,
              max: block.max,
              thresholds: block.thresholds,
            ),
          ),
        );
        cursor += figureRows;

      case HudTimelineBlock():
        final figureRows = _figureRows(block);
        if (!reserve(figureRows)) {
          break;
        }
        final ordered = <HudTimelineEvent>[...block.events]
          ..sort((a, b) => a.t.compareTo(b.t));
        elements.add(
          LayoutElement(
            elementId: block.elementId.value,
            kind: LayoutElementKind.timeline,
            rect: CellRect(
              column: column,
              row: cursor,
              columnSpan: width,
              rowSpan: figureRows,
            ),
            pageIndex: pageIndex,
            text: _fitLine(
              '${ordered.map((event) => event.label).join(', ')} '
              '(${ordered.length})',
              width,
              metrics,
            ),
            figure: LayoutFigureData(
              events: <LayoutFigureEvent>[
                for (final event in ordered)
                  LayoutFigureEvent(
                    t: event.t,
                    label: event.label,
                    emphasis: _figureEmphasis(event.emphasis),
                  ),
              ],
              windowStart: block.windowStart,
              windowEnd: block.windowEnd,
              now: block.now,
              startLabel: block.startLabel,
              endLabel: block.endLabel,
            ),
          ),
        );
        cursor += figureRows;

      case HudDaystripBlock():
        final figureRows = _figureRows(block);
        if (!reserve(figureRows)) {
          break;
        }
        final orderedBlocks = <HudDaystripEntry>[...block.blocks]
          ..sort((a, b) => a.start.compareTo(b.start));
        elements.add(
          LayoutElement(
            elementId: block.elementId.value,
            kind: LayoutElementKind.daystrip,
            rect: CellRect(
              column: column,
              row: cursor,
              columnSpan: width,
              rowSpan: figureRows,
            ),
            pageIndex: pageIndex,
            text: _fitLine(
              orderedBlocks
                  .map((entry) => '${_formatHour(entry.start)} ${entry.label}')
                  .join(', '),
              width,
              metrics,
            ),
            figure: LayoutFigureData(
              spans: <LayoutFigureSpan>[
                for (final entry in orderedBlocks)
                  LayoutFigureSpan(
                    start: entry.start,
                    end: entry.end,
                    label: entry.label,
                    emphasis: _figureEmphasis(entry.emphasis),
                  ),
              ],
              windowStart: block.rangeStart,
              windowEnd: block.rangeEnd,
              now: block.now,
            ),
          ),
        );
        cursor += figureRows;

      case HudImageBlock():
        // Design system §5.2: the picture rides along as validated bytes;
        // [text] is the agent's alt text, the defined fallback for text-only
        // drivers and for a page whose image budget is spent. One row
        // without a raster path, four (128 px) with one.
        final imageRows = _figureRows(block);
        if (!reserve(imageRows)) {
          break;
        }
        elements.add(
          LayoutElement(
            elementId: block.elementId.value,
            kind: LayoutElementKind.image,
            rect: CellRect(
              column: column,
              row: cursor,
              columnSpan: width,
              rowSpan: imageRows,
            ),
            pageIndex: pageIndex,
            text: _fitLine(block.alt, width, metrics),
            image: LayoutImageData(source: block.source, fit: block.fit),
          ),
        );
        cursor += imageRows;

      // Containers never reach this method: compileBlock dispatches them
      // first. The cases exist for exhaustiveness; a container that somehow
      // arrived here degrades to nothing rather than crashing.
      case HudStackBlock():
      case HudRowBlock():
      case HudTilesBlock():
      case HudCardBlock():
        break;
    }
  }
}

LayoutFigureEmphasis _figureEmphasis(HudEmphasis emphasis) =>
    switch (emphasis) {
      HudEmphasis.primary => LayoutFigureEmphasis.primary,
      HudEmphasis.secondary => LayoutFigureEmphasis.secondary,
      HudEmphasis.focus => LayoutFigureEmphasis.focus,
    };

/// `9:30` for 9.5 (hours of the day, no zero padding on the hour).
String _formatHour(double hours) {
  final whole = hours.floor();
  final minutes = ((hours - whole) * 60).round();
  final carry = minutes == 60;
  final h = (carry ? whole + 1 : whole) % 24;
  final m = carry ? 0 : minutes;
  return '$h:${m.toString().padLeft(2, '0')}';
}

LayoutStatusState _mapStatus(HudStatusState state) => switch (state) {
  HudStatusState.neutral => LayoutStatusState.neutral,
  HudStatusState.active => LayoutStatusState.active,
  HudStatusState.success => LayoutStatusState.success,
  HudStatusState.warning => LayoutStatusState.warning,
  HudStatusState.critical => LayoutStatusState.critical,
};

/// The decision block's own TTL when the document carries a decision with
/// one, else null. The compiler uses it as the effective page deadline so
/// the frame countdown and the arbiter's expiry agree (design system §6).
Duration? _decisionDeadline(HudDocument document) {
  HudChoiceBlock? choice;
  HudConfirmBlock? confirm;
  void walk(HudBlock block) {
    switch (block) {
      case HudChoiceBlock():
        choice ??= block;
      case HudConfirmBlock():
        confirm ??= block;
      default:
        final children = switch (block) {
          HudStackBlock() => block.children,
          HudRowBlock() => block.children,
          HudTilesBlock() => block.children,
          HudCardBlock() => block.children,
          _ => null,
        };
        if (children != null) {
          for (final child in children) {
            walk(child);
          }
        }
    }
  }

  for (final block in document.blocks) {
    walk(block);
  }
  final HudConfirmBlock? confirmBlock = confirm;
  final HudChoiceBlock? choiceBlock = choice;
  return confirmBlock?.ttl ?? choiceBlock?.ttl;
}

/// Header status-strip text for the fixed decision frame (design system §6):
/// the risk tag (high risk only) followed by the countdown. The decision's
/// own ttl wins; the document ttl is the fallback deadline. Returns null
/// when the document carries no decision block, or a decision with no
/// deadline at all.
String? _decisionStatusText(HudDocument document) {
  HudChoiceBlock? choice;
  HudConfirmBlock? confirm;
  void walk(HudBlock block) {
    switch (block) {
      case HudChoiceBlock():
        choice ??= block;
      case HudConfirmBlock():
        confirm ??= block;
      default:
        final children = switch (block) {
          HudStackBlock() => block.children,
          HudRowBlock() => block.children,
          HudTilesBlock() => block.children,
          HudCardBlock() => block.children,
          _ => null,
        };
        if (children != null) {
          for (final child in children) {
            walk(child);
          }
        }
    }
  }

  for (final block in document.blocks) {
    walk(block);
  }
  // The walk assigns above, so promotion needs fresh finals.
  final HudConfirmBlock? confirmBlock = confirm;
  final HudChoiceBlock? choiceBlock = choice;
  if (confirmBlock == null && choiceBlock == null) {
    return null;
  }
  final parts = <String>[];
  if (confirmBlock != null && confirmBlock.risk == HudRisk.high) {
    parts.add('High risk');
  }
  final Duration? ttl =
      confirmBlock?.ttl ?? choiceBlock?.ttl ?? document.ttl;
  if (ttl != null) {
    parts.add(_formatCountdown(ttl));
  }
  return parts.isEmpty ? null : parts.join('  ');
}

/// Formats a decision deadline as `m:ss` with unbounded minutes (for
/// example 42 s -> `0:42`, 90 s -> `1:30`), the countdown the decision
/// frame shows (design system §6). The value is fixed at compile time;
/// drivers that tick re-send the header line themselves.
String _formatCountdown(Duration ttl) {
  final totalSeconds = ttl.inSeconds;
  final minutes = totalSeconds ~/ 60;
  final seconds = totalSeconds % 60;
  return '$minutes:${seconds.toString().padLeft(2, '0')}';
}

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

/// Single-line fit: wrap to [columns], keep the first line, and ellipsize
/// when the text wrapped. Used for one-row elements (header, footer, stat
/// fallbacks).
String _fitLine(String text, int columns, GlyphMetrics metrics) {
  final lines = wrapTextCells(text, columns, metrics);
  if (lines.isEmpty) {
    return '';
  }
  if (lines.length == 1) {
    return lines.first;
  }
  return _ellipsizeLast([lines.first], columns, metrics).first;
}

/// Formats [value] without a trailing `.0` when it is integral.
String _formatNumber(double value) {
  if (value == value.roundToDouble()) {
    return value.toInt().toString();
  }
  return value.toStringAsFixed(1);
}

/// Builds a child element id from [parentId] and [suffix], keeping the
/// result within the 64-character element-id limit.
String _childElementId(String parentId, String suffix) {
  final candidate = '$parentId-$suffix';
  if (candidate.length <= 64) {
    return candidate;
  }
  return '${parentId.substring(0, 64 - suffix.length - 1)}-$suffix';
}

/// Narrowest usable side-by-side column band: one cell is unusable for
/// wrapped text, so narrower bands degrade the row to stack order.
const int _minimumBandWidth = 2;

/// True when [block] is, or contains, an interactive element (list, choice,
/// confirm). Side-by-side bands carry static content only; interactive
/// content keeps the full-width decision/list machinery.
bool _containsInteractive(HudBlock block) {
  switch (block) {
    case HudListBlock():
    case HudChoiceBlock():
    case HudConfirmBlock():
      return true;
    default:
      final children = switch (block) {
        HudStackBlock() => block.children,
        HudRowBlock() => block.children,
        HudTilesBlock() => block.children,
        HudCardBlock() => block.children,
        _ => null,
      };
      if (children == null) {
        return false;
      }
      return children.any(_containsInteractive);
  }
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
