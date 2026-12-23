/// Model backends against fake servers, and the MCP tool surface.
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import '../../tool/gateway/backends.dart';
import '../../tool/gateway/chat.dart';
import '../../tool/gateway/life_log.dart';
import '../../tool/gateway/mcp.dart';
import '../../tool/gateway/tools.dart';
import '../../tool/gateway/widgets.dart';

/// Serves [replies] in order and records each request body.
Future<(HttpServer, List<Map<String, dynamic>>, List<HttpHeaders>)> fake(
  List<Map<String, Object?>> replies, {
  Map<String, String> headers = const {},
}) async {
  final server = await HttpServer.bind('127.0.0.1', 0);
  final bodies = <Map<String, dynamic>>[];
  final seen = <HttpHeaders>[];
  addTearDown(() => server.close(force: true));
  server.listen((request) async {
    seen.add(request.headers);
    bodies.add(
      jsonDecode(await utf8.decodeStream(request)) as Map<String, dynamic>,
    );
    request.response.headers.contentType = ContentType.json;
    headers.forEach(request.response.headers.set);
    request.response.write(jsonEncode(replies[bodies.length - 1]));
    await request.response.close();
  });
  return (server, bodies, seen);
}

Map<String, Object?> says(String? content, {List<Object>? calls}) => {
  'choices': [
    {
      'message': {
        'role': 'assistant',
        'content': content,
        'tool_calls': ?calls,
      },
    },
  ],
};

void main() {
  const turn = AgentTurn('Hermes', 'add milk', 'system');

  Glasses glasses() => Glasses(WidgetStore(), LifeLog());

  test('an OpenAI-compatible model runs tools, then answers', () async {
    final view = glasses();
    final (server, bodies, _) = await fake([
      says(
        null,
        calls: [
          {
            'id': 'c1',
            'type': 'function',
            'function': {
              'name': 'checklist_edit',
              'arguments': jsonEncode({
                'widget': 'shopping list',
                'op': 'add',
                'items': ['milk'],
              }),
            },
          },
        ],
      ),
      says('Added milk.'),
    ]);
    final backend = OpenAiBackend(
      baseUrl: Uri.parse('http://127.0.0.1:${server.port}/v1/'),
      model: 'synthetic',
      tools: gatewayTools(view),
    );

    expect(await backend.respond(turn), 'Added milk.');
    expect(view.widgets.find('shopping')!.items.single.text, 'milk');
    expect((bodies.last['messages'] as List).last['role'], 'tool');
  });

  test('Hermes keeps its session between turns', () async {
    final (server, _, headers) = await fake(
      [says('one'), says('two')],
      headers: {'x-hermes-session-id': 'synthetic-session'},
    );
    final backend = HermesBackend(
      baseUrl: Uri.parse('http://127.0.0.1:${server.port}/v1/'),
      apiKey: 'synthetic-key',
    );
    expect(await backend.respond(turn), 'one');
    expect(await backend.respond(turn), 'two');
    expect(headers.first.value('x-hermes-session-id'), isNull);
    expect(headers.last.value('x-hermes-session-id'), 'synthetic-session');
    expect(headers.last.value('authorization'), 'Bearer synthetic-key');
  });

  test('a command agent gets the words on stdin', () async {
    expect(await CommandBackend(['cat']).respond(turn), 'add milk');
  }, testOn: '!windows');

  test('Claude gets the gateway tools and nothing else', () {
    final arguments = ClaudeCliBackend(
      mcpConfig: File('mcp.json'),
    ).arguments(turn);
    String after(String flag) => arguments[arguments.indexOf(flag) + 1];
    expect(after('--tools'), '');
    expect(after('--setting-sources'), '');
    expect(arguments, contains('--strict-mcp-config'));
    expect(after('--allowedTools'), 'mcp__glasses');
  });

  test('MCP lists and calls tools, and reports failures', () async {
    final tools = gatewayTools(glasses());
    Future<Map<String, Object?>?> rpc(String method, [Object? params]) =>
        handleMcp({'id': 1, 'method': method, 'params': ?params}, tools);

    final listed = (await rpc('tools/list'))!['result']! as Map;
    expect(
      [for (final t in listed['tools'] as List) t['name']],
      containsAll(['checklist_edit', 'transcript_conversation']),
    );
    final missing = (await rpc('tools/call', <String, dynamic>{
      'name': 'widget_show',
      'arguments': <String, dynamic>{'widget': 'nothing'},
    }))!['result']! as Map;
    expect(missing['isError'], isTrue);
    expect(
      await handleMcp({'method': 'notifications/initialized'}, tools),
      isNull,
    );
  });

  test('no agent tool can add a feed, grant sharing, or delete speech', () {
    for (final tool in gatewayTools(glasses())) {
      expect(
        tool.name,
        isNot(matches(RegExp('source|grant|share|purge|forget|delete'))),
      );
    }
  });

  test('markdown is stripped for the glasses', () {
    expect(
      plainText('## Plan\n**Buy** `milk` [here](http://example.invalid)\n- eggs'),
      'Plan\nBuy milk here\n• eggs',
    );
  });
}
