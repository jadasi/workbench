/// Data feeds that keep a widget current without asking a model. Only a
/// person can add one, by editing `sources.json`; no agent tool can, because
/// a source is a command this computer runs.
///
/// ```json
/// [{"widget": "store", "kind": "stats", "title": "Store",
///   "command": ["node", "shopify_stats.mjs"], "everySeconds": 300}]
/// ```
///
/// The command prints `{"metrics": [...]}` or `{"events": [...]}`.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'tools.dart';
import 'widgets.dart';

final class WidgetSources {
  WidgetSources(this.glasses, this.directory, {this.log});

  final Glasses glasses;
  final Directory directory;
  final void Function(String line)? log;
  final List<Timer> _timers = <Timer>[];

  Future<void> start() async {
    final file = File('${directory.path}/sources.json');
    if (!file.existsSync()) {
      return;
    }
    for (final raw in jsonDecode(file.readAsStringSync()) as List) {
      final source = raw as Map<String, dynamic>;
      final seconds = source['everySeconds'] as int? ?? 300;
      final every = Duration(seconds: seconds < 10 ? 10 : seconds);
      var running = false;
      Future<void> tick() async {
        if (running) return;
        running = true;
        try {
          await poll(source, every);
        } on Object catch (e) {
          // The widget keeps its last data and turns stale.
          log?.call(
            'source_failed widget=${source['widget']} error=${e.runtimeType}',
          );
          final widget = glasses.widgets.find('${source['widget']}');
          if (widget != null && widget.isStale(DateTime.now())) {
            await glasses.publish(widget);
          }
        } finally {
          running = false;
        }
      }

      _timers.add(Timer.periodic(every, (_) => tick()));
      await tick();
    }
  }

  Future<void> poll(Map<String, dynamic> source, Duration every) async {
    final command = (source['command'] as List).cast<String>();
    final result = await Process.run(
      command.first,
      command.sublist(1),
      workingDirectory: directory.path,
    ).timeout(const Duration(seconds: 60));
    if (result.exitCode != 0) {
      throw ProcessException(command.first, const [], 'exit', result.exitCode);
    }
    final data = jsonDecode('${result.stdout}') as Map<String, dynamic>;
    final kind = WidgetKind.values.byName(source['kind'] as String);
    final widget = glasses.widgets.obtain(
      '${source['widget']}',
      kind,
      title: source['title'] as String?,
    );
    List<Map<String, Object?>> rows(String key) => <Map<String, Object?>>[
      for (final r in data[key] as List) Map<String, Object?>.from(r as Map),
    ];
    if (kind == WidgetKind.stats) {
      widget.metrics = rows('metrics');
    } else if (kind == WidgetKind.agenda) {
      widget.events = rows('events');
      widget.agendaView = source['view'] == 'day' ? 'day' : 'upcoming';
    }
    widget
      ..refreshEvery = every
      ..updatedAt = DateTime.now();
    glasses.widgets.save();
    await glasses.publish(widget);
  }

  void stop() {
    for (final timer in _timers) {
      timer.cancel();
    }
    _timers.clear();
  }
}
