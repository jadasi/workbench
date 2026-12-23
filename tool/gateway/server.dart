/// The Work Bench agent protocol (docs/VOICE_WEBSOCKET.md), server side.
/// The phone connects to us.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'backends.dart';
import 'chat.dart';
import 'life_log.dart';
import 'mcp.dart';
import 'phone_link.dart';
import 'reminders.dart';
import 'tools.dart';

/// Slower than this and the wearer sees a "thinking" surface.
const Duration thinkingAfter = Duration(milliseconds: 1500);

/// How long a widget stays up to confirm a spoken edit.
const int confirmationSeconds = 12;

final class Gateway {
  Gateway({
    required this.glasses,
    required this.tools,
    required this.backends,
    required this.secret,
    required this.mcpToken,
    this.log,
  });

  final Glasses glasses;
  final List<GatewayTool> tools;

  /// Agent name to backend; the names are what the wearer says after "Hey".
  final Map<String, AgentBackend> backends;
  final String secret;
  final String mcpToken;
  final void Function(String line)? log;

  HttpServer? _server;

  /// Local agents reach `/mcp` here when the phone's address is not loopback.
  HttpServer? _loopback;
  Timer? _clock;
  bool _reminding = false;
  Future<void> _turns = Future<void>.value();
  final List<String> _seenRequests = <String>[];
  final Map<String, List<Exchange>> _history = <String, List<Exchange>>{};
  /// Starts from the clock so ids keep increasing across restarts.
  int _eventId = DateTime.now().millisecondsSinceEpoch;

  int get port => _server!.port;

  Future<void> start(String host, int port) async {
    if (secret.isEmpty || mcpToken.isEmpty) {
      throw ArgumentError('The gateway needs a secret and an MCP token.');
    }
    final server = _server = await HttpServer.bind(host, port);
    server.listen((request) => unawaited(_handle(request)));
    final address = server.address;
    if (!address.isLoopback && address.address != '0.0.0.0') {
      final local = _loopback = await HttpServer.bind(
        InternetAddress.loopbackIPv4,
        server.port,
      );
      local.listen((request) => unawaited(_handle(request)));
    }
    _clock = Timer.periodic(
      const Duration(seconds: 1),
      (_) => unawaited(fireReminders(DateTime.now())),
    );
  }

  Future<void> stop() async {
    _clock?.cancel();
    await glasses.phone?.socket.close();
    await _server?.close(force: true);
    await _loopback?.close(force: true);
  }

  /// Shows what is due. A reminder stays until the glasses take it, so one
  /// that fires while they are off appears when they are back.
  Future<void> fireReminders(DateTime now) async {
    if (_reminding) {
      return;
    }
    _reminding = true;
    try {
      final store = glasses.reminders;
      for (final reminder in store.due(now)) {
        if (now.difference(reminder.at) > reminderGiveUp) {
          store.remove(reminder);
          log?.call('reminder_missed');
          continue;
        }
        final link = glasses.phone;
        if (link == null || !link.sliceMode) {
          continue;
        }
        reminder.retryAt = now.add(reminderRetry);
        if (!reminder.announced) {
          reminder.announced = true;
          store.save();
          link.send(<String, Object?>{
            'type': 'message.completed',
            'event_id': ++_eventId,
            'request_id': reminder.id,
            'agent': backends.keys.first,
            'payload': <String, Object>{
              'completion_message': 'Reminder: ${reminder.text}',
            },
          });
        }
        final result = await link.render(<String, Object?>{
          'documentId': 'reminder-${reminder.id}',
          'space': 'interrupt',
          'priority': 'p1',
          'ttl': 60,
          'blocks': <Map<String, Object?>>[
            {
              'id': 'head',
              'type': 'header',
              'props': {'title': 'Reminder'},
            },
            {
              'id': 'text',
              'type': 'text',
              'props': {'text': clipUtf8(reminder.text, maximumBodyBytes)},
            },
          ],
        }, wake: true);
        const unseen = {'rejected', 'unconfirmed', 'superseded'};
        if (!unseen.contains(result['status'])) {
          store.remove(reminder);
          log?.call('reminder_shown');
        }
      }
    } finally {
      _reminding = false;
    }
  }

  static bool _equal(String a, String b) {
    var difference = a.length ^ b.length;
    for (var i = 0; i < a.length; i++) {
      difference |= a.codeUnitAt(i) ^ b.codeUnitAt(i % max(1, b.length));
    }
    return difference == 0;
  }

  bool _authorized(HttpRequest request, String expected) {
    final bearer = request.headers.value('authorization') ?? '';
    final voice = request.headers.value('x-voice-api-token') ?? '';
    return _equal(bearer, 'Bearer $expected') || _equal(voice, expected);
  }

  Future<void> _handle(HttpRequest request) async {
    try {
      if (request.uri.path == '/mcp') {
        await _handleMcp(request);
      } else if (request.uri.path != '/ws' ||
          !WebSocketTransformer.isUpgradeRequest(request)) {
        request.response.statusCode = HttpStatus.notFound;
        await request.response.close();
      } else if (!_authorized(request, secret)) {
        request.response.statusCode = HttpStatus.unauthorized;
        await request.response.close();
      } else {
        _accept(await WebSocketTransformer.upgrade(request));
      }
    } on Object catch (e) {
      log?.call('request_failed error=${e.runtimeType}');
    }
  }

  Future<void> _handleMcp(HttpRequest request) async {
    // A browser page must not be able to drive the glasses.
    final response = request.response;
    // Agents that use it run on this computer, even when the phone does not.
    if (request.connectionInfo?.remoteAddress.isLoopback != true ||
        request.headers.value('origin') != null ||
        !_authorized(request, mcpToken)) {
      response.statusCode = HttpStatus.unauthorized;
    } else if (request.method != 'POST') {
      response.statusCode = HttpStatus.methodNotAllowed;
    } else {
      final body =
          jsonDecode(await utf8.decodeStream(request)) as Map<String, dynamic>;
      final reply = await handleMcp(body, tools);
      if (reply == null) {
        response.statusCode = HttpStatus.accepted;
      } else {
        response.headers.contentType = ContentType.json;
        response.add(utf8.encode(jsonEncode(reply)));
      }
    }
    await response.close();
  }

  void _accept(WebSocket socket) {
    // One wearer: a newer connection replaces the old one.
    final previous = glasses.phone?.socket;
    final link = PhoneLink(socket);
    glasses
      ..phone = link
      ..openView = null;
    unawaited(previous?.close() ?? Future<void>.value());
    socket.pingInterval = const Duration(seconds: 20);
    link.send(<String, Object?>{
      'type': 'connection.ready',
      'version': 1,
      'agents': backends.keys.toList(),
      'agent_controls': <String>['message.send'],
      'session_controls': <String>[],
    });
    log?.call('phone_connected');
    socket.listen(
      (data) => _receive(link, data),
      onDone: () {
        if (identical(glasses.phone, link)) {
          glasses.phone = null;
        }
        log?.call('phone_disconnected');
      },
      onError: (Object _) {},
    );
  }

  void _accepted(PhoneLink link, Object requestId) {
    link.send(<String, Object?>{
      'type': 'message.accepted',
      'request_id': requestId,
      'ok': true,
      'result': <String, Object>{'sent': true},
    });
  }

  /// Phones retry with the same id; run each request once.
  bool _firstTime(String requestId) {
    if (_seenRequests.contains(requestId)) {
      return false;
    }
    _seenRequests.add(requestId);
    if (_seenRequests.length > 512) {
      _seenRequests.removeAt(0);
    }
    return true;
  }

  void _receive(PhoneLink link, Object? data) {
    final Map<String, dynamic> message;
    try {
      message = jsonDecode(data! as String) as Map<String, dynamic>;
    } on Object {
      return;
    }
    switch (message['type']) {
      case 'ui.capabilities':
        final wasOn = link.sliceMode;
        link
          ..contractRevision = message['contractRevision'] as int? ?? 0
          ..sliceMode = message['sliceMode'] == true;
        if (link.sliceMode && !wasOn) {
          unawaited(glasses.publishAll());
        }
      case 'ui.rendered':
        link.onRendered(message);
      case 'ui.event':
        unawaited(_event(message));
      case 'decision.response':
        link.onDecision(message);
        final requestId = message['request_id'];
        if (requestId != null) {
          _accepted(link, requestId);
        }
      case 'message.send':
        final requestId = message['request_id'];
        final agent = message['agent'];
        final text = message['message'];
        if (requestId is! String || agent is! String || text is! String) {
          return;
        }
        if (!backends.containsKey(agent)) {
          link.send(<String, Object?>{
            'type': 'message.error',
            'request_id': requestId,
            'error': <String, Object>{'code': 'unknown_agent'},
          });
          return;
        }
        _accepted(link, requestId);
        if (_firstTime(requestId)) {
          // One bad turn must not stop the ones after it.
          _turns = _turns
              .then((_) => _turn(agent, requestId, text))
              .catchError((Object e) {
                log?.call('turn_failed error=${e.runtimeType}');
              });
        }
      case 'transcript.segment':
        final requestId = message['request_id'];
        final text = message['text'];
        if (requestId is! String || text is! String) {
          return;
        }
        if (_firstTime(requestId)) {
          glasses.lifeLog.add(
            Utterance(
              DateTime.tryParse('${message['at']}')?.toLocal() ??
                  DateTime.now(),
              text,
            ),
          );
        }
        _accepted(link, requestId);
      case 'transcript.purge':
        final requestId = message['request_id'];
        final since = DateTime.tryParse('${message['since']}');
        if (requestId is! String || since == null) {
          return;
        }
        final removed = glasses.lifeLog.purgeSince(since.toLocal());
        _history.clear();
        log?.call('transcripts_purged count=$removed');
        _accepted(link, requestId);
    }
  }

  Future<void> _event(Map<String, dynamic> event) async {
    final kind = event['kind'];
    final documentId = '${event['documentId']}';
    final elementId = event['elementId'];
    final isView = documentId.startsWith('view-');
    if (!isView && !documentId.startsWith('widget-')) {
      return;
    }
    final widget = glasses
        .widgets
        .widgets[documentId.substring(isView ? 5 : 7)];
    if (widget == null) {
      return;
    }
    if (kind == 'dismiss' && isView) {
      glasses.openView = null;
    } else if (kind == 'open' && !isView) {
      await glasses.show(widget);
    } else if (kind == 'open' && elementId is String) {
      final item = widget.items.where((i) => i.id == elementId).firstOrNull;
      if (item != null) {
        item.done = !item.done;
        await glasses.changed(widget);
      }
    } else if (kind == 'menu' && elementId == 'clear-done') {
      widget.items.removeWhere((i) => i.done);
      await glasses.changed(widget);
    }
  }

  Future<void> _turn(String agent, String requestId, String said) async {
    final history = _history.putIfAbsent(agent, () => <Exchange>[]);
    final exchange = Exchange(said);
    history.add(exchange);
    if (history.length > chatHistory) {
      history.removeAt(0);
    }
    final effects = glasses.effects = TurnEffects();

    var thinking = false;
    final timer = Timer(thinkingAfter, () {
      if (!effects.showedSurface && effects.editedWidgets.isEmpty) {
        thinking = true;
        unawaited(
          glasses.phone?.render(chatDocument(agent, history), wake: true),
        );
      }
    });

    final clock = Stopwatch()..start();
    String reply;
    var failed = false;
    try {
      reply = plainText(
        await backends[agent]!.respond(
          AgentTurn(agent, said, systemPrompt(agent, glasses)),
        ),
      );
    } on Object catch (e) {
      log?.call('backend_failed error=${e.runtimeType}');
      reply = '$agent could not answer. Check the gateway.';
      failed = true;
    } finally {
      timer.cancel();
    }
    if (reply.isEmpty) {
      reply = 'Done.';
    }
    exchange.reply = reply;
    log?.call(
      'turn_done ms=${clock.elapsedMilliseconds} '
      'characters=${reply.length}',
    );

    final link = glasses.phone;
    if (link == null) {
      return;
    }
    // The phone's Messages tab always gets the words.
    link.send(<String, Object?>{
      'type': 'message.completed',
      'event_id': ++_eventId,
      'request_id': requestId,
      'agent': agent,
      'payload': <String, Object>{'completion_message': reply},
    });
    final edited = effects.editedWidgets.lastOrNull;
    final widget = edited == null ? null : glasses.widgets.widgets[edited];
    if (effects.showedSurface) {
      if (thinking) link.clear(chatDocumentId);
    } else if (widget != null && !failed && reply.length <= 80) {
      // Seeing the list change is the confirmation.
      if (thinking) link.clear(chatDocumentId);
      await glasses.show(widget, ttlSeconds: confirmationSeconds);
    } else {
      await link.render(chatDocument(agent, history), wake: true);
    }
  }
}
