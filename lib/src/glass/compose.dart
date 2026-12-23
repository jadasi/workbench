/// The phone's own short-lived notice about what the wearer just said: the
/// draft on its way to an agent, or the answer to a local command.
///
/// Speech appears on the glasses only when it is addressed to an agent. The
/// notice yields to any agent surface, and never covers a decision or an
/// alert.
///
/// Pure Dart, no Flutter imports.
library;

import 'hud_document.dart';

const String composeDocumentId = 'compose';

/// Longest quote of the wearer's words; the rest is cut.
const int composeQuoteRunes = 240;

HudDocument composeDocument({
  required String title,
  String? quote,
  required Duration ttl,
  required String nonce,
}) {
  var words = quote?.trim() ?? '';
  if (words.runes.length > composeQuoteRunes) {
    words = '${String.fromCharCodes(words.runes.take(composeQuoteRunes))}…';
  }
  return HudDocument(
    documentId: composeDocumentId,
    space: HudSpace.focus,
    ttl: ttl,
    nonce: nonce,
    wake: true,
    blocks: <HudBlock>[
      HudHeaderBlock(
        elementId: HudElementId.parse('compose-title'),
        title: title,
      ),
      if (words.isNotEmpty)
        HudTextBlock(
          elementId: HudElementId.parse('compose-words'),
          text: words,
        ),
    ],
  );
}
