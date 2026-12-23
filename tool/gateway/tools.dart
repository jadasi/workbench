/// What an agent can do on the glasses. One list, served both to in-process
/// backends and over MCP, so every agent gets the same abilities.
library;

import 'dart:convert';
import 'dart:io';

import 'package:even_g2_r1_poc/src/glass/hud_flat_document.dart';

import 'life_log.dart';
import 'phone_link.dart';
import 'reminders.dart';
import 'widgets.dart';

final class GatewayTool {
  const GatewayTool(this.name, this.description, this.schema, this.run);

  final String name;
  final String description;
  final Map<String, Object?> schema;
  final Future<String> Function(Map<String, dynamic> input) run;
}

/// What the current turn put on the glasses, so the gateway knows whether a
/// written reply still needs its own surface.
final class TurnEffects {
  bool showedSurface = false;
  final Set<String> editedWidgets = <String>{};
}

/// The gateway's view of the glasses: widgets plus whichever phone is
/// connected. Widget changes work with no phone; they publish on connect.
final class Glasses {
  Glasses(this.widgets, this.lifeLog, {this.log, ReminderStore? reminders})
    : reminders = reminders ?? ReminderStore(null);

  final WidgetStore widgets;
  final LifeLog lifeLog;
  final ReminderStore reminders;
  final void Function(String line)? log;

  PhoneLink? phone;
  TurnEffects effects = TurnEffects();

  /// The widget whose full view was last opened, so edits refresh it.
  String? openView;

  Future<String> publish(HudWidgetState widget, {bool wake = false}) async {
    final link = phone;
    if (link == null) {
      return 'saved; no phone is connected';
    }
    final now = DateTime.now();
    final home = await link.render(widget.homeDocument(now), wake: wake);
    if (openView == widget.id) {
      await link.render(widget.viewDocument(now));
    }
    return _describeRender(home);
  }

  Future<void> publishAll() async {
    for (final widget in widgets.widgets.values.toList()) {
      final result = await publish(widget);
      log?.call('widget_published status=$result');
    }
  }

  Future<String> show(HudWidgetState widget, {int? ttlSeconds}) async {
    final link = phone;
    if (link == null) {
      return 'no phone is connected';
    }
    openView = widget.id;
    final document = widget.viewDocument(DateTime.now());
    final result = await link.render(<String, Object?>{
      ...document,
      'ttl': ?ttlSeconds,
    }, wake: true);
    return _describeRender(result);
  }

  Future<String> changed(HudWidgetState widget) {
    widget.updatedAt = DateTime.now();
    widgets.save();
    effects.editedWidgets.add(widget.id);
    return publish(widget);
  }

  void remove(HudWidgetState widget) {
    widgets.widgets.remove(widget.id);
    widgets.save();
    if (openView == widget.id) {
      openView = null;
    }
    phone?.clear(widget.homeDocumentId);
    phone?.clear(widget.viewDocumentId);
  }

  static String _describeRender(Map<String, dynamic> result) {
    if (result['status'] == 'deferred') {
      return 'saved; it is not the widget on screen right now';
    }
    final warnings = (result['warnings'] as List?)?.join(', ') ?? '';
    final lint = [
      for (final f in (result['lint'] as List? ?? const []))
        '${(f as Map)['code']}: ${f['message']}',
    ].join(' | ');
    return [
      '${result['status']}',
      if (warnings.isNotEmpty) '($warnings)',
      if (lint.isNotEmpty) lint,
    ].join(' ');
  }
}

/// Splits spoken or model-written item lists and drops empties.
List<String> _strings(Object? raw) => <String>[
  if (raw is List)
    for (final entry in raw)
      if ('$entry'.trim().isNotEmpty) '$entry'.trim(),
];

String _norm(String text) =>
    text.toLowerCase().replaceAll(RegExp('[^a-z0-9 ]'), '').trim();

/// Matches "milk" to "Whole milk" but never guesses between two items.
ChecklistItem? findItem(List<ChecklistItem> items, String name) {
  final key = _norm(name);
  if (key.isEmpty) {
    return null;
  }
  String singular(String s) => s.endsWith('s') ? s.substring(0, s.length - 1) : s;
  for (final item in items) {
    if (singular(_norm(item.text)) == singular(key)) {
      return item;
    }
  }
  final near = [
    for (final item in items)
      if (_norm(item.text).split(' ').map(singular).contains(singular(key)))
        item,
  ];
  return near.length == 1 ? near.single : null;
}

Map<String, Object?> _object(
  Map<String, Object?> properties, [
  List<String> required = const [],
]) => <String, Object?>{
  'type': 'object',
  'properties': properties,
  if (required.isNotEmpty) 'required': required,
};

const Map<String, Object?> _string = <String, Object?>{'type': 'string'};
const Map<String, Object?> _integer = <String, Object?>{'type': 'integer'};
const Map<String, Object?> _stringArray = <String, Object?>{
  'type': 'array',
  'items': _string,
};

List<GatewayTool> gatewayTools(Glasses glasses, {File? hudSchema}) {
  HudWidgetState existing(Object? name) {
    final widget = glasses.widgets.find('$name');
    if (widget == null) {
      throw StateError(
        'No widget matches "$name". Widgets: '
        '${glasses.widgets.widgets.keys.join(', ')}',
      );
    }
    return widget;
  }

  Future<String> editChecklist(Map<String, dynamic> input) async {
    final op = '${input['op']}';
    final name = '${input['widget']}';
    final widget = op == 'add' || op == 'create'
        ? glasses.widgets.obtain(
            name,
            WidgetKind.checklist,
            title: input['title'] as String?,
          )
        : existing(name);
    if (widget.kind != WidgetKind.checklist) {
      return 'error: "${widget.id}" is not a checklist';
    }
    final names = _strings(input['items']);
    final groups = input['groups'] is Map
        ? <String, String>{
            for (final e in (input['groups'] as Map).entries)
              _norm('${e.key}'): '${e.value}',
          }
        : const <String, String>{};
    final missed = <String>[];
    void each(void Function(ChecklistItem item) act) {
      for (final wanted in names) {
        final item = findItem(widget.items, wanted);
        item == null ? missed.add(wanted) : act(item);
      }
    }

    switch (op) {
      case 'create':
      case 'add':
        for (final text in names) {
          final same = findItem(widget.items, text);
          if (same != null && _norm(same.text) == _norm(text)) {
            same.done = false;
          } else {
            widget.items.add(
              ChecklistItem(
                widget.nextItemId(),
                text,
                group: groups[_norm(text)],
              ),
            );
          }
        }
      case 'check':
        each((item) => item.done = true);
      case 'uncheck':
        each((item) => item.done = false);
      case 'remove':
        each(widget.items.remove);
      case 'clear_done':
        widget.items.removeWhere((item) => item.done);
      case 'reorder':
        final ordered = <ChecklistItem>[];
        each((item) {
          if (!ordered.contains(item)) ordered.add(item);
        });
        final rest = [
          for (final item in widget.items)
            if (!ordered.contains(item)) item,
        ];
        widget.items
          ..clear()
          ..addAll(ordered)
          ..addAll(rest);
      case 'rename':
        widget.title = '${input['title'] ?? widget.title}';
      default:
        return 'error: unknown op "$op"';
    }
    for (final item in widget.items) {
      item.group = groups[_norm(item.text)] ?? item.group;
    }
    final render = await glasses.changed(widget);
    return [
      widget.describe(),
      if (missed.isNotEmpty) 'not found or ambiguous: ${missed.join(', ')}',
      'glasses: $render',
    ].join('\n');
  }

  Future<String> setData(Map<String, dynamic> input, WidgetKind kind) async {
    final widget = glasses.widgets.obtain(
      '${input['widget']}',
      kind,
      title: input['title'] as String?,
    );
    if (input['title'] is String) {
      widget.title = input['title'] as String;
    }
    final key = kind == WidgetKind.stats ? 'metrics' : 'events';
    final rows = input[key];
    if (rows is! List) {
      return 'error: "$key" must be a list';
    }
    final maps = [for (final r in rows) Map<String, Object?>.from(r as Map)];
    if (kind == WidgetKind.stats) {
      widget.metrics = maps;
    } else {
      for (final event in maps) {
        if (DateTime.tryParse('${event['start']}') == null) {
          return 'error: every event needs an ISO-8601 "start"';
        }
      }
      widget.events = maps;
      widget.agendaView = input['view'] == 'day' ? 'day' : 'upcoming';
    }
    final refresh = input['refresh_seconds'];
    if (refresh is int && refresh > 0) {
      widget.refreshEvery = Duration(seconds: refresh);
    }
    return 'glasses: ${await glasses.changed(widget)}';
  }

  String lines(List<Utterance> entries) => entries.isEmpty
      ? 'nothing recorded'
      : entries
            .map(
              (u) =>
                  '${u.at.toIso8601String().substring(0, 16)} ${u.text}',
            )
            .join('\n');

  Future<String> renderCustom(
    Map<String, dynamic> input, {
    required bool decision,
  }) async {
    final link = glasses.phone;
    if (link == null) {
      return 'error: no phone is connected';
    }
    final flat = <String, dynamic>{...input}
      ..remove('revision')
      ..remove('wake');
    final revision = PhoneLink.nextRevision();
    flat['revision'] = revision;
    final doc = hudFlatToWireDocument(flat);
    if (!decision) {
      glasses.effects.showedSurface = doc['space'] != 'glance';
      final result = await link.render(doc, wake: input['wake'] == true);
      return jsonEncode(result);
    }
    glasses.effects.showedSurface = true;
    final decisionId = '${input['decisionId'] ?? doc['documentId']}';
    final ttl = Duration(seconds: (input['ttl'] as num?)?.toInt() ?? 60);
    final answer = await link.decide(
      <String, Object?>{
        'type': 'decision.request',
        'documentId': doc['documentId'],
        'revision': revision,
        'doc': doc,
      },
      decisionId,
      ttl,
    );
    if (answer == null) {
      return 'no answer: treat as not approved';
    }
    return jsonEncode(<String, Object?>{
      'choiceId': answer['choiceId'],
      'choiceIds': ?answer['choiceIds'],
      'confirmed': answer['confirmed'],
    });
  }

  final custom = <GatewayTool>[];
  if (hudSchema != null && hudSchema.existsSync()) {
    for (final raw in jsonDecode(hudSchema.readAsStringSync()) as List) {
      final tool = raw as Map<String, dynamic>;
      final name = tool['name'] as String;
      if (name == 'hud_render' || name == 'hud_decide') {
        custom.add(
          GatewayTool(
            name,
            tool['description'] as String,
            tool['input_schema'] as Map<String, dynamic>,
            (input) => renderCustom(input, decision: name == 'hud_decide'),
          ),
        );
      }
    }
  }

  String setReminder(Map<String, dynamic> input) {
    final text = '${input['text'] ?? ''}'.trim();
    final seconds = input['in_seconds'];
    final at = seconds is num && seconds > 0
        ? DateTime.now().add(Duration(seconds: seconds.toInt()))
        : DateTime.tryParse('${input['at']}')?.toLocal();
    if (text.isEmpty || at == null) {
      return 'error: give "text" and either "in_seconds" or an ISO-8601 "at"';
    }
    if (at.isBefore(DateTime.now().subtract(const Duration(minutes: 1)))) {
      return 'error: that time has passed';
    }
    return glasses.reminders.add(text, at) == null
        ? 'error: too many reminders; cancel one first'
        : 'set for ${at.toIso8601String().substring(0, 19)}';
  }

  String cancelReminder(Map<String, dynamic> input) {
    final wanted = _norm('${input['text'] ?? ''}');
    final matches = [
      for (final r in glasses.reminders.pending)
        if (wanted.isNotEmpty && _norm(r.text).contains(wanted)) r,
    ];
    if (matches.length != 1) {
      return 'error: ${matches.isEmpty ? 'no' : 'more than one'} reminder '
          'matches.\n${glasses.reminders.describe()}';
    }
    glasses.reminders.remove(matches.single);
    return 'cancelled "${matches.single.text}"';
  }

  return <GatewayTool>[
    GatewayTool(
      'reminder_set',
      'Set a timer or reminder that appears on the glasses when due. Give '
          'in_seconds for a timer or a relative time, or at (ISO-8601 with '
          'offset) for a clock time. text is what the wearer should read.',
      _object(
        const {'text': _string, 'in_seconds': _integer, 'at': _string},
        ['text'],
      ),
      (input) async => setReminder(input),
    ),
    GatewayTool(
      'reminder_list',
      'List pending timers and reminders.',
      _object(const {}),
      (_) async => glasses.reminders.describe(),
    ),
    GatewayTool(
      'reminder_cancel',
      'Cancel the one pending reminder whose text contains "text".',
      _object(const {'text': _string}, ['text']),
      (input) async => cancelReminder(input),
    ),
    GatewayTool(
      'widget_list',
      'List the home-screen widgets and their current contents.',
      _object(const {}),
      (_) async => glasses.widgets.widgets.isEmpty
          ? 'no widgets'
          : glasses.widgets.widgets.values.map((w) => w.describe()).join('\n'),
    ),
    GatewayTool(
      'checklist_edit',
      'Create or edit a checklist widget (shopping list, todos, packing). '
          'op add creates the widget if needed. check, uncheck, and remove '
          'match items by name. reorder takes every item name in the new '
          'order, with optional groups mapping item name to a section such '
          'as a store aisle. rename sets title.',
      _object(
        const {
          'widget': _string,
          'op': {
            'type': 'string',
            'enum': [
              'add',
              'check',
              'uncheck',
              'remove',
              'reorder',
              'clear_done',
              'rename',
            ],
          },
          'items': _stringArray,
          'groups': {'type': 'object'},
          'title': _string,
        },
        ['widget', 'op'],
      ),
      editChecklist,
    ),
    GatewayTool(
      'widget_set_stats',
      'Create or replace a numbers widget (store sales, a build, a metric). '
          'metrics[0] is the headline. Each metric: label, value (string), '
          'unit, delta (such as "+12%"), trend (list of numbers). Set '
          'refresh_seconds to how often you will update it; the widget is '
          'marked stale after twice that.',
      _object(
        const {
          'widget': _string,
          'title': _string,
          'metrics': {
            'type': 'array',
            'items': {'type': 'object'},
          },
          'refresh_seconds': _integer,
        },
        ['widget', 'metrics'],
      ),
      (input) => setData(input, WidgetKind.stats),
    ),
    GatewayTool(
      'widget_set_agenda',
      'Create or replace a calendar widget. view "day" draws today as time '
          'blocks; "upcoming" lists what is next. events: start and end '
          '(ISO-8601 with offset), title, place. This replaces all events.',
      _object(
        const {
          'widget': _string,
          'title': _string,
          'view': {
            'type': 'string',
            'enum': ['day', 'upcoming'],
          },
          'events': {
            'type': 'array',
            'items': {'type': 'object'},
          },
          'refresh_seconds': _integer,
        },
        ['widget', 'events'],
      ),
      (input) => setData(input, WidgetKind.agenda),
    ),
    GatewayTool(
      'widget_show',
      'Open a widget full screen on the glasses.',
      _object(const {'widget': _string}, ['widget']),
      (input) async {
        glasses.effects.showedSurface = true;
        return glasses.show(existing(input['widget']));
      },
    ),
    GatewayTool(
      'widget_remove',
      'Delete a widget. Only when the wearer asks for it.',
      _object(const {'widget': _string}, ['widget']),
      (input) async {
        final widget = existing(input['widget']);
        glasses.remove(widget);
        return 'removed ${widget.id}';
      },
    ),
    GatewayTool(
      'transcript_conversation',
      'The words of the most recent conversation the wearer shared (speech '
          'with no long pause). back=1 is the one before it. Empty unless '
          'the wearer turned on transcript sharing for this server.',
      _object(const {'back': _integer}),
      (input) async => lines(
        glasses.lifeLog.conversation(skip: (input['back'] as num?)?.toInt() ?? 0),
      ),
    ),
    GatewayTool(
      'transcript_recent',
      'Shared speech from the last N minutes.',
      _object(const {'minutes': _integer}, ['minutes']),
      (input) async => lines(
        glasses.lifeLog.since(
          Duration(minutes: (input['minutes'] as num).toInt()),
        ),
      ),
    ),
    GatewayTool(
      'transcript_search',
      'Find shared speech containing a word or phrase.',
      _object(const {'query': _string}, ['query']),
      (input) async => lines(glasses.lifeLog.search('${input['query']}')),
    ),
    ...custom,
  ];
}
