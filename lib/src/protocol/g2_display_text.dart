import 'dart:convert';

/// Conservative firmware text boundary; phone records retain the original text.
const g2DisplayMaximumBytes = 2000;

/// Punctuation and symbols verified to render in firmware text on 2.5.0.14
/// (CALIBRATION.md design probe P13, 2026-12-18). Everything outside this
/// set, the ASCII letters and digits, newline, and space is replaced by a
/// space. `✓` failed P13 and stays out; untested ASCII (`< > [ ] { } \ ^ `
/// `|`) stays out until probed.
const String g2VerifiedDisplaySymbols =
    '.,:;?!%-/()\'"+@#&*=_~\$●○▶▷…×–—°±€·';

final Set<int> _verifiedSymbolRunes = g2VerifiedDisplaySymbols.runes.toSet();

/// Whether firmware text keeps [rune] verbatim.
bool g2DisplayKeepsRune(int rune) =>
    rune == 10 ||
    rune == 32 ||
    (rune >= 48 && rune <= 57) ||
    (rune >= 65 && rune <= 90) ||
    (rune >= 97 && rune <= 122) ||
    _verifiedSymbolRunes.contains(rune);

String sanitizeG2DisplayText(String value) {
  final result = StringBuffer();
  var bytes = 0;
  for (final rune in value.runes) {
    final String piece;
    if (g2DisplayKeepsRune(rune)) {
      piece = String.fromCharCode(rune);
    } else if (rune == 9 || rune == 13) {
      piece = ' ';
    } else if (rune < 32 ||
        rune == 127 ||
        (rune >= 0x200b && rune <= 0x200f) ||
        (rune >= 0x202a && rune <= 0x202e) ||
        (rune >= 0x2066 && rune <= 0x2069)) {
      continue;
    } else {
      // Keep word boundaries without sending unverified or replacement glyphs.
      piece = ' ';
    }
    // Verified symbols are multi-byte UTF-8, so the firmware cap counts
    // bytes; a symbol is never split.
    final pieceBytes = utf8.encode(piece).length;
    if (bytes + pieceBytes > g2DisplayMaximumBytes) break;
    result.write(piece);
    bytes += pieceBytes;
  }
  final safe = result.toString();
  // A zero-length update is a firmware no-op. Clear stale text when filtering
  // removes every visible character, while retaining intentional line layout.
  return safe.trim().isEmpty ? '\n' : safe;
}
