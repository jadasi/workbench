/// Physical page layout model: the compiled, device-shaped render plan that
/// glass drivers receive.
///
/// Drivers only ever see [PageLayout] (plus in-place update calls). The
/// semantic `HudDocument` never crosses the driver boundary; the shared HUD
/// compiler converts between the two using a [GlassDeviceProfile].
///
/// Pure Dart, no Flutter imports.
library;

import 'glass_gesture.dart';
import 'hud_image_source.dart';

/// The cell grid of a device's renderable page area.
///
/// Layout is computed in cells, not pixels: one cell is one character-sized
/// box. Device profiles map cells to pixels (for the G2 full-page text area,
/// through `g2_text_layout.dart`); the compiler and arbiter stay device-blind.
final class DeviceMetrics {
  const DeviceMetrics({required this.columnCount, required this.rowCount});

  final int columnCount;
  final int rowCount;

  @override
  String toString() => 'DeviceMetrics(${columnCount}x$rowCount)';
}

/// A rectangle in cell coordinates, inclusive of `[column, column +
/// columnSpan)` and `[row, row + rowSpan)`.
final class CellRect {
  const CellRect({
    required this.column,
    required this.row,
    required this.columnSpan,
    required this.rowSpan,
  });

  final int column;
  final int row;
  final int columnSpan;
  final int rowSpan;

  int get endColumn => column + columnSpan;
  int get endRow => row + rowSpan;

  @override
  bool operator ==(Object other) =>
      other is CellRect &&
      other.column == column &&
      other.row == row &&
      other.columnSpan == columnSpan &&
      other.rowSpan == rowSpan;

  @override
  int get hashCode =>
      Object.hash(column, row, columnSpan, rowSpan);

  @override
  String toString() =>
      'CellRect(c:$column r:$row ${columnSpan}x$rowSpan)';
}

/// Semantic state of a status element, as compiled for display. Mirrors
/// `HudStatusState`; drivers never see the semantic model.
enum LayoutStatusState {
  neutral,
  active,
  success,
  warning,
  critical,
}

/// Kind of a rendered element. Drivers switch on this to pick a render
/// strategy; unknown kinds must degrade to text, never crash.
enum LayoutElementKind {
  text,
  keyValues,
  status,
  progress,
  list,
  choice,
  icon,
  image,
  divider,
  header,
  badge,
  footer,
  stat,
  spark,
  line,
  bar,
  gauge,
  timeline,
  daystrip,
}

/// One row inside a composite element (key/value pair, list item, choice
/// option).
final class LayoutSubRow {
  const LayoutSubRow({
    required this.itemId,
    required this.label,
    this.value,
    this.selected = false,
    this.checked,
  });

  /// Stable item id from the semantic document, used for gesture targeting
  /// and decision responses.
  final String itemId;

  /// Primary text (label, item text, option label).
  final String label;

  /// Secondary text (key/value value), when present.
  final String? value;

  /// Whether this row currently holds selection/focus.
  final bool selected;

  /// Checked state of a multi-select option (Phase D8); null for every row
  /// that has no checkbox, including the multi-select `Done` row.
  final bool? checked;

  @override
  bool operator ==(Object other) =>
      other is LayoutSubRow &&
      other.itemId == itemId &&
      other.label == label &&
      other.value == value &&
      other.selected == selected &&
      other.checked == checked;

  @override
  int get hashCode => Object.hash(itemId, label, value, selected, checked);
}

/// Bar orientation for a bar-chart figure (design system §5.2).
enum LayoutBarOrientation {
  vertical,
  horizontal,
}

/// One data series inside a figure (design system §5.2). Line charts carry
/// up to three named series; a sparkline carries a single unnamed series.
final class LayoutFigureSeries {
  const LayoutFigureSeries({this.name, required this.points});

  /// Series name for line charts; null for sparklines.
  final String? name;

  final List<double> points;

  @override
  bool operator ==(Object other) =>
      other is LayoutFigureSeries &&
      other.name == name &&
      _pointsEqual(other.points, points);

  @override
  int get hashCode => Object.hash(name, Object.hashAll(points));
}

/// One bar inside a bar-chart figure (design system §5.2).
final class LayoutFigureBar {
  const LayoutFigureBar({required this.label, required this.value});

  final String label;
  final double value;

  @override
  bool operator ==(Object other) =>
      other is LayoutFigureBar &&
      other.label == label &&
      other.value == value;

  @override
  int get hashCode => Object.hash(label, value);
}

/// Emphasis of one mark inside a figure (timeline event, daystrip block).
enum LayoutFigureEmphasis { primary, secondary, focus }

/// One event of a `timeline` figure, in the figure's window units.
final class LayoutFigureEvent {
  const LayoutFigureEvent({
    required this.t,
    required this.label,
    this.emphasis = LayoutFigureEmphasis.primary,
  });

  final double t;
  final String label;
  final LayoutFigureEmphasis emphasis;

  String get key => '$t/$label/${emphasis.name}';
}

/// One calendar block of a `daystrip` figure, in hours of the day.
final class LayoutFigureSpan {
  const LayoutFigureSpan({
    required this.start,
    required this.end,
    required this.label,
    this.emphasis = LayoutFigureEmphasis.primary,
  });

  final double start;
  final double end;
  final String label;
  final LayoutFigureEmphasis emphasis;

  String get key => '$start-$end/$label/${emphasis.name}';
}

/// Figure data for `stat`, `spark`, `line`, `bar`, `gauge`, `timeline`,
/// and `daystrip` elements (design system §5.2, Tier 2).
///
/// The agent never draws: it supplies data and the chart kind, and the
/// phone renders in house style. Drivers with image support rasterize these
/// fields; text-only drivers render [LayoutElement.text], which the compiler
/// keeps as the defined text fallback for every figure. Fields that do not
/// apply to an element's kind stay empty.
final class LayoutFigureData {
  const LayoutFigureData({
    this.label,
    this.value,
    this.unit,
    this.delta,
    this.trend = const <double>[],
    this.series = const <LayoutFigureSeries>[],
    this.bars = const <LayoutFigureBar>[],
    this.orientation,
    this.xLabel,
    this.yLabel,
    this.number,
    this.min,
    this.max,
    this.thresholds = const <double>[],
    this.events = const <LayoutFigureEvent>[],
    this.spans = const <LayoutFigureSpan>[],
    this.windowStart,
    this.windowEnd,
    this.now,
    this.startLabel,
    this.endLabel,
  });

  /// Shared caption (stat label, spark label, gauge label).
  final String? label;

  /// Large numeric value for a `stat`, pre-formatted by the agent.
  final String? value;

  /// Unit suffix for [value] (for example `%`, `GB`).
  final String? unit;

  /// Change indicator for [value] (for example `+3`).
  final String? delta;

  /// Sparkline trend data attached to a `stat`.
  final List<double> trend;

  /// Data series: one unnamed series for a `spark`, up to three named
  /// series for a `line`.
  final List<LayoutFigureSeries> series;

  /// Bars of a `bar` chart, up to 12 entries.
  final List<LayoutFigureBar> bars;

  /// Orientation for [bars]; null when the element is not a bar chart.
  final LayoutBarOrientation? orientation;

  /// X-axis hint for a line chart.
  final String? xLabel;

  /// Y-axis hint for a line chart.
  final String? yLabel;

  /// The gauge reading ([unit] applies); the gauge range is [min]..[max].
  final double? number;
  final double? min;
  final double? max;

  /// Ascending gauge threshold ticks inside (min, max).
  final List<double> thresholds;

  /// Events of a `timeline`, in time order.
  final List<LayoutFigureEvent> events;

  /// Calendar blocks of a `daystrip`.
  final List<LayoutFigureSpan> spans;

  /// The visible window of a `timeline` or the hour range of a `daystrip`.
  final double? windowStart;
  final double? windowEnd;

  /// Optional "now" marker of a `timeline` or `daystrip`.
  final double? now;

  /// Agent-formatted end labels of a `timeline` window.
  final String? startLabel;
  final String? endLabel;

  /// A copy with a new stat [value]; every other field is kept. Used to
  /// repaint a bound stat in place.
  LayoutFigureData withValue(String value) => LayoutFigureData(
    label: label,
    value: value,
    unit: unit,
    delta: delta,
    trend: trend,
    series: series,
    bars: bars,
    orientation: orientation,
    xLabel: xLabel,
    yLabel: yLabel,
    number: number,
    min: min,
    max: max,
    thresholds: thresholds,
    events: events,
    spans: spans,
    windowStart: windowStart,
    windowEnd: windowEnd,
    now: now,
    startLabel: startLabel,
    endLabel: endLabel,
  );
}

/// Picture data for an `image` element (design system §5.2, Tier 2).
///
/// Carries the validated encoded bytes, never decoded pixels: pixel drivers
/// decode them in their raster step, off the UI isolate. Text-only drivers
/// ignore this and render [LayoutElement.text], the agent's `alt` text.
final class LayoutImageData {
  const LayoutImageData({required this.source, required this.fit});

  /// Validated PNG or JPEG bytes with their declared size.
  final HudImageSource source;

  final HudImageFit fit;

  /// Stable content key: the same picture and fit give the same key.
  String get contentKey => '${source.fingerprint}:${fit.name}';
}

/// The one-line text fallback of a `stat` figure: `label: value unit delta`
/// (the compiler's own rule, before it fits the line to the element).
String statFallbackText(LayoutFigureData figure) {
  final value = figure.value ?? '';
  final unit = figure.unit;
  final label = figure.label;
  final delta = figure.delta;
  return <String>[
    if (label != null) '$label:',
    unit == null ? value : '$value $unit',
    ?delta,
  ].join(' ');
}

bool _pointsEqual(List<double> a, List<double> b) {
  if (a.length != b.length) {
    return false;
  }
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) {
      return false;
    }
  }
  return true;
}

/// One positioned element of a rendered page.
final class LayoutElement {
  const LayoutElement({
    required this.elementId,
    required this.kind,
    required this.rect,
    required this.pageIndex,
    this.text,
    this.subRows = const [],
    this.status,
    this.progress,
    this.iconId,
    this.statusIcons = const [],
    this.figure,
    this.image,
    this.decisionId,
    this.agent,
    this.decisionPrompt,
    this.stakes,
    this.decisionRisk,
    this.focusItemId,
    this.truncated = false,
  });

  /// Stable element id, matching the semantic block's id. Addressable via
  /// `updateText`/`updateImage`.
  final String elementId;

  final LayoutElementKind kind;
  final CellRect rect;

  /// Zero-based page index this element belongs to.
  final int pageIndex;

  /// Primary text content (text block, choice prompt, list title...).
  final String? text;

  /// Rows for composite kinds (keyValues, list, choice).
  final List<LayoutSubRow> subRows;

  final LayoutStatusState? status;

  /// 0..1 fraction for progress elements.
  final double? progress;

  final String? iconId;

  /// Icon names for the header status strip (design system §5.1), in
  /// document order. Empty for every element kind except [header]; pixel
  /// drivers render the glyphs, text-only drivers ignore them.
  final List<String> statusIcons;

  /// Figure data for stat/spark/line/bar elements (design system §5.2).
  /// Null for every other kind. Text-only drivers ignore this and render
  /// [text], the defined text fallback.
  final LayoutFigureData? figure;

  /// Picture data for `image` elements. Null for every other kind, and for
  /// image elements that carry no picture (text-only fallback).
  final LayoutImageData? image;

  /// Correlation id for decision elements (choice/confirm), null otherwise.
  final String? decisionId;

  /// Owning agent name for decision elements (design system §6: decisions
  /// always show the agent name). Null for every other kind and for
  /// decisions with no named agent.
  final String? agent;

  /// The decision's prompt as the agent wrote it, unwrapped (decision
  /// elements only). [text] keeps the cell-wrapped frame lines (stakes then
  /// prompt) for text drivers; pixel drivers lay the prompt out themselves.
  final String? decisionPrompt;

  /// A confirm's stakes line (for example `Amount 240.00`), null otherwise.
  /// Pixel drivers draw it as the decision frame's subject hero.
  final String? stakes;

  /// A decision's risk: `low`, `medium`, or `high`; null for choices and
  /// non-decision elements. High risk selects the arm/answer/cancel model.
  final String? decisionRisk;

  /// Id of the selected/focused sub-row, for interactive elements.
  final String? focusItemId;

  /// True when content exceeded the allocated space and was cut (with an
  /// ellipsis marker) or paged.
  final bool truncated;

  @override
  String toString() =>
      'LayoutElement($elementId, $kind, page $pageIndex, $rect'
      '${truncated ? ', truncated' : ''})';
}

/// What a gesture does when it resolves to this layout.
enum LayoutAction {
  none,
  moveSelectionUp,
  moveSelectionDown,

  /// Hold-to-focus (design system §6 v3.1): move focus within the target
  /// element and claim focus on its decision, arming it for the high-risk
  /// answer gate.
  claimFocus,
  selectFocused,
  dismiss,
  nextPage,
  previousPage,
}

/// A declarative gesture binding: which gesture produces which action,
/// optionally scoped to one element.
final class GestureBinding {
  const GestureBinding({
    required this.kind,
    required this.action,
    this.targetElementId,
  });

  final GestureKind kind;
  final LayoutAction action;

  /// When non-null, the binding only applies while [targetElementId] exists
  /// in the layout. Null bindings are global fallbacks.
  final String? targetElementId;

  @override
  bool operator ==(Object other) =>
      other is GestureBinding &&
      other.kind == kind &&
      other.action == action &&
      other.targetElementId == targetElementId;

  @override
  int get hashCode => Object.hash(kind, action, targetElementId);
}

/// The outcome of resolving a gesture against a layout.
final class GestureResolution {
  const GestureResolution({required this.action, this.targetElementId});

  final LayoutAction action;

  /// Element (or sub-row) the gesture applies to, when resolvable.
  final String? targetElementId;

  bool get isResolved => action != LayoutAction.none;

  @override
  String toString() =>
      'GestureResolution($action, target: ${targetElementId ?? '-'})';
}

/// A compiled physical page: the render plan drivers execute.
///
/// Immutable. Multi-page documents carry all pages; `showPage` on the driver
/// selects which page is visible without recompiling.
final class PageLayout {
  const PageLayout({
    required this.layoutId,
    required this.documentId,
    required this.metrics,
    required this.pageCount,
    required this.elements,
    required this.bindings,
    this.focusElementId,
    this.expiresAt,
    this.footerText,
    this.armedDecisionId,
    this.panel,
  });

  /// The home widget laid out on its own panel grid, beside the seed's
  /// column (pixel home screens only). [elements] also carries the widget,
  /// stacked under the chrome, as the text fallback.
  final PageLayout? panel;

  /// Unique id of this compiled layout (document id + compile time).
  final String layoutId;

  /// The decision a hold has armed (design system §6: high risk needs a
  /// deliberate hold before tap answers), stamped by the arbiter so pixel
  /// drivers can show the armed state. Null when nothing is armed.
  final String? armedDecisionId;

  /// This layout with [armedDecisionId] set to [decisionId].
  PageLayout withArmed(String? decisionId) => PageLayout(
    layoutId: layoutId,
    documentId: documentId,
    metrics: metrics,
    pageCount: pageCount,
    elements: elements,
    bindings: bindings,
    focusElementId: focusElementId,
    expiresAt: expiresAt,
    footerText: footerText,
    armedDecisionId: decisionId,
    panel: panel,
  );

  /// The semantic document this layout was compiled from.
  final String documentId;

  final DeviceMetrics metrics;

  final int pageCount;

  /// All elements across all pages, each tagged with its [LayoutElement.pageIndex].
  final List<LayoutElement> elements;

  /// Ordered bindings. Resolution prefers element-scoped bindings over
  /// global ones; first match wins.
  final List<GestureBinding> bindings;

  /// Element currently holding focus/selection, for gesture resolution.
  final String? focusElementId;

  /// Absolute expiry from the document TTL, when the document had one.
  final DateTime? expiresAt;

  /// Short footer line (page indicator, title), rendered by drivers that
  /// support it.
  final String? footerText;

  /// Elements rendered on [pageIndex].
  List<LayoutElement> elementsOnPage(int pageIndex) => elements
      .where((element) => element.pageIndex == pageIndex)
      .toList(growable: false);

  /// Looks up an element by stable id across all pages.
  LayoutElement? elementById(String elementId) {
    for (final element in elements) {
      if (element.elementId == elementId) {
        return element;
      }
    }
    return null;
  }

  /// Resolves a gesture kind against this layout's bindings.
  ///
  /// Element-scoped bindings win over global ones; the first matching
  /// binding decides the action. For selection actions the returned
  /// [GestureResolution.targetElementId] is the focused sub-row when the
  /// binding targets an interactive element, else the binding's own target,
  /// else the layout focus.
  GestureResolution resolve(GestureKind kind) {
    GestureBinding? global;
    GestureBinding? scoped;
    for (final binding in bindings) {
      if (binding.kind != kind) {
        continue;
      }
      if (binding.targetElementId == null) {
        global ??= binding;
      } else if (elementById(binding.targetElementId!) != null) {
        scoped ??= binding;
      }
    }
    final binding = scoped ?? global;
    if (binding == null) {
      return const GestureResolution(action: LayoutAction.none);
    }
    return GestureResolution(
      action: binding.action,
      targetElementId: binding.targetElementId ?? focusElementId,
    );
  }

  @override
  String toString() =>
      'PageLayout($layoutId, doc: $documentId, $pageCount page(s), '
      '${elements.length} elements, metrics: $metrics)';
}
