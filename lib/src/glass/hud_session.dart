/// The phone-side HUD wire session: binds inbound voice-bridge envelopes to
/// a [DisplayArbiter] and the outbound feedback (`ui.rendered`,
/// `ui.preview.result`, `decision.response`) back to the agent.
///
/// Policy stays in the arbiter; this class owns only the wire binding:
/// - parses inbound envelopes via [parseHudWireInbound] and swallows
///   unknown bridge types, keeping today's behavior,
/// - enforces per-`documentId` revision monotonicity with a
///   [HudRevisionRegistry] before a message reaches the arbiter, so a stale
///   or duplicate revision never renders over a newer one,
/// - routes user-resolved decisions back as `decision.response` echoing the
///   decision block's nonce,
/// - answers `ui.preview` through an injected pure-Dart preview renderer
///   that never touches the glasses,
/// - emits `ui.rendered` feedback (rendered/degraded/rejected) with lint
///   findings so agents can self-correct (design system §3, §9).
///
/// One session binds one HUD wire connection. The voice-bridge wiring
/// (Phase B3 and later) creates it per endpoint with that endpoint's
/// outbound sender; endpoints never share a session, send queue, or timer.
///
/// Pure Dart, no Flutter imports.
library;

import 'dart:async';

import 'display_arbiter.dart';
import 'hud_document.dart';
import 'hud_lint.dart';
import 'hud_preferences.dart';
import 'hud_telemetry.dart';
import 'hud_template.dart';
import 'hud_wire.dart';

/// Outbound seam: one serialized bridge envelope per call. The transport
/// (voice-bridge bounded FIFO, mock harness) owns delivery and the
/// acknowledgement discipline; the session never claims delivery.
typedef HudOutboundSender = void Function(Map<String, Object?> message);

/// Pure-Dart preview seam: renders [document] to a PNG and returns its
/// path, or null when it produced nothing. B6's `hud_preview` returns the
/// path to the agent; the glasses are never touched.
typedef HudPreviewRender = Future<String?> Function(HudDocument document);

/// Binds one HUD wire connection to a [DisplayArbiter] and an outbound
/// bridge sender.
final class HudSession {
  HudSession({
    required HudSurface arbiter,
    required HudOutboundSender send,
    HudRevisionRegistry? revisions,
    HudPreviewRender? preview,
    void Function(String message)? onWarning,
    String endpointId = '',
    HudTemplateRegistry? templates,
    HudPreferences? preferences,
    HudTelemetry? telemetry,
    String sessionKey = '',
  }) : _arbiter = arbiter,
       _revisions = revisions ?? HudRevisionRegistry(),
       _preview = preview,
       _onWarning = onWarning,
       _endpointId = endpointId,
       _templates = templates,
       _preferences = preferences,
       _telemetry = telemetry,
       _sessionKey = sessionKey,
       _send = ((message) {
         HudSession._observe(telemetry, message);
         send(message);
       });

  final HudSurface _arbiter;
  final HudOutboundSender _send;
  final HudRevisionRegistry _revisions;
  final HudPreviewRender? _preview;
  final void Function(String message)? _onWarning;

  /// The endpoint's stable configured id, the key for its templates and
  /// preferences (never the router's scoped token, never an address).
  final String _endpointId;
  final HudTemplateRegistry? _templates;
  final HudPreferences? _preferences;
  final HudTelemetry? _telemetry;

  /// Identity of this live session for template-use telemetry.
  final String _sessionKey;

  /// Counts degradation events and lint codes from outbound feedback. Only
  /// codes and statuses are read, never text.
  static void _observe(HudTelemetry? telemetry, Map<String, Object?> message) {
    if (telemetry == null) {
      return;
    }
    final type = message['type'];
    if (type != 'ui.rendered' && type != 'ui.template.result') {
      return;
    }
    final status = message['status'];
    if (status == 'degraded' || status == 'rejected') {
      telemetry.recordEvent(status as String);
    }
    final lint = message['lint'];
    if (lint is List) {
      for (final entry in lint) {
        if (entry is Map && entry['code'] is String) {
          for (final code in HudLintCode.values) {
            if (code.wireName == entry['code']) {
              telemetry.recordLint(<HudLintFinding>[
                HudLintFinding(
                  code: code,
                  severity: HudLintSeverity.warning,
                  message: '',
                ),
              ]);
            }
          }
        }
      }
    }
  }

  /// Document ids awaiting `ui.rendered` feedback. Keyed per id so a render
  /// for one document never consumes another document's feedback slot.
  final Set<String> _pendingFeedback = <String>{};

  StreamSubscription<ArbiterDecision>? _decisionSub;
  StreamSubscription<ArbiterRender>? _renderSub;
  StreamSubscription<ArbiterEvent>? _eventSub;
  bool _started = false;
  bool _disposed = false;

  /// The revision registry, for diagnostics and tests.
  HudRevisionRegistry get revisions => _revisions;

  /// Starts the decision and render-feedback subscriptions. Idempotent.
  /// The arbiter itself must already be started by its owner.
  void start() {
    if (_started || _disposed) {
      return;
    }
    _started = true;
    _decisionSub = _arbiter.decisions.listen(_onDecision);
    _renderSub = _arbiter.renders.listen(_onRender);
    _eventSub = _arbiter.events.listen(_onEvent);
  }

  /// Cancels the session's subscriptions. The arbiter and driver belong to
  /// the owner and are not disposed here.
  Future<void> dispose() async {
    _disposed = true;
    _started = false;
    await _decisionSub?.cancel();
    await _renderSub?.cancel();
    await _eventSub?.cancel();
    _decisionSub = null;
    _renderSub = null;
    _eventSub = null;
    _pendingFeedback.clear();
  }

  /// Handles one decoded inbound bridge envelope.
  ///
  /// Returns `true` when [json] was a HUD wire type — handled, or rejected
  /// with `ui.rendered` feedback for a malformed envelope. Returns `false`
  /// for every other type, which the bridge keeps swallowing as it does
  /// today.
  Future<bool> handleInbound(Map<String, dynamic> json) async {
    if (_disposed) {
      return false;
    }
    final HudWireInbound message;
    try {
      final parsed = parseHudWireInbound(json);
      if (parsed == null) {
        return false;
      }
      message = parsed;
    } on HudWireException catch (error) {
      _onWarning?.call(
        'hud wire rejected: ${error.code.name}: ${error.message}',
      );
      _send(
        hudRenderedJson(
          documentId: json['documentId'] is String
              ? json['documentId'] as String
              : '',
          status: HudRenderStatus.rejected,
          warnings: <String>['${error.code.name}: ${error.message}'],
        ),
      );
      return true;
    }
    switch (message) {
      case UiRenderMessage(
        :final documentId,
        :final revision,
        :final document,
      ):
        return _submitVersioned(
          documentId,
          revision,
          document,
          componentTypes: _typesOf(json),
        );
      case UiTemplateRenderMessage():
        return _renderTemplate(message);
      case UiTemplateSaveMessage():
        return _saveTemplate(message);
      case UiTemplateDeleteMessage():
        return _deleteTemplate(message);
      case DecisionRequestMessage(
        :final documentId,
        :final revision,
        :final document,
      ):
        // The same versioned envelope and submission path as `ui.render`:
        // one schema, no second wire form (design system §3).
        return _submitVersioned(
          documentId,
          revision,
          document,
          componentTypes: _typesOf(json),
        );
      case UiUpdateMessage():
        return _applyUpdate(message);
      case UiClearMessage():
        return _clear(message);
      case UiPreviewMessage():
        await _previewDocument(message);
        return true;
    }
  }

  /// Tells the agent that the wearer's preferences removed [documentId] from
  /// the glasses after it was admitted (a mute, a hidden space, or quiet
  /// hours began). The revision sequence and pending feedback for the id are
  /// forgotten, so the agent can render it again once the preference lifts.
  void withhold(String documentId, HudPreferenceVerdict verdict) {
    if (_disposed) {
      return;
    }
    _revisions.forget(documentId);
    _pendingFeedback.remove(documentId);
    final muted = verdict == HudPreferenceVerdict.muted;
    _send(
      hudRenderedJson(
        documentId: documentId,
        status: muted ? HudRenderStatus.muted : HudRenderStatus.deferred,
        warnings: <String>[
          muted
              ? 'muted: the wearer\'s preferences removed this document '
                    'from the glasses'
              : 'deferred: quiet hours began and removed this document from '
                    'the glasses. Send it again later if it still matters',
        ],
      ),
    );
  }

  /// Component types of the raw `doc.blocks`, for telemetry.
  List<String> _typesOf(Map<String, dynamic> json) {
    final doc = json['doc'];
    final blocks = doc is Map ? doc['blocks'] : null;
    return blocks is List ? hudComponentTypesInJson(blocks) : const <String>[];
  }

  bool _saveTemplate(UiTemplateSaveMessage message) {
    final templates = _templates;
    final HudTemplateResult result = templates == null
        ? HudTemplateResult(
            name: message.name,
            version: message.version,
            status: 'rejected',
            warnings: const <String>[
              'templates-unavailable: this phone cannot store templates',
            ],
          )
        : templates.save(
            _endpointId,
            name: message.name,
            version: message.version,
            params: message.params,
            body: message.body,
          );
    _send(
      hudTemplateResultJson(
        name: result.name,
        version: result.version,
        status: result.status,
        lint: result.lint,
        warnings: result.warnings,
      ),
    );
    return true;
  }

  bool _deleteTemplate(UiTemplateDeleteMessage message) {
    final templates = _templates;
    final HudTemplateResult result = templates == null
        ? HudTemplateResult(
            name: message.name,
            version: message.version,
            status: 'rejected',
            warnings: const <String>[
              'templates-unavailable: this phone cannot store templates',
            ],
          )
        : templates.delete(_endpointId, message.name, message.version);
    _send(
      hudTemplateResultJson(
        name: result.name,
        version: result.version,
        status: result.status,
        lint: result.lint,
        warnings: result.warnings,
      ),
    );
    return true;
  }

  void _rejectRender(String documentId, String warning, [
    List<HudLintFinding> lint = const <HudLintFinding>[],
  ]) {
    _send(
      hudRenderedJson(
        documentId: documentId,
        status: HudRenderStatus.rejected,
        warnings: <String>[warning],
        lint: lint,
      ),
    );
  }

  /// Renders `{type: "template", name, data}`: looks the template up among
  /// this endpoint's own, lints it again, substitutes the data, and submits
  /// the result like any other render. A disabled template is rejected by
  /// name; nothing renders on its own.
  bool _renderTemplate(UiTemplateRenderMessage message) {
    final templates = _templates;
    final label = message.version == null
        ? message.name
        : '${message.name}@${message.version}';
    if (templates == null) {
      _rejectRender(
        message.documentId,
        'templates-unavailable: this phone cannot render templates',
      );
      return true;
    }
    final template = templates.lookup(
      _endpointId,
      message.name,
      message.version,
    );
    if (template == null) {
      _rejectRender(
        message.documentId,
        'template-not-found: you own no template "$label"',
      );
      return true;
    }
    final check = templates.revalidate(_endpointId, template);
    if (!check.ok) {
      _telemetry?.recordEvent('templateDisabled');
      _rejectRender(
        message.documentId,
        'template-disabled: ${template.key} no longer lints under contract '
        'revision $hudContractRevision; fix it and save it again',
        check.lint,
      );
      return true;
    }
    final HudDocument document;
    try {
      document = parseHudDocumentJson(
        template.expand(
          documentId: message.documentId,
          revision: message.revision,
          data: message.data,
          overrides: message.overrides,
        ),
      );
    } on HudTemplateException catch (error) {
      _rejectRender(
        message.documentId,
        'template-data: ${template.key}: ${error.message}',
      );
      return true;
    } on HudWireException catch (error) {
      _rejectRender(
        message.documentId,
        'template-render: ${template.key}: ${error.code.name}: '
        '${error.message}',
      );
      return true;
    }
    // Use is counted only once the document passes the wearer's preferences
    // and the revision check, so a muted or stale render never makes a
    // template look popular.
    return _submitVersioned(
      message.documentId,
      message.revision,
      document,
      componentTypes: template.componentTypes,
      templateName: template.name,
    );
  }

  bool _submitVersioned(
    String documentId,
    int revision,
    HudDocument document, {
    List<String> componentTypes = const <String>[],
    String? templateName,
  }) {
    // The wearer's preferences hide a document before it reaches the
    // arbiter. The agent hears only the effect, never the setting. A hidden
    // document does not use up its revision.
    final verdict =
        _preferences?.verdictFor(_endpointId, document) ??
        HudPreferenceVerdict.allow;
    if (verdict != HudPreferenceVerdict.allow) {
      final muted = verdict == HudPreferenceVerdict.muted;
      _send(
        hudRenderedJson(
          documentId: documentId,
          status: muted ? HudRenderStatus.muted : HudRenderStatus.deferred,
          warnings: <String>[
            muted
                ? 'muted: the wearer\'s preferences hide this document; '
                      'only decisions can show'
                : 'deferred: the wearer is in quiet hours; only decisions '
                      'and interrupt alerts show. Send it again later if it '
                      'still matters',
          ],
        ),
      );
      return true;
    }
    if (!_revisions.checkAndRecord(documentId, revision)) {
      _dropStaleRevision(documentId, revision);
      return true;
    }
    _telemetry?.recordComponents(componentTypes);
    if (templateName != null) {
      _telemetry?.recordTemplateRender(templateName, sessionKey: _sessionKey);
    }
    // Document-level lint (for example CHART_UNWARRANTED) is not part of
    // the layout lint the agent gets back, but the catalog should still see
    // how often agents reach for a chart that is not warranted.
    _telemetry?.recordLint(lintDocument(document).findings);
    _pendingFeedback.add(documentId);
    final outcome = _arbiter.submit(document);
    if (outcome == HudSubmitOutcome.queued) {
      // Contract revision 7: tell the agent its document is waiting behind
      // another one instead of leaving it to guess. The pending entry stays,
      // so `rendered` still follows if the document reaches the glasses.
      _send(hudRenderedJson(
        documentId: documentId,
        status: HudRenderStatus.queued,
        warnings: const <String>[
          'queued: another document of equal or higher priority holds the '
              'glasses; this one shows when that document expires or is '
              'cleared',
        ],
      ));
    } else if (outcome == HudSubmitOutcome.deferred) {
      // Contract revision 8: a space rule holds the document back. The
      // pending entry stays, so `rendered` follows when it shows (a widget
      // that reaches the home screen). A cool-down never shows it.
      _send(hudRenderedJson(
        documentId: documentId,
        status: HudRenderStatus.deferred,
        warnings: const <String>[
          'deferred: a space rule holds this document back (a widget that '
              'is not on the home screen, a refresh inside the widget '
              'refresh limit, or a document the wearer just dismissed)',
        ],
      ));
    } else if (outcome == HudSubmitOutcome.rejected) {
      _pendingFeedback.remove(documentId);
      _send(hudRenderedJson(
        documentId: documentId,
        status: HudRenderStatus.rejected,
        warnings: const <String>[
          'space-limit: the widget limit is reached, or the widget is too '
              'large or uses a reserved "seed-" element id',
        ],
      ));
    } else if (outcome == HudSubmitOutcome.ignored) {
      _pendingFeedback.remove(documentId);
    }
    return true;
  }

  Future<bool> _applyUpdate(UiUpdateMessage message) async {
    if (!_revisions.checkAndRecord(message.documentId, message.revision)) {
      _dropStaleRevision(message.documentId, message.revision);
      return true;
    }
    final HudUpdateOutcome outcome;
    try {
      outcome = await _arbiter.applyUpdate(message);
    } on HudValidationException catch (error) {
      // The patched document breaks a document limit (for example the total
      // text size). Nothing was applied; tell the agent instead of leaving
      // it without feedback.
      _onWarning?.call('ui.update rejected: ${message.documentId}');
      _rejectRender(
        message.documentId,
        'invalid-patch: ${error.message}',
      );
      return true;
    }
    if (outcome.deferred) {
      // The refresh lands later; the widget reports `rendered` then.
      _pendingFeedback.add(message.documentId);
    }
    final status = !outcome.applied
        ? HudRenderStatus.rejected
        : outcome.deferred
        ? HudRenderStatus.deferred
        : outcome.warnings.isEmpty
        ? HudRenderStatus.rendered
        : HudRenderStatus.degraded;
    _send(
      hudRenderedJson(
        documentId: message.documentId,
        status: status,
        warnings: <String>[
          for (final warning in outcome.warnings) warning.message,
        ],
      ),
    );
    return true;
  }

  bool _clear(UiClearMessage message) {
    _arbiter.dismiss(message.documentId);
    // A cleared document starts a fresh revision sequence, so a later
    // render of the same id at revision 1 is accepted again.
    _revisions.forget(message.documentId);
    _pendingFeedback.remove(message.documentId);
    _send(
      hudRenderedJson(
        documentId: message.documentId,
        status: HudRenderStatus.rendered,
      ),
    );
    return true;
  }

  Future<void> _previewDocument(UiPreviewMessage message) async {
    final render = _preview;
    if (render == null) {
      _onWarning?.call('ui.preview received without a preview renderer');
      return;
    }
    final lint = lintDocument(message.document);
    try {
      final png = await render(message.document);
      if (png == null) {
        _onWarning?.call('ui.preview renderer produced no image');
        return;
      }
      _send(hudPreviewResultJson(png: png, lint: lint.findings));
    } on Object catch (error) {
      _onWarning?.call('ui.preview failed: $error');
    }
  }

  void _dropStaleRevision(String documentId, int revision) {
    _onWarning?.call(
      'stale or duplicate revision dropped: $documentId rev $revision',
    );
    _send(
      hudRenderedJson(
        documentId: documentId,
        status: HudRenderStatus.rejected,
        warnings: <String>[
          'stale-revision: revision $revision is not newer than the last '
          'applied revision for this documentId',
        ],
        lint: <HudLintFinding>[
          HudLintFinding(
            code: HudLintCode.staleRevision,
            severity: HudLintSeverity.warning,
            message: 'revision $revision dropped as stale or duplicate',
            fix: 'Send a revision greater than the last applied one.',
          ),
        ],
      ),
    );
  }

  void _onDecision(ArbiterDecision decision) {
    if (_disposed) {
      return;
    }
    _send(
      decisionResponseJson(
        decisionId: decision.decisionId,
        // The wire contract echoes the block nonce; a decision block
        // without one carries the empty string (design system §6).
        nonce: decision.nonce ?? '',
        choiceId: decision.choiceId,
        confirmed: decision.confirmed,
        choiceIds: decision.choiceIds,
      ),
    );
  }

  void _onEvent(ArbiterEvent event) {
    if (_disposed) {
      return;
    }
    _send(
      hudEventJson(
        documentId: event.documentId,
        kind: event.kind,
        elementId: event.elementId,
      ),
    );
  }

  void _onRender(ArbiterRender render) {
    final document = render.document;
    if (document == null || !_pendingFeedback.remove(document.documentId)) {
      return;
    }
    if (_disposed) {
      return;
    }
    if (render.reason == ArbiterRenderReason.widgetShown) {
      // A widget reached the home screen: the layout is the seed's, so
      // there is nothing to lint against; the agent just hears it showed.
      _send(
        hudRenderedJson(
          documentId: document.documentId,
          status: HudRenderStatus.rendered,
        ),
      );
      return;
    }
    final report = lintLayout(document, render.layout);
    _send(
      hudRenderedJson(
        documentId: document.documentId,
        // Lint errors mean the composition rendered but must be fixed —
        // the agent hears "degraded", not silence (design system §3).
        status: report.hasErrors
            ? HudRenderStatus.degraded
            : HudRenderStatus.rendered,
        lint: report.findings,
      ),
    );
  }
}
