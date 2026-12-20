import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'hud_e2e_scenarios.dart';

Future<void> main() async {
  final environment = Platform.environment;
  final port = int.parse(environment['MOCK_PORT'] ?? '8787');
  final agents = (environment['MOCK_AGENTS'] ?? 'Mock Agent')
      .split(',')
      .map((value) => value.trim())
      .where((value) => value.isNotEmpty)
      .toList(growable: false);
  final token = environment['MOCK_TOKEN'] ?? 'synthetic-token';
  final proactiveMessage = environment['MOCK_PROACTIVE_MESSAGE'];
  final proactiveDelayMs = int.parse(
    environment['MOCK_PROACTIVE_DELAY_MS'] ?? '3000',
  );
  final acknowledgementDelay = Duration(
    milliseconds: int.parse(environment['MOCK_ACK_DELAY_MS'] ?? '0'),
  );
  final decisionReject = environment['MOCK_DECISION_REJECT'] == '1';
  final hudScenario = environment['MOCK_HUD_SCENARIO'];
  final hudStepDelay = Duration(
    milliseconds: int.parse(environment['MOCK_HUD_STEP_MS'] ?? '500'),
  );
  final server = await HttpServer.bind(InternetAddress.anyIPv4, port);
  stdout.writeln('mock_server_ready agents=${agents.length}');
  await for (final request in server) {
    if (request.uri.path != '/ws' || !_isAuthorized(request, token)) {
      request.response.statusCode = HttpStatus.unauthorized;
      await request.response.close();
      continue;
    }
    try {
      final socket = await WebSocketTransformer.upgrade(request);
      _serveSocket(
        socket,
        agents,
        acknowledgementDelay,
        proactiveMessage: proactiveMessage,
        proactiveDelay: Duration(milliseconds: proactiveDelayMs),
        hudScenario: hudScenario,
        hudStepDelay: hudStepDelay,
        decisionReject: decisionReject,
      );
    } on Object {
      request.response.statusCode = HttpStatus.badRequest;
      await request.response.close();
    }
  }
}

bool _isAuthorized(HttpRequest request, String token) {
  final bearer = request.headers.value(HttpHeaders.authorizationHeader);
  final voiceToken = request.headers.value('X-Voice-Api-Token');
  return bearer == 'Bearer $token' || voiceToken == token;
}

void _serveSocket(
  WebSocket socket,
  List<String> agents,
  Duration acknowledgementDelay, {
  String? proactiveMessage,
  Duration proactiveDelay = Duration.zero,
  String? hudScenario,
  Duration hudStepDelay = Duration.zero,
  bool decisionReject = false,
}) {
  var eventId = 0;
  void Function()? startScenario;
  socket.add(
    jsonEncode(<String, Object>{
      'type': 'connection.ready',
      'version': 1,
      'agents': agents,
      'agent_controls': <String>['message.send', 'summary.request'],
      'session_controls': <String>[],
    }),
  );
  if (hudScenario != null && hudScenario.isNotEmpty) {
    // Time-based revisions: a restarted mock must not reuse revisions the
    // phone already applied for this endpoint. MOCK_HUD_REVISION_BASE pins
    // it; MOCK_HUD_DECISION_TTL sets the decision lifetime in seconds;
    // MOCK_HUD_TICKS sets the step count of the live and stress scenarios.
    final environment = Platform.environment;
    final script = hudScenarioScript(
      hudScenario,
      revisionBase:
          int.tryParse(environment['MOCK_HUD_REVISION_BASE'] ?? '') ??
          DateTime.now().millisecondsSinceEpoch ~/ 1000,
      decisionTtlSeconds:
          int.tryParse(environment['MOCK_HUD_DECISION_TTL'] ?? '') ?? 30,
      liveTicks: int.tryParse(environment['MOCK_HUD_TICKS'] ?? '') ?? 10,
    );
    if (script == null) {
      stdout.writeln('mock_hud_scenario_unknown scenario=$hudScenario');
    } else {
      startScenario = () {
        startScenario = null;
        stdout.writeln('hud_scenario_started scenario=$hudScenario');
        for (final step in script) {
          Future<void>.delayed(
            Duration(milliseconds: step.step * hudStepDelay.inMilliseconds),
            () {
              if (socket.readyState != WebSocket.open) {
                return;
              }
              final type = step.message['type'];
              stdout.writeln('hud_push_sent step=${step.step} type=$type');
              socket.add(jsonEncode(step.message));
            },
          );
        }
      };
      // The phone rejects HUD documents while Agent HUD is off, so by
      // default the script waits for ui.capabilities with sliceMode true.
      // MOCK_HUD_WAIT_SLICE=0 pushes on connect instead.
      if (environment['MOCK_HUD_WAIT_SLICE'] == '0') {
        startScenario!();
      }
    }
  }
  if (proactiveMessage != null &&
      proactiveMessage.isNotEmpty &&
      agents.isNotEmpty) {
    Future<void>.delayed(proactiveDelay, () {
      if (socket.readyState != WebSocket.open) {
        return;
      }
      eventId++;
      stdout.writeln('proactive_message_sent event_id=$eventId');
      socket.add(
        jsonEncode(<String, Object>{
          'type': 'message.progress',
          'event_id': eventId,
          'agent': agents.first,
          'payload': <String, Object>{'message': proactiveMessage},
        }),
      );
    });
  }
  socket.listen((value) async {
    Object? decoded;
    try {
      decoded = jsonDecode('$value');
    } on Object {
      return;
    }
    if (decoded is! Map<String, dynamic>) {
      return;
    }
    final type = decoded['type'];
    if (type == 'connection.resume') {
      return;
    }
    if (type == 'decision.response') {
      // Synthetic scenario data only; never log transcripts or secrets.
      final decisionRequestId = decoded['request_id'];
      stdout.writeln(
        'decision_response_received '
        'decision_id=${decoded['decisionId']} '
        'choice_id=${decoded['choiceId']} '
        'choice_ids=${(decoded['choiceIds'] as List?)?.join('+') ?? ''} '
        'confirmed=${decoded['confirmed']} '
        'request_id_present=${decisionRequestId is String}',
      );
      if (decisionRequestId is String) {
        if (acknowledgementDelay > Duration.zero) {
          await Future<void>.delayed(acknowledgementDelay);
        }
        if (socket.readyState != WebSocket.open) {
          return;
        }
        if (decisionReject) {
          socket.add(
            jsonEncode(<String, Object>{
              'type': 'message.error',
              'request_id': decisionRequestId,
              'error': <String, Object>{'code': 'decision_rejected'},
            }),
          );
        } else {
          socket.add(
            jsonEncode(<String, Object>{
              'type': 'message.accepted',
              'request_id': decisionRequestId,
              'ok': true,
              'result': <String, Object>{'sent': true},
            }),
          );
        }
      }
      return;
    }
    if (type == 'ui.capabilities') {
      final components = decoded['components'];
      stdout.writeln(
        'hud_capabilities_received '
        'contract_revision=${decoded['contractRevision']} '
        'slice_mode=${decoded['sliceMode']} '
        'components=${components is List ? components.length : 0}',
      );
      if (decoded['sliceMode'] == true) {
        startScenario?.call();
      }
      return;
    }
    if (type == 'ui.rendered') {
      final lint = decoded['lint'];
      stdout.writeln(
        'hud_rendered_received '
        'document_id=${decoded['documentId']} '
        'status=${decoded['status']} '
        'lint=${lint is List ? lint.length : 0}',
      );
      return;
    }
    if (type == 'ui.template.result') {
      // Contract revision 9. Names and statuses only, never bodies.
      final warnings = decoded['warnings'];
      stdout.writeln(
        'hud_template_result_received '
        'name=${decoded['name']} '
        'status=${decoded['status']} '
        'warnings=${warnings is List ? warnings.length : 0}',
      );
      return;
    }
    if (type == 'ui.event') {
      // Contract revision 8: wearer actions that are not decisions. Log the
      // kind only; ids stay out of the output.
      // A menu pick names the scenario's synthetic item id.
      final item = decoded['kind'] == 'menu'
          ? ' item=${decoded['elementId']}'
          : '';
      stdout.writeln('hud_event_received kind=${decoded['kind']}$item');
      return;
    }
    if (type == 'ui.preview.result') {
      final png = decoded['png'];
      stdout.writeln(
        'hud_preview_received bytes=${png is String ? png.length : 0}',
      );
      return;
    }
    if (type == 'message.send') {
      final requestId = decoded['request_id'];
      final agent = decoded['agent'];
      final message = decoded['message'];
      if (requestId is! String || agent is! String || message is! String) {
        return;
      }
      stdout.writeln('signal_received characters=${message.length}');
      if (acknowledgementDelay > Duration.zero) {
        await Future<void>.delayed(acknowledgementDelay);
      }
      socket.add(
        jsonEncode(<String, Object>{
          'type': 'message.accepted',
          'request_id': requestId,
          'ok': true,
          'result': <String, Object>{'sent': true},
        }),
      );
      eventId++;
      socket.add(
        jsonEncode(<String, Object>{
          'type': 'message.progress',
          'event_id': eventId,
          'request_id': requestId,
          'agent': agent,
          'payload': <String, Object>{
            'message': 'Mock server received the signal.',
          },
        }),
      );
      return;
    }
    if (type == 'summary.request') {
      final requestId = decoded['request_id'];
      final agent = decoded['agent'];
      if (requestId is! String || agent is! String) {
        return;
      }
      eventId++;
      socket.add(
        jsonEncode(<String, Object>{
          'type': 'summary.result',
          'event_id': eventId,
          'request_id': requestId,
          'agent': agent,
          'result': <String, Object>{'summary': 'Mock server summary signal.'},
        }),
      );
    }
  });
}
