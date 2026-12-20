/// Agent-authored templates (Phase D3, shell contract §3, contract
/// revision 9): a named, versioned, parameterized composition an endpoint
/// saves once and renders many times with new data.
///
/// A template is `{name, version, params, body}`. `params` is a small
/// JSON Schema subset (object with `properties` of string, number, integer,
/// boolean, or arrays of those, plus `required`). `body` is the document
/// body (nested `blocks`, or the flat `root`/`components` form) with
/// `${param}` slots inside component prop values.
///
/// Rules this file owns:
///
/// - Structure is checked when a template is built ([HudTemplate.build]):
///   names, version, the params schema, slot grammar, size, and that no
///   decision component hides inside a template. Wire parsing and lint are
///   a separate step ([HudTemplate.check]) because lint is a function of the
///   contract revision: a template that stops linting after a revision
///   change is disabled, never lost.
/// - Substitution runs on parsed JSON values only, in one pass. A prop value
///   that is exactly one slot keeps the parameter's type (a number stays a
///   number, an array stays an array); a slot inside longer text becomes
///   that value as text. Data is never substituted twice.
/// - Ownership: [HudTemplateRegistry] keys every template by the endpoint's
///   stable configured id and the `name@version`. Another endpoint can never
///   read, render, replace, or delete it. Sharing is promotion only (D5).
/// - Nothing renders from a restored template: the registry only stores; a
///   live session must send `ui.render` with the template form.
///
/// Pure Dart, no Flutter imports. Error messages carry names and counts,
/// never data values or body text.
library;

import 'dart:convert';

import 'hud_document.dart';
import 'hud_flat_document.dart';
import 'hud_lint.dart';
import 'hud_wire.dart';

/// Templates one endpoint may own.
const int hudTemplatesPerEndpointMax = 32;

/// UTF-8 bytes of a template's `params` plus `body` JSON.
const int hudTemplateMaxBytes = 8192;

/// Parameters per template and the longest array a parameter may carry.
const int hudTemplateMaxParams = 12;
const int hudTemplateMaxArrayItems = 20;

final RegExp _nameGrammar = RegExp(r'^[a-z][a-z0-9-]{0,31}$');
final RegExp _paramGrammar = RegExp(r'^[a-z][A-Za-z0-9_]{0,23}$');
final RegExp _slotGrammar = RegExp(r'\$\{([^}]*)\}');

/// True when [name] is a valid template name: lower-case, starts with a
/// letter, at most 32 characters of letters, digits and hyphens. The grammar
/// is also what makes a name safe inside a file name (candidate export).
bool isValidHudTemplateName(String name) => _nameGrammar.hasMatch(name);

/// A template that is structurally invalid or whose data does not fit its
/// params. [code] is machine readable; [message] carries no data values.
final class HudTemplateException implements Exception {
  const HudTemplateException(this.code, this.message);

  /// `name`, `version`, `params`, `body`, `slot`, `size`, `decision`,
  /// `data`, `limit`, `invalid`, or `lint`.
  final String code;
  final String message;

  @override
  String toString() => 'HudTemplateException($code): $message';
}

enum HudTemplateParamType { string, number, integer, boolean, array }

/// One declared parameter.
final class HudTemplateParam {
  const HudTemplateParam({
    required this.name,
    required this.type,
    required this.required,
    this.itemType,
    this.enumValues,
    this.minimum,
    this.maximum,
    this.maxLength,
    this.maxItems,
    this.defaultValue,
  });

  final String name;
  final HudTemplateParamType type;

  /// Element type of an array parameter (never `array`).
  final HudTemplateParamType? itemType;
  final bool required;
  final List<Object>? enumValues;
  final num? minimum;
  final num? maximum;
  final int? maxLength;
  final int? maxItems;
  final Object? defaultValue;

  bool get hasDefault => defaultValue != null;

  /// Validates one data [value] for this parameter; returns it normalized.
  Object validate(Object? value) {
    Object scalar(Object? v, HudTemplateParamType type) {
      switch (type) {
        case HudTemplateParamType.string:
          if (v is! String) {
            throw HudTemplateException('data', 'Parameter "$name" needs text.');
          }
          final limit = maxLength;
          if (limit != null && v.length > limit) {
            throw HudTemplateException(
              'data',
              'Parameter "$name" is longer than $limit characters.',
            );
          }
        case HudTemplateParamType.number:
          if (v is! num || !v.isFinite) {
            throw HudTemplateException(
              'data',
              'Parameter "$name" needs a number.',
            );
          }
          _checkRange(v);
        case HudTemplateParamType.integer:
          if (v is double && v == v.roundToDouble() && v.isFinite) {
            v = v.toInt();
          }
          if (v is! int) {
            throw HudTemplateException(
              'data',
              'Parameter "$name" needs an integer.',
            );
          }
          _checkRange(v);
        case HudTemplateParamType.boolean:
          if (v is! bool) {
            throw HudTemplateException(
              'data',
              'Parameter "$name" needs true or false.',
            );
          }
        case HudTemplateParamType.array:
          throw HudTemplateException(
            'data',
            'Parameter "$name" cannot nest arrays.',
          );
      }
      final allowed = enumValues;
      if (allowed != null && type != HudTemplateParamType.array) {
        if (!allowed.contains(v)) {
          throw HudTemplateException(
            'data',
            'Parameter "$name" is not one of its allowed values.',
          );
        }
      }
      return v as Object;
    }

    if (type != HudTemplateParamType.array) {
      return scalar(value, type);
    }
    if (value is! List) {
      throw HudTemplateException('data', 'Parameter "$name" needs a list.');
    }
    final cap = maxItems ?? hudTemplateMaxArrayItems;
    if (value.length > cap) {
      throw HudTemplateException(
        'data',
        'Parameter "$name" has more than $cap items.',
      );
    }
    return <Object>[for (final item in value) scalar(item, itemType!)];
  }

  void _checkRange(num v) {
    if ((minimum != null && v < minimum!) ||
        (maximum != null && v > maximum!)) {
      throw HudTemplateException(
        'data',
        'Parameter "$name" is outside its allowed range.',
      );
    }
  }

  /// A representative value used to lint a template at save time.
  Object sample() {
    if (defaultValue != null) {
      return defaultValue!;
    }
    Object one(HudTemplateParamType t) {
      switch (t) {
        case HudTemplateParamType.string:
          final first = enumValues?.first;
          if (first != null) {
            return first;
          }
          final cap = maxLength ?? 6;
          return 'Sample'.substring(0, cap.clamp(1, 6));
        case HudTemplateParamType.number:
        case HudTemplateParamType.integer:
          if (enumValues != null) {
            return enumValues!.first;
          }
          final low = minimum ?? 0;
          final high = maximum ?? (low + 10);
          final v = (low + high) / 2;
          return t == HudTemplateParamType.integer ? v.round() : v;
        case HudTemplateParamType.boolean:
          return true;
        case HudTemplateParamType.array:
          return '';
      }
    }

    if (type != HudTemplateParamType.array) {
      return one(type);
    }
    final count = (maxItems ?? 3).clamp(1, 3);
    final base = one(itemType!);
    // Distinct numbers keep a series from being a flat line.
    return <Object>[
      for (var i = 0; i < count; i++)
        base is num ? base + i : base,
    ];
  }

  Map<String, Object?> toSchemaJson() => <String, Object?>{
    'type': type.name,
    if (itemType != null) 'items': <String, Object>{'type': itemType!.name},
    'enum': ?enumValues,
    'minimum': ?minimum,
    'maximum': ?maximum,
    'maxLength': ?maxLength,
    'maxItems': ?maxItems,
    'default': ?defaultValue,
  };
}

/// The parsed `params` schema.
final class HudTemplateParams {
  const HudTemplateParams._(this.params);

  final List<HudTemplateParam> params;

  HudTemplateParam? operator [](String name) {
    for (final param in params) {
      if (param.name == name) {
        return param;
      }
    }
    return null;
  }

  /// Parses `{type: "object", properties: {...}, required: [...]}`. Anything
  /// outside the subset is a [HudTemplateException]; a loose schema never
  /// passes silently.
  static HudTemplateParams parse(Object? raw) {
    if (raw is! Map) {
      throw const HudTemplateException('params', '"params" must be an object.');
    }
    _only(raw, const {'type', 'properties', 'required'}, 'params');
    if (raw['type'] != null && raw['type'] != 'object') {
      throw const HudTemplateException(
        'params',
        '"params" must have type "object".',
      );
    }
    final properties = raw['properties'] ?? const <String, Object?>{};
    if (properties is! Map) {
      throw const HudTemplateException(
        'params',
        '"properties" must be an object.',
      );
    }
    if (properties.length > hudTemplateMaxParams) {
      throw const HudTemplateException(
        'limit',
        'A template takes at most $hudTemplateMaxParams parameters.',
      );
    }
    final requiredRaw = raw['required'] ?? const <Object?>[];
    if (requiredRaw is! List || requiredRaw.any((n) => n is! String)) {
      throw const HudTemplateException(
        'params',
        '"required" must be a list of parameter names.',
      );
    }
    final requiredNames = requiredRaw.cast<String>().toSet();
    for (final name in requiredNames) {
      if (!properties.containsKey(name)) {
        throw HudTemplateException(
          'params',
          'Required parameter "$name" is not declared.',
        );
      }
    }
    final parsed = <HudTemplateParam>[];
    for (final entry in properties.entries) {
      final name = entry.key;
      if (name is! String || !_paramGrammar.hasMatch(name)) {
        throw const HudTemplateException(
          'params',
          'Parameter names are letters, digits and underscores, starting '
              'with a lower-case letter (at most 24 characters).',
        );
      }
      parsed.add(_parseParam(name, entry.value, requiredNames.contains(name)));
    }
    return HudTemplateParams._(List<HudTemplateParam>.unmodifiable(parsed));
  }

  static HudTemplateParam _parseParam(String name, Object? raw, bool required) {
    if (raw is! Map) {
      throw HudTemplateException(
        'params',
        'Parameter "$name" must be an object.',
      );
    }
    _only(raw, const {
      'type',
      'items',
      'enum',
      'minimum',
      'maximum',
      'maxLength',
      'maxItems',
      'default',
    }, 'parameter "$name"');
    final type = _paramType(raw['type'], name);
    HudTemplateParamType? itemType;
    if (type == HudTemplateParamType.array) {
      final items = raw['items'];
      if (items is! Map) {
        throw HudTemplateException(
          'params',
          'Array parameter "$name" needs items with a scalar type.',
        );
      }
      _only(items, const {'type'}, 'items of "$name"');
      itemType = _paramType(items['type'], name);
      if (itemType == HudTemplateParamType.array) {
        throw HudTemplateException(
          'params',
          'Parameter "$name" cannot nest arrays.',
        );
      }
    } else if (raw['items'] != null) {
      throw HudTemplateException(
        'params',
        'Only array parameters take "items" ("$name").',
      );
    }
    final enumRaw = raw['enum'];
    List<Object>? enumValues;
    if (enumRaw != null) {
      if (enumRaw is! List || enumRaw.isEmpty || enumRaw.length > 16) {
        throw HudTemplateException(
          'params',
          'Parameter "$name" enum needs 1 to 16 values.',
        );
      }
      if (enumRaw.any((v) => v is! String && v is! num && v is! bool)) {
        throw HudTemplateException(
          'params',
          'Parameter "$name" enum values must be text, numbers or booleans.',
        );
      }
      enumValues = List<Object>.unmodifiable(enumRaw.cast<Object>());
    }
    num? numberOrNull(String key) {
      final v = raw[key];
      if (v == null) {
        return null;
      }
      if (v is! num || !v.isFinite) {
        throw HudTemplateException(
          'params',
          'Parameter "$name" $key must be a number.',
        );
      }
      return v;
    }

    int? intOrNull(String key, int max) {
      final v = raw[key];
      if (v == null) {
        return null;
      }
      if (v is! int || v < 1 || v > max) {
        throw HudTemplateException(
          'params',
          'Parameter "$name" $key must be an integer from 1 to $max.',
        );
      }
      return v;
    }

    final param = HudTemplateParam(
      name: name,
      type: type,
      itemType: itemType,
      required: required,
      enumValues: enumValues,
      minimum: numberOrNull('minimum'),
      maximum: numberOrNull('maximum'),
      maxLength: intOrNull('maxLength', 200),
      maxItems: intOrNull('maxItems', hudTemplateMaxArrayItems),
      defaultValue: raw['default'],
    );
    if (!required && !param.hasDefault) {
      throw HudTemplateException(
        'params',
        'Parameter "$name" must be required or have a default.',
      );
    }
    if (param.hasDefault) {
      try {
        param.validate(param.defaultValue);
      } on HudTemplateException {
        throw HudTemplateException(
          'params',
          'The default of "$name" does not fit its own schema.',
        );
      }
    }
    return param;
  }

  static HudTemplateParamType _paramType(Object? raw, String name) {
    for (final type in HudTemplateParamType.values) {
      if (raw == type.name) {
        return type;
      }
    }
    throw HudTemplateException(
      'params',
      'Parameter "$name" needs a type: string, number, integer, boolean, '
          'or array.',
    );
  }

  static void _only(Map<Object?, Object?> map, Set<String> keys, String where) {
    for (final key in map.keys) {
      if (!keys.contains(key)) {
        throw HudTemplateException(
          'params',
          'Unknown key "$key" in $where.',
        );
      }
    }
  }

  /// Validates [data] against the schema and applies defaults. Unknown keys
  /// and missing required parameters are errors.
  Map<String, Object> resolve(Object? data) {
    if (data != null && data is! Map) {
      throw const HudTemplateException('data', '"data" must be an object.');
    }
    final map = (data as Map?) ?? const <String, Object?>{};
    for (final key in map.keys) {
      if (this[key as String] == null) {
        throw HudTemplateException('data', 'Unknown parameter "$key".');
      }
    }
    final resolved = <String, Object>{};
    for (final param in params) {
      final value = map[param.name];
      if (value == null) {
        if (param.hasDefault) {
          resolved[param.name] = param.defaultValue!;
          continue;
        }
        throw HudTemplateException(
          'data',
          'Missing required parameter "${param.name}".',
        );
      }
      resolved[param.name] = param.validate(value);
    }
    return resolved;
  }

  /// Representative data used to lint at save time.
  Map<String, Object> sampleData() => <String, Object>{
    for (final param in params) param.name: param.sample(),
  };
}

/// What [HudTemplate.check] found.
final class HudTemplateCheck {
  const HudTemplateCheck({this.error, this.lint = const <HudLintFinding>[]});

  /// A parse or validation failure message, or null.
  final String? error;
  final List<HudLintFinding> lint;

  bool get ok =>
      error == null &&
      !lint.any((finding) => finding.severity == HudLintSeverity.error);

  List<String> get warnings => <String>[
    ?error,
    for (final finding in lint)
      if (finding.severity == HudLintSeverity.warning)
        '${finding.code.wireName}: ${finding.message}',
  ];
}

/// One saved template.
final class HudTemplate {
  HudTemplate._({
    required this.name,
    required this.version,
    required this.params,
    required this.paramsJson,
    required this.blocks,
    required this.defaults,
    required this.contractRevision,
    required this.bodyJson,
  });

  final String name;
  final int version;
  final HudTemplateParams params;

  /// The schema as saved (re-emitted for persistence).
  final Map<String, dynamic> paramsJson;

  /// Nested wire blocks with `${param}` slots.
  final List<dynamic> blocks;

  /// Document defaults the body carried: `title`, `priority`, `space`,
  /// `ttl`. A render may override them.
  final Map<String, Object?> defaults;

  /// The contract revision this template was last validated under.
  final int contractRevision;

  /// The body as saved (re-emitted for persistence and candidate export).
  final Map<String, dynamic> bodyJson;

  String get key => '$name@$version';

  /// Component types in the body, for telemetry.
  List<String> get componentTypes => hudComponentTypesInJson(blocks);

  /// Builds a template from wire values, checking structure only. Throws
  /// [HudTemplateException]. Lint and wire parsing are [check].
  static HudTemplate build({
    required String name,
    required int version,
    required Object? params,
    required Object? body,
    required int contractRevision,
  }) {
    if (!isValidHudTemplateName(name)) {
      throw const HudTemplateException(
        'name',
        'Template names are lower-case letters, digits and hyphens, start '
            'with a letter, and are at most 32 characters.',
      );
    }
    if (version < 1 || version > 9999) {
      throw const HudTemplateException(
        'version',
        'Template versions are whole numbers from 1 to 9999.',
      );
    }
    if (body is! Map) {
      throw const HudTemplateException('body', '"body" must be an object.');
    }
    final schema = HudTemplateParams.parse(params);
    final size = utf8.encode(jsonEncode(<String, Object?>{
      'params': params,
      'body': body,
    })).length;
    if (size > hudTemplateMaxBytes) {
      throw HudTemplateException(
        'size',
        'A template is at most $hudTemplateMaxBytes bytes of params and '
            'body; this one is $size.',
      );
    }
    final bodyMap = Map<String, dynamic>.from(body);
    final normalized = _normalizeBody(bodyMap);
    final blocks = normalized.remove('blocks') as List<dynamic>;
    final declared = <String>{for (final p in schema.params) p.name};
    _checkSlots(blocks, declared, schema);
    if (_hasDecision(blocks)) {
      throw const HudTemplateException(
        'decision',
        'A template cannot hold a choice or confirm; use hud_decide for '
            'every decision.',
      );
    }
    return HudTemplate._(
      name: name,
      version: version,
      params: schema,
      paramsJson: Map<String, dynamic>.from(params as Map),
      blocks: blocks,
      defaults: normalized,
      contractRevision: contractRevision,
      bodyJson: bodyMap,
    );
  }

  /// Rebuilds from [toJson] output (a persisted or shared entry).
  static HudTemplate fromJson(Map<String, dynamic> json) {
    final name = json['name'];
    final version = json['version'];
    if (name is! String || version is! int) {
      throw const HudTemplateException('invalid', 'Entry lacks name or version.');
    }
    final revision = json['contractRevision'];
    return build(
      name: name,
      version: version,
      params: json['params'],
      body: json['body'],
      contractRevision: revision is int ? revision : 0,
    );
  }

  Map<String, Object?> toJson() => <String, Object?>{
    'name': name,
    'version': version,
    'contractRevision': contractRevision,
    'params': paramsJson,
    'body': bodyJson,
  };

  static Map<String, dynamic> _normalizeBody(Map<String, dynamic> body) {
    const documentKeys = {'title', 'priority', 'space', 'ttl'};
    final isFlat = body.containsKey('components') || body.containsKey('root');
    if (isFlat) {
      if (body.containsKey('blocks')) {
        throw const HudTemplateException(
          'body',
          'Use either "blocks" or "root" and "components", not both.',
        );
      }
      for (final key in body.keys) {
        if (!documentKeys.contains(key) &&
            key != 'root' &&
            key != 'components') {
          throw HudTemplateException('body', 'Unknown body key "$key".');
        }
      }
      try {
        final wire = hudFlatToWireDocument(<String, dynamic>{
          'documentId': 'template',
          ...body,
        });
        wire.remove('documentId');
        return wire;
      } on HudFlatDocumentException catch (error) {
        throw HudTemplateException('body', error.message);
      }
    }
    for (final key in body.keys) {
      if (!documentKeys.contains(key) && key != 'blocks') {
        throw HudTemplateException('body', 'Unknown body key "$key".');
      }
    }
    if (body['blocks'] is! List) {
      throw const HudTemplateException('body', '"blocks" must be a list.');
    }
    return Map<String, dynamic>.from(body);
  }

  /// Walks every string in the body: slots must name a declared parameter,
  /// be well formed, and arrays may only fill a whole-value slot. Slots are
  /// not allowed in ids, types or `bind`.
  static void _checkSlots(
    Object? node,
    Set<String> declared,
    HudTemplateParams schema, {
    bool structural = false,
  }) {
    if (node is String) {
      if (structural) {
        if (node.contains(r'${')) {
          throw const HudTemplateException(
            'slot',
            'Slots are allowed in prop values only, not ids, types or bind.',
          );
        }
        return;
      }
      final whole = _wholeSlot(node);
      var consumed = 0;
      for (final match in _slotGrammar.allMatches(node)) {
        consumed += 1;
        final name = match.group(1)!;
        final param = schema[name];
        if (param == null) {
          throw HudTemplateException(
            'slot',
            'Slot "${_safeSlot(name)}" names no declared parameter.',
          );
        }
        if (param.type == HudTemplateParamType.array && whole == null) {
          throw HudTemplateException(
            'slot',
            'Array parameter "$name" must fill a whole value, not part of '
                'a text.',
          );
        }
      }
      if (consumed == 0 && node.contains(r'${')) {
        throw const HudTemplateException('slot', 'A slot is malformed.');
      }
      return;
    }
    if (node is List) {
      for (final item in node) {
        _checkSlots(item, declared, schema, structural: structural);
      }
      return;
    }
    if (node is Map) {
      for (final entry in node.entries) {
        final key = entry.key as String;
        if (key.contains(r'${')) {
          throw const HudTemplateException(
            'slot',
            'Slots are allowed in values only, not keys.',
          );
        }
        final isBlock =
            node.containsKey('type') && node.containsKey('id') && !structural;
        final structuralKey = isBlock && (key == 'id' || key == 'type' || key == 'bind');
        _checkSlots(
          entry.value,
          declared,
          schema,
          structural: structuralKey,
        );
      }
    }
  }

  static String _safeSlot(String name) =>
      name.length > 24 ? '${name.substring(0, 24)}...' : name;

  static bool _hasDecision(Object? node) {
    if (node is List) {
      return node.any(_hasDecision);
    }
    if (node is Map) {
      final type = node['type'];
      if (type == 'choice' || type == 'confirm') {
        return true;
      }
      return node.values.any(_hasDecision);
    }
    return false;
  }

  /// The document map a render of this template produces, with [data]
  /// substituted. [overrides] may carry `title`, `priority`, `space`, `ttl`
  /// and `nonce`. Throws [HudTemplateException] for bad data.
  Map<String, dynamic> expand({
    required String documentId,
    required int revision,
    Object? data,
    Map<String, Object?> overrides = const <String, Object?>{},
  }) {
    final values = params.resolve(data);
    final doc = <String, dynamic>{
      ...defaults,
      for (final entry in overrides.entries)
        if (entry.value != null) entry.key: entry.value,
      'documentId': documentId,
      'revision': revision,
      'blocks': _substitute(blocks, values),
    };
    return doc;
  }

  /// Parses a document from [expand] output and lints it. Used with sample
  /// data at save time, at load time, and at render time.
  HudTemplateCheck check() {
    try {
      final doc = expand(
        documentId: 'template-check',
        revision: 1,
        data: params.sampleData(),
      );
      final document = parseHudDocumentJson(doc);
      return HudTemplateCheck(lint: lintDocument(document).findings);
    } on HudWireException catch (error) {
      return HudTemplateCheck(error: '${error.code.name}: ${error.message}');
    } on HudTemplateException catch (error) {
      return HudTemplateCheck(error: '${error.code}: ${error.message}');
    }
  }

  static Object? _substitute(Object? node, Map<String, Object> values) {
    if (node is String) {
      final whole = _wholeSlot(node);
      if (whole != null) {
        return values[whole];
      }
      if (!node.contains(r'${')) {
        return node;
      }
      return node.replaceAllMapped(_slotGrammar, (match) {
        return HudDocument.formatHudDataValue(values[match.group(1)!]);
      });
    }
    if (node is List) {
      return <Object?>[for (final item in node) _substitute(item, values)];
    }
    if (node is Map) {
      final isBlock = node.containsKey('type') && node.containsKey('id');
      return <String, Object?>{
        for (final entry in node.entries)
          entry.key as String:
              isBlock &&
                  (entry.key == 'id' ||
                      entry.key == 'type' ||
                      entry.key == 'bind')
              ? entry.value
              : _substitute(entry.value, values),
      };
    }
    return node;
  }

  static String? _wholeSlot(String text) {
    final match = RegExp(r'^\$\{([^}]*)\}$').firstMatch(text);
    return match?.group(1);
  }
}

/// The component `type` of every block in wire [blocks], containers
/// included, in document order. Used by telemetry; carries no content.
List<String> hudComponentTypesInJson(List<dynamic> blocks) {
  final types = <String>[];
  void visit(Object? node) {
    if (node is! Map) {
      return;
    }
    final type = node['type'];
    if (type is String) {
      types.add(type);
    }
    final props = node['props'];
    if (props is Map && props['children'] is List) {
      for (final child in props['children'] as List) {
        visit(child);
      }
    }
  }

  for (final block in blocks) {
    visit(block);
  }
  return types;
}

/// A template an endpoint owns, as `ui.capabilities` reports it.
final class HudTemplateSummary {
  const HudTemplateSummary({
    required this.name,
    required this.version,
    required this.enabled,
  });

  final String name;
  final int version;
  final bool enabled;

  Map<String, Object> toJson() => <String, Object>{
    'name': name,
    'version': version,
    'enabled': enabled,
  };
}

/// The outcome of a save, delete, or lookup, ready to become
/// `ui.template.result` or a `ui.rendered` rejection.
final class HudTemplateResult {
  const HudTemplateResult({
    required this.name,
    required this.version,
    required this.status,
    this.lint = const <HudLintFinding>[],
    this.warnings = const <String>[],
  });

  final String name;
  final int? version;

  /// `saved`, `deleted`, or `rejected`.
  final String status;
  final List<HudLintFinding> lint;
  final List<String> warnings;
}

/// Lints one template; injectable so tests can simulate a revision change.
typedef HudTemplateLookupCheck = HudTemplateCheck Function(HudTemplate template);

/// Every endpoint's templates, keyed by the endpoint's stable configured id.
final class HudTemplateRegistry {
  HudTemplateRegistry({
    int? contractRevision,
    HudTemplateLookupCheck? check,
    this.onChanged,
  }) : contractRevision = contractRevision ?? hudContractRevision,
       _check = check ?? ((template) => template.check());

  /// The revision new templates are stamped with and loaded ones are
  /// compared against. Injectable so a revision change can be tested.
  final int contractRevision;
  final HudTemplateLookupCheck _check;

  /// Called after every change to the stored set (save, delete, load, prune).
  void Function()? onChanged;

  final Map<String, Map<String, HudTemplate>> _byEndpoint =
      <String, Map<String, HudTemplate>>{};

  /// `endpointId/name@version` of templates that no longer lint.
  final Set<String> _disabled = <String>{};

  int countFor(String endpointId) => _byEndpoint[endpointId]?.length ?? 0;

  Iterable<String> get endpointIds => _byEndpoint.keys;

  /// The templates [endpointId] owns, for `ui.capabilities`.
  List<HudTemplateSummary> ownedBy(String endpointId) {
    final owned = _byEndpoint[endpointId]?.values.toList() ?? <HudTemplate>[];
    owned.sort((a, b) {
      final byName = a.name.compareTo(b.name);
      return byName != 0 ? byName : a.version.compareTo(b.version);
    });
    return <HudTemplateSummary>[
      for (final t in owned)
        HudTemplateSummary(
          name: t.name,
          version: t.version,
          enabled: !_disabled.contains('$endpointId/${t.key}'),
        ),
    ];
  }

  /// Every stored template with its owner, for persistence and the Tools
  /// page. Never exposed to an agent.
  Iterable<(String endpointId, HudTemplate template)> get all sync* {
    for (final entry in _byEndpoint.entries) {
      for (final template in entry.value.values) {
        yield (entry.key, template);
      }
    }
  }

  bool isDisabled(String endpointId, HudTemplate template) =>
      _disabled.contains('$endpointId/${template.key}');

  /// Validates and stores a template for [endpointId]. Replaces the same
  /// `name@version`. Rejected when it does not lint or a limit is hit.
  HudTemplateResult save(
    String endpointId, {
    required String name,
    required int version,
    required Object? params,
    required Object? body,
  }) {
    final HudTemplate template;
    try {
      template = HudTemplate.build(
        name: name,
        version: version,
        params: params,
        body: body,
        contractRevision: contractRevision,
      );
    } on HudTemplateException catch (error) {
      return HudTemplateResult(
        name: name,
        version: version,
        status: 'rejected',
        warnings: <String>['${error.code}: ${error.message}'],
      );
    }
    final owned = _byEndpoint[endpointId];
    if ((owned == null || !owned.containsKey(template.key)) &&
        (owned?.length ?? 0) >= hudTemplatesPerEndpointMax) {
      return HudTemplateResult(
        name: name,
        version: version,
        status: 'rejected',
        warnings: const <String>[
          'limit: an endpoint owns at most $hudTemplatesPerEndpointMax '
              'templates; delete one first',
        ],
      );
    }
    final check = _check(template);
    if (!check.ok) {
      return HudTemplateResult(
        name: name,
        version: version,
        status: 'rejected',
        lint: check.lint,
        warnings: <String>[
          check.error ?? 'lint: fix the lint errors and save again',
          ...check.warnings.skip(check.error == null ? 0 : 1),
        ],
      );
    }
    (_byEndpoint[endpointId] ??= <String, HudTemplate>{})[template.key] =
        template;
    _disabled.remove('$endpointId/${template.key}');
    onChanged?.call();
    return HudTemplateResult(
      name: name,
      version: version,
      status: 'saved',
      lint: check.lint,
      warnings: check.warnings,
    );
  }

  /// Deletes [name] at [version], or every version when it is null.
  HudTemplateResult delete(String endpointId, String name, int? version) {
    final owned = _byEndpoint[endpointId];
    final keys = <String>[
      for (final template in owned?.values ?? const <HudTemplate>[])
        if (template.name == name &&
            (version == null || template.version == version))
          template.key,
    ];
    if (keys.isEmpty) {
      return HudTemplateResult(
        name: name,
        version: version,
        status: 'rejected',
        warnings: const <String>['template-not-found: no such template'],
      );
    }
    for (final key in keys) {
      owned!.remove(key);
      _disabled.remove('$endpointId/$key');
    }
    if (owned!.isEmpty) {
      _byEndpoint.remove(endpointId);
    }
    onChanged?.call();
    return HudTemplateResult(name: name, version: version, status: 'deleted');
  }

  /// Finds the template [endpointId] asked for: the exact version, or the
  /// highest one. Returns null when this endpoint owns no such template (a
  /// template of another endpoint is never visible).
  HudTemplate? lookup(String endpointId, String name, int? version) {
    final owned = _byEndpoint[endpointId];
    if (owned == null) {
      return null;
    }
    HudTemplate? best;
    for (final template in owned.values) {
      if (template.name != name) {
        continue;
      }
      if (version != null) {
        if (template.version == version) {
          return template;
        }
        continue;
      }
      if (best == null || template.version > best.version) {
        best = template;
      }
    }
    return best;
  }

  /// Re-validates one template at render time. A template that no longer
  /// lints is disabled and stays disabled until saved again.
  HudTemplateCheck revalidate(String endpointId, HudTemplate template) {
    final check = _check(template);
    final key = '$endpointId/${template.key}';
    if (check.ok) {
      _disabled.remove(key);
    } else {
      _disabled.add(key);
    }
    return check;
  }

  /// Re-validates every stored template (after load, or a revision change).
  void revalidateAll() {
    for (final (endpointId, template) in all.toList()) {
      revalidate(endpointId, template);
    }
  }

  /// Drops templates of endpoints that are no longer configured.
  void pruneTo(Set<String> configuredEndpointIds) {
    final stale = <String>[
      for (final id in _byEndpoint.keys)
        if (!configuredEndpointIds.contains(id)) id,
    ];
    if (stale.isEmpty) {
      return;
    }
    for (final id in stale) {
      _byEndpoint.remove(id);
      _disabled.removeWhere((key) => key.startsWith('$id/'));
    }
    onChanged?.call();
  }

  /// Replaces the stored set with [snapshot] and re-validates it.
  void load(HudTemplatesSnapshot snapshot) {
    _byEndpoint.clear();
    _disabled.clear();
    for (final entry in snapshot.endpoints.entries) {
      _byEndpoint[entry.key] = <String, HudTemplate>{
        for (final template in entry.value) template.key: template,
      };
    }
    revalidateAll();
  }

  bool get isEmpty => _byEndpoint.isEmpty;

  /// Serializes the stored set as the persisted document.
  String encode() => HudTemplatesSnapshot.encode(
    <String, List<HudTemplate>>{
      for (final entry in _byEndpoint.entries)
        entry.key: entry.value.values.toList(growable: false),
    },
    contractRevision,
  );
}

/// A validated persisted or shared templates document.
final class HudTemplatesSnapshot {
  const HudTemplatesSnapshot(this.endpoints);

  final Map<String, List<HudTemplate>> endpoints;

  /// Upper bound on a persisted document: 8 endpoints of 32 templates of
  /// 8 KB, plus envelope overhead.
  static const int maxCharacters = 2600000;
  static const int maxEndpoints = 8;

  /// Parses and validates [text]. Returns null when it is not a complete,
  /// valid document, so a partial or hand-edited file never replaces a
  /// validated copy. Wire parsing and lint are deliberately not part of it
  /// (see the library comment): a template that no longer lints is loaded
  /// and disabled.
  static HudTemplatesSnapshot? parse(String text) {
    if (text.length > maxCharacters) {
      return null;
    }
    try {
      final root = jsonDecode(text);
      if (root is! Map<String, dynamic> ||
          root['version'] != 1 ||
          root['endpoints'] is! Map) {
        return null;
      }
      for (final key in root.keys) {
        if (key != 'version' && key != 'contractRevision' && key != 'endpoints') {
          return null;
        }
      }
      final endpoints = root['endpoints'] as Map;
      if (endpoints.length > maxEndpoints) {
        return null;
      }
      final result = <String, List<HudTemplate>>{};
      for (final entry in endpoints.entries) {
        final id = entry.key;
        final list = entry.value;
        if (id is! String ||
            id.isEmpty ||
            id.length > 64 ||
            list is! List ||
            list.length > hudTemplatesPerEndpointMax) {
          return null;
        }
        final seen = <String>{};
        final templates = <HudTemplate>[];
        for (final item in list) {
          if (item is! Map<String, dynamic>) {
            return null;
          }
          final template = HudTemplate.fromJson(item);
          if (!seen.add(template.key)) {
            return null;
          }
          templates.add(template);
        }
        result[id] = templates;
      }
      return HudTemplatesSnapshot(result);
    } on Object {
      return null;
    }
  }

  static String encode(
    Map<String, List<HudTemplate>> endpoints,
    int contractRevision,
  ) => const JsonEncoder.withIndent('  ').convert(<String, Object?>{
    'version': 1,
    'contractRevision': contractRevision,
    'endpoints': <String, Object?>{
      for (final entry in endpoints.entries)
        entry.key: <Object?>[for (final t in entry.value) t.toJson()],
    },
  });
}

/// Converts a `hud_template_save` tool input (flat components) into the
/// `ui.template.save` wire message. Pure; the agent gateway, the eval
/// scorer, and the mock scenarios share it.
Map<String, dynamic> hudTemplateSaveToWire(Map<String, dynamic> input) {
  const bodyKeys = {'root', 'components', 'title', 'priority', 'space', 'ttl'};
  return <String, dynamic>{
    'type': 'ui.template.save',
    'name': input['name'],
    'version': input['version'],
    'params': input['params'],
    'body': <String, dynamic>{
      for (final key in bodyKeys)
        if (input[key] != null) key: input[key],
    },
  };
}

/// Converts a `hud_template_delete` tool input into `ui.template.delete`.
Map<String, dynamic> hudTemplateDeleteToWire(Map<String, dynamic> input) =>
    <String, dynamic>{
      'type': 'ui.template.delete',
      'name': input['name'],
      'version': ?input['version'],
    };

/// Converts a `hud_render_template` tool input into the `ui.render` wire
/// message with the `{type: "template"}` document form.
Map<String, dynamic> hudTemplateRenderToWire(Map<String, dynamic> input) {
  final revision = input['revision'] is int ? input['revision'] as int : 1;
  return <String, dynamic>{
    'type': 'ui.render',
    'documentId': input['documentId'],
    'revision': revision,
    'doc': <String, dynamic>{
      'type': 'template',
      'name': input['template'],
      'version': ?input['version'],
      'data': input['data'] ?? const <String, dynamic>{},
      for (final key in const ['title', 'priority', 'space', 'ttl', 'nonce'])
        if (input[key] != null) key: input[key],
    },
  };
}
