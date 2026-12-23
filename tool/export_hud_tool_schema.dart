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

Map<String, Object?> _inputSchema(
  List<String> types, {
  required bool full,
  bool decide = false,
}) => {
  'type': 'object',
  'additionalProperties': false,
  'required': [
    'documentId',
    if (decide) 'decisionId',
    if (decide) 'ttl',
    'root',
    'components',
  ],
  'properties': {
    'documentId': {'type': 'string'},
    if (decide) 'decisionId': {'type': 'string'},
    if (full) 'revision': {'type': 'integer', 'minimum': 0},
    if (full) 'title': {'type': 'string'},
    if (full)
      'priority': {
        'type': 'string',
        'enum': ['p0', 'p1', 'p2', 'p3'],
      },
    if (full)
      'space': {
        'type': 'string',
        'enum': ['interrupt', 'focus', 'glance'],
      },
    if (full) 'ttl': {'type': 'integer', 'minimum': 0},
    if (full) 'dataModel': {'type': 'object'},
    if (full)
      'wake': {
        'type': 'boolean',
        'description':
            'Light a sleeping display for a focus document the wearer is '
            'waiting for, such as the answer to what they just asked. Quiet '
            'hours still apply.',
      },
      'menuItems': {
        'type': 'array',
        'maxItems': 3,
        'description': 'Options the wearer reaches by holding on this '
            'surface (the footer then says "hold more"). Picking one sends '
            'ui.event kind menu with the item id. med asks the wearer to '
            'confirm first; there is no high risk.',
        'items': {
          'type': 'object',
          'required': ['id', 'label'],
          'additionalProperties': false,
          'properties': {
            'id': {'type': 'string'},
            'label': {'type': 'string', 'maxLength': 24},
            'risk': {
              'type': 'string',
              'enum': ['low', 'med'],
            },
          },
        },
      },
    'root': {
      'type': 'array',
      'items': {'type': 'string'},
    },
    'components': {'type': 'array', 'items': _componentSchema(types)},
  },
};

/// `hud_update` input: in-place patches over a rendered document
/// (`ui.update`). Each patch is either `{id, text}` (replace the text of a
/// text component) or `{bind, value}` (set a data-model path).
const Map<String, Object?> _updateSchema = {
  'type': 'object',
  'additionalProperties': false,
  'required': ['documentId', 'revision', 'patches'],
  'properties': {
    'documentId': {'type': 'string'},
    'revision': {'type': 'integer', 'minimum': 0},
    'patches': {
      'type': 'array',
      'items': {
        'type': 'object',
        'additionalProperties': false,
        'properties': {
          'id': {'type': 'string'},
          'text': {'type': 'string'},
          'bind': {'type': 'string'},
          'value': {
            'type': ['string', 'number', 'boolean', 'null'],
          },
        },
      },
    },
  },
};

/// `hud_template_save` input: a named, versioned composition with `${param}`
/// slots, saved once and rendered many times with `hud_render_template`.
/// `params` stays loose here; the phone validates the JSON Schema subset.
Map<String, Object?> _templateSaveSchema(List<String> types) => {
  'type': 'object',
  'additionalProperties': false,
  'required': ['name', 'version', 'params', 'root', 'components'],
  'properties': {
    'name': {'type': 'string'},
    'version': {'type': 'integer', 'minimum': 1},
    'params': {'type': 'object'},
    'title': {'type': 'string'},
    'priority': {
      'type': 'string',
      'enum': ['p0', 'p1', 'p2', 'p3'],
    },
    'space': {
      'type': 'string',
      'enum': ['interrupt', 'focus', 'glance'],
    },
    'ttl': {'type': 'integer', 'minimum': 0},
    'root': {
      'type': 'array',
      'items': {'type': 'string'},
    },
    'components': {'type': 'array', 'items': _componentSchema(types)},
  },
};

const Map<String, Object?> _templateDeleteSchema = {
  'type': 'object',
  'additionalProperties': false,
  'required': ['name'],
  'properties': {
    'name': {'type': 'string'},
    'version': {'type': 'integer', 'minimum': 1},
  },
};

const Map<String, Object?> _renderTemplateSchema = {
  'type': 'object',
  'additionalProperties': false,
  'required': ['documentId', 'revision', 'template', 'data'],
  'properties': {
    'documentId': {'type': 'string'},
    'revision': {'type': 'integer', 'minimum': 0},
    'template': {'type': 'string'},
    'version': {'type': 'integer', 'minimum': 1},
    'data': {'type': 'object'},
    'title': {'type': 'string'},
    'priority': {
      'type': 'string',
      'enum': ['p0', 'p1', 'p2', 'p3'],
    },
    'space': {
      'type': 'string',
      'enum': ['interrupt', 'focus', 'glance'],
    },
    'ttl': {'type': 'integer', 'minimum': 0},
  },
};

/// The seven tool definitions, in fixed order.
List<Map<String, Object?>> buildHudToolSchemas() {
  final all = List<String>.of(hudWireComponentTypes);
  final render = all.where((t) => !_decisionOnlyTypes.contains(t)).toList();
  Map<String, Object?> tool(
    String name,
    String description,
    List<String> types, {
    required bool full,
    bool decide = false,
  }) => {
    'name': name,
    'description':
        '$description See docs/glass-driver/AGENT_HUD_GUIDE.md; '
        'contractRevision $hudContractRevision.',
    'input_schema': _inputSchema(types, full: full, decide: decide),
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
          'choose -> use hud_decide, never this tool; a saved template fits -> '
          'hud_render_template; one number -> data '
          'with value; a trend -> data with series; ranking -> data with '
          'ranking; parts of a whole -> data with parts (no pie charts); '
          'label/value pairs -> keyValue; rows of 3-4 short fields -> '
          'table; plan progress -> checklist; state -> status; a value against '
          'a range -> gauge; events on a time axis -> timeline; calendar '
          'blocks -> daystrip; a web page or other link -> link (url, an '
          'https or http address, and label; the wearer selects it and the '
          'phone offers to open it, never paste a url as text); a picture the '
          'wearer must see (never data) -> image with props src (a '
          'data:image/png or data:image/jpeg base64 URI, at most 256 KiB '
          'and 4,000,000 pixels, no URLs), alt (required), fit (contain or '
          'cover); otherwise text. Rules: one glance (about eight short '
          'lines), at most one '
          'focus element, each status once, no decorative containers, no '
          'chart for a single value. Every render needs a larger revision; '
          'change a ticking value with hud_update instead of re-rendering. '
          'space says where it lives: focus (default) is the surface the '
          'wearer is working in; interrupt is for an urgent alert that '
          'must break in (decisions always interrupt); glance makes a '
          'home-screen widget (about two short lines, at most 3 components, shown only on '
          'the home screen, refreshed at most every 8 seconds, ids must not '
          'start with seed-). '
          'Read the ui.rendered reply and apply each lint fix.',
      render,
      full: true,
    ),
    tool(
      'hud_decide',
      'Ask the wearer to approve (confirm) or pick one option (choice). '
          'This is the only way to collect a decision. Always set the '
          'top-level decisionId (your name for this question) and ttl '
          '(seconds you will wait); the phone adds the replay nonce. The '
          'answer returns as decision.response with that decisionId. '
          'No answer after the ttl means not answered. Use risk high for '
          'anything destructive or costly. A vote is a choice. Up to 4 '
          'options show inline, 5-8 page; split larger decisions. For several '
          'answers set multiple true on a choice (minSelected, maxSelected, '
          'checkedOptionIds optional): tap toggles, a final Done row '
          'submits, and decision.response carries choiceIds (choiceId is '
          'empty); a confirm is never multiple. Never '
          'style or embed a decision inside a layout.',
      all,
      full: true,
      decide: true,
    ),
    {
      'name': 'hud_update',
      'description':
          'Change values on a document already rendered, without a page '
          'rebuild. Send the same documentId with a larger revision and '
          'patches: {id, text} replaces the text of a text component '
          '(including a table with 3-4 columns or a checklist); {bind, '
          'value} sets a data-model path that bound text components show. '
          'Use it for ticking numbers: render the number as a text component '
          'with a bind, then patch the bind; a stat value may bind the same '
          'way and repaints only its own figure. Other component types '
          'cannot be '
          'patched yet; re-render them with hud_render and a larger revision. '
          'See docs/glass-driver/AGENT_HUD_GUIDE.md; '
          'contractRevision $hudContractRevision.',
      'input_schema': _updateSchema,
      'x-contract-revision': hudContractRevision,
    },
    tool(
      'hud_preview',
      'Render a document to a PNG of what the glasses would show, with lint '
          'findings, without touching the glasses. Accepts the same flat '
          'components, including choice and confirm. Use it for custom '
          'layouts, at most once per screen; lint alone catches most '
          'problems.',
      all,
      full: false,
    ),
    {
      'name': 'hud_template_save',
      'description':
          'Save a reusable layout once and render it many times with '
          'hud_render_template. Use it when you will show the same '
          'composition again with new data (a gauge, a status card, a '
          'widget). Give a lower-case name (letters, digits, hyphens), a '
          'version (whole number), params (a JSON Schema object with '
          'properties of type string, number, integer, boolean, or an array '
          'of those, plus required; an optional parameter needs a '
          'default), and the same flat components as hud_render with '
          '\${param} slots inside prop values. A value that is exactly one '
          'slot keeps its type, so "value": "\${n}" takes a number; an '
          'array parameter must fill a whole value, such as a spark '
          'series. No choice or confirm: decisions always use hud_decide. '
          'It must pass lint to be saved; read the ui.template.result '
          'reply. At most 32 templates and 8 KB each per endpoint. A '
          'template belongs to you alone. See '
          'docs/glass-driver/AGENT_HUD_GUIDE.md; '
          'contractRevision $hudContractRevision.',
      'input_schema': _templateSaveSchema(render),
      'x-contract-revision': hudContractRevision,
    },
    {
      'name': 'hud_template_delete',
      'description':
          'Delete one of your saved templates by name, one version or '
          '(without version) every version. See '
          'docs/glass-driver/AGENT_HUD_GUIDE.md; '
          'contractRevision $hudContractRevision.',
      'input_schema': _templateDeleteSchema,
      'x-contract-revision': hudContractRevision,
    },
    {
      'name': 'hud_render_template',
      'description':
          'Show one of your saved templates with new data. Cheaper than '
          'hud_render and always consistent: use it whenever a saved '
          'template fits. data holds the template params. Every render '
          'needs a larger revision for its documentId, and a tick of a '
          'value still goes through hud_update. A disabled or unknown '
          'template comes back rejected by name. See '
          'docs/glass-driver/AGENT_HUD_GUIDE.md; '
          'contractRevision $hudContractRevision.',
      'input_schema': _renderTemplateSchema,
      'x-contract-revision': hudContractRevision,
    },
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
