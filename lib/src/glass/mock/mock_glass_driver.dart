/// In-memory glass driver for tests, golden previews, and hardware-free
/// development.
///
/// Implements the full [GlassDriver] contract: lease enforcement, page
/// rendering, in-place updates, gesture injection with binding-based target
/// attribution, and a recorded operation log. Rendered layouts are kept in
/// [currentLayout] so the preview renderer can snapshot them to PNG.
library;

import 'dart:async';

import '../glass_capabilities.dart';
import '../glass_driver.dart';
import '../glass_gesture.dart';
import '../page_layout.dart';

/// One recorded driver operation.
final class MockDriverOperation {
  const MockDriverOperation({
    required this.kind,
    required this.timestamp,
    this.detail,
  });

  final MockDriverOperationKind kind;
  final DateTime timestamp;
  final String? detail;

  @override
  String toString() => 'MockDriverOperation($kind${detail == null ? '' : ', $detail'})';
}

enum MockDriverOperationKind {
  connect,
  disconnect,
  acquireLease,
  renewLease,
  releaseLease,
  renderPage,
  showPage,
  updateText,
  updateFigureValue,
  updateImage,
  clearPage,
  keepAlive,
  gesture,
}

/// An in-memory [GlassDriver].
///
/// Lease semantics mirror a real driver with [GlassCapabilities.leaseEnforcement]:
/// render/update operations presented without a currently-held lease id are
/// rejected. Pass [enforceLeases] false to exercise unleased flows.
final class MockGlassDriver with GlassDriverDefaults implements GlassDriver {
  MockGlassDriver({
    this.profile = previewTestProfile,
    this.enforceLeases = true,
    DateTime Function()? clock,
  }) : _clock = clock ?? DateTime.now;

  @override
  final GlassDeviceProfile profile;

  final bool enforceLeases;
  final DateTime Function() _clock;

  final StreamController<GlassEvent> _events =
      StreamController<GlassEvent>.broadcast();
  final List<MockDriverOperation> _operations = <MockDriverOperation>[];

  GlassConnectionState _state = GlassConnectionState.disconnected;
  GlassLease? _lease;
  int _leaseCounter = 0;
  PageLayout? _currentLayout;
  int _visiblePageIndex = 0;

  @override
  String get driverId => profile.deviceId;

  @override
  GlassConnectionState get state => _state;

  @override
  Stream<GlassEvent> get events => _events.stream;

  /// The layout most recently rendered, for preview snapshots.
  PageLayout? get currentLayout => _currentLayout;

  /// The page currently visible within [currentLayout].
  int get visiblePageIndex => _visiblePageIndex;

  /// Immutable view of every operation the driver received.
  List<MockDriverOperation> get operations =>
      List.unmodifiable(_operations);

  MockDriverOperation? lastOperationOfType(MockDriverOperationKind kind) {
    for (final operation in _operations.reversed) {
      if (operation.kind == kind) {
        return operation;
      }
    }
    return null;
  }

  void _record(
    MockDriverOperationKind kind, {
    String? detail,
  }) {
    _operations.add(
      MockDriverOperation(kind: kind, timestamp: _clock(), detail: detail),
    );
  }

  void _emit(GlassEvent event) {
    if (!_events.isClosed) {
      _events.add(event);
    }
  }

  // --- Lifecycle -----------------------------------------------------------

  @override
  Future<void> connect(GlassTarget target) async {
    _record(MockDriverOperationKind.connect, detail: target.driverId);
    _state = GlassConnectionState.connecting;
    _emit(
      const GlassConnectionEvent(
        state: GlassConnectionState.connecting,
      ),
    );
    await Future<void>.value();
    _state = GlassConnectionState.connected;
    _emit(
      const GlassConnectionEvent(
        state: GlassConnectionState.connected,
      ),
    );
  }

  @override
  Future<void> disconnect() async {
    _record(MockDriverOperationKind.disconnect);
    _state = GlassConnectionState.disconnected;
    _currentLayout = null;
    _emit(
      const GlassConnectionEvent(
        state: GlassConnectionState.disconnected,
      ),
    );
  }

  @override
  Future<void> dispose() async {
    await _events.close();
  }

  // --- Lease ---------------------------------------------------------------

  @override
  Future<GlassLeaseResult> acquireLease({
    required String holderId,
    required Duration duration,
  }) {
    _record(
      MockDriverOperationKind.acquireLease,
      detail: 'holder=$holderId',
    );
    final existing = _lease;
    final now = _clock();
    if (existing != null && !existing.isExpired(now)) {
      if (existing.holderId == holderId) {
        final renewed = GlassLease(
          leaseId: existing.leaseId,
          holderId: existing.holderId,
          acquiredAt: existing.acquiredAt,
          expiresAt: now.add(duration),
        );
        _lease = renewed;
        return Future.value(
          GlassLeaseResult(
            status: GlassLeaseStatus.renewed,
            lease: renewed,
          ),
        );
      }
      return Future.value(
        const GlassLeaseResult(
          status: GlassLeaseStatus.rejectedHeldByOther,
        ),
      );
    }
    _leaseCounter += 1;
    final lease = GlassLease(
      leaseId: 'mock-lease-$_leaseCounter',
      holderId: holderId,
      acquiredAt: now,
      expiresAt: now.add(duration),
    );
    _lease = lease;
    _emit(
      GlassLeaseEvent(
        status: GlassLeaseStatus.granted,
        lease: lease,
        holderId: holderId,
      ),
    );
    return Future.value(
      GlassLeaseResult(
        status: GlassLeaseStatus.granted,
        lease: lease,
      ),
    );
  }

  @override
  Future<GlassLeaseResult> renewLease(String leaseId, String holderId) async {
    _record(
      MockDriverOperationKind.renewLease,
      detail: 'lease=$leaseId holder=$holderId',
    );
    final lease = _lease;
    if (lease == null || lease.leaseId != leaseId) {
      return const GlassLeaseResult(status: GlassLeaseStatus.notFound);
    }
    if (lease.holderId != holderId) {
      return const GlassLeaseResult(
        status: GlassLeaseStatus.rejectedHeldByOther,
      );
    }
    final now = _clock();
    if (lease.isExpired(now)) {
      _lease = null;
      _emit(
        GlassLeaseEvent(
          status: GlassLeaseStatus.expired,
          lease: lease,
          holderId: holderId,
        ),
      );
      return const GlassLeaseResult(status: GlassLeaseStatus.expired);
    }
    final renewed = GlassLease(
      leaseId: lease.leaseId,
      holderId: lease.holderId,
      acquiredAt: lease.acquiredAt,
      expiresAt: now.add(const Duration(seconds: 30)),
    );
    _lease = renewed;
    return GlassLeaseResult(
      status: GlassLeaseStatus.renewed,
      lease: renewed,
    );
  }

  @override
  Future<GlassLeaseResult> releaseLease(String leaseId, String holderId) async {
    _record(
      MockDriverOperationKind.releaseLease,
      detail: 'lease=$leaseId holder=$holderId',
    );
    final lease = _lease;
    if (lease == null || lease.leaseId != leaseId) {
      return const GlassLeaseResult(status: GlassLeaseStatus.notFound);
    }
    if (lease.holderId != holderId) {
      return const GlassLeaseResult(
        status: GlassLeaseStatus.rejectedHeldByOther,
      );
    }
    _lease = null;
    _emit(
      GlassLeaseEvent(
        status: GlassLeaseStatus.released,
        lease: lease,
        holderId: holderId,
      ),
    );
    return const GlassLeaseResult(status: GlassLeaseStatus.released);
  }

  @override
  Future<void> keepAlive() async {
    _record(MockDriverOperationKind.keepAlive);
  }

  // --- Page channel ----------------------------------------------------------

  GlassOperationResult _leaseCheck(String? leaseId) {
    if (!enforceLeases || !profile.capabilities.leaseEnforcement) {
      return const GlassOperationResult(
        status: GlassOperationStatus.applied,
      );
    }
    final lease = _lease;
    if (leaseId == null || lease == null || lease.leaseId != leaseId) {
      return const GlassOperationResult(
        status: GlassOperationStatus.rejectedNoLease,
        reason: 'no held lease matching request',
      );
    }
    if (lease.isExpired(_clock())) {
      _lease = null;
      return const GlassOperationResult(
        status: GlassOperationStatus.rejectedLeaseExpired,
        reason: 'lease expired',
      );
    }
    return const GlassOperationResult(status: GlassOperationStatus.applied);
  }

  @override
  Future<GlassOperationResult> renderPage(
    PageLayout layout, {
    String? leaseId,
  }) async {
    _record(
      MockDriverOperationKind.renderPage,
      detail: '${layout.documentId} pages=${layout.pageCount}',
    );
    final check = _leaseCheck(leaseId);
    if (!check.isApplied) {
      return check;
    }
    if (_state != GlassConnectionState.connected) {
      return const GlassOperationResult(
        status: GlassOperationStatus.failed,
        reason: 'not connected',
      );
    }
    _currentLayout = layout;
    _visiblePageIndex = 0;
    return const GlassOperationResult(status: GlassOperationStatus.applied);
  }

  @override
  Future<GlassOperationResult> showPage(
    int pageIndex, {
    String? leaseId,
  }) async {
    _record(
      MockDriverOperationKind.showPage,
      detail: 'page=$pageIndex',
    );
    final check = _leaseCheck(leaseId);
    if (!check.isApplied) {
      return check;
    }
    final layout = _currentLayout;
    if (layout == null) {
      return const GlassOperationResult(
        status: GlassOperationStatus.rejectedUnknownElement,
        reason: 'no layout rendered',
      );
    }
    if (pageIndex < 0 || pageIndex >= layout.pageCount) {
      return const GlassOperationResult(
        status: GlassOperationStatus.applied,
        reason: 'page out of range; unchanged',
      );
    }
    _visiblePageIndex = pageIndex;
    return const GlassOperationResult(status: GlassOperationStatus.applied);
  }

  @override
  Future<GlassOperationResult> updateText(
    String elementId,
    String text, {
    String? leaseId,
  }) async {
    _record(
      MockDriverOperationKind.updateText,
      detail: 'element=$elementId chars=${text.length}',
    );
    final check = _leaseCheck(leaseId);
    if (!check.isApplied) {
      return check;
    }
    if (!profile.capabilities.inPlaceTextUpdate) {
      return const GlassOperationResult(
        status: GlassOperationStatus.unsupported,
      );
    }
    final layout = _currentLayout;
    if (layout == null) {
      return const GlassOperationResult(
        status: GlassOperationStatus.rejectedUnknownElement,
        reason: 'no layout rendered',
      );
    }
    final matches = layout.elements
        .where((element) => element.elementId == elementId)
        .toList(growable: false);
    if (matches.isEmpty) {
      return GlassOperationResult(
        status: GlassOperationStatus.rejectedUnknownElement,
        reason: 'element $elementId not in current layout',
      );
    }
    // In-place contract: the new text must fit the element's rect width
    // (columns) per line; otherwise reject so the arbiter can recompile.
    final columns = layout.metrics.columnCount;
    for (final match in matches) {
      final lineCount = text.split('\n').length;
      if (lineCount > match.rect.rowSpan) {
        return const GlassOperationResult(
          status: GlassOperationStatus.rejectedTooLarge,
          reason: 'text needs more rows than the element rect allows',
        );
      }
      for (final line in text.split('\n')) {
        if (line.runes.length > columns) {
          return const GlassOperationResult(
            status: GlassOperationStatus.rejectedTooLarge,
            reason: 'text line exceeds element width',
          );
        }
      }
    }
    _currentLayout = _copyLayoutWithText(layout, elementId, text);
    return const GlassOperationResult(
      status: GlassOperationStatus.appliedInPlace,
    );
  }

  @override
  Future<GlassOperationResult> updateFigureValue(
    String elementId,
    String value, {
    String? leaseId,
  }) async {
    _record(
      MockDriverOperationKind.updateFigureValue,
      detail: 'element=$elementId chars=${value.length}',
    );
    final check = _leaseCheck(leaseId);
    if (!check.isApplied) {
      return check;
    }
    if (!profile.capabilities.inPlaceTextUpdate) {
      return const GlassOperationResult(
        status: GlassOperationStatus.unsupported,
      );
    }
    final layout = _currentLayout;
    final element = layout?.elementById(elementId);
    if (layout == null ||
        element == null ||
        element.kind != LayoutElementKind.stat ||
        element.figure == null) {
      return GlassOperationResult(
        status: GlassOperationStatus.rejectedUnknownElement,
        reason: 'stat $elementId not in current layout',
      );
    }
    final figure = element.figure!.withValue(value);
    final text = statFallbackText(figure);
    if (text.runes.length > element.rect.columnSpan) {
      return const GlassOperationResult(
        status: GlassOperationStatus.rejectedTooLarge,
        reason: 'stat text exceeds element width',
      );
    }
    _currentLayout = _copyLayoutWithText(
      layout,
      elementId,
      text,
      figure: figure,
    );
    return const GlassOperationResult(
      status: GlassOperationStatus.appliedInPlace,
    );
  }

  @override
  Future<GlassOperationResult> updateImage(
    String elementId,
    GlassImageData image, {
    String? leaseId,
  }) async {
    _record(
      MockDriverOperationKind.updateImage,
      detail: 'element=$elementId ${image.width}x${image.height}',
    );
    final check = _leaseCheck(leaseId);
    if (!check.isApplied) {
      return check;
    }
    if (!profile.capabilities.inPlaceImageUpdate) {
      return const GlassOperationResult(
        status: GlassOperationStatus.unsupported,
      );
    }
    final layout = _currentLayout;
    if (layout == null ||
        layout.elementById(elementId) == null) {
      return GlassOperationResult(
        status: GlassOperationStatus.rejectedUnknownElement,
        reason: 'element $elementId not in current layout',
      );
    }
    return const GlassOperationResult(
      status: GlassOperationStatus.appliedInPlace,
    );
  }

  @override
  Future<GlassOperationResult> clearPage({String? leaseId}) async {
    _record(MockDriverOperationKind.clearPage);
    final check = _leaseCheck(leaseId);
    if (!check.isApplied) {
      return check;
    }
    _currentLayout = null;
    _visiblePageIndex = 0;
    return const GlassOperationResult(status: GlassOperationStatus.applied);
  }

  PageLayout _copyLayoutWithText(
    PageLayout layout,
    String elementId,
    String text, {
    LayoutFigureData? figure,
  }) {
    final elements = layout.elements
        .map((element) {
          if (element.elementId != elementId) {
            return element;
          }
          return LayoutElement(
            elementId: element.elementId,
            kind: element.kind,
            rect: element.rect,
            pageIndex: element.pageIndex,
            text: text,
            subRows: element.subRows,
            status: element.status,
            progress: element.progress,
            iconId: element.iconId,
            statusIcons: element.statusIcons,
            figure: figure ?? element.figure,
            image: element.image,
            decisionId: element.decisionId,
            agent: element.agent,
            decisionPrompt: element.decisionPrompt,
            stakes: element.stakes,
            decisionRisk: element.decisionRisk,
            focusItemId: element.focusItemId,
            truncated: element.truncated,
          );
        })
        .toList(growable: false);
    return PageLayout(
      layoutId: layout.layoutId,
      documentId: layout.documentId,
      metrics: layout.metrics,
      pageCount: layout.pageCount,
      elements: elements,
      bindings: layout.bindings,
      focusElementId: layout.focusElementId,
      expiresAt: layout.expiresAt,
      footerText: layout.footerText,
      armedDecisionId: layout.armedDecisionId,
    );
  }

  // --- Test injection ---------------------------------------------------------

  /// Injects a gesture as if it arrived from [surface]. The driver attributes
  /// it to a target element using the last rendered layout's bindings (the
  /// same resolver the arbiter uses), then emits [GlassGestureEvent].
  Future<void> injectGesture(
    GestureKind kind, {
    InputSurface surface = InputSurface.glassTemple,
    int? rawType,
    String? rawName,
  }) async {
    _record(
      MockDriverOperationKind.gesture,
      detail: '${kind.name} surface=${surface.name}',
    );
    final layout = _currentLayout;
    String? targetElementId;
    var action = LayoutAction.none;
    if (layout != null) {
      final resolution = layout.resolve(kind);
      targetElementId = resolution.targetElementId;
      action = resolution.action;
    }
    _emit(
      GlassGestureEvent(
        gesture: InputEvent(
          kind: kind,
          surface: surface,
          occurredAt: _clock(),
          targetElementId: targetElementId,
          rawType: rawType,
          rawName: rawName,
        ),
        targetElementId: targetElementId,
        action: action,
      ),
    );
  }

  /// Injects a battery reading.
  Future<void> injectBattery(int level, {bool? charging}) async {
    _emit(GlassBatteryEvent(level: level, charging: charging));
  }
}
