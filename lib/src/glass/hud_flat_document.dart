/// Flat adjacency-list form of a HUD document and its converter to and from
/// the pinned nested wire tree.
///
/// Strict tool-use grammars reject recursive schemas and `oneOf`, so the
/// agent-facing tool schema is flat: `{documentId, root: [ids], components:
/// [{id, type, props?, children?: [ids], bind?}]}`. The phone wire stays the
/// nested tree. This converter does not validate props; the wire parser does
/// that after conversion.
///
/// Pure Dart, no Flutter imports. Error messages carry ids and counts only.
library;

import 'hud_document.dart' show HudDocument;

/// Machine-readable reason a flat document could not be converted.
enum HudFlatErrorCode {
  malformed,
  duplicateId,
  unknownChild,
  childrenOnLeaf,
  multipleParents,
  cycle,
  orphan,
  depthExceeded,
}

/// Thrown by the flat/wire converters.
class HudFlatDocumentException implements Exception {
  const HudFlatDocumentException(this.code, this.message, [this.path = '']);

  final HudFlatErrorCode code;
  final String message;

  /// Location of the fault, such as `components[2]` or `root[0]`.
  final String path;

  @override
  String toString() =>
      'HudFlatDocumentException(${code.name}, $message'
      '${path.isEmpty ? '' : ' at $path'})';
}

/// Component types whose children live in `props.children`.
const Set<String> hudFlatContainerTypes = {'stack', 'row', 'tiles', 'card'};

const Set<String> _envelopeKeys = {
  'documentId',
  'revision',
  'title',
  'priority',
  'space',
  'ttl',
  'nonce',
  'decisionId',
  'dataModel',
  'menuItems',
  'wake',
  'root',
  'components',
};

/// Tool-form keys that never reach the wire document.
const Set<String> _toolOnlyKeys = {'root', 'components', 'decisionId'};

/// Applies the `hud_decide` decision defaults to a flat document and
/// returns the result (the input is not modified).
///
/// Models reliably name a decision and give it a lifetime, but they rarely
/// invent replay nonces, so the tool form keeps that burden off them:
///
/// - A top-level `decisionId` fills every `choice`/`confirm` without one.
///   With several decisions, each gets `<decisionId>-<componentId>`.
/// - A missing component `nonce` becomes `<documentId>-r<revision>`.
///   Revisions only increase, so the bridge still rejects a replay.
/// - A top-level `ttl` already applies to decision blocks through the
///   document TTL fallback, so it is left in place.
Map<String, dynamic> hudFlatApplyDecisionDefaults(Map<String, dynamic> flat) {
  final components = flat['components'];
  if (components is! List) {
    return flat;
  }
  final decisions = [
    for (final raw in components)
      if (raw is Map<String, dynamic> &&
          (raw['type'] == 'choice' || raw['type'] == 'confirm'))
        raw,
  ];
  if (decisions.isEmpty) {
    return flat;
  }
  final topDecisionId = flat['decisionId'];
  final documentId = flat['documentId'];
  final revision = flat['revision'] is int ? flat['revision'] as int : 1;
  return <String, dynamic>{
    ...flat,
    'components': [
      for (final raw in components)
        if (raw is Map<String, dynamic> && decisions.contains(raw))
          <String, dynamic>{
            ...raw,
            'props': <String, dynamic>{
              ...?(raw['props'] as Map<String, dynamic>?),
              if ((raw['props'] as Map?)?['decisionId'] == null &&
                  topDecisionId is String &&
                  topDecisionId.isNotEmpty)
                'decisionId': decisions.length == 1
                    ? topDecisionId
                    : '$topDecisionId-${raw['id']}',
              if ((raw['props'] as Map?)?['nonce'] == null &&
                  documentId is String &&
                  documentId.isNotEmpty)
                'nonce': '$documentId-r$revision',
            },
          }
        else
          raw,
    ],
  };
}
const Set<String> _flatComponentKeys = {
  'id',
  'type',
  'props',
  'children',
  'bind',
};

Never _fail(HudFlatErrorCode code, String message, [String path = '']) =>
    throw HudFlatDocumentException(code, message, path);

/// Converts the flat form into the wire `doc` map (nested `blocks`).
Map<String, dynamic> hudFlatToWireDocument(Map<String, dynamic> input) {
  final flat = hudFlatApplyDecisionDefaults(input);
  for (final key in flat.keys) {
    if (!_envelopeKeys.contains(key)) {
      _fail(HudFlatErrorCode.malformed, 'Unknown document key "$key".');
    }
  }
  final root = flat['root'];
  final components = flat['components'];
  if (root is! List || components is! List) {
    _fail(HudFlatErrorCode.malformed, 'Need "root" and "components" lists.');
  }
  final byId = <String, Map<String, dynamic>>{};
  for (var i = 0; i < components.length; i++) {
    final path = 'components[$i]';
    final raw = components[i];
    if (raw is! Map<String, dynamic>) {
      _fail(HudFlatErrorCode.malformed, 'Component is not an object.', path);
    }
    for (final key in raw.keys) {
      if (!_flatComponentKeys.contains(key)) {
        _fail(
          HudFlatErrorCode.malformed,
          'Unknown component key "$key".',
          path,
        );
      }
    }
    final id = raw['id'];
    final type = raw['type'];
    if (id is! String || id.isEmpty || type is! String) {
      _fail(HudFlatErrorCode.malformed, 'Need string "id" and "type".', path);
    }
    final props = raw['props'];
    if (props != null && props is! Map<String, dynamic>) {
      _fail(
        HudFlatErrorCode.malformed,
        'Component "$id" props not an object.',
        path,
      );
    }
    final children = raw['children'];
    if (children != null) {
      if (children is! List || children.any((c) => c is! String)) {
        _fail(
          HudFlatErrorCode.malformed,
          'Component "$id" children invalid.',
          path,
        );
      }
      if (!hudFlatContainerTypes.contains(type)) {
        _fail(
          HudFlatErrorCode.childrenOnLeaf,
          'Component "$id" of type "$type" cannot have children.',
          path,
        );
      }
      if (props != null && (props as Map).containsKey('children')) {
        _fail(
          HudFlatErrorCode.malformed,
          'Component "$id" has both children and props.children.',
          path,
        );
      }
    }
    if (byId.containsKey(id)) {
      _fail(
        HudFlatErrorCode.duplicateId,
        'Duplicate component id "$id".',
        path,
      );
    }
    byId[id] = raw;
  }

  final parents = <String, String>{};
  void claim(String child, String parent, String path) {
    if (!byId.containsKey(child)) {
      _fail(
        HudFlatErrorCode.unknownChild,
        'Unknown child id "$child" under "$parent".',
        path,
      );
    }
    final existing = parents[child];
    if (existing != null) {
      _fail(
        HudFlatErrorCode.multipleParents,
        'Component "$child" has parents "$existing" and "$parent".',
        path,
      );
    }
    parents[child] = parent;
  }

  const rootParent = '(root)';
  for (var i = 0; i < root.length; i++) {
    final id = root[i];
    if (id is! String) {
      _fail(HudFlatErrorCode.malformed, 'Root entry is not an id.', 'root[$i]');
    }
    claim(id, rootParent, 'root[$i]');
  }
  for (final entry in byId.entries) {
    final children = entry.value['children'] as List?;
    if (children == null) continue;
    for (var i = 0; i < children.length; i++) {
      claim(
        children[i] as String,
        entry.key,
        'components[${entry.key}].children[$i]',
      );
    }
  }

  final emitted = <String>{};
  Map<String, dynamic> build(String id, int depth, Set<String> stack) {
    if (!stack.add(id)) {
      _fail(HudFlatErrorCode.cycle, 'Cycle through component "$id".');
    }
    final raw = byId[id]!;
    final type = raw['type'] as String;
    final out = <String, dynamic>{'id': id, 'type': type};
    final props = raw['props'] as Map<String, dynamic>?;
    final children = raw['children'] as List?;
    final isContainer = hudFlatContainerTypes.contains(type);
    if (isContainer && depth >= HudDocument.maximumContainerDepth) {
      _fail(
        HudFlatErrorCode.depthExceeded,
        'Container "$id" is deeper than ${HudDocument.maximumContainerDepth}.',
      );
    }
    if (isContainer) {
      out['props'] = <String, dynamic>{
        ...?props,
        'children': [
          for (final c in children ?? const <Object?>[])
            build(c as String, depth + 1, stack),
        ],
      };
    } else if (props != null) {
      out['props'] = Map<String, dynamic>.of(props);
    }
    if (raw.containsKey('bind')) out['bind'] = raw['bind'];
    stack.remove(id);
    emitted.add(id);
    return out;
  }

  final blocks = [for (final id in root) build(id as String, 0, <String>{})];
  if (emitted.length != byId.length) {
    // Unreached components are either orphans or an isolated cycle.
    final missing = byId.keys.where((k) => !emitted.contains(k)).toList();
    final cyclic = missing.any((id) {
      var cur = id;
      final seen = <String>{};
      while (parents.containsKey(cur) && parents[cur] != rootParent) {
        if (!seen.add(cur)) return true;
        cur = parents[cur]!;
      }
      return false;
    });
    if (cyclic) {
      _fail(
        HudFlatErrorCode.cycle,
        'Cycle among ${missing.length} unreachable components.',
      );
    }
    _fail(
      HudFlatErrorCode.orphan,
      '${missing.length} component(s) not reachable from root, first "${missing.first}".',
    );
  }
  return <String, dynamic>{
    for (final e in flat.entries)
      if (!_toolOnlyKeys.contains(e.key)) e.key: e.value,
    'blocks': blocks,
  };
}

/// Inverse of [hudFlatToWireDocument]: flattens nested wire `blocks`.
Map<String, dynamic> hudWireToFlatDocument(Map<String, dynamic> doc) {
  final blocks = doc['blocks'];
  if (blocks is! List) {
    _fail(HudFlatErrorCode.malformed, 'Missing or non-list "blocks".');
  }
  final components = <Map<String, dynamic>>[];
  final seen = <String>{};
  String walk(Object? raw) {
    if (raw is! Map<String, dynamic>) {
      _fail(HudFlatErrorCode.malformed, 'Component is not an object.');
    }
    final id = raw['id'];
    final type = raw['type'];
    if (id is! String || type is! String) {
      _fail(HudFlatErrorCode.malformed, 'Need string "id" and "type".');
    }
    if (!seen.add(id)) {
      _fail(HudFlatErrorCode.duplicateId, 'Duplicate component id "$id".');
    }
    final index = components.length;
    final flat = <String, dynamic>{'id': id, 'type': type};
    components.add(flat);
    final props = raw['props'];
    if (props != null && props is! Map<String, dynamic>) {
      _fail(HudFlatErrorCode.malformed, 'Component "$id" props not an object.');
    }
    if (hudFlatContainerTypes.contains(type)) {
      final rest = Map<String, dynamic>.of(
        (props as Map<String, dynamic>?) ?? {},
      );
      final children = rest.remove('children');
      if (children is! List) {
        _fail(
          HudFlatErrorCode.malformed,
          'Container "$id" needs children list.',
        );
      }
      if (rest.isNotEmpty) flat['props'] = rest;
      flat['children'] = [for (final c in children) walk(c)];
    } else if (props != null) {
      flat['props'] = Map<String, dynamic>.of(props as Map<String, dynamic>);
    }
    if (raw.containsKey('bind')) flat['bind'] = raw['bind'];
    components[index] = flat;
    return id;
  }

  final root = [for (final b in blocks) walk(b)];
  return <String, dynamic>{
    for (final e in doc.entries)
      if (e.key != 'blocks') e.key: e.value,
    'root': root,
    'components': components,
  };
}
