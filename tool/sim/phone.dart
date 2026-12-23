/// The phone side of Work Bench without Android, BLE, or audio: the real
/// voice WebSocket connections, HUD bridge, slice runtime, arbiter, and G2
/// driver, with a framebuffer where the glasses would be and typed text where
/// speech would be.
library;

import 'dart:async';
import 'dart:io';

import 'package:even_g2_r1_poc/src/glass/g2_driver.dart';
import 'package:even_g2_r1_poc/src/glass/slice_runtime.dart';
import 'package:even_g2_r1_poc/src/protocol/g2_protocol.dart';
import 'package:even_g2_r1_poc/src/websocket/voice_websocket_config.dart';
import 'package:even_g2_r1_poc/src/websocket/voice_websocket_connections.dart';
import 'package:even_g2_r1_poc/src/websocket/voice_websocket_hud_bridge.dart';

import 'frame_sink.dart';

/// One simulated server to connect to.
final class SimServer {
  const SimServer({
    required this.host,
    required this.port,
    required this.secret,
    required this.agents,
  });

  final String host;
  final int port;
  final String secret;
  final List<String> agents;
}

final class SimPhone {
  SimPhone({void Function(String line)? log}) : _log = log;

  final void Function(String line)? _log;
  final List<String> logLines = <String>[];
  final FrameSink sink = FrameSink();

  late final Directory _support;
  late final VoiceWebSocketHudBridge bridge;
  late final VoiceWebSocketConnections connections;
  late final G2GlassDriver driver;
  late final GlassSliceRuntime runtime;

  bool capturing = true;
  String lastStatus = '';

  void log(String line) {
    logLines.add(line);
    if (logLines.length > 300) {
      logLines.removeAt(0);
    }
    _log?.call(line);
  }

  Future<void> start(List<SimServer> servers) async {
    _support = await Directory.systemTemp.createTemp('workbench-sim-');
    bridge = VoiceWebSocketHudBridge(log: log);
    connections = VoiceWebSocketConnections(
      configStore: VoiceWebSocketConfigStore(
        supportDirectory: () async => _support,
      ),
      hudListener: bridge,
    );
    bridge.connections = connections;
    await connections.initialize();
    driver = G2GlassDriver(sink: sink);
    runtime = GlassSliceRuntime(
      driver: driver,
      handleGesture: driver.handleGesture,
      seedStatus: _seedStatus,
      log: log,
      openOnPhone: (url, label) => log('[sim] open on phone: $label'),
    );
    await runtime.activate();
    bridge.attachArbiter(runtime.arbiter);
    connections.addListener(runtime.refreshSeed);
    await connections.saveConfig(
      VoiceWebSocketConfig.validateEndpoints(<VoiceWebSocketEndpointConfig>[
        for (var i = 0; i < servers.length; i++)
          VoiceWebSocketEndpointConfig.validate(
            id: 'sim-$i',
            host: servers[i].host,
            port: servers[i].port,
            secret: servers[i].secret,
            authHeader: VoiceWebSocketAuthHeader.authorizationBearer,
            agentNames: servers[i].agents,
          ),
      ]),
    );
  }

  SeedStatus _seedStatus() {
    final names = connections.agentNames;
    final ready = connections.endpointStates
        .where((s) => s.status.name == 'ready')
        .length;
    return SeedStatus(
      glassesConnected: true,
      batteryLevel: 82,
      ringConnected: true,
      phoneReady: true,
      capturing: capturing,
      agentsConnected: ready,
      wakePhrase: ready > 0 && names.isNotEmpty
          ? 'Hey ${names.first}'
          : null,
    );
  }

  /// A finalized utterance, routed the way the live pipeline routes one.
  Future<String> say(String text) async {
    final route = connections.routeForTranscript(
      text,
      evidenceTranscript: text,
    );
    if (route == null) {
      return lastStatus = 'saved (no agent addressed)';
    }
    runtime.noteVoiceWake();
    final result = await connections.sendAgentMessageWithResult(
      endpointId: route.endpointId!,
      agent: route.agent,
      message: route.message,
    );
    return lastStatus = result.sent ? 'sent to ${route.agent}' : 'not sent';
  }

  /// `tap`, `doubletap`, `up`, `down`, or `hold`.
  bool gesture(String name) {
    final code = switch (name) {
      'tap' => 0,
      'up' => 1,
      'down' => 2,
      'doubletap' => 3,
      'hold' => 9,
      _ => null,
    };
    if (code == null) {
      return false;
    }
    final handled = runtime.feedGesture(
      G2GestureEvent(type: code, source: 1, name: name),
    );
    if (name == 'hold') {
      runtime.feedGesture(
        const G2GestureEvent(type: 10, source: 1, name: 'hold_release'),
      );
    }
    return handled;
  }

  Future<void> stop() async {
    connections.removeListener(runtime.refreshSeed);
    await runtime.deactivate();
    connections.dispose();
    await _support.delete(recursive: true);
  }

  Map<String, Object?> state() => <String, Object?>{
    'frames': sink.frames,
    'rebuilds': sink.rebuilds,
    'imageSends': sink.imageSends,
    'textSends': sink.textSends,
    'status': lastStatus,
    'capturing': capturing,
    'sleeping': runtime.arbiter?.displaySleeping ?? false,
    'words': sink.words,
    'endpoints': <String>[
      for (final s in connections.endpointStates)
        '${s.endpoint.agentNames.join(', ')}: ${s.status.name}',
    ],
    'log': logLines.reversed.take(25).toList(),
  };
}
