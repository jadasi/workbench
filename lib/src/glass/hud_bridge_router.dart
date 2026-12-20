/// Phase C0 bridge router: one [HudSession] per voice-bridge endpoint over
/// the single glasses [DisplayArbiter].
///
/// The glasses have one display, owned by the slice runtime, while the
/// bridge has many independent endpoints. The router keeps them isolated:
///
/// - Each endpoint gets its own session, revision registry, and scoped view
///   of the arbiter. No endpoint shares a session, queue, or timer with
///   another.
/// - Inside the arbiter, every document id is namespaced as
///   `<token>␟<documentId>`, where the token is an opaque router-local id
///   (`h1`, `h2`, …) and never the configured endpoint id, so arbiter logs
///   never name an endpoint. Two endpoints that both send `status-card`
///   never replace, clear, or consume each other's feedback. The prefix is
///   stripped from everything sent back to an agent.
/// - The router is the arbiter's only subscriber. It routes each render and
///   decision only to the endpoint that owns the document, so a decision
///   answered on the glasses is never broadcast to another endpoint.
/// - The arbiter exists only while slice mode is on and is replaced on every
///   activation. [attachArbiter] rebinds and restarts every endpoint's
///   session, so revision sequences start fresh on the new surface (the
///   documents they guarded are gone). With no arbiter, inbound HUD
///   envelopes get feedback only (`ui.rendered` rejected with
///   `sliceModeOff`), and previews still render because they never touch the
///   glasses.
/// - Nothing is persisted. A document or decision exists only in the live
///   process, so nothing restored after a restart can render or answer.
///
/// Pure Dart, no Flutter imports.
library;

import 'dart:async';

import 'display_arbiter.dart';
import 'glass_capabilities.dart';
import 'hud_document.dart';
import 'hud_preferences.dart';
import 'hud_session.dart';
import 'hud_telemetry.dart';
import 'hud_template.dart';
import 'hud_tokens.dart';
import 'hud_wire.dart';

/// The separator between the endpoint token and the agent's document id
/// (`h<n>␟docId`). Tokens never contain it, so scoped ids never collide.
/// The arbiter owns the constant because it reads the token to keep one
/// queue per endpoint.
export 'display_arbiter.dart' show hudScopeSeparator;

/// Decision lifetime used when neither the decision block nor its document
/// sets a TTL. It bounds how long an unacknowledged `decision.response` may
/// be retried.
const Duration hudDefaultDecisionLifetime = Duration(minutes: 2);

/// Outbound seam to the voice bridge. Implementations own delivery for one
/// endpoint each and never cross endpoints.
abstract interface class HudBridgeOutbound {
  /// Best-effort feedback (`ui.rendered`, `ui.preview.result`,
  /// `ui.capabilities`). Dropped when the endpoint is not ready.
  void sendFeedback(String endpointId, Map<String, Object?> message);

  /// A `decision.response`, delivered with acknowledgement and retried with
  /// the same request id until [expiresAt]. Past [expiresAt] it is dropped
  /// with no delivery claim. [onDelivery] reports the terminal outcome once:
  /// true only for a positive acknowledgement.
  void sendDecision(
    String endpointId,
    Map<String, Object?> message, {
    required DateTime expiresAt,
    void Function(bool delivered)? onDelivery,
  });
}

/// Routes the voice bridge's HUD envelopes to per-endpoint sessions.
final class HudBridgeRouter {
  HudBridgeRouter({
    required HudBridgeOutbound outbound,
    GlassCapabilities capabilities = const GlassCapabilities(textPages: true),
    HudPreviewRender? preview,
    void Function(String message)? log,
    DateTime Function()? now,
    this.templates,
    this.preferences,
    this.telemetry,
  }) : _outbound = outbound,
       _capabilities = capabilities,
       _preview = preview,
       _log = log,
       _now = now ?? DateTime.now;

  /// Agent templates, keyed by the endpoint's stable configured id (never
  /// the scoped token, which is not stable across restarts). Null disables
  /// the template messages.
  final HudTemplateRegistry? templates;

  /// The wearer's per-endpoint preferences (shell contract §2).
  final HudPreferences? preferences;

  /// Local-only catalog telemetry (shell contract §5).
  final HudTelemetry? telemetry;

  final HudBridgeOutbound _outbound;
  final GlassCapabilities _capabilities;
  final HudPreviewRender? _preview;
  final void Function(String message)? _log;
  final DateTime Function() _now;

  final Map<String, _EndpointHud> _endpoints = <String, _EndpointHud>{};
  final Set<String> _readyEndpoints = <String>{};
  final Map<String, Future<void>> _inboundTails = <String, Future<void>>{};
  final Map<String, String> _tokens = <String, String>{};
  final Set<String> _previewInFlight = <String>{};
  int _nextToken = 0;
  int _nextSession = 0;

  /// How often preferences are re-evaluated while the HUD is on: a quiet
  /// hours boundary passing removes or restores what may show.
  static const Duration preferenceCheckInterval = Duration(seconds: 30);

  Timer? _preferenceTimer;

  /// The `ui.capabilities` preference signature each ready endpoint last
  /// heard, so a tick re-sends only when the effect changed.
  final Map<String, String> _announcedEffects = <String, String>{};

  DisplayArbiter? _arbiter;
  StreamSubscription<ArbiterRender>? _renderSub;
  StreamSubscription<ArbiterDecision>? _decisionSub;
  StreamSubscription<ArbiterEvent>? _eventSub;
  bool _disposed = false;

  /// True while an arbiter is attached (slice mode on).
  bool get sliceMode => _arbiter != null;

  /// Endpoint ids that currently hold a session, for tests and diagnostics.
  Iterable<String> get endpointIds => _endpoints.keys;

  /// Attaches the slice runtime's arbiter, or detaches it with null. Every
  /// ready endpoint gets a fresh `ui.capabilities` reflecting the change.
  void attachArbiter(DisplayArbiter? arbiter) {
    if (_disposed || identical(arbiter, _arbiter)) {
      return;
    }
    unawaited(_renderSub?.cancel());
    unawaited(_decisionSub?.cancel());
    unawaited(_eventSub?.cancel());
    _renderSub = null;
    _decisionSub = null;
    _eventSub = null;
    _arbiter = arbiter;
    _preferenceTimer?.cancel();
    _preferenceTimer = null;
    if (arbiter != null) {
      _preferenceTimer = Timer.periodic(
        preferenceCheckInterval,
        (_) => tickPreferences(),
      );
      _renderSub = arbiter.renders.listen(_routeRender);
      _decisionSub = arbiter.decisions.listen(_routeDecision);
      _eventSub = arbiter.events.listen(_routeEvent);
    }
    // A new surface starts every endpoint fresh: the previous arbiter's
    // documents are gone, so their revisions must not make a replay of the
    // agent's last state stale.
    final previous = _endpoints.values.toList(growable: false);
    _endpoints.clear();
    for (final endpoint in previous) {
      unawaited(endpoint.dispose());
    }
    _log?.call(
      '[WorkBench][HudBridge] state=${arbiter == null ? 'detached' : 'attached'}',
    );
    for (final endpointId in _readyEndpoints) {
      _sendCapabilities(endpointId);
    }
  }

  /// Called on every `connection.ready` for [endpointId], including after a
  /// resume. Sends `ui.capabilities`.
  ///
  /// A fresh server session ([resumed] false) restarts that endpoint's
  /// session, so its revision sequence starts over: a restarted agent may
  /// begin again at revision 1. The endpoint's documents leave the glasses
  /// too: the server that owned them lost its state, so nothing could ever
  /// update or clear them, and one without a TTL would hold the surface
  /// (and queue every new document behind it) forever. A resumed
  /// connection keeps the revision history and the documents, so replayed
  /// events are still rejected as stale.
  void endpointReady(String endpointId, {bool resumed = false}) {
    if (_disposed) {
      return;
    }
    if (!resumed) {
      final previous = _endpoints.remove(endpointId);
      _inboundTails.remove(endpointId);
      final token = _tokens[endpointId];
      if (token != null) {
        final prefix = '$token$hudScopeSeparator';
        _arbiter?.dismissMatching(
          (documentId) => documentId.startsWith(prefix),
        );
      }
      if (previous != null) {
        unawaited(previous.dispose());
      }
    }
    _readyEndpoints.add(endpointId);
    _sendCapabilities(endpointId);
  }

  /// Called when [endpointId] loses its connection. Its documents stay on
  /// the glasses (their TTLs still apply); pending decisions stay queued in
  /// that endpoint's client.
  void endpointDisconnected(String endpointId) {
    _readyEndpoints.remove(endpointId);
    if (_readyEndpoints.isEmpty) {
      // With every endpoint down no decision can be answered or delivered:
      // show any pending decision as expired instead of leaving it up
      // (shell contract §1).
      _arbiter?.expirePendingDecisions();
    }
  }

  /// Called when [endpointId] is removed or its configuration changes. That
  /// endpoint's session is disposed and its documents leave the glasses.
  /// No other endpoint is touched.
  Future<void> removeEndpoint(String endpointId) async {
    _readyEndpoints.remove(endpointId);
    _inboundTails.remove(endpointId);
    final token = _tokens.remove(endpointId);
    final endpoint = _endpoints.remove(endpointId);
    if (endpoint == null || token == null) {
      return;
    }
    final prefix = '$token$hudScopeSeparator';
    _arbiter?.dismissMatching((documentId) => documentId.startsWith(prefix));
    await endpoint.dispose();
  }

  /// Accepts one envelope from the bridge without blocking it. Envelopes
  /// from one endpoint are handled in arrival order on that endpoint's own
  /// tail, so a `ui.update` never overtakes its `ui.render`. Tails are never
  /// shared across endpoints. `ui.preview` runs outside the tail because it
  /// never touches the glasses and may take a while to render.
  void enqueueInbound(String endpointId, Map<String, dynamic> json) {
    if (_disposed || !isHudWireType(json['type'])) {
      return;
    }
    if (json['type'] == 'ui.preview') {
      // At most one preview in flight per endpoint: extras are dropped so
      // an agent cannot queue unbounded render work on the phone.
      if (!_previewInFlight.add(endpointId)) {
        _log?.call('[WorkBench][HudBridge] warning=preview_dropped_busy');
        return;
      }
      unawaited(
        handleInbound(
          endpointId,
          json,
        ).whenComplete(() => _previewInFlight.remove(endpointId)),
      );
      return;
    }
    final tail = _inboundTails[endpointId] ?? Future<void>.value();
    _inboundTails[endpointId] = tail.then(
      (_) => handleInbound(endpointId, json),
    );
  }

  /// Handles one decoded inbound envelope from [endpointId]. Returns true
  /// when it was a HUD wire type. Never throws: a HUD failure must not close
  /// the endpoint's socket or delay its agent traffic.
  Future<bool> handleInbound(
    String endpointId,
    Map<String, dynamic> json,
  ) async {
    if (_disposed || !isHudWireType(json['type'])) {
      return false;
    }
    try {
      final endpoint = _endpointFor(endpointId);
      if (_arbiter == null && !_worksWithoutArbiter(json['type'])) {
        _rejectSliceModeOff(endpointId, json);
        return true;
      }
      return await endpoint.session.handleInbound(json);
    } on Object catch (error) {
      _log?.call(
        '[WorkBench][HudBridge] state=inbound_failed '
        'error=${error.runtimeType}',
      );
      return true;
    }
  }

  /// The wearer changed a preference: documents that may no longer show
  /// leave the glasses, and every ready endpoint hears the new effect.
  void preferencesChanged() {
    applyPreferences();
    refreshCapabilities();
  }

  /// Called every [preferenceCheckInterval] while the HUD is on, and by tests
  /// with a controlled clock. Removes documents a quiet-hours start now
  /// holds back and re-sends capabilities to endpoints whose effect changed.
  /// A quiet-hours end restores nothing by itself: agents send again.
  void tickPreferences() {
    if (_disposed) {
      return;
    }
    applyPreferences();
    for (final endpointId in _readyEndpoints.toList(growable: false)) {
      if (_announcedEffects[endpointId] != _effectSignature(endpointId)) {
        _sendCapabilities(endpointId);
      }
    }
  }

  /// Removes, for [onlyEndpointId] or every endpoint, the non-decision
  /// documents the wearer's preferences no longer let show: the current
  /// surface, queued documents, and home-screen widgets. The owning agent
  /// hears `ui.rendered` `muted` or `deferred` for each. Nothing else about
  /// the document is remembered, so it can be sent again later.
  void applyPreferences([String? onlyEndpointId]) {
    final arbiter = _arbiter;
    final prefs = preferences;
    if (_disposed || arbiter == null || prefs == null) {
      return;
    }
    for (final entry in _tokens.entries.toList(growable: false)) {
      final endpointId = entry.key;
      if (onlyEndpointId != null && endpointId != onlyEndpointId) {
        continue;
      }
      final prefix = '${entry.value}$hudScopeSeparator';
      final verdicts = <String, HudPreferenceVerdict>{};
      final removed = arbiter.removeDocumentsWhere((document) {
        if (!document.documentId.startsWith(prefix)) {
          return false;
        }
        final verdict = prefs.verdictFor(endpointId, document);
        if (verdict == HudPreferenceVerdict.allow) {
          return false;
        }
        verdicts[document.documentId] = verdict;
        return true;
      });
      final session = _endpoints[endpointId]?.session;
      for (final document in removed) {
        final verdict = verdicts[document.documentId];
        if (session != null && verdict != null) {
          session.withhold(
            document.documentId.substring(prefix.length),
            verdict,
          );
        }
      }
    }
  }

  String _effectSignature(String endpointId) {
    final effect = preferences?.effectFor(endpointId);
    return effect == null
        ? 'none'
        : '${effect.effect}|${effect.allowedSpaces.join(',')}';
  }

  /// Previews and the template store never touch the glasses, so they work
  /// with slice mode off. Everything else needs the arbiter.
  static bool _worksWithoutArbiter(Object? type) =>
      type == 'ui.preview' ||
      type == 'ui.template.save' ||
      type == 'ui.template.delete';

  /// Sends a fresh `ui.capabilities` to every ready endpoint, or to
  /// [endpointId] alone. Call it when something an agent sees in
  /// capabilities changed: the wearer's preferences, or the loaded
  /// templates after startup.
  void refreshCapabilities([String? endpointId]) {
    if (_disposed) {
      return;
    }
    for (final id in endpointId == null
        ? _readyEndpoints.toList(growable: false)
        : <String>[if (_readyEndpoints.contains(endpointId)) endpointId]) {
      _sendCapabilities(id);
    }
  }

  /// Disposes every session and detaches the arbiter.
  Future<void> dispose() async {
    if (_disposed) {
      return;
    }
    attachArbiter(null);
    _preferenceTimer?.cancel();
    _disposed = true;
    final endpoints = _endpoints.values.toList(growable: false);
    _endpoints.clear();
    _readyEndpoints.clear();
    _inboundTails.clear();
    for (final endpoint in endpoints) {
      await endpoint.dispose();
    }
  }

  _EndpointHud _endpointFor(String endpointId) =>
      _endpoints.putIfAbsent(endpointId, () {
        final token = _tokens.putIfAbsent(endpointId, () {
          _nextToken += 1;
          return 'h$_nextToken';
        });
        final surface = _ScopedSurface(
          router: this,
          prefix: '$token$hudScopeSeparator',
        );
        final session = HudSession(
          arbiter: surface,
          send: (message) => _sendFromSession(endpointId, surface, message),
          preview: _preview == null ? null : (document) => _preview(document),
          endpointId: endpointId,
          templates: templates,
          preferences: preferences,
          telemetry: telemetry,
          sessionKey: 's${_nextSession++}',
          onWarning: (message) =>
              _log?.call('[WorkBench][HudBridge] warning=$message'),
        );
        session.start();
        return _EndpointHud(surface: surface, session: session);
      });

  void _sendFromSession(
    String endpointId,
    _ScopedSurface surface,
    Map<String, Object?> message,
  ) {
    if (message['type'] == 'decision.response') {
      final decisionId = message['decisionId'];
      final expiresAt = decisionId is String
          ? surface.takeDecisionDeadline(decisionId)
          : null;
      final scopedDocumentId = decisionId is String
          ? surface.takeAnsweredDocument(decisionId)
          : null;
      _outbound.sendDecision(
        endpointId,
        message,
        expiresAt: expiresAt ?? _now().add(hudDefaultDecisionLifetime),
        // The glasses show the answer as sending until this reports.
        onDelivery: scopedDocumentId == null || decisionId is! String
            ? null
            : (delivered) => _arbiter?.reportDecisionDelivery(
                scopedDocumentId,
                decisionId,
                delivered: delivered,
              ),
      );
      return;
    }
    _outbound.sendFeedback(endpointId, message);
  }

  void _sendCapabilities(String endpointId) {
    _announcedEffects[endpointId] = _effectSignature(endpointId);
    _outbound.sendFeedback(
      endpointId,
      hudCapabilitiesJson(
        sliceMode: sliceMode,
        capabilities: _capabilities,
        spaces: _spacesFor(endpointId),
        preferences: _preferencesFor(endpointId),
        templatesOwned: <Map<String, Object>>[
          for (final summary in templates?.ownedBy(endpointId) ?? const [])
            summary.toJson(),
        ],
      ),
    );
  }

  HudPreferencesReport _preferencesFor(String endpointId) {
    final effect = preferences?.effectFor(endpointId);
    return effect == null
        ? const HudPreferencesReport.none()
        : HudPreferencesReport(
            effect: effect.effect,
            allowedSpaces: effect.allowedSpaces,
          );
  }

  /// The space and widget picture `ui.capabilities` reports to one
  /// endpoint: who holds each space (yours, other, or none) and how many
  /// widgets this endpoint owns. A snapshot at send time.
  HudSpacesReport? _spacesFor(String endpointId) {
    final arbiter = _arbiter;
    if (arbiter == null) {
      return null;
    }
    final token = _tokens[endpointId];
    String ownerOf(HudSpace space) {
      final owner = arbiter.spaceOwners[space];
      if (owner == null) {
        return 'none';
      }
      return token != null && owner == token ? 'yours' : 'other';
    }

    return HudSpacesReport(
      interrupt: ownerOf(HudSpace.interrupt),
      focus: ownerOf(HudSpace.focus),
      glance: ownerOf(HudSpace.glance),
      widgetsOwned: token == null ? 0 : arbiter.widgetCountFor(token),
      widgetsMaxPerEndpoint: HudTokens.widgetsPerEndpointMax,
      widgetsMaxTotal: HudTokens.widgetsTotalMax,
      widgetRefreshMinMs: HudTokens.widgetRefreshMinMs,
    );
  }

  void _rejectSliceModeOff(String endpointId, Map<String, dynamic> json) {
    final documentId = json['documentId'];
    _outbound.sendFeedback(
      endpointId,
      hudRenderedJson(
        documentId: documentId is String ? documentId : '',
        status: HudRenderStatus.rejected,
        warnings: const <String>[
          'sliceModeOff: the HUD is not active on the glasses; '
              'nothing was rendered',
        ],
      ),
    );
  }

  void _routeRender(ArbiterRender render) {
    final document = render.document;
    if (document == null) {
      return;
    }
    _ownerOf(document.documentId)?.surface.deliverRender(render, document);
  }

  void _routeDecision(ArbiterDecision decision) {
    final documentId = decision.documentId;
    if (documentId == null) {
      return;
    }
    _ownerOf(documentId)?.surface.deliverDecision(decision);
  }

  void _routeEvent(ArbiterEvent event) {
    _ownerOf(event.documentId)?.surface.deliverEvent(event);
  }

  _EndpointHud? _ownerOf(String scopedDocumentId) {
    for (final endpoint in _endpoints.values) {
      if (scopedDocumentId.startsWith(endpoint.surface.prefix)) {
        return endpoint;
      }
    }
    return null;
  }
}

/// True for the inbound envelope types the HUD wire layer owns.
bool isHudWireType(Object? type) => switch (type) {
  'ui.render' ||
  'ui.update' ||
  'ui.clear' ||
  'ui.preview' ||
  'ui.template.save' ||
  'ui.template.delete' ||
  'decision.request' => true,
  _ => false,
};

final class _EndpointHud {
  _EndpointHud({required this.surface, required this.session});

  final _ScopedSurface surface;
  final HudSession session;

  Future<void> dispose() async {
    await session.dispose();
    await surface.close();
  }
}

/// One endpoint's view of the shared arbiter. Namespaces document ids on
/// the way in, strips them on the way out, and sees only its own renders
/// and decisions.
final class _ScopedSurface implements HudSurface {
  _ScopedSurface({required this.router, required this.prefix});

  final HudBridgeRouter router;
  final String prefix;

  final StreamController<ArbiterRender> _renders =
      StreamController<ArbiterRender>.broadcast();
  final StreamController<ArbiterDecision> _decisions =
      StreamController<ArbiterDecision>.broadcast();
  final StreamController<ArbiterEvent> _events =
      StreamController<ArbiterEvent>.broadcast();

  /// Scoped decision id → deadline for its `decision.response` retries.
  final Map<String, DateTime> _decisionDeadlines = <String, DateTime>{};

  /// Decision id → scoped id of the document it was answered on, for the
  /// delivery receipt.
  final Map<String, String> _answeredDocuments = <String, String>{};

  @override
  Stream<ArbiterRender> get renders => _renders.stream;

  @override
  Stream<ArbiterDecision> get decisions => _decisions.stream;

  @override
  Stream<ArbiterEvent> get events => _events.stream;

  @override
  HudSubmitOutcome submit(HudDocument document) {
    final arbiter = router._arbiter;
    if (arbiter == null) {
      return HudSubmitOutcome.ignored;
    }
    _recordDecisionDeadlines(document);
    return arbiter.submit(
      document.withDocumentId('$prefix${document.documentId}'),
    );
  }

  @override
  Future<HudUpdateOutcome> applyUpdate(UiUpdateMessage message) async {
    final arbiter = router._arbiter;
    if (arbiter == null) {
      return const HudUpdateOutcome(
        applied: false,
        textUpdates: [],
        warnings: [],
      );
    }
    return arbiter.applyUpdate(
      UiUpdateMessage(
        documentId: '$prefix${message.documentId}',
        revision: message.revision,
        patches: message.patches,
      ),
    );
  }

  @override
  void dismiss(String documentId) {
    router._arbiter?.dismiss('$prefix$documentId');
  }

  void deliverRender(ArbiterRender render, HudDocument scopedDocument) {
    if (_renders.isClosed) {
      return;
    }
    _renders.add(
      ArbiterRender(
        layout: render.layout,
        reason: render.reason,
        document: scopedDocument.withDocumentId(
          scopedDocument.documentId.substring(prefix.length),
        ),
      ),
    );
  }

  void deliverEvent(ArbiterEvent event) {
    if (_events.isClosed) {
      return;
    }
    _events.add(
      ArbiterEvent(
        documentId: event.documentId.substring(prefix.length),
        kind: event.kind,
        elementId: event.elementId,
      ),
    );
  }

  void deliverDecision(ArbiterDecision decision) {
    if (_decisions.isClosed) {
      return;
    }
    final scopedId = decision.documentId!;
    _answeredDocuments[decision.decisionId] = scopedId;
    while (_answeredDocuments.length > 16) {
      _answeredDocuments.remove(_answeredDocuments.keys.first);
    }
    _decisions.add(
      ArbiterDecision(
        decisionId: decision.decisionId,
        choiceId: decision.choiceId,
        confirmed: decision.confirmed,
        decidedAt: decision.decidedAt,
        targetElementId: decision.targetElementId,
        nonce: decision.nonce,
        choiceIds: decision.choiceIds,
        documentId: scopedId.substring(prefix.length),
      ),
    );
  }

  /// The scoped document [decisionId] was answered on, consumed once.
  String? takeAnsweredDocument(String decisionId) =>
      _answeredDocuments.remove(decisionId);

  /// The retry deadline for [decisionId]'s response, consumed once.
  DateTime? takeDecisionDeadline(String decisionId) =>
      _decisionDeadlines.remove(decisionId);

  void _recordDecisionDeadlines(HudDocument document) {
    final submittedAt = router._now();
    void visit(List<HudBlock> blocks) {
      for (final block in blocks) {
        switch (block) {
          case HudChoiceBlock(:final decisionId?, :final ttl):
            _decisionDeadlines[decisionId] = submittedAt.add(
              ttl ?? document.ttl ?? hudDefaultDecisionLifetime,
            );
          case HudConfirmBlock(:final decisionId?, :final ttl):
            _decisionDeadlines[decisionId] = submittedAt.add(
              ttl ?? document.ttl ?? hudDefaultDecisionLifetime,
            );
          case HudStackBlock(:final children) ||
              HudRowBlock(:final children) ||
              HudTilesBlock(:final children) ||
              HudCardBlock(:final children):
            visit(children);
          default:
            break;
        }
      }
    }

    visit(document.blocks);
    // Bound the map: a long-lived endpoint that never resolves decisions
    // must not grow it without limit.
    while (_decisionDeadlines.length > 64) {
      _decisionDeadlines.remove(_decisionDeadlines.keys.first);
    }
  }

  Future<void> close() async {
    _decisionDeadlines.clear();
    await _renders.close();
    await _decisions.close();
    await _events.close();
  }
}
