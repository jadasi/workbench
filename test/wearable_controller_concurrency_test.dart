import 'dart:async';

import 'package:even_g2_r1_poc/src/audio/audio_pipeline_coordinator.dart';
import 'package:even_g2_r1_poc/src/wearable_controller.dart';
import 'package:even_g2_r1_poc/src/websocket/voice_websocket_client.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test(
    'primary STT dispatch does not await conversation analysis handoff',
    () async {
      var primaryDispatched = false;
      var conversationDispatched = false;
      Object? conversationError;

      dispatchFinalizedSpeechConsumers(
        dispatchPrimaryTranscription: () => primaryDispatched = true,
        dispatchConversationAnalysis: () {
          conversationDispatched = true;
          throw StateError('synthetic independent worker failure');
        },
        onConversationDispatchError: (error) => conversationError = error,
      );

      expect(primaryDispatched, isTrue);
      expect(
        conversationDispatched,
        isFalse,
        reason: 'The optional path must be scheduled independently.',
      );

      await Future<void>.delayed(Duration.zero);
      expect(conversationDispatched, isTrue);
      expect(conversationError, isA<StateError>());
    },
  );


  test('debug key presses map to typed R1 controller events', () {
    final tap = simulatedR1GestureEvent(0);
    final swipe = simulatedR1GestureEvent(2);

    expect(tap.name, 'single_tap');
    expect(tap.source, 2);
    expect(tap.isFromR1, isTrue);
    expect(swipe.name, 'swipe_down');
    expect(swipe.source, 2);
    expect(() => simulatedR1GestureEvent(4), throwsArgumentError);
  });

  test('a Gemma-corrected final transcript can route', () {
    expect(
      finalTranscriptCanRoute(
        const FinalTranscriptDelivery(
          segmentId: 'segment-1',
          rawTranscript: 'pull the ladies changes',
          transcript: 'Pull the latest changes.',
          isCorrected: true,
          correctionOutcome: TranscriptCorrectionOutcome.corrected,
        ),
      ),
      isTrue,
    );
  });

  test('speech that was never a correction candidate cannot route', () {
    expect(
      finalTranscriptCanRoute(
        const FinalTranscriptDelivery(
          segmentId: 'segment-1',
          rawTranscript: 'pull the ladies changes',
          transcript: 'pull the ladies changes',
          isCorrected: false,
          correctionOutcome: TranscriptCorrectionOutcome.ineligible,
          correctionFailureReason: 'no_wake_word',
        ),
      ),
      isFalse,
    );
  });

  test('a correction outage still routes the durable raw transcript', () {
    for (final reason in <String>[
      'retry_exhausted',
      'service_unavailable',
      'model_missing',
      'correction_disabled',
      'prompt_too_long',
    ]) {
      expect(
        finalTranscriptCanRoute(
          FinalTranscriptDelivery(
            segmentId: 'segment-1',
            rawTranscript: 'hey pike pull the latest changes',
            transcript: 'hey pike pull the latest changes',
            isCorrected: false,
            correctionOutcome: correctionOutcomeForSkipReason(reason),
            correctionFailureReason: reason,
          ),
        ),
        isTrue,
        reason: 'a $reason outage must not swallow a spoken command',
      );
    }
  });

  test('selected-agent delivery uses the retrying outbound queue', () {
    expect(
      deliveryModeForAgentRoute(explicitlySelected: true),
      VoiceWebSocketDeliveryMode.queued,
    );
    expect(
      deliveryModeForAgentRoute(explicitlySelected: false),
      VoiceWebSocketDeliveryMode.queued,
    );
  });

  test(
    'updates Sent display while acknowledged message persistence runs',
    () async {
      final persistenceStarted = Completer<void>();
      final releasePersistence = Completer<void>();
      var displayUpdated = false;

      final completed = completeAgentRouteConsumers(
        updateDisplay: () async {
          displayUpdated = true;
        },
        persistAcknowledgedMessage: () async {
          persistenceStarted.complete();
          await releasePersistence.future;
        },
      );

      await persistenceStarted.future;
      expect(displayUpdated, isTrue);

      var routeCompleted = false;
      unawaited(completed.then((_) => routeCompleted = true));
      await Future<void>.delayed(Duration.zero);
      expect(routeCompleted, isFalse);

      releasePersistence.complete();
      await completed;
      expect(routeCompleted, isTrue);
    },
  );

  test(
    'does not persist a message when the send was not acknowledged',
    () async {
      var displayUpdated = false;

      await completeAgentRouteConsumers(
        updateDisplay: () async {
          displayUpdated = true;
        },
      );

      expect(displayUpdated, isTrue);
    },
  );
}
