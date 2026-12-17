/// Semantic HUD document model: what an agent (or the shell) wants shown,
/// independent of any glass device's physical layout.
///
/// A [HudDocument] is the unit of arbitration and the input of the shared
/// HUD compiler. Drivers never see it; they see the compiled physical
/// `PageLayout`. Pure Dart, no Flutter imports.
library;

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
  });

  final String text;
  final HudTextStyle style;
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

/// One row inside a [HudListBlock].
final class HudListItem {
  const HudListItem({required this.itemId, required this.text});

  final HudElementId itemId;
  final String text;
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
  });

  final String prompt;
  final List<HudChoiceOption> options;
  final HudElementId? selectedOptionId;

  /// Correlation id for the decision response. Null for non-decision choices
  /// (for example a list detail view).
  final String? decisionId;
}

/// A confirm/cancel decision. Compiled through the same choice machinery as
/// [HudChoiceBlock]; [decisionId] correlates the response.
final class HudConfirmBlock extends HudBlock {
  const HudConfirmBlock({
    required super.elementId,
    required this.prompt,
    this.confirmLabel = 'Confirm',
    this.cancelLabel = 'Cancel',
    this.selectedOptionId,
    this.decisionId,
  });

  final String prompt;
  final String confirmLabel;
  final String cancelLabel;

  /// Focused option (`${elementId}-confirm` or `${elementId}-cancel`).
  /// Defaults to cancel: an accidental tap or a timeout never confirms.
  final HudElementId? selectedOptionId;

  final String? decisionId;
}

final class HudIconBlock extends HudBlock {
  const HudIconBlock({required super.elementId, required this.iconId});

  /// Catalog icon key (for example `mic`, `battery`, `alert`).
  final String iconId;
}

final class HudDividerBlock extends HudBlock {
  const HudDividerBlock({required super.elementId});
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

  /// Maximum total UTF-8 text bytes across all blocks. Mirrors the G2
  /// full-page text limit (`g2MaximumTextPageUtf8Bytes`) so a document that
  /// validates here also fits the strictest current driver.
  static const int maximumTextBytes = 2000;

  /// Maximum blocks per document.
  static const int maximumBlocks = 24;

  /// Maximum options per choice/confirm UI.
  static const int maximumOptions = 8;

  /// Maximum list items per list block.
  static const int maximumListItems = 32;

  static final RegExp _controlCharacters = RegExp(r'[\u0000-\u0008\u000b\u000c'
      r'\u000e-\u001f\u007f]');

  /// Throws [HudValidationException] when the document is structurally or
  /// semantically invalid.
  void validate() {
    if (documentId.trim().isEmpty) {
      throw const HudValidationException('documentId must not be empty.');
    }
    if (blocks.isEmpty) {
      throw const HudValidationException('blocks must not be empty.');
    }
    if (blocks.length > maximumBlocks) {
      throw HudValidationException(
        'Document has ${blocks.length} blocks; maximum is $maximumBlocks.',
      );
    }
    if (ttl != null && ttl! < const Duration(seconds: 1)) {
      throw const HudValidationException('ttl must be at least 1 second.');
    }

    final seenIds = <String>{};
    var totalTextBytes = 0;
    for (final block in blocks) {
      if (!seenIds.add(block.elementId.value)) {
        throw HudValidationException(
          'Duplicate element id "${block.elementId.value}".',
        );
      }
      totalTextBytes += _validateBlock(block, seenIds);
    }
    if (totalTextBytes > maximumTextBytes) {
      throw HudValidationException(
        'Total text is $totalTextBytes UTF-8 bytes; maximum is '
        '$maximumTextBytes.',
      );
    }
  }

  int _validateBlock(HudBlock block, Set<String> seenIds) {
    var bytes = 0;
    switch (block) {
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
      ):
        _rejectControlCharacters(prompt, block.elementId);
        bytes += prompt.length;
        _validateOptions(options, block.elementId);
        if (selectedOptionId != null &&
            !options.any((option) => option.optionId == selectedOptionId)) {
          throw const HudValidationException(
            'Choice selectedOptionId is not among the options.',
          );
        }
      case HudConfirmBlock(:final prompt, :final selectedOptionId):
        _rejectControlCharacters(prompt, block.elementId);
        bytes += prompt.length;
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
    }
    return bytes;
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
    final blocks = <HudBlock>[];
    var replaced = false;
    for (final block in this.blocks) {
      if (block.elementId.value == blockElementId) {
        switch (block) {
          case HudListBlock():
            blocks.add(
              HudListBlock(
                elementId: block.elementId,
                items: block.items,
                selectedItemId: selectedItemId,
              ),
            );
            replaced = true;
          case HudChoiceBlock():
            blocks.add(
              HudChoiceBlock(
                elementId: block.elementId,
                prompt: block.prompt,
                options: block.options,
                selectedOptionId: selectedItemId,
                decisionId: block.decisionId,
              ),
            );
            replaced = true;
          case HudConfirmBlock():
            blocks.add(
              HudConfirmBlock(
                elementId: block.elementId,
                prompt: block.prompt,
                confirmLabel: block.confirmLabel,
                cancelLabel: block.cancelLabel,
                selectedOptionId: selectedItemId,
                decisionId: block.decisionId,
              ),
            );
            replaced = true;
          default:
            blocks.add(block);
        }
      } else {
        blocks.add(block);
      }
    }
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
    );
  }

  @override
  String toString() =>
      'HudDocument($documentId, blocks: ${blocks.length}, '
      'priority: $priority, ttl: $ttl)';
}
