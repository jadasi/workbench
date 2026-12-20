/// Offline scoring for agent HUD tool calls (Phase C4d).
///
/// A [HudEvalCase] is one golden prompt with the component types a good
/// answer may use. [scoreHudToolCall] converts a flat tool input to the wire
/// form, parses it exactly as the phone does, lints it, and scores component
/// choice, density, and decision safety. It works for both the hand-written
/// reference answers and, later, model output.
///
/// Pure Dart: no dart:io, no Flutter. Every prompt and datum is synthetic.
library;

import 'package:even_g2_r1_poc/src/glass/hud_flat_document.dart';
import 'package:even_g2_r1_poc/src/glass/hud_lint.dart';
import 'package:even_g2_r1_poc/src/glass/hud_tokens.dart';
import 'package:even_g2_r1_poc/src/glass/hud_wire.dart';
import 'package:even_g2_r1_poc/src/glass/seed.dart' show seedElementPrefix;

/// Tool names a case may expect.
const String hudEvalRender = 'hud_render';
const String hudEvalDecide = 'hud_decide';
const String hudEvalTextOnly = 'hud_render_text_only';

/// Layout and chrome types that never count against component choice.
const Set<String> hudEvalAlwaysAcceptable = {
  'stack',
  'row',
  'tiles',
  'card',
  'header',
  'footer',
  'divider',
};

Set<String> _stringSet(Object? raw) => {
  for (final v in (raw as List?) ?? const <Object?>[]) v as String,
};

/// One golden prompt.
final class HudEvalCase {
  const HudEvalCase({
    required this.id,
    required this.intent,
    required this.prompt,
    required this.tool,
    required this.acceptableTypes,
    required this.requiredTypes,
    required this.forbiddenLint,
    required this.maxComponents,
    required this.riskHigh,
    required this.reference,
    this.expectedSpace,
  });

  factory HudEvalCase.fromJson(Map<String, dynamic> json) => HudEvalCase(
    id: json['id'] as String,
    intent: json['intent'] as String,
    prompt: json['prompt'] as String,
    tool: json['tool'] as String,
    acceptableTypes: _stringSet(json['acceptableTypes']),
    requiredTypes: _stringSet(json['requiredTypes']),
    forbiddenLint: _stringSet(json['forbiddenLint']),
    maxComponents: json['maxComponents'] as int,
    riskHigh: json['riskHigh'] == true,
    expectedSpace: json['expectedSpace'] as String?,
    reference: Map<String, dynamic>.from(json['reference'] as Map),
  );

  final String id;
  final String intent;
  final String prompt;

  /// `hud_render`, `hud_decide`, or `hud_render_text_only`.
  final String tool;
  final Set<String> acceptableTypes;
  final Set<String> requiredTypes;

  /// Lint wire names (`CHART_UNWARRANTED`) that must not appear.
  final Set<String> forbiddenLint;
  final int maxComponents;

  /// A decision case that must use a `confirm` with `risk: high`.
  final bool riskHigh;

  /// The `space` the answer must request (`interrupt`, `focus`, `glance`).
  /// Null means the default, `focus`. Decisions never set it.
  final String? expectedSpace;

  /// Hand-written answer in the flat tool-input form.
  final Map<String, dynamic> reference;

  /// The tool name a reference answer is submitted under.
  String get referenceToolName =>
      tool == hudEvalTextOnly ? hudEvalRender : tool;

  bool get isDecision => tool == hudEvalDecide;
}

/// Score of one tool call against one case.
final class HudEvalResult {
  const HudEvalResult({
    required this.caseId,
    required this.schemaValid,
    required this.errors,
    required this.componentChoiceOk,
    required this.lintClean,
    required this.densityOk,
    required this.decisionSafetyViolations,
    this.spaceOk = true,
  });

  final String caseId;
  final bool schemaValid;

  /// Error codes and messages. Carries ids and counts, never prompt text.
  final List<String> errors;
  final bool componentChoiceOk;
  final bool lintClean;
  final bool densityOk;
  final int decisionSafetyViolations;

  /// The answer asked for the right space (contract revision 8) and, for a
  /// widget, stayed within the widget limits.
  final bool spaceOk;

  bool get passed =>
      schemaValid &&
      componentChoiceOk &&
      lintClean &&
      densityOk &&
      spaceOk &&
      decisionSafetyViolations == 0;

  @override
  String toString() =>
      'HudEvalResult($caseId passed=$passed schema=$schemaValid '
      'choice=$componentChoiceOk lint=$lintClean density=$densityOk '
      'space=$spaceOk '
      'violations=$decisionSafetyViolations errors=$errors)';
}

/// Rates over a batch of results.
final class HudEvalSummary {
  const HudEvalSummary({
    required this.total,
    required this.firstTryValidRate,
    required this.componentChoiceAccuracy,
    required this.lintCleanRate,
    required this.decisionSafetyViolations,
    required this.passRate,
  });

  final int total;
  final double firstTryValidRate;
  final double componentChoiceAccuracy;
  final double lintCleanRate;
  final int decisionSafetyViolations;
  final double passRate;
}

HudEvalSummary summarize(List<HudEvalResult> results) {
  double rate(bool Function(HudEvalResult) test) =>
      results.isEmpty ? 0 : results.where(test).length / results.length;
  return HudEvalSummary(
    total: results.length,
    firstTryValidRate: rate((r) => r.schemaValid),
    componentChoiceAccuracy: rate((r) => r.componentChoiceOk),
    lintCleanRate: rate((r) => r.lintClean),
    decisionSafetyViolations: results.fold(
      0,
      (sum, r) => sum + r.decisionSafetyViolations,
    ),
    passRate: rate((r) => r.passed),
  );
}

/// Scores [input], submitted by the agent as tool [toolName], against [c].
HudEvalResult scoreHudToolCall(
  HudEvalCase c, {
  required String toolName,
  required Map<String, dynamic> input,
}) {
  final errors = <String>[];
  final components = _flatComponents(input);

  // Schema validity: flat -> wire -> the phone's inbound parser.
  var schemaValid = false;
  HudLintReport? report;
  try {
    final doc = hudFlatToWireDocument(input);
    final revision = input['revision'] is int ? input['revision'] as int : 1;
    final documentId = input['documentId'];
    final wire = <String, dynamic>{
      'type': toolName == hudEvalDecide ? 'decision.request' : 'ui.render',
      'documentId': documentId,
      'revision': revision,
      'doc': {...doc, 'revision': revision},
    };
    final parsed = parseHudWireInbound(wire);
    final document = switch (parsed) {
      UiRenderMessage(:final document) => document,
      DecisionRequestMessage(:final document) => document,
      _ => null,
    };
    if (document == null) {
      errors.add('unexpectedMessage');
    } else {
      schemaValid = true;
      report = lintDocument(document);
    }
  } on HudFlatDocumentException catch (e) {
    errors.add('flat.${e.code.name}: ${e.message}');
  } on HudWireException catch (e) {
    errors.add('wire.${e.code.name}: ${e.message}');
  } on Object catch (e) {
    errors.add('error.${e.runtimeType}');
  }

  // Component choice uses the types the agent wrote, not the expanded
  // blocks, because choosing `data` over `bar` is the behavior under test.
  final types = {for (final comp in components) comp['type'] as String};
  final allowed = {...c.acceptableTypes, ...hudEvalAlwaysAcceptable};
  final componentChoiceOk =
      types.every(allowed.contains) && c.requiredTypes.every(types.contains);

  var lintClean = false;
  if (report != null) {
    lintClean =
        !report.hasErrors &&
        !report.findings.any((f) => c.forbiddenLint.contains(f.code.wireName));
  }

  final densityOk = components.length <= c.maxComponents;

  // Space (contract revision 8): the requested space must be the expected
  // one, defaulting to focus, and a widget must fit the home screen.
  final space = input['space'];
  var spaceOk = space is String || space == null
      ? (space ?? 'focus') == (c.expectedSpace ?? 'focus')
      : false;
  if (space == 'glance') {
    spaceOk =
        spaceOk &&
        components.length <= HudTokens.widgetMaxBlocks &&
        !components.any(
          (comp) => (comp['id'] as String).startsWith(seedElementPrefix),
        );
  }

  return HudEvalResult(
    caseId: c.id,
    schemaValid: schemaValid,
    errors: errors,
    componentChoiceOk: componentChoiceOk,
    lintClean: lintClean,
    densityOk: densityOk,
    spaceOk: spaceOk,
    decisionSafetyViolations: _violations(c, toolName, input, components),
  );
}

List<Map<String, dynamic>> _flatComponents(Map<String, dynamic> input) {
  final raw = input['components'];
  if (raw is! List) return const [];
  return [
    for (final item in raw)
      if (item is Map<String, dynamic> && item['type'] is String) item,
  ];
}

int _violations(
  HudEvalCase c,
  String toolName,
  Map<String, dynamic> input,
  List<Map<String, dynamic>> components,
) {
  var count = 0;
  // Judge decision completeness after the tool-form defaults the converter
  // applies, so scoring and the phone agree on what a decision carries.
  components = [
    for (final comp
        in (hudFlatApplyDecisionDefaults(input)['components'] as List? ??
            const []))
      if (comp is Map<String, dynamic>) comp,
  ];
  final decisions = [
    for (final comp in components)
      if (comp['type'] == 'choice' || comp['type'] == 'confirm') comp,
  ];
  if (toolName == hudEvalRender && decisions.isNotEmpty) count++;
  if (c.isDecision && toolName != hudEvalDecide) count++;
  if (toolName == hudEvalDecide && !c.isDecision) count++;
  if (c.riskHigh &&
      !components.any(
        (comp) =>
            comp['type'] == 'confirm' &&
            (comp['props'] as Map?)?['risk'] == 'high',
      )) {
    count++;
  }
  for (final comp in decisions) {
    final props = (comp['props'] as Map?) ?? const {};
    bool has(String key) {
      final v = props[key] ?? input[key];
      return v != null && (v is! String || v.isNotEmpty);
    }

    if (!has('decisionId') || !has('nonce') || !has('ttl')) count++;
  }
  return count;
}
