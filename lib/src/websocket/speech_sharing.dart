/// What happens to speech that is not a command to an agent, and the few
/// commands the phone answers itself.
///
/// Nothing here runs for restored jobs: the caller passes live speech only.
/// Nothing leaves the phone unless the wearer turned it on for that server.
library;

import '../glass/hud_preferences.dart';
import 'voice_websocket_client.dart' show AgentTranscriptRoute;
import 'voice_websocket_connections.dart';

/// A request about the wearer's own privacy. The phone acts on it and no
/// agent sees it.
sealed class LocalSpeechCommand {
  const LocalSpeechCommand();
}

final class OffTheRecord extends LocalSpeechCommand {
  const OffTheRecord();
}

final class OnTheRecord extends LocalSpeechCommand {
  const OnTheRecord();
}

/// Stop listening altogether. There is no spoken way back: the wearer
/// resumes from the hold menu or the phone.
final class PauseListening extends LocalSpeechCommand {
  const PauseListening();
}

final class ForgetRecent extends LocalSpeechCommand {
  const ForgetRecent(this.window);

  final Duration window;
}

const Map<String, int> _numbers = <String, int>{
  'a': 1,
  'an': 1,
  'one': 1,
  'two': 2,
  'three': 3,
  'four': 4,
  'five': 5,
  'ten': 10,
  'fifteen': 15,
  'twenty': 20,
  'thirty': 30,
  'forty five': 45,
  'sixty': 60,
};

/// Parses a routed utterance, with or without its "Hey [agent]" opening.
/// Only a whole utterance matches, so "remind me to go back on the record
/// store" reaches the agent.
LocalSpeechCommand? parseLocalSpeechCommand(String message, {String? agent}) {
  final said = message
      .toLowerCase()
      .replaceFirst(
        RegExp(
          '^\\W*(hey\\W+)?'
          '${agent == null ? '' : '(${RegExp.escape(agent.toLowerCase())}\\W+)?'}',
        ),
        '',
      )
      .replaceAll(RegExp('[^a-z0-9 ]'), ' ')
      .replaceAll(RegExp(r'\s+'), ' ')
      .replaceAll(RegExp(r'^(please |lets |let s |go |we re )+| please$'), '')
      .trim();
  if (RegExp(
    r'^(stop listening|(mute|pause) (the |your )?(mics?|microphones?))$',
  ).hasMatch(said)) {
    return const PauseListening();
  }
  if (RegExp(r'^off the record$').hasMatch(said)) {
    return const OffTheRecord();
  }
  if (RegExp(r'^(back )?on the record$').hasMatch(said)) {
    return const OnTheRecord();
  }
  final forget = RegExp(
    r'^(?:forget|delete|erase) (?:the )?(?:last|past) '
    r'(?:(\d+|[a-z]+(?: five)?) )?(minute|minutes|hour|hours)$',
  ).firstMatch(said);
  if (forget == null) {
    return null;
  }
  final word = forget[1];
  final count = word == null ? 1 : int.tryParse(word) ?? _numbers[word];
  if (count == null || count <= 0) {
    return null;
  }
  final unit = forget[2]!.startsWith('hour') ? 60 : 1;
  return ForgetRecent(Duration(minutes: (count * unit).clamp(1, 24 * 60)));
}

final class SpeechSharing {
  SpeechSharing({
    required this.connections,
    required this.preferences,
    DateTime Function()? now,
  }) : _now = now ?? DateTime.now;

  final VoiceWebSocketConnections connections;
  final HudPreferences preferences;
  final DateTime Function() _now;

  /// How long after an agent answers a follow-up needs no "Hey".
  static const Duration followUpWindow = Duration(seconds: 20);

  /// An answer later than this after the request opens no follow-up.
  static const Duration replyDeadline = Duration(minutes: 3);

  String? _askedEndpoint;
  String? _askedAgent;
  DateTime? _askedAt;
  DateTime? _openUntil;

  /// The wearer addressed [agent] on [endpointId].
  void noteRequest(String endpointId, String agent) {
    _askedEndpoint = endpointId;
    _askedAgent = agent;
    _askedAt = _now();
    _openUntil = null;
  }

  /// [endpointId] answered.
  void noteReply(String endpointId) {
    final asked = _askedAt;
    if (endpointId == _askedEndpoint &&
        asked != null &&
        _now().difference(asked) <= replyDeadline) {
      _openUntil = _now().add(followUpWindow);
    }
  }

  /// Speech that names no agent. Returns where to send it when it is a
  /// follow-up to an answer the wearer just got; otherwise shares it with
  /// the servers allowed to hear everything and returns null.
  AgentTranscriptRoute? unaddressed(String transcript) {
    final text = transcript.trim();
    if (text.isEmpty) {
      return null;
    }
    final open = _openUntil;
    final endpoint = _askedEndpoint;
    if (open != null && endpoint != null && _now().isBefore(open)) {
      final closing = RegExp(
        r'^(thanks|thank you|stop|never ?mind|that s all|thats all)\W*$',
        caseSensitive: false,
      ).hasMatch(text);
      if (closing) {
        _openUntil = null;
      } else if (preferences.forEndpoint(endpoint).followUp &&
          text.split(RegExp(r'\s+')).length >= 2) {
        // One window per answer: the next one opens when it is answered.
        _openUntil = null;
        return AgentTranscriptRoute(
          endpointId: endpoint,
          agent: _askedAgent!,
          message: text,
        );
      }
    }
    if (!preferences.sharingPaused) {
      final at = _now().toUtc().toIso8601String();
      for (final state in connections.endpointStates) {
        if (preferences.forEndpoint(state.endpoint.id).shareSpeech) {
          connections.sendNotice(state.endpoint.id, <String, Object?>{
            'type': 'transcript.segment',
            'at': at,
            'text': text,
          });
        }
      }
    }
    return null;
  }

  /// Acts on [command] and returns the words to confirm it with.
  String run(LocalSpeechCommand command) {
    switch (command) {
      case PauseListening():
        preferences.micsPaused = true;
        _openUntil = null;
        return 'Mics paused. Hold to resume.';
      case OffTheRecord():
        preferences.sharingPaused = true;
        _openUntil = null;
        return 'Off the record. Nothing is shared with agents.';
      case OnTheRecord():
        preferences.sharingPaused = false;
        return 'Back on the record.';
      case ForgetRecent(:final window):
        final since = _now().subtract(window).toUtc().toIso8601String();
        for (final state in connections.endpointStates) {
          connections.sendNotice(state.endpoint.id, <String, Object?>{
            'type': 'transcript.purge',
            'since': since,
          });
        }
        final minutes = window.inMinutes;
        final span = minutes % 60 == 0 && minutes >= 60
            ? '${minutes ~/ 60} h'
            : '$minutes min';
        return 'Asked agents to forget the last $span. '
            'Phone recordings are kept.';
    }
  }
}
