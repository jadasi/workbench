// Phase C0 full-path test: loopback WebSocket servers -> real voice bridge
// stack -> HUD bridge router -> real arbiter -> mock glasses driver.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:even_g2_r1_poc/src/glass/display_arbiter.dart';
import 'package:even_g2_r1_poc/src/glass/glass_driver.dart';
import 'package:even_g2_r1_poc/src/glass/glass_gesture.dart';
import 'package:even_g2_r1_poc/src/glass/hud_bridge_router.dart';
import 'package:even_g2_r1_poc/src/glass/mock/mock_glass_driver.dart';
import 'package:even_g2_r1_poc/src/websocket/voice_websocket_client.dart';
import 'package:even_g2_r1_poc/src/websocket/voice_websocket_config.dart';
import 'package:even_g2_r1_poc/src/websocket/voice_websocket_connections.dart';
import 'package:even_g2_r1_poc/src/websocket/voice_websocket_hud_bridge.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../tool/hud_e2e_scenarios.dart';

const Duration _fast = Duration(milliseconds: 10);

void main() {
  late MockGlassDriver driver;
  late DisplayArbiter arbiter;
  late VoiceWebSocketHudBridge bridge;
  late VoiceWebSocketConnections connections;
  late List<_Server> servers;
  late List<VoiceWebSocketInboundEvent> inbound;

  Future<void> pump() => Future<void>.delayed(Duration.zero);

  Future<void> startStack({int endpointCount = 1, bool attach = true}) async {
    driver = MockGlassDriver();
    await driver.connect(const GlassTarget(driverId: 'preview'));
    arbiter = DisplayArbiter(driver: driver);
    arbiter.start();
    await pump();

    servers = <_Server>[
      for (var i = 0; i < endpointCount; i++) await _Server.start(),
    ];
    inbound = <VoiceWebSocketInboundEvent>[];
    bridge = VoiceWebSocketHudBridge();
    final endpoints = <VoiceWebSocketEndpointConfig>[
      for (var i = 0; i < endpointCount; i++)
        VoiceWebSocketEndpointConfig.validate(
          id: 'endpoint-${String.fromCharCode(97 + i)}',
          host: '127.0.0.${i + 2}',
          port: servers[i].port,
          secret: 'synthetic-token-$i',
          authHeader: VoiceWebSocketAuthHeader.authorizationBearer,
          agentNames: <String>['Agent${String.fromCharCode(65 + i)}'],
        ),
    ];
    connections = VoiceWebSocketConnections(
      configStore: VoiceWebSocketConfigStore.inMemory(
        VoiceWebSocketConfig.validateEndpoints(endpoints),
      ),
      hudListener: bridge,
      onInboundEvent: (event) async => inbound.add(event),
      connector: (uri, headers) => WebSocket.connect(
        uri.replace(host: '127.0.0.1').toString(),
        headers: headers,
      ),
      readyTimeout: const Duration(seconds: 2),
      acknowledgementTimeout: const Duration(seconds: 2),
      reconnectDelays: const <Duration>[_fast],
    );
    bridge.connections = connections;
    if (attach) {
      bridge.attachArbiter(arbiter);
    }
    await connections.initialize();
    for (final server in servers) {
      await _waitFor(() => server.sockets.isNotEmpty);
    }
    // The ready handshake completes after the socket opens.
    for (final server in servers) {
      await _waitFor(() => server.ofType('ui.capabilities').isNotEmpty);
    }
  }

  tearDown(() async {
    await connections.close();
    await bridge.dispose();
    await arbiter.dispose();
    await driver.dispose();
    for (final server in servers) {
      await server.close();
    }
  });

  int opCount(MockDriverOperationKind kind) =>
      driver.operations.where((op) => op.kind == kind).length;

  test('capabilities: sliceMode false on connect, true after attach', () async {
    await startStack(attach: false);
    final server = servers.single;
    expect(server.ofType('ui.capabilities'), hasLength(1));
    expect(server.ofType('ui.capabilities').single['sliceMode'], isFalse);

    bridge.attachArbiter(arbiter);
    await _waitFor(() => server.ofType('ui.capabilities').length == 2);
    expect(server.ofType('ui.capabilities').last['sliceMode'], isTrue);
  });

  test('ui.render then ui.update ticks text without a page rebuild', () async {
    await startStack();
    final server = servers.single;
    server.send(cardRenderJson());
    await _waitFor(() => server.ofType('ui.rendered').isNotEmpty);
    expect(
      server.ofType('ui.rendered').first['status'],
      anyOf('rendered', 'degraded'),
    );
    final pages = opCount(MockDriverOperationKind.renderPage);
    expect(pages, 1);

    server.send(statTickJson());
    await _waitFor(() => server.ofType('ui.rendered').length == 2);
    final update = server.ofType('ui.rendered').last;
    expect(update['documentId'], 'status-card');
    expect(update['status'], anyOf('rendered', 'degraded'));
    expect(opCount(MockDriverOperationKind.renderPage), pages);
    final op = driver.lastOperationOfType(MockDriverOperationKind.updateText);
    expect(op, isNotNull);
    expect(op!.detail, contains('element=stat'));
  });

  test('decision round trip echoes the nonce and clears the queue', () async {
    await startStack();
    final server = servers.single;
    server.send(decisionRequestJson(ttlSeconds: 30));
    await _waitFor(() => server.ofType('ui.rendered').isNotEmpty);
    await pump();
    await driver.injectGesture(GestureKind.singleTap);

    await _waitFor(() => server.ofType('decision.response').isNotEmpty);
    final response = server.ofType('decision.response').single;
    expect(response['nonce'], 'nonce-1');
    expect(response['decisionId'], 'decision-1');
    final requestId = response['request_id'];
    expect(requestId, isA<String>());
    expect(requestId as String, isNotEmpty);

    server.send(<String, Object?>{
      'type': 'message.accepted',
      'request_id': requestId,
      'ok': true,
      'result': <String, Object?>{'sent': true},
    });
    // An acknowledged decision must not be resent.
    await Future<void>.delayed(const Duration(milliseconds: 300));
    expect(server.ofType('decision.response'), hasLength(1));
  });

  test('two endpoints stay isolated over real sockets', () async {
    await startStack(endpointCount: 2);
    final a = servers[0];
    final b = servers[1];
    a.send(decisionRequestJson(documentId: 'shared-doc'));
    await _waitFor(() => a.ofType('ui.rendered').isNotEmpty);
    b.send(cardRenderJson(documentId: 'shared-doc'));
    await _waitFor(() => arbiter.queuedCount == 1);
    await pump();

    // A's decision is on the glass; B's card is queued behind it.
    await driver.injectGesture(GestureKind.singleTap);
    await _waitFor(() => a.ofType('decision.response').isNotEmpty);
    await Future<void>.delayed(const Duration(milliseconds: 300));

    expect(a.ofType('decision.response'), hasLength(1));
    expect(b.ofType('decision.response'), isEmpty);
    for (final server in servers) {
      for (final message in server.received) {
        expect(jsonEncode(message), isNot(contains(hudScopeSeparator)));
      }
    }
  });

  test('slice mode off rejects ui.render with sliceModeOff', () async {
    await startStack(attach: false);
    final server = servers.single;
    server.send(cardRenderJson());
    await _waitFor(() => server.ofType('ui.rendered').isNotEmpty);
    final rendered = server.ofType('ui.rendered').single;
    expect(rendered['status'], 'rejected');
    expect((rendered['warnings']! as List).first, startsWith('sliceModeOff'));
    expect(opCount(MockDriverOperationKind.renderPage), 0);
  });

  test('ui.preview returns an inline PNG data URI', () async {
    await startStack();
    final server = servers.single;
    server.send(previewJson());
    await _waitFor(() => server.ofType('ui.preview.result').isNotEmpty);
    final png = server.ofType('ui.preview.result').single['png'] as String;
    const prefix = 'data:image/png;base64,';
    expect(png, startsWith(prefix));
    final bytes = base64Decode(png.substring(prefix.length));
    expect(bytes.sublist(0, 4), <int>[0x89, 0x50, 0x4E, 0x47]);
  });

  test(
    'a malformed ui.render keeps the socket and agent traffic alive',
    () async {
      await startStack();
      final server = servers.single;
      server.send(<String, Object?>{
        'type': 'ui.render',
        'documentId': 'broken-doc',
        'revision': 1,
      });
      await _waitFor(() => server.ofType('ui.rendered').isNotEmpty);
      expect(server.ofType('ui.rendered').single['status'], 'rejected');

      server.send(<String, Object?>{
        'type': 'message.progress',
        'message': 'still alive',
      });
      await _waitFor(() => inbound.isNotEmpty);
      expect(inbound.single.message, 'still alive');
      expect(server.connectionCount, 1);
      expect(server.sockets.single.closeCode, isNull);
    },
  );
}

final class _Server {
  _Server._(this._server);

  final HttpServer _server;
  final List<WebSocket> sockets = <WebSocket>[];
  final List<Map<String, dynamic>> received = <Map<String, dynamic>>[];
  int connectionCount = 0;

  int get port => _server.port;

  static Future<_Server> start() async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final mock = _Server._(server);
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
          'agents': <String>['Agent'],
        }),
      );
    });
    return mock;
  }

  List<Map<String, dynamic>> ofType(String type) => <Map<String, dynamic>>[
    for (final message in received)
      if (message['type'] == type) message,
  ];

  void send(Map<String, Object?> message) =>
      sockets.last.add(jsonEncode(message));

  Future<void> close() async {
    for (final socket in sockets) {
      await socket.close();
    }
    await _server.close(force: true);
  }
}

Future<void> _waitFor(bool Function() predicate) async {
  final deadline = DateTime.now().add(const Duration(seconds: 2));
  while (!predicate()) {
    if (DateTime.now().isAfter(deadline)) {
      throw TimeoutException('Condition was not reached.');
    }
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
}
