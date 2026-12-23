/// Words shown while the wearer is still speaking.
///
/// A draft is a disposable decode of the utterance so far. It is never stored,
/// logged, routed, or allowed to delay the real transcription by more than the
/// one short decode already running.
library;

import 'dart:typed_data';

/// New audio between two drafts of one utterance.
const Duration liveDraftInterval = Duration(seconds: 1);

/// Longest utterance that is still drafted; a command opens far sooner.
const Duration liveDraftLimit = Duration(seconds: 15);

/// Speech that has not turned out to be for an agent by this length is not
/// drafted again, so ambient talk costs only a few short decodes.
const Duration liveDraftGiveUp = Duration(milliseconds: 2500);

const int _bytesPerSecond = 16000 * 2;

int _bytes(Duration duration) =>
    duration.inMilliseconds * _bytesPerSecond ~/ 1000;

/// Whether an unaddressed draft of [pcmBytes] was the last worth making.
bool liveDraftExhausted(int pcmBytes) => pcmBytes >= _bytes(liveDraftGiveUp);

/// Collects one utterance's 16 kHz PCM and says when a draft is due.
final class VadDraftBuffer {
  VadDraftBuffer({
    Duration interval = liveDraftInterval,
    Duration limit = liveDraftLimit,
  }) : _interval = _bytes(interval),
       _limit = _bytes(limit);

  final int _interval;
  final int _limit;
  final BytesBuilder _audio = BytesBuilder();
  int _drafted = 0;
  bool _active = false;

  bool get active => _active;

  void begin() {
    stop();
    _active = true;
  }

  void add(Uint8List pcm) {
    if (!_active) {
      return;
    }
    _audio.add(pcm);
    if (_audio.length > _limit) {
      stop();
    }
  }

  /// The utterance so far, when another [liveDraftInterval] has arrived.
  Uint8List? takeDue() {
    if (!_active || _audio.length - _drafted < _interval) {
      return null;
    }
    _drafted = _audio.length;
    return _audio.toBytes();
  }

  void stop() {
    _active = false;
    _drafted = 0;
    _audio.clear();
  }
}
