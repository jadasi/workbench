/// Work Bench agent gateway: the server the phone connects to.
///
///     dart run tool/gateway/main.dart --agent Hermes=hermes
///     dart run tool/gateway/main.dart --agent Claude=claude
///
/// See docs/GATEWAY.md.
library;

import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'backends.dart';
import 'life_log.dart';
import 'reminders.dart';
import 'server.dart';
import 'sources.dart';
import 'tools.dart';
import 'widgets.dart';

const String _usage = '''
usage: dart run tool/gateway/main.dart [options]
  --agent NAME=KIND   repeatable; KIND is claude, hermes, openai, scripted,
                      or command:<program and args>
  --host ADDRESS      default 127.0.0.1
  --port NUMBER       default 8787
  --state DIRECTORY   default <home>/.workbench-gateway
  --model NAME        model for claude or openai
environment:
  WORKBENCH_GATEWAY_SECRET  secret the phone sends (generated and saved if unset)
  HERMES_URL, API_SERVER_KEY            for hermes
  OPENAI_BASE_URL, OPENAI_API_KEY       for openai
''';

String _token() {
  final random = Random.secure();
  return base64Url
      .encode([for (var i = 0; i < 24; i++) random.nextInt(256)])
      .replaceAll('=', '');
}

/// Reads a token from [file], creating a private one the first time.
String _saved(File file) {
  if (file.existsSync()) {
    return file.readAsStringSync().trim();
  }
  file.parent.createSync(recursive: true);
  file.createSync();
  _private(file);
  final token = _token();
  file.writeAsStringSync(token);
  return token;
}

void _private(FileSystemEntity entity) {
  if (!Platform.isWindows) {
    Process.runSync('chmod', [
      entity is Directory ? '700' : '600',
      entity.path,
    ]);
  }
}

Future<void> main(List<String> args) async {
  final env = Platform.environment;
  final agents = <String, String>{};
  var host = '127.0.0.1';
  var port = 8787;
  var state = '${env['HOME'] ?? env['USERPROFILE']}/.workbench-gateway';
  String? model;
  for (var i = 0; i < args.length; i++) {
    final flag = args[i];
    String value() => i + 1 < args.length ? args[++i] : '';
    switch (flag) {
      case '--agent':
        final spec = value();
        final at = spec.indexOf('=');
        if (at < 1) {
          stderr.writeln(_usage);
          exit(64);
        }
        agents[spec.substring(0, at)] = spec.substring(at + 1);
      case '--host':
        host = value();
      case '--port':
        port = int.parse(value());
      case '--state':
        state = value();
      case '--model':
        model = value();
      default:
        stderr.writeln(_usage);
        exit(flag == '--help' ? 0 : 64);
    }
  }
  if (agents.isEmpty) {
    stderr.writeln(_usage);
    exit(64);
  }

  final directory = Directory(state)..createSync(recursive: true);
  _private(directory);
  final secretFile = File('${directory.path}/secret');
  final given = env['WORKBENCH_GATEWAY_SECRET']?.trim() ?? '';
  final secret = given.isEmpty ? _saved(secretFile) : given;
  final mcpToken = _saved(File('${directory.path}/mcp-token'));
  void log(String line) => stdout.writeln(line);

  final glasses = Glasses(
    WidgetStore(File('${directory.path}/widgets.json')),
    LifeLog(Directory('${directory.path}/transcripts')),
    log: log,
    reminders: ReminderStore(File('${directory.path}/reminders.json')),
  );
  final tools = gatewayTools(
    glasses,
    hudSchema: File.fromUri(
      Platform.script.resolve(
        '../../docs/glass-driver/agent/hud_tools.schema.json',
      ),
    ),
  );

  final mcpConfig = File('${directory.path}/mcp.json');
  final backends = <String, AgentBackend>{};
  for (final entry in agents.entries) {
    final kind = entry.value;
    backends[entry.key] = switch (kind) {
      'claude' => ClaudeCliBackend(
        mcpConfig: mcpConfig,
        model: model,
        workingDirectory: directory,
      ),
      'hermes' => HermesBackend(
        baseUrl: Uri.parse(env['HERMES_URL'] ?? 'http://127.0.0.1:8642/v1/'),
        apiKey: env['API_SERVER_KEY'] ?? '',
      ),
      'openai' => OpenAiBackend(
        baseUrl: Uri.parse(
          env['OPENAI_BASE_URL'] ?? 'http://127.0.0.1:11434/v1/',
        ),
        apiKey: env['OPENAI_API_KEY'],
        model: model ?? 'default',
        tools: tools,
      ),
      'scripted' => ScriptedBackend(glasses, tools),
      _ when kind.startsWith('command:') => CommandBackend(
        kind.substring(8).split(' '),
      ),
      _ => throw ArgumentError('Unknown agent kind "$kind"'),
    };
  }

  final gateway = Gateway(
    glasses: glasses,
    tools: tools,
    backends: backends,
    secret: secret,
    mcpToken: mcpToken,
    log: log,
  );
  await gateway.start(host, port);

  mcpConfig.createSync();
  _private(mcpConfig);
  mcpConfig.writeAsStringSync(
    jsonEncode({
      'mcpServers': {
        'glasses': {
          'type': 'http',
          'url': 'http://127.0.0.1:${gateway.port}/mcp',
          'headers': {'Authorization': 'Bearer $mcpToken'},
        },
      },
    }),
  );
  await WidgetSources(glasses, directory, log: log).start();

  log('gateway_ready port=${gateway.port} agents=${backends.keys.join(',')}');
  if (given.isEmpty) {
    log('phone secret is in ${secretFile.path}');
  }
  log('MCP config for agents that run their own loop: ${mcpConfig.path}');
}
