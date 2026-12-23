/// Applies `ui.update` patches to a parsed HUD document (Phase B2,
/// G2_HUD_DESIGN_SYSTEM.md §3): data-model patches by bound path and text
/// patches by component id, producing the patched document plus the list of
/// in-place text updates the driver should receive (`updateText`).
///
/// Patching never rebuilds the page — that is the point of the split — so
/// this layer stays pure: it computes the new document and the updates, and
/// the arbiter executes them against the driver. A patch that cannot apply
/// (unknown component, unresolvable data path, non-text target) becomes a
/// machine-readable [HudPatchWarning]; the remaining patches still apply.
///
/// Pure Dart, no Flutter imports.
library;

import 'hud_document.dart';
import 'hud_wire.dart';

/// Machine-readable reason a single patch did not apply as requested.
enum HudPatchWarningCode {
  /// A `{id, text}` patch names a component the document does not have.
  unknownComponent,

  /// A `{id, text}` patch names a component that is not a text component;
  /// in-place text updates are only defined for text in this slice.
  unsupportedPatchTarget,

  /// A `{bind, value}` patch names a data-model path that does not resolve;
  /// ticking dashboards patch existing paths, they do not create them.
  unknownDataPath,

  /// A `{bind, value}` patch resolved, but no component is bound to the
  /// path; the data model still updated, the warning tells the agent the
  /// update is invisible on the glass.
  unboundDataPath,

  /// The driver rejected an in-place text update (element gone, text does
  /// not fit the element rect, or the lease lapsed). The document model
  /// still advanced, so the next full render shows the new text.
  driverUpdateRejected,
}

/// Why one patch did not apply as requested. [target] is the component id
/// or data path involved, when the code names one.
final class HudPatchWarning {
  const HudPatchWarning({
    required this.code,
    required this.message,
    this.target,
  });

  final HudPatchWarningCode code;
  final String message;
  final String? target;

  @override
  String toString() =>
      'HudPatchWarning(${code.name}${target == null ? '' : ':$target'}): '
      '$message';
}

/// One in-place text update derived from a patch: the driver receives
/// [text] for layout element [elementId] via `updateText`.
final class HudTextUpdate {
  const HudTextUpdate({required this.elementId, required this.text});

  final String elementId;
  final String text;

  @override
  bool operator ==(Object other) =>
      other is HudTextUpdate &&
      other.elementId == elementId &&
      other.text == text;

  @override
  int get hashCode => Object.hash(elementId, text);

  @override
  String toString() => 'HudTextUpdate($elementId)';
}

/// One in-place stat value update derived from a data patch: the driver
/// receives [value] for the `stat` figure [elementId] via
/// `updateFigureValue` (Phase D8).
final class HudFigureUpdate {
  const HudFigureUpdate({required this.elementId, required this.value});

  final String elementId;
  final String value;

  @override
  bool operator ==(Object other) =>
      other is HudFigureUpdate &&
      other.elementId == elementId &&
      other.value == value;

  @override
  int get hashCode => Object.hash(elementId, value);

  @override
  String toString() => 'HudFigureUpdate($elementId)';
}

/// The result of applying a patch list: the patched [document] (with the
/// update's revision stamped when supplied), the [textUpdates] and
/// [figureUpdates] to push, and the [warnings] for patches that could not
/// apply.
final class HudPatchResult {
  const HudPatchResult({
    required this.document,
    required this.textUpdates,
    required this.warnings,
    this.figureUpdates = const <HudFigureUpdate>[],
  });

  final HudDocument document;
  final List<HudFigureUpdate> figureUpdates;
  final List<HudTextUpdate> textUpdates;
  final List<HudPatchWarning> warnings;
}

/// Applies [patches] to [document] in order, returning the patched document
/// and the in-place text updates to push.
///
/// Semantics (design system §3):
/// - `{id, text}` replaces a text component's text. The component stays
///   bound if it was bound; a later data patch on its path wins (the data
///   model owns bound components).
/// - `{bind, value}` overwrites the data-model leaf at the path
///   (copy-on-write: the input document's model is never mutated) and
///   re-resolves every component bound to the path to the formatted value.
/// - [revision], when supplied, is stamped on the patched document so the
///   current document tracks the latest applied revision.
HudPatchResult applyHudPatches({
  required HudDocument document,
  required List<HudWirePatch> patches,
  int? revision,
}) {
  var blocks = document.blocks;
  var dataModel = document.dataModel == null
      ? null
      : Map<String, Object?>.from(document.dataModel!);
  final textUpdates = <HudTextUpdate>[];
  final figureUpdates = <HudFigureUpdate>[];
  final warnings = <HudPatchWarning>[];

  for (final patch in patches) {
    switch (patch) {
      case HudComponentTextPatch(:final componentId, :final text):
        final block = _findBlockById(blocks, componentId);
        if (block == null) {
          warnings.add(
            HudPatchWarning(
              code: HudPatchWarningCode.unknownComponent,
              message: 'No component with id "$componentId".',
              target: componentId,
            ),
          );
          continue;
        }
        if (block is! HudTextBlock) {
          warnings.add(
            HudPatchWarning(
              code: HudPatchWarningCode.unsupportedPatchTarget,
              message: 'Patch target "$componentId" is not a text component; '
                  'in-place text patches apply to text only in this slice.',
              target: componentId,
            ),
          );
          continue;
        }
        blocks = _replaceBlock(blocks, componentId, block._withText(text));
        textUpdates.add(HudTextUpdate(elementId: componentId, text: text));
      case HudDataPatch(:final path, :final value):
        final segments = HudDocument.parseBindSegments(path);
        final updated = _setDataModelValue(dataModel, segments, value);
        if (updated == null) {
          warnings.add(
            HudPatchWarning(
              code: HudPatchWarningCode.unknownDataPath,
              message: 'Data-model path "$path" does not resolve; patches '
                  'update existing paths only.',
              target: path,
            ),
          );
          continue;
        }
        dataModel = updated;
        final normalized = segments.join('.');
        final boundIds = document.elementIdsBoundTo(normalized).toList();
        if (boundIds.isEmpty) {
          warnings.add(
            HudPatchWarning(
              code: HudPatchWarningCode.unboundDataPath,
              message: 'No component is bound to "$path"; the data model '
                  'updated but the glass shows no change.',
              target: path,
            ),
          );
          continue;
        }
        final formatted = HudDocument.formatHudDataValue(value);
        for (final boundId in boundIds) {
          final bound = _findBlockById(blocks, boundId);
          if (bound is HudStatBlock) {
            // A bound stat repaints its figure; the shape never changes.
            blocks = _replaceBlock(
              blocks,
              boundId,
              HudStatBlock(
                elementId: bound.elementId,
                value: formatted,
                unit: bound.unit,
                label: bound.label,
                delta: bound.delta,
                trend: bound.trend,
              ),
            );
            figureUpdates.add(
              HudFigureUpdate(elementId: boundId, value: formatted),
            );
            continue;
          }
          if (bound is! HudTextBlock) {
            // Cannot happen: validation pins binds to text and stat.
            continue;
          }
          blocks = _replaceBlock(blocks, boundId, bound._withText(formatted));
          textUpdates.add(
            HudTextUpdate(elementId: boundId, text: formatted),
          );
        }
    }
  }

  return HudPatchResult(
    document: HudDocument(
      documentId: document.documentId,
      blocks: blocks,
      priority: document.priority,
      ttl: document.ttl,
      nonce: document.nonce,
      title: document.title,
      revision: revision ?? document.revision,
      dataModel: dataModel,
      binds: document.binds,
      space: document.space,
      menuItems: document.menuItems,
      wake: document.wake,
    ),
    textUpdates: textUpdates,
    figureUpdates: figureUpdates,
    warnings: warnings,
  );
}

/// Finds any block with [elementId] anywhere in the tree, or null.
HudBlock? _findBlockById(List<HudBlock> blocks, String elementId) {
  for (final block in blocks) {
    if (block.elementId.value == elementId) {
      return block;
    }
    final children = _childrenOf(block);
    if (children != null) {
      final found = _findBlockById(children, elementId);
      if (found != null) {
        return found;
      }
    }
  }
  return null;
}

List<HudBlock>? _childrenOf(HudBlock block) => switch (block) {
  HudStackBlock() => block.children,
  HudRowBlock() => block.children,
  HudTilesBlock() => block.children,
  HudCardBlock() => block.children,
  _ => null,
};

/// Replaces the block with [elementId] by [replacement], rebuilding
/// containers as needed. The caller resolves the id first, so every level
/// of the recursion either hits the target or keeps the block.
List<HudBlock> _replaceBlock(
  List<HudBlock> blocks,
  String elementId,
  HudBlock replacement,
) {
  final result = <HudBlock>[];
  for (final block in blocks) {
    if (block.elementId.value == elementId) {
      result.add(replacement);
      continue;
    }
    final children = _childrenOf(block);
    if (children == null) {
      result.add(block);
      continue;
    }
    result.add(_rebuildContainer(block, _replaceBlock(children, elementId, replacement)));
  }
  return result;
}

HudBlock _rebuildContainer(HudBlock block, List<HudBlock> children) =>
    switch (block) {
      HudStackBlock() => HudStackBlock(
        elementId: block.elementId,
        children: children,
      ),
      HudRowBlock() => HudRowBlock(
        elementId: block.elementId,
        split: block.split,
        children: children,
      ),
      HudTilesBlock() => HudTilesBlock(
        elementId: block.elementId,
        children: children,
      ),
      HudCardBlock() => HudCardBlock(
        elementId: block.elementId,
        children: children,
        title: block.title,
      ),
      _ => block,
    };

/// Sets [segments] to [value] inside [model] with copy-on-write: returns a
/// new root whose spine along the path is copied and untouched siblings
/// shared, or null when the path does not resolve to an existing leaf key —
/// patches update existing paths, they do not create them.
Map<String, Object?>? _setDataModelValue(
  Map<String, Object?>? model,
  List<String> segments,
  Object? value,
) {
  if (model == null || segments.isEmpty) {
    return null;
  }
  // Verify the spine first: every intermediate segment must resolve through
  // an existing map, and the leaf key must exist.
  Object? current = model;
  for (var i = 0; i < segments.length; i++) {
    if (current is! Map<String, Object?> ||
        !current.containsKey(segments[i])) {
      return null;
    }
    if (i < segments.length - 1) {
      current = current[segments[i]];
    }
  }
  final root = Map<String, Object?>.of(model);
  Map<String, Object?> target = root;
  Map<String, Object?> source = model;
  for (final segment in segments.sublist(0, segments.length - 1)) {
    final child = Map<String, Object?>.of(
      source[segment] as Map<String, Object?>,
    );
    target[segment] = child;
    target = child;
    source = source[segment] as Map<String, Object?>;
  }
  target[segments.last] = value;
  return root;
}

extension _HudTextBlockOps on HudTextBlock {
  /// A copy with [text] replaced, keeping style and emphasis.
  HudTextBlock _withText(String text) => HudTextBlock(
    elementId: elementId,
    text: text,
    style: style,
    emphasis: emphasis,
  );
}