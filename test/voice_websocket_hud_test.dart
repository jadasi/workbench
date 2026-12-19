import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' show VoidCallback;

import 'package:even_g2_r1_poc/src/websocket/voice_websocket_client.dart';
import 'package:even_g2_r1_poc/src/websocket/voice_websocket_config.dart';
import 'package:even_g2_r1_poc/src/websocket/voice_websocket_connections.dart';
import 'package:flutter_test/flutter_test.dart';

const Duration _fast = Duration(milliseconds: 10);

void main() {
  late Directory temp;
  late _HudServer server;

  setUp(() async {
    temp = Directory.systemTemp.createTempSync('workbench-hud-test-');
    server = await _HudServer.start();
  });

  tearDown(() async {
    await server.close();
    temp.deleteSync(recursive: true);
  });

  Future<VoiceWebSocketClient> makeClient({
    VoiceWebSocketInboundEventHandler? onInboundEvent,
    VoiceWebSocketInboundMessage? onInboundMessage,
    VoiceWebSocketHudEnvelopeHandler? onHudEnvelope,
    VoidCallback? onReady,
    VoidCallback? onConnectionLost,
    int maximumQueuedDecisions = 8,
    Duration acknowledgementTimeout = const Duration(seconds: 2),
    Duration decisionRetryDelay = const Duration(milliseconds: 20),
    bool connect = true,
  }) async {
    final client = VoiceWebSocketClient(
      configStore: VoiceWebSocketConfigStore(
        supportDirectory: () async => temp,
      ),
      reconnectDelays: const <Duration>[_fast],
      readyTimeout: const Duration(seconds: 2),
      acknowledgementTimeout: acknowledgementTimeout,
      decisionRetryDelay: decisionRetryDelay,
      maximumQueuedDecisions: maximumQueuedDecisions,
      onInboundEvent: onInboundEvent,
      onInboundMessage: onInboundMessage,
      onHudEnvelope: onHudEnvelope,
      onReady: onReady,
      onConnectionLost: onConnectionLost,
    );
    addTearDown(client.close);
    await client.initialize();
    if (connect) {
      await client.saveConfig(
        VoiceWebSocketConfig.validate(
          host: '127.0.0.1',
          port: server.port,
          secret: 'synthetic-token',
          authHeader: VoiceWebSocketAuthHeader.authorizationBearer,
          agentNames: const <String>['Agent One'],
        ),
      );
      await _waitFor(() => client.isReady);
    }
    return client;
  }

  group('client', () {
    test('ui.render reaches onHudEnvelope only', () async {
      final envelopes = <Map<String, dynamic>>[];
      final events = <VoiceWebSocketInboundEvent>[];
      final messages = <String>[];
      final client = await makeClient(
        onHudEnvelope: envelopes.add,
        onInboundEvent: (event) async => events.add(event),
      );
      await _waitFor(() => server.sockets.isNotEmpty);
      server.sockets.single.add(
        jsonEncode(<String, Object?>{
          'type': 'ui.render',
          'message': 'must not leak',
          'doc': <String, Object?>{'v': 1},
        }),
      );
      await _waitFor(() => envelopes.isNotEmpty);
      expect(envelopes.single['type'], 'ui.render');
      expect(envelopes.single['doc'], <String, Object?>{'v': 1});
      // Flush the inbound tail with a normal message and confirm only it lands.
      server.sockets.single.add(
        jsonEncode(<String, Object?>{
          'type': 'message.progress',
          'message': 'normal',
        }),
      );
      await _waitFor(() => events.isNotEmpty);
      expect(events.map((e) => e.message), <String>['normal']);
      expect(messages, isEmpty);
      expect(client.isReady, isTrue);
    });

    test('ui.render does not reach onInboundMessage', () async {
      final messages = <String>[];
      final envelopes = <Map<String, dynamic>>[];
      await makeClient(
        onHudEnvelope: envelopes.add,
        onInboundMessage: (m) async => messages.add(m),
      );
      await _waitFor(() => server.sockets.isNotEmpty);
      server.sockets.single.add(
        jsonEncode(<String, Object?>{'type': 'ui.render', 'text': 'hud'}),
      );
      await _waitFor(() => envelopes.isNotEmpty);
      server.sockets.single.add(jsonEncode('plain'));
      await _waitFor(() => messages.isNotEmpty);
      expect(messages, <String>['plain']);
    });

    test('a throwing HUD handler leaves the client ready', () async {
      final events = <VoiceWebSocketInboundEvent>[];
      var hudCalls = 0;
      final client = await makeClient(
        onHudEnvelope: (_) {
          hudCalls++;
          throw StateError('synthetic failure');
        },
        onInboundEvent: (event) async => events.add(event),
      );
      await _waitFor(() => server.sockets.isNotEmpty);
      server.sockets.single.add(
        jsonEncode(<String, Object?>{'type': 'ui.clear'}),
      );
      await _waitFor(() => hudCalls == 1);
      server.sockets.single.add(
        jsonEncode(<String, Object?>{
          'type': 'message.progress',
          'message': 'after failure',
        }),
      );
      await _waitFor(() => events.isNotEmpty);
      expect(events.single.message, 'after failure');
      expect(client.status, VoiceWebSocketStatus.ready);
      expect(server.connectionCount, 1);
      expect(server.sockets.single.closeCode, isNull);
    });

    test('unknown ui.* types are not passed to the HUD handler', () async {
      final envelopes = <Map<String, dynamic>>[];
      final events = <VoiceWebSocketInboundEvent>[];
      await makeClient(
        onHudEnvelope: envelopes.add,
        onInboundEvent: (event) async => events.add(event),
      );
      await _waitFor(() => server.sockets.isNotEmpty);
      server.sockets.single.add(
        jsonEncode(<String, Object?>{'type': 'ui.bogus'}),
      );
      server.sockets.single.add(
        jsonEncode(<String, Object?>{
          'type': 'message.progress',
          'message': 'x',
        }),
      );
      await _waitFor(() => events.isNotEmpty);
      expect(envelopes, isEmpty);
      expect(isVoiceWebSocketHudType('ui.bogus'), isFalse);
      expect(isVoiceWebSocketHudType('decision.request'), isTrue);
    });

    test(
      'onReady fires per ready and onConnectionLost on server close',
      () async {
        var ready = 0;
        var lost = 0;
        await makeClient(
          onReady: () => ready++,
          onConnectionLost: () => lost++,
        );
        expect(ready, 1);
        expect(lost, 0);
        await _waitFor(() => server.sockets.isNotEmpty);
        await server.sockets.first.close();
        await _waitFor(() => lost >= 1);
        await _waitFor(() => ready == 2);
        expect(server.connectionCount, 2);
      },
    );

    test('sendHudFeedback is false before ready and delivers after', () async {
      final client = await makeClient(connect: false);
      expect(
        client.sendHudFeedback(<String, Object?>{'type': 'ui.rendered'}),
        isFalse,
      );
      await client.saveConfig(
        VoiceWebSocketConfig.validate(
          host: '127.0.0.1',
          port: server.port,
          secret: 'synthetic-token',
          authHeader: VoiceWebSocketAuthHeader.authorizationBearer,
          agentNames: const <String>['Agent One'],
        ),
      );
      await _waitFor(() => client.isReady);
      expect(
        client.sendHudFeedback(<String, Object?>{
          'type': 'ui.rendered',
          'rev': 3,
        }),
        isTrue,
      );
      await _waitFor(() => server.received.isNotEmpty);
      expect(server.received.single['type'], 'ui.rendered');
      expect(server.received.single['rev'], 3);
    });

    test(
      'decision response is delivered and cleared by acknowledgement',
      () async {
        final client = await makeClient();
        client.enqueueDecisionResponse(<String, Object?>{
          'type': 'decision.response',
          'choice': 'yes',
        }, expiresAt: DateTime.now().add(const Duration(minutes: 1)));
        expect(client.queuedDecisionCount, 1);
        await _waitFor(() => server.received.isNotEmpty);
        final sent = server.received.single;
        expect(sent['type'], 'decision.response');
        expect(sent['choice'], 'yes');
        final requestId = sent['request_id'] as String;
        expect(requestId, isNotEmpty);
        server.sockets.single.add(
          jsonEncode(<String, Object?>{
            'type': 'message.accepted',
            'request_id': requestId,
            'ok': true,
            'result': <String, Object?>{'sent': true},
          }),
        );
        await _waitFor(() => client.queuedDecisionCount == 0);
      },
    );

    test(
      'ack timeout retries with the same request id, no reconnect',
      () async {
        final client = await makeClient(
          acknowledgementTimeout: const Duration(milliseconds: 50),
        );
        client.enqueueDecisionResponse(<String, Object?>{
          'type': 'decision.response',
        }, expiresAt: DateTime.now().add(const Duration(minutes: 1)));
        await _waitFor(() => server.received.length >= 2);
        expect(
          server.received[1]['request_id'],
          server.received[0]['request_id'],
        );
        expect(server.connectionCount, 1);
        expect(client.isReady, isTrue);
        expect(client.queuedDecisionCount, 1);
      },
    );

    test('a rejection is terminal and is not resent', () async {
      final client = await makeClient();
      client.enqueueDecisionResponse(<String, Object?>{
        'type': 'decision.response',
      }, expiresAt: DateTime.now().add(const Duration(minutes: 1)));
      await _waitFor(() => server.received.isNotEmpty);
      server.sockets.single.add(
        jsonEncode(<String, Object?>{
          'type': 'message.error',
          'request_id': server.received.single['request_id'],
          'error': 'decision_expired',
        }),
      );
      await _waitFor(() => client.queuedDecisionCount == 0);
      await Future<void>.delayed(const Duration(milliseconds: 150));
      expect(server.received, hasLength(1));
    });

    test('agent_busy retries with a fresh request id, then clears', () async {
      final client = await makeClient(decisionRetryDelay: _fast);
      client.enqueueDecisionResponse(<String, Object?>{
        'type': 'decision.response',
      }, expiresAt: DateTime.now().add(const Duration(minutes: 1)));
      await _waitFor(() => server.received.isNotEmpty);
      final first = server.received.first['request_id'] as String;
      server.sockets.single.add(
        jsonEncode(<String, Object?>{
          'type': 'message.error',
          'request_id': first,
          'error': <String, Object?>{'code': 'agent_busy'},
        }),
      );
      await _waitFor(() => server.received.length >= 2);
      final second = server.received[1]['request_id'] as String;
      expect(second, isNotEmpty);
      expect(second, isNot(first));
      expect(client.queuedDecisionCount, 1);
      server.sockets.single.add(
        jsonEncode(<String, Object?>{
          'type': 'message.accepted',
          'request_id': second,
          'ok': true,
        }),
      );
      await _waitFor(() => client.queuedDecisionCount == 0);
      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect(server.received, hasLength(2));
    });

    test('agent_busy until expiry drops the decision and stops', () async {
      final client = await makeClient(decisionRetryDelay: _fast);
      var answered = 0;
      final responder = Timer.periodic(const Duration(milliseconds: 5), (_) {
        while (answered < server.received.length) {
          final id = server.received[answered++]['request_id'];
          server.sockets.single.add(
            jsonEncode(<String, Object?>{
              'type': 'message.accepted',
              'request_id': id,
              'ok': false,
              'error': <String, Object?>{'code': 'agent_busy'},
            }),
          );
        }
      });
      addTearDown(responder.cancel);
      client.enqueueDecisionResponse(<String, Object?>{
        'type': 'decision.response',
      }, expiresAt: DateTime.now().add(const Duration(milliseconds: 300)));
      await _waitFor(() => server.received.length >= 2);
      await _waitFor(() => client.queuedDecisionCount == 0);
      await Future<void>.delayed(const Duration(milliseconds: 150));
      final count = server.received.length;
      expect(count, greaterThanOrEqualTo(2));
      await Future<void>.delayed(const Duration(milliseconds: 150));
      expect(server.received, hasLength(count));
      final ids = server.received.map((m) => m['request_id']).toSet();
      expect(ids, hasLength(count));
      expect(client.isReady, isTrue);
    });

    test('an expired decision is dropped and never sent', () async {
      final client = await makeClient();
      client.enqueueDecisionResponse(<String, Object?>{
        'type': 'decision.response',
      }, expiresAt: DateTime.now().subtract(const Duration(seconds: 1)));
      await _waitFor(() => client.queuedDecisionCount == 0);
      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect(server.received, isEmpty);
    });

    test('the decision queue is bounded while disconnected', () async {
      final client = await makeClient(
        connect: false,
        maximumQueuedDecisions: 2,
      );
      for (var i = 0; i < 3; i++) {
        client.enqueueDecisionResponse(<String, Object?>{
          'type': 'decision.response',
          'n': i,
        }, expiresAt: DateTime.now().add(const Duration(minutes: 1)));
      }
      expect(client.queuedDecisionCount, 2);
    });

    test('disconnect clears the decision queue', () async {
      final client = await makeClient(connect: false);
      client.enqueueDecisionResponse(<String, Object?>{
        'type': 'decision.response',
      }, expiresAt: DateTime.now().add(const Duration(minutes: 1)));
      expect(client.queuedDecisionCount, 1);
      await client.disconnect();
      expect(client.queuedDecisionCount, 0);
    });

    group('delivery callbacks', () {
      Map<String, Object?> response() => <String, Object?>{
        'type': 'decision.response',
      };
      DateTime farFuture() => DateTime.now().add(const Duration(minutes: 1));

      test('true exactly once on a positive acknowledgement', () async {
        final client = await makeClient();
        final calls = <bool>[];
        client.enqueueDecisionResponse(
          response(),
          expiresAt: farFuture(),
          onDelivery: calls.add,
        );
        await _waitFor(() => server.received.isNotEmpty);
        expect(calls, isEmpty);
        server.sockets.single.add(
          jsonEncode(<String, Object?>{
            'type': 'message.accepted',
            'request_id': server.received.single['request_id'],
            'ok': true,
          }),
        );
        await _waitFor(() => calls.isNotEmpty);
        await Future<void>.delayed(const Duration(milliseconds: 100));
        expect(calls, <bool>[true]);
      });

      test('false exactly once on a rejection', () async {
        final client = await makeClient();
        final calls = <bool>[];
        client.enqueueDecisionResponse(
          response(),
          expiresAt: farFuture(),
          onDelivery: calls.add,
        );
        await _waitFor(() => server.received.isNotEmpty);
        server.sockets.single.add(
          jsonEncode(<String, Object?>{
            'type': 'message.error',
            'request_id': server.received.single['request_id'],
            'error': 'decision_expired',
          }),
        );
        await _waitFor(() => calls.isNotEmpty);
        await Future<void>.delayed(const Duration(milliseconds: 100));
        expect(calls, <bool>[false]);
      });

      test('agent_busy retries without settling, then true', () async {
        final client = await makeClient(decisionRetryDelay: _fast);
        final calls = <bool>[];
        client.enqueueDecisionResponse(
          response(),
          expiresAt: farFuture(),
          onDelivery: calls.add,
        );
        await _waitFor(() => server.received.isNotEmpty);
        server.sockets.single.add(
          jsonEncode(<String, Object?>{
            'type': 'message.error',
            'request_id': server.received.first['request_id'],
            'error': <String, Object?>{'code': 'agent_busy'},
          }),
        );
        await _waitFor(() => server.received.length >= 2);
        expect(calls, isEmpty);
        server.sockets.single.add(
          jsonEncode(<String, Object?>{
            'type': 'message.accepted',
            'request_id': server.received[1]['request_id'],
            'ok': true,
          }),
        );
        await _waitFor(() => calls.isNotEmpty);
        expect(calls, <bool>[true]);
      });

      test('an acknowledgement timeout retries without settling', () async {
        final client = await makeClient(
          acknowledgementTimeout: const Duration(milliseconds: 50),
        );
        final calls = <bool>[];
        client.enqueueDecisionResponse(
          response(),
          expiresAt: farFuture(),
          onDelivery: calls.add,
        );
        await _waitFor(() => server.received.length >= 2);
        expect(calls, isEmpty);
        expect(client.queuedDecisionCount, 1);
      });

      test('false when the decision expired before sending', () async {
        final client = await makeClient();
        final calls = <bool>[];
        client.enqueueDecisionResponse(
          response(),
          expiresAt: DateTime.now().subtract(const Duration(seconds: 1)),
          onDelivery: calls.add,
        );
        await _waitFor(() => calls.isNotEmpty);
        await Future<void>.delayed(const Duration(milliseconds: 100));
        expect(calls, <bool>[false]);
        expect(server.received, isEmpty);
      });

      test('false for the evicted entry on queue overflow', () async {
        final client = await makeClient(
          connect: false,
          maximumQueuedDecisions: 1,
        );
        final first = <bool>[];
        final second = <bool>[];
        client.enqueueDecisionResponse(
          response(),
          expiresAt: farFuture(),
          onDelivery: first.add,
        );
        expect(first, isEmpty);
        client.enqueueDecisionResponse(
          response(),
          expiresAt: farFuture(),
          onDelivery: second.add,
        );
        expect(first, <bool>[false]);
        expect(second, isEmpty);
        expect(client.queuedDecisionCount, 1);
        await client.disconnect();
        expect(first, <bool>[false]);
        expect(second, <bool>[false]);
      });

      test('false exactly once when disconnect clears the queue', () async {
        final client = await makeClient(connect: false);
        final calls = <bool>[];
        client.enqueueDecisionResponse(
          response(),
          expiresAt: farFuture(),
          onDelivery: calls.add,
        );
        await client.disconnect();
        expect(calls, <bool>[false]);
        await client.disconnect();
        expect(calls, <bool>[false]);
      });

      test('false immediately when the client is closed', () async {
        final client = await makeClient(connect: false);
        await client.close();
        final calls = <bool>[];
        client.enqueueDecisionResponse(
          response(),
          expiresAt: farFuture(),
          onDelivery: calls.add,
        );
        expect(calls, <bool>[false]);
      });
    });
  });

  group('connections', () {
    test(
      'HUD traffic is routed per endpoint and removal is reported',
      () async {
        final serverB = await _HudServer.start();
        addTearDown(serverB.close);
        final listener = _RecordingListener();
        final endpointA = VoiceWebSocketEndpointConfig.validate(
          id: 'endpoint-a',
          host: '127.0.0.2',
          port: server.port,
          secret: 'synthetic-token-a',
          authHeader: VoiceWebSocketAuthHeader.authorizationBearer,
          agentNames: const <String>['Alpha'],
        );
        final endpointB = VoiceWebSocketEndpointConfig.validate(
          id: 'endpoint-b',
          host: '127.0.0.3',
          port: serverB.port,
          secret: 'synthetic-token-b',
          authHeader: VoiceWebSocketAuthHeader.authorizationBearer,
          agentNames: const <String>['Beta'],
        );
        final connections = VoiceWebSocketConnections(
          configStore: VoiceWebSocketConfigStore.inMemory(
            VoiceWebSocketConfig.validateEndpoints(
              <VoiceWebSocketEndpointConfig>[endpointA, endpointB],
            ),
          ),
          hudListener: listener,
          // Distinct configured IPs are required; dial the real loopback port
          // so macOS needs no 127.0.0.x aliases.
          connector: (uri, headers) => WebSocket.connect(
            uri.replace(host: '127.0.0.1').toString(),
            headers: headers,
          ),
          readyTimeout: const Duration(seconds: 2),
          acknowledgementTimeout: const Duration(seconds: 2),
          reconnectDelays: const <Duration>[_fast],
        );
        addTearDown(connections.close);
        await connections.initialize();
        await _waitFor(
          () => listener.ready.toSet().containsAll(<String>[
            'endpoint-a',
            'endpoint-b',
          ]),
        );
        expect(listener.ready.where((id) => id == 'endpoint-a'), hasLength(1));
        expect(listener.ready.where((id) => id == 'endpoint-b'), hasLength(1));

        await _waitFor(() => server.sockets.isNotEmpty);
        server.sockets.single.add(
          jsonEncode(<String, Object?>{'type': 'ui.render', 'tag': 'from-a'}),
        );
        await _waitFor(() => listener.envelopes.isNotEmpty);
        await Future<void>.delayed(const Duration(milliseconds: 100));
        expect(listener.envelopes, hasLength(1));
        expect(listener.envelopes.single.$1, 'endpoint-a');
        expect(listener.envelopes.single.$2['tag'], 'from-a');

        connections.sendDecisionResponse('endpoint-a', <String, Object?>{
          'type': 'decision.response',
        }, expiresAt: DateTime.now().add(const Duration(minutes: 1)));
        await _waitFor(() => server.received.isNotEmpty);
        await Future<void>.delayed(const Duration(milliseconds: 100));
        expect(server.received.single['type'], 'decision.response');
        expect(serverB.received, isEmpty);

        expect(
          connections.sendHudFeedback('endpoint-b', <String, Object?>{
            'type': 'ui.rendered',
          }),
          isTrue,
        );
        await _waitFor(() => serverB.received.isNotEmpty);
        expect(server.received, hasLength(1));

        await connections.saveConfig(
          VoiceWebSocketConfig.validateEndpoints(<VoiceWebSocketEndpointConfig>[
            endpointA,
          ]),
        );
        expect(listener.removed, <String>['endpoint-b']);
      },
    );
  });
}

final class _RecordingListener implements VoiceWebSocketHudListener {
  final List<(String, Map<String, dynamic>)> envelopes =
      <(String, Map<String, dynamic>)>[];
  final List<String> ready = <String>[];
  final List<String> lost = <String>[];
  final List<String> removed = <String>[];

  @override
  void hudEnvelope(String endpointId, Map<String, dynamic> envelope) =>
      envelopes.add((endpointId, envelope));

  @override
  void endpointReady(String endpointId, {required bool resumed}) =>
      ready.add(endpointId);

  @override
  void endpointConnectionLost(String endpointId) => lost.add(endpointId);

  @override
  void endpointRemoved(String endpointId) => removed.add(endpointId);
}

final class _HudServer {
  _HudServer._(this._server);

  final HttpServer _server;
  final List<WebSocket> sockets = <WebSocket>[];
  final List<Map<String, dynamic>> received = <Map<String, dynamic>>[];
  int connectionCount = 0;

  int get port => _server.port;

  static Future<_HudServer> start() async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final mock = _HudServer._(server);
    server.listen((request) async {
      final socket = await WebSocketTransformer.upgrade(request);
      mock.connectionCount++;
      mock.sockets.add(socket);
      socket.listen((data) {
        if (data is String) {
          final decoded = jsonDecode(data);
          if (decoded is Map<String, dynamic>) {
            mock.received.add(decoded);
          }
        }
      }, onError: (_) {});
      socket.add(
        jsonEncode(<String, Object>{
          'type': 'connection.ready',
          'version': 1,
          'agents': <String>['Agent One'],
        }),
      );
    });
    return mock;
  }

  Future<void> close() async {
    for (final socket in sockets) {
      await socket.close();
    }
    await _server.close(force: true);
  }
}

Future<void> _waitFor(bool Function() predicate) async {
  final deadline = DateTime.now().add(const Duration(seconds: 5));
  while (!predicate()) {
    if (DateTime.now().isAfter(deadline)) {
      throw TimeoutException('Condition was not reached.');
    }
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
}
