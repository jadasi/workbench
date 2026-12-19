/// C4d model layer: runs the golden HUD prompts through a real model using
/// only the checked-in agent contract (AGENT_HUD_GUIDE.md as the system
/// prompt, hud_tools.schema.json as the tools), then scores each tool call
/// with the same scorer the offline layer uses.
///
/// Off by default and never part of `flutter test`: every run spends real
/// money, so it runs only when `HUD_EVAL_MODEL_RUN=1` is set.
///
/// ```sh
/// ant auth login   # or set ANTHROPIC_API_KEY
/// HUD_EVAL_MODEL_RUN=1 dart run tool/run_hud_agent_eval.dart \
///   --out "$(mktemp -d)/hud-eval" [--model claude-opus-5-5] \
///   [--effort medium] [--limit 10] [--repairs 2]
/// ```
///
/// Credentials come from the environment only: `ANTHROPIC_API_KEY`
/// (x-api-key) or `ANTHROPIC_AUTH_TOKEN` (bearer, for example from
/// `ant auth print-credentials --access-token`). Nothing is written into the
/// repository. The report contains case ids, scores, error codes, the model
/// id, and the contract revision; it never contains secrets.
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
      'Refusing to run: set HUD_EVAL_MODEL_RUN=1. Each run calls a paid '
      'model API.',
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

  final model = options['model'] ?? 'claude-opus-5-5';
  final effort = options['effort'] ?? 'medium';
  final repairs = int.parse(options['repairs'] ?? '2');
  final limit = int.tryParse(options['limit'] ?? '');

  var cases = [
    for (final raw in jsonDecode(File(_casesPath).readAsStringSync()) as List)
      HudEvalCase.fromJson(raw as Map<String, dynamic>),
  ];
  if (limit != null) {
    cases = cases.take(limit).toList();
  }
  final system = File(_guidePath).readAsStringSync();
  final schemas = jsonDecode(File(_schemaPath).readAsStringSync()) as List;
  final tools = <Map<String, Object?>>[
    for (final (index, tool) in schemas.indexed)
      {
        'name': (tool as Map)['name'],
        'description': tool['description'],
        'input_schema': tool['input_schema'],
        // One breakpoint after the last tool caches the guide (system) and
        // every tool definition across all cases and repair turns.
        if (index == schemas.length - 1)
          'cache_control': {'type': 'ephemeral'},
      },
  ];

  final client = HttpClient();
  final rows = <Map<String, Object?>>[];
  final results = <HudEvalResult>[];
  try {
    for (final evalCase in cases) {
      final row = await _runCase(
        client,
        evalCase,
        model: model,
        effort: effort,
        system: system,
        tools: tools,
        repairs: repairs,
        apiKey: apiKey,
        authToken: authToken,
      );
      rows.add(row.report);
      if (row.firstResult != null) {
        results.add(row.finalResult!);
      }
      stdout.writeln(
        'case=${evalCase.id} first_try_valid='
        '${row.firstResult?.schemaValid ?? false} '
        'passed=${row.finalResult?.passed ?? false} '
        'repairs=${row.repairsUsed} '
        'violations=${row.finalResult?.decisionSafetyViolations ?? 0}',
      );
    }
  } finally {
    client.close(force: true);
  }

  final summary = summarize(results);
  final firstTryValid =
      rows.where((row) => row['firstTryValid'] == true).length;
  final report = <String, Object?>{
    'model': model,
    'effort': effort,
    'contractRevision': hudContractRevision,
    'cases': rows.length,
    'answered': results.length,
    'firstTryValidRate': rows.isEmpty ? 0 : firstTryValid / rows.length,
    'validWithinRepairsRate': summary.firstTryValidRate,
    'componentChoiceAccuracy': summary.componentChoiceAccuracy,
    'lintCleanRate': summary.lintCleanRate,
    'passRate': summary.passRate,
    'decisionSafetyViolations': summary.decisionSafetyViolations,
    'inputTokens': rows.fold<int>(
      0,
      (sum, row) => sum + (row['inputTokens'] as int? ?? 0),
    ),
    'outputTokens': rows.fold<int>(
      0,
      (sum, row) => sum + (row['outputTokens'] as int? ?? 0),
    ),
    'results': rows,
  };
  final dir = Directory(outDir)..createSync(recursive: true);
  final file = File('${dir.path}/hud_eval_report.json')
    ..writeAsStringSync(
      '${const JsonEncoder.withIndent('  ').convert(report)}\n',
    );
  stdout.writeln(
    'summary pass_rate=${summary.passRate.toStringAsFixed(3)} '
    'decision_safety_violations=${summary.decisionSafetyViolations} '
    'report=${file.path}',
  );
  if (summary.decisionSafetyViolations > 0) {
    exitCode = 1;
  }
}

final class _CaseRun {
  _CaseRun(this.report, this.firstResult, this.finalResult, this.repairsUsed);

  final Map<String, Object?> report;
  final HudEvalResult? firstResult;
  final HudEvalResult? finalResult;
  final int repairsUsed;
}

Future<_CaseRun> _runCase(
  HttpClient client,
  HudEvalCase evalCase, {
  required String model,
  required String effort,
  required String system,
  required List<Map<String, Object?>> tools,
  required int repairs,
  required String? apiKey,
  required String? authToken,
}) async {
  final messages = <Map<String, Object?>>[
    {
      'role': 'user',
      'content':
          '${evalCase.prompt}\n\nRespond with exactly one HUD tool call.',
    },
  ];
  HudEvalResult? first;
  HudEvalResult? last;
  var repairsUsed = 0;
  var inputTokens = 0;
  var outputTokens = 0;
  String? stopReason;
  String? toolName;
  var servedByFallback = false;

  for (var attempt = 0; attempt <= repairs; attempt++) {
    final response = await _post(
      client,
      {
        'model': model,
        'max_tokens': 16000,
        'thinking': {'type': 'adaptive'},
        'output_config': {'effort': effort},
        'fallbacks': 'default',
        'system': system,
        'tools': tools,
        'tool_choice': {'type': 'auto'},
        'messages': messages,
      },
      apiKey: apiKey,
      authToken: authToken,
    );
    final usage = response['usage'];
    if (usage is Map) {
      inputTokens += (usage['input_tokens'] as num? ?? 0).toInt();
      outputTokens += (usage['output_tokens'] as num? ?? 0).toInt();
    }
    stopReason = response['stop_reason'] as String?;
    // Record when a fallback model served the turn, so a baseline is never
    // credited to the wrong model.
    final blocks = response['content'] as List? ?? const [];
    final iterations = usage is Map ? usage['iterations'] as List? : null;
    if (blocks.any((block) => block is Map && block['type'] == 'fallback') ||
        (iterations ?? const []).any(
          (step) => step is Map && step['type'] == 'fallback_message',
        )) {
      servedByFallback = true;
    }
    if (stopReason == 'refusal' || stopReason == 'max_tokens') {
      break;
    }
    final content = (response['content'] as List? ?? const []).cast<Map>();
    final toolUse = content.cast<Map?>().firstWhere(
      (block) => block?['type'] == 'tool_use',
      orElse: () => null,
    );
    if (toolUse == null) {
      break;
    }
    toolName = toolUse['name'] as String?;
    final input = toolUse['input'];
    final result = scoreHudToolCall(
      evalCase,
      toolName: toolName ?? '',
      input: input is Map<String, dynamic> ? input : <String, dynamic>{},
    );
    first ??= result;
    last = result;
    if (result.schemaValid || attempt == repairs) {
      break;
    }
    // Repair turn: the full assistant content goes back unchanged (thinking
    // blocks included), followed by the phone's machine-readable errors.
    repairsUsed += 1;
    messages
      ..add({'role': 'assistant', 'content': content})
      ..add({
        'role': 'user',
        'content': [
          {
            'type': 'tool_result',
            'tool_use_id': toolUse['id'],
            'is_error': true,
            'content': 'Rejected by the phone: ${result.errors.join('; ')}',
          },
        ],
      });
  }

  return _CaseRun(
    {
      'caseId': evalCase.id,
      'intent': evalCase.intent,
      'stopReason': stopReason,
      'servedByFallback': servedByFallback,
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
      'inputTokens': inputTokens,
      'outputTokens': outputTokens,
    },
    first,
    last,
    repairsUsed,
  );
}

Future<Map<String, dynamic>> _post(
  HttpClient client,
  Map<String, Object?> body, {
  required String? apiKey,
  required String? authToken,
}) async {
  for (var attempt = 0; ; attempt++) {
    final request = await client.postUrl(
      Uri.parse('https://api.anthropic.com/v1/messages'),
    );
    request.headers
      ..set('content-type', 'application/json')
      ..set('anthropic-version', _apiVersion)
      ..set('anthropic-beta', _fallbackBeta);
    if (apiKey != null && apiKey.isNotEmpty) {
      request.headers.set('x-api-key', apiKey);
    } else {
      request.headers.set('authorization', 'Bearer $authToken');
    }
    request.add(utf8.encode(jsonEncode(body)));
    final response = await request.close();
    final text = await response.transform(utf8.decoder).join();
    if (response.statusCode == 200) {
      return jsonDecode(text) as Map<String, dynamic>;
    }
    final retryable =
        response.statusCode == 429 ||
        response.statusCode == 529 ||
        response.statusCode >= 500;
    if (!retryable || attempt >= 3) {
      // Error bodies carry no secrets; the request body is never printed.
      throw HttpException(
        'Messages API returned ${response.statusCode}: '
        '${text.length > 400 ? text.substring(0, 400) : text}',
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
