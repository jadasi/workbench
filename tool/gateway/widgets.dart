/// Persistent home-screen widgets, owned by the gateway.
///
/// The phone deliberately renders nothing from memory after a restart, so the
/// gateway keeps widget state and republishes it on every connection. Three
/// data kinds cover lists, numbers, and schedules; agents that need something
/// else render their own documents with `hud_render`.
library;

import 'dart:convert';
import 'dart:io';

import 'phone_link.dart';

enum WidgetKind { checklist, stats, agenda }

/// Characters that fit one row of the home widget panel.
const int homeLineWidth = 28;

String homeLine(String text) => text.length <= homeLineWidth
    ? text
    : '${text.substring(0, homeLineWidth - 1).trimRight()}…';

/// Rows a checklist shows on the home screen before "+N more".
const int homeListRows = 5;

final class ChecklistItem {
  ChecklistItem(this.id, this.text, {this.done = false, this.group});

  final String id;
  String text;
  bool done;
  String? group;

  Map<String, Object?> toJson() => <String, Object?>{
    'id': id,
    'text': text,
    'done': done,
    if (group != null) 'group': group,
  };
}

final class HudWidgetState {
  HudWidgetState({
    required this.id,
    required this.title,
    required this.kind,
    DateTime? updatedAt,
  }) : updatedAt = updatedAt ?? DateTime.now();

  final String id;
  String title;
  final WidgetKind kind;
  DateTime updatedAt;

  final List<ChecklistItem> items = <ChecklistItem>[];

  /// `{label, value, unit?, delta?, trend?}`; the first is the headline.
  List<Map<String, Object?>> metrics = <Map<String, Object?>>[];

  /// `{start: ISO-8601, end?: ISO-8601, title, place?}`.
  List<Map<String, Object?>> events = <Map<String, Object?>>[];

  /// `day` (today, time blocked) or `upcoming`.
  String agendaView = 'upcoming';

  /// How often a data source promises fresh data; older than twice this is
  /// shown as stale.
  Duration? refreshEvery;

  int _itemSerial = 0;
  String nextItemId() => 'i${++_itemSerial}';

  Map<String, Object?> toJson() => <String, Object?>{
    'id': id,
    'title': title,
    'kind': kind.name,
    'updatedAt': updatedAt.toIso8601String(),
    'serial': _itemSerial,
    'items': [for (final item in items) item.toJson()],
    'metrics': metrics,
    'events': events,
    'agendaView': agendaView,
    if (refreshEvery != null) 'refreshSeconds': refreshEvery!.inSeconds,
  };

  static HudWidgetState fromJson(Map<String, dynamic> json) {
    final widget = HudWidgetState(
      id: json['id'] as String,
      title: json['title'] as String,
      kind: WidgetKind.values.byName(json['kind'] as String),
      updatedAt: DateTime.parse(json['updatedAt'] as String),
    );
    widget._itemSerial = json['serial'] as int? ?? 0;
    for (final raw in (json['items'] as List? ?? const [])) {
      final item = raw as Map<String, dynamic>;
      widget.items.add(
        ChecklistItem(
          item['id'] as String,
          item['text'] as String,
          done: item['done'] as bool? ?? false,
          group: item['group'] as String?,
        ),
      );
    }
    widget.metrics = _maps(json['metrics']);
    widget.events = _maps(json['events']);
    widget.agendaView = json['agendaView'] as String? ?? 'upcoming';
    final refresh = json['refreshSeconds'] as int?;
    widget.refreshEvery = refresh == null ? null : Duration(seconds: refresh);
    return widget;
  }

  static List<Map<String, Object?>> _maps(Object? raw) => <Map<String, Object?>>[
    for (final entry in (raw as List? ?? const []))
      Map<String, Object?>.from(entry as Map),
  ];

  bool isStale(DateTime now) =>
      refreshEvery != null && now.difference(updatedAt) > refreshEvery! * 2;

  String get homeDocumentId => 'widget-$id';
  String get viewDocumentId => 'view-$id';

  /// The home-screen widget: at most three components.
  Map<String, Object?> homeDocument(DateTime now) => <String, Object?>{
    'documentId': homeDocumentId,
    'space': 'glance',
    'blocks': _homeBlocks(now),
    if (kind == WidgetKind.checklist && items.any((i) => i.done))
      'menuItems': [
        <String, Object>{'id': 'clear-done', 'label': 'Clear checked'},
      ],
  };

  String _heading(String detail, DateTime now) => [
    title,
    if (detail.isNotEmpty) detail,
    if (isStale(now)) 'stale ${_clock(updatedAt)}',
  ].join(' · ');

  List<Map<String, Object?>> _homeBlocks(DateTime now) {
    switch (kind) {
      case WidgetKind.checklist:
        final open = [for (final i in items) if (!i.done) i];
        final ordered = [...open, for (final i in items) if (i.done) i];
        final fits = ordered.length <= homeListRows + 1;
        final shown = ordered.take(fits ? homeListRows + 1 : homeListRows);
        final lines = <String>[
          for (final i in shown) homeLine('${i.done ? '●' : '○'} ${i.text}'),
          if (!fits) '+${ordered.length - homeListRows} more',
          if (ordered.isEmpty) 'Nothing on this list',
        ];
        return [
          _header(
            homeLine(
              _heading(items.isEmpty ? '' : '${open.length} left', now),
            ),
          ),
          _text('rows', clipUtf8(lines.join('\n'), maximumBodyBytes)),
        ];
      case WidgetKind.stats:
        final head = metrics.isEmpty ? null : metrics.first;
        final rest = metrics.skip(1).take(3).toList();
        return [
          _header(_heading('as of ${_clock(updatedAt)}', now)),
          if (head == null)
            _text('rows', 'No data yet')
          else
            <String, Object?>{
              'id': 'hero',
              'type': 'stat',
              'props': <String, Object?>{
                'label': '${head['label']}',
                if (_isCurrency(head))
                  'value': _metricValue(head)
                else ...{
                  'value': '${head['value']}',
                  if (head['unit'] != null) 'unit': '${head['unit']}',
                },
                if (head['delta'] != null) 'delta': '${head['delta']}',
                if (_trend(head).length >= 2) 'trend': _trend(head),
              },
            },
          if (rest.isNotEmpty)
            <String, Object?>{
              'id': 'more',
              'type': 'keyValue',
              'props': <String, Object?>{
                'entries': [
                  for (final m in rest)
                    <String, Object>{
                      'label': '${m['label']}',
                      'value': _metricValue(m),
                    },
                ],
              },
            },
        ];
      case WidgetKind.agenda:
        return agendaView == 'day' ? _dayBlocks(now) : _upcomingBlocks(now);
    }
  }

  List<(DateTime, DateTime, Map<String, Object?>)> _timed() {
    final out = <(DateTime, DateTime, Map<String, Object?>)>[];
    for (final event in events) {
      final start = DateTime.tryParse('${event['start']}')?.toLocal();
      if (start == null) {
        continue;
      }
      final end =
          DateTime.tryParse('${event['end']}')?.toLocal() ??
          start.add(const Duration(minutes: 30));
      out.add((start, end, event));
    }
    out.sort((a, b) => a.$1.compareTo(b.$1));
    return out;
  }

  List<Map<String, Object?>> _dayBlocks(DateTime now) {
    final today = [
      for (final e in _timed())
        if (_sameDay(e.$1, now)) e,
    ];
    final remaining = [for (final e in today) if (e.$2.isAfter(now)) e];
    final shown = remaining.length > 3 ? 2 : 3;
    final lines = <String>[
      for (final e in remaining.take(shown))
        homeLine(
          '${e.$1.isAfter(now) ? '○' : '▶'} ${_clock(e.$1)} ${e.$3['title']}',
        ),
      if (remaining.length > shown) '+${remaining.length - shown} more',
      if (remaining.isEmpty) 'Nothing else today',
    ];
    var first = 8.0;
    var last = 18.0;
    final blocks = <Map<String, Object>>[];
    for (final e in today.take(12)) {
      final start = e.$1.hour + e.$1.minute / 60;
      final end = _sameDay(e.$2, now) ? e.$2.hour + e.$2.minute / 60 : 24.0;
      if (end <= start) {
        continue;
      }
      if (start < first) first = start.floorToDouble();
      if (end > last) last = end.ceilToDouble();
      blocks.add(<String, Object>{
        'start': start,
        'end': end,
        'label': clipUtf8('${e.$3['title']}', 24),
        if (!e.$1.isAfter(now) && e.$2.isAfter(now)) 'emphasis': 'focus',
      });
    }
    final hour = now.hour + now.minute / 60;
    return [
      _header(_heading('today', now)),
      if (blocks.isNotEmpty)
        <String, Object?>{
          'id': 'day',
          'type': 'daystrip',
          'props': <String, Object?>{
            'range': [first, last],
            'blocks': blocks,
            if (hour >= first && hour <= last) 'now': hour,
          },
        },
      _text('rows', lines.join('\n')),
    ];
  }

  List<Map<String, Object?>> _upcomingBlocks(DateTime now) {
    final next = [for (final e in _timed()) if (e.$2.isAfter(now)) e];
    final lines = <String>[
      for (final e in next.take(homeListRows))
        homeLine('${_day(e.$1, now)} ${_clock(e.$1)} ${e.$3['title']}'),
      if (next.length > homeListRows) '+${next.length - homeListRows} more',
      if (next.isEmpty) 'Nothing coming up',
    ];
    return [
      _header(_heading('', now)),
      _text('rows', clipUtf8(lines.join('\n'), maximumBodyBytes)),
    ];
  }

  /// The full view opened from the home screen or by voice. Checklist rows
  /// are selectable so a tap can check them off.
  Map<String, Object?> viewDocument(DateTime now) {
    final blocks = <Map<String, Object?>>[];
    switch (kind) {
      case WidgetKind.checklist:
        blocks.add(_header(_heading('tap to check', now)));
        if (items.isEmpty) {
          blocks.add(_text('rows', 'Nothing on this list'));
        } else {
          final ordered = [
            for (final i in items) if (!i.done) i,
            for (final i in items) if (i.done) i,
          ].take(32);
          blocks.add(<String, Object?>{
            'id': 'items',
            'type': 'list',
            'props': <String, Object?>{
              'items': [
                for (final i in ordered)
                  <String, Object>{
                    'itemId': i.id,
                    'text': clipUtf8(
                      '${i.done ? '●' : '○'} ${i.text}'
                      '${i.group == null ? '' : ' · ${i.group}'}',
                      60,
                    ),
                  },
              ],
            },
          });
        }
      case WidgetKind.stats:
        blocks.add(_header(_heading('as of ${_clock(updatedAt)}', now)));
        for (var i = 0; i < metrics.length && i < 6; i++) {
          final m = metrics[i];
          final trend = _trend(m);
          blocks.add(
            _text(
              'm$i',
              '${m['label']}: ${_metricValue(m)}'
                  '${m['delta'] == null ? '' : '  ${m['delta']}'}',
            ),
          );
          if (i == 0 && trend.length >= 3) {
            blocks.add(<String, Object?>{
              'id': 'trend',
              'type': 'spark',
              'props': <String, Object?>{'series': trend},
            });
          }
        }
      case WidgetKind.agenda:
        blocks.add(_header(_heading('', now)));
        final lines = <String>[
          for (final e in _timed())
            if (e.$2.isAfter(now) || _sameDay(e.$1, now))
              '${_day(e.$1, now)} ${_clock(e.$1)}-${_clock(e.$2)}  '
                  '${e.$3['title']}'
                  '${e.$3['place'] == null ? '' : ' · ${e.$3['place']}'}',
        ];
        blocks.add(
          _text(
            'rows',
            clipUtf8(
              lines.isEmpty ? 'Nothing scheduled' : lines.join('\n'),
              maximumBodyBytes,
            ),
          ),
        );
    }
    return <String, Object?>{
      'documentId': viewDocumentId,
      'space': 'focus',
      'ttl': 300,
      'blocks': blocks,
    };
  }

  /// A plain-text summary for the agent's context.
  String describe() {
    switch (kind) {
      case WidgetKind.checklist:
        return '$id (checklist "$title"): ${items.isEmpty ? 'empty' : items.map((i) => '${i.done ? '[x]' : '[ ]'} ${i.text}${i.group == null ? '' : ' (${i.group})'}').join('; ')}';
      case WidgetKind.stats:
        return '$id (stats "$title"): ${metrics.map((m) => '${m['label']}=${_metricValue(m)}').join('; ')}';
      case WidgetKind.agenda:
        return '$id (agenda "$title", $agendaView): ${events.map((e) => '${e['start']} ${e['title']}').join('; ')}';
    }
  }

  static Map<String, Object?> _header(String title) => <String, Object?>{
    'id': 'head',
    'type': 'header',
    'props': <String, Object?>{'title': clipUtf8(title, 60)},
  };

  static Map<String, Object?> _text(String id, String text) =>
      <String, Object?>{
        'id': id,
        'type': 'text',
        'props': <String, Object?>{'text': text},
      };

  static List<double> _trend(Map<String, Object?> metric) => <double>[
    for (final v in (metric['trend'] as List? ?? const []))
      if (v is num) v.toDouble(),
  ];

  static String _metricValue(Map<String, Object?> m) {
    final unit = m['unit'] == null ? '' : '${m['unit']}';
    final value = '${m['value']}';
    return _isCurrency(m) ? '$unit$value' : '$value$unit';
  }

  static bool _isCurrency(Map<String, Object?> m) =>
      const {r'$', '€', '£', '¥'}.contains('${m['unit']}');

  static String _clock(DateTime t) =>
      '${t.hour.toString().padLeft(2, '0')}:'
      '${t.minute.toString().padLeft(2, '0')}';

  static bool _sameDay(DateTime a, DateTime b) =>
      a.year == b.year && a.month == b.month && a.day == b.day;

  static String _day(DateTime t, DateTime now) {
    if (_sameDay(t, now)) {
      return 'Today';
    }
    if (_sameDay(t, now.add(const Duration(days: 1)))) {
      return 'Tmrw';
    }
    const names = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
    return t.difference(now).inDays < 6
        ? names[t.weekday - 1]
        : '${t.month}/${t.day}';
  }
}

/// The widget collection, saved as one JSON file.
final class WidgetStore {
  WidgetStore([this.file]) {
    final source = file;
    if (source != null && source.existsSync()) {
      final json = jsonDecode(source.readAsStringSync()) as List;
      for (final raw in json) {
        final widget = HudWidgetState.fromJson(raw as Map<String, dynamic>);
        widgets[widget.id] = widget;
      }
    }
  }

  /// The phone allows eight widgets per server.
  static const int maximumWidgets = 8;

  final File? file;
  final Map<String, HudWidgetState> widgets = <String, HudWidgetState>{};

  static String slug(String name) {
    final out = name
        .toLowerCase()
        .replaceAll(RegExp(r'\bwidget\b|\bmy\b|\bthe\b'), ' ')
        .replaceAll(RegExp('[^a-z0-9]+'), '-')
        .replaceAll(RegExp(r'^-+|-+$'), '');
    final safe = out.isEmpty ? 'widget' : out;
    return safe.length > 32 ? safe.substring(0, 32) : safe;
  }

  /// Finds a widget by id or title, loosely: "shopping" finds
  /// "shopping-list".
  HudWidgetState? find(String name) {
    final key = slug(name);
    final exact = widgets[key];
    if (exact != null) {
      return exact;
    }
    final near = [
      for (final w in widgets.values)
        if (w.id.contains(key) ||
            key.contains(w.id) ||
            slug(w.title) == key)
          w,
    ];
    return near.length == 1 ? near.single : null;
  }

  HudWidgetState obtain(String name, WidgetKind kind, {String? title}) {
    final existing = find(name);
    if (existing != null) {
      if (existing.kind != kind) {
        throw StateError(
          '"${existing.id}" is a ${existing.kind.name} widget, '
          'not ${kind.name}.',
        );
      }
      return existing;
    }
    if (widgets.length >= maximumWidgets) {
      throw StateError('There are already $maximumWidgets widgets.');
    }
    final id = slug(name);
    final words = id.split('-').join(' ');
    final widget = HudWidgetState(
      id: id,
      title: title ?? '${words[0].toUpperCase()}${words.substring(1)}',
      kind: kind,
    );
    return widgets[id] = widget;
  }

  void save() {
    final target = file;
    if (target == null) {
      return;
    }
    target.parent.createSync(recursive: true);
    final part = File('${target.path}.part')
      ..writeAsStringSync(
        jsonEncode([for (final w in widgets.values) w.toJson()]),
      );
    part.renameSync(target.path);
  }
}
