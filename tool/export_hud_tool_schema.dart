/// Writes the agent-facing HUD tool schema (flat adjacency-list form).
///
/// Usage: `dart run tool/export_hud_tool_schema.dart [output-path]`
/// Default output: `docs/glass-driver/agent/hud_tools.schema.json`.
///
/// The schema is deliberately flat (no `$ref`, recursion, `oneOf`) so strict
/// tool-use grammars accept it. The phone validator remains the source of
/// truth; `props` is intentionally loose here. Convert a flat call into the
/// wire document with `hudFlatToWireDocument`.
library;

import 'dart:convert';
import 'dart:io';

import 'package:even_g2_r1_poc/src/glass/hud_wire.dart';

const String defaultHudToolSchemaPath =
    'docs/glass-driver/agent/hud_tools.schema.json';

const Set<String> _decisionOnlyTypes = {'choice', 'confirm'};

Map<String, Object?> _componentSchema(List<String> types) => {
  'type': 'object',
  'additionalProperties': false,
  'required': ['id', 'type'],
  'properties': {
    'id': {'type': 'string'},
    'type': {'type': 'string', 'enum': types},
    'props': {'type': 'object'},
    'children': {
      'type': 'array',
      'items': {'type': 'string'},
    },
    'bind': {'type': 'string'},
  },
};

Map<String, Object?> _inputSchema(List<String> types, {required bool full}) => {
  'type': 'object',
  'additionalProperties': false,
  'required': ['documentId', 'root', 'components'],
  'properties': {
    'documentId': {'type': 'string'},
    if (full) 'revision': {'type': 'integer', 'minimum': 0},
    'title': {'type': 'string'},
    if (full)
      'priority': {
        'type': 'string',
        'enum': ['p0', 'p1', 'p2', 'p3'],
      },
    if (full) 'ttl': {'type': 'integer', 'minimum': 0},
    if (full) 'dataModel': {'type': 'object'},
    'root': {
      'type': 'array',
      'items': {'type': 'string'},
    },
    'components': {'type': 'array', 'items': _componentSchema(types)},
  },
};

/// The three tool definitions, in fixed order.
List<Map<String, Object?>> buildHudToolSchemas() {
  final all = List<String>.of(hudWireComponentTypes);
  final render = all.where((t) => !_decisionOnlyTypes.contains(t)).toList();
  Map<String, Object?> tool(
    String name,
    String description,
    List<String> types, {
    required bool full,
  }) => {
    'name': name,
    'description':
        '$description See docs/glass-driver/AGENT_HUD_GUIDE.md; '
        'contractRevision $hudContractRevision.',
    'input_schema': _inputSchema(types, full: full),
    'x-contract-revision': hudContractRevision,
  };
  return [
    tool(
      'hud_render',
      'Render a full HUD document (flat components; children are id '
          'references). choice and confirm are not allowed here; use '
          'hud_decide. Live-value patches (ui.update) are a separate later '
          'tool.',
      render,
      full: true,
    ),
    tool(
      'hud_decide',
      'Ask the wearer for a decision. Like hud_render but components may '
          'include choice and confirm, the only components that collect a '
          'decision.',
      all,
      full: true,
    ),
    tool(
      'hud_preview',
      'Preview a document without displaying it and return lint results. '
          'Accepts the same flat components, including choice and confirm.',
      all,
      full: false,
    ),
  ];
}

Object? _sorted(Object? v) {
  if (v is Map) {
    final keys = v.keys.cast<String>().toList()..sort();
    return {for (final k in keys) k: _sorted(v[k])};
  }
  if (v is List) return [for (final e in v) _sorted(e)];
  return v;
}

/// Deterministic JSON text: sorted keys, 2-space indent, trailing newline.
/// List order is preserved (enums and `required` are already ordered).
String renderHudToolSchemaJson() =>
    '${const JsonEncoder.withIndent('  ').convert(_sorted(buildHudToolSchemas()))}\n';

void main(List<String> args) =>
    exportHudToolSchemaTo(args.isEmpty ? defaultHudToolSchemaPath : args.first);

/// Writes the schema to [path], creating parent directories.
void exportHudToolSchemaTo(String path) {
  final file = File(path);
  file.parent.createSync(recursive: true);
  file.writeAsStringSync(renderHudToolSchemaJson());
  stdout.writeln('Wrote $path');
}
