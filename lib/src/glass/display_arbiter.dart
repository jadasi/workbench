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

import 'display_sleep.dart';
import 'glass_driver.dart';
import 'glass_gesture.dart';
import 'hud_compiler.dart';
import 'compose.dart' show composeDocumentId;
import 'hud_document.dart';
import 'hud_patch.dart';
import 'hud_tokens.dart';
import 'hud_wire.dart';
import 'page_layout.dart';
import 'seed.dart';

/// Separator between an endpoint token and the agent's document id inside
/// the arbiter. The bridge router writes it; the arbiter only reads it, to
/// keep one queue per endpoint without ever learning an endpoint's name.
const String hudScopeSeparator = '␟';

/// The endpoint token of a scoped document id, or the empty string for an
/// unscoped id (the phone's own documents).
String hudEndpointOf(String scopedDocumentId) {
  final index = scopedDocumentId.indexOf(hudScopeSeparator);
  return index < 0 ? '' : scopedDocumentId.substring(0, index);
}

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

  /// A home-screen widget reached the glasses (contract revision 8). The
  /// layout is the seed's; the document is the widget's own.
  widgetShown,

  /// The hold menu opened or its focus moved (contract revision 12). The
  /// document is the shell's menu, never an agent's.
  menu,

  /// The current document drawn again because the glasses did not show
  /// it: the lenses reconnected or the last render was rejected.
  repaint,
}

/// Document id of the shell-owned hold menu.
const String hudMenuDocumentId = 'shell-hold-menu';

/// How long an untouched hold menu stays open (owner, 2026-12-20).
const Duration hudMenuIdleTimeout = Duration(seconds: 20);

/// Taps this soon after the menu opened are ignored, so lifting the finger
/// that opened it can never select an item.
const Duration hudMenuTapGuard = Duration(milliseconds: 400);

enum _MenuEntryKind { agent, shell, home, cancel, confirm }

/// A control of the phone's own that the wearer can reach from the hold
/// menu. Agents cannot add, remove, or trigger one.
final class HudShellAction {
  const HudShellAction({required this.label, required this.run});

  final String label;
  final void Function() run;
}

final class _MenuEntry {
  const _MenuEntry(this.id, this.label, this.kind, {this.item, this.action});

  final String id;
  final String label;
  final _MenuEntryKind kind;
  final HudMenuItem? item;
  final HudShellAction? action;
}

/// The open hold menu: one shell list over the current surface. Agent items
/// of [contextDocumentId] come first, then Home. A `med` item turns the
/// list into a Cancel / Confirm pair, Cancel focused.
final class _HoldMenu {
  _HoldMenu({
    required this.contextDocumentId,
    required this.entries,
    required this.openedAt,
  });

  final String? contextDocumentId;
  List<_MenuEntry> entries;
  final DateTime openedAt;
  int focus = 0;
  Timer? idle;
}

/// A wearer action that is not a decision, reported to the owning endpoint
/// as `ui.event` (contract revision 8).
final class ArbiterEvent {
  const ArbiterEvent({
    required this.documentId,
    required this.kind,
    this.elementId,
  });

  /// The document the action happened on (scoped until the router strips
  /// the endpoint token).
  final String documentId;

  /// `open`, `page`, `dismiss`, `widget_focus`, or `menu`.
  final String kind;
  final String? elementId;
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
    this.choiceIds,
  });

  /// Correlation id from the semantic document.
  final String decisionId;

  /// The checked option ids of a multi-select answer (Phase D8), in option
  /// order; null for every single answer. [choiceId] is empty then.
  final List<String>? choiceIds;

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

  /// It is valid but a space rule holds it back for now: a widget that is
  /// not the one on the home screen, a widget refresh coalesced under the
  /// refresh limit, or a document inside the wearer's dismiss cool-down
  /// (contract revision 8, `ui.rendered` status `deferred`).
  deferred,

  /// It was refused for a space limit (too many widgets, a widget that is
  /// too large or uses a reserved id).
  rejected,
}

abstract interface class HudSurface {
  Stream<ArbiterRender> get renders;
  Stream<ArbiterDecision> get decisions;

  /// Wearer actions that are not decisions (`ui.event`).
  Stream<ArbiterEvent> get events;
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
    this.deferred = false,
    this.figureUpdates = const <HudFigureUpdate>[],
  });

  /// The stat value updates the driver accepted (a bound stat repainted in
  /// place, Phase D8).
  final List<HudFigureUpdate> figureUpdates;

  /// True when the update was accepted but a space rule holds it back (a
  /// widget refresh coalesced under the refresh limit).
  final bool deferred;

  final bool applied;
  final List<HudTextUpdate> textUpdates;
  final List<HudPatchWarning> warnings;
}

final class _QueuedDocument {
  _QueuedDocument(this.document, this.submittedAt);

  final HudDocument document;

  /// When the agent submitted it. A displaced document keeps its original
  /// time, so its lifetime never restarts when it returns.
  final DateTime submittedAt;

  /// The deadline compiled from [submittedAt], resolved once on first use.
  DateTime? deadline;
  bool deadlineResolved = false;
}

/// One home-screen widget (the `glance` space).
final class _Widget {
  _Widget(this.document, this.lastApplied);

  HudDocument document;

  /// When this widget's content last reached the home screen; the refresh
  /// limit counts from here.
  DateTime lastApplied;

  /// The latest coalesced refresh waiting for the refresh limit.
  HudDocument? pending;
  Timer? timer;
  DateTime? expiresAt;

  /// True once the current content has been reported as shown.
  bool announced = false;
}

/// Builds the home document (the seed) for the widget currently selected,
/// or null when there is none. [pendingDecisions] counts unanswered
/// decisions on the glasses or waiting behind the current document.
typedef HomeBuilder =
    HudDocument Function(SeedWidgetView? widget, int pendingDecisions);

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
    this.homeBuilder,
    this.onWarning,
    this.onOpenOnPhone,
    this.shellActions,
    this.receiptHold = const Duration(seconds: 2),
    DisplaySleepPolicy sleepPolicy = const DisplaySleepPolicy(),
    this.onSleepChanged,
    DateTime Function()? now,
  }) : compiler = compiler ?? HudCompiler(profile: driver.profile),
       _sleepPolicy = sleepPolicy,
       _now = now ?? DateTime.now;

  final GlassDriver driver;
  final HudCompiler compiler;
  final String leaseHolderId;
  final Duration leaseDuration;
  final Duration renewInterval;

  /// Maximum pending documents per endpoint. The oldest lowest-priority
  /// entry of that endpoint is dropped; one endpoint never evicts another's.
  final int maxQueued;

  /// Shown when the current document expires or is dismissed. Null means
  /// "clear the page".
  final HudDocument? fallbackDocument;

  /// Builds the home screen (the seed) from the current widget selection.
  /// When set it replaces [fallbackDocument]: whenever nothing else holds
  /// the glasses, the arbiter shows what this builds.
  final HomeBuilder? homeBuilder;

  /// The phone's own hold-menu entries, read each time the menu opens.
  final List<HudShellAction> Function()? shellActions;

  /// Non-fatal policy warnings (lease rejection, render rejection, dropped
  /// duplicates). Wire to structured logging above; never contains document
  /// content beyond ids.
  final void Function(String message)? onWarning;

  /// Opens a link row's url on the phone (contract revision 11). Called
  /// with the url and the row text when the wearer selects a list row that
  /// has a url; the `ui.event` `open` is still sent to the owner.
  final void Function(String url, String label)? onOpenOnPhone;

  /// How long a final answer receipt ("Go · sent", "Go · not delivered")
  /// stays before the surface falls back.
  final Duration receiptHold;

  /// The answer receipt currently on the glasses, if any.
  _DecisionReceipt? _receipt;

  final StreamController<ArbiterRender> _renders =
      StreamController<ArbiterRender>.broadcast();
  final StreamController<ArbiterDecision> _decisions =
      StreamController<ArbiterDecision>.broadcast();
  /// One queue per endpoint token (shell contract §2): no ordering exists
  /// across endpoints, only the display's own pick of what shows next.
  final Map<String, List<_QueuedDocument>> _queues =
      <String, List<_QueuedDocument>>{};

  /// Home-screen widgets in arrival order, keyed by scoped document id.
  final Map<String, _Widget> _widgets = <String, _Widget>{};
  String? _selectedWidgetId;

  /// The hold menu, while open. Agent renders and updates keep changing the
  /// state underneath but do not reach the glasses until it closes; a
  /// decision or an interrupt closes it and wins.
  _HoldMenu? _menu;

  /// True while the hold menu is on the glasses.
  bool get menuOpen => _menu != null;

  /// True when the last page render was rejected, so the glasses may not
  /// show [currentDocument]. A gesture then only repaints: the wearer can
  /// never answer or open something they cannot see.
  bool _displayStale = false;

  /// True when the glasses may not show the current document.
  bool get displayStale => _displayStale;

  /// The endpoint the wearer last acted on (a gesture on its document or
  /// widget). It wins ties inside a space.
  String? _lastInteractedEndpoint;

  /// Scoped document ids the wearer dismissed, with the time the cool-down
  /// ends. A cooled document cannot reclaim the display.
  final Map<String, DateTime> _dismissedUntil = <String, DateTime>{};

  /// When each agent document was last submitted: the anchor its TTL and
  /// decision deadline count from, however long it waited or was displaced.
  final Map<String, DateTime> _submittedAt = <String, DateTime>{};
  final StreamController<ArbiterEvent> _events =
      StreamController<ArbiterEvent>.broadcast();
  final List<String> _recentNonceKeys = <String>[];
  final DateTime Function() _now;

  // --- Display sleep (owner decision, 2026-12-22) -----------------------------

  /// The idle policy in force; the controller replaces it from Tools.
  DisplaySleepPolicy _sleepPolicy;

  /// True while the display is blanked by idle. The current document,
  /// queues, and countdowns stay alive; wake repaints the current surface
  /// unchanged.
  bool _sleeping = false;
  Timer? _idleTimer;

  /// Reports sleep transitions for structured logging (no document content).
  final void Function(bool sleeping)? onSleepChanged;

  /// True while the idle blank is on the glasses.
  bool get displaySleeping => _sleeping;

  /// Replaces the idle policy (Tools settings). Disabling it wakes the
  /// display and cancels the idle timer.
  void updateSleepPolicy(DisplaySleepPolicy policy) {
    if (_disposed) {
      return;
    }
    _sleepPolicy = policy;
    if (!policy.enabled && _sleeping) {
      _wake();
      return;
    }
    _restartIdleTimer();
  }

  /// Any wearer activity (a gesture, a head lift, a wear event) resets the
  /// idle window and wakes the display when it was sleeping.
  void noteActivity() {
    if (_disposed || !_started) {
      return;
    }
    if (_sleeping) {
      _wake();
      return;
    }
    _restartIdleTimer();
  }

  /// A head lift from the IMU wake detector; gated by the policy's
  /// [DisplaySleepPolicy.headWakeEnabled].
  void noteHeadPoseUp() {
    if (_disposed || !_started || !_sleepPolicy.headWakeEnabled) {
      return;
    }
    noteActivity();
  }

  void _restartIdleTimer() {
    _idleTimer?.cancel();
    _idleTimer = null;
    if (!_sleepPolicy.enabled || _sleeping || !_started) {
      return;
    }
    // A pending decision keeps the display available longer: the wearer may
    // still answer it, and its own TTL is the real deadline.
    final timeout = (_currentDocument?.hasDecision ?? false)
        ? _sleepPolicy.decisionIdleTimeout
        : _sleepPolicy.idleTimeout;
    _idleTimer = Timer(timeout, _enterSleep);
  }

  void _enterSleep() {
    _idleTimer = null;
    if (_sleeping || _disposed || !_started) {
      return;
    }
    _sleeping = true;
    onSleepChanged?.call(true);
    // Blank through the driver under the arbiter's lease; the document,
    // queue, and countdowns are untouched, so wake redraws them as-is.
    unawaited(
      driver.clearPage(leaseId: _lease?.leaseId).then((result) {
        if (result.status != GlassOperationStatus.applied && _sleeping) {
          onWarning?.call('display sleep blank rejected: ${result.status}');
        }
      }),
    );
  }

  void _wake() {
    if (!_sleeping) {
      return;
    }
    _sleeping = false;
    onSleepChanged?.call(false);
    repaint();
    _restartIdleTimer();
  }

  /// Whether a render must not reach the glasses while the display sleeps.
  /// State-advance renders (expiry, queue, receipt) stay blank — wake
  /// repaints the settled surface. New attention renders only wake for an
  /// interrupt-space document; a glance or focus arrival waits for the
  /// wearer. Every wake-driven repaint passes.
  bool _blockedWhileSleeping(ArbiterRenderReason reason, HudDocument document) {
    if (!_sleeping) {
      return false;
    }
    switch (reason) {
      case ArbiterRenderReason.expiryFallback:
      case ArbiterRenderReason.queueAdvance:
      case ArbiterRenderReason.receipt:
        return true;
      case ArbiterRenderReason.initial:
      case ArbiterRenderReason.preemption:
      case ArbiterRenderReason.replacement:
        return document.effectiveSpace != HudSpace.interrupt &&
            !(document.wake && document.effectiveSpace == HudSpace.focus);
      case ArbiterRenderReason.selectionMove:
      case ArbiterRenderReason.widgetShown:
      case ArbiterRenderReason.menu:
      case ArbiterRenderReason.repaint:
        return false;
    }
  }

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
  int get queuedCount =>
      _queues.values.fold<int>(0, (sum, queue) => sum + queue.length);

  /// Number of home-screen widgets, across endpoints.
  int get widgetCount => _widgets.length;

  /// The widget the home screen shows now, or null.
  String? get selectedWidgetId => _selectedWidget?.key;

  /// The endpoint the wearer last interacted with, or null.
  String? get lastInteractedEndpoint => _lastInteractedEndpoint;

  /// Unanswered decisions: the one on the glasses and any waiting.
  int get pendingDecisionCount {
    var count = _currentDocument?.hasDecision == true ? 1 : 0;
    for (final queue in _queues.values) {
      count += queue.where((entry) => entry.document.hasDecision).length;
    }
    return count;
  }

  /// The endpoint token that owns each space right now, or null for a free
  /// space. `glance` is owned by the widget on the home screen.
  Map<HudSpace, String?> get spaceOwners {
    final current = _currentDocument;
    String? owner(HudSpace space) {
      if (current == null ||
          current.documentId == seedDocumentId ||
          _receipt?.documentId == current.documentId) {
        return null;
      }
      return current.effectiveSpace == space
          ? hudEndpointOf(current.documentId)
          : null;
    }

    final shown =
        current?.documentId == seedDocumentId ? _selectedWidget : null;
    return <HudSpace, String?>{
      HudSpace.interrupt: owner(HudSpace.interrupt),
      HudSpace.focus: owner(HudSpace.focus),
      HudSpace.glance: shown == null ? null : hudEndpointOf(shown.key),
    };
  }

  /// Widgets owned by [endpoint].
  int widgetCountFor(String endpoint) => _widgets.keys
      .where((id) => hudEndpointOf(id) == endpoint)
      .length;

  /// Wearer actions that are not decisions, for `ui.event`.
  @override
  Stream<ArbiterEvent> get events => _events.stream;

  /// Starts lease management, driver event listening, and the renew/expiry
  /// ticker. Idempotent.
  void start() {
    if (_started || _disposed) {
      return;
    }
    _started = true;
    _driverEvents = driver.events.listen(_onDriverEvent);
    _ticker = Timer.periodic(renewInterval, (_) => _tick());
    _restartIdleTimer();
    unawaited(_ensureLease());
  }

  /// Stops timers and subscriptions and releases the lease. The arbiter can
  /// be restarted with [start].
  void stop() {
    _ticker?.cancel();
    _ticker = null;
    _idleTimer?.cancel();
    _idleTimer = null;
    _sleeping = false;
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
    _menu?.idle?.cancel();
    _menu = null;
    _receipt?.cancel();
    _receipt = null;
    for (final widget in _widgets.values) {
      widget.timer?.cancel();
    }
    _disposed = true;
    await _renders.close();
    await _decisions.close();
    await _events.close();
  }

  // --- Submissions -----------------------------------------------------------

  /// Submits a document for display. Validation happens in the constructor;
  /// this method applies the space rules, dedupe, priority, and queue
  /// policy, then renders (immediately or via the queue).
  ///
  /// Spaces (shell contract §2), strongest first: `interrupt` (decisions
  /// and urgent alerts), `focus`, `glance` (home-screen widgets, never a
  /// page of their own), and the seed underneath. A document of a stronger
  /// space preempts the current one. Within a space, a document replaces
  /// the current one only for the same id, or when it comes from the
  /// endpoint the wearer last interacted with and the current one belongs
  /// to another endpoint (and is not a decision); everything else waits in
  /// its own endpoint's queue.
  @override
  HudSubmitOutcome submit(HudDocument document) {
    if (_disposed) {
      return HudSubmitOutcome.ignored;
    }
    if (!_started) {
      onWarning?.call('submit before start: ${document.documentId}');
      return HudSubmitOutcome.ignored;
    }
    final isSeed = document.documentId == seedDocumentId;
    if (!isSeed && document.space == HudSpace.glance) {
      return _submitWidget(document);
    }
    final isNotice = document.documentId == composeDocumentId;
    if (!isSeed && !isNotice && _inCooldown(document)) {
      onWarning?.call(
        'document inside the dismiss cool-down: ${document.documentId}',
      );
      return HudSubmitOutcome.deferred;
    }

    if (!isSeed) {
      _submittedAt[document.documentId] = _now();
      while (_submittedAt.length > 64) {
        _submittedAt.remove(_submittedAt.keys.first);
      }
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
    if (current.documentId == seedDocumentId) {
      // The seed is the lowest space: anything an agent shows preempts it.
      final reason = isSeed
          ? ArbiterRenderReason.replacement
          : ArbiterRenderReason.preemption;
      _removeQueued(document.documentId);
      unawaited(_render(document, reason));
      return HudSubmitOutcome.rendering;
    }
    if (isSeed) {
      // The seed never displaces an agent surface; it returns by itself.
      return HudSubmitOutcome.deferred;
    }
    if (isNotice) {
      // The phone's notice never covers a decision or an alert. An agent
      // surface it covers returns when the notice ends.
      if (current.documentId != composeDocumentId) {
        if (current.hasDecision ||
            current.effectiveSpace == HudSpace.interrupt) {
          return HudSubmitOutcome.ignored;
        }
        _enqueue(current, front: true);
      }
      unawaited(_render(document, ArbiterRenderReason.preemption));
      return HudSubmitOutcome.rendering;
    }
    if (current.documentId == composeDocumentId) {
      // Any agent surface is newer news than the notice.
      _removeQueued(document.documentId);
      unawaited(_render(document, ArbiterRenderReason.preemption));
      return HudSubmitOutcome.rendering;
    }
    final incoming = _effectivePriority(document);
    final held = _effectivePriority(current);
    if (incoming.index < held.index) {
      // Stronger tier (lower enum index) preempts. The displaced document
      // waits in its own endpoint's queue and returns when this one ends
      // (an alert over a focus surface does not destroy it).
      _removeQueued(document.documentId);
      if (current.documentId != document.documentId &&
          _receipt?.documentId != current.documentId) {
        _enqueue(current, front: true);
      }
      unawaited(_render(document, ArbiterRenderReason.preemption));
      return HudSubmitOutcome.rendering;
    }
    if (document.documentId == current.documentId) {
      // Same document, same or lower priority: replace in place.
      unawaited(_render(document, ArbiterRenderReason.replacement));
      return HudSubmitOutcome.rendering;
    }
    if (incoming == held && _winsTie(document, current)) {
      // The wearer is working with this endpoint: its newest request takes
      // the space. The displaced document keeps its place in its own
      // endpoint's queue and returns when this one ends.
      _removeQueued(document.documentId);
      _enqueue(current, front: true);
      unawaited(_render(document, ArbiterRenderReason.preemption));
      return HudSubmitOutcome.rendering;
    }
    _enqueue(document);
    // Queue overflow may have dropped it straight away.
    final queue = _queues[hudEndpointOf(document.documentId)];
    return queue != null && queue.any((q) => identical(q.document, document))
        ? HudSubmitOutcome.queued
        : HudSubmitOutcome.ignored;
  }

  /// The arbiter priority a document holds inside its space: an interrupt
  /// is at least `p1`, a focus document at most `p2`, so the two spaces
  /// never overlap. `p0` stays above `p1` inside `interrupt`.
  HudPriority _effectivePriority(HudDocument document) {
    if (document.documentId == seedDocumentId) {
      return HudPriority.p3Ambient;
    }
    final priority = document.priority;
    return switch (document.effectiveSpace) {
      HudSpace.interrupt =>
        priority.index <= HudPriority.p1Urgent.index
            ? priority
            : HudPriority.p1Urgent,
      HudSpace.focus || HudSpace.glance =>
        priority.index >= HudPriority.p2Standard.index
            ? priority
            : HudPriority.p2Standard,
    };
  }

  bool _winsTie(HudDocument incoming, HudDocument current) {
    final endpoint = hudEndpointOf(incoming.documentId);
    return _lastInteractedEndpoint != null &&
        endpoint == _lastInteractedEndpoint &&
        hudEndpointOf(current.documentId) != endpoint &&
        !current.hasDecision &&
        _receipt?.documentId != current.documentId;
  }

  bool _inCooldown(HudDocument document) {
    if (document.hasDecision) {
      return false;
    }
    final until = _dismissedUntil[document.documentId];
    if (until == null) {
      return false;
    }
    if (_now().isBefore(until)) {
      return true;
    }
    _dismissedUntil.remove(document.documentId);
    return false;
  }

  /// Forgets the replay keys of every document id that passes [test], so a
  /// document that left the glasses without a wearer answer can be sent
  /// again with the same nonce.
  void _forgetNonceKeys(bool Function(String documentId) test) {
    _recentNonceKeys.removeWhere((key) {
      final cut = key.lastIndexOf('#');
      return test(cut < 0 ? key : key.substring(0, cut));
    });
  }

  void _removeQueued(String documentId) {
    final queue = _queues[hudEndpointOf(documentId)];
    queue?.removeWhere((queued) => queued.document.documentId == documentId);
    if (queue != null && queue.isEmpty) {
      _queues.remove(hudEndpointOf(documentId));
    }
  }

  void _enqueue(HudDocument document, {bool front = false}) {
    final endpoint = hudEndpointOf(document.documentId);
    _removeQueued(document.documentId);
    final queue = _queues.putIfAbsent(endpoint, () => <_QueuedDocument>[]);
    final entry = _QueuedDocument(
      document,
      _submittedAt[document.documentId] ?? _now(),
    );
    final tier = _effectivePriority(document).index;
    // Stable: behind equal or stronger tiers, ahead of weaker ones. A
    // displaced document goes ahead of its equals so it returns first.
    var at = queue.length;
    for (var i = 0; i < queue.length; i++) {
      final other = _effectivePriority(queue[i].document).index;
      if (front ? other >= tier : other > tier) {
        at = i;
        break;
      }
    }
    queue.insert(at, entry);
    while (queue.length > maxQueued) {
      queue.removeLast();
      onWarning?.call('queue overflow: dropped lowest-priority document');
    }
  }

  /// Takes the document that shows next. Each endpoint's queue is FIFO
  /// inside a tier; across endpoints the display picks the strongest tier,
  /// then the endpoint the wearer last interacted with, then the oldest.
  _QueuedDocument? _takeNextQueued(DateTime now) {
    _QueuedDocument? best;
    for (final queue in _queues.values) {
      queue.removeWhere((entry) => _queuedExpired(entry, now));
      if (queue.isEmpty) {
        continue;
      }
      final head = queue.first;
      if (best == null || _betterQueued(head, best)) {
        best = head;
      }
    }
    if (best == null) {
      return null;
    }
    _removeQueued(best.document.documentId);
    return best;
  }

  bool _queuedExpired(_QueuedDocument entry, DateTime now) {
    if (!entry.deadlineResolved) {
      // The compiler folds the document and any decision block TTL into one
      // deadline counted from the original submission.
      entry.deadline = compiler
          .compile(entry.document, now: entry.submittedAt)
          .expiresAt;
      entry.deadlineResolved = true;
    }
    final deadline = entry.deadline;
    return deadline != null && !now.isBefore(deadline);
  }

  bool _betterQueued(_QueuedDocument a, _QueuedDocument b) {
    final tierA = _effectivePriority(a.document).index;
    final tierB = _effectivePriority(b.document).index;
    if (tierA != tierB) {
      return tierA < tierB;
    }
    final lastA =
        hudEndpointOf(a.document.documentId) == _lastInteractedEndpoint;
    final lastB =
        hudEndpointOf(b.document.documentId) == _lastInteractedEndpoint;
    if (lastA != lastB) {
      return lastA;
    }
    return a.submittedAt.isBefore(b.submittedAt);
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
    final widget = _widgets[message.documentId];
    if (widget != null) {
      return _updateWidget(widget, message);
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
      // Under the hold menu the model advances and the close repaints it.
      final driverResult = _menu != null
          ? const GlassOperationResult(status: GlassOperationStatus.applied)
          : await driver.updateText(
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
    final acceptedFigures = <HudFigureUpdate>[];
    for (final update in result.figureUpdates) {
      final driverResult = _menu != null
          ? const GlassOperationResult(status: GlassOperationStatus.applied)
          : await driver.updateFigureValue(
              update.elementId,
              update.value,
              leaseId: _lease?.leaseId,
            );
      if (driverResult.isApplied) {
        acceptedFigures.add(update);
        continue;
      }
      if (driverResult.status != GlassOperationStatus.unsupported) {
        warnings.add(
          HudPatchWarning(
            code: HudPatchWarningCode.driverUpdateRejected,
            message: 'updateFigureValue rejected '
                '(${driverResult.status.name}) for ${update.elementId}: '
                '${driverResult.reason ?? '-'}',
            target: update.elementId,
          ),
        );
        onWarning?.call(
          'updateFigureValue rejected (${driverResult.status.name}) for '
          '${update.elementId}: ${driverResult.reason ?? '-'}',
        );
      }
    }
    if (identical(_currentDocument, current)) {
      // Only advance the model while the patched document still holds the
      // glasses; the driver awaits above may have let another one in.
      _currentDocument = result.document;
    }
    for (final warning in result.warnings) {
      onWarning?.call(warning.message);
    }
    return HudUpdateOutcome(
      applied: true,
      textUpdates: accepted,
      figureUpdates: acceptedFigures,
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
    if (_widgets.containsKey(documentId)) {
      _removeWidget(documentId);
      return;
    }
    if (_currentDocument?.documentId != documentId) {
      // A queued document is cleared silently; only an unknown id warns.
      final queue = _queues[hudEndpointOf(documentId)];
      if (queue != null &&
          queue.any((queued) => queued.document.documentId == documentId)) {
        _removeQueued(documentId);
        return;
      }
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
    for (final queue in _queues.values) {
      queue.removeWhere((queued) => test(queued.document.documentId));
    }
    _queues.removeWhere((_, queue) => queue.isEmpty);
    _dismissedUntil.removeWhere((id, _) => test(id));
    _forgetNonceKeys(test);
    for (final id in _widgets.keys.where(test).toList()) {
      _removeWidget(id, refresh: false);
    }
    final current = _currentDocument;
    if (current != null && test(current.documentId)) {
      dismiss(current.documentId);
    } else if (_currentDocument?.documentId == seedDocumentId) {
      refreshHome();
    }
  }

  /// Removes every non-decision document (queued, widget, or current) that
  /// passes [shouldRemove], and returns the removed documents.
  ///
  /// This is the agent-clear path, not a wearer dismiss: no cool-down starts
  /// and no `ui.event dismiss` is emitted. The bridge router uses it when the
  /// wearer's preferences stop an endpoint's documents from showing (a mute,
  /// a hidden space, quiet hours). A decision is never removed.
  List<HudDocument> removeDocumentsWhere(
    bool Function(HudDocument document) shouldRemove,
  ) {
    if (_disposed) {
      return const <HudDocument>[];
    }
    bool removable(HudDocument document) =>
        document.documentId != seedDocumentId &&
        !document.hasDecision &&
        // The receipt is the answer to a decision, which a preference never
        // removes; it ends on its own once delivery settles.
        _receipt?.documentId != document.documentId &&
        shouldRemove(document);
    final removed = <HudDocument>[];
    // Queued first, so dismissing the current document cannot promote a
    // queued document that is about to go as well.
    for (final queue in _queues.values) {
      for (final queued in queue.where((q) => removable(q.document))) {
        removed.add(queued.document);
        _forgetNonceKeys((id) => id == queued.document.documentId);
      }
      queue.removeWhere((queued) => removable(queued.document));
    }
    _queues.removeWhere((_, queue) => queue.isEmpty);
    for (final entry in _widgets.entries.toList()) {
      if (removable(entry.value.document)) {
        removed.add(entry.value.document);
        _removeWidget(entry.key, refresh: false);
      }
    }
    final current = _currentDocument;
    if (current != null && removable(current)) {
      removed.add(current);
      dismiss(current.documentId);
    } else if (current?.documentId == seedDocumentId) {
      refreshHome();
    }
    return removed;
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
    for (final queue in _queues.values) {
      queue.removeWhere((queued) => _queuedExpired(queued, now));
    }
    _queues.removeWhere((_, queue) => queue.isEmpty);
    _dismissedUntil.removeWhere((_, until) => !now.isBefore(until));
    _expireWidgets(now);
  }

  void _advanceAfterExpiry(DateTime now) {
    final next = _takeNextQueued(now);
    if (next != null) {
      unawaited(_render(next.document, ArbiterRenderReason.queueAdvance));
      return;
    }
    final fallback = _homeDocument() ?? fallbackDocument;
    if (fallback != null) {
      unawaited(_render(fallback, ArbiterRenderReason.expiryFallback));
      return;
    }
    unawaited(
      driver.clearPage(leaseId: _lease?.leaseId).then((result) {
        if (!result.isApplied &&
            result.status != GlassOperationStatus.unsupported) {
          onWarning?.call('clear after expiry rejected: ${result.status}');
        }
      }),
    );
  }

  // --- Rendering ----------------------------------------------------------------

  Future<void> _render(
    HudDocument document,
    ArbiterRenderReason reason,
  ) async {
    if (reason != ArbiterRenderReason.selectionMove &&
        reason != ArbiterRenderReason.repaint) {
      // A document change ends the previous decision's focus session: the
      // hold-to-focus claim and the degraded swipe streak do not carry over
      // (design system §6 v3.1).
      _armedDecisionId = null;
      _consecutiveFocusSwipes = 0;
    }
    if (reason != ArbiterRenderReason.receipt &&
        reason != ArbiterRenderReason.selectionMove &&
        reason != ArbiterRenderReason.repaint &&
        _receipt?.documentId == document.documentId) {
      // A real document reuses the answered id: the old receipt's timers
      // must never repaint or dismiss it.
      _receipt?.cancel();
      _receipt = null;
    }
    var layout = compiler.compile(
      document,
      // Count lifetimes from the original submission, so a document that
      // waited or was displaced never gets a fresh countdown.
      now: _submittedAt[document.documentId] ?? _now(),
    );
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
    final previousDocumentId = _currentDocument?.documentId;
    _currentDocument = document;
    _currentLayout = layout;
    _visiblePageIndex = 0;
    if (document.documentId != previousDocumentId &&
        (reason == ArbiterRenderReason.initial ||
            reason == ArbiterRenderReason.preemption ||
            reason == ArbiterRenderReason.replacement ||
            reason == ArbiterRenderReason.queueAdvance ||
            reason == ArbiterRenderReason.expiryFallback)) {
      // The displayed document changed: re-evaluate the idle window (a
      // decision widens it, its answer or expiry narrows it again). The
      // seed's own minute tick re-renders the same id and never resets the
      // timer, so the clock cannot hold the display awake forever.
      _restartIdleTimer();
    }
    if (_menu != null) {
      if (document.hasDecision ||
          document.effectiveSpace == HudSpace.interrupt) {
        // A decision or an alert closes the menu and takes the glasses.
        _closeMenu(restore: false);
      } else {
        // Shown when the menu closes.
        return;
      }
    }
    if (_blockedWhileSleeping(reason, document)) {
      // The display sleeps: the state above advanced (current document,
      // layout, menu policy), but nothing reaches the glasses. A wake
      // repaints the settled surface; the bridge never hears a receipt for
      // a page the wearer cannot see.
      return;
    }
    if (_sleeping) {
      // An interrupt-space render passed the sleep gate: the display is on
      // again. Clear the sleep state and restart the idle window for the
      // new surface, or the glasses would stay lit forever.
      _sleeping = false;
      onSleepChanged?.call(false);
      _restartIdleTimer();
    }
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
    if (identical(_currentDocument, document) && _menu == null) {
      _displayStale = !result.isApplied;
    }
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
    if (document.documentId == seedDocumentId) {
      _announceWidget();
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
    // Any gesture is wearer attention, consumed or not: it resets the idle
    // window and wakes the display.
    noteActivity();
    if (_displayStale) {
      // The glasses may be blank or showing something else: draw what the
      // wearer is acting on first, and drop this gesture.
      onWarning?.call('gesture ignored: display stale, repainting');
      repaint();
      return;
    }
    if (_menu != null) {
      _handleMenuGesture(event);
      return;
    }
    if (event.kind == GestureKind.longPress) {
      if (!(_currentDocument?.hasDecision ?? false)) {
        _openMenu();
        return;
      }
      // Hold never opens the menu over a decision. A hold-capable profile
      // keeps hold-to-focus there; elsewhere a stray hold only breaks the
      // two-swipe arming streak, like an ignored tap.
      if (!compiler.profile.capabilities.holdGestures) {
        _consecutiveFocusSwipes = 0;
        return;
      }
    }
    if (_handleHomeGesture(event)) {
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
    _noteInteraction();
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
        _wearerDismiss();
      case LayoutAction.nextPage:
        _consecutiveFocusSwipes = 0;
        final pagedDocument = _currentDocument?.documentId;
        unawaited(
          driver
              .showPage(
                _visiblePageIndex + 1,
                leaseId: _lease?.leaseId,
              )
              .then((result) {
                if (result.isApplied) {
                  _visiblePageIndex += 1;
                  _emitEvent(pagedDocument, 'page');
                }
              }),
        );
      case LayoutAction.previousPage:
        _consecutiveFocusSwipes = 0;
        final pagedDocument = _currentDocument?.documentId;
        unawaited(
          driver
              .showPage(
                _visiblePageIndex - 1,
                leaseId: _lease?.leaseId,
              )
              .then((result) {
                if (result.isApplied && _visiblePageIndex > 0) {
                  _visiblePageIndex -= 1;
                  _emitEvent(pagedDocument, 'page');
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
      case HudChoiceBlock(:final options, :final multiple, :final doneOptionId):
        itemIds = <String>[
          for (final option in options) option.optionId.value,
          // A multi-select choice ends with its `Done` row.
          if (multiple) doneOptionId,
        ];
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

  /// A list row with a url is a link (contract revision 11): hand the
  /// address to the phone, which posts a notification that opens it. The
  /// warning log names neither the url nor the row text.
  void _openLinkOnPhone(String listElementId, String itemId) {
    final document = _currentDocument;
    final open = onOpenOnPhone;
    if (document == null || open == null) {
      return;
    }
    final block = _findBlock(document.blocks, listElementId);
    if (block is! HudListBlock) {
      return;
    }
    for (final item in block.items) {
      if (item.itemId.value == itemId && item.url != null) {
        open(item.url!, item.text);
        return;
      }
    }
  }

  void _selectFocused(PageLayout layout, GestureResolution resolution) {
    final interactive = _findInteractive(layout);
    if (interactive == null) {
      return;
    }
    final choiceId = interactive.focusItemId;
    final decisionId = interactive.decisionId;
    if (choiceId == null || decisionId == null) {
      // A list row has no decision: tell the owning endpoint the wearer
      // opened it (`ui.event`, contract revision 8) and let the agent
      // decide what that means.
      if (choiceId != null) {
        _openLinkOnPhone(interactive.elementId, choiceId);
        _emitEvent(_currentDocument?.documentId, 'open', elementId: choiceId);
      }
      return;
    }
    var confirmed = false;
    final document = _currentDocument;
    if (document != null) {
      final block = _findBlock(document.blocks, interactive.elementId);
      if (block is HudChoiceBlock && block.multiple) {
        _selectMultiple(document, block, layout, choiceId, decisionId);
        return;
      }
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

  /// Tap on a multi-select choice (Phase D8): a tap on an option toggles
  /// it, a tap on the final `Done` row submits the checked set. Toggling
  /// re-renders as a selection move, so it reaches the glasses as the same
  /// cursor-only update a focus move is. A check past `maxSelected` and a
  /// `Done` below `minSelected` are ignored.
  void _selectMultiple(
    HudDocument document,
    HudChoiceBlock block,
    PageLayout layout,
    String focusId,
    String decisionId,
  ) {
    _consecutiveFocusSwipes = 0;
    if (focusId != block.doneOptionId) {
      final toggled = document.withToggledOption(
        block.elementId.value,
        HudElementId.parse(focusId),
      );
      if (toggled == null) {
        onWarning?.call('multi-select check refused (maximum reached): '
            '$decisionId');
        return;
      }
      unawaited(_render(toggled, ArbiterRenderReason.selectionMove));
      return;
    }
    final checked = block.checkedOptionIds.length;
    if (checked < block.minSelected) {
      onWarning?.call(
        'multi-select Done ignored ($checked of ${block.minSelected} '
        'required): $decisionId',
      );
      return;
    }
    if (_decisions.isClosed) {
      return;
    }
    _armedDecisionId = null;
    _decisions.add(
      ArbiterDecision(
        decisionId: decisionId,
        choiceId: '',
        confirmed: false,
        decidedAt: _now(),
        targetElementId: block.elementId.value,
        nonce: block.nonce,
        documentId: document.documentId,
        choiceIds: <String>[for (final id in block.checkedOptionIds) id.value],
      ),
    );
    _showReceipt(
      document: document,
      decisionId: decisionId,
      label: checked == 0 ? 'None selected' : '$checked selected',
      deadline: layout.expiresAt ?? _now().add(const Duration(minutes: 2)),
    );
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
    if (_receipt != null &&
        _receipt!.documentId == _currentDocument?.documentId) {
      _receipt!.cancel();
      _receipt = null;
    }
    _armedDecisionId = null;
    _consecutiveFocusSwipes = 0;
    _currentDocument = null;
    _currentLayout = null;
    _advanceAfterExpiry(_now());
  }

  /// The wearer dismissed the current document (double-tap). Unless it is a
  /// decision, its id cannot reclaim the display for the cool-down, and the
  /// owning endpoint hears `ui.event dismiss`.
  /// Draws the current surface again (the hold menu when it is open): the
  /// lenses reconnected, or a render was rejected. State is unchanged; a
  /// decision keeps its countdown and an answer receipt stays a receipt.
  void repaint() {
    if (_disposed || !_started) {
      return;
    }
    if (_menu != null) {
      unawaited(_renderMenu());
      return;
    }
    final current = _currentDocument;
    if (current == null || current.documentId == seedDocumentId) {
      // The home screen is rebuilt whole: its status may have changed while
      // the glasses were away, and in-place updates need a page to patch.
      final home = _homeDocument();
      if (home != null) {
        unawaited(_render(home, ArbiterRenderReason.repaint));
      }
      return;
    }
    unawaited(_render(current, ArbiterRenderReason.repaint));
  }

  // --- Hold menu (contract revision 12, D7) ------------------------------------

  /// Hold opens the menu (on `hold_start`). Nothing happens during a
  /// decision or its receipt, or when the menu would hold only Home on the
  /// home screen.
  void _openMenu() {
    final current = _currentDocument;
    if (!_started ||
        current == null ||
        current.hasDecision ||
        _receipt?.documentId == current.documentId) {
      return;
    }
    final onHome = current.documentId == seedDocumentId;
    final context = onHome ? _selectedWidget?.value.document : current;
    final entries = <_MenuEntry>[
      if (context != null)
        for (var i = 0; i < context.menuItems.length; i++)
          _MenuEntry(
            'item$i',
            context.menuItems[i].label,
            _MenuEntryKind.agent,
            item: context.menuItems[i],
          ),
      for (final (i, action) in (shellActions?.call() ?? const []).indexed)
        _MenuEntry(
          'shell$i',
          action.label,
          _MenuEntryKind.shell,
          action: action,
        ),
      if (!onHome) const _MenuEntry('home', 'Home', _MenuEntryKind.home),
    ];
    if (entries.isEmpty) {
      return;
    }
    _consecutiveFocusSwipes = 0;
    _menu = _HoldMenu(
      contextDocumentId: context?.documentId,
      entries: entries,
      openedAt: _now(),
    );
    _touchMenu();
    unawaited(_renderMenu());
  }

  void _touchMenu() {
    final menu = _menu;
    if (menu == null) {
      return;
    }
    menu.idle?.cancel();
    menu.idle = Timer(hudMenuIdleTimeout, () {
      if (identical(_menu, menu)) {
        _closeMenu();
      }
    });
  }

  void _handleMenuGesture(InputEvent event) {
    final menu = _menu!;
    _touchMenu();
    switch (event.kind) {
      case GestureKind.swipeUp:
      case GestureKind.swipeDown:
        final step = event.kind == GestureKind.swipeDown ? 1 : -1;
        final next = (menu.focus + step).clamp(0, menu.entries.length - 1);
        if (next != menu.focus) {
          menu.focus = next;
          unawaited(_renderMenu());
        }
      case GestureKind.singleTap:
        if (_now().difference(menu.openedAt) < hudMenuTapGuard) {
          return;
        }
        _selectMenuEntry(menu, menu.entries[menu.focus]);
      case GestureKind.doubleTap:
      case GestureKind.longPress:
        _closeMenu();
      default:
        break;
    }
  }

  void _selectMenuEntry(_HoldMenu menu, _MenuEntry entry) {
    switch (entry.kind) {
      case _MenuEntryKind.home:
        _closeMenu(restore: false);
        _wearerDismiss();
      case _MenuEntryKind.cancel:
        _closeMenu();
      case _MenuEntryKind.shell:
        _closeMenu();
        entry.action!.run();
      case _MenuEntryKind.agent:
        final item = entry.item!;
        if (item.risk == HudMenuRisk.med) {
          menu.entries = <_MenuEntry>[
            const _MenuEntry('cancel', 'Cancel', _MenuEntryKind.cancel),
            _MenuEntry(
              'confirm',
              'Confirm ${item.label}',
              _MenuEntryKind.confirm,
              item: item,
            ),
          ];
          menu.focus = 0;
          unawaited(_renderMenu());
          return;
        }
        _sendMenuItem(menu, item);
      case _MenuEntryKind.confirm:
        _sendMenuItem(menu, entry.item!);
    }
  }

  /// Reports the item to the surface's owner only, and only while that
  /// surface is still up (the agent may have replaced it meanwhile).
  void _sendMenuItem(_HoldMenu menu, HudMenuItem item) {
    final contextId = menu.contextDocumentId;
    _closeMenu();
    final stillUp = contextId != null &&
        (_currentDocument?.documentId == contextId ||
            _widgets.containsKey(contextId));
    if (stillUp) {
      _lastInteractedEndpoint = hudEndpointOf(contextId);
      _emitEvent(contextId, 'menu', elementId: item.itemId.value);
    }
  }

  void _closeMenu({bool restore = true}) {
    final menu = _menu;
    if (menu == null) {
      return;
    }
    menu.idle?.cancel();
    _menu = null;
    final current = _currentDocument;
    if (restore && current != null) {
      unawaited(_render(current, ArbiterRenderReason.replacement));
    }
  }

  Future<void> _renderMenu() async {
    final menu = _menu;
    if (menu == null) {
      return;
    }
    final document = HudDocument(
      documentId: hudMenuDocumentId,
      title: menu.entries.first.kind == _MenuEntryKind.cancel
          ? 'Confirm'
          : 'Menu',
      blocks: <HudBlock>[
        HudListBlock(
          elementId: HudElementId.parse('menu'),
          items: <HudListItem>[
            for (final entry in menu.entries)
              HudListItem(
                itemId: HudElementId.parse(entry.id),
                text: entry.label,
              ),
          ],
          selectedItemId: HudElementId.parse(menu.entries[menu.focus].id),
        ),
      ],
    );
    final layout = compiler.compile(document, now: _now());
    final result = await driver.renderPage(layout, leaseId: _lease?.leaseId);
    if (!identical(_menu, menu)) {
      return;
    }
    _displayStale = !result.isApplied;
    if (!result.isApplied) {
      onWarning?.call('hold menu render rejected (${result.status})');
    }
    if (!_renders.isClosed) {
      _renders.add(
        ArbiterRender(
          layout: layout,
          reason: ArbiterRenderReason.menu,
          document: document,
        ),
      );
    }
  }

  void _wearerDismiss() {
    final document = _currentDocument;
    if (document != null &&
        document.documentId != seedDocumentId &&
        !document.hasDecision &&
        _receipt?.documentId != document.documentId) {
      _dismissedUntil[document.documentId] = _now().add(
        const Duration(milliseconds: HudTokens.dismissCooldownMs),
      );
      while (_dismissedUntil.length > 64) {
        _dismissedUntil.remove(_dismissedUntil.keys.first);
      }
      _emitEvent(document.documentId, 'dismiss');
    }
    _dismiss();
  }

  void _noteInteraction() {
    final document = _currentDocument;
    if (document == null ||
        document.documentId == seedDocumentId ||
        _receipt?.documentId == document.documentId) {
      return;
    }
    _lastInteractedEndpoint = hudEndpointOf(document.documentId);
  }

  void _emitEvent(String? documentId, String kind, {String? elementId}) {
    if (documentId == null || _events.isClosed) {
      return;
    }
    _events.add(
      ArbiterEvent(documentId: documentId, kind: kind, elementId: elementId),
    );
  }

  // --- Home screen and widgets -----------------------------------------------
  //
  // The seed is the arbiter's home. It shows one widget at a time beneath
  // its chrome; the wearer swipes between widgets; nothing rotates by
  // itself (owner, 2026-12-20). Widgets show only here.

  MapEntry<String, _Widget>? get _selectedWidget {
    if (_widgets.isEmpty) {
      return null;
    }
    final id = _selectedWidgetId;
    final selected = id == null ? null : _widgets[id];
    if (id != null && selected != null) {
      return MapEntry<String, _Widget>(id, selected);
    }
    final first = _widgets.entries.first;
    _selectedWidgetId = first.key;
    return first;
  }

  bool _widgetVisible(String id) =>
      _currentDocument?.documentId == seedDocumentId &&
      _selectedWidget?.key == id;

  HudDocument? _homeDocument() {
    final builder = homeBuilder;
    if (builder == null) {
      return null;
    }
    final shown = _selectedWidget;
    final pending = pendingDecisionCount;
    if (shown != null) {
      try {
        return builder(
          SeedWidgetView(
            document: shown.value.document,
            position: _widgets.keys.toList().indexOf(shown.key) + 1,
            total: _widgets.length,
          ),
          pending,
        );
      } on HudValidationException catch (error) {
        onWarning?.call(
          'widget does not fit the home screen: ${error.message}',
        );
      }
    }
    return builder(null, pending);
  }

  /// Rebuilds the home screen from the current state. A clock tick, a link
  /// or capture change, or a refresh of the visible widget arrives here:
  /// when only text changed it reaches the glasses as in-place updates, and
  /// the page is rebuilt only when the structure changed. Does nothing
  /// while an agent surface holds the glasses.
  void refreshHome() {
    if (_disposed || !_started) {
      return;
    }
    final next = _homeDocument();
    if (next == null) {
      return;
    }
    final current = _currentDocument;
    if (current == null) {
      unawaited(_render(next, ArbiterRenderReason.initial));
      return;
    }
    if (current.documentId != seedDocumentId) {
      return;
    }
    final updates = _textDiff(current.blocks, next.blocks);
    // A pixel home screen draws the widget in its own panel, which a text
    // patch cannot reach; the sink still sends only what changed.
    if (updates == null ||
        (compiler.profile.capabilities.rasterSeed &&
            updates.any(
              (u) => !u.elementId.startsWith(seedElementPrefix),
            ))) {
      unawaited(_render(next, ArbiterRenderReason.replacement));
      return;
    }
    unawaited(_applyHomeUpdates(next, updates));
  }

  Future<void> _applyHomeUpdates(
    HudDocument next,
    List<HudTextUpdate> updates,
  ) async {
    _currentDocument = next;
    if (_menu != null) {
      // Repainted when the hold menu closes.
      return;
    }
    for (final update in updates) {
      final result = await driver.updateText(
        update.elementId,
        update.text,
        leaseId: _lease?.leaseId,
      );
      if (_disposed || !identical(_currentDocument, next)) {
        return;
      }
      if (!result.isApplied) {
        // The text no longer fits its element (or the driver cannot patch
        // in place): rebuild once instead of leaving stale text up.
        await _render(next, ArbiterRenderReason.replacement);
        return;
      }
    }
    _announceWidget();
  }

  /// The text changes that turn [from] into [to] when nothing else differs,
  /// or null when the structure changed and the page must be rebuilt.
  static List<HudTextUpdate>? _textDiff(
    List<HudBlock> from,
    List<HudBlock> to,
  ) {
    if (from.length != to.length) {
      return null;
    }
    final updates = <HudTextUpdate>[];
    for (var i = 0; i < from.length; i++) {
      final a = from[i];
      final b = to[i];
      if (identical(a, b)) {
        continue;
      }
      if (a is HudTextBlock && b is HudTextBlock) {
        if (a.elementId.value != b.elementId.value ||
            a.style != b.style ||
            a.emphasis != b.emphasis) {
          return null;
        }
        if (a.text != b.text) {
          updates.add(
            HudTextUpdate(elementId: a.elementId.value, text: b.text),
          );
        }
        continue;
      }
      if (a is HudFooterBlock && b is HudFooterBlock) {
        // Footer text cannot be patched in place: equal footers are no
        // change, anything else rebuilds.
        if (a.elementId.value == b.elementId.value &&
            a.source == b.source &&
            a.freshness == b.freshness &&
            a.hints.length == b.hints.length) {
          continue;
        }
        return null;
      }
      final aKids = _childrenOf(a);
      final bKids = _childrenOf(b);
      if (aKids != null &&
          bKids != null &&
          a.runtimeType == b.runtimeType &&
          a.elementId.value == b.elementId.value) {
        final nested = _textDiff(aKids, bKids);
        if (nested == null) {
          return null;
        }
        updates.addAll(nested);
        continue;
      }
      return null;
    }
    return updates;
  }

  static List<HudBlock>? _childrenOf(HudBlock block) => switch (block) {
    HudStackBlock() => block.children,
    HudRowBlock() => block.children,
    HudTilesBlock() => block.children,
    HudCardBlock() => block.children,
    _ => null,
  };

  /// Tells the selected widget's owner it reached the glasses, once per
  /// content. The session turns it into `ui.rendered`.
  void _announceWidget() {
    final shown = _selectedWidget;
    final layout = _currentLayout;
    if (shown == null ||
        shown.value.announced ||
        layout == null ||
        _currentDocument?.documentId != seedDocumentId ||
        _renders.isClosed) {
      return;
    }
    shown.value.announced = true;
    _renders.add(
      ArbiterRender(
        layout: layout,
        reason: ArbiterRenderReason.widgetShown,
        document: shown.value.document,
      ),
    );
  }

  static const Duration _widgetRefreshMin = Duration(
    milliseconds: HudTokens.widgetRefreshMinMs,
  );

  HudSubmitOutcome _submitWidget(HudDocument document) {
    final id = document.documentId;
    final reason = _widgetRejection(document);
    if (reason != null) {
      onWarning?.call('widget rejected ($reason): $id');
      return HudSubmitOutcome.rejected;
    }
    final now = _now();
    final existing = _widgets[id];
    if (existing == null) {
      final endpoint = hudEndpointOf(id);
      if (widgetCountFor(endpoint) >= HudTokens.widgetsPerEndpointMax ||
          _widgets.length >= HudTokens.widgetsTotalMax) {
        onWarning?.call('widget rejected (limit): $id');
        return HudSubmitOutcome.rejected;
      }
      final widget = _Widget(document, now);
      widget.expiresAt = _widgetExpiry(document, now);
      _widgets[id] = widget;
      if (_selectedWidgetId == null || _widgets.length == 1) {
        _selectedWidgetId = id;
      }
      if (_currentDocument?.documentId == seedDocumentId) {
        refreshHome();
      }
      return _widgetVisible(id)
          ? HudSubmitOutcome.rendering
          : HudSubmitOutcome.deferred;
    }
    if (now.difference(existing.lastApplied) < _widgetRefreshMin) {
      // Faster than the refresh limit: keep only the latest and apply it
      // when the limit allows.
      existing.pending = document;
      _scheduleWidgetFlush(id, existing);
      return HudSubmitOutcome.deferred;
    }
    _applyWidget(id, existing, document, now);
    return _widgetVisible(id)
        ? HudSubmitOutcome.rendering
        : HudSubmitOutcome.deferred;
  }

  /// Why a glance document cannot be a widget, or null when it can.
  String? _widgetRejection(HudDocument document) {
    final ids = <String>[];
    var blocks = 0;
    void visit(List<HudBlock> list) {
      for (final block in list) {
        blocks += 1;
        ids.add(block.elementId.value);
        final children = _childrenOf(block);
        if (children != null) {
          visit(children);
        }
      }
    }

    visit(document.blocks);
    if (blocks > HudTokens.widgetMaxBlocks) {
      return 'too-many-blocks';
    }
    if (ids.any((id) => id.startsWith(seedElementPrefix))) {
      return 'reserved-id';
    }
    final builder = homeBuilder;
    if (builder != null) {
      try {
        final home = builder(
          SeedWidgetView(document: document, position: 2, total: 2),
          0,
        );
        // A widget must fit the home screen on one page: swipes move
        // between widgets there, so a page turn would have no gesture.
        if (compiler.compile(home, now: _now()).pageCount > 1) {
          return 'too-tall';
        }
      } on HudValidationException {
        return 'too-large';
      }
    }
    return null;
  }

  DateTime? _widgetExpiry(HudDocument document, DateTime now) =>
      document.ttl == null ? null : now.add(document.ttl!);

  void _applyWidget(
    String id,
    _Widget widget,
    HudDocument document,
    DateTime now,
  ) {
    widget.timer?.cancel();
    widget.timer = null;
    widget.document = document;
    widget.pending = null;
    widget.lastApplied = now;
    widget.announced = false;
    widget.expiresAt = _widgetExpiry(document, now);
    if (_widgetVisible(id)) {
      refreshHome();
    }
  }

  void _scheduleWidgetFlush(String id, _Widget widget) {
    widget.timer?.cancel();
    final wait = widget.lastApplied.add(_widgetRefreshMin).difference(_now());
    widget.timer = Timer(wait.isNegative ? Duration.zero : wait, () {
      widget.timer = null;
      flushWidgets(_now());
    });
  }

  /// Applies every coalesced widget refresh whose refresh limit has passed
  /// at [now]. Called by each widget's timer; public for deterministic
  /// tests.
  void flushWidgets(DateTime now) {
    if (_disposed) {
      return;
    }
    for (final entry in _widgets.entries.toList()) {
      final widget = entry.value;
      final pending = widget.pending;
      if (pending != null &&
          now.difference(widget.lastApplied) >= _widgetRefreshMin) {
        _applyWidget(entry.key, widget, pending, now);
      }
    }
  }

  HudUpdateOutcome _updateWidget(_Widget widget, UiUpdateMessage message) {
    final id = message.documentId;
    final result = applyHudPatches(
      document: widget.pending ?? widget.document,
      patches: message.patches,
      revision: message.revision,
    );
    for (final warning in result.warnings) {
      onWarning?.call(warning.message);
    }
    final now = _now();
    if (now.difference(widget.lastApplied) < _widgetRefreshMin) {
      widget.pending = result.document;
      _scheduleWidgetFlush(id, widget);
      return HudUpdateOutcome(
        applied: true,
        textUpdates: const <HudTextUpdate>[],
        warnings: result.warnings,
        deferred: true,
      );
    }
    _applyWidget(id, widget, result.document, now);
    return HudUpdateOutcome(
      applied: true,
      textUpdates: result.textUpdates,
      warnings: result.warnings,
    );
  }

  void _removeWidget(String id, {bool refresh = true}) {
    final widget = _widgets.remove(id);
    widget?.timer?.cancel();
    if (_selectedWidgetId == id) {
      _selectedWidgetId = null;
    }
    if (refresh && _currentDocument?.documentId == seedDocumentId) {
      refreshHome();
    }
  }

  void _expireWidgets(DateTime now) {
    final expired = <String>[
      for (final entry in _widgets.entries)
        if (entry.value.expiresAt != null &&
            !now.isBefore(entry.value.expiresAt!))
          entry.key,
    ];
    for (final id in expired) {
      _removeWidget(id);
    }
  }

  /// Home-screen gestures (shell contract §2, owner 2026-12-20): swipe
  /// moves between widgets, tap opens the shown widget on its owner's
  /// side, and double-tap keeps its grammar (it is already home). Returns
  /// true when the gesture was consumed.
  bool _handleHomeGesture(InputEvent event) {
    if (_currentDocument?.documentId != seedDocumentId) {
      return false;
    }
    switch (event.kind) {
      case GestureKind.swipeUp:
      case GestureKind.swipeDown:
        final ids = _widgets.keys.toList();
        if (ids.length > 1) {
          final index = ids.indexOf(_selectedWidget!.key);
          final step = event.kind == GestureKind.swipeDown ? 1 : -1;
          final next = ids[(index + step) % ids.length];
          _selectedWidgetId = next;
          _lastInteractedEndpoint = hudEndpointOf(next);
          _emitEvent(next, 'widget_focus');
          refreshHome();
        }
        return true;
      case GestureKind.doubleTap:
        // Already home: a rebuild here would only clear the images.
        return true;
      case GestureKind.singleTap:
        final shown = _selectedWidget;
        if (shown == null) {
          return false;
        }
        _lastInteractedEndpoint = hudEndpointOf(shown.key);
        _emitEvent(shown.key, 'open');
        return true;
      default:
        return false;
    }
  }

  /// Every endpoint is down: a decision on the glasses or waiting can no
  /// longer be answered, so it is shown as expired instead of silently
  /// staying up (shell contract §1).
  void expirePendingDecisions() {
    if (_disposed) {
      return;
    }
    for (final queue in _queues.values) {
      queue.removeWhere((queued) => queued.document.hasDecision);
    }
    _queues.removeWhere((_, queue) => queue.isEmpty);
    final current = _currentDocument;
    if (current == null || !current.hasDecision) {
      return;
    }
    _receipt?.cancel();
    final receipt = _DecisionReceipt(
      documentId: current.documentId,
      decisionId: 'expired',
      label: 'Decision',
      priority: current.priority,
    )..settled = true;
    _receipt = receipt;
    unawaited(
      _render(receipt.document('expired'), ArbiterRenderReason.receipt),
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
