/// Local-only catalog telemetry (Phase D5, shell contract §5).
///
/// The catalog grows from use. This records counters, per contract
/// revision, of the component types agents render, the template names they
/// render, the lint codes that fire, and a few degradation events. It never
/// records content, documents, data, or ids; the only free-form key is a
/// template name (a lower-case slug the agent chose). Nothing leaves the
/// phone: the counters are app-private and shown on the Tools page.
///
/// Bounds, so a misbehaving agent cannot grow the file:
/// - at most [maxRevisions] revisions are kept (the oldest drop first),
/// - component and lint keys are checked against the known catalogs,
/// - at most [maxTemplateNames] distinct template names per revision (a new
///   name past the limit adds to `templateOverflow` instead),
/// - every counter saturates at [counterCap].
///
/// A promotion candidate is a template rendered in at least
/// [candidateSessions] distinct sessions. A session is one live
/// [HudSession] of an endpoint (a fresh `connection.ready`, or a new arbiter,
/// starts a new one); the session identity itself is never stored, only the
/// count of sessions in which each template was used.
///
/// Pure Dart, no Flutter imports.
library;

import 'dart:convert';

import 'hud_lint.dart';
import 'hud_wire.dart';

/// Degradation events counted next to lint codes.
const List<String> hudTelemetryEvents = <String>[
  'degraded',
  'rejected',
  'templateDisabled',
];

final Set<String> _lintCodes = <String>{
  for (final code in HudLintCode.values) code.wireName,
};

final class HudTelemetry {
  HudTelemetry({int? contractRevision, this.onChanged})
    : contractRevision = contractRevision ?? hudContractRevision;

  static const int maxRevisions = 4;
  static const int maxTemplateNames = 64;
  static const int counterCap = 1 << 30;
  static const int candidateSessions = 3;

  /// The revision new counts land under.
  final int contractRevision;

  /// Called after every counted change, so the owner can persist (debounced).
  void Function()? onChanged;

  final Map<int, _Revision> _revisions = <int, _Revision>{};

  /// `session|template` pairs already counted this process; bounded.
  final Set<String> _seenSessions = <String>{};

  _Revision get _current =>
      _revisions.putIfAbsent(contractRevision, () {
        while (_revisions.length >= maxRevisions) {
          final oldest = _revisions.keys.reduce((a, b) => a < b ? a : b);
          _revisions.remove(oldest);
        }
        return _Revision();
      });

  static int _bump(int value) => value >= counterCap ? counterCap : value + 1;

  void _count(Map<String, int> map, String key) {
    map[key] = _bump(map[key] ?? 0);
  }

  /// Counts the component types of one accepted document.
  void recordComponents(Iterable<String> types) {
    var changed = false;
    for (final type in types) {
      if (hudWireComponentTypes.contains(type)) {
        _count(_current.components, type);
        changed = true;
      }
    }
    if (changed) {
      onChanged?.call();
    }
  }

  /// Counts lint findings by wire code.
  void recordLint(Iterable<HudLintFinding> findings) {
    var changed = false;
    for (final finding in findings) {
      final code = finding.code.wireName;
      if (_lintCodes.contains(code)) {
        _count(_current.lint, code);
        changed = true;
      }
    }
    if (changed) {
      onChanged?.call();
    }
  }

  /// Counts one degradation event (`degraded`, `rejected`,
  /// `templateDisabled`).
  void recordEvent(String event) {
    if (!hudTelemetryEvents.contains(event)) {
      return;
    }
    _count(_current.events, event);
    onChanged?.call();
  }

  /// Counts one render of template [name]. [sessionKey] identifies the live
  /// session; the first render of a name in a session also counts a session.
  void recordTemplateRender(String name, {required String sessionKey}) {
    final revision = _current;
    var stat = revision.templates[name];
    if (stat == null) {
      if (revision.templates.length >= maxTemplateNames) {
        revision.templateOverflow = _bump(revision.templateOverflow);
        onChanged?.call();
        return;
      }
      stat = revision.templates[name] = _TemplateStat();
    }
    stat.renders = _bump(stat.renders);
    if (_seenSessions.add('$sessionKey|$name')) {
      stat.sessions = _bump(stat.sessions);
      while (_seenSessions.length > 256) {
        _seenSessions.remove(_seenSessions.first);
      }
    }
    onChanged?.call();
  }

  /// Templates used across at least [candidateSessions] sessions at the
  /// current revision, most used first.
  List<HudTemplateUsage> candidates() {
    final usage = <HudTemplateUsage>[
      for (final entry in _current.templates.entries)
        if (entry.value.sessions >= candidateSessions)
          HudTemplateUsage(
            name: entry.key,
            sessions: entry.value.sessions,
            renders: entry.value.renders,
          ),
    ]..sort((a, b) {
      final bySessions = b.sessions.compareTo(a.sessions);
      return bySessions != 0 ? bySessions : a.name.compareTo(b.name);
    });
    return usage;
  }

  /// Read-only counters for [revision] (or the current one), for the Tools
  /// page and tests.
  Map<String, Map<String, int>> countersFor([int? revision]) {
    final data = _revisions[revision ?? contractRevision];
    if (data == null) {
      return const <String, Map<String, int>>{};
    }
    return <String, Map<String, int>>{
      'components': Map<String, int>.of(data.components),
      'lint': Map<String, int>.of(data.lint),
      'events': Map<String, int>.of(data.events),
      'templates': <String, int>{
        for (final e in data.templates.entries) e.key: e.value.renders,
      },
    };
  }

  int templateOverflow([int? revision]) =>
      _revisions[revision ?? contractRevision]?.templateOverflow ?? 0;

  Iterable<int> get revisions => _revisions.keys;

  String encode() => jsonEncode(<String, Object?>{
    'version': 1,
    'revisions': <String, Object?>{
      for (final entry in _revisions.entries)
        '${entry.key}': entry.value.toJson(),
    },
  });

  /// Loads [text]; malformed input loads nothing and unknown keys drop.
  void load(String? text) {
    _revisions.clear();
    if (text == null || text.isEmpty || text.length > 256 * 1024) {
      return;
    }
    try {
      final root = jsonDecode(text);
      if (root is! Map || root['version'] != 1 || root['revisions'] is! Map) {
        return;
      }
      final entries = (root['revisions'] as Map).entries.toList()
        ..sort((a, b) => int.parse('${a.key}').compareTo(int.parse('${b.key}')));
      for (final entry in entries.reversed.take(maxRevisions)) {
        _revisions[int.parse('${entry.key}')] = _Revision.fromJson(entry.value);
      }
    } on Object {
      _revisions.clear();
    }
  }
}

/// One template's use, for the promotion-candidate list.
final class HudTemplateUsage {
  const HudTemplateUsage({
    required this.name,
    required this.sessions,
    required this.renders,
  });

  final String name;
  final int sessions;
  final int renders;
}

final class _TemplateStat {
  int renders = 0;
  int sessions = 0;
}

final class _Revision {
  final Map<String, int> components = <String, int>{};
  final Map<String, int> lint = <String, int>{};
  final Map<String, int> events = <String, int>{};
  final Map<String, _TemplateStat> templates = <String, _TemplateStat>{};
  int templateOverflow = 0;

  Map<String, Object?> toJson() => <String, Object?>{
    'components': components,
    'lint': lint,
    'events': events,
    'templates': <String, Object?>{
      for (final e in templates.entries)
        e.key: <String, int>{
          'renders': e.value.renders,
          'sessions': e.value.sessions,
        },
    },
    'templateOverflow': templateOverflow,
  };

  static _Revision fromJson(Object? raw) {
    final revision = _Revision();
    if (raw is! Map) {
      return revision;
    }
    void counters(Object? source, Map<String, int> into, bool Function(String) ok) {
      if (source is! Map) {
        return;
      }
      for (final e in source.entries) {
        final key = e.key;
        final value = e.value;
        if (key is String && ok(key) && value is int && value > 0) {
          into[key] = value > HudTelemetry.counterCap
              ? HudTelemetry.counterCap
              : value;
        }
      }
    }

    counters(raw['components'], revision.components, hudWireComponentTypes.contains);
    counters(raw['lint'], revision.lint, _lintCodes.contains);
    counters(raw['events'], revision.events, hudTelemetryEvents.contains);
    final templates = raw['templates'];
    if (templates is Map) {
      for (final e in templates.entries) {
        final key = e.key;
        final value = e.value;
        if (key is String &&
            RegExp(r'^[a-z][a-z0-9-]{0,31}$').hasMatch(key) &&
            value is Map &&
            revision.templates.length < HudTelemetry.maxTemplateNames) {
          final renders = value['renders'];
          final sessions = value['sessions'];
          revision.templates[key] = _TemplateStat()
            ..renders = renders is int && renders > 0
                ? renders.clamp(0, HudTelemetry.counterCap)
                : 0
            ..sessions = sessions is int && sessions > 0
                ? sessions.clamp(0, HudTelemetry.counterCap)
                : 0;
        }
      }
    }
    final overflow = raw['templateOverflow'];
    if (overflow is int && overflow > 0) {
      revision.templateOverflow = overflow.clamp(0, HudTelemetry.counterCap);
    }
    return revision;
  }
}
