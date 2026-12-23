/// Timers and reminders. The gateway keeps them because a phone widget
/// cannot tick and a model does not stay running.
library;

import 'dart:convert';
import 'dart:io';

/// A reminder the glasses never showed is dropped this long after it was due.
const Duration reminderGiveUp = Duration(hours: 1);

/// Wait between attempts while the glasses cannot show a due reminder.
const Duration reminderRetry = Duration(seconds: 30);

const int maximumReminders = 50;

final class Reminder {
  Reminder(this.id, this.text, this.at, {this.announced = false});

  final String id;
  final String text;
  final DateTime at;

  /// The phone's Messages tab already has it.
  bool announced;

  /// Not persisted: a restart may try again at once.
  DateTime? retryAt;

  Map<String, Object?> toJson() => <String, Object?>{
    'id': id,
    'text': text,
    'at': at.toIso8601String(),
    if (announced) 'announced': true,
  };
}

final class ReminderStore {
  /// A null [file] keeps them in memory, for tests.
  ReminderStore(this.file) {
    final source = file;
    if (source == null || !source.existsSync()) {
      return;
    }
    try {
      for (final raw in jsonDecode(source.readAsStringSync()) as List) {
        final entry = raw as Map<String, dynamic>;
        pending.add(
          Reminder(
            entry['id'] as String,
            entry['text'] as String,
            DateTime.parse(entry['at'] as String),
            announced: entry['announced'] == true,
          ),
        );
      }
    } on Object {
      // Keep the unreadable file for the owner instead of overwriting it.
      source.renameSync('${source.path}.unreadable');
      pending.clear();
    }
  }

  final File? file;
  final List<Reminder> pending = <Reminder>[];
  int _serial = 0;

  Reminder? add(String text, DateTime at) {
    if (pending.length >= maximumReminders) {
      return null;
    }
    final reminder = Reminder(
      'r${DateTime.now().millisecondsSinceEpoch}-${++_serial}',
      text,
      at,
    );
    pending
      ..add(reminder)
      ..sort((a, b) => a.at.compareTo(b.at));
    save();
    return reminder;
  }

  void remove(Reminder reminder) {
    pending.remove(reminder);
    save();
  }

  /// Due now and not waiting to be retried.
  List<Reminder> due(DateTime now) => <Reminder>[
    for (final r in pending)
      if (!r.at.isAfter(now) && !(r.retryAt?.isAfter(now) ?? false)) r,
  ];

  void save() {
    file?.writeAsStringSync(
      jsonEncode([for (final r in pending) r.toJson()]),
      flush: true,
    );
  }

  String describe() => pending.isEmpty
      ? 'no reminders'
      : pending
            .map(
              (r) => '${r.at.toIso8601String().substring(0, 16)} ${r.text}',
            )
            .join('\n');
}
