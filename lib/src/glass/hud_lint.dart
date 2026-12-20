/// Design-system lint for HUD documents and compiled layouts
/// (G2_HUD_DESIGN_SYSTEM.md §8): machine-readable findings that let an
/// agent fix a composition before it reaches the glasses, and let the
/// phone report degradation after it does.
///
/// Code ownership by layer:
///
/// - Document level ([lintDocument]): `MULTIPLE_FOCUS`,
///   `DECISION_EMBEDDED`, `NO_FOOTER_ACTION`, `FIGURE_DENSITY`,
///   `GLYPH_DROPPED`, `CHART_UNWARRANTED`, `DUPLICATE_STATUS`.
/// - Layout level ([lintLayout]): `TRUNCATED`, `CONTAINER_BUDGET`.
/// - Preview rasterizer (B0c gallery workstream): `LIT_BUDGET`, computed
///   from the rasterized pixel buffer against [HudTokens] budgets.
/// - Wire/runtime layer (Phase B2): `RAW_STYLE`, `STALE_REVISION`,
///   `IMAGE_UPDATE_RATE`; these observe payloads and transfer timing that
///   a document alone cannot reveal.
///
/// Pure Dart, no Flutter imports.
library;

import 'dart:convert';

import '../protocol/g2_display_text.dart';
import 'hud_document.dart';
import 'hud_tokens.dart';
import 'page_layout.dart';

/// Severity of a lint finding.
enum HudLintSeverity {
  /// The composition renders, but should be fixed.
  warning,

  /// The composition must be fixed before it renders as intended.
  error,
}

/// Machine-readable lint codes (G2_HUD_DESIGN_SYSTEM.md §8). The wire name
/// is what `ui.preview.result` and `ui.rendered` carry.
enum HudLintCode {
  multipleFocus('MULTIPLE_FOCUS'),
  litBudget('LIT_BUDGET'),
  truncated('TRUNCATED'),
  glyphDropped('GLYPH_DROPPED'),
  containerBudget('CONTAINER_BUDGET'),
  figureDensity('FIGURE_DENSITY'),
  rawStyle('RAW_STYLE'),
  decisionEmbedded('DECISION_EMBEDDED'),
  noFooterAction('NO_FOOTER_ACTION'),
  imageUpdateRate('IMAGE_UPDATE_RATE'),
  staleRevision('STALE_REVISION'),
  chartUnwarranted('CHART_UNWARRANTED'),
  duplicateStatus('DUPLICATE_STATUS'),
  imageUnstyled('IMAGE_UNSTYLED');

  const HudLintCode(this.wireName);

  /// Machine-readable name on the wire.
  final String wireName;
}

/// One lint finding: a code, its severity, a human-readable message, and
/// optionally the element it applies to.
final class HudLintFinding {
  const HudLintFinding({
    required this.code,
    required this.severity,
    required this.message,
    this.elementId,
    this.path,
    this.fix,
    this.autoApplied = false,
  });

  final HudLintCode code;
  final HudLintSeverity severity;
  final String message;

  /// Element (block) the finding applies to, when it is element-scoped.
  final String? elementId;

  /// Dot/bracket path to the offending element, when computable.
  final String? path;

  /// One short actionable sentence telling an agent what to change.
  final String? fix;

  /// True only where the phone already performed the correction.
  final bool autoApplied;

  @override
  String toString() =>
      '${code.wireName} (${severity.name})'
      '${elementId == null ? '' : ' [$elementId]'}: $message'
      '${fix == null ? '' : ' Fix: $fix'}';
}

/// The findings of one lint run, in deterministic document order.
final class HudLintReport {
  const HudLintReport(this.findings);

  final List<HudLintFinding> findings;

  bool get hasErrors =>
      findings.any((finding) => finding.severity == HudLintSeverity.error);

  List<HudLintFinding> get errors => findings
      .where((finding) => finding.severity == HudLintSeverity.error)
      .toList(growable: false);

  List<HudLintFinding> get warnings => findings
      .where((finding) => finding.severity == HudLintSeverity.warning)
      .toList(growable: false);

  @override
  String toString() => 'HudLintReport(${findings.length} findings'
      '${hasErrors ? ', ${errors.length} errors' : ''})';
}

/// Visits every block in [blocks] and their container descendants.
/// [nested] marks blocks that sit inside at least one container.
void _walkBlocks(
  List<HudBlock> blocks,
  void Function(HudBlock block, {required bool nested}) visit, {
  bool nested = false,
}) {
  for (final block in blocks) {
    visit(block, nested: nested);
    final children = switch (block) {
      HudStackBlock() => block.children,
      HudRowBlock() => block.children,
      HudTilesBlock() => block.children,
      HudCardBlock() => block.children,
      _ => null,
    };
    if (children != null) {
      _walkBlocks(children, visit, nested: true);
    }
  }
}

/// Document-level lint pass: composition rules that hold before
/// compilation (G2_HUD_DESIGN_SYSTEM.md §8).
///
/// [lintLayout] covers the codes that only exist after the compiler has
/// packed the document.
HudLintReport lintDocument(HudDocument document) {
  final findings = <HudLintFinding>[];
  final focusIds = <String>[];
  var interactiveCount = 0;
  var footerHints = 0;
  final statusLabels = <String, List<String>>{};
  String? headerTitle;

  _walkBlocks(document.blocks, (block, {required bool nested}) {
    switch (block) {
      case HudHeaderBlock(:final title):
        headerTitle ??= _normalizedLabel(title);
      case HudStatusBlock(:final label):
        statusLabels
            .putIfAbsent(_normalizedLabel(label), () => <String>[])
            .add(block.elementId.value);
      case HudTextBlock(:final emphasis):
        if (emphasis == HudEmphasis.focus) {
          focusIds.add(block.elementId.value);
        }
      case HudListBlock():
        interactiveCount += 1;
      case HudChoiceBlock(:final decisionId):
      case HudConfirmBlock(:final decisionId):
        interactiveCount += 1;
        if (decisionId != null && nested) {
          findings.add(
            HudLintFinding(
              code: HudLintCode.decisionEmbedded,
              severity: HudLintSeverity.error,
              elementId: block.elementId.value,
              message: 'Decision "${block.elementId.value}" is nested '
                  'inside a container; decisions must render in the '
                  'fixed decision frame.',
              fix: 'Send the decision as its own decision.request document, '
                  'not inside a container.',
            ),
          );
        }
      case HudFooterBlock(:final hints):
        footerHints += hints.length;
      case HudLineBlock(:final series):
        if (series.every((entry) => entry.points.length < 3)) {
          findings.add(_chartUnwarranted(block.elementId.value, 'Line chart'));
        }
        for (final lineSeries in series) {
          if (lineSeries.points.length > HudTokens.canvasWidth) {
            findings.add(
              HudLintFinding(
                code: HudLintCode.figureDensity,
                severity: HudLintSeverity.warning,
                elementId: block.elementId.value,
                message: 'Series "${lineSeries.name}" has '
                    '${lineSeries.points.length} points, more than the '
                    '${HudTokens.canvasWidth} pixel columns; the renderer '
                    'will downsample.',
                fix: 'Send at most ${HudTokens.canvasWidth} points or '
                    'aggregate the series.',
              ),
            );
          }
        }
      case HudSparkBlock(:final series):
        if (series.length < 3) {
          findings.add(_chartUnwarranted(block.elementId.value, 'Spark'));
        }
        if (series.length > HudTokens.canvasWidth) {
          findings.add(
            HudLintFinding(
              code: HudLintCode.figureDensity,
              severity: HudLintSeverity.warning,
              elementId: block.elementId.value,
              message: 'Spark series has ${series.length} samples, more '
                  'than the ${HudTokens.canvasWidth} pixel columns; the '
                  'renderer will downsample.',
              fix: 'Send at most ${HudTokens.canvasWidth} samples or '
                  'aggregate the series.',
            ),
          );
        }
      case HudImageBlock():
        // Design system §5.2: an image is the one raster outside house
        // style (dithered, no marks, no tokens), so lint always marks it.
        // Informational: a correct picture has nothing to change, so the
        // finding carries no `fix` and never affects the render status.
        findings.add(
          HudLintFinding(
            code: HudLintCode.imageUnstyled,
            severity: HudLintSeverity.warning,
            elementId: block.elementId.value,
            message: 'Image "${block.elementId.value}" is dithered and '
                'outside the house style. Expected for a picture; no change '
                'is needed unless the content is data (use a stat, spark, '
                'line, or bar for data).',
          ),
        );
      case HudTimelineBlock(:final events):
        if (events.length > maximumTimelineLabels) {
          findings.add(
            HudLintFinding(
              code: HudLintCode.figureDensity,
              severity: HudLintSeverity.warning,
              elementId: block.elementId.value,
              message: 'Timeline has ${events.length} events, more than the '
                  '$maximumTimelineLabels whose labels stay legible; '
                  'neighbouring labels will be cut.',
              fix: 'Send at most $maximumTimelineLabels events or keep the '
                  'ones that matter.',
            ),
          );
        }
      case HudDaystripBlock(:final blocks):
        final lanes = daystripLaneCount(blocks);
        if (lanes > maximumDaystripLanes) {
          findings.add(
            HudLintFinding(
              code: HudLintCode.figureDensity,
              severity: HudLintSeverity.warning,
              elementId: block.elementId.value,
              message: 'Daystrip needs $lanes lanes for overlapping blocks; '
                  'more than $maximumDaystripLanes are not drawn.',
              fix: 'Send at most $maximumDaystripLanes overlapping blocks.',
            ),
          );
        }
      case HudQrBlock(:final data):
        final bytes = utf8.encode(data).length;
        if (bytes > maximumQrBytesForScanning) {
          findings.add(
            HudLintFinding(
              code: HudLintCode.figureDensity,
              severity: HudLintSeverity.warning,
              elementId: block.elementId.value,
              message: 'QR payload is $bytes bytes; above '
                  '$maximumQrBytesForScanning the modules shrink below 3 px '
                  'and are hard to scan from glasses.',
              fix: 'Send a shorter payload, for example a short link.',
            ),
          );
        }
      case HudBarBlock(:final bars):
        if (bars.length < 2) {
          findings.add(_chartUnwarranted(block.elementId.value, 'Bar chart'));
        }
        // Defense-in-depth: the document's hard bar cap normally rejects
        // over-dense charts before lint runs; this warns if the cap is
        // ever raised.
        if (bars.length > maximumBarCount) {
          findings.add(
            HudLintFinding(
              code: HudLintCode.figureDensity,
              severity: HudLintSeverity.warning,
              elementId: block.elementId.value,
              message: 'Bar chart has ${bars.length} bars, more than the '
                  '$maximumBarCount that stay legible; outlined bars or '
                  'grouping is preferred.',
              fix: 'Send at most $maximumBarCount bars or aggregate the '
                  'series.',
            ),
          );
        }
      default:
        break;
    }
    for (final text in _displayStrings(block)) {
      final dropped = _nonGlyphRunes(text);
      if (dropped.isNotEmpty) {
        findings.add(
          HudLintFinding(
            code: HudLintCode.glyphDropped,
            severity: HudLintSeverity.warning,
            elementId: block.elementId.value,
            message: 'Text in "${block.elementId.value}" contains '
                '${dropped.length} character(s) outside the tested '
                'firmware glyph allowlist (${dropped.join(' ')}); they '
                'will be replaced.',
            fix: 'Use only glyphs in the firmware allowlist.',
            autoApplied: true,
          ),
        );
      }
    }
  });

  for (final ids in statusLabels.entries) {
    final matchesHeader = headerTitle != null && ids.key == headerTitle;
    if (ids.value.length > 1 || matchesHeader) {
      for (final statusId in ids.value) {
        if (ids.value.length == 1 && !matchesHeader) {
          continue;
        }
        findings.add(
          HudLintFinding(
            code: HudLintCode.duplicateStatus,
            severity: HudLintSeverity.warning,
            elementId: statusId,
            message: 'Status "$statusId" repeats a state already shown on '
                'this screen.',
            fix: 'Show each status once.',
          ),
        );
      }
    }
  }
  if (focusIds.length > 1) {
    findings.add(
      HudLintFinding(
        code: HudLintCode.multipleFocus,
        severity: HudLintSeverity.error,
        message: '${focusIds.length} elements use focus emphasis '
            '(${focusIds.join(', ')}); at most one per screen.',
        fix: 'Keep focus emphasis on one element; use primary for the '
            'rest.',
      ),
    );
  }
  if (interactiveCount > 0 && footerHints == 0) {
    findings.add(
      const HudLintFinding(
        code: HudLintCode.noFooterAction,
        severity: HudLintSeverity.warning,
        message: 'Interactive surface has no footer hints; add a footer '
            'block describing the available gestures.',
        fix: 'Add a footer hint for every available gesture.',
      ),
    );
  }
  return HudLintReport(findings);
}

String _normalizedLabel(String value) => value.trim().toLowerCase();

HudLintFinding _chartUnwarranted(String id, String kind) => HudLintFinding(
      code: HudLintCode.chartUnwarranted,
      severity: HudLintSeverity.warning,
      elementId: id,
      message: '$kind "$id" has too little data to justify a chart.',
      fix: 'Use a stat for a single value; charts need at least 3 points '
          '(bars: 2).',
    );

/// Every user-visible string in [block], for glyph-allowlist checks.
/// Container children are visited separately by [_walkBlocks].
List<String> _displayStrings(HudBlock block) => switch (block) {
      HudTextBlock() => [block.text],
      HudKeyValueBlock() => [
          for (final entry in block.entries) ...[entry.label, entry.value],
        ],
      HudStatusBlock() => [block.label],
      HudProgressBlock() => [
          if (block.label != null) block.label!,
        ],
      HudListBlock() => [
          for (final item in block.items) item.text,
        ],
      HudChoiceBlock() => [
          block.prompt,
          for (final option in block.options) option.label,
        ],
      HudConfirmBlock() => [
          block.prompt,
          block.confirmLabel,
          block.cancelLabel,
        ],
      HudHeaderBlock() => [
          block.title,
          if (block.agent != null) block.agent!,
        ],
      HudBadgeBlock() => [
          if (block.label != null) block.label!,
        ],
      HudFooterBlock() => [
          for (final hint in block.hints) ...[hint.gesture, hint.label],
          if (block.source != null) block.source!,
          if (block.freshness != null) block.freshness!,
        ],
      HudStatBlock() => [
          block.value,
          if (block.unit != null) block.unit!,
          if (block.label != null) block.label!,
          if (block.delta != null) block.delta!,
        ],
      HudSparkBlock() => [
          if (block.label != null) block.label!,
        ],
      HudImageBlock() => [block.alt],
      HudGaugeBlock() => [
          if (block.label != null) block.label!,
          if (block.unit != null) block.unit!,
        ],
      HudTimelineBlock() => [
          for (final event in block.events) event.label,
          if (block.startLabel != null) block.startLabel!,
          if (block.endLabel != null) block.endLabel!,
        ],
      HudDaystripBlock() => [
          for (final entry in block.blocks) entry.label,
        ],
      HudQrBlock() => const [],
      HudLineBlock() => [
          for (final lineSeries in block.series) lineSeries.name,
          if (block.xLabel != null) block.xLabel!,
          if (block.yLabel != null) block.yLabel!,
        ],
      HudBarBlock() => [
          for (final bar in block.bars) bar.label,
        ],
      HudCardBlock() => [
          if (block.title != null) block.title!,
        ],
      HudIconBlock() => const [],
      HudDividerBlock() => const [],
      HudStackBlock() => const [],
      HudRowBlock() => const [],
      HudTilesBlock() => const [],
    };

/// Distinct code points in [value] that the firmware text path does not
/// keep verbatim. Uses the same rule as `sanitizeG2DisplayText`
/// ([g2DisplayKeepsRune]: letters, digits, layout, and the P13-verified
/// symbols); everything else is replaced at the driver boundary.
List<String> _nonGlyphRunes(String value) {
  final seen = <int>{};
  final result = <String>[];
  for (final rune in value.runes) {
    if (!g2DisplayKeepsRune(rune) && seen.add(rune)) {
      result.add('U+${rune.toRadixString(16).toUpperCase().padLeft(4, '0')}');
    }
  }
  return result;
}

/// Maximum text containers per packed page (G2_HUD_DESIGN_SYSTEM.md §8,
/// `CONTAINER_BUDGET`).
const int maximumTextContainers = 8;

/// Maximum bars in a [HudBarBlock] before `FIGURE_DENSITY` warns
/// (G2_HUD_DESIGN_SYSTEM.md §8).
const int maximumBarCount = 12;

/// Timeline events that keep legible labels (`FIGURE_DENSITY` above this).
const int maximumTimelineLabels = 6;

/// Overlap lanes a daystrip draws (`FIGURE_DENSITY` above this).
const int maximumDaystripLanes = 3;

/// QR payload size above which modules fall under 3 px at the largest image
/// container (QR version 4 holds 62 bytes at level M).
const int maximumQrBytesForScanning = 62;

/// Lanes [blocks] need when overlapping blocks stack, assigned greedily in
/// start order (the same assignment the daystrip painter uses).
int daystripLaneCount(List<HudDaystripEntry> blocks) {
  final ordered = <HudDaystripEntry>[...blocks]
    ..sort((a, b) => a.start.compareTo(b.start));
  final laneEnds = <double>[];
  for (final entry in ordered) {
    final lane = laneEnds.indexWhere((end) => end <= entry.start);
    if (lane < 0) {
      laneEnds.add(entry.end);
    } else {
      laneEnds[lane] = entry.end;
    }
  }
  return laneEnds.length;
}

/// Maximum image containers per packed page (`CONTAINER_BUDGET`).
const int maximumImageContainers = 4;

/// Layout-level lint pass: degradation the compiler already applied or
/// could not avoid (G2_HUD_DESIGN_SYSTEM.md §8). Run after [HudCompiler]
/// on the same document.
HudLintReport lintLayout(HudDocument document, PageLayout layout) {
  final findings = <HudLintFinding>[];

  var textContainers = 0;
  // The image budget is per page: each page is its own firmware page.
  final imageContainersByPage = <int, int>{};
  for (final element in layout.elements) {
    if (element.kind == LayoutElementKind.image) {
      // A picture wider than one 288 px image container takes two.
      final widthPx = element.rect.columnSpan *
          HudTokens.canvasWidth ~/
          layout.metrics.columnCount;
      imageContainersByPage.update(
        element.pageIndex,
        (count) => count + (widthPx > 288 ? 2 : 1),
        ifAbsent: () => widthPx > 288 ? 2 : 1,
      );
    } else {
      textContainers += 1;
    }
    if (element.truncated) {
      final dropped = _droppedCharacters(document, element);
      findings.add(
        HudLintFinding(
          code: HudLintCode.truncated,
          severity: HudLintSeverity.warning,
          elementId: element.elementId,
          message: dropped == null
              ? 'Content in "${element.elementId}" was cut to fit.'
              : 'Text in "${element.elementId}" was cut to fit '
                  '($dropped characters dropped).',
          fix: 'Shorten the text to fit or split it across pages.',
          autoApplied: true,
        ),
      );
    }
  }

  if (textContainers > maximumTextContainers) {
    findings.add(
      HudLintFinding(
        code: HudLintCode.containerBudget,
        severity: HudLintSeverity.warning,
        message: 'Packed $textContainers text containers; more than '
            '$maximumTextContainers degrade to fewer containers.',
        fix: 'Use fewer components or move detail to a second page.',
      ),
    );
  }
  for (final imageContainers in imageContainersByPage.values) {
    if (imageContainers > maximumImageContainers) {
      findings.add(
        HudLintFinding(
          code: HudLintCode.containerBudget,
          severity: HudLintSeverity.warning,
          message: 'Packed $imageContainers image containers on one page; '
              'more than $maximumImageContainers degrade to text.',
          fix: 'Use fewer components or move detail to a second page.',
        ),
      );
    }
  }
  return HudLintReport(findings);
}

/// Characters dropped from [element] relative to its source block text,
/// when the element's text is recoverable. The compiler synthesizes some
/// element ids (`<block>-title` for card titles); strip those suffixes to
/// find the source. Returns null when no character count is meaningful.
int? _droppedCharacters(HudDocument document, LayoutElement element) {
  var elementId = element.elementId;
  const titleSuffix = '-title';
  if (elementId.endsWith(titleSuffix)) {
    elementId = elementId.substring(0, elementId.length - titleSuffix.length);
  }
  final source = _findBlock(document.blocks, elementId);
  final sourceText = switch (source) {
    HudTextBlock() => source.text,
    HudChoiceBlock() => source.prompt,
    HudConfirmBlock() => source.prompt,
    HudHeaderBlock() => source.title,
    _ => null,
  };
  if (sourceText == null || element.text == null) {
    return null;
  }
  final dropped = sourceText.length - element.text!.length;
  return dropped > 0 ? dropped : null;
}

HudBlock? _findBlock(List<HudBlock> blocks, String elementId) {
  for (final block in blocks) {
    if (block.elementId.value == elementId) {
      return block;
    }
    final children = switch (block) {
      HudStackBlock() => block.children,
      HudRowBlock() => block.children,
      HudTilesBlock() => block.children,
      HudCardBlock() => block.children,
      _ => null,
    };
    if (children != null) {
      final found = _findBlock(children, elementId);
      if (found != null) {
        return found;
      }
    }
  }
  return null;
}
