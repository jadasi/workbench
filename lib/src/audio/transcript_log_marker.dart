import 'moss_audio.dart';

/// Builds the structured final-transcript marker for the Android log.
///
/// The marker always carries the segment ID and the character count and never
/// anything else derived from the content. The text is appended only when it is
/// the explicit public Kokoro test fixture, so physical audio validation can
/// still score that one fixed phrase while real speech never reaches the log.
String finalTranscriptLogMarker({
  required String segmentId,
  required String text,
}) {
  final marker =
      '[WorkBench][Transcript][FINAL] segment=$segmentId chars=${text.length}';
  return isMossKokoroFixture(text) ? '$marker text=$text' : marker;
}
