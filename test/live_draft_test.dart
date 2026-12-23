import 'dart:typed_data';

import 'package:even_g2_r1_poc/src/audio/live_draft.dart';
import 'package:even_g2_r1_poc/src/glass/hud_preferences.dart';
import 'package:flutter_test/flutter_test.dart';

/// [seconds] of silent 16 kHz PCM.
Uint8List _pcm(double seconds) => Uint8List((seconds * 32000).round());

void main() {
  test('a draft is due after each second of new audio', () {
    final buffer = VadDraftBuffer()..begin();
    buffer.add(_pcm(0.6));
    expect(buffer.takeDue(), isNull);
    buffer.add(_pcm(0.6));
    expect(buffer.takeDue(), hasLength(_pcm(1.2).length));
    buffer.add(_pcm(0.5));
    expect(buffer.takeDue(), isNull);
    buffer.add(_pcm(0.5));
    expect(buffer.takeDue(), hasLength(_pcm(2.2).length));
  });

  test('long or stopped utterances are not drafted', () {
    final long = VadDraftBuffer()..begin();
    long.add(_pcm(16));
    expect(long.takeDue(), isNull);
    expect(long.active, isFalse);

    final stopped = VadDraftBuffer()
      ..begin()
      ..stop();
    stopped.add(_pcm(2));
    expect(stopped.takeDue(), isNull);
  });

  test('speech for nobody is given up on after a few drafts', () {
    expect(liveDraftExhausted(_pcm(1).length), isFalse);
    expect(liveDraftExhausted(_pcm(3).length), isTrue);
  });

  test('turning live words off survives a restart', () {
    expect(HudPreferences().liveDrafts, isTrue);
    final off = HudPreferences()..liveDrafts = false;
    expect((HudPreferences()..load(off.encode())).liveDrafts, isFalse);
  });
}
