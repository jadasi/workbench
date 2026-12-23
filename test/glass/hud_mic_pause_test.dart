import 'package:even_g2_r1_poc/src/glass/hud_document.dart';
import 'package:even_g2_r1_poc/src/glass/hud_preferences.dart';
import 'package:even_g2_r1_poc/src/glass/seed.dart';
import 'package:even_g2_r1_poc/src/websocket/speech_sharing.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('a pause is heard only as a whole command', () {
    for (final said in <String>[
      'Hey hermes, stop listening',
      'Hey hermes, mute the mics.',
      'Hey hermes pause mic',
    ]) {
      expect(
        parseLocalSpeechCommand(said, agent: 'hermes'),
        isA<PauseListening>(),
        reason: said,
      );
    }
    expect(
      parseLocalSpeechCommand(
        'Hey hermes, how do I stop listening to that podcast',
        agent: 'hermes',
      ),
      isNull,
    );
  });

  test('a pause survives a restart', () {
    final preferences = HudPreferences()..micsPaused = true;
    final restored = HudPreferences()..load(preferences.encode());
    expect(restored.micsPaused, isTrue);
  });

  test('the home screen says the mics are paused', () {
    final document = seedDocument(
      snapshot: SeedSnapshot(
        now: DateTime(2026, 1, 1, 9),
        glassesConnected: true,
        ringConnected: false,
        phoneReady: true,
        capturing: true,
        micsPaused: true,
        agentsConnected: 1,
        decisionsQueued: 0,
      ),
      nonce: 'seed-1',
    );
    expect(
      document.blocks.whereType<HudTextBlock>().first.text,
      contains('Mics paused'),
    );
  });
}
