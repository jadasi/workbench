/// The display arbiter: all arbitration policy lives HERE, above drivers.
///
/// The arbiter is the only component that calls driver render operations.
/// It owns:
/// - priority preemption (P0 interrupts, P3 is ambient),
/// - a bounded pending queue (FIFO within a priority tier),
/// - TTL expiry -> fallback document or clear,
/// - (documentId, nonce) replay dedupe,
/// - lease acquisition/renewal on behalf of the app,
/// - gesture routing: resolves gestures against the current layout and
///   applies selection moves, hold-to-focus claims, decision selection
///   (with the §6 high-risk gate), dismiss, and paging.
///
/// Drivers stay dumb executors: they enforce leases and render what they are
/// told, never deciding what wins.
///
/// Pure Dart, no Flutter imports.
library;

import 'dart:async';

import 'glass_driver.dart';
import 'glass_gesture.dart';
import 'hud_compiler.dart';
import 'hud_document.dart';
import 'hud_patch.dart';
import 'hud_wire.dart';
import 'page_layout.dart';

/// Why the arbiter produced a render.
enum ArbiterRenderReason {
  /// First document shown after start.
  initial,

  /// Same-priority replacement of the current document.
  replacement,

  /// Higher-priority document preempted the current one.
  preemption,

  /// Selection moved within the current document (recompiled).
  selectionMove,

  /// The current document expired; the fallback (if any) was shown.
  expiryFallback,

  /// The queue advanced to the next pending document.
  queueAdvance,

  /// An answer receipt replaced an answered decision.
  receipt,
}

/// A compiled layout the arbiter pushed to the driver.
final class ArbiterRender {
  const ArbiterRender({
    required this.layout,
    required this.reason,
    this.document,
  });

  final PageLayout layout;
  final ArbiterRenderReason reason;
  final HudDocument? document;
}

/// A decision the user resolved on the glass (choice/confirm selection).
///
/// The protocol layer routes this back to the agent (for example as
/// `decision.response`); the arbiter itself never talks to the network.
final class ArbiterDecision {
  const ArbiterDecision({
    required this.decisionId,
    required this.choiceId,
    required this.confirmed,
    required this.decidedAt,
    this.targetElementId,
    this.nonce,
    this.documentId,
  });

  /// Correlation id from the semantic document.
  final String decisionId;

  /// Selected option id.
  final String choiceId;

  /// True when the selected option was the confirm option of a confirm
  /// block. For plain choices this reflects whether the chosen option is the
  /// block's designated affirmative option, when identifiable; default false
  /// means "not an affirmative selection".
  final bool confirmed;

  final DateTime decidedAt;

  /// Element id of the choice/confirm block.
  final String? targetElementId;

  /// The decision block's nonce, when it carries one. The wire layer echoes
  /// it in `decision.response` so the agent can correlate the answer with
  /// its own request (design system §6).
  final String? nonce;

  /// The document that carried the decision. The bridge router uses it to
  /// route the answer only to the endpoint that owns the document.
  final String? documentId;
}

/// The surface a [HudSession] drives. [DisplayArbiter] implements it
/// directly; the per-endpoint bridge router implements it with a view that
/// namespaces document ids and filters both streams to one endpoint.
/// What [HudSurface.submit] did with a document.
enum HudSubmitOutcome {
  /// It is rendering now (initial, preemption, or in-place replacement).
  rendering,

  /// It waits behind a current document of equal or higher priority.
  queued,

  /// It was not accepted: a duplicate nonce, or the surface is not running.
  ignored,
}

abstract interface class HudSurface {
  Stream<ArbiterRender> get renders;
  Stream<ArbiterDecision> get decisions;
  HudSubmitOutcome submit(HudDocument document);
  Future<HudUpdateOutcome> applyUpdate(UiUpdateMessage message);
  void dismiss(String documentId);
}

/// The outcome of applying a `ui.update` (design system §3). [applied] is
/// false when the target document is not the current surface; [textUpdates]
/// lists the in-place updates the driver accepted; [warnings] carries the
/// machine-readable reasons patches could not apply (including driver
/// rejections). The bridge feeds these to `ui.rendered` feedback.
final class HudUpdateOutcome {
  const HudUpdateOutcome({
    required this.applied,
    required this.textUpdates,
    required this.warnings,
  });

  final bool applied;
  final List<HudTextUpdate> textUpdates;
  final List<HudPatchWarning> warnings;
}

final class _QueuedDocument {
  _QueuedDocument(this.document, this.submittedAt);

  final HudDocument document;
  final DateTime submittedAt;
}

/// Arbitrates HUD documents above the glass drivers.
final class DisplayArbiter implements HudSurface {
  DisplayArbiter({
    required this.driver,
    HudCompiler? compiler,
    this.leaseHolderId = 'arbiter',
    this.leaseDuration = const Duration(seconds: 30),
    this.renewInterval = const Duration(seconds: 10),
    this.maxQueued = 8,
    this.fallbackDocument,
    this.onWarning,
    this.receiptHold = const Duration(seconds: 2),
    DateTime Function()? now,
  }) : compiler = compiler ?? HudCompiler(profile: driver.profile),
       _now = now ?? DateTime.now;

  final GlassDriver driver;
  final HudCompiler compiler;
  final String leaseHolderId;
  final Duration leaseDuration;
  final Duration renewInterval;

  /// Maximum pending documents. Oldest-lowest-priority entries are dropped.
  final int maxQueued;

  /// Shown when the current document expires or is dismissed. Null means
  /// "clear the page".
  final HudDocument? fallbackDocument;

  /// Non-fatal policy warnings (lease rejection, render rejection, dropped
  /// duplicates). Wire to structured logging above; never contains document
  /// content beyond ids.
  final void Function(String message)? onWarning;

  /// How long a final answer receipt ("Go · sent", "Go · not delivered")
  /// stays before the surface falls back.
  final Duration receiptHold;

  /// The answer receipt currently on the glasses, if any.
  _DecisionReceipt? _receipt;

  final StreamController<ArbiterRender> _renders =
      StreamController<ArbiterRender>.broadcast();
  final StreamController<ArbiterDecision> _decisions =
      StreamController<ArbiterDecision>.broadcast();
  final List<_QueuedDocument> _queue = <_QueuedDocument>[];
  final List<String> _recentNonceKeys = <String>[];
  final DateTime Function() _now;

  Timer? _ticker;
  StreamSubscription<GlassEvent>? _driverEvents;
  GlassLease? _lease;
  HudDocument? _currentDocument;
  PageLayout? _currentLayout;
  int _visiblePageIndex = 0;

  /// Decision the user has hold-to-focus claimed (design system §6 v3.1).
  /// A high-risk confirm answers on tap only after this claim, or after the
  /// degraded branch's two-consecutive-focus-swipes rule.
  String? _armedDecisionId;

  /// Consecutive focus-cycling swipe gestures (degraded branch). Reset by
  /// any other resolved gesture and by every document change.
  int _consecutiveFocusSwipes = 0;
  bool _started = false;
  bool _disposed = false;

  /// Emits every layout the arbiter pushes to the driver (preview/UI mirror).
  @override
  Stream<ArbiterRender> get renders => _renders.stream;

  /// Emits user-resolved decisions for the protocol layer to route back.
  @override
  Stream<ArbiterDecision> get decisions => _decisions.stream;

  /// The block-level nonce of the current document's decision block, when
  /// it carries one. A decision response must echo it ([ArbiterDecision
  /// .nonce]) so the agent can correlate the answer with its own request.
  String? get currentDecisionNonce => switch (_currentDecisionBlock()) {
    HudChoiceBlock(:final nonce) => nonce,
    HudConfirmBlock(:final nonce) => nonce,
    _ => null,
  };

  PageLayout? get currentLayout => _currentLayout;
  HudDocument? get currentDocument => _currentDocument;
  GlassLease? get lease => _lease;
  int get visiblePageIndex => _visiblePageIndex;
  int get queuedCount => _queue.length;

  /// Starts lease management, driver event listening, and the renew/expiry
  /// ticker. Idempotent.
  void start() {
    if (_started || _disposed) {
      return;
    }
    _started = true;
    _driverEvents = driver.events.listen(_onDriverEvent);
    _ticker = Timer.periodic(renewInterval, (_) => _tick());
    unawaited(_ensureLease());
  }

  /// Stops timers and subscriptions and releases the lease. The arbiter can
  /// be restarted with [start].
  void stop() {
    _ticker?.cancel();
    _ticker = null;
    unawaited(_driverEvents?.cancel());
    _driverEvents = null;
    final lease = _lease;
    _lease = null;
    _started = false;
    if (lease != null) {
      driver.releaseLease(lease.leaseId, lease.holderId).ignore();
    }
  }

  Future<void> dispose() async {
    stop();
    _receipt?.cancel();
    _receipt = null;
    _disposed = true;
    await _renders.close();
    await _decisions.close();
  }

  // --- Submissions -----------------------------------------------------------

  /// Submits a document for display. Validation happens in the constructor;
  /// this method applies dedupe, priority, and queue policy, then renders
  /// (immediately or via the queue).
  @override
  HudSubmitOutcome submit(HudDocument document) {
    if (_disposed) {
      return HudSubmitOutcome.ignored;
    }
    if (!_started) {
      onWarning?.call('submit before start: ${document.documentId}');
      return HudSubmitOutcome.ignored;
    }

    // Replay protection applies only to documents that carry a nonce.
    // Without one every re-render of an id shared the key `id#`, so all
    // renders after the first were dropped as duplicates (C1 hardware:
    // 119 of 120). Revision ordering is enforced upstream by the wire layer.
    final nonce = document.nonce;
    if (nonce != null && nonce.isNotEmpty) {
      final nonceKey = '${document.documentId}#$nonce';
      if (_recentNonceKeys.contains(nonceKey)) {
        onWarning?.call('duplicate submission ignored: $nonceKey');
        return HudSubmitOutcome.ignored;
      }
      _recentNonceKeys.add(nonceKey);
      if (_recentNonceKeys.length > 32) {
        _recentNonceKeys.removeAt(0);
      }
    }

    final current = _currentDocument;
    if (current == null) {
      unawaited(_render(document, ArbiterRenderReason.initial));
      return HudSubmitOutcome.rendering;
    }
    if (document.priority.index < current.priority.index) {
      // Higher priority (lower enum index) preempts.
      _queue.removeWhere(
        (queued) => queued.document.documentId == document.documentId,
      );
      unawaited(_render(document, ArbiterRenderReason.preemption));
      return HudSubmitOutcome.rendering;
    }
    if (document.documentId == current.documentId) {
      // Same document, same or lower priority: replace in place.
      unawaited(_render(document, ArbiterRenderReason.replacement));
      return HudSubmitOutcome.rendering;
    }
    _enqueue(document);
    // Queue overflow may have dropped it straight away.
    return _queue.any((q) => identical(q.document, document))
        ? HudSubmitOutcome.queued
        : HudSubmitOutcome.ignored;
  }

  void _enqueue(HudDocument document) {
    _queue.removeWhere(
      (queued) => queued.document.documentId == document.documentId,
    );
    _queue.add(_QueuedDocument(document, _now()));
    _queue.sort(
      (a, b) => a.document.priority.index.compareTo(b.document.priority.index),
    );
    while (_queue.length > maxQueued) {
      _queue.removeLast();
      onWarning?.call('queue overflow: dropped lowest-priority document');
    }
  }

  // --- ui.update patches --------------------------------------------------------

  /// Applies a parsed `ui.update` to the CURRENT document (design system
  /// §3): patches that map to text go to the driver as in-place
  /// `updateText` calls; the page is never rebuilt. The patched document
  /// becomes the current document, so later selection moves and patches see
  /// the new state; the compiled layout stays as the gesture context.
  ///
  /// Revision gating is the caller's job: run the message through
  /// `HudRevisionRegistry.checkAndRecord` before calling this, so a stale
  /// or duplicate revision never reaches the surface. An update for a
  /// document that is not the current surface is a no-op with a warning.
  @override
  Future<HudUpdateOutcome> applyUpdate(UiUpdateMessage message) async {
    if (_disposed) {
      return const HudUpdateOutcome(
        applied: false,
        textUpdates: [],
        warnings: [],
      );
    }
    final current = _currentDocument;
    if (current == null || current.documentId != message.documentId) {
      onWarning?.call(
        'ui.update for non-current document: ${message.documentId}',
      );
      return const HudUpdateOutcome(
        applied: false,
        textUpdates: [],
        warnings: [],
      );
    }
    if (!_started) {
      onWarning?.call('ui.update before start: ${message.documentId}');
      return const HudUpdateOutcome(
        applied: false,
        textUpdates: [],
        warnings: [],
      );
    }

    final result = applyHudPatches(
      document: current,
      patches: message.patches,
      revision: message.revision,
    );
    final warnings = <HudPatchWarning>[...result.warnings];
    final accepted = <HudTextUpdate>[];
    for (final update in result.textUpdates) {
      final driverResult = await driver.updateText(
        update.elementId,
        update.text,
        leaseId: _lease?.leaseId,
      );
      if (driverResult.isApplied) {
        accepted.add(update);
        continue;
      }
      if (driverResult.status != GlassOperationStatus.unsupported) {
        warnings.add(
          HudPatchWarning(
            code: HudPatchWarningCode.driverUpdateRejected,
            message: 'updateText rejected (${driverResult.status.name}) '
                'for ${update.elementId}: '
                '${driverResult.reason ?? '-'}',
            target: update.elementId,
          ),
        );
        onWarning?.call(
          'updateText rejected (${driverResult.status.name}) for '
          '${update.elementId}: ${driverResult.reason ?? '-'}',
        );
      }
      // An unsupported driver keeps the stale text until the next full
      // render; the document model still advanced, so that render shows the
      // patched text. No rebuild is triggered here: updates never rebuild.
    }
    _currentDocument = result.document;
    for (final warning in result.warnings) {
      onWarning?.call(warning.message);
    }
    return HudUpdateOutcome(
      applied: true,
      textUpdates: accepted,
      warnings: warnings,
    );
  }

  /// Dismisses the CURRENT document when its id matches [documentId] — the
  /// `ui.clear` wire path. A non-current id warns and does nothing, so a
  /// stale clear can never tear down another document's surface.
  @override
  void dismiss(String documentId) {
    if (_disposed) {
      return;
    }
    if (_currentDocument?.documentId != documentId) {
      onWarning?.call('ui.clear for non-current document: $documentId');
      return;
    }
    _dismiss();
    // The wire revision registry owns HUD monotonicity; releasing the
    // submission-dedupe keys for this id lets a cleared document render
    // again (for example at a fresh revision 1) without tripping the
    // bridge's duplicate-delivery guard.
    _recentNonceKeys.removeWhere(
      (key) => key.startsWith('$documentId#'),
    );
  }

  /// Removes every queued and current document whose id passes [test].
  /// The bridge router calls this when an endpoint is removed or edited, so
  /// that endpoint's surfaces leave the glasses without touching any other
  /// endpoint's documents.
  void dismissMatching(bool Function(String documentId) test) {
    if (_disposed) {
      return;
    }
    _queue.removeWhere((queued) => test(queued.document.documentId));
    final current = _currentDocument;
    if (current != null && test(current.documentId)) {
      dismiss(current.documentId);
    }
  }

  // --- Expiry -----------------------------------------------------------------

  /// Expires the current document (and prunes expired queue entries) at
  /// [now]. Called by the internal ticker; public for deterministic tests.
  void checkExpiry(DateTime now) {
    final layout = _currentLayout;
    if (layout != null) {
      final expiresAt = layout.expiresAt;
      if (expiresAt != null && !now.isBefore(expiresAt)) {
        // Expiry ends the decision's focus session: a hold claim and the
        // degraded swipe streak die with the document (design system §6).
        // The compiler already folds a decision block's own TTL into the
        // layout's expiresAt, so a decision that times out cancels here —
        // no decision.response is emitted for an expired decision.
        _armedDecisionId = null;
        _consecutiveFocusSwipes = 0;
        _currentDocument = null;
        _currentLayout = null;
        _advanceAfterExpiry(now);
        return;
      }
    }
    _queue.removeWhere((queued) {
      final ttl = queued.document.ttl;
      if (ttl == null) {
        return false;
      }
      return !now.isBefore(queued.submittedAt.add(ttl));
    });
  }

  void _advanceAfterExpiry(DateTime now) {
    final fallback = fallbackDocument;
    if (fallback != null) {
      unawaited(_render(fallback, ArbiterRenderReason.expiryFallback));
      return;
    }
    if (_queue.isEmpty) {
      unawaited(
        driver.clearPage(leaseId: _lease?.leaseId).then((result) {
          if (!result.isApplied &&
              result.status != GlassOperationStatus.unsupported) {
            onWarning?.call('clear after expiry rejected: ${result.status}');
          }
        }),
      );
      return;
    }
    final next = _queue.removeAt(0);
    unawaited(_render(next.document, ArbiterRenderReason.queueAdvance));
  }

  // --- Rendering ----------------------------------------------------------------

  Future<void> _render(
    HudDocument document,
    ArbiterRenderReason reason,
  ) async {
    if (reason != ArbiterRenderReason.selectionMove) {
      // A document change ends the previous decision's focus session: the
      // hold-to-focus claim and the degraded swipe streak do not carry over
      // (design system §6 v3.1).
      _armedDecisionId = null;
      _consecutiveFocusSwipes = 0;
    }
    var layout = compiler.compile(document, now: _now());
    // Armed state for pixel drivers: a hold claim, or (hold reserved for a
    // future menu) two consecutive focus swipes on a decision.
    var armed = _armedDecisionId;
    if (armed == null &&
        reason == ArbiterRenderReason.selectionMove &&
        _consecutiveFocusSwipes >= 2) {
      armed = _findInteractive(layout)?.decisionId;
    }
    if (armed != null) {
      layout = layout.withArmed(armed);
    }
    _currentDocument = document;
    _currentLayout = layout;
    _visiblePageIndex = 0;
    if (_lease == null && _started) {
      // start() acquires the lease asynchronously; the first render (the
      // ambient document on activation) must wait for it instead of being
      // rejected with no retry, which left the glasses blank.
      await _ensureLease();
      if (_disposed || !identical(_currentDocument, document)) {
        return;
      }
    }
    final result = await driver.renderPage(
      layout,
      leaseId: _lease?.leaseId,
    );
    if (!result.isApplied) {
      onWarning?.call(
        'render rejected (${result.status}) for ${document.documentId}: '
        '${result.reason ?? '-'}',
      );
    }
    if (!_renders.isClosed) {
      _renders.add(
        ArbiterRender(layout: layout, reason: reason, document: document),
      );
    }
  }

  // --- Gestures ------------------------------------------------------------------

  /// Routes a gesture (from the driver's event stream or an input source)
  /// against the current layout. The arbiter is the policy layer: it applies
  /// selection moves, hold-to-focus claims, decisions (with the high-risk
  /// gate), dismiss, and paging.
  void onGesture(InputEvent event) {
    if (_disposed) {
      return;
    }
    final layout = _currentLayout;
    if (layout == null) {
      return;
    }
    final resolution = layout.resolve(event.kind);
    if (!resolution.isResolved) {
      return;
    }
    switch (resolution.action) {
      case LayoutAction.moveSelectionUp:
        _countFocusSwipe();
        _moveSelection(-1);
      case LayoutAction.moveSelectionDown:
        _countFocusSwipe();
        _moveSelection(1);
      case LayoutAction.claimFocus:
        _consecutiveFocusSwipes = 0;
        _claimFocus(layout);
      case LayoutAction.selectFocused:
        // No streak reset here: the high-risk gate reads the streak. Both
        // terminal paths inside _selectFocused (ignored tap and emitted
        // decision) reset it.
        _selectFocused(layout, resolution);
      case LayoutAction.dismiss:
        _consecutiveFocusSwipes = 0;
        _dismiss();
      case LayoutAction.nextPage:
        _consecutiveFocusSwipes = 0;
        unawaited(
          driver
              .showPage(
                _visiblePageIndex + 1,
                leaseId: _lease?.leaseId,
              )
              .then((result) {
                if (result.isApplied) {
                  _visiblePageIndex += 1;
                }
              }),
        );
      case LayoutAction.previousPage:
        _consecutiveFocusSwipes = 0;
        unawaited(
          driver
              .showPage(
                _visiblePageIndex - 1,
                leaseId: _lease?.leaseId,
              )
              .then((result) {
                if (result.isApplied && _visiblePageIndex > 0) {
                  _visiblePageIndex -= 1;
                }
              }),
        );
      case LayoutAction.none:
        break;
    }
  }

  /// The two-swipe streak arms a high-risk confirm only on the degraded
  /// branch (hold delivery unproven). Where hold is proven, swipes may move
  /// focus but never arm: high risk still needs a deliberate hold.
  void _countFocusSwipe() {
    if (compiler.profile.capabilities.holdGestures) {
      _consecutiveFocusSwipes = 0;
      return;
    }
    _consecutiveFocusSwipes += 1;
  }

  /// Hold-to-focus (design system §6 v3.1): move focus one step forward
  /// within the interactive element, then claim focus on its decision. The
  /// claim is what lets a later tap answer even a high-risk confirm; on
  /// endpoints without proven hold delivery the compiler never emits this
  /// binding and the two-swipe streak rule takes its place.
  void _claimFocus(PageLayout layout) {
    final interactive = _findInteractive(layout);
    if (interactive == null) {
      return;
    }
    // Arm first, so the focus move's render carries the armed state to the
    // driver (a selection move keeps the claim). Hold cycles focus and
    // wraps, so every option stays reachable.
    final decisionId = interactive.decisionId;
    if (decisionId != null) {
      _armedDecisionId = decisionId;
    }
    _moveSelection(1, wrap: true);
  }

  void _moveSelection(int delta, {bool wrap = false}) {
    final document = _currentDocument;
    final layout = _currentLayout;
    if (document == null || layout == null) {
      return;
    }
    final interactive = _findInteractive(layout);
    if (interactive == null) {
      return;
    }
    final selectedRow = interactive.subRows.firstWhereOrNull(
      (row) => row.selected,
    );
    final currentItemId = selectedRow?.itemId ?? interactive.focusItemId;
    if (currentItemId == null) {
      return;
    }
    final moved = _shiftDocumentSelection(
      document,
      interactive,
      delta,
      wrap: wrap,
    );
    if (moved == null) {
      // Focus is already at the end. A second swipe there still completes
      // the two-swipe arming streak, so repaint to show the armed cursor.
      if (_consecutiveFocusSwipes == 2 && interactive.decisionId != null) {
        unawaited(_render(document, ArbiterRenderReason.selectionMove));
      }
      return;
    }
    unawaited(_render(moved, ArbiterRenderReason.selectionMove));
  }

  /// Moves selection [delta] steps within the FULL document item list (the
  /// layout window may hide neighbors), returning the recompiled document or
  /// null when already at an edge.
  HudDocument? _shiftDocumentSelection(
    HudDocument document,
    LayoutElement interactive,
    int delta, {
    bool wrap = false,
  }) {
    final block = _findBlock(document.blocks, interactive.elementId);
    if (block == null) {
      return null;
    }
    final List<String> itemIds;
    final String currentItemId;
    switch (block) {
      case HudListBlock(:final items):
        itemIds = items.map((item) => item.itemId.value).toList();
        currentItemId = interactive.focusItemId ?? '';
      case HudChoiceBlock(:final options):
        itemIds = options
            .map((option) => option.optionId.value)
            .toList();
        currentItemId = interactive.focusItemId ?? '';
      case HudConfirmBlock(:final elementId):
        itemIds = <String>[
          '${elementId.value}-cancel',
          '${elementId.value}-confirm',
        ];
        currentItemId = interactive.focusItemId ?? '';
      default:
        return null;
    }
    final currentIndex = itemIds.indexOf(currentItemId);
    if (currentIndex < 0) {
      return null;
    }
    final nextIndex = wrap
        ? (currentIndex + delta) % itemIds.length
        : (currentIndex + delta).clamp(0, itemIds.length - 1);
    if (nextIndex == currentIndex) {
      return null;
    }
    final nextItemId = itemIds[nextIndex];
    return document.withSelection(
      interactive.elementId,
      HudElementId.parse(nextItemId),
    );
  }

  void _selectFocused(PageLayout layout, GestureResolution resolution) {
    final interactive = _findInteractive(layout);
    if (interactive == null) {
      return;
    }
    final choiceId = interactive.focusItemId;
    final decisionId = interactive.decisionId;
    if (choiceId == null || decisionId == null) {
      // Lists have no decision yet (detail views arrive with the shell);
      // selection taps are no-ops above the driver.
      return;
    }
    var confirmed = false;
    final document = _currentDocument;
    if (document != null) {
      final block = _findBlock(document.blocks, interactive.elementId);
      if (block is HudConfirmBlock) {
        if (block.risk == HudRisk.high) {
          // High-risk gate (design system §6 v3.1): a stray tap alone can
          // never confirm. It answers after hold-to-focus claimed this
          // decision (primary branch) or after two consecutive focus-cycle
          // swipes (degraded branch, hold delivery unproven).
          final armed = _armedDecisionId == decisionId;
          if (!armed && _consecutiveFocusSwipes < 2) {
            onWarning?.call(
              'high-risk tap ignored without hold-to-focus: $decisionId',
            );
            _consecutiveFocusSwipes = 0;
            return;
          }
        }
        confirmed = choiceId == '${block.elementId.value}-confirm';
      }
    }
    if (_decisions.isClosed) {
      return;
    }
    final decision = _currentDecisionBlock();
    final String? armedNonce = switch (decision) {
      HudChoiceBlock() => decision.nonce,
      HudConfirmBlock() => decision.nonce,
      _ => null,
    };
    _armedDecisionId = null;
    _consecutiveFocusSwipes = 0;
    final answeredDocument = _currentDocument;
    _decisions.add(
      ArbiterDecision(
        decisionId: decisionId,
        choiceId: choiceId,
        confirmed: confirmed,
        decidedAt: _now(),
        targetElementId: interactive.elementId,
        nonce: armedNonce,
        documentId: answeredDocument?.documentId,
      ),
    );
    if (answeredDocument != null) {
      _showReceipt(
        document: answeredDocument,
        decisionId: decisionId,
        label: _answerLabel(decision, choiceId) ?? choiceId,
        deadline: layout.expiresAt ?? _now().add(const Duration(minutes: 2)),
      );
    }
  }

  // --- Answer receipts ---------------------------------------------------------
  //
  // After the wearer answers, the decision is replaced by a receipt under the
  // same document id: "<answer> · sending" until the bridge reports the
  // outcome, then "<answer> · sent" or "<answer> · not delivered" for
  // [receiptHold], then the surface falls back. With no report by the
  // decision deadline the receipt shows "not delivered" (owner, 2026-12-19).
  // Delivery is claimed only after the agent's acknowledgement.

  /// Reports the delivery outcome of the answer to [decisionId] on
  /// [documentId]. Ignored when that receipt is no longer on the glasses.
  void reportDecisionDelivery(
    String documentId,
    String decisionId, {
    required bool delivered,
  }) {
    final receipt = _receipt;
    if (_disposed ||
        receipt == null ||
        receipt.documentId != documentId ||
        receipt.decisionId != decisionId ||
        receipt.settled) {
      return;
    }
    _settleReceipt(receipt, delivered: delivered);
  }

  String? _answerLabel(HudBlock? decision, String choiceId) =>
      switch (decision) {
        HudChoiceBlock(:final options) => options
            .firstWhereOrNull((option) => option.optionId.value == choiceId)
            ?.label,
        HudConfirmBlock(:final elementId, :final confirmLabel) when
            choiceId == '${elementId.value}-confirm' =>
          confirmLabel,
        HudConfirmBlock(:final cancelLabel) => cancelLabel,
        _ => null,
      };

  void _showReceipt({
    required HudDocument document,
    required String decisionId,
    required String label,
    required DateTime deadline,
  }) {
    _receipt?.cancel();
    final receipt = _DecisionReceipt(
      documentId: document.documentId,
      decisionId: decisionId,
      label: label,
      priority: document.priority,
    );
    _receipt = receipt;
    unawaited(_render(receipt.document('sending'), ArbiterRenderReason.receipt));
    final wait = deadline.difference(_now());
    receipt.timer = Timer(wait.isNegative ? Duration.zero : wait, () {
      if (identical(_receipt, receipt) && !receipt.settled) {
        _settleReceipt(receipt, delivered: false);
      }
    });
  }

  void _settleReceipt(_DecisionReceipt receipt, {required bool delivered}) {
    receipt
      ..settled = true
      ..cancel();
    if (_currentDocument?.documentId != receipt.documentId) {
      // Something else took the glasses; nothing to update.
      if (identical(_receipt, receipt)) {
        _receipt = null;
      }
      return;
    }
    unawaited(
      _render(
        receipt.document(delivered ? 'sent' : 'not delivered'),
        ArbiterRenderReason.receipt,
      ),
    );
    receipt.timer = Timer(receiptHold, () {
      if (!identical(_receipt, receipt)) {
        return;
      }
      _receipt = null;
      if (_currentDocument?.documentId == receipt.documentId) {
        _dismiss();
      }
    });
  }

  void _dismiss() {
    _armedDecisionId = null;
    _consecutiveFocusSwipes = 0;
    _currentDocument = null;
    _currentLayout = null;
    _advanceAfterExpiry(_now());
  }

  /// Finds the block with the given element id anywhere in the tree,
  /// including blocks nested inside containers.
  static HudBlock? _findBlock(
    List<HudBlock> blocks,
    String elementId,
  ) {
    for (final block in blocks) {
      if (block.elementId.value == elementId) {
        return block;
      }
      final children = switch (block) {
        HudStackBlock() => block.children,
        HudRowBlock() => block.children,
        HudTilesBlock() => block.children,
        HudCardBlock() => block.children,
        _ => null,
      };
      if (children != null) {
        final found = _findBlock(children, elementId);
        if (found != null) {
          return found;
        }
      }
    }
    return null;
  }

  /// The current document's decision block (choice or confirm) anywhere in
  /// the tree, or null when the current document carries no decision.
  HudBlock? _currentDecisionBlock() {
    final document = _currentDocument;
    if (document == null) {
      return null;
    }
    for (final block in document.blocks) {
      final found = _findDecisionBlock(block);
      if (found != null) {
        return found;
      }
    }
    return null;
  }

  static HudBlock? _findDecisionBlock(HudBlock block) {
    if (block is HudChoiceBlock || block is HudConfirmBlock) {
      return block;
    }
    final children = switch (block) {
      HudStackBlock() => block.children,
      HudRowBlock() => block.children,
      HudTilesBlock() => block.children,
      HudCardBlock() => block.children,
      _ => null,
    };
    if (children == null) {
      return null;
    }
    for (final child in children) {
      final found = _findDecisionBlock(child);
      if (found != null) {
        return found;
      }
    }
    return null;
  }

  LayoutElement? _findInteractive(PageLayout layout) {
    for (final element in layout.elements) {
      if ((element.kind == LayoutElementKind.list ||
              element.kind == LayoutElementKind.choice) &&
          element.focusItemId != null) {
        return element;
      }
    }
    return null;
  }

  // --- Lease / driver events ----------------------------------------------------

  void _tick() {
    final now = _now();
    final lease = _lease;
    if (lease != null) {
      if (lease.isExpired(now)) {
        _lease = null;
        onWarning?.call('lease expired: ${lease.leaseId}');
        unawaited(_ensureLease());
      } else {
        unawaited(
          driver.renewLease(lease.leaseId, lease.holderId).then((result) {
            if (result.status == GlassLeaseStatus.expired ||
                result.status == GlassLeaseStatus.notFound) {
              _lease = null;
              unawaited(_ensureLease());
            } else if (result.lease != null) {
              _lease = result.lease;
            }
          }),
        );
      }
    }
    checkExpiry(now);
  }

  Future<void> _ensureLease() async {
    if (_disposed) {
      return;
    }
    final result = await driver.acquireLease(
      holderId: leaseHolderId,
      duration: leaseDuration,
    );
    if (_disposed || !_started) {
      // Stopped or disposed while the acquire was in flight: release the
      // late lease so a dead arbiter never keeps the channel held.
      final late = result.lease;
      if (late != null &&
          (result.status == GlassLeaseStatus.granted ||
              result.status == GlassLeaseStatus.renewed)) {
        unawaited(driver.releaseLease(late.leaseId, late.holderId));
      }
      return;
    }
    if (result.status == GlassLeaseStatus.granted ||
        result.status == GlassLeaseStatus.renewed) {
      _lease = result.lease;
      return;
    }
    _lease = null;
    onWarning?.call('lease acquire rejected: ${result.status}');
  }

  void _onDriverEvent(GlassEvent event) {
    switch (event) {
      case GlassLeaseEvent(:final status):
        if (status == GlassLeaseStatus.expired ||
            status == GlassLeaseStatus.notFound) {
          _lease = null;
          unawaited(_ensureLease());
        }
      case GlassConnectionEvent(:final state):
        if (state == GlassConnectionState.disconnected ||
            state == GlassConnectionState.error) {
          // Keep the layout for gesture context, but surface the degraded
          // state; renders will be rejected by the driver anyway.
          onWarning?.call('driver $state; display state may be stale');
        }
      case GlassGestureEvent(:final gesture):
        // Driver gestures flow straight into arbitration; the driver's own
        // target attribution is advisory, the arbiter re-resolves against
        // the layout it last rendered (idempotent, same resolver).
        onGesture(gesture);
      case GlassBatteryEvent():
        break;
    }
  }
}

extension _FirstOrNull<T> on Iterable<T> {
  T? firstWhereOrNull(bool Function(T element) test) {
    for (final element in this) {
      if (test(element)) {
        return element;
      }
    }
    return null;
  }
}

/// The receipt that replaces an answered decision on the glasses.
final class _DecisionReceipt {
  _DecisionReceipt({
    required this.documentId,
    required this.decisionId,
    required this.label,
    required this.priority,
  });

  final String documentId;
  final String decisionId;
  final String label;
  final HudPriority priority;
  bool settled = false;
  Timer? timer;
  int _revision = 0;

  /// One text row: the chosen answer and its delivery state. A fresh nonce
  /// per state keeps each update distinct.
  HudDocument document(String state) {
    _revision += 1;
    return HudDocument(
      documentId: documentId,
      priority: priority,
      nonce: 'receipt-$decisionId-$_revision',
      blocks: <HudBlock>[
        HudTextBlock(
          elementId: HudElementId.parse('receipt'),
          text: '$label · $state',
          emphasis: HudEmphasis.focus,
        ),
      ],
    );
  }

  void cancel() {
    timer?.cancel();
    timer = null;
  }
}
