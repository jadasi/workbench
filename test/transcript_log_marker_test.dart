import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:even_g2_r1_poc/src/audio/transcript_log_marker.dart';

void main() {
  const fixture =
      'Work Bench audio safety check number seven. The glasses should transcribe every word.';

  test('final marker reports only segment and length for real speech', () {
    const phrase = 'synthetic test words';
    final marker = finalTranscriptLogMarker(segmentId: 's1', text: phrase);

    expect(marker, '[WorkBench][Transcript][FINAL] segment=s1 chars=20');
    expect(marker, isNot(contains('text=')));
    expect(marker, isNot(contains('synthetic')));
    expect(marker, isNot(contains('words')));
  });

  test('final marker carries text only for the exact Kokoro fixture', () {
    expect(
      finalTranscriptLogMarker(segmentId: 's2', text: fixture),
      '[WorkBench][Transcript][FINAL] segment=s2 chars=${fixture.length} '
      'text=$fixture',
    );

    final withPrivateTail = finalTranscriptLogMarker(
      segmentId: 's3',
      text: '$fixture Additional private words.',
    );
    expect(withPrivateTail, isNot(contains('text=')));
    expect(withPrivateTail, isNot(contains('private')));
  });

  test('only the formatter may write the final transcript marker', () {
    final offenders = <String>[];
    for (final entity in Directory('lib').listSync(recursive: true)) {
      if (entity is! File || !entity.path.endsWith('.dart')) continue;
      if (entity.path.endsWith('transcript_log_marker.dart')) continue;
      if (entity.readAsStringSync().contains('[Transcript][FINAL]')) {
        offenders.add(entity.path);
      }
    }
    expect(offenders, isEmpty);
  });
}
