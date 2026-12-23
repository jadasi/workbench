/// G2 glass driver: the [GlassDriver] contract against the Even Realities
/// G2 full-page text surface, behind a [G2PageSink] seam.
///
/// Design rules (see docs/glass-driver/PHASE_B_PLAN.md §B1):
/// - The driver renders into a [G2PageSink], never into `G2Connection`
///   directly. The thin BLE wrapper in `lib/src/ble/` implements the sink
///   over `showFullPageText`, `sendRawPacket` (4bpp path), and
///   `exitFullPageText`, and feeds raw [G2GestureEvent] / [G2BatteryStatus]
///   into [G2GlassDriver.handleGesture] / [G2GlassDriver.handleBatteryStatus].
/// - Contract tests run against a fake sink without BLE.
/// - The G2 BLE link itself stays owned by the controller's `G2Connection`;
///   the driver only reports the connection state the wrapper gives it via
///   [G2GlassDriver.setConnectionState].
///
/// Pure Dart, no Flutter imports.
library;

import 'dart:async';
import 'dart:isolate';
import 'dart:typed_data';

import '../protocol/g2_display_text.dart';
import '../protocol/g2_protocol.dart';
import 'g2_decision_plan.dart';
import 'g2_seed_plan.dart';
import 'g2_page_plan.dart';
import 'glass_capabilities.dart';
import 'glass_driver.dart';
import 'glass_gesture.dart';
import 'page_layout.dart';

/// Calibrated G2 device profile: the full 576x288 px display as a 48x9
/// cell grid (12x32 px cells; 9 rows matches the calibrated full-page text
/// budget, `G2TextLayout.history.maximumVisibleRows`).
///
/// Capability notes (proven on firmware 2.5.0.14):
/// - No list containers: the compiler degrades lists to paged text windows.
/// - Hold delivery is proven (B0b probe 9), so the compiler emits the
///   design-system §6 v3.1 primary gesture model (hold = focus).
/// - In-place updates re-send the flattened page at identical geometry; the
///   G2 firmware has no partial-text primitive, so "in place" means the
///   layout never reflows, not that a single glyph region is patched.
const GlassDeviceProfile g2DriverProfile = GlassDeviceProfile(
  deviceId: 'g2',
  displayName: 'Even Realities G2',
  metrics: DeviceMetrics(columnCount: 48, rowCount: 9),
  capabilities: GlassCapabilities(
    textPages: true,
    bitmaps: true,
    listContainers: false,
    choiceGestures: true,
    // Hold delivery is proven (B0b P9) but hold is reserved for a future
    // contextual or quick menu (owner, 2026-12-20): it is redundant with
    // swipe and slower. Swipe moves focus; two swipes arm high risk.
    holdGestures: false,
    paging: true,
    color: false,
    leaseEnforcement: true,
    positionalInput: false,
    inPlaceTextUpdate: true,
    inPlaceImageUpdate: true,
    titleFooterRow: true,
    // C2: back on with build 226. The right-lens hang did not recur on
    // build 225 (legacy id-1 writes blocked from multi-container pages)
    // across P24 and P25 runs (CALIBRATION.md, C2 image-path stability).
    rasterFigures: true,
    rasterDecisions: true,
    // D0: the seed is a direction-B raster home screen. Hardware hour
    // pending (PHASE_D_PLAN.md); the text seed is the fallback.
    rasterSeed: true,
  ),
  cellWidthPixels: 12,
  cellHeightPixels: 32,
);

/// Selection marker for focused list/choice rows. `▶` is verified to render
/// in firmware text (CALIBRATION.md P13); unselected rows keep the matching
/// two-space indent so columns stay aligned.
const String _selectionMarker = '▶';

/// One flattened full-page render target.
///
/// [text] is the complete, sanitized page content (firmware glyph set,
/// byte-capped). [pageIndex]/[pageCount] drive the G2 page indicator.
final class G2SinkPage {
  const G2SinkPage({
    required this.text,
    required this.pageIndex,
    required this.pageCount,
  });

  final String text;
  final int pageIndex;
  final int pageCount;

  @override
  String toString() =>
      'G2SinkPage(page $pageIndex/$pageCount, ${text.length} chars)';
}

/// One in-place image blit target, in full-page pixel coordinates.
///
/// [image] is 1 byte per pixel grayscale, row-major; the BLE wrapper
/// converts it to the G2 4bpp raster and streams it into the image
/// container.
final class G2SinkImage {
  const G2SinkImage({
    required this.elementId,
    required this.xPixels,
    required this.yPixels,
    required this.image,
  });

  final String elementId;
  final int xPixels;
  final int yPixels;
  final GlassImageData image;

  @override
  String toString() =>
      'G2SinkImage($elementId at $xPixels,$yPixels ${image.width}x${image.height})';
}

/// The render seam of the G2 driver.
///
/// Implementations translate driver output into G2 BLE primitives; they
/// never interpret the semantic document. Methods may throw on transport
/// failure; the driver maps that to [GlassOperationStatus.failed].
abstract interface class G2PageSink {
  /// Replaces the whole glass page with the flattened [G2SinkPage.text].
  Future<void> showPage(G2SinkPage page);

  /// Blits an image raster at full-page pixel coordinates.
  Future<void> showImage(G2SinkImage image);

  /// Returns the device to its default surface (exit full-page text).
  Future<void> clearPage();

  /// Shows a planned multi-container page (Phase C2): [plan]'s text and
  /// image containers, with [bitmaps] holding one 4-bit BMP per
  /// [G2PagePlan.images] entry, in order.
  Future<void> showPlan(G2PagePlan plan, List<Uint8List> bitmaps);
}

/// Plans and paints a decision frame off the UI isolate (scene render and
/// BMP encode are pure CPU work). Null when the page is not a stand-alone
/// decision or the frame breaks a firmware limit.
Future<(G2PagePlan, List<Uint8List>)?> paintG2DecisionInIsolate(
  PageLayout layout,
  int pageIndex,
  DateTime now,
) => Isolate.run(() {
  final plan = planG2DecisionPage(layout, pageIndex: pageIndex, now: now);
  return plan == null ? null : (plan, buildG2PlanBitmaps(plan));
});

/// Paints a plan's figure bitmaps off the UI isolate (raster, slice, and
/// BMP encode are pure CPU work).
Future<List<Uint8List>> rasterizeG2PlanInIsolate(G2PagePlan plan) =>
    Isolate.run(() => buildG2PlanBitmaps(plan));

/// The G2 adapter: enforces display leases, flattens compiled layouts into
/// the firmware text surface through a [G2PageSink], applies in-place
/// updates with rect-fit rejection, and translates raw G2 input into
/// [GlassEvent]s.
///
/// Keep-alive is a no-op on purpose: the G2 link layer self-maintains its
/// heartbeats (see `GlassDriverDefaults`).
final class G2GlassDriver with GlassDriverDefaults implements GlassDriver {
  G2GlassDriver({
    required G2PageSink sink,
    this.profile = g2DriverProfile,
    DateTime Function()? clock,
    this.leaseRenewDuration = const Duration(seconds: 30),
    Future<List<Uint8List>> Function(G2PagePlan plan)? rasterizePlan,
    Future<(G2PagePlan, List<Uint8List>)?> Function(
      PageLayout layout,
      int pageIndex,
      DateTime now,
    )?
    paintDecision,
    Future<(G2PagePlan, List<Uint8List>)?> Function(
      PageLayout layout,
      int pageIndex,
    )?
    paintSeed,
    this.countdownInterval = const Duration(seconds: 1),
  }) : _sink = sink,
       _clock = clock ?? DateTime.now,
       _rasterizePlan = rasterizePlan ?? rasterizeG2PlanInIsolate,
       _paintDecision = paintDecision ?? paintG2DecisionInIsolate,
       _paintSeed = paintSeed ?? paintG2SeedInIsolate;

  /// How often a decision frame's countdown repaints (one small image).
  final Duration countdownInterval;

  @override
  final GlassDeviceProfile profile;

  /// Bitmaps of the last presented plan, keyed by [G2PagePlan.bitmapKey].
  String? _bitmapKey;
  List<Uint8List>? _bitmaps;

  /// Lease extension length used by [renewLease] (the original acquire
  /// duration is not retained by the contract).
  final Duration leaseRenewDuration;

  final G2PageSink _sink;
  final DateTime Function() _clock;
  final Future<List<Uint8List>> Function(G2PagePlan plan) _rasterizePlan;
  final Future<(G2PagePlan, List<Uint8List>)?> Function(
    PageLayout layout,
    int pageIndex,
    DateTime now,
  )
  _paintDecision;
  final Future<(G2PagePlan, List<Uint8List>)?> Function(
    PageLayout layout,
    int pageIndex,
  )
  _paintSeed;
  Timer? _countdownTimer;
  bool _countdownInFlight = false;

  final StreamController<GlassEvent> _events =
      StreamController<GlassEvent>.broadcast();

  GlassConnectionState _state = GlassConnectionState.disconnected;
  GlassLease? _lease;
  int _leaseCounter = 0;
  PageLayout? _currentLayout;
  int _visiblePageIndex = 0;
  int? _lastBatteryLevel;
  bool? _lastBatteryCharging;
  bool _disposed = false;

  @override
  String get driverId => profile.deviceId;

  @override
  GlassConnectionState get state => _state;

  @override
  Stream<GlassEvent> get events => _events.stream;

  /// The layout most recently rendered, for wrapper diagnostics and tests.
  PageLayout? get currentLayout => _currentLayout;

  /// The page currently visible within [currentLayout].
  int get visiblePageIndex => _visiblePageIndex;

  void _emit(GlassEvent event) {
    if (!_events.isClosed) {
      _events.add(event);
    }
  }

  // --- Lifecycle -----------------------------------------------------------

  /// Contract connect for a driver whose transport is externally managed:
  /// the BLE wrapper keeps the G2 link up before calling this. Failure of
  /// the real link is reported through [setConnectionState], never thrown
  /// from here.
  @override
  Future<void> connect(GlassTarget target) async {
    await setConnectionState(GlassConnectionState.connecting);
    await setConnectionState(GlassConnectionState.connected);
  }

  @override
  Future<void> disconnect() async {
    await setConnectionState(GlassConnectionState.disconnected);
  }

  /// Applies a link state change reported by the BLE wrapper. The G2 driver
  /// does not own the BLE link; `G2Connection` lives in the controller and
  /// the wrapper forwards its lifecycle here.
  Future<void> setConnectionState(
    GlassConnectionState state, {
    String? message,
  }) async {
    if (_disposed) {
      return;
    }
    _state = state;
    if (state == GlassConnectionState.disconnected) {
      _currentLayout = null;
      _visiblePageIndex = 0;
    }
    _emit(GlassConnectionEvent(state: state, message: message));
  }

  @override
  Future<void> dispose() async {
    _disposed = true;
    _countdownTimer?.cancel();
    _countdownTimer = null;
    await _events.close();
  }

  // --- Lease ---------------------------------------------------------------

  @override
  Future<GlassLeaseResult> acquireLease({
    required String holderId,
    required Duration duration,
  }) async {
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
        return GlassLeaseResult(
          status: GlassLeaseStatus.renewed,
          lease: renewed,
        );
      }
      return const GlassLeaseResult(
        status: GlassLeaseStatus.rejectedHeldByOther,
      );
    }
    _leaseCounter += 1;
    final lease = GlassLease(
      leaseId: 'g2-lease-$_leaseCounter',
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
    return GlassLeaseResult(
      status: GlassLeaseStatus.granted,
      lease: lease,
    );
  }

  @override
  Future<GlassLeaseResult> renewLease(String leaseId, String holderId) async {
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
      expiresAt: now.add(leaseRenewDuration),
    );
    _lease = renewed;
    return GlassLeaseResult(
      status: GlassLeaseStatus.renewed,
      lease: renewed,
    );
  }

  @override
  Future<GlassLeaseResult> releaseLease(String leaseId, String holderId) async {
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

  // --- Page channel ----------------------------------------------------------

  GlassOperationResult _leaseCheck(String? leaseId) {
    if (!profile.capabilities.leaseEnforcement) {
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

  GlassOperationResult _notConnected() => const GlassOperationResult(
    status: GlassOperationStatus.failed,
    reason: 'not connected',
  );

  @override
  Future<GlassOperationResult> renderPage(
    PageLayout layout, {
    String? leaseId,
  }) async {
    final check = _leaseCheck(leaseId);
    if (!check.isApplied) {
      return check;
    }
    if (_state != GlassConnectionState.connected) {
      return _notConnected();
    }
    _currentLayout = layout;
    _visiblePageIndex = 0;
    try {
      await _present(layout, pageIndex: 0);
    } on Object catch (error) {
      return GlassOperationResult(
        status: GlassOperationStatus.failed,
        reason: '$error',
      );
    }
    return const GlassOperationResult(status: GlassOperationStatus.applied);
  }

  @override
  Future<GlassOperationResult> showPage(
    int pageIndex, {
    String? leaseId,
  }) async {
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
    if (_state != GlassConnectionState.connected) {
      return _notConnected();
    }
    _visiblePageIndex = pageIndex;
    try {
      await _present(layout, pageIndex: pageIndex);
    } on Object catch (error) {
      return GlassOperationResult(
        status: GlassOperationStatus.failed,
        reason: '$error',
      );
    }
    return const GlassOperationResult(status: GlassOperationStatus.applied);
  }

  @override
  Future<GlassOperationResult> updateText(
    String elementId,
    String text, {
    String? leaseId,
  }) async {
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
    final element = layout.elementById(elementId);
    if (element == null) {
      return GlassOperationResult(
        status: GlassOperationStatus.rejectedUnknownElement,
        reason: 'element $elementId not in current layout',
      );
    }
    // In-place contract: the new text must fit the element's cell rect
    // without reflow — no more explicit lines than the rect's rows, and no
    // line wider than the rect's columns (the compiler's monospace cell
    // model). Otherwise reject so the arbiter can recompile instead.
    final lines = text.split('\n');
    if (lines.length > element.rect.rowSpan) {
      return const GlassOperationResult(
        status: GlassOperationStatus.rejectedTooLarge,
        reason: 'text needs more rows than the element rect allows',
      );
    }
    for (final line in lines) {
      if (line.runes.length > element.rect.columnSpan) {
        return const GlassOperationResult(
          status: GlassOperationStatus.rejectedTooLarge,
          reason: 'text line exceeds element width',
        );
      }
    }
    _currentLayout = _copyLayoutWithText(layout, elementId, text);
    if (_state != GlassConnectionState.connected) {
      return _notConnected();
    }
    try {
      await _present(_currentLayout!, pageIndex: _visiblePageIndex);
    } on Object catch (error) {
      return GlassOperationResult(
        status: GlassOperationStatus.failed,
        reason: '$error',
      );
    }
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
    // The text fallback must still fit its one row, as on the text path.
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
    if (_state != GlassConnectionState.connected) {
      return _notConnected();
    }
    try {
      // Same plan shape, new content key: only this stat's image differs,
      // and the sink sends only images whose pixels changed.
      await _present(_currentLayout!, pageIndex: _visiblePageIndex);
    } on Object catch (error) {
      return GlassOperationResult(
        status: GlassOperationStatus.failed,
        reason: '$error',
      );
    }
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
    if (layout == null) {
      return const GlassOperationResult(
        status: GlassOperationStatus.rejectedUnknownElement,
        reason: 'no layout rendered',
      );
    }
    final element = layout.elementById(elementId);
    if (element == null) {
      return GlassOperationResult(
        status: GlassOperationStatus.rejectedUnknownElement,
        reason: 'element $elementId not in current layout',
      );
    }
    // The raster must fit the element's cell-allocated pixel area; the
    // firmware's own raster bounds stay the wire wrapper's concern.
    final maxWPx = element.rect.columnSpan * profile.cellWidthPixels;
    final maxHPx = element.rect.rowSpan * profile.cellHeightPixels;
    if (image.width > maxWPx || image.height > maxHPx) {
      return const GlassOperationResult(
        status: GlassOperationStatus.rejectedTooLarge,
        reason: 'image exceeds the element rect',
      );
    }
    if (_state != GlassConnectionState.connected) {
      return _notConnected();
    }
    try {
      await _sink.showImage(
        G2SinkImage(
          elementId: elementId,
          xPixels: element.rect.column * profile.cellWidthPixels,
          yPixels: element.rect.row * profile.cellHeightPixels,
          image: image,
        ),
      );
    } on Object catch (error) {
      return GlassOperationResult(
        status: GlassOperationStatus.failed,
        reason: '$error',
      );
    }
    return const GlassOperationResult(
      status: GlassOperationStatus.appliedInPlace,
    );
  }

  @override
  Future<GlassOperationResult> clearPage({String? leaseId}) async {
    final check = _leaseCheck(leaseId);
    if (!check.isApplied) {
      return check;
    }
    _countdownTimer?.cancel();
    _countdownTimer = null;
    if (_state != GlassConnectionState.connected) {
      return _notConnected();
    }
    try {
      await _sink.clearPage();
    } on Object catch (error) {
      return GlassOperationResult(
        status: GlassOperationStatus.failed,
        reason: '$error',
      );
    }
    _currentLayout = null;
    _visiblePageIndex = 0;
    _bitmapKey = null;
    _bitmaps = null;
    return const GlassOperationResult(status: GlassOperationStatus.applied);
  }

  /// Shows one page: as planned text and image containers when the device
  /// rasterizes figures and the page has any (C2), otherwise as the proven
  /// full-page text surface.
  Future<void> _present(PageLayout layout, {required int pageIndex}) async {
    _countdownTimer?.cancel();
    _countdownTimer = null;
    if (profile.capabilities.rasterDecisions &&
        g2DecisionElement(layout, pageIndex) != null) {
      final painted = await _paintDecision(layout, pageIndex, _clock());
      if (painted != null && painted.$2.length == painted.$1.images.length) {
        await _sink.showPlan(painted.$1, painted.$2);
        _startCountdown(layout, pageIndex);
        return;
      }
    }
    if (profile.capabilities.rasterSeed && g2IsSeedLayout(layout)) {
      final painted = await _paintSeed(layout, pageIndex);
      if (painted != null && painted.$2.length == painted.$1.images.length) {
        await _sink.showPlan(painted.$1, painted.$2);
        return;
      }
    }
    if (profile.capabilities.rasterFigures) {
      final plan = planG2Page(layout, pageIndex: pageIndex, profile: profile);
      if (plan != null) {
        // Text ticks and page turns re-plan the same pictures: reuse the
        // last paint instead of decoding and dithering them again.
        final key = plan.bitmapKey;
        final bitmaps = key == _bitmapKey && _bitmaps != null
            ? _bitmaps!
            : await _rasterizePlan(plan);
        if (bitmaps.length == plan.images.length) {
          _bitmapKey = key;
          _bitmaps = bitmaps;
          await _sink.showPlan(plan, bitmaps);
          return;
        }
      }
    }
    await _sink.showPage(_flatten(layout, pageIndex: pageIndex));
  }

  /// Repaints the decision frame's countdown every [countdownInterval]
  /// while [layout] stays current. The frame keeps its shape, so each tick
  /// reaches the glasses as one small status image (in-place sink).
  void _startCountdown(PageLayout layout, int pageIndex) {
    final expiresAt = layout.expiresAt;
    if (expiresAt == null || countdownInterval <= Duration.zero) {
      return;
    }
    _countdownTimer = Timer.periodic(countdownInterval, (timer) {
      if (_disposed ||
          !identical(_currentLayout, layout) ||
          _visiblePageIndex != pageIndex ||
          !_clock().isBefore(expiresAt)) {
        timer.cancel();
        return;
      }
      if (_countdownInFlight || _state != GlassConnectionState.connected) {
        return;
      }
      _countdownInFlight = true;
      unawaited(
        _paintDecision(layout, pageIndex, _clock())
            .then((painted) async {
              if (painted == null ||
                  !identical(_currentLayout, layout) ||
                  _visiblePageIndex != pageIndex) {
                return;
              }
              await _sink.showPlan(painted.$1, painted.$2);
            })
            .catchError((Object _) {})
            .whenComplete(() => _countdownInFlight = false),
      );
    });
  }

  // --- Flattening -------------------------------------------------------------

  /// Flattens [layout] page [pageIndex] into one firmware-safe text page
  /// (see [flattenG2Page]).
  G2SinkPage _flatten(PageLayout layout, {required int pageIndex}) =>
      flattenG2Page(layout, pageIndex: pageIndex, profile: profile);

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
      panel: layout.panel,
    );
  }

  // --- Raw G2 input ------------------------------------------------------------

  /// Translates one raw G2 gesture into a [GlassGestureEvent], attributing
  /// it against the last rendered layout's bindings, and emits it.
  ///
  /// Returns `true` when the event was consumed: page-lifecycle
  /// notifications (types 4..7) and recognized gestures are consumed;
  /// unrecognized codes (for example hold_release, type 10) are not, so a
  /// legacy consumer can still claim them.
  bool handleGesture(G2GestureEvent event) {
    if (_disposed) {
      return false;
    }
    if (event.isLifecycle) {
      return true;
    }
    final kind = normalizeGestureKind(event.type, deviceName: event.name);
    if (kind == GestureKind.unknown) {
      return false;
    }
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
          surface: event.isFromR1
              ? InputSurface.pairedRing
              : InputSurface.glassTemple,
          occurredAt: _clock(),
          targetElementId: targetElementId,
          rawType: event.type,
          rawName: event.name,
        ),
        targetElementId: targetElementId,
        action: action,
      ),
    );
    return true;
  }

  /// Emits a battery event only when the decoded reading changed (level or
  /// charging state); repeated identical readings are firmware chatter.
  void handleBatteryStatus(G2BatteryStatus status) {
    if (_disposed) {
      return;
    }
    if (_lastBatteryLevel == status.level &&
        _lastBatteryCharging == status.charging) {
      return;
    }
    _lastBatteryLevel = status.level;
    _lastBatteryCharging = status.charging;
    _emit(GlassBatteryEvent(level: status.level, charging: status.charging));
  }
}

/// Text degradation of one element for the firmware text surface, one
/// string per row. Figure kinds render their compiler-provided text
/// fallback; an image renders its alt text (the element's text, empty for a
/// bare image); divider elements contribute no text (visual path). Shared by
/// the full-page flattener and the C2 page planner.
List<String> g2ElementTextLines(LayoutElement element) {
  switch (element.kind) {
    case LayoutElementKind.list:
    case LayoutElementKind.choice:
      // Design system §5.3: text drivers render the decision frame's
      // prompt (compiler `text`) above the stacked answers.
      final prompt = element.text;
      return <String>[
        if (prompt != null && prompt.isNotEmpty) ...prompt.split('\n'),
        for (final row in element.subRows)
          // A multi-select option shows its checked state as a dot glyph.
          '${row.selected ? '$_selectionMarker ' : '  '}'
              '${row.checked == null ? '' : row.checked! ? '● ' : '○ '}'
              '${row.label}',
      ];
    case LayoutElementKind.keyValues:
      return <String>[
        for (final row in element.subRows)
          row.value == null ? row.label : '${row.label}: ${row.value}',
      ];
    case LayoutElementKind.divider:
      return const <String>[];
    default:
      final text = element.text;
      if (text == null || text.isEmpty) {
        return const <String>[];
      }
      return text.split('\n');
  }
}

/// Flattens [layout] page [pageIndex] into one firmware-safe text page.
///
/// Elements render top-down in cell-row order; empty cell rows between
/// elements become blank lines so vertical rhythm survives the text
/// surface. The document title (compiler `footerText`) anchors the last
/// row. Content beyond the calibrated row budget degrades away (the
/// firmware would not show it anyway).
G2SinkPage flattenG2Page(
  PageLayout layout, {
  required int pageIndex,
  required GlassDeviceProfile profile,
}) {
  final footer = layout.footerText;
  final hasFooter = footer != null && footer.isNotEmpty;
  final maxLines = hasFooter
      ? profile.metrics.rowCount - 1
      : profile.metrics.rowCount;
  final elements = layout.elementsOnPage(pageIndex)
    ..sort(
      (a, b) => a.rect.row != b.rect.row
          ? a.rect.row.compareTo(b.rect.row)
          : a.rect.column != b.rect.column
          ? a.rect.column.compareTo(b.rect.column)
          : a.elementId.compareTo(b.elementId),
    );
  final lines = <String>[];
  var nextRow = 0;
  for (final element in elements) {
    if (element.rect.row > nextRow) {
      for (var row = nextRow; row < element.rect.row; row++) {
        if (lines.length >= maxLines) {
          break;
        }
        lines.add('');
      }
      nextRow = element.rect.row;
    }
    final elementLines = g2ElementTextLines(element);
    final rowLimit = element.rect.rowSpan;
    for (var i = 0; i < elementLines.length; i++) {
      if (i >= rowLimit || lines.length >= maxLines) {
        break;
      }
      lines.add(elementLines[i]);
    }
    if (element.rect.endRow > nextRow) {
      nextRow = element.rect.endRow;
    }
  }
  if (hasFooter) {
    lines.add(footer);
  }
  return G2SinkPage(
    text: sanitizeG2DisplayText(lines.join('\n')),
    pageIndex: pageIndex,
    pageCount: layout.pageCount,
  );
}
