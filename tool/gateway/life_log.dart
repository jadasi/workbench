/// Speech the wearer chose to share with this server, one JSON line per
/// segment, one file per day.
library;

import 'dart:convert';
import 'dart:io';

final class Utterance {
  const Utterance(this.at, this.text, {this.source = 'glasses'});

  final DateTime at;
  final String text;
  final String source;

  Map<String, Object> toJson() => <String, Object>{
    'at': at.toUtc().toIso8601String(),
    'text': text,
    'source': source,
  };

  static Utterance? tryParse(String line) {
    try {
      final json = jsonDecode(line) as Map<String, dynamic>;
      return Utterance(
        DateTime.parse(json['at'] as String).toLocal(),
        json['text'] as String,
        source: json['source'] as String? ?? 'glasses',
      );
    } on Object {
      return null;
    }
  }
}

final class LifeLog {
  LifeLog([this.directory]);

  /// Null keeps the log in memory only.
  final Directory? directory;
  final List<Utterance> _memory = <Utterance>[];
  bool _loaded = false;

  /// Silence longer than this separates two conversations.
  static const Duration conversationGap = Duration(seconds: 90);

  void _load() {
    if (_loaded) {
      return;
    }
    _loaded = true;
    final dir = directory;
    if (dir == null || !dir.existsSync()) {
      return;
    }
    final files = dir
        .listSync()
        .whereType<File>()
        .where((f) => f.path.endsWith('.jsonl'))
        .toList()
      ..sort((a, b) => a.path.compareTo(b.path));
    for (final file in files) {
      for (final line in file.readAsLinesSync()) {
        final entry = Utterance.tryParse(line);
        if (entry != null) {
          _memory.add(entry);
        }
      }
    }
    _memory.sort((a, b) => a.at.compareTo(b.at));
  }

  File? _fileFor(DateTime at) {
    final dir = directory;
    if (dir == null) {
      return null;
    }
    final day = at.toUtc().toIso8601String().substring(0, 10);
    return File('${dir.path}/$day.jsonl');
  }

  void add(Utterance entry) {
    _load();
    _memory.add(entry);
    final file = _fileFor(entry.at);
    if (file != null) {
      file.parent.createSync(recursive: true);
      file.writeAsStringSync(
        '${jsonEncode(entry.toJson())}\n',
        mode: FileMode.append,
      );
    }
  }

  List<Utterance> since(Duration window, {DateTime? now}) {
    _load();
    final cut = (now ?? DateTime.now()).subtract(window);
    return [for (final u in _memory) if (u.at.isAfter(cut)) u];
  }

  List<Utterance> search(String query, {int limit = 40}) {
    _load();
    final needle = query.toLowerCase();
    final hits = [
      for (final u in _memory)
        if (u.text.toLowerCase().contains(needle)) u,
    ];
    return hits.length > limit ? hits.sublist(hits.length - limit) : hits;
  }

  /// The most recent run of speech with no gap longer than
  /// [conversationGap]; [skip] steps back to earlier conversations.
  List<Utterance> conversation({int skip = 0}) {
    _load();
    var end = _memory.length;
    for (var index = 0; end > 0; index++) {
      var start = end - 1;
      while (start > 0 &&
          _memory[start].at.difference(_memory[start - 1].at) <=
              conversationGap) {
        start--;
      }
      if (index == skip) {
        return _memory.sublist(start, end);
      }
      end = start;
    }
    return const <Utterance>[];
  }

  /// Forgets everything said at or after [cut]. Only the phone, on the
  /// wearer's instruction, calls this; it is not an agent tool.
  int purgeSince(DateTime cut) {
    _load();
    final doomed = [for (final u in _memory) if (!u.at.isBefore(cut)) u];
    if (doomed.isEmpty) {
      return 0;
    }
    _memory.removeWhere((u) => !u.at.isBefore(cut));
    final days = <String, DateTime>{
      for (final u in doomed)
        u.at.toUtc().toIso8601String().substring(0, 10): u.at,
    };
    for (final entry in days.entries) {
      final file = _fileFor(entry.value);
      if (file == null) {
        continue;
      }
      final keep = [
        for (final u in _memory)
          if (u.at.toUtc().toIso8601String().startsWith(entry.key))
            jsonEncode(u.toJson()),
      ];
      if (keep.isEmpty) {
        if (file.existsSync()) file.deleteSync();
      } else {
        file.writeAsStringSync('${keep.join('\n')}\n');
      }
    }
    return doomed.length;
  }
}
