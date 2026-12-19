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
      'Show information on the wearer\'s glasses: a 576x288 monochrome '
          'glance display. Send data and a component type; the phone '
          'renders it. Components are flat: list each once in components, '
          'put top-level ids in root, and give containers children ids. '
          'Pick with this ladder and stop at the first match: approve or '
          'choose -> use hud_decide, never this tool; one number -> data '
          'with value; a trend -> data with series; ranking -> data with '
          'ranking; parts of a whole -> data with parts (no pie charts); '
          'label/value pairs -> keyValue; rows of 3-4 short fields -> '
          'table; plan progress -> checklist; state -> status; otherwise '
          'text. Rules: one glance (about eight short lines), at most one '
          'focus element, each status once, no decorative containers, no '
          'chart for a single value. Change live values with ui.update '
          'patches on bound text, not by resending; every render needs a '
          'larger revision. Read the ui.rendered reply and apply each lint '
          'fix.',
      render,
      full: true,
    ),
    tool(
      'hud_decide',
      'Ask the wearer to approve (confirm) or pick one option (choice). '
          'This is the only way to collect a decision. Set decisionId, a '
          'fresh nonce, and a ttl; the answer returns as decision.response. '
          'No answer after the ttl means not answered. Use risk high for '
          'anything destructive or costly. A vote is a choice. Up to 4 '
          'options show inline, 5-8 page; split larger decisions. Never '
          'style or embed a decision inside a layout.',
      all,
      full: true,
    ),
    tool(
      'hud_preview',
      'Render a document to a PNG and lint findings without touching the '
          'glasses. Accepts the same flat components, including choice and '
          'confirm. Use it for custom layouts, at most once per screen; '
          'lint alone catches most problems.',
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
