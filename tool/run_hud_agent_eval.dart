/// C4d model layer: runs the golden HUD prompts through a real model using
/// only the checked-in agent contract (AGENT_HUD_GUIDE.md as the system
/// prompt, hud_tools.schema.json as the tools), then scores each tool call
/// with the same scorer the offline layer uses.
///
/// Off by default and never part of `flutter test`: it runs only when
/// `HUD_EVAL_MODEL_RUN=1` is set, because each run calls a model (and a
/// hosted model bills per token).
///
/// Anthropic (default):
///
/// ```sh
/// ant auth login   # or set ANTHROPIC_API_KEY
/// HUD_EVAL_MODEL_RUN=1 dart run tool/run_hud_agent_eval.dart \
///   --out "$(mktemp -d)/hud-eval" [--model claude-opus-5-5] \
///   [--effort medium] [--limit 10] [--repairs 2]
/// ```
///
/// Any OpenAI-compatible chat-completions server (for example a local
/// llama.cpp server). The base URL and key come from the environment so a
/// private address never enters the repository:
///
/// ```sh
/// HUD_EVAL_MODEL_RUN=1 \
/// HUD_EVAL_OPENAI_BASE_URL=http://<host>:<port>/v1 \
/// HUD_EVAL_OPENAI_API_KEY=<key> \
/// dart run tool/run_hud_agent_eval.dart --provider openai \
///   --model <served-model-id> --out "$(mktemp -d)/hud-eval"
/// ```
///
/// Anthropic credentials: `ANTHROPIC_API_KEY` (x-api-key) or
/// `ANTHROPIC_AUTH_TOKEN` (bearer, for example from
/// `ant auth print-credentials --access-token`). Nothing is written into the
/// repository. The report contains case ids, scores, error codes, the
/// provider and model id, and the contract revision; never a secret or a
/// server address.
library;

import 'dart:convert';
import 'dart:io';

import 'package:even_g2_r1_poc/src/glass/hud_wire.dart';

import 'hud_agent_eval.dart';

const String _casesPath = 'test/glass/agent_eval/golden_cases.json';
const String _guidePath = 'docs/glass-driver/AGENT_HUD_GUIDE.md';
const String _schemaPath = 'docs/glass-driver/agent/hud_tools.schema.json';
const String _apiVersion = '2026-10-21';
const String _fallbackBeta = 'server-side-fallback-2026-07-01';

Future<void> main(List<String> args) async {
  if (Platform.environment['HUD_EVAL_MODEL_RUN'] != '1') {
    stderr.writeln(
      'Refusing to run: set HUD_EVAL_MODEL_RUN=1. Each run calls a model '
      'API, and hosted models bill per token.',
    );
    exitCode = 2;
    return;
  }
  final options = _parseArgs(args);
  final outDir = options['out'];
  if (outDir == null) {
    stderr.writeln('Pass --out <directory outside the repository>.');
    exitCode = 2;
    return;
  }
  final provider = options['provider'] ?? 'anthropic';
  final effort = options['effort'] ?? 'medium';
  final repairs = int.parse(options['repairs'] ?? '2');
  final limit = int.tryParse(options['limit'] ?? '');

  final schemas = jsonDecode(File(_schemaPath).readAsStringSync()) as List;
  final system = File(_guidePath).readAsStringSync();
  final client = HttpClient()..idleTimeout = const Duration(seconds: 30);

  final _Backend backend;
  final String model;
  switch (provider) {
    case 'anthropic':
      final apiKey = Platform.environment['ANTHROPIC_API_KEY'];
      final authToken = Platform.environment['ANTHROPIC_AUTH_TOKEN'];
      if ((apiKey == null || apiKey.isEmpty) &&
          (authToken == null || authToken.isEmpty)) {
        stderr.writeln(
          'No credentials: run `ant auth login` and export '
          'ANTHROPIC_AUTH_TOKEN from `ant auth print-credentials '
          '--access-token`, or set ANTHROPIC_API_KEY.',
        );
        exitCode = 2;
        return;
      }
      model = options['model'] ?? 'claude-opus-5-5';
      backend = _AnthropicBackend(
        client: client,
        model: model,
        effort: effort,
        system: system,
        schemas: schemas,
        apiKey: apiKey,
        authToken: authToken,
      );
    case 'openai':
      final baseUrl = Platform.environment['HUD_EVAL_OPENAI_BASE_URL'];
      final modelOption = options['model'];
      if (baseUrl == null || baseUrl.isEmpty || modelOption == null) {
        stderr.writeln(
          'The openai provider needs HUD_EVAL_OPENAI_BASE_URL and --model.',
        );
        exitCode = 2;
        return;
      }
      model = modelOption;
      backend = _OpenAiBackend(
        client: client,
        baseUrl: baseUrl,
        apiKey: Platform.environment['HUD_EVAL_OPENAI_API_KEY'],
        model: model,
        system: system,
        schemas: schemas,
        maxTokens: int.parse(options['max-tokens'] ?? '8000'),
      );
    default:
      stderr.writeln('Unknown --provider $provider (anthropic or openai).');
      exitCode = 2;
      return;
  }

  var cases = [
    for (final raw in jsonDecode(File(_casesPath).readAsStringSync()) as List)
      HudEvalCase.fromJson(raw as Map<String, dynamic>),
  ];
  if (limit != null) {
    cases = cases.take(limit).toList();
  }

  final rows = <Map<String, Object?>>[];
  final results = <HudEvalResult>[];
  final started = DateTime.now();
  try {
    for (final evalCase in cases) {
      final caseStarted = DateTime.now();
      final run = await _runCase(backend, evalCase, repairs: repairs);
      run.report['seconds'] =
          DateTime.now().difference(caseStarted).inMilliseconds / 1000;
      rows.add(run.report);
      if (run.finalResult != null) {
        results.add(run.finalResult!);
      }
      stdout.writeln(
        'case=${evalCase.id} tool=${run.report['tool']} '
        'first_try_valid=${run.firstResult?.schemaValid ?? false} '
        'passed=${run.finalResult?.passed ?? false} '
        'repairs=${run.repairsUsed} '
        'violations=${run.finalResult?.decisionSafetyViolations ?? 0} '
        'stop=${run.report['stopReason']}',
      );
    }
  } finally {
    client.close(force: true);
  }

  final summary = summarize(results);
  final firstTryValid = rows
      .where((row) => row['firstTryValid'] == true)
      .length;
  final unanswered = rows.length - results.length;
  final report = <String, Object?>{
    'provider': provider,
    'model': model,
    if (provider == 'anthropic') 'effort': effort,
    'contractRevision': hudContractRevision,
    'cases': rows.length,
    'answered': results.length,
    'unanswered': unanswered,
    'firstTryValidRate': rows.isEmpty ? 0 : firstTryValid / rows.length,
    // Rates below are over answered cases; unanswered cases count as fails
    // in passRateOverAll.
    'validWithinRepairsRate': summary.firstTryValidRate,
    'componentChoiceAccuracy': summary.componentChoiceAccuracy,
    'lintCleanRate': summary.lintCleanRate,
    'passRate': summary.passRate,
    'passRateOverAll': rows.isEmpty
        ? 0
        : rows.where((row) => row['passed'] == true).length / rows.length,
    'decisionSafetyViolations': summary.decisionSafetyViolations,
    'inputTokens': rows.fold<int>(
      0,
      (sum, row) => sum + (row['inputTokens'] as int? ?? 0),
    ),
    'outputTokens': rows.fold<int>(
      0,
      (sum, row) => sum + (row['outputTokens'] as int? ?? 0),
    ),
    'wallSeconds': DateTime.now().difference(started).inSeconds,
    'results': rows,
  };
  final dir = Directory(outDir)..createSync(recursive: true);
  final file = File('${dir.path}/hud_eval_report.json')
    ..writeAsStringSync(
      '${const JsonEncoder.withIndent('  ').convert(report)}\n',
    );
  stdout.writeln(
    'summary pass_rate_over_all=${report['passRateOverAll']} '
    'unanswered=$unanswered '
    'decision_safety_violations=${summary.decisionSafetyViolations} '
    'report=${file.path}',
  );
  if (summary.decisionSafetyViolations > 0) {
    exitCode = 1;
  }
}

/// One model turn, normalized across providers.
final class _Turn {
  _Turn({
    required this.stopReason,
    required this.inputTokens,
    required this.outputTokens,
    this.toolId,
    this.toolName,
    this.input,
    this.servedByFallback = false,
    this.inputParseError = false,
  });

  final String? stopReason;
  final int inputTokens;
  final int outputTokens;
  final String? toolId;
  final String? toolName;
  final Map<String, dynamic>? input;
  final bool servedByFallback;

  /// The model emitted tool arguments that were not a JSON object.
  final bool inputParseError;
}

/// A provider conversation for one case.
abstract interface class _Backend {
  /// Starts a fresh conversation with [user] as the first message.
  void start(String user);

  /// Sends the conversation and returns the model's turn.
  Future<_Turn> next();

  /// Appends the model's last turn and a tool-error result for [turn].
  void addRepair(_Turn turn, String errors);
}

final class _CaseRun {
  _CaseRun(this.report, this.firstResult, this.finalResult, this.repairsUsed);

  final Map<String, Object?> report;
  final HudEvalResult? firstResult;
  final HudEvalResult? finalResult;
  final int repairsUsed;
}

Future<_CaseRun> _runCase(
  _Backend backend,
  HudEvalCase evalCase, {
  required int repairs,
}) async {
  backend.start(
    '${evalCase.prompt}\n\nRespond with exactly one HUD tool call.',
  );
  HudEvalResult? first;
  HudEvalResult? last;
  var repairsUsed = 0;
  var inputTokens = 0;
  var outputTokens = 0;
  String? stopReason;
  String? toolName;
  String? failure;
  Map<String, dynamic>? finalInput;
  var servedByFallback = false;

  for (var attempt = 0; attempt <= repairs; attempt++) {
    final _Turn turn;
    try {
      turn = await backend.next();
    } on Object catch (error) {
      failure = error.runtimeType.toString();
      break;
    }
    inputTokens += turn.inputTokens;
    outputTokens += turn.outputTokens;
    stopReason = turn.stopReason;
    servedByFallback = servedByFallback || turn.servedByFallback;
    if (turn.toolName == null) {
      break;
    }
    toolName = turn.toolName;
    finalInput = turn.input;
    final result = scoreHudToolCall(
      evalCase,
      toolName: toolName!,
      input: turn.input ?? <String, dynamic>{},
    );
    first ??= result;
    last = result;
    if (result.schemaValid || attempt == repairs) {
      break;
    }
    repairsUsed += 1;
    backend.addRepair(
      turn,
      turn.inputParseError
          ? 'Rejected by the phone: the tool arguments were not a JSON '
                'object.'
          : 'Rejected by the phone: ${result.errors.join('; ')}',
    );
  }

  return _CaseRun(
    {
      'caseId': evalCase.id,
      'intent': evalCase.intent,
      'stopReason': stopReason,
      'servedByFallback': servedByFallback,
      'requestFailure': ?failure,
      'tool': toolName,
      'firstTryValid': first?.schemaValid ?? false,
      'validAfterRepairs': last?.schemaValid ?? false,
      'componentChoiceOk': last?.componentChoiceOk ?? false,
      'lintClean': last?.lintClean ?? false,
      'densityOk': last?.densityOk ?? false,
      'decisionSafetyViolations': last?.decisionSafetyViolations ?? 0,
      'passed': last?.passed ?? false,
      'repairsUsed': repairsUsed,
      'errors': last?.errors ?? const <String>[],
      // Synthetic prompts only; kept for diagnosis in the report, which is
      // written outside the repository.
      'input': ?finalInput,
      'inputTokens': inputTokens,
      'outputTokens': outputTokens,
    },
    first,
    last,
    repairsUsed,
  );
}

// --- Anthropic Messages API ----------------------------------------------------

final class _AnthropicBackend implements _Backend {
  _AnthropicBackend({
    required this.client,
    required this.model,
    required this.effort,
    required this.system,
    required List<dynamic> schemas,
    required this.apiKey,
    required this.authToken,
  }) : tools = <Map<String, Object?>>[
         for (final (index, tool) in schemas.indexed)
           {
             'name': (tool as Map)['name'],
             'description': tool['description'],
             'input_schema': tool['input_schema'],
             // One breakpoint after the last tool caches the guide (system)
             // and every tool definition across cases and repair turns.
             if (index == schemas.length - 1)
               'cache_control': {'type': 'ephemeral'},
           },
       ];

  final HttpClient client;
  final String model;
  final String effort;
  final String system;
  final List<Map<String, Object?>> tools;
  final String? apiKey;
  final String? authToken;
  final List<Map<String, Object?>> _messages = <Map<String, Object?>>[];
  List<dynamic> _lastContent = const [];

  @override
  void start(String user) {
    _messages
      ..clear()
      ..add({'role': 'user', 'content': user});
  }

  @override
  Future<_Turn> next() async {
    final response = await _postJson(
      client,
      Uri.parse('https://api.anthropic.com/v1/messages'),
      {
        'model': model,
        'max_tokens': 16000,
        'thinking': {'type': 'adaptive'},
        'output_config': {'effort': effort},
        'fallbacks': 'default',
        'system': system,
        'tools': tools,
        'tool_choice': {'type': 'auto'},
        'messages': _messages,
      },
      headers: {
        'anthropic-version': _apiVersion,
        'anthropic-beta': _fallbackBeta,
        if (apiKey != null && apiKey!.isNotEmpty)
          'x-api-key': apiKey!
        else
          'authorization': 'Bearer $authToken',
      },
    );
    final usage = response['usage'];
    final content = response['content'] as List? ?? const [];
    _lastContent = content;
    // Record when a fallback model served the turn, so a baseline is never
    // credited to the wrong model.
    final iterations = usage is Map ? usage['iterations'] as List? : null;
    final fallback =
        content.any((block) => block is Map && block['type'] == 'fallback') ||
        (iterations ?? const []).any(
          (step) => step is Map && step['type'] == 'fallback_message',
        );
    final stopReason = response['stop_reason'] as String?;
    final toolUse = stopReason == 'refusal' || stopReason == 'max_tokens'
        ? null
        : content.cast<Object?>().firstWhere(
            (block) => block is Map && block['type'] == 'tool_use',
            orElse: () => null,
          );
    final input = toolUse is Map ? toolUse['input'] : null;
    return _Turn(
      stopReason: stopReason,
      inputTokens: usage is Map
          ? (usage['input_tokens'] as num? ?? 0).toInt()
          : 0,
      outputTokens: usage is Map
          ? (usage['output_tokens'] as num? ?? 0).toInt()
          : 0,
      toolId: toolUse is Map ? toolUse['id'] as String? : null,
      toolName: toolUse is Map ? toolUse['name'] as String? : null,
      input: input is Map<String, dynamic> ? input : null,
      servedByFallback: fallback,
    );
  }

  @override
  void addRepair(_Turn turn, String errors) {
    // The full assistant content goes back unchanged (thinking blocks
    // included), followed by the phone's machine-readable errors.
    _messages
      ..add({'role': 'assistant', 'content': _lastContent})
      ..add({
        'role': 'user',
        'content': [
          {
            'type': 'tool_result',
            'tool_use_id': turn.toolId,
            'is_error': true,
            'content': errors,
          },
        ],
      });
  }
}

// --- OpenAI-compatible chat completions ---------------------------------------

final class _OpenAiBackend implements _Backend {
  _OpenAiBackend({
    required this.client,
    required String baseUrl,
    required this.apiKey,
    required this.model,
    required this.system,
    required List<dynamic> schemas,
    required this.maxTokens,
  }) : endpoint = Uri.parse(
         '${baseUrl.endsWith('/') ? baseUrl.substring(0, baseUrl.length - 1) : baseUrl}'
         '/chat/completions',
       ),
       tools = <Map<String, Object?>>[
         for (final tool in schemas)
           {
             'type': 'function',
             'function': {
               'name': (tool as Map)['name'],
               'description': tool['description'],
               'parameters': tool['input_schema'],
             },
           },
       ];

  final HttpClient client;
  final Uri endpoint;
  final String? apiKey;
  final String model;
  final String system;
  final List<Map<String, Object?>> tools;
  final int maxTokens;
  final List<Map<String, Object?>> _messages = <Map<String, Object?>>[];
  Map<String, Object?>? _lastAssistant;

  @override
  void start(String user) {
    _messages
      ..clear()
      ..add({'role': 'system', 'content': system})
      ..add({'role': 'user', 'content': user});
  }

  @override
  Future<_Turn> next() async {
    final response = await _postJson(
      client,
      endpoint,
      {
        'model': model,
        'messages': _messages,
        'tools': tools,
        'tool_choice': 'auto',
        'max_tokens': maxTokens,
        'temperature': 0,
      },
      headers: {
        if (apiKey != null && apiKey!.isNotEmpty)
          'authorization': 'Bearer $apiKey',
      },
    );
    final usage = response['usage'];
    final choices = response['choices'] as List? ?? const [];
    final choice = choices.isEmpty ? null : choices.first as Map;
    final message = choice?['message'] as Map?;
    _lastAssistant = message == null
        ? null
        : {
            'role': 'assistant',
            'content': message['content'] ?? '',
            if (message['tool_calls'] != null)
              'tool_calls': message['tool_calls'],
          };
    final calls = message?['tool_calls'] as List? ?? const [];
    final call = calls.isEmpty ? null : calls.first as Map;
    final function = call?['function'] as Map?;
    Map<String, dynamic>? input;
    var parseError = false;
    final arguments = function?['arguments'];
    if (arguments is String) {
      try {
        final decoded = jsonDecode(arguments);
        if (decoded is Map<String, dynamic>) {
          input = decoded;
        } else {
          parseError = true;
        }
      } on FormatException {
        parseError = true;
      }
    } else if (arguments is Map<String, dynamic>) {
      input = arguments;
    }
    return _Turn(
      stopReason: choice?['finish_reason'] as String?,
      inputTokens: usage is Map
          ? (usage['prompt_tokens'] as num? ?? 0).toInt()
          : 0,
      outputTokens: usage is Map
          ? (usage['completion_tokens'] as num? ?? 0).toInt()
          : 0,
      toolId: call?['id'] as String?,
      toolName: function?['name'] as String?,
      input: input,
      inputParseError: parseError,
    );
  }

  @override
  void addRepair(_Turn turn, String errors) {
    final assistant = _lastAssistant;
    if (assistant != null) {
      _messages.add(assistant);
    }
    _messages.add({
      'role': 'tool',
      'tool_call_id': turn.toolId ?? 'call-0',
      'content': errors,
    });
  }
}

// --- HTTP -----------------------------------------------------------------------

Future<Map<String, dynamic>> _postJson(
  HttpClient client,
  Uri uri,
  Map<String, Object?> body, {
  required Map<String, String> headers,
}) async {
  for (var attempt = 0; ; attempt++) {
    final request = await client.postUrl(uri);
    request.headers.set('content-type', 'application/json');
    headers.forEach(request.headers.set);
    request.add(utf8.encode(jsonEncode(body)));
    final response = await request.close().timeout(const Duration(minutes: 10));
    final text = await response.transform(utf8.decoder).join();
    if (response.statusCode == 200) {
      return jsonDecode(text) as Map<String, dynamic>;
    }
    final retryable =
        response.statusCode == 429 ||
        response.statusCode == 529 ||
        response.statusCode >= 500;
    if (!retryable || attempt >= 3) {
      // Neither the request body nor the server address is printed.
      throw HttpException(
        'Model API returned ${response.statusCode}: '
        '${text.length > 300 ? text.substring(0, 300) : text}',
      );
    }
    await Future<void>.delayed(Duration(seconds: 2 << attempt));
  }
}

Map<String, String> _parseArgs(List<String> args) {
  final options = <String, String>{};
  for (var i = 0; i < args.length; i++) {
    final arg = args[i];
    if (arg.startsWith('--') && i + 1 < args.length) {
      options[arg.substring(2)] = args[++i];
    }
  }
  return options;
}
