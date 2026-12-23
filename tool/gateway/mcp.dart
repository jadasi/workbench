/// The gateway's tools as a Model Context Protocol server over HTTP, for
/// agents that run their own loop (Claude Code, Hermes, others).
library;

import 'dart:convert';

import 'tools.dart';

const String mcpProtocolVersion = '2025-06-18';

/// Handles one JSON-RPC message. Returns null for notifications.
Future<Map<String, Object?>?> handleMcp(
  Map<String, dynamic> message,
  List<GatewayTool> tools,
) async {
  final id = message['id'];
  if (id == null) {
    return null;
  }
  Map<String, Object?> result(Object? value) => <String, Object?>{
    'jsonrpc': '2.0',
    'id': id,
    'result': value,
  };
  Map<String, Object?> error(int code, String text) => <String, Object?>{
    'jsonrpc': '2.0',
    'id': id,
    'error': <String, Object>{'code': code, 'message': text},
  };
  final params = message['params'] as Map<String, dynamic>? ?? const {};
  switch (message['method']) {
    case 'initialize':
      return result({
        'protocolVersion': params['protocolVersion'] ?? mcpProtocolVersion,
        'capabilities': {'tools': <String, Object>{}},
        'serverInfo': {'name': 'workbench-glasses', 'version': '1'},
      });
    case 'ping':
      return result(<String, Object>{});
    case 'tools/list':
      return result({
        'tools': [
          for (final tool in tools)
            {
              'name': tool.name,
              'description': tool.description,
              'inputSchema': tool.schema,
            },
        ],
      });
    case 'tools/call':
      final matches = tools.where((t) => t.name == params['name']);
      if (matches.isEmpty) {
        return error(-32602, 'Unknown tool');
      }
      String text;
      var failed = false;
      try {
        text = await matches.first.run(
          Map<String, dynamic>.from(
            params['arguments'] as Map? ?? const <String, dynamic>{},
          ),
        );
      } on Object catch (e) {
        text = e is StateError ? e.message : jsonEncode('$e');
        failed = true;
      }
      return result({
        'content': [
          {'type': 'text', 'text': text},
        ],
        'isError': failed,
      });
    default:
      return error(-32601, 'Method not found');
  }
}
