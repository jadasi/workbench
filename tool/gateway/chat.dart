/// The agent's written replies on the glasses.
library;

import 'phone_link.dart';

/// Exchanges kept on the chat surface; older ones live in the phone's
/// Messages tab.
const int chatHistory = 4;

const String chatDocumentId = 'chat';

final class Exchange {
  Exchange(this.said, [this.reply]);

  final String said;
  String? reply;
}

/// One agent's conversation as a scrollable focus document: the newest reply
/// first, then what was asked, then earlier turns on later pages.
Map<String, Object?> chatDocument(String agent, List<Exchange> history) {
  final newest = history.last;
  var budget = maximumBodyBytes;
  final blocks = <Map<String, Object?>>[
    <String, Object?>{
      'id': 'head',
      'type': 'header',
      'props': <String, Object?>{
        'title': newest.reply == null ? '$agent · thinking' : agent,
      },
    },
  ];
  void add(String id, String text, {bool dim = false}) {
    if (budget < 40 || text.trim().isEmpty) {
      return;
    }
    final clipped = clipUtf8(text.trim(), budget);
    budget -= clipped.length;
    blocks.add(<String, Object?>{
      'id': id,
      'type': 'text',
      'props': <String, Object?>{
        'text': clipped,
        if (dim) 'style': 'caption',
      },
    });
  }

  add('reply', newest.reply ?? '…');
  add('said', '> ${newest.said}', dim: true);
  var index = 0;
  for (final old in history.reversed.skip(1).take(chatHistory - 1)) {
    add('a$index', old.reply ?? '', dim: false);
    add('q$index', '> ${old.said}', dim: true);
    index++;
  }
  return <String, Object?>{
    'documentId': chatDocumentId,
    'space': 'focus',
    'ttl': newest.reply == null ? 90 : 120,
    'blocks': blocks,
  };
}

/// Strips the markdown a model writes out of habit; the display draws none.
String plainText(String markdown) => markdown
    .replaceAll(RegExp(r'```[a-z]*\n?'), '')
    .replaceAll(RegExp(r'\*\*|__|`'), '')
    .replaceAll(RegExp(r'^#{1,6}\s+', multiLine: true), '')
    .replaceAllMapped(
      RegExp(r'\[([^\]]+)\]\([^)]+\)'),
      (m) => m.group(1)!,
    )
    .replaceAll(RegExp(r'^\s*[-*]\s+', multiLine: true), '• ')
    .replaceAll(RegExp(r'\n{3,}'), '\n\n')
    .trim();
