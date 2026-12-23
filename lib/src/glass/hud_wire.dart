/// Wire codec for agent-driven HUD documents (Phase B2,
/// G2_HUD_DESIGN_SYSTEM.md §3): the one schema that `ui.render`,
/// `ui.update`, `ui.clear`, `ui.preview`, and `decision.request` carry,
/// the revision registry that drops stale or duplicate renders, and the
/// outbound `ui.rendered` / `ui.preview.result` / `decision.response`
/// builders.
///
/// A document is a tree of components `{id, type, props, bind?}` plus a
/// data model. `bind` names a data-model path; the wire layer resolves a
/// bound component's text from the document's `dataModel` at parse time,
/// and `ui.update` patches either a component's text by id or the data
/// model by bound path (see `hud_patch.dart` for application). In this
/// slice a bind target must be a text component. Unknown inbound types
/// keep the bridge's today's swallow behavior: [parseHudWireInbound]
/// returns null and the caller never claims handling.
///
/// Pure Dart, no Flutter imports.
library;

import 'glass_capabilities.dart';
import 'hud_document.dart';
import 'hud_image_source.dart';
import 'hud_lint.dart';
import 'hud_tokens.dart';

/// Render outcome carried by `ui.rendered` (design system §3).
enum HudRenderStatus {
  /// The document rendered as composed.
  rendered,

  /// The document rendered after deterministic degradation.
  degraded,

  /// The document was rejected; nothing rendered.
  rejected,

  /// The document is valid and waiting behind a document of equal or higher
  /// priority that holds the glasses (contract revision 7). A later
  /// `rendered`/`degraded` for the same id follows when it shows; a queued
  /// document may also expire or be dropped without ever showing.
  queued,

  /// The document is valid and a space rule holds it back for now (contract
  /// revision 8): a widget that is not the one on the home screen, a widget
  /// refresh coalesced under the refresh limit, or a document inside the
  /// wearer's dismiss cool-down. A widget later reports `rendered` when it
  /// shows.
  deferred,

  /// The wearer's preferences for this endpoint hide the document (contract
  /// revision 8). Reserved: phone preferences (Phase D4) produce it; no
  /// current rule does. The agent is told only the effect, never the
  /// preference itself.
  muted,
}

/// Machine-readable rejection codes for malformed HUD wire payloads. The
/// wire layer surfaces them as `ui.rendered status: rejected` feedback so
/// an agent can self-correct (design system §8).
enum HudWireErrorCode {
  /// The envelope or component shape is wrong: missing required field or
  /// wrong JSON type.
  malformed,

  /// A component `type` is not one of the pinned block names.
  unknownBlockType,

  /// A component or document field is not part of the pinned schema.
  unknownProp,

  /// A component or patch `bind` is malformed (bad path grammar) or targets
  /// a component type this slice does not support binding (only text).
  invalidBind,

  /// The structure parsed but [HudDocument.validate] rejected it.
  invalidDocument,

  /// The envelope `documentId` differs from the document's own id.
  documentIdMismatch,

  /// The document `revision` differs from the envelope `revision`.
  revisionMismatch,

  /// An `image` `src` is not a `data:image/png|jpeg;base64,` URI, or its
  /// base64 text is not valid. Images are never fetched from a URL.
  invalidImageSource,

  /// An `image` payload is larger than `hudImageMaxEncodedBytes`.
  imageTooLarge,

  /// An `image` payload is not a well-formed PNG or JPEG of a supported
  /// kind (bad header, wrong type for the declared MIME, or an `IDAT`
  /// stream that expands beyond its declared size).
  invalidImageFormat,

  /// An `image` header declares more than `hudImageMaxPixels` pixels or
  /// more than `hudImageMaxSide` pixels on a side.
  imageDimensionsExceeded,
}

/// A malformed or rejected HUD wire payload. [code] is the machine-readable
/// reason; [message] is for humans.
final class HudWireException implements Exception {
  const HudWireException(this.code, this.message);

  final HudWireErrorCode code;
  final String message;

  @override
  String toString() => 'HudWireException(${code.name}): $message';
}

/// One inbound HUD wire envelope, parsed and validated.
sealed class HudWireInbound {
  const HudWireInbound();
}

/// `ui.render {documentId, revision, doc}`: a full tree plus initial data.
final class UiRenderMessage extends HudWireInbound {
  const UiRenderMessage({
    required this.documentId,
    required this.revision,
    required this.document,
  });

  final String documentId;

  /// Monotonic per-`documentId` revision; the registry drops stale or
  /// duplicate values before this message ever reaches the arbiter.
  final int revision;

  final HudDocument document;
}

/// `ui.template.save {name, version, params, body}` (contract revision 9):
/// store a named, parameterized composition for this endpoint. Structure,
/// size and lint are checked by the template registry, not the parser.
final class UiTemplateSaveMessage extends HudWireInbound {
  const UiTemplateSaveMessage({
    required this.name,
    required this.version,
    required this.params,
    required this.body,
  });

  final String name;
  final int version;
  final Object? params;
  final Object? body;
}

/// `ui.template.delete {name, version?}`: delete one version, or every
/// version when [version] is null.
final class UiTemplateDeleteMessage extends HudWireInbound {
  const UiTemplateDeleteMessage({required this.name, this.version});

  final String name;
  final int? version;
}

/// `ui.render` whose `doc` is `{type: "template", name, version?, data,
/// title?, priority?, space?, ttl?, nonce?}` (contract revision 9): render a
/// saved template of this endpoint with [data].
final class UiTemplateRenderMessage extends HudWireInbound {
  const UiTemplateRenderMessage({
    required this.documentId,
    required this.revision,
    required this.name,
    required this.data,
    this.version,
    this.overrides = const <String, Object?>{},
  });

  final String documentId;
  final int revision;
  final String name;
  final int? version;
  final Object? data;

  /// `title`, `priority`, `space`, `ttl`, `nonce` the render supplied.
  final Map<String, Object?> overrides;
}

/// `ui.clear {documentId}`: release the surface.
final class UiClearMessage extends HudWireInbound {
  const UiClearMessage({required this.documentId});

  final String documentId;
}

/// `ui.update {documentId, revision, patches[]}`: in-place data patches
/// over the current document (design system §3). Patches never rebuild the
/// page: text patches and data-model patches map to the driver's
/// `updateText` (see `hud_patch.dart` and the arbiter's `applyUpdate`).
final class UiUpdateMessage extends HudWireInbound {
  const UiUpdateMessage({
    required this.documentId,
    required this.revision,
    required this.patches,
  });

  final String documentId;

  /// Monotonic per-`documentId` revision; the registry drops stale or
  /// duplicate values before this message ever reaches the arbiter.
  final int revision;

  final List<HudWirePatch> patches;
}

/// One entry of a `ui.update` `patches[]` list. Sealed so every patch form
/// is a pinned schema: an entry that is neither form is a machine-readable
/// rejection, never a silent no-op.
sealed class HudWirePatch {
  const HudWirePatch();
}

/// `{"id": <componentId>, "text": <string>}`: replaces the text of a text
/// component in place.
final class HudComponentTextPatch extends HudWirePatch {
  const HudComponentTextPatch({required this.componentId, required this.text});

  final String componentId;
  final String text;
}

/// `{"bind": <path>, "value": <string|number|boolean|null>}`: patches the
/// data model at [path]; every component bound to the path re-resolves to
/// its formatted new value (null formats as empty text).
final class HudDataPatch extends HudWirePatch {
  const HudDataPatch({required this.path, required this.value});

  /// Dot-separated data-model path (optional `$.` prefix accepted).
  final String path;

  final Object? value;
}

/// `ui.preview {doc}`: render through the Phase A preview renderer,
/// never touching the glasses. No envelope id or revision: a preview is
/// not a surface.
final class UiPreviewMessage extends HudWireInbound {
  const UiPreviewMessage({required this.document});

  final HudDocument document;
}

/// `decision.request`: a decision document (design system §6), carried in
/// the same versioned envelope as `ui.render` — one schema, no second
/// wire form.
final class DecisionRequestMessage extends HudWireInbound {
  const DecisionRequestMessage({
    required this.documentId,
    required this.revision,
    required this.document,
  });

  final String documentId;
  final int revision;
  final HudDocument document;
}

/// Parses one decoded inbound bridge envelope into a [HudWireInbound].
///
/// Returns null for types the HUD wire layer does not handle — every
/// unknown type — which keeps the bridge's today's swallow behavior. A
/// malformed envelope of a known type throws [HudWireException]; the wire
/// layer answers with `ui.rendered status: rejected`.
HudWireInbound? parseHudWireInbound(Map<String, dynamic> json) {
  final type = json['type'];
  if (type is! String) {
    return null;
  }
  switch (type) {
    case 'ui.template.save':
      return UiTemplateSaveMessage(
        name: _requireString(json, 'name'),
        version: _requireNonNegativeInt(json, 'version'),
        params: json['params'] ?? const <String, Object?>{},
        body: json['body'],
      );
    case 'ui.template.delete':
      return UiTemplateDeleteMessage(
        name: _requireString(json, 'name'),
        version: json['version'] == null
            ? null
            : _requireNonNegativeInt(json, 'version'),
      );
    case 'ui.render':
      final templateRender = _parseTemplateRender(json);
      if (templateRender != null) {
        return templateRender;
      }
      final versioned = _parseVersionedDocument(json);
      return UiRenderMessage(
        documentId: versioned.documentId,
        revision: versioned.revision,
        document: versioned.document,
      );
    case 'ui.update':
      final documentId = _requireString(json, 'documentId');
      final revision = _requireNonNegativeInt(json, 'revision');
      final rawPatches = json['patches'];
      if (rawPatches is! List) {
        throw const HudWireException(
          HudWireErrorCode.malformed,
          'Missing or non-list "patches".',
        );
      }
      return UiUpdateMessage(
        documentId: documentId,
        revision: revision,
        patches: [for (final raw in rawPatches) _parsePatch(raw)],
      );
    case 'decision.request':
      final versioned = _parseVersionedDocument(json);
      return DecisionRequestMessage(
        documentId: versioned.documentId,
        revision: versioned.revision,
        document: versioned.document,
      );
    case 'ui.clear':
      return UiClearMessage(documentId: _requireString(json, 'documentId'));
    case 'ui.preview':
      return UiPreviewMessage(document: _parseDocumentField(json));
    default:
      return null;
  }
}

/// Parses the template render form, or returns null when `doc` is not one.
UiTemplateRenderMessage? _parseTemplateRender(Map<String, dynamic> json) {
  final doc = json['doc'];
  if (doc is! Map<String, dynamic> || doc['type'] != 'template') {
    return null;
  }
  _rejectUnknownKeys(doc, const {
    'type',
    'documentId',
    'revision',
    'name',
    'version',
    'data',
    'title',
    'priority',
    'space',
    'ttl',
    'nonce',
  });
  final documentId = _requireString(json, 'documentId');
  final revision = _requireNonNegativeInt(json, 'revision');
  if (doc['documentId'] != null && doc['documentId'] != documentId) {
    throw HudWireException(
      HudWireErrorCode.documentIdMismatch,
      'Envelope documentId "$documentId" differs from the document '
      'documentId.',
    );
  }
  if (doc['revision'] != null && doc['revision'] != revision) {
    throw HudWireException(
      HudWireErrorCode.revisionMismatch,
      'Envelope revision $revision differs from the document revision.',
    );
  }
  return UiTemplateRenderMessage(
    documentId: documentId,
    revision: revision,
    name: _requireString(doc, 'name'),
    version: doc['version'] == null
        ? null
        : _requireNonNegativeInt(doc, 'version'),
    data: doc['data'],
    overrides: <String, Object?>{
      for (final key in const ['title', 'priority', 'space', 'ttl', 'nonce'])
        if (doc[key] != null) key: doc[key],
    },
  );
}

/// Parses the shared `{documentId, revision, doc}` envelope used by
/// `ui.render` and `decision.request`. The envelope `revision` is
/// authoritative; a document `revision`, when present, must match.
({String documentId, int revision, HudDocument document})
_parseVersionedDocument(Map<String, dynamic> json) {
  final documentId = _requireString(json, 'documentId');
  final revision = _requireNonNegativeInt(json, 'revision');
  final document = _parseDocumentField(json);
  if (document.documentId != documentId) {
    throw HudWireException(
      HudWireErrorCode.documentIdMismatch,
      'Envelope documentId "$documentId" differs from the document '
      'documentId "${document.documentId}".',
    );
  }
  if (document.revision != null && document.revision != revision) {
    throw HudWireException(
      HudWireErrorCode.revisionMismatch,
      'Envelope revision $revision differs from the document revision '
      '${document.revision}.',
    );
  }
  return (
    documentId: documentId,
    revision: revision,
    document: document,
  );
}

/// Parses one `ui.update` patch entry: either `{id, text}` (component text
/// patch) or `{bind, value}` (data-model patch). Unknown keys and entries
/// that match neither form are machine-readable rejections, never silent
/// no-ops.
HudWirePatch _parsePatch(Object? raw) {
  if (raw is! Map<String, dynamic>) {
    throw const HudWireException(
      HudWireErrorCode.malformed,
      'Every patch must be an object.',
    );
  }
  final hasComponent = raw.containsKey('id') || raw.containsKey('text');
  final hasData = raw.containsKey('bind') || raw.containsKey('value');
  if (hasComponent && hasData) {
    throw const HudWireException(
      HudWireErrorCode.malformed,
      'A patch is either {id, text} or {bind, value}, not a mix.',
    );
  }
  if (hasComponent) {
    _rejectUnknownKeys(raw, {'id', 'text'});
    return HudComponentTextPatch(
      componentId: _requireString(raw, 'id'),
      text: _requireString(raw, 'text'),
    );
  }
  if (hasData) {
    _rejectUnknownKeys(raw, {'bind', 'value'});
    if (!raw.containsKey('value')) {
      throw const HudWireException(
        HudWireErrorCode.malformed,
        'Data patches need a "value" (null clears the value to empty text).',
      );
    }
    final path = _requireString(raw, 'bind');
    try {
      HudDocument.parseBindSegments(path);
    } on HudValidationException catch (error) {
      throw HudWireException(HudWireErrorCode.invalidBind, error.message);
    }
    final value = raw['value'];
    if (value != null && value is! String && value is! num && value is! bool) {
      throw const HudWireException(
        HudWireErrorCode.malformed,
        'Patch "value" must be a string, number, boolean or null.',
      );
    }
    return HudDataPatch(path: path, value: value);
  }
  throw const HudWireException(
    HudWireErrorCode.malformed,
    'A patch must be {id, text} or {bind, value}.',
  );
}

/// Reads and parses the required `doc` field of an envelope.
HudDocument _parseDocumentField(Map<String, dynamic> json) {
  final doc = json['doc'];
  if (doc is! Map<String, dynamic>) {
    throw const HudWireException(
      HudWireErrorCode.malformed,
      'Missing or non-object "doc".',
    );
  }
  return parseHudDocumentJson(doc);
}

String _requireString(Map<String, dynamic> json, String key) {
  final value = json[key];
  if (value is! String || value.trim().isEmpty) {
    throw HudWireException(
      HudWireErrorCode.malformed,
      'Missing or empty string "$key".',
    );
  }
  return value;
}

int _requireNonNegativeInt(Map<String, dynamic> json, String key) {
  final value = json[key];
  if (value is int && value >= 0) {
    return value;
  }
  if (value is double && value == value.roundToDouble() && value >= 0) {
    return value.toInt();
  }
  throw HudWireException(
    HudWireErrorCode.malformed,
    'Missing or invalid non-negative integer "$key".',
  );
}
/// Parses a `doc` payload into a [HudDocument]. The document shape is
/// `{documentId, blocks, priority?, ttl?, nonce?, title?, revision?,
/// dataModel?}`; every component is `{id, type, props, bind?}`.
///
/// Unknown fields are rejected rather than ignored, so a typo comes back
/// as a machine-readable error instead of a silently missing property.
/// Structural and semantic rules stay in [HudDocument.validate]; this
/// parser only maps JSON onto the typed model.
HudDocument parseHudDocumentJson(Map<String, dynamic> json) {
  _rejectUnknownKeys(json, _documentKeys);
  final documentId = _requireString(json, 'documentId');
  final rawBlocks = json['blocks'];
  if (rawBlocks is! List) {
    throw const HudWireException(
      HudWireErrorCode.malformed,
      'Missing or non-list "blocks".',
    );
  }
  final binds = <String, String>{};
  final blocks = <HudBlock>[
    for (final raw in rawBlocks) _parseBlock(raw, binds),
  ];
  final priority = json['priority'] == null
      ? HudPriority.p2Standard
      : _parsePriority(json['priority']);
  final ttlSeconds = json['ttl'] == null
      ? null
      : _requireNonNegativeInt(json, 'ttl');
  final revision = json['revision'] == null
      ? null
      : _requireNonNegativeInt(json, 'revision');
  final dataModel = json['dataModel'];
  if (dataModel != null && dataModel is! Map<String, Object?>) {
    throw const HudWireException(
      HudWireErrorCode.malformed,
      '"dataModel" must be an object.',
    );
  }
  final wake = json['wake'];
  if (wake != null && wake is! bool) {
    throw const HudWireException(
      HudWireErrorCode.malformed,
      '"wake" must be true or false.',
    );
  }
  final resolvedDataModel = dataModel == null
      ? null
      : Map<String, Object?>.from(dataModel as Map<String, Object?>);
  try {
    return HudDocument(
      documentId: documentId,
      blocks: _resolveBoundText(blocks, binds, resolvedDataModel),
      priority: priority,
      ttl: ttlSeconds == null ? null : Duration(seconds: ttlSeconds),
      nonce: _optionalString(json, 'nonce'),
      title: _optionalString(json, 'title'),
      revision: revision,
      dataModel: resolvedDataModel,
      binds: binds.isEmpty ? null : Map<String, String>.unmodifiable(binds),
      space: json['space'] == null ? null : _parseSpace(json['space']),
      menuItems: json['menuItems'] == null
          ? const <HudMenuItem>[]
          : _parseEntryList(json, 'menuItems', _parseMenuItem),
      wake: wake == true,
    );
  } on HudValidationException catch (error) {
    throw HudWireException(HudWireErrorCode.invalidDocument, error.message);
  }
}

/// Resolves every bound component's text from [model] at wire-map time
/// (design system §3): a bound component whose path resolves shows the
/// formatted data value; an unresolvable path or a null data value keeps the
/// component's static text.
List<HudBlock> _resolveBoundText(
  List<HudBlock> blocks,
  Map<String, String> binds,
  Map<String, Object?>? model,
) {
  if (binds.isEmpty || model == null) {
    return blocks;
  }
  List<HudBlock> rebuild(List<HudBlock> blocks) {
    final result = <HudBlock>[];
    for (final block in blocks) {
      final bind = binds[block.elementId.value];
      if (block is HudStatBlock && bind != null) {
        final value = HudDocument.resolveDataModelPath(model, bind);
        if (value != null) {
          result.add(
            HudStatBlock(
              elementId: block.elementId,
              value: HudDocument.formatHudDataValue(value),
              unit: block.unit,
              label: block.label,
              delta: block.delta,
              trend: block.trend,
            ),
          );
          continue;
        }
      }
      if (block is HudTextBlock && bind != null) {
        final value = HudDocument.resolveDataModelPath(model, bind);
        if (value != null) {
          result.add(
            HudTextBlock(
              elementId: block.elementId,
              text: HudDocument.formatHudDataValue(value),
              style: block.style,
              emphasis: block.emphasis,
            ),
          );
          continue;
        }
      }
      result.add(
        switch (block) {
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
        },
      );
    }
    return result;
  }

  return rebuild(blocks);
}

const Set<String> _documentKeys = {
  'documentId',
  'blocks',
  'priority',
  'ttl',
  'nonce',
  'title',
  'revision',
  'dataModel',
  'space',
  'menuItems',
  'wake',
};

/// Parses one component `{id, type, props, bind?}`, recording every `bind`
/// into [binds] (element id → normalized path).
HudBlock _parseBlock(Object? raw, Map<String, String> binds) {
  if (raw is! Map<String, dynamic>) {
    throw const HudWireException(
      HudWireErrorCode.malformed,
      'Every component must be an object.',
    );
  }
  _rejectUnknownKeys(raw, _componentKeys);
  final type = raw['type'];
  if (type is! String) {
    throw const HudWireException(
      HudWireErrorCode.malformed,
      'Missing component "type".',
    );
  }
  final id = _requireString(raw, 'id');
  final propKeys = _propsKeysFor(type);
  if (propKeys == null) {
    throw HudWireException(
      HudWireErrorCode.unknownBlockType,
      'Unknown component type "$type".',
    );
  }
  final String? bind = _parseBind(raw, id, type, binds);
  // A known type with no props means the empty prop set.
  final props = raw['props'] ?? <String, dynamic>{};
  if (props is! Map<String, dynamic>) {
    throw HudWireException(
      HudWireErrorCode.malformed,
      'Component "$id" is missing its "props" object.',
    );
  }
  _rejectUnknownKeys(props, propKeys);
  try {
    // C4b compositions: expanded here into pinned blocks, so the compiler,
    // renderer, and BLE path never see a new block type.
    switch (type) {
      case 'table':
        return _expandTable(id, props);
      case 'checklist':
        return _expandChecklist(id, props);
      case 'data':
        return _expandData(id, props);
      case 'link':
        return _expandLink(id, props);
    }
    return switch (type) {
      'text' => HudTextBlock(
        elementId: HudElementId.parse(id),
        // A bound component may omit its static text: the data model
        // supplies the value at wire-map time.
        text: props['text'] == null
            ? (bind == null
                  ? throw HudWireException(
                      HudWireErrorCode.malformed,
                      'Text component "$id" needs "text" or "bind".',
                    )
                  : '')
            : _requireString(props, 'text'),
        style: props['style'] == null
            ? HudTextStyle.body
            : _parseTextStyle(props['style']),
        emphasis: props['emphasis'] == null
            ? null
            : _parseEmphasis(props['emphasis']),
      ),
      'keyValue' => HudKeyValueBlock(
        elementId: HudElementId.parse(id),
        entries: _parseEntryList(props, 'entries', _parseKeyValueEntry),
      ),
      'status' => HudStatusBlock(
        elementId: HudElementId.parse(id),
        label: _requireString(props, 'label'),
        state: _parseStatusState(_requireField(props, 'state')),
      ),
      'progress' => HudProgressBlock(
        elementId: HudElementId.parse(id),
        fraction: _requireDouble(props, 'fraction'),
        label: _optionalString(props, 'label'),
      ),
      'list' => HudListBlock(
        elementId: HudElementId.parse(id),
        items: _parseEntryList(props, 'items', _parseListItem),
        selectedItemId: props['selectedItemId'] == null
            ? null
            : HudElementId.parse(_requireString(props, 'selectedItemId')),
      ),
      'choice' => HudChoiceBlock(
        elementId: HudElementId.parse(id),
        prompt: _requireString(props, 'prompt'),
        options: _parseEntryList(props, 'options', _parseChoiceOption),
        selectedOptionId: props['selectedOptionId'] == null
            ? null
            : HudElementId.parse(_requireString(props, 'selectedOptionId')),
        decisionId: _optionalString(props, 'decisionId'),
        ttl: _optionalDuration(props, 'ttl'),
        nonce: _optionalString(props, 'nonce'),
        agent: _optionalString(props, 'agent'),
        multiple: _optionalBool(props, 'multiple') ?? false,
        minSelected: props['minSelected'] == null
            ? 0
            : _requireNonNegativeInt(props, 'minSelected'),
        maxSelected: props['maxSelected'] == null
            ? null
            : _requireNonNegativeInt(props, 'maxSelected'),
        checkedOptionIds: props['checkedOptionIds'] == null
            ? const []
            : [
                for (final id in _parseStringList(props, 'checkedOptionIds'))
                  HudElementId.parse(id),
              ],
      ),
      'confirm' => HudConfirmBlock(
        elementId: HudElementId.parse(id),
        prompt: _requireString(props, 'prompt'),
        confirmLabel: _optionalString(props, 'confirmLabel') ?? 'Confirm',
        cancelLabel: _optionalString(props, 'cancelLabel') ?? 'Cancel',
        selectedOptionId: props['selectedOptionId'] == null
            ? null
            : HudElementId.parse(_requireString(props, 'selectedOptionId')),
        decisionId: _optionalString(props, 'decisionId'),
        risk: props['risk'] == null
            ? HudRisk.low
            : _parseRisk(props['risk']),
        ttl: _optionalDuration(props, 'ttl'),
        nonce: _optionalString(props, 'nonce'),
        stakes: _optionalString(props, 'stakes'),
        agent: _optionalString(props, 'agent'),
      ),
      'icon' => HudIconBlock(
        elementId: HudElementId.parse(id),
        iconId: _requireString(props, 'iconId'),
      ),
      'divider' => HudDividerBlock(elementId: HudElementId.parse(id)),
      'header' => HudHeaderBlock(
        elementId: HudElementId.parse(id),
        title: _requireString(props, 'title'),
        statusIconIds: props['statusIconIds'] == null
            ? const []
            : _parseStringList(props, 'statusIconIds'),
        agent: _optionalString(props, 'agent'),
      ),
      'badge' => HudBadgeBlock(
        elementId: HudElementId.parse(id),
        count: props['count'] == null ? null : _requireInt(props, 'count'),
        label: _optionalString(props, 'label'),
      ),
      'footer' => HudFooterBlock(
        elementId: HudElementId.parse(id),
        hints: props['hints'] == null
            ? const []
            : _parseEntryList(props, 'hints', _parseFooterHint),
        source: _optionalString(props, 'source'),
        freshness: _optionalString(props, 'freshness'),
      ),
      'stat' => HudStatBlock(
        elementId: HudElementId.parse(id),
        // A bound stat may omit its static value: the data model supplies
        // it at wire-map time.
        value: props['value'] == null && bind != null
            ? ''
            : _requireString(props, 'value'),
        unit: _optionalString(props, 'unit'),
        label: _optionalString(props, 'label'),
        delta: _optionalString(props, 'delta'),
        trend: props['trend'] == null
            ? const []
            : _parseDoubleList(props, 'trend'),
      ),
      'spark' => HudSparkBlock(
        elementId: HudElementId.parse(id),
        series: _parseDoubleList(props, 'series'),
        label: _optionalString(props, 'label'),
        range: props['range'] == null
            ? null
            : _parseDoubleList(props, 'range'),
      ),
      'line' => HudLineBlock(
        elementId: HudElementId.parse(id),
        series: _parseEntryList(props, 'series', _parseLineSeries),
        xLabel: _optionalString(props, 'xLabel'),
        yLabel: _optionalString(props, 'yLabel'),
      ),
      'bar' => HudBarBlock(
        elementId: HudElementId.parse(id),
        bars: _parseEntryList(props, 'bars', _parseBarEntry),
        orientation: props['orientation'] == null
            ? HudBarOrientation.vertical
            : _parseBarOrientation(props['orientation']),
      ),
      'gauge' => HudGaugeBlock(
        elementId: HudElementId.parse(id),
        value: _requireDouble(props, 'value'),
        min: props['min'] == null ? 0 : _requireDouble(props, 'min'),
        max: props['max'] == null ? 100 : _requireDouble(props, 'max'),
        thresholds: props['thresholds'] == null
            ? const []
            : _parseDoubleList(props, 'thresholds'),
        label: _optionalString(props, 'label'),
        unit: _optionalString(props, 'unit'),
      ),
      'timeline' => HudTimelineBlock(
        elementId: HudElementId.parse(id),
        events: _parseEntryList(props, 'events', _parseTimelineEvent),
        windowStart: _parseWindow(props, 'window').$1,
        windowEnd: _parseWindow(props, 'window').$2,
        now: props['now'] == null ? null : _requireDouble(props, 'now'),
        startLabel: _optionalString(props, 'startLabel'),
        endLabel: _optionalString(props, 'endLabel'),
      ),
      'daystrip' => HudDaystripBlock(
        elementId: HudElementId.parse(id),
        rangeStart: _parseWindow(props, 'range').$1,
        rangeEnd: _parseWindow(props, 'range').$2,
        blocks: _parseEntryList(props, 'blocks', _parseDaystripEntry),
        now: props['now'] == null ? null : _requireDouble(props, 'now'),
      ),
      'image' => HudImageBlock(
        elementId: HudElementId.parse(id),
        source: _parseImageSource(props),
        alt: _requireString(props, 'alt'),
        fit: props['fit'] == null
            ? HudImageFit.contain
            : _parseImageFit(props['fit']),
      ),
      'stack' => HudStackBlock(
        elementId: HudElementId.parse(id),
        children: _parseChildren(props, binds),
      ),
      'row' => HudRowBlock(
        elementId: HudElementId.parse(id),
        split: _parseRowSplit(_requireField(props, 'split')),
        children: _parseChildren(props, binds),
      ),
      'tiles' => HudTilesBlock(
        elementId: HudElementId.parse(id),
        children: _parseChildren(props, binds),
      ),
      'card' => HudCardBlock(
        elementId: HudElementId.parse(id),
        children: _parseChildren(props, binds),
        title: _optionalString(props, 'title'),
      ),
      _ => throw HudWireException(
        HudWireErrorCode.unknownBlockType,
        'Unknown component type "$type".',
      ),
    };
  } on HudValidationException catch (error) {
    throw HudWireException(HudWireErrorCode.invalidDocument, error.message);
  }
}

/// Known keys of a component envelope.
const Set<String> _componentKeys = {'id', 'type', 'props', 'bind'};

/// Validates and records a component `bind`: the path grammar and the
/// text-only target rule of this slice are enforced here, so a bad bind
/// comes back as [HudWireErrorCode.invalidBind] instead of a silent
/// fallback. Returns the normalized path, or null when absent.
String? _parseBind(
  Map<String, dynamic> raw,
  String componentId,
  String type,
  Map<String, String> binds,
) {
  final rawBind = raw['bind'];
  if (rawBind == null) {
    return null;
  }
  if (rawBind is! String || rawBind.trim().isEmpty) {
    throw const HudWireException(
      HudWireErrorCode.invalidBind,
      'Component "bind" must be a non-empty string.',
    );
  }
  if (type != 'text' && type != 'stat') {
    throw HudWireException(
      HudWireErrorCode.invalidBind,
      'Bind is only supported on text components and stat values; '
      '"$componentId" is "$type".',
    );
  }
  try {
    final normalized = HudDocument.normalizeBindPath(rawBind);
    binds[componentId] = normalized;
    return normalized;
  } on HudValidationException catch (error) {
    throw HudWireException(HudWireErrorCode.invalidBind, error.message);
  }
}

const Set<String> _textProps = {'text', 'style', 'emphasis'};
const Set<String> _keyValueProps = {'entries'};
const Set<String> _statusProps = {'label', 'state'};
const Set<String> _progressProps = {'fraction', 'label'};
const Set<String> _listProps = {'items', 'selectedItemId'};
const Set<String> _choiceProps = {
  'prompt',
  'options',
  'selectedOptionId',
  'decisionId',
  'ttl',
  'nonce',
  'agent',
  'multiple',
  'minSelected',
  'maxSelected',
  'checkedOptionIds',
};
const Set<String> _confirmProps = {
  'prompt',
  'confirmLabel',
  'cancelLabel',
  'selectedOptionId',
  'decisionId',
  'risk',
  'ttl',
  'nonce',
  'stakes',
  'agent',
};
const Set<String> _iconProps = {'iconId'};
const Set<String> _dividerProps = <String>{};
const Set<String> _headerProps = {'title', 'statusIconIds', 'agent'};
const Set<String> _badgeProps = {'count', 'label'};
const Set<String> _footerProps = {'hints', 'source', 'freshness'};
const Set<String> _statProps = {'value', 'unit', 'label', 'delta', 'trend'};
const Set<String> _sparkProps = {'series', 'label', 'range'};
const Set<String> _lineProps = {'series', 'xLabel', 'yLabel'};
const Set<String> _barProps = {'bars', 'orientation'};
const Set<String> _gaugeProps = {
  'value',
  'min',
  'max',
  'thresholds',
  'label',
  'unit',
};
const Set<String> _timelineProps = {
  'events',
  'window',
  'now',
  'startLabel',
  'endLabel',
};
const Set<String> _daystripProps = {'range', 'blocks', 'now'};
const Set<String> _imageProps = {'src', 'alt', 'fit'};
const Set<String> _stackProps = {'children'};
const Set<String> _rowProps = {'split', 'children'};
const Set<String> _tilesProps = {'children'};
const Set<String> _cardProps = {'children', 'title'};
const Set<String> _tableProps = {'columns', 'rows'};
const Set<String> _checklistProps = {'items', 'title'};
const Set<String> _linkProps = {'url', 'label'};
const Set<String> _dataProps = {
  'label',
  'value',
  'unit',
  'delta',
  'series',
  'parts',
  'ranking',
  'lines',
  'hint',
};

/// The pinned prop keys for a component [type], or null when [type] is not
/// a known block name (the switch then raises `unknownBlockType`).
Set<String>? _propsKeysFor(String type) => switch (type) {
  'text' => _textProps,
  'keyValue' => _keyValueProps,
  'status' => _statusProps,
  'progress' => _progressProps,
  'list' => _listProps,
  'choice' => _choiceProps,
  'confirm' => _confirmProps,
  'icon' => _iconProps,
  'divider' => _dividerProps,
  'header' => _headerProps,
  'badge' => _badgeProps,
  'footer' => _footerProps,
  'stat' => _statProps,
  'spark' => _sparkProps,
  'line' => _lineProps,
  'bar' => _barProps,
  'gauge' => _gaugeProps,
  'timeline' => _timelineProps,
  'daystrip' => _daystripProps,
  'image' => _imageProps,
  'stack' => _stackProps,
  'row' => _rowProps,
  'tiles' => _tilesProps,
  'card' => _cardProps,
  'table' => _tableProps,
  'checklist' => _checklistProps,
  'data' => _dataProps,
  'link' => _linkProps,
  _ => null,
};

/// `; did you mean "x"?` for the nearest allowed key within edit distance
/// 2, or an empty string.
String _didYouMean(String key, Set<String> allowed) {
  String? best;
  var bestDistance = 3;
  for (final candidate in allowed.toList()..sort()) {
    final distance = _editDistance(key, candidate);
    if (distance < bestDistance) {
      bestDistance = distance;
      best = candidate;
    }
  }
  return best == null ? '' : '; did you mean "$best"?';
}

int _editDistance(String a, String b) {
  var previous = List<int>.generate(b.length + 1, (i) => i);
  for (var i = 1; i <= a.length; i++) {
    final current = List<int>.filled(b.length + 1, 0)..[0] = i;
    for (var j = 1; j <= b.length; j++) {
      final cost = a.codeUnitAt(i - 1) == b.codeUnitAt(j - 1) ? 0 : 1;
      current[j] = [
        previous[j] + 1,
        current[j - 1] + 1,
        previous[j - 1] + cost,
      ].reduce((x, y) => x < y ? x : y);
    }
    previous = current;
  }
  return previous[b.length];
}

void _rejectUnknownKeys(Map<String, dynamic> json, Set<String> allowed) {
  for (final key in json.keys) {
    if (!allowed.contains(key)) {
      throw HudWireException(
        HudWireErrorCode.unknownProp,
        'Unknown prop "$key"; the pinned schema does not define it'
        '${_didYouMean(key, allowed)}.',
      );
    }
  }
}

Object _requireField(Map<String, dynamic> json, String key) {
  final value = json[key];
  if (value == null) {
    throw HudWireException(
      HudWireErrorCode.malformed,
      'Missing required field "$key".',
    );
  }
  return value;
}

String? _optionalString(Map<String, dynamic> json, String key) {
  final value = json[key];
  if (value == null) {
    return null;
  }
  if (value is! String) {
    throw HudWireException(
      HudWireErrorCode.malformed,
      'Field "$key" must be a string.',
    );
  }
  return value;
}

List<HudBlock> _parseChildren(
  Map<String, dynamic> props,
  Map<String, String> binds,
) {
  final children = props['children'];
  if (children is! List) {
    throw const HudWireException(
      HudWireErrorCode.malformed,
      'Container props need a "children" list.',
    );
  }
  return [for (final raw in children) _parseBlock(raw, binds)];
}

List<T> _parseEntryList<T>(
  Map<String, dynamic> props,
  String key,
  T Function(Map<String, dynamic> entry) parse,
) {
  final raw = props[key];
  if (raw is! List) {
    throw HudWireException(
      HudWireErrorCode.malformed,
      'Missing or non-list "$key".',
    );
  }
  return [
    for (final entry in raw)
      parse(
        entry is Map<String, dynamic>
            ? entry
            : throw const HudWireException(
                HudWireErrorCode.malformed,
                'List entries must be objects.',
              ),
      ),
  ];
}

List<String> _parseStringList(Map<String, dynamic> props, String key) {
  final raw = props[key];
  if (raw is! List) {
    throw HudWireException(
      HudWireErrorCode.malformed,
      'Missing or non-list "$key".',
    );
  }
  return [
    for (final item in raw)
      item is String
          ? item
          : throw HudWireException(
              HudWireErrorCode.malformed,
              '"$key" entries must be strings.',
            ),
  ];
}

List<double> _parseDoubleList(Map<String, dynamic> props, String key) {
  final raw = props[key];
  if (raw is! List) {
    throw HudWireException(
      HudWireErrorCode.malformed,
      'Missing or non-list "$key".',
    );
  }
  return [
    for (final item in raw)
      item is num
          ? item.toDouble()
          : throw HudWireException(
              HudWireErrorCode.malformed,
              '"$key" entries must be numbers.',
            ),
  ];
}

double _requireDouble(Map<String, dynamic> props, String key) {
  final value = props[key];
  if (value is! num) {
    throw HudWireException(
      HudWireErrorCode.malformed,
      'Missing or non-numeric "$key".',
    );
  }
  return value.toDouble();
}

int _requireInt(Map<String, dynamic> props, String key) {
  final value = props[key];
  if (value is int) {
    return value;
  }
  if (value is double && value == value.roundToDouble()) {
    return value.toInt();
  }
  throw HudWireException(
    HudWireErrorCode.malformed,
    'Missing or invalid integer "$key".',
  );
}

Duration? _optionalDuration(Map<String, dynamic> props, String key) {
  if (props[key] == null) {
    return null;
  }
  return Duration(seconds: _requireNonNegativeInt(props, key));
}
HudKeyValueEntry _parseKeyValueEntry(Map<String, dynamic> entry) {
  _rejectUnknownKeys(entry, {'label', 'value'});
  return HudKeyValueEntry(
    label: _requireString(entry, 'label'),
    value: _requireString(entry, 'value'),
  );
}

HudMenuItem _parseMenuItem(Map<String, dynamic> entry) {
  _rejectUnknownKeys(entry, {'id', 'label', 'risk'});
  final risk = entry['risk'];
  return HudMenuItem(
    itemId: HudElementId.parse(_requireString(entry, 'id')),
    label: _requireString(entry, 'label'),
    risk: switch (risk) {
      null || 'low' => HudMenuRisk.low,
      'med' => HudMenuRisk.med,
      _ => throw HudWireException(
        HudWireErrorCode.malformed,
        'Menu item risk must be "low" or "med".',
      ),
    },
  );
}

HudListItem _parseListItem(Map<String, dynamic> entry) {
  _rejectUnknownKeys(entry, {'itemId', 'text', 'url'});
  return HudListItem(
    itemId: HudElementId.parse(_requireString(entry, 'itemId')),
    text: _requireString(entry, 'text'),
    url: _optionalString(entry, 'url'),
  );
}

HudChoiceOption _parseChoiceOption(Map<String, dynamic> entry) {
  _rejectUnknownKeys(entry, {'optionId', 'label'});
  return HudChoiceOption(
    optionId: HudElementId.parse(_requireString(entry, 'optionId')),
    label: _requireString(entry, 'label'),
  );
}

HudFooterHint _parseFooterHint(Map<String, dynamic> entry) {
  _rejectUnknownKeys(entry, {'gesture', 'label'});
  return HudFooterHint(
    gesture: _requireString(entry, 'gesture'),
    label: _requireString(entry, 'label'),
  );
}

HudLineSeries _parseLineSeries(Map<String, dynamic> entry) {
  _rejectUnknownKeys(entry, {'name', 'points'});
  return HudLineSeries(
    name: _requireString(entry, 'name'),
    points: _parseDoubleList(entry, 'points'),
  );
}

HudBarEntry _parseBarEntry(Map<String, dynamic> entry) {
  _rejectUnknownKeys(entry, {'label', 'value'});
  return HudBarEntry(
    label: _requireString(entry, 'label'),
    value: _requireDouble(entry, 'value'),
  );
}

HudTimelineEvent _parseTimelineEvent(Map<String, dynamic> entry) {
  _rejectUnknownKeys(entry, {'t', 'label', 'emphasis'});
  return HudTimelineEvent(
    t: _requireDouble(entry, 't'),
    label: _requireString(entry, 'label'),
    emphasis: entry['emphasis'] == null
        ? HudEmphasis.primary
        : _parseEmphasis(entry['emphasis']),
  );
}

HudDaystripEntry _parseDaystripEntry(Map<String, dynamic> entry) {
  _rejectUnknownKeys(entry, {'start', 'end', 'label', 'emphasis'});
  return HudDaystripEntry(
    start: _requireDouble(entry, 'start'),
    end: _requireDouble(entry, 'end'),
    label: _requireString(entry, 'label'),
    emphasis: entry['emphasis'] == null
        ? HudEmphasis.primary
        : _parseEmphasis(entry['emphasis']),
  );
}

/// A required `[start, end]` pair of numbers.
(double, double) _parseWindow(Map<String, dynamic> props, String key) {
  final values = _parseDoubleList(props, key);
  if (values.length != 2) {
    throw HudWireException(
      HudWireErrorCode.malformed,
      '"$key" must be [start, end].',
    );
  }
  return (values[0], values[1]);
}

bool? _optionalBool(Map<String, dynamic> props, String key) {
  final value = props[key];
  if (value == null) {
    return null;
  }
  if (value is! bool) {
    throw HudWireException(
      HudWireErrorCode.malformed,
      'Field "$key" must be true or false.',
    );
  }
  return value;
}

HudSpace _parseSpace(Object? value) => switch (value) {
  'interrupt' => HudSpace.interrupt,
  'focus' => HudSpace.focus,
  'glance' => HudSpace.glance,
  _ => throw const HudWireException(
    HudWireErrorCode.malformed,
    '"space" must be one of interrupt, focus, glance.',
  ),
};

HudPriority _parsePriority(Object? value) {
  if (value is! String) {
    throw const HudWireException(
      HudWireErrorCode.malformed,
      '"priority" must be a string.',
    );
  }
  return switch (value) {
    'p0' => HudPriority.p0Interrupt,
    'p1' => HudPriority.p1Urgent,
    'p2' => HudPriority.p2Standard,
    'p3' => HudPriority.p3Ambient,
    _ => throw HudWireException(
      HudWireErrorCode.unknownProp,
      'Unknown priority "$value"; expected p0, p1, p2 or p3.',
    ),
  };
}

HudTextStyle _parseTextStyle(Object? value) {
  if (value is! String) {
    throw const HudWireException(
      HudWireErrorCode.malformed,
      '"style" must be a string.',
    );
  }
  return switch (value) {
    'title' => HudTextStyle.title,
    'body' => HudTextStyle.body,
    'caption' => HudTextStyle.caption,
    'mono' => HudTextStyle.mono,
    _ => throw HudWireException(
      HudWireErrorCode.unknownProp,
      'Unknown style "$value".',
    ),
  };
}

HudEmphasis _parseEmphasis(Object? value) {
  if (value is! String) {
    throw const HudWireException(
      HudWireErrorCode.malformed,
      '"emphasis" must be a string.',
    );
  }
  return switch (value) {
    'primary' => HudEmphasis.primary,
    'secondary' => HudEmphasis.secondary,
    'focus' => HudEmphasis.focus,
    _ => throw HudWireException(
      HudWireErrorCode.unknownProp,
      'Unknown emphasis "$value".',
    ),
  };
}

HudStatusState _parseStatusState(Object? value) {
  if (value is! String) {
    throw const HudWireException(
      HudWireErrorCode.malformed,
      '"state" must be a string.',
    );
  }
  return switch (value) {
    'neutral' => HudStatusState.neutral,
    'active' => HudStatusState.active,
    'success' => HudStatusState.success,
    'warning' => HudStatusState.warning,
    'critical' => HudStatusState.critical,
    _ => throw HudWireException(
      HudWireErrorCode.unknownProp,
      'Unknown status state "$value".',
    ),
  };
}

/// Decision risk (design system §6 pins the wire names `low|med|high`).
HudRisk _parseRisk(Object? value) {
  if (value is! String) {
    throw const HudWireException(
      HudWireErrorCode.malformed,
      '"risk" must be a string.',
    );
  }
  return switch (value) {
    'low' => HudRisk.low,
    'med' || 'medium' => HudRisk.medium,
    'high' => HudRisk.high,
    _ => throw HudWireException(
      HudWireErrorCode.unknownProp,
      'Unknown risk "$value"; expected low, med or high.',
    ),
  };
}

HudBarOrientation _parseBarOrientation(Object? value) {
  if (value is! String) {
    throw const HudWireException(
      HudWireErrorCode.malformed,
      '"orientation" must be a string.',
    );
  }
  return switch (value) {
    'vertical' => HudBarOrientation.vertical,
    'horizontal' => HudBarOrientation.horizontal,
    _ => throw HudWireException(
      HudWireErrorCode.unknownProp,
      'Unknown bar orientation "$value".',
    ),
  };
}

/// Parses and validates an `image` `src`. Every failure is a wire rejection
/// with its own machine-readable code and a fixed message that never echoes
/// agent bytes.
HudImageSource _parseImageSource(Map<String, dynamic> props) {
  final src = _requireString(props, 'src');
  try {
    return HudImageSource.fromDataUri(src);
  } on HudImageException catch (error) {
    throw HudWireException(switch (error.rejection) {
      HudImageRejection.invalidSource => HudWireErrorCode.invalidImageSource,
      HudImageRejection.tooLarge => HudWireErrorCode.imageTooLarge,
      HudImageRejection.invalidFormat => HudWireErrorCode.invalidImageFormat,
      HudImageRejection.dimensionsExceeded =>
        HudWireErrorCode.imageDimensionsExceeded,
    }, error.message);
  }
}

HudImageFit _parseImageFit(Object? value) {
  if (value is! String) {
    throw const HudWireException(
      HudWireErrorCode.malformed,
      '"fit" must be a string.',
    );
  }
  return switch (value) {
    'contain' => HudImageFit.contain,
    'cover' => HudImageFit.cover,
    _ => throw const HudWireException(
      HudWireErrorCode.unknownProp,
      'Image fit must be "contain" or "cover".',
    ),
  };
}

HudRowSplit _parseRowSplit(Object? value) {
  if (value is! String) {
    throw const HudWireException(
      HudWireErrorCode.malformed,
      '"split" must be a string.',
    );
  }
  return switch (value) {
    'half' => HudRowSplit.half,
    'third' => HudRowSplit.third,
    'twoThirds' => HudRowSplit.twoThirds,
    _ => throw HudWireException(
      HudWireErrorCode.unknownProp,
      'Unknown row split "$value".',
    ),
  };
}
/// Serializes a [HudDocument] to its wire form: the inverse of
/// [parseHudDocumentJson]. Defaults stay implicit (null optionals are
/// omitted), so a round trip reproduces the same typed model.
Map<String, dynamic> hudDocumentToJson(HudDocument document) {
  return {
    'documentId': document.documentId,
    'blocks': [
      for (final block in document.blocks)
        _blockToJson(block, document.binds),
    ],
    'priority': _priorityWireName(document.priority),
    if (document.ttl != null) 'ttl': document.ttl!.inSeconds,
    if (document.nonce != null) 'nonce': document.nonce,
    if (document.title != null) 'title': document.title,
    if (document.revision != null) 'revision': document.revision,
    if (document.dataModel != null) 'dataModel': document.dataModel,
    if (document.space != null) 'space': document.space!.name,
    if (document.wake) 'wake': true,
    if (document.menuItems.isNotEmpty)
      'menuItems': [
        for (final item in document.menuItems)
          {
            'id': item.itemId.value,
            'label': item.label,
            'risk': item.risk.name,
          },
      ],
  };
}

String _priorityWireName(HudPriority priority) => switch (priority) {
  HudPriority.p0Interrupt => 'p0',
  HudPriority.p1Urgent => 'p1',
  HudPriority.p2Standard => 'p2',
  HudPriority.p3Ambient => 'p3',
};

String _styleWireName(HudTextStyle style) => switch (style) {
  HudTextStyle.title => 'title',
  HudTextStyle.body => 'body',
  HudTextStyle.caption => 'caption',
  HudTextStyle.mono => 'mono',
};

String _emphasisWireName(HudEmphasis emphasis) => switch (emphasis) {
  HudEmphasis.primary => 'primary',
  HudEmphasis.secondary => 'secondary',
  HudEmphasis.focus => 'focus',
};

String _statusStateWireName(HudStatusState state) => switch (state) {
  HudStatusState.neutral => 'neutral',
  HudStatusState.active => 'active',
  HudStatusState.success => 'success',
  HudStatusState.warning => 'warning',
  HudStatusState.critical => 'critical',
};

String _riskWireName(HudRisk risk) => switch (risk) {
  HudRisk.low => 'low',
  HudRisk.medium => 'med',
  HudRisk.high => 'high',
};

String _barOrientationWireName(HudBarOrientation orientation) =>
    switch (orientation) {
      HudBarOrientation.vertical => 'vertical',
      HudBarOrientation.horizontal => 'horizontal',
    };

String _rowSplitWireName(HudRowSplit split) => switch (split) {
  HudRowSplit.half => 'half',
  HudRowSplit.third => 'third',
  HudRowSplit.twoThirds => 'twoThirds',
};

/// Serializes one block to `{id, type, props}`, re-attaching `bind` for a
/// component listed in [binds].
Map<String, dynamic> _blockToJson(HudBlock block, Map<String, String>? binds) {
  final id = block.elementId.value;
  return switch (block) {
    HudTextBlock() => {
      'id': id,
      'type': 'text',
      'props': {
        'text': block.text,
        'style': _styleWireName(block.style),
        if (block.emphasis != null) 'emphasis': _emphasisWireName(block.emphasis!),
      },
      if (binds != null && binds.containsKey(id)) 'bind': binds[id],
    },
    HudKeyValueBlock() => {
      'id': id,
      'type': 'keyValue',
      'props': {
        'entries': [
          for (final entry in block.entries)
            {'label': entry.label, 'value': entry.value},
        ],
      },
    },
    HudStatusBlock() => {
      'id': id,
      'type': 'status',
      'props': {'label': block.label, 'state': _statusStateWireName(block.state)},
    },
    HudProgressBlock() => {
      'id': id,
      'type': 'progress',
      'props': {
        'fraction': block.fraction,
        if (block.label != null) 'label': block.label,
      },
    },
    HudListBlock() => {
      'id': id,
      'type': 'list',
      'props': {
        'items': [
          for (final item in block.items)
            {
              'itemId': item.itemId.value,
              'text': item.text,
              'url': ?item.url,
            },
        ],
        if (block.selectedItemId != null)
          'selectedItemId': block.selectedItemId!.value,
      },
    },
    HudChoiceBlock() => {
      'id': id,
      'type': 'choice',
      'props': {
        'prompt': block.prompt,
        'options': [
          for (final option in block.options)
            {'optionId': option.optionId.value, 'label': option.label},
        ],
        if (block.selectedOptionId != null)
          'selectedOptionId': block.selectedOptionId!.value,
        if (block.decisionId != null) 'decisionId': block.decisionId,
        if (block.ttl != null) 'ttl': block.ttl!.inSeconds,
        if (block.nonce != null) 'nonce': block.nonce,
        if (block.agent != null) 'agent': block.agent,
        if (block.multiple) 'multiple': true,
        if (block.multiple && block.minSelected != 0)
          'minSelected': block.minSelected,
        if (block.maxSelected != null) 'maxSelected': block.maxSelected,
        if (block.checkedOptionIds.isNotEmpty)
          'checkedOptionIds': [
            for (final id in block.checkedOptionIds) id.value,
          ],
      },
    },
    HudConfirmBlock() => {
      'id': id,
      'type': 'confirm',
      'props': {
        'prompt': block.prompt,
        'confirmLabel': block.confirmLabel,
        'cancelLabel': block.cancelLabel,
        if (block.selectedOptionId != null)
          'selectedOptionId': block.selectedOptionId!.value,
        if (block.decisionId != null) 'decisionId': block.decisionId,
        'risk': _riskWireName(block.risk),
        if (block.ttl != null) 'ttl': block.ttl!.inSeconds,
        if (block.nonce != null) 'nonce': block.nonce,
        if (block.stakes != null) 'stakes': block.stakes,
        if (block.agent != null) 'agent': block.agent,
      },
    },
    HudIconBlock() => {'id': id, 'type': 'icon', 'props': {'iconId': block.iconId}},
    HudDividerBlock() => {
      'id': id,
      'type': 'divider',
      'props': <String, dynamic>{},
    },
    HudHeaderBlock() => {
      'id': id,
      'type': 'header',
      'props': {
        'title': block.title,
        'statusIconIds': block.statusIconIds,
        if (block.agent != null) 'agent': block.agent,
      },
    },
    HudBadgeBlock() => {
      'id': id,
      'type': 'badge',
      'props': {
        if (block.count != null) 'count': block.count,
        if (block.label != null) 'label': block.label,
      },
    },
    HudFooterBlock() => {
      'id': id,
      'type': 'footer',
      'props': {
        'hints': [
          for (final hint in block.hints)
            {'gesture': hint.gesture, 'label': hint.label},
        ],
        if (block.source != null) 'source': block.source,
        if (block.freshness != null) 'freshness': block.freshness,
      },
    },
    HudStatBlock() => {
      'id': id,
      'type': 'stat',
      'props': {
        'value': block.value,
        if (block.unit != null) 'unit': block.unit,
        if (block.label != null) 'label': block.label,
        if (block.delta != null) 'delta': block.delta,
        'trend': block.trend,
      },
      if (binds != null && binds.containsKey(id)) 'bind': binds[id],
    },
    HudSparkBlock() => {
      'id': id,
      'type': 'spark',
      'props': {
        'series': block.series,
        if (block.label != null) 'label': block.label,
        if (block.range != null) 'range': block.range,
      },
    },
    HudLineBlock() => {
      'id': id,
      'type': 'line',
      'props': {
        'series': [
          for (final series in block.series)
            {'name': series.name, 'points': series.points},
        ],
        if (block.xLabel != null) 'xLabel': block.xLabel,
        if (block.yLabel != null) 'yLabel': block.yLabel,
      },
    },
    HudBarBlock() => {
      'id': id,
      'type': 'bar',
      'props': {
        'bars': [
          for (final bar in block.bars)
            {'label': bar.label, 'value': bar.value},
        ],
        'orientation': _barOrientationWireName(block.orientation),
      },
    },
    HudGaugeBlock() => {
      'id': id,
      'type': 'gauge',
      'props': {
        'value': block.value,
        'min': block.min,
        'max': block.max,
        if (block.thresholds.isNotEmpty) 'thresholds': block.thresholds,
        if (block.label != null) 'label': block.label,
        if (block.unit != null) 'unit': block.unit,
      },
    },
    HudTimelineBlock() => {
      'id': id,
      'type': 'timeline',
      'props': {
        'events': [
          for (final event in block.events)
            {
              't': event.t,
              'label': event.label,
              'emphasis': event.emphasis.name,
            },
        ],
        'window': [block.windowStart, block.windowEnd],
        if (block.now != null) 'now': block.now,
        if (block.startLabel != null) 'startLabel': block.startLabel,
        if (block.endLabel != null) 'endLabel': block.endLabel,
      },
    },
    HudDaystripBlock() => {
      'id': id,
      'type': 'daystrip',
      'props': {
        'range': [block.rangeStart, block.rangeEnd],
        'blocks': [
          for (final entry in block.blocks)
            {
              'start': entry.start,
              'end': entry.end,
              'label': entry.label,
              'emphasis': entry.emphasis.name,
            },
        ],
        if (block.now != null) 'now': block.now,
      },
    },
    HudImageBlock() => {
      'id': id,
      'type': 'image',
      'props': {
        'src': block.source.dataUri,
        'alt': block.alt,
        'fit': block.fit.name,
      },
    },
    HudStackBlock() => {
      'id': id,
      'type': 'stack',
      'props': {
        'children': [for (final child in block.children) _blockToJson(child, binds)],
      },
    },
    HudRowBlock() => {
      'id': id,
      'type': 'row',
      'props': {
        'split': _rowSplitWireName(block.split),
        'children': [for (final child in block.children) _blockToJson(child, binds)],
      },
    },
    HudTilesBlock() => {
      'id': id,
      'type': 'tiles',
      'props': {
        'children': [for (final child in block.children) _blockToJson(child, binds)],
      },
    },
    HudCardBlock() => {
      'id': id,
      'type': 'card',
      'props': {
        'children': [for (final child in block.children) _blockToJson(child, binds)],
        if (block.title != null) 'title': block.title,
      },
    },
  };
}

/// Per-`documentId` monotonic revision tracking (design system §3). The
/// wire layer drops `ui.render`/`ui.update` messages whose revision is
/// older than or equal to the last applied revision for that documentId
/// (lint code `STALE_REVISION`) and never renders an older revision over
/// a newer one.
final class HudRevisionRegistry {
  /// Upper bound on tracked document ids. Past the bound the oldest
  /// insertion is dropped, so a long session cannot grow the map without
  /// limit; a dropped id simply starts a fresh sequence if it returns.
  static const int maximumTrackedDocuments = 64;

  final Map<String, int> _lastApplied = <String, int>{};

  /// Returns true when [revision] applies — it is newer than the last
  /// applied revision for [documentId], or the first for that id — and
  /// records it as such. Returns false for a stale or duplicate revision;
  /// the caller must drop the message and warn the sender.
  bool checkAndRecord(String documentId, int revision) {
    final last = _lastApplied[documentId];
    if (last != null && revision <= last) {
      return false;
    }
    if (last == null && _lastApplied.length >= maximumTrackedDocuments) {
      _lastApplied.remove(_lastApplied.keys.first);
    }
    _lastApplied[documentId] = revision;
    return true;
  }

  /// The last applied revision for [documentId], or null when the id was
  /// never applied or was forgotten.
  int? lastAppliedRevision(String documentId) => _lastApplied[documentId];

  /// Forgets a document id (for example after `ui.clear`), so a later
  /// render starts a fresh revision sequence.
  void forget(String documentId) => _lastApplied.remove(documentId);

  /// Drops all tracked ids.
  void clear() => _lastApplied.clear();
}

/// Serializes one lint finding for `ui.rendered` / `ui.preview.result`.
Map<String, dynamic> hudLintFindingToJson(HudLintFinding finding) => {
  'code': finding.code.wireName,
  'severity': finding.severity.name,
  'message': finding.message,
  if (finding.elementId != null) 'elementId': finding.elementId,
  if (finding.path != null) 'path': finding.path,
  if (finding.fix != null) 'fix': finding.fix,
  if (finding.autoApplied) 'autoApplied': true,
};

/// Builds the outbound `ui.rendered {documentId, status, warnings[],
/// lint[]}` feedback envelope (design system §3). Feedback, not just
/// rejection: `degraded` tells the agent the composition survived with
/// changes, `rejected` carries the machine-readable reason.
Map<String, dynamic> hudRenderedJson({
  required String documentId,
  required HudRenderStatus status,
  List<String> warnings = const [],
  List<HudLintFinding> lint = const [],
}) => {
  'type': 'ui.rendered',
  'documentId': documentId,
  'status': status.name,
  'warnings': List<String>.unmodifiable(warnings),
  'lint': [for (final finding in lint) hudLintFindingToJson(finding)],
};

/// Builds the outbound `ui.template.result {name, version, status, lint[],
/// warnings[]}` envelope (contract revision 9). [status] is `saved`,
/// `deleted`, or `rejected`; [version] is null for a delete of every
/// version.
Map<String, dynamic> hudTemplateResultJson({
  required String name,
  required int? version,
  required String status,
  List<HudLintFinding> lint = const [],
  List<String> warnings = const [],
}) => {
  'type': 'ui.template.result',
  'name': name,
  'version': version,
  'status': status,
  'lint': [for (final finding in lint) hudLintFindingToJson(finding)],
  'warnings': List<String>.unmodifiable(warnings),
};

/// Builds the outbound `ui.preview.result {png, lint[], budget}` envelope.
/// [png] is the path to the rendered preview image; the preview never
/// touches the glasses (B6's `hud_preview` returns the path to the agent).
Map<String, dynamic> hudPreviewResultJson({
  required String png,
  List<HudLintFinding> lint = const [],
  Map<String, Object?>? budget,
}) => {
  'type': 'ui.preview.result',
  'png': png,
  'lint': [for (final finding in lint) hudLintFindingToJson(finding)],
  'budget': ?budget,
};

/// Builds the outbound `decision.response {decisionId, nonce, choiceId,
/// confirmed}` envelope (design system §6). It reuses the bounded FIFO and
/// `message.accepted`-style acknowledgement discipline of agent messages;
/// a negative or missing ack never claims delivery.
///
/// A multi-select answer (contract revision 10) also carries `choiceIds`,
/// the checked option ids in option order; its `choiceId` is empty and
/// `confirmed` is false.
Map<String, dynamic> decisionResponseJson({
  required String decisionId,
  required String nonce,
  required String choiceId,
  required bool confirmed,
  List<String>? choiceIds,
}) => {
  'type': 'decision.response',
  'decisionId': decisionId,
  'nonce': nonce,
  'choiceId': choiceId,
  'confirmed': confirmed,
  if (choiceIds != null) 'choiceIds': List<String>.unmodifiable(choiceIds),
};

/// Revision of the agent-facing HUD contract: the wire schema, component
/// catalog, and lint codes an agent may rely on. Bump it whenever any of
/// them changes; `ui.capabilities` advertises it and the C4 eval records it.
const int hudContractRevision = 13;

/// Every component `type` the wire parser accepts, in catalog order.
/// `test/glass/hud_capabilities_test.dart` keeps this in step with the
/// parser.
const List<String> hudWireComponentTypes = <String>[
  'text',
  'keyValue',
  'status',
  'progress',
  'list',
  'choice',
  'confirm',
  'icon',
  'divider',
  'header',
  'badge',
  'footer',
  'stat',
  'spark',
  'line',
  'bar',
  'gauge',
  'timeline',
  'daystrip',
  'image',
  'stack',
  'row',
  'tiles',
  'card',
  'table',
  'checklist',
  'data',
  'link',
];

/// Builds the outbound `ui.capabilities` envelope (Phase C0). The phone
/// sends it on every `connection.ready`, including after a resume, and
/// again whenever slice mode changes, so an agent can discover what the
/// HUD supports before it renders.
///
/// Every value is static: the contract revision, the component catalog,
/// document limits, and the device profile's display limits. It never
/// carries a device identifier, battery state, or user content.
Map<String, dynamic> hudCapabilitiesJson({
  required bool sliceMode,
  required GlassCapabilities capabilities,
  HudSpacesReport? spaces,
  HudPreferencesReport preferences = const HudPreferencesReport.none(),
  List<Map<String, Object>> templatesOwned = const <Map<String, Object>>[],
}) => {
  'type': 'ui.capabilities',
  'contractRevision': hudContractRevision,
  'sliceMode': sliceMode,
  'components': List<String>.unmodifiable(hudWireComponentTypes),
  'display': <String, Object>{
    'widthPx': 576,
    'heightPx': 288,
    'grayLevels': 16,
    'maxTextContainers': 8,
    'maxImageContainers': 4,
    'holdGestures': capabilities.holdGestures,
    'inPlaceTextUpdate': capabilities.inPlaceTextUpdate,
  },
  'limits': <String, int>{
    'maxTextBytes': HudDocument.maximumTextBytes,
    'maxBlocks': HudDocument.maximumBlocks,
    'maxOptions': HudDocument.maximumOptions,
    'maxListItems': HudDocument.maximumListItems,
    'maxLineSeries': HudDocument.maximumLineSeries,
    'maxBarEntries': HudDocument.maximumBarEntries,
    'maxGaugeThresholds': HudDocument.maximumGaugeThresholds,
    'maxTimelineEvents': HudDocument.maximumTimelineEvents,
    'maxDaystripBlocks': HudDocument.maximumDaystripBlocks,
    'maxFigureLabelCharacters': HudDocument.maximumFigureLabelCharacters,
    'maxLinkUrlBytes': HudDocument.maximumLinkUrlBytes,
    'maxMenuItems': HudDocument.maximumMenuItems,
    'maxMenuLabelCharacters': HudDocument.maximumMenuLabelCharacters,
    'maxContainerDepth': HudDocument.maximumContainerDepth,
    'maxImageBlocks': HudDocument.maximumImageBlocks,
    'maxImageAltCharacters': HudDocument.maximumImageAltCharacters,
    'maxImageBytes': hudImageMaxEncodedBytes,
    'maxImagePixels': hudImageMaxPixels,
    'maxImageSidePx': hudImageMaxSide,
  },
  'spaces': (spaces ?? const HudSpacesReport.unavailable()).toJson(),
  'preferences': preferences.toJson(),
  'templates': <String, Object>{
    'owned': templatesOwned,
    'maxPerEndpoint': 32,
    'maxBytes': 8192,
  },
};

/// What `ui.capabilities.preferences` tells one endpoint (contract revision
/// 9): only the current effect of the wearer's preferences, never the
/// settings themselves. [effect] is `none`, `restricted` (some spaces
/// hidden), `quietHours` (only decisions and interrupt alerts show), or
/// `muted` (only decisions show). [allowedSpaces] lists the spaces that can
/// show right now; decisions always can.
final class HudPreferencesReport {
  const HudPreferencesReport({
    required this.effect,
    required this.allowedSpaces,
  });

  const HudPreferencesReport.none()
    : effect = 'none',
      allowedSpaces = const <String>['interrupt', 'focus', 'glance'];

  final String effect;
  final List<String> allowedSpaces;

  Map<String, Object> toJson() => <String, Object>{
    'effect': effect,
    'allowedSpaces': List<String>.unmodifiable(allowedSpaces),
  };
}

/// What `ui.capabilities.spaces` tells one endpoint (contract revision 8).
///
/// Each space owner is `yours`, `other`, or `none`; an endpoint never learns
/// which other endpoint holds a space. [widgetsOwned] counts this endpoint's
/// own widgets only.
final class HudSpacesReport {
  const HudSpacesReport({
    required this.interrupt,
    required this.focus,
    required this.glance,
    required this.widgetsOwned,
    required this.widgetsMaxPerEndpoint,
    required this.widgetsMaxTotal,
    required this.widgetRefreshMinMs,
  });

  /// Reported while slice mode is off: nothing owns any space.
  const HudSpacesReport.unavailable()
    : interrupt = 'none',
      focus = 'none',
      glance = 'none',
      widgetsOwned = 0,
      widgetsMaxPerEndpoint = HudTokens.widgetsPerEndpointMax,
      widgetsMaxTotal = HudTokens.widgetsTotalMax,
      widgetRefreshMinMs = HudTokens.widgetRefreshMinMs;

  final String interrupt;
  final String focus;
  final String glance;
  final int widgetsOwned;
  final int widgetsMaxPerEndpoint;
  final int widgetsMaxTotal;
  final int widgetRefreshMinMs;

  Map<String, Object> toJson() => <String, Object>{
    'interrupt': <String, Object>{'owner': interrupt},
    'focus': <String, Object>{'owner': focus},
    'glance': <String, Object>{
      'owner': glance,
      'widgetsOwned': widgetsOwned,
      'maxWidgetsPerEndpoint': widgetsMaxPerEndpoint,
      'maxWidgetsTotal': widgetsMaxTotal,
      'widgetRefreshMinMs': widgetRefreshMinMs,
    },
  };
}

/// Builds the outbound `ui.event {documentId, kind, elementId?}` envelope
/// (contract revision 8): a wearer action that is not a decision, sent only
/// to the endpoint that owns [documentId]. [kind] is `open`, `page`,
/// `dismiss`, `widget_focus`, or `menu` (contract revision 12: the wearer
/// picked one of the document's `menuItems`, named by `elementId`). It
/// carries no content.
Map<String, dynamic> hudEventJson({
  required String documentId,
  required String kind,
  String? elementId,
}) => {
  'type': 'ui.event',
  'documentId': documentId,
  'kind': kind,
  'elementId': ?elementId,
};

// --- C4b compositions -------------------------------------------------------
//
// `table`, `checklist`, and data-first `data` are agent conveniences that
// expand into pinned blocks at parse time (PHASE_C_PLAN.md C4b). They carry
// the component id, so `ui.update` text patches and lint still address them.

/// Maximum table columns and rows, and checklist items.
const int hudTableMaximumColumns = 4;
const int hudTableMaximumRows = 20;
const int hudChecklistMaximumItems = 20;

/// Bars kept by a data-first ranking; the rest fold into "Other".
const int hudRankingMaximumBars = 6;

/// `table {columns, rows}`: one or two columns become a `keyValue` block
/// (a single column uses an empty value); three or four become paged text
/// rows with a header line. Never a grid.
HudBlock _expandTable(String id, Map<String, dynamic> props) {
  final columns = _parseStrings(props, 'columns');
  if (columns.isEmpty || columns.length > hudTableMaximumColumns) {
    throw HudWireException(
      HudWireErrorCode.invalidDocument,
      'Table "$id" needs 1 to $hudTableMaximumColumns columns; got '
      '${columns.length}.',
    );
  }
  final rawRows = props['rows'];
  if (rawRows is! List || rawRows.isEmpty) {
    throw HudWireException(
      HudWireErrorCode.malformed,
      'Table "$id" needs a non-empty "rows" list.',
    );
  }
  if (rawRows.length > hudTableMaximumRows) {
    throw HudWireException(
      HudWireErrorCode.invalidDocument,
      'Table "$id" has ${rawRows.length} rows; maximum is '
      '$hudTableMaximumRows. Page or split the table.',
    );
  }
  final rows = <List<String>>[];
  for (final (index, raw) in rawRows.indexed) {
    if (raw is! List || raw.length != columns.length) {
      throw HudWireException(
        HudWireErrorCode.malformed,
        'Table "$id" row $index must be a list of ${columns.length} '
        'cells.',
      );
    }
    rows.add([for (final cell in raw) _cellText(cell, id, index)]);
  }
  final elementId = HudElementId.parse(id);
  if (columns.length <= 2) {
    return HudKeyValueBlock(
      elementId: elementId,
      entries: [
        for (final row in rows)
          HudKeyValueEntry(
            label: row.first,
            value: row.length > 1 ? row[1] : '',
          ),
      ],
    );
  }
  return HudTextBlock(
    elementId: elementId,
    text: [
      columns.join(' · '),
      for (final row in rows) row.join(' · '),
    ].join('\n'),
  );
}

String _cellText(Object? cell, String id, int row) => switch (cell) {
  final String value => value,
  final num value => _formatNumber(value),
  final bool value => value ? 'yes' : 'no',
  null => '',
  _ => throw HudWireException(
    HudWireErrorCode.malformed,
    'Table "$id" row $row has a cell that is not text, a number, or a '
    'boolean.',
  ),
};

/// `checklist {items: [{id, label, done}], title?}`: display-only progress.
/// Renders a count line and one row per item, `●` done and `○` pending
/// (both verified firmware glyphs). It never collects input.
HudBlock _expandChecklist(String id, Map<String, dynamic> props) {
  final rawItems = props['items'];
  if (rawItems is! List || rawItems.isEmpty) {
    throw HudWireException(
      HudWireErrorCode.malformed,
      'Checklist "$id" needs a non-empty "items" list.',
    );
  }
  if (rawItems.length > hudChecklistMaximumItems) {
    throw HudWireException(
      HudWireErrorCode.invalidDocument,
      'Checklist "$id" has ${rawItems.length} items; maximum is '
      '$hudChecklistMaximumItems.',
    );
  }
  final lines = <String>[];
  var done = 0;
  for (final raw in rawItems) {
    if (raw is! Map<String, dynamic>) {
      throw HudWireException(
        HudWireErrorCode.malformed,
        'Checklist "$id" items must be objects.',
      );
    }
    _rejectUnknownKeys(raw, const {'id', 'label', 'done'});
    _requireString(raw, 'id');
    final label = _requireString(raw, 'label');
    final isDone = raw['done'] == true;
    if (isDone) {
      done += 1;
    }
    lines.add('${isDone ? '●' : '○'} $label');
  }
  final title = _optionalString(props, 'title');
  final summary = '$done of ${rawItems.length} done';
  return HudTextBlock(
    elementId: HudElementId.parse(id),
    text: [title == null ? summary : '$title · $summary', ...lines].join('\n'),
  );
}

/// `link {url, label?}` (contract revision 11): a one-row list whose row
/// opens [url] on the phone. Selecting it on the glasses posts a phone
/// notification; tapping that opens the browser. The row reads [label], or
/// "Open on phone". The row id is `open`, so `ui.event` reports
/// `{kind: open, elementId: open}` on the link's document.
HudBlock _expandLink(String id, Map<String, dynamic> props) {
  final url = _requireString(props, 'url');
  final label = _optionalString(props, 'label') ?? 'Open on phone';
  return HudListBlock(
    elementId: HudElementId.parse(id),
    items: <HudListItem>[
      HudListItem(itemId: HudElementId.parse('open'), text: label, url: url),
    ],
  );
}

/// Data-first `data`: the agent says what the data is and the phone picks
/// the figure (owner decision, PHASE_C_PLAN.md C4a). Exactly one shape:
///
/// - `lines: [{name, points}]` (≤3) → `line`
/// - `parts: [{label, value}]` (parts of a whole) → horizontal `bar` with
///   percentages, never a pie
/// - `ranking: [{label, value}]` → horizontal `bar`, largest first, at most
///   [hudRankingMaximumBars] with the rest folded into "Other"
/// - `series: [numbers]` → `spark`, or a `stat` with the series as its trend
///   when `value` is also given; fewer than 3 samples become a `stat`
/// - `value` alone → `stat`
///
/// `hint` (`stat`, `spark`, `line`, `bar`) is advisory; the phone overrides
/// a hint the data cannot support, which is what removes the wrong-chart
/// failure mode.
HudBlock _expandData(String id, Map<String, dynamic> props) {
  final elementId = HudElementId.parse(id);
  final label = _optionalString(props, 'label');
  final unit = _optionalString(props, 'unit');
  final delta = _optionalString(props, 'delta');
  final rawValue = props['value'];
  final value = switch (rawValue) {
    null => null,
    final String text => text,
    final num number => _formatNumber(number),
    _ => throw HudWireException(
      HudWireErrorCode.malformed,
      'Data "$id" value must be text or a number.',
    ),
  };
  final hint = _optionalString(props, 'hint');
  if (hint != null && !const {'stat', 'spark', 'line', 'bar'}.contains(hint)) {
    throw HudWireException(
      HudWireErrorCode.malformed,
      'Data "$id" hint must be stat, spark, line, or bar.',
    );
  }
  final shapes = [
    for (final key in const ['lines', 'parts', 'ranking', 'series'])
      if (props[key] != null) key,
  ];
  if (shapes.length > 1) {
    throw HudWireException(
      HudWireErrorCode.invalidDocument,
      'Data "$id" must carry one shape; got ${shapes.join(', ')}.',
    );
  }
  switch (shapes.isEmpty ? null : shapes.single) {
    case 'lines':
      return HudLineBlock(
        elementId: elementId,
        series: _parseEntryList(props, 'lines', _parseLineSeries),
        yLabel: label,
      );
    case 'parts':
      final parts = _parseEntryList(props, 'parts', _parseBarEntry);
      final total = parts.fold<double>(0, (sum, part) => sum + part.value);
      if (total <= 0) {
        throw HudWireException(
          HudWireErrorCode.invalidDocument,
          'Data "$id" parts must sum to more than zero.',
        );
      }
      return HudBarBlock(
        elementId: elementId,
        orientation: HudBarOrientation.horizontal,
        bars: [
          for (final part in parts)
            HudBarEntry(
              label: '${part.label} ${(part.value * 100 / total).round()}%',
              value: part.value * 100 / total,
            ),
        ],
      );
    case 'ranking':
      final ranked = _parseEntryList(props, 'ranking', _parseBarEntry)
        ..sort((a, b) => b.value.compareTo(a.value));
      final kept = ranked.take(hudRankingMaximumBars).toList();
      if (ranked.length > hudRankingMaximumBars) {
        final rest = ranked
            .skip(hudRankingMaximumBars)
            .fold<double>(0, (sum, entry) => sum + entry.value);
        kept[kept.length - 1] = HudBarEntry(
          label: 'Other',
          value: rest + kept.last.value,
        );
      }
      return HudBarBlock(
        elementId: elementId,
        orientation: HudBarOrientation.horizontal,
        bars: kept,
      );
    case 'series':
      final series = _parseDoubleList(props, 'series');
      if (series.length >= 3 &&
          hint != 'stat' &&
          (value == null || hint == 'spark')) {
        return HudSparkBlock(elementId: elementId, series: series, label: label);
      }
      final shown = value ?? (series.isEmpty ? null : _formatNumber(series.last));
      if (shown == null) {
        throw HudWireException(
          HudWireErrorCode.invalidDocument,
          'Data "$id" needs a value or a non-empty series.',
        );
      }
      return HudStatBlock(
        elementId: elementId,
        value: shown,
        unit: unit,
        label: label,
        delta: delta,
        trend: series.length >= 3 ? series : const [],
      );
    default:
      if (value == null) {
        throw HudWireException(
          HudWireErrorCode.invalidDocument,
          'Data "$id" needs a value, series, parts, ranking, or lines.',
        );
      }
      return HudStatBlock(
        elementId: elementId,
        value: value,
        unit: unit,
        label: label,
        delta: delta,
      );
  }
}

List<String> _parseStrings(Map<String, dynamic> props, String key) {
  final raw = props[key];
  if (raw is! List || raw.any((value) => value is! String)) {
    throw HudWireException(
      HudWireErrorCode.malformed,
      'Missing or non-string-list "$key".',
    );
  }
  return raw.cast<String>();
}

String _formatNumber(num value) {
  if (value is int || value == value.roundToDouble()) {
    return value.toInt().toString();
  }
  final text = value.toStringAsFixed(2);
  return text.replaceFirst(RegExp(r'\.?0+$'), '');
}
