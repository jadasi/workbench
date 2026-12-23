/// Semantic HUD document model: what an agent (or the shell) wants shown,
/// independent of any glass device's physical layout.
///
/// A [HudDocument] is the unit of arbitration and the input of the shared
/// HUD compiler. Drivers never see it; they see the compiled physical
/// `PageLayout`. Pure Dart, no Flutter imports.
library;

import 'dart:convert';

import 'hud_image_source.dart';

export 'hud_image_source.dart' show HudImageFit, HudImageFormat, HudImageSource;

/// How loudly a document claims attention. Drives preemption in the
/// display arbiter, which lives above the drivers.
///
/// `p0` is the highest tier (interrupt), `p3` the lowest (ambient).
enum HudPriority {
  p0Interrupt,
  p1Urgent,
  p2Standard,
  p3Ambient,
}

/// The shared display space a document asks for (shell contract §2).
///
/// `interrupt` holds decisions and urgent alerts, `focus` the surface the
/// wearer is working in, and `glance` a home-screen widget that shows only
/// on the seed. The seed itself is the phone's own space and is not
/// selectable by an agent.
enum HudSpace {
  interrupt,
  focus,
  glance,
}

/// Semantic state of a [HudStatusBlock]. Rendering maps it to shape/pattern
/// plus a text label, never color alone.
enum HudStatusState {
  neutral,
  active,
  success,
  warning,
  critical,
}

/// Visual emphasis of a [HudTextBlock].
enum HudTextStyle {
  /// Largest/section emphasis.
  title,

  /// Default prose.
  body,

  /// Small supporting text.
  caption,

  /// Fixed-width rendering for protocol data, codes, identifiers.
  mono,
}

/// Brightness emphasis of text (G2_HUD_DESIGN_SYSTEM.md §4): a separate axis
/// from [HudTextStyle], which stays the role and gives the default emphasis
/// (title→[primary], body→[primary], caption→[secondary]). At most one
/// element per screen may use [focus]; uniqueness is a lint rule
/// (`MULTIPLE_FOCUS`), not a validation rule.
enum HudEmphasis {
  /// Main content brightness.
  primary,

  /// Labels, units, captions brightness.
  secondary,

  /// The one bright thing on the screen; use at most once per document.
  focus,
}

/// Risk level of a decision (design system §6). High risk requires a
/// deliberate hold-to-focus step before tap can answer; low and medium
/// answer on a single tap of the focused option. The header status strip
/// carries a risk tag for high risk only.
enum HudRisk {
  low,
  medium,
  high,
}

/// Thrown when a [HudDocument] fails semantic validation. The document is
/// rejected before compilation, so no driver ever sees invalid content.
final class HudValidationException implements Exception {
  const HudValidationException(this.message);

  final String message;

  @override
  String toString() => 'HudValidationException: $message';
}

/// Stable, addressable identifier for a block or sub-item.
///
/// Element ids are the addressing scheme for `updateText`/`updateImage`,
/// gesture target attribution, and decision responses. They must be stable
/// across renders of the same logical content.
final class HudElementId {
  const HudElementId._(this.value);

  factory HudElementId.parse(String value) {
    final normalized = value.trim();
    if (!RegExp(r'^[a-zA-Z][a-zA-Z0-9_-]{0,63}$').hasMatch(normalized)) {
      throw HudValidationException(
        'Invalid element id "$value": must start with a letter and contain '
        'only letters, digits, "-" or "_", max 64 chars.',
      );
    }
    return HudElementId._(normalized);
  }

  final String value;

  @override
  String toString() => value;

  @override
  bool operator ==(Object other) =>
      other is HudElementId && other.value == value;

  @override
  int get hashCode => value.hashCode;
}

/// One block of semantic content inside a [HudDocument].
sealed class HudBlock {
  const HudBlock({required this.elementId});

  /// Stable addressable id for this block.
  final HudElementId elementId;
}

final class HudTextBlock extends HudBlock {
  const HudTextBlock({
    required super.elementId,
    required this.text,
    this.style = HudTextStyle.body,
    this.emphasis,
  });

  final String text;
  final HudTextStyle style;

  /// Brightness emphasis; null means the role default applies (see
  /// [HudEmphasis]).
  final HudEmphasis? emphasis;
}

/// One label/value pair inside a [HudKeyValueBlock].
final class HudKeyValueEntry {
  const HudKeyValueEntry({required this.label, required this.value});

  final String label;
  final String value;
}

final class HudKeyValueBlock extends HudBlock {
  const HudKeyValueBlock({required super.elementId, required this.entries});

  final List<HudKeyValueEntry> entries;
}

final class HudStatusBlock extends HudBlock {
  const HudStatusBlock({
    required super.elementId,
    required this.label,
    required this.state,
  });

  final String label;
  final HudStatusState state;
}

final class HudProgressBlock extends HudBlock {
  const HudProgressBlock({
    required super.elementId,
    required this.fraction,
    this.label,
  });

  /// Clamped to 0..1 during validation.
  final double fraction;
  final String? label;
}

/// How much a hold-menu item asks of the wearer: `low` acts on select, `med`
/// asks for a confirm row first. An agent cannot declare a high-risk item.
enum HudMenuRisk { low, med }

/// One agent item on the hold menu (contract revision 12).
final class HudMenuItem {
  const HudMenuItem({
    required this.itemId,
    required this.label,
    this.risk = HudMenuRisk.low,
  });

  final HudElementId itemId;
  final String label;
  final HudMenuRisk risk;
}

/// One row inside a [HudListBlock].
///
/// A row with a [url] is a link (contract revision 11): selecting it on the
/// glasses posts a phone notification that opens [url] in the browser. The
/// glasses never fetch or show the address itself.
final class HudListItem {
  const HudListItem({required this.itemId, required this.text, this.url});

  final HudElementId itemId;
  final String text;

  /// An `https` or `http` address, at most [HudDocument.maximumLinkUrlBytes]
  /// UTF-8 bytes. Null for an ordinary row.
  final String? url;
}

/// True when [url] is an absolute `https` or `http` address with a host and
/// no credentials: the only links the phone will open.
bool isHudLinkUrl(String url) {
  final uri = Uri.tryParse(url);
  return uri != null &&
      (uri.scheme == 'https' || uri.scheme == 'http') &&
      uri.host.isNotEmpty &&
      uri.userInfo.isEmpty;
}

final class HudListBlock extends HudBlock {
  const HudListBlock({
    required super.elementId,
    required this.items,
    this.selectedItemId,
  });

  final List<HudListItem> items;

  /// Item currently focused/selected, when any. The compiler defaults to the
  /// first item when null and the block is interactive.
  final HudElementId? selectedItemId;
}

/// One selectable option inside a [HudChoiceBlock] or decision UI.
final class HudChoiceOption {
  const HudChoiceOption({required this.optionId, required this.label});

  final HudElementId optionId;
  final String label;
}

/// A decision the agent needs an answer to. [decisionId] correlates the
/// rendered choice with the response routed back through the protocol layer.
final class HudChoiceBlock extends HudBlock {
  const HudChoiceBlock({
    required super.elementId,
    required this.prompt,
    required this.options,
    this.selectedOptionId,
    this.decisionId,
    this.ttl,
    this.nonce,
    this.agent,
    this.multiple = false,
    this.minSelected = 0,
    this.maxSelected,
    this.checkedOptionIds = const [],
  });

  final String prompt;
  final List<HudChoiceOption> options;
  final HudElementId? selectedOptionId;

  /// Multi-select variant (Phase D8): tap toggles the focused option and a
  /// final `Done` row submits. The answer carries `choiceIds`.
  final bool multiple;

  /// Fewest options the wearer must check before `Done` answers
  /// (multi-select only).
  final int minSelected;

  /// Most options the wearer may check; null means every option
  /// (multi-select only).
  final int? maxSelected;

  /// Options currently checked, in option order (multi-select only).
  final List<HudElementId> checkedOptionIds;

  /// The id of the synthetic `Done` row of a multi-select choice. It is the
  /// last focusable row and never an answer.
  String get doneOptionId => '${elementId.value}-done';

  /// [maxSelected] with its default applied.
  int get effectiveMaxSelected => maxSelected ?? options.length;

  /// Correlation id for the decision response. Null for non-decision choices
  /// (for example a list detail view).
  final String? decisionId;

  /// Decision deadline (design system §6): the countdown the header status
  /// strip shows and the window inside which a response is accepted. Null
  /// falls back to the document-level [HudDocument.ttl], then to no
  /// deadline.
  final Duration? ttl;

  /// Replay-protection nonce for this decision. The bridge rejects late or
  /// replayed `(decisionId, nonce)` pairs; a rejection is terminal for the
  /// decision. Null when the agent supplies none.
  final String? nonce;

  /// Owning agent name (design system §6: decisions always show the agent
  /// name). Rendered in the decision frame header; null when unknown.
  final String? agent;
}

/// A confirm/cancel decision. Compiled through the same choice machinery as
/// [HudChoiceBlock]; [decisionId] correlates the response. High-risk confirms
/// additionally require the hold-to-focus gesture step before tap can answer
/// (design system §6); the compiler surfaces the risk as a header status tag.
final class HudConfirmBlock extends HudBlock {
  const HudConfirmBlock({
    required super.elementId,
    required this.prompt,
    this.confirmLabel = 'Confirm',
    this.cancelLabel = 'Cancel',
    this.selectedOptionId,
    this.decisionId,
    this.risk = HudRisk.low,
    this.ttl,
    this.nonce,
    this.stakes,
    this.agent,
  });

  final String prompt;
  final String confirmLabel;
  final String cancelLabel;

  /// Focused option (`${elementId}-confirm` or `${elementId}-cancel`).
  /// Defaults to cancel: an accidental tap or a timeout never confirms.
  final HudElementId? selectedOptionId;

  final String? decisionId;

  /// Risk level of the approval (design system §6). Defaults to [HudRisk.low].
  final HudRisk risk;

  /// Decision deadline (design system §6), same semantics as
  /// [HudChoiceBlock.ttl].
  final Duration? ttl;

  /// Replay-protection nonce for this decision, same semantics as
  /// [HudChoiceBlock.nonce].
  final String? nonce;

  /// What is at stake in this approval (design system §6 high-risk target:
  /// the stakes are the largest thing on screen). Pre-formatted by the
  /// agent, exactly as it must be read — no currency parsing. Null when
  /// the approval has no explicit stakes.
  final String? stakes;

  /// Owning agent name (design system §6: decisions always show the agent
  /// name). Rendered in the decision frame header; null when unknown.
  final String? agent;
}

final class HudIconBlock extends HudBlock {
  const HudIconBlock({required super.elementId, required this.iconId});

  /// Catalog icon key (for example `mic`, `battery`, `alert`).
  final String iconId;
}

final class HudDividerBlock extends HudBlock {
  const HudDividerBlock({required super.elementId});
}

/// Header row: title left, status glyphs right (design system §5.1). Always
/// the first row of a document that has one.
final class HudHeaderBlock extends HudBlock {
  const HudHeaderBlock({
    required super.elementId,
    required this.title,
    this.statusIconIds = const [],
    this.agent,
  });

  final String title;

  /// Icon names for the right-aligned status glyphs.
  final List<String> statusIconIds;

  /// Owning agent name, shown next to the title.
  final String? agent;
}

/// Inline count/label badge; the compiler places it in the header when
/// present (design system §5.1). Exactly one of [count]/[label] is required;
/// [count] wins when both are set.
final class HudBadgeBlock extends HudBlock {
  const HudBadgeBlock({required super.elementId, this.count, this.label});

  final int? count;
  final String? label;
}

/// One gesture hint inside a [HudFooterBlock].
final class HudFooterHint {
  const HudFooterHint({required this.gesture, required this.label});

  final String gesture;
  final String label;
}

/// Hint bar: what each available gesture does (design system §5.1). Empty
/// hints means auto-generate from available actions (compiler-side).
///
/// Read-only footers instead carry [source]/[freshness] provenance: who
/// produced the page and how fresh it is. A footer with both renders the
/// hints; provenance is the read-only variant.
final class HudFooterBlock extends HudBlock {
  const HudFooterBlock({
    required super.elementId,
    this.hints = const [],
    this.source,
    this.freshness,
  });

  final List<HudFooterHint> hints;

  /// Producer of a read-only page (for example `Host monitor`).
  final String? source;

  /// Freshness of a read-only page (for example `live` or `5 min ago`).
  final String? freshness;
}

/// Large numeric statistic (design system §5.2, Tier 2). Renders as a raster
/// figure; the text fallback is `label: value unit delta`.
final class HudStatBlock extends HudBlock {
  const HudStatBlock({
    required super.elementId,
    required this.value,
    this.unit,
    this.label,
    this.delta,
    this.trend = const [],
  });

  /// Display value, pre-formatted by the agent.
  final String value;
  final String? unit;
  final String? label;

  /// Change indicator (for example `+2`); rendered with a trend arrow when
  /// it starts with a sign or arrow.
  final String? delta;

  /// Optional sparkline data for the trend.
  final List<double> trend;
}

/// Compact trend sparkline (design system §5.2).
final class HudSparkBlock extends HudBlock {
  const HudSparkBlock({
    required super.elementId,
    required this.series,
    this.label,
    this.range,
  });

  final List<double> series;
  final String? label;

  /// Optional `[min, max]` display range.
  final List<double>? range;
}

/// One series inside a [HudLineBlock].
final class HudLineSeries {
  const HudLineSeries({required this.name, required this.points});

  final String name;
  final List<double> points;
}

/// Multi-series line chart (design system §5.2). Series are separated by
/// intensity and dash pattern, never colour.
final class HudLineBlock extends HudBlock {
  const HudLineBlock({
    required super.elementId,
    required this.series,
    this.xLabel,
    this.yLabel,
  });

  final List<HudLineSeries> series;
  final String? xLabel;
  final String? yLabel;
}

/// Orientation of a [HudBarBlock].
enum HudBarOrientation {
  vertical,
  horizontal,
}

/// One bar inside a [HudBarBlock].
final class HudBarEntry {
  const HudBarEntry({required this.label, required this.value});

  final String label;
  final double value;
}

/// Bar chart (design system §5.2). Outlined bars are preferred over filled
/// when there are more than six.
final class HudBarBlock extends HudBlock {
  const HudBarBlock({
    required super.elementId,
    required this.bars,
    this.orientation = HudBarOrientation.vertical,
  });

  final List<HudBarEntry> bars;
  final HudBarOrientation orientation;
}

/// A value against a range (design system §5.2, Phase D8): a horizontal
/// gauge with optional threshold ticks. The agent supplies numbers; the
/// phone paints the marks.
final class HudGaugeBlock extends HudBlock {
  const HudGaugeBlock({
    required super.elementId,
    required this.value,
    this.min = 0,
    this.max = 100,
    this.thresholds = const [],
    this.label,
    this.unit,
  });

  final double value;
  final double min;
  final double max;

  /// Ascending tick positions strictly inside `(min, max)`; at most
  /// [HudDocument.maximumGaugeThresholds].
  final List<double> thresholds;
  final String? label;
  final String? unit;
}

/// One event inside a [HudTimelineBlock].
final class HudTimelineEvent {
  const HudTimelineEvent({
    required this.t,
    required this.label,
    this.emphasis = HudEmphasis.primary,
  });

  /// Position in the same unit as the timeline window.
  final double t;
  final String label;
  final HudEmphasis emphasis;
}

/// Events on a time axis (design system §5.2, Phase D8). Times are plain
/// numbers in whatever unit the agent picks (minutes from now, hours of the
/// day); [startLabel] and [endLabel] are the agent's own formatted end
/// labels, so the phone never formats a time zone.
final class HudTimelineBlock extends HudBlock {
  const HudTimelineBlock({
    required super.elementId,
    required this.events,
    required this.windowStart,
    required this.windowEnd,
    this.now,
    this.startLabel,
    this.endLabel,
  });

  final List<HudTimelineEvent> events;
  final double windowStart;
  final double windowEnd;

  /// Optional "now" marker inside the window.
  final double? now;
  final String? startLabel;
  final String? endLabel;
}

/// One calendar block inside a [HudDaystripBlock].
final class HudDaystripEntry {
  const HudDaystripEntry({
    required this.start,
    required this.end,
    required this.label,
    this.emphasis = HudEmphasis.primary,
  });

  /// Hours of the day (fractions allowed): 9.5 is 09:30.
  final double start;
  final double end;
  final String label;
  final HudEmphasis emphasis;
}

/// Calendar blocks over a range of hours (design system §5.2, Phase D8).
/// Overlapping blocks stack in lanes.
final class HudDaystripBlock extends HudBlock {
  const HudDaystripBlock({
    required super.elementId,
    required this.rangeStart,
    required this.rangeEnd,
    required this.blocks,
    this.now,
  });

  /// Hours of the day the strip spans, `0 <= start < end <= 24`.
  final double rangeStart;
  final double rangeEnd;
  final List<HudDaystripEntry> blocks;

  /// Optional "now" marker, in hours.
  final double? now;
}

/// A picture the wearer needs to see (design system §5.2, Tier 2 `image`).
///
/// [source] holds validated PNG or JPEG bytes (never a URL: the phone does
/// not fetch anything). Pixel drivers decode it in the raster step, fit it
/// into the container per [fit], and dither it to 16 levels. [alt] is the
/// required text fallback for text-only drivers and for a page whose image
/// budget is spent. Images are the only raster the lint marks unstyled
/// (`IMAGE_UNSTYLED`): use a figure for data.
final class HudImageBlock extends HudBlock {
  const HudImageBlock({
    required super.elementId,
    required this.source,
    required this.alt,
    this.fit = HudImageFit.contain,
  });

  final HudImageSource source;

  /// Short text fallback; required and non-blank.
  final String alt;

  final HudImageFit fit;
}

/// Column split for a [HudRowBlock] (design system §5.4).
enum HudRowSplit {
  half,
  third,
  twoThirds,
}

/// Vertical stack container: children render top-to-bottom in place
/// (design system §5.4). Composition only; no absolute positioning.
final class HudStackBlock extends HudBlock {
  const HudStackBlock({required super.elementId, required this.children});

  final List<HudBlock> children;
}

/// Horizontal row container with a fixed column split. Exactly two children;
/// the split decides their column widths.
final class HudRowBlock extends HudBlock {
  const HudRowBlock({
    required super.elementId,
    required this.split,
    required this.children,
  });

  final HudRowSplit split;
  final List<HudBlock> children;
}

/// 2×2 tile grid container: one to four children, each tile maps to at most
/// one image container on devices that support it (design system §5.4).
final class HudTilesBlock extends HudBlock {
  const HudTilesBlock({required super.elementId, required this.children});

  final List<HudBlock> children;
}

/// Bordered region container: border `rule` token, radius token, optional
/// title (design system §5.4). Never a filled panel.
final class HudCardBlock extends HudBlock {
  const HudCardBlock({
    required super.elementId,
    required this.children,
    this.title,
  });

  final List<HudBlock> children;
  final String? title;
}

/// A complete semantic UI request: a prioritized, optionally expiring bundle
/// of [HudBlock]s.
final class HudDocument {
  HudDocument({
    required this.documentId,
    required this.blocks,
    this.priority = HudPriority.p2Standard,
    this.ttl,
    this.nonce,
    this.title,
    this.revision,
    this.dataModel,
    this.binds,
    this.space,
    this.menuItems = const <HudMenuItem>[],
    this.wake = false,
  }) {
    validate();
  }

  /// Stable id of the logical document. Renders of the same documentId
  /// replace each other; dedupe by (documentId, nonce) guards replays.
  final String documentId;

  final List<HudBlock> blocks;

  final HudPriority priority;

  /// Time-to-live. Null means "until replaced or dismissed".
  final Duration? ttl;

  /// Replay-protection nonce. Two submissions with the same documentId and
  /// nonce are duplicates and are ignored by the arbiter.
  final String? nonce;

  /// Optional short title shown in the page indicator/footer when present.
  final String? title;

  /// Per-`documentId` revision that only increases, carried on `ui.render`
  /// and `ui.update` (G2_HUD_DESIGN_SYSTEM.md §3). Null when unset. The wire
  /// layer drops stale or duplicate revisions; the document model only
  /// carries the value.
  final int? revision;

  /// Initial surface data model (A2UI-style structure/data split, design
  /// system §3). `ui.update` patches it; blocks bound into it resolve their
  /// values at wire-mapping time. Null when the document is self-contained.
  final Map<String, Object?>? dataModel;

  /// Data-model binding index (design system §3): element id → normalized
  /// bind path for components the wire declared with `bind`. Null when no
  /// component binds. A bind target must be a text or a stat component;
  /// [validate] enforces the path grammar and the target type. The wire
  /// layer resolves bound text from [dataModel] at parse time; `ui.update`
  /// re-resolves it when a data patch lands.
  final Map<String, String>? binds;

  /// The space the agent asked for (contract revision 8), or null when it
  /// did not say. Read [effectiveSpace] for the resolved value.
  final HudSpace? space;

  /// Items this surface adds to the hold menu (contract revision 12), at
  /// most [maximumMenuItems]. Selecting one sends `ui.event` `menu` to the
  /// owner. Empty when the agent offers none.
  final List<HudMenuItem> menuItems;

  /// Whether this document may light a sleeping display (contract revision
  /// 13): a reply the wearer is waiting for. Honored for focus documents
  /// only; wearer preferences such as quiet hours still apply first.
  final bool wake;

  /// The space this document lives in: always `interrupt` for a decision,
  /// else the requested one, else `interrupt` for a `p0`/`p1` priority,
  /// else `focus`.
  HudSpace get effectiveSpace {
    if (hasDecision) {
      return HudSpace.interrupt;
    }
    return space ??
        (priority.index <= HudPriority.p1Urgent.index
            ? HudSpace.interrupt
            : HudSpace.focus);
  }

  /// True when any block (at any depth) is a choice or confirm decision.
  bool get hasDecision => blocks.any(_blockHasDecision);

  static bool _blockHasDecision(HudBlock block) => switch (block) {
    HudChoiceBlock() || HudConfirmBlock() => true,
    HudStackBlock(:final children) ||
    HudRowBlock(:final children) ||
    HudTilesBlock(:final children) ||
    HudCardBlock(:final children) => children.any(_blockHasDecision),
    _ => false,
  };

  /// Maximum total UTF-8 text bytes across all blocks. Mirrors the G2
  /// full-page text limit (`g2MaximumTextPageUtf8Bytes`) so a document that
  /// validates here also fits the strictest current driver.
  static const int maximumTextBytes = 2000;

  /// Maximum blocks per document, counting blocks nested inside containers.
  static const int maximumBlocks = 24;

  /// Maximum children per [HudTilesBlock] (2×2 grid).
  static const int maximumTilesPerGrid = 4;

  /// Maximum options per choice/confirm UI.
  static const int maximumOptions = 8;

  /// Maximum list items per list block.
  static const int maximumListItems = 32;

  /// Maximum series per [HudLineBlock] (design system §5.2).
  static const int maximumLineSeries = 3;

  /// Maximum bars per [HudBarBlock] (design system §5.2).
  static const int maximumBarEntries = 12;

  /// Maximum threshold ticks on a [HudGaugeBlock].
  static const int maximumGaugeThresholds = 4;

  /// Maximum events on a [HudTimelineBlock].
  static const int maximumTimelineEvents = 8;

  /// Maximum calendar blocks on a [HudDaystripBlock].
  static const int maximumDaystripBlocks = 12;

  /// Maximum characters in a timeline event or daystrip block label.
  static const int maximumFigureLabelCharacters = 24;

  /// Maximum agent items on one surface's hold menu.
  static const int maximumMenuItems = 3;

  /// Maximum characters in a hold-menu item label.
  static const int maximumMenuLabelCharacters = 24;

  /// Maximum UTF-8 bytes in a [HudListItem.url].
  static const int maximumLinkUrlBytes = 2048;

  /// Maximum [HudImageBlock]s per document. A bound on the memory and
  /// transfer one document can ask for (each image may carry 256 KiB).
  static const int maximumImageBlocks = 4;

  /// Maximum characters in a [HudImageBlock] `alt` text.
  static const int maximumImageAltCharacters = 80;

  /// Maximum container nesting depth (design system §5.4). A top-level
  /// container is depth 0; containers may sit at depths
  /// 0..maximumContainerDepth-1, so this is the number of container levels.
  static const int maximumContainerDepth = 3;

  static final RegExp _controlCharacters = RegExp(r'[\u0000-\u0008\u000b\u000c'
      r'\u000e-\u001f\u007f]');

  /// Throws [HudValidationException] when the document is structurally or
  /// semantically invalid.
  void validate() {
    if (documentId.trim().isEmpty) {
      throw const HudValidationException('documentId must not be empty.');
    }
    if (menuItems.length > maximumMenuItems) {
      throw HudValidationException(
        'Document has ${menuItems.length} menu items; maximum is '
        '$maximumMenuItems.',
      );
    }
    final menuIds = <String>{};
    for (final item in menuItems) {
      final label = item.label.trim();
      if (label.isEmpty || item.label.length > maximumMenuLabelCharacters) {
        throw HudValidationException(
          'Menu item "${item.itemId.value}" needs a label of 1 to '
          '$maximumMenuLabelCharacters characters.',
        );
      }
      _rejectControlCharacters(item.label, item.itemId);
      if (!menuIds.add(item.itemId.value)) {
        throw HudValidationException(
          'Duplicate menu item id "${item.itemId.value}".',
        );
      }
    }
    if (blocks.isEmpty) {
      throw const HudValidationException('blocks must not be empty.');
    }
    final totalBlocks = _countBlocks(blocks);
    if (totalBlocks > maximumBlocks) {
      throw HudValidationException(
        'Document has $totalBlocks blocks; maximum is $maximumBlocks.',
      );
    }
    if (ttl != null && ttl! < const Duration(seconds: 1)) {
      throw const HudValidationException('ttl must be at least 1 second.');
    }
    if (space == HudSpace.glance && hasDecision) {
      throw const HudValidationException(
        'A glance widget cannot hold a decision; decisions are interrupts.',
      );
    }

    final imageBlocks = _countImages(blocks);
    if (imageBlocks > maximumImageBlocks) {
      throw HudValidationException(
        'Document has $imageBlocks images; maximum is $maximumImageBlocks.',
      );
    }

    final seenIds = <String>{};
    var totalTextBytes = 0;
    for (final block in blocks) {
      totalTextBytes += _validateTree(block, seenIds, 0);
    }
    if (totalTextBytes > maximumTextBytes) {
      throw HudValidationException(
        'Total text is $totalTextBytes UTF-8 bytes; maximum is '
        '$maximumTextBytes.',
      );
    }
    _validateBinds(seenIds);
  }

  /// Validates the [binds] index: every path must be well formed and every
  /// target must be a known text or stat component. The wire layer rejects the same
  /// conditions earlier with machine-readable codes; this check guards
  /// programmatic construction.
  void _validateBinds(Set<String> seenIds) {
    final binds = this.binds;
    if (binds == null || binds.isEmpty) {
      return;
    }
    final textIds = <String>{
      for (final block in blocks) ..._collectBindableIds(block),
    };
    for (final entry in binds.entries) {
      normalizeBindPath(entry.value); // throws on a malformed path
      if (!seenIds.contains(entry.key)) {
        throw HudValidationException(
          'Bind targets unknown component "${entry.key}".',
        );
      }
      if (!textIds.contains(entry.key)) {
        throw HudValidationException(
          'Bind target "${entry.key}" is not a text or stat component; '
          'binds are only supported on text and stat values.',
        );
      }
    }
  }

  static Iterable<String> _collectBindableIds(HudBlock block) sync* {
    if (block is HudTextBlock || block is HudStatBlock) {
      yield block.elementId.value;
    }
    switch (block) {
      case HudStackBlock(:final children):
      case HudRowBlock(:final children):
      case HudTilesBlock(:final children):
      case HudCardBlock(:final children):
        for (final child in children) {
          yield* _collectBindableIds(child);
        }
      default:
        break;
    }
  }

  /// Splits a wire bind path into its dot-separated segments. Accepts an
  /// optional leading `$.` prefix (JSONPath convention). Throws when a
  /// segment is empty or contains any whitespace — including padding and
  /// interior spaces, so a malformed path is rejected instead of silently
  /// trimmed.
  static final RegExp _bindWhitespace = RegExp(r'\s');

  static List<String> parseBindSegments(String path) {
    var normalized = path;
    if (normalized.startsWith(r'$.')) {
      normalized = normalized.substring(2);
    }
    final segments = normalized.split('.');
    for (final segment in segments) {
      if (segment.isEmpty || _bindWhitespace.hasMatch(segment)) {
        throw const HudValidationException(
          'Bind path segments must be non-empty and whitespace-free.',
        );
      }
    }
    return segments;
  }

  /// The normalized (dot-joined, prefix-free) form of a bind path; throws
  /// on a malformed path.
  static String normalizeBindPath(String path) =>
      parseBindSegments(path).join('.');

  /// Resolves [path] inside [model], or null when any segment is missing or
  /// a non-map value blocks the walk.
  static Object? resolveDataModelPath(
    Map<String, Object?>? model,
    String path,
  ) {
    if (model == null) {
      return null;
    }
    Object? current = model;
    for (final segment in parseBindSegments(path)) {
      if (current is! Map<String, Object?>) {
        return null;
      }
      if (!current.containsKey(segment)) {
        return null;
      }
      current = current[segment];
    }
    return current;
  }

  /// Formats a data-model value for in-place text rendering: strings pass
  /// through, integral doubles lose the trailing `.0`, booleans become
  /// `true`/`false`, null becomes the empty string.
  static String formatHudDataValue(Object? value) => switch (value) {
    null => '',
    final String text => text,
    final int number => '$number',
    final double number => number == number.roundToDouble()
        ? '${number.toInt()}'
        : '$number',
    final bool flag => flag ? 'true' : 'false',
    _ => '$value',
  };

  /// Element ids of text components bound to [path] (normalized or raw;
  /// both forms match). Empty when nothing binds the path.
  Iterable<String> elementIdsBoundTo(String path) {
    final binds = this.binds;
    if (binds == null || binds.isEmpty) {
      return const [];
    }
    final normalized = normalizeBindPath(path);
    return binds.entries
        .where((entry) => normalizeBindPath(entry.value) == normalized)
        .map((entry) => entry.key);
  }

  /// Counts every block in the tree, including blocks nested inside
  /// containers. Containers themselves count once, at their own position.
  static int _countBlocks(Iterable<HudBlock> blocks) {
    var count = 0;
    void walk(HudBlock block) {
      count += 1;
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
    for (final block in blocks) {
      walk(block);
    }
    return count;
  }

  static int _countImages(Iterable<HudBlock> blocks) {
    var count = 0;
    void walk(HudBlock block) {
      if (block is HudImageBlock) {
        count += 1;
      }
      final children = switch (block) {
        HudStackBlock() => block.children,
        HudRowBlock() => block.children,
        HudTilesBlock() => block.children,
        HudCardBlock() => block.children,
        _ => null,
      };
      if (children != null) {
        children.forEach(walk);
      }
    }
    blocks.forEach(walk);
    return count;
  }

  /// Rejects a container nested deeper than [HudDocument.maximumContainerDepth].
  /// A top-level container is depth 0; its children depth 1, and so on, so
  /// containers may sit at depths 0..maximumContainerDepth-1.
  static void _rejectTooDeep(int depth, HudElementId blockId) {
    if (depth >= HudDocument.maximumContainerDepth) {
      throw HudValidationException(
        'Container "${blockId.value}" nests deeper than the maximum depth '
        '${HudDocument.maximumContainerDepth}.',
      );
    }
  }

  /// Validates [block] and everything nested inside it; [depth] is the
  /// block's own nesting depth (top-level is 0). Returns the UTF-8 text
  /// bytes of the block and its descendants.
  int _validateTree(HudBlock block, Set<String> seenIds, int depth) {
    if (!seenIds.add(block.elementId.value)) {
      throw HudValidationException(
        'Duplicate element id "${block.elementId.value}".',
      );
    }
    var bytes = 0;
    switch (block) {
      case HudStackBlock(:final children):
        _rejectTooDeep(depth, block.elementId);
        if (children.isEmpty) {
          throw const HudValidationException('Stack has no children.');
        }
        for (final child in children) {
          bytes += _validateTree(child, seenIds, depth + 1);
        }
      case HudRowBlock(:final children):
        _rejectTooDeep(depth, block.elementId);
        if (children.length != 2) {
          throw HudValidationException(
            'Row needs exactly 2 children; got ${children.length}.',
          );
        }
        for (final child in children) {
          bytes += _validateTree(child, seenIds, depth + 1);
        }
      case HudTilesBlock(:final children):
        _rejectTooDeep(depth, block.elementId);
        if (children.isEmpty || children.length > maximumTilesPerGrid) {
          throw HudValidationException(
            'Tiles needs 1..$maximumTilesPerGrid children; got '
            '${children.length}.',
          );
        }
        for (final child in children) {
          bytes += _validateTree(child, seenIds, depth + 1);
        }
      case HudCardBlock(:final children, :final title):
        _rejectTooDeep(depth, block.elementId);
        if (children.isEmpty) {
          throw const HudValidationException('Card has no children.');
        }
        if (title != null) {
          _rejectControlCharacters(title, block.elementId);
          bytes += title.length;
        }
        for (final child in children) {
          bytes += _validateTree(child, seenIds, depth + 1);
        }
      case HudTextBlock(:final text):
        _rejectControlCharacters(text, block.elementId);
        bytes += text.length;
      case HudKeyValueBlock(:final entries):
        if (entries.isEmpty) {
          throw const HudValidationException('KeyValue block has no entries.');
        }
        for (final entry in entries) {
          _rejectControlCharacters(entry.label, block.elementId);
          _rejectControlCharacters(entry.value, block.elementId);
          bytes += entry.label.length + entry.value.length;
        }
      case HudStatusBlock(:final label):
        _rejectControlCharacters(label, block.elementId);
        bytes += label.length;
      case HudProgressBlock(:final fraction, :final label):
        if (fraction.isNaN || fraction < 0 || fraction > 1) {
          throw const HudValidationException('Progress fraction must be 0..1.');
        }
        if (label != null) {
          _rejectControlCharacters(label, block.elementId);
          bytes += label.length;
        }
      case HudListBlock(:final items, :final selectedItemId):
        if (items.isEmpty) {
          throw const HudValidationException('List block has no items.');
        }
        if (items.length > maximumListItems) {
          throw HudValidationException(
            'List has ${items.length} items; maximum is $maximumListItems.',
          );
        }
        final itemIds = <String>{};
        for (final item in items) {
          _rejectControlCharacters(item.text, block.elementId);
          if (!itemIds.add(item.itemId.value)) {
            throw HudValidationException(
              'Duplicate list item id "${item.itemId.value}".',
            );
          }
          bytes += item.text.length;
          final url = item.url;
          if (url != null) {
            if (utf8.encode(url).length > maximumLinkUrlBytes) {
              throw HudValidationException(
                'Link url of "${item.itemId.value}" is over '
                '$maximumLinkUrlBytes UTF-8 bytes.',
              );
            }
            if (!isHudLinkUrl(url)) {
              throw HudValidationException(
                'Link url of "${item.itemId.value}" must be an absolute '
                'https or http address with no credentials.',
              );
            }
          }
        }
        if (selectedItemId != null &&
            !items.any((item) => item.itemId == selectedItemId)) {
          throw const HudValidationException(
            'List selectedItemId is not among the items.',
          );
        }
      case HudChoiceBlock(
        :final prompt,
        :final options,
        :final selectedOptionId,
        :final ttl,
        :final nonce,
      ):
        _rejectControlCharacters(prompt, block.elementId);
        bytes += prompt.length;
        _validateOptions(options, block.elementId);
        _validateDeadline(ttl, nonce, block.elementId);
        _validateMultiSelect(block);
        if (selectedOptionId != null &&
            !options.any((option) => option.optionId == selectedOptionId) &&
            !(block.multiple &&
                selectedOptionId.value == block.doneOptionId)) {
          throw const HudValidationException(
            'Choice selectedOptionId is not among the options.',
          );
        }
      case HudConfirmBlock(
        :final prompt,
        :final selectedOptionId,
        :final ttl,
        :final nonce,
      ):
        _rejectControlCharacters(prompt, block.elementId);
        bytes += prompt.length;
        if (block.stakes != null) {
          _rejectControlCharacters(block.stakes!, block.elementId);
          bytes += block.stakes!.length;
        }
        _validateDeadline(ttl, nonce, block.elementId);
        if (selectedOptionId != null &&
            selectedOptionId.value != '${block.elementId.value}-confirm' &&
            selectedOptionId.value != '${block.elementId.value}-cancel') {
          throw const HudValidationException(
            'Confirm selectedOptionId must be the confirm or cancel option.',
          );
        }
      case HudIconBlock(:final iconId):
        if (iconId.trim().isEmpty) {
          throw const HudValidationException('Icon block has no iconId.');
        }
      case HudDividerBlock():
        break;
      case HudHeaderBlock(:final title, :final statusIconIds, :final agent):
        _rejectControlCharacters(title, block.elementId);
        if (title.trim().isEmpty) {
          throw const HudValidationException('Header title must not be empty.');
        }
        for (final iconId in statusIconIds) {
          if (iconId.trim().isEmpty) {
            throw const HudValidationException(
              'Header status icon has no id.',
            );
          }
        }
        if (agent != null) {
          _rejectControlCharacters(agent, block.elementId);
        }
        bytes += title.length + (agent?.length ?? 0);
      case HudBadgeBlock(:final count, :final label):
        if (count == null && label == null) {
          throw const HudValidationException('Badge needs count or label.');
        }
        if (count != null && count < 0) {
          throw const HudValidationException('Badge count must be >= 0.');
        }
        if (label != null) {
          _rejectControlCharacters(label, block.elementId);
          bytes += label.length;
        }
      case HudFooterBlock(:final hints, :final source, :final freshness):
        for (final hint in hints) {
          _rejectControlCharacters(hint.gesture, block.elementId);
          _rejectControlCharacters(hint.label, block.elementId);
          bytes += hint.gesture.length + hint.label.length;
        }
        if (source != null) {
          _rejectControlCharacters(source, block.elementId);
          bytes += source.length;
        }
        if (freshness != null) {
          _rejectControlCharacters(freshness, block.elementId);
          bytes += freshness.length;
        }
      case HudStatBlock(:final value, :final unit, :final label, :final delta):
        _rejectControlCharacters(value, block.elementId);
        if (value.trim().isEmpty) {
          throw const HudValidationException('Stat value must not be empty.');
        }
        if (unit != null) {
          _rejectControlCharacters(unit, block.elementId);
        }
        if (label != null) {
          _rejectControlCharacters(label, block.elementId);
        }
        if (delta != null) {
          _rejectControlCharacters(delta, block.elementId);
        }
        bytes += value.length +
            (unit?.length ?? 0) +
            (label?.length ?? 0) +
            (delta?.length ?? 0);
      case HudSparkBlock(:final series, :final label, :final range):
        if (series.isEmpty) {
          throw const HudValidationException('Spark series must not be empty.');
        }
        if (range != null && (range.length != 2 || range[0] > range[1])) {
          throw const HudValidationException(
            'Spark range must be [min, max] with min <= max.',
          );
        }
        if (label != null) {
          _rejectControlCharacters(label, block.elementId);
          bytes += label.length;
        }
      case HudLineBlock(:final series, :final xLabel, :final yLabel):
        if (series.isEmpty || series.length > maximumLineSeries) {
          throw HudValidationException(
            'Line needs 1..$maximumLineSeries series; got ${series.length}.',
          );
        }
        for (final lineSeries in series) {
          _rejectControlCharacters(lineSeries.name, block.elementId);
          if (lineSeries.points.isEmpty) {
            throw const HudValidationException('Line series has no points.');
          }
          bytes += lineSeries.name.length;
        }
        if (xLabel != null) {
          _rejectControlCharacters(xLabel, block.elementId);
        }
        if (yLabel != null) {
          _rejectControlCharacters(yLabel, block.elementId);
        }
        bytes += (xLabel?.length ?? 0) + (yLabel?.length ?? 0);
      case HudImageBlock(:final alt):
        if (alt.trim().isEmpty) {
          throw HudValidationException(
            'Image "${block.elementId.value}" needs alt text.',
          );
        }
        if (alt.runes.length > maximumImageAltCharacters) {
          throw HudValidationException(
            'Image alt text is longer than $maximumImageAltCharacters '
            'characters.',
          );
        }
        _rejectControlCharacters(alt, block.elementId);
        bytes += alt.length;
      case HudGaugeBlock():
        bytes += _validateGauge(block);
      case HudTimelineBlock():
        bytes += _validateTimeline(block);
      case HudDaystripBlock():
        bytes += _validateDaystrip(block);
      case HudBarBlock(:final bars):
        if (bars.isEmpty || bars.length > maximumBarEntries) {
          throw HudValidationException(
            'Bar needs 1..$maximumBarEntries bars; got ${bars.length}.',
          );
        }
        for (final bar in bars) {
          _rejectControlCharacters(bar.label, block.elementId);
          bytes += bar.label.length;
        }
    }
    return bytes;
  }

  int _validateGauge(HudGaugeBlock block) {
    final id = block.elementId.value;
    if (!_finite(block.value) || !_finite(block.min) || !_finite(block.max)) {
      throw HudValidationException('Gauge "$id" needs finite numbers.');
    }
    if (block.min >= block.max) {
      throw HudValidationException('Gauge "$id" needs min < max.');
    }
    if (block.thresholds.length > maximumGaugeThresholds) {
      throw HudValidationException(
        'Gauge "$id" has ${block.thresholds.length} thresholds; maximum is '
        '$maximumGaugeThresholds.',
      );
    }
    var previous = block.min;
    for (final threshold in block.thresholds) {
      if (!_finite(threshold) ||
          threshold <= previous ||
          threshold >= block.max) {
        throw HudValidationException(
          'Gauge "$id" thresholds must ascend strictly inside (min, max).',
        );
      }
      previous = threshold;
    }
    var bytes = 0;
    for (final text in [block.label, block.unit]) {
      if (text != null) {
        _rejectControlCharacters(text, block.elementId);
        bytes += text.length;
      }
    }
    return bytes;
  }

  void _validateFigureLabel(String label, HudElementId blockId) {
    _rejectControlCharacters(label, blockId);
    if (label.trim().isEmpty) {
      throw HudValidationException('"${blockId.value}" has a blank label.');
    }
    if (label.runes.length > maximumFigureLabelCharacters) {
      throw HudValidationException(
        'A label in "${blockId.value}" is longer than '
        '$maximumFigureLabelCharacters characters.',
      );
    }
  }

  int _validateTimeline(HudTimelineBlock block) {
    final id = block.elementId.value;
    if (!_finite(block.windowStart) ||
        !_finite(block.windowEnd) ||
        block.windowStart >= block.windowEnd) {
      throw HudValidationException('Timeline "$id" needs window start < end.');
    }
    if (block.events.isEmpty || block.events.length > maximumTimelineEvents) {
      throw HudValidationException(
        'Timeline needs 1..$maximumTimelineEvents events; got '
        '${block.events.length}.',
      );
    }
    var bytes = 0;
    for (final event in block.events) {
      if (!_finite(event.t) ||
          event.t < block.windowStart ||
          event.t > block.windowEnd) {
        throw HudValidationException(
          'A timeline event in "$id" is outside the window.',
        );
      }
      _validateFigureLabel(event.label, block.elementId);
      bytes += event.label.length;
    }
    final now = block.now;
    if (now != null &&
        (!_finite(now) || now < block.windowStart || now > block.windowEnd)) {
      throw HudValidationException('Timeline "$id" now is outside the window.');
    }
    for (final text in [block.startLabel, block.endLabel]) {
      if (text != null) {
        _rejectControlCharacters(text, block.elementId);
        if (text.runes.length > maximumFigureLabelCharacters) {
          throw HudValidationException(
            'A window label in "$id" is longer than '
            '$maximumFigureLabelCharacters characters.',
          );
        }
        bytes += text.length;
      }
    }
    return bytes;
  }

  int _validateDaystrip(HudDaystripBlock block) {
    final id = block.elementId.value;
    if (!_finite(block.rangeStart) ||
        !_finite(block.rangeEnd) ||
        block.rangeStart < 0 ||
        block.rangeEnd > 24 ||
        block.rangeStart >= block.rangeEnd) {
      throw HudValidationException(
        'Daystrip "$id" needs a range of hours 0 <= start < end <= 24.',
      );
    }
    if (block.blocks.isEmpty || block.blocks.length > maximumDaystripBlocks) {
      throw HudValidationException(
        'Daystrip needs 1..$maximumDaystripBlocks blocks; got '
        '${block.blocks.length}.',
      );
    }
    var bytes = 0;
    for (final entry in block.blocks) {
      if (!_finite(entry.start) ||
          !_finite(entry.end) ||
          entry.start >= entry.end ||
          entry.start < block.rangeStart ||
          entry.end > block.rangeEnd) {
        throw HudValidationException(
          'A daystrip block in "$id" must satisfy range start <= start < '
          'end <= range end.',
        );
      }
      _validateFigureLabel(entry.label, block.elementId);
      bytes += entry.label.length;
    }
    final now = block.now;
    if (now != null &&
        (!_finite(now) || now < block.rangeStart || now > block.rangeEnd)) {
      throw HudValidationException('Daystrip "$id" now is outside the range.');
    }
    return bytes;
  }

  /// Validates the multi-select fields of [block] (Phase D8). The single
  /// choice form must not carry any of them.
  void _validateMultiSelect(HudChoiceBlock block) {
    final id = block.elementId.value;
    if (!block.multiple) {
      if (block.minSelected != 0 ||
          block.maxSelected != null ||
          block.checkedOptionIds.isNotEmpty) {
        throw HudValidationException(
          'Choice "$id" sets minSelected, maxSelected, or checked options '
          'without multiple: true.',
        );
      }
      return;
    }
    if (block.decisionId == null) {
      throw HudValidationException(
        'Choice "$id" is multi-select and needs a decisionId; send it with '
        'hud_decide.',
      );
    }
    final count = block.options.length;
    final max = block.effectiveMaxSelected;
    if (block.minSelected < 0 || block.minSelected > count) {
      throw HudValidationException(
        'Choice "$id" minSelected must be 0..$count.',
      );
    }
    if (max < 1 || max > count) {
      throw HudValidationException('Choice "$id" maxSelected must be 1..$count.');
    }
    if (block.minSelected > max) {
      throw HudValidationException(
        'Choice "$id" minSelected is larger than maxSelected.',
      );
    }
    final seen = <String>{};
    for (final checked in block.checkedOptionIds) {
      if (!block.options.any((option) => option.optionId == checked)) {
        throw HudValidationException(
          'Choice "$id" checks "${checked.value}", which is not an option.',
        );
      }
      if (!seen.add(checked.value)) {
        throw HudValidationException(
          'Choice "$id" checks "${checked.value}" twice.',
        );
      }
    }
    if (seen.length > max) {
      throw HudValidationException(
        'Choice "$id" starts with ${seen.length} options checked; '
        'maxSelected is $max.',
      );
    }
  }

  static bool _finite(double value) => value.isFinite;

  /// Validates a decision block's deadline fields (design system §6): the
  /// ttl is at least one second, and a supplied nonce is not blank. The
  /// nonce is an opaque machine value, so control characters are allowed.
  void _validateDeadline(
    Duration? ttl,
    String? nonce,
    HudElementId blockId,
  ) {
    if (ttl != null && ttl < const Duration(seconds: 1)) {
      throw HudValidationException(
        'ttl in "${blockId.value}" must be at least 1 second.',
      );
    }
    if (nonce != null && nonce.trim().isEmpty) {
      throw HudValidationException(
        'nonce in "${blockId.value}" must not be blank.',
      );
    }
  }

  void _validateOptions(List<HudChoiceOption> options, HudElementId blockId) {
    if (options.length < 2) {
      throw const HudValidationException(
        'Choice needs at least 2 options.',
      );
    }
    if (options.length > maximumOptions) {
      throw HudValidationException(
        'Choice has ${options.length} options; maximum is $maximumOptions.',
      );
    }
    final optionIds = <String>{};
    for (final option in options) {
      _rejectControlCharacters(option.label, blockId);
      if (!optionIds.add(option.optionId.value)) {
        throw HudValidationException(
          'Duplicate option id "${option.optionId.value}".',
        );
      }
    }
  }

  void _rejectControlCharacters(String value, HudElementId blockId) {
    if (_controlCharacters.hasMatch(value)) {
      throw HudValidationException(
        'Text in "${blockId.value}" contains unsupported control characters.',
      );
    }
  }

  /// Returns a copy with the selection of the interactive block identified by
  /// [blockElementId] moved to [selectedItemId]. Used by the arbiter when a
  /// gesture moves selection; the original document stays untouched so
  /// replays and dedupe remain meaningful.
  HudDocument withSelection(
    String blockElementId,
    HudElementId selectedItemId,
  ) {
    var replaced = false;

    List<HudBlock> rebuild(List<HudBlock> blocks) {
      final result = <HudBlock>[];
      for (final block in blocks) {
        if (block.elementId.value == blockElementId) {
          switch (block) {
            case HudListBlock():
              result.add(
                HudListBlock(
                  elementId: block.elementId,
                  items: block.items,
                  selectedItemId: selectedItemId,
                ),
              );
              replaced = true;
            case HudChoiceBlock():
              result.add(
                HudChoiceBlock(
                  elementId: block.elementId,
                  prompt: block.prompt,
                  options: block.options,
                  selectedOptionId: selectedItemId,
                  decisionId: block.decisionId,
                  ttl: block.ttl,
                  nonce: block.nonce,
                  agent: block.agent,
                  multiple: block.multiple,
                  minSelected: block.minSelected,
                  maxSelected: block.maxSelected,
                  checkedOptionIds: block.checkedOptionIds,
                ),
              );
              replaced = true;
            case HudConfirmBlock():
              result.add(
                HudConfirmBlock(
                  elementId: block.elementId,
                  prompt: block.prompt,
                  confirmLabel: block.confirmLabel,
                  cancelLabel: block.cancelLabel,
                  selectedOptionId: selectedItemId,
                  decisionId: block.decisionId,
                  risk: block.risk,
                  ttl: block.ttl,
                  nonce: block.nonce,
                  stakes: block.stakes,
                  agent: block.agent,
                ),
              );
              replaced = true;
            default:
              result.add(block);
          }
        } else {
          result.add(_rebuildContainer(block, rebuild));
        }
      }
      return result;
    }

    final blocks = rebuild(this.blocks);
    if (!replaced) {
      throw HudValidationException(
        'No interactive block with element id "$blockElementId".',
      );
    }
    return HudDocument(
      documentId: documentId,
      blocks: blocks,
      priority: priority,
      ttl: ttl,
      nonce: nonce,
      title: title,
      revision: revision,
      dataModel: dataModel,
      binds: binds,
      space: space,
      menuItems: menuItems,
      wake: wake,
    );
  }

  /// Returns a copy with [optionId] of the multi-select choice
  /// [blockElementId] checked or unchecked (Phase D8), or null when the
  /// toggle is refused: the option is unknown, or checking it would pass
  /// `maxSelected`. Unchecking is always allowed. Checked ids keep option
  /// order, so the same set always compiles to the same layout.
  HudDocument? withToggledOption(
    String blockElementId,
    HudElementId optionId,
  ) {
    HudChoiceBlock? toggled;

    List<HudBlock> rebuild(List<HudBlock> blocks) {
      final result = <HudBlock>[];
      for (final block in blocks) {
        if (block.elementId.value == blockElementId &&
            block is HudChoiceBlock &&
            block.multiple) {
          if (!block.options.any((option) => option.optionId == optionId)) {
            return blocks;
          }
          final checked = block.checkedOptionIds.contains(optionId);
          if (!checked &&
              block.checkedOptionIds.length >= block.effectiveMaxSelected) {
            return blocks;
          }
          final next = <HudElementId>[
            for (final option in block.options)
              if (option.optionId == optionId
                  ? !checked
                  : block.checkedOptionIds.contains(option.optionId))
                option.optionId,
          ];
          toggled = HudChoiceBlock(
            elementId: block.elementId,
            prompt: block.prompt,
            options: block.options,
            selectedOptionId: block.selectedOptionId,
            decisionId: block.decisionId,
            ttl: block.ttl,
            nonce: block.nonce,
            agent: block.agent,
            multiple: true,
            minSelected: block.minSelected,
            maxSelected: block.maxSelected,
            checkedOptionIds: next,
          );
          result.add(toggled!);
        } else {
          result.add(_rebuildContainer(block, rebuild));
        }
      }
      return result;
    }

    final blocks = rebuild(this.blocks);
    if (toggled == null) {
      return null;
    }
    return HudDocument(
      documentId: documentId,
      blocks: blocks,
      priority: priority,
      ttl: ttl,
      nonce: nonce,
      title: title,
      revision: revision,
      dataModel: dataModel,
      binds: binds,
      space: space,
      menuItems: menuItems,
      wake: wake,
    );
  }

  /// This document under another [documentId]. Every other field is kept.
  /// The bridge router uses it to namespace ids per endpoint.
  HudDocument withDocumentId(String documentId) => HudDocument(
    documentId: documentId,
    blocks: blocks,
    priority: priority,
    ttl: ttl,
    nonce: nonce,
    title: title,
    revision: revision,
    dataModel: dataModel,
    binds: binds,
    space: space,
    menuItems: menuItems,
    wake: wake,
  );

  /// Returns [block] with [rebuild] applied to its children when it is a
  /// container; any other block is returned unchanged.
  static HudBlock _rebuildContainer(
    HudBlock block,
    List<HudBlock> Function(List<HudBlock>) rebuild,
  ) {
    return switch (block) {
      HudStackBlock() => HudStackBlock(
        elementId: block.elementId,
        children: rebuild(block.children),
      ),
      HudRowBlock() => HudRowBlock(
        elementId: block.elementId,
        split: block.split,
        children: rebuild(block.children),
      ),
      HudTilesBlock() => HudTilesBlock(
        elementId: block.elementId,
        children: rebuild(block.children),
      ),
      HudCardBlock() => HudCardBlock(
        elementId: block.elementId,
        children: rebuild(block.children),
        title: block.title,
      ),
      _ => block,
    };
  }

  @override
  String toString() =>
      'HudDocument($documentId, blocks: ${blocks.length}, '
      'priority: $priority, ttl: $ttl, revision: $revision)';
}
