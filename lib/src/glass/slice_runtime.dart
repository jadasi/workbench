/// B3 slice-mode runtime (the Agent HUD): when on, the arbiter + G2 driver
/// own the glasses channel. They are the only glasses interface (D6).
///
/// The runtime owns nothing the controller already owns — it wraps a
/// [GlassDriver] (in production a [G2GlassDriver] over the BLE
/// connection's page sink), the seed (home screen) that holds the lease as
/// the fallback surface, and gesture forwarding for the controller's
/// controller's `_handleG2Gesture` forwarder. Slice mode off disposes
/// everything and the controller blanks the glasses.
///
/// Pure Dart, no Flutter imports.
library;

import 'dart:async';

import '../protocol/g2_protocol.dart';
import 'compose.dart';
import 'display_arbiter.dart';
import 'display_sleep.dart';
import 'glass_driver.dart';
import 'hud_document.dart';
import 'seed.dart';

/// What the phone knows about its links, capture, and agents, for the seed.
/// Counts and flags only; the runtime adds the clock and the decision count.
final class SeedStatus {
  const SeedStatus({
    required this.glassesConnected,
    this.batteryLevel,
    this.ringConnected = false,
    this.phoneReady = true,
    this.capturing = false,
    this.offTheRecord = false,
    this.micsPaused = false,
    this.agentsConnected = 0,
    this.wakePhrase,
  });

  final bool glassesConnected;
  final int? batteryLevel;
  final bool ringConnected;
  final bool phoneReady;
  final bool capturing;

  /// Sharing speech with agents is paused.
  final bool offTheRecord;

  /// The wearer paused listening: glasses audio is discarded.
  final bool micsPaused;
  final int agentsConnected;
  final String? wakePhrase;
}

/// Owns the glass channel while slice mode is on.
///
/// Lifecycle: [activate] connects the driver, starts the arbiter, and
/// shows the seed (shell contract §1); [deactivate] tears both down so the
/// legacy writers can resume. [feedGesture] forwards raw G2 gestures to the
/// driver's translation seam; [refreshSeed] rebuilds the seed on a clock,
/// link, capture, or agent-count change (in place when only text changed),
/// but never over a HUD document from a bridge session (those own the
/// surface while they are current). The clock ticks once a minute on its
/// own timer.
final class GlassSliceRuntime {
  GlassSliceRuntime({
    required GlassDriver driver,
    required bool Function(G2GestureEvent event) handleGesture,
    required SeedStatus Function() seedStatus,
    required void Function(String message) log,
    void Function(String url, String label)? openOnPhone,
    DisplaySleepPolicy sleepPolicy = const DisplaySleepPolicy(),
    List<HudShellAction> Function()? shellActions,
    DateTime Function()? clock,
  }) : _driver = driver,
       _openOnPhone = openOnPhone,
       _shellActions = shellActions,
       _handleGesture = handleGesture,
       _seedStatus = seedStatus,
       _log = log,
       _sleepPolicy = sleepPolicy,
       _clock = clock ?? DateTime.now;

  final GlassDriver _driver;
  final bool Function(G2GestureEvent event) _handleGesture;
  final SeedStatus Function() _seedStatus;
  final void Function(String message) _log;
  final void Function(String url, String label)? _openOnPhone;
  final List<HudShellAction> Function()? _shellActions;
  final DateTime Function() _clock;
  DisplaySleepPolicy _sleepPolicy;

  DisplayArbiter? _arbiter;
  int _seedRevision = 0;
  int _noticeRevision = 0;
  Timer? _minuteTimer;
  bool _active = false;
  bool _disposed = false;

  /// True between [activate] and [deactivate]: the runtime owns the
  /// glasses channel.
  bool get active => _active;

  /// The running arbiter, for diagnostics and future bridge wiring.
  DisplayArbiter? get arbiter => _arbiter;

  /// Connects the driver, starts the arbiter, and submits the ambient
  /// document so the lease is held from activation. Idempotent.
  Future<void> activate() async {
    if (_active || _disposed) {
      return;
    }
    final arbiter = DisplayArbiter(
      driver: _driver,
      homeBuilder: _buildSeed,
      onWarning: _log,
      onOpenOnPhone: _openOnPhone,
      shellActions: _shellActions,
      sleepPolicy: _sleepPolicy,
      onSleepChanged: (sleeping) {
        _log(
          '[WorkBench][DisplaySleep] state=${sleeping ? 'sleeping' : 'awake'}',
        );
      },
      now: _clock,
    );
    _arbiter = arbiter;
    await _driver.connect(GlassTarget(driverId: _driver.driverId));
    arbiter.start();
    _active = true;
    arbiter.refreshHome();
    _scheduleMinuteTick();
    _log('[WorkBench][SliceMode] state=runtime_active');
  }

  /// Tears the runtime down; slice mode off must not leave the lease held.
  Future<void> deactivate() async {
    if (!_active) {
      return;
    }
    _active = false;
    _minuteTimer?.cancel();
    _minuteTimer = null;
    final arbiter = _arbiter;
    _arbiter = null;
    await arbiter?.dispose();
    await _driver.dispose();
    _log('[WorkBench][SliceMode] state=runtime_stopped');
  }

  /// Forwards one raw G2 gesture to the driver's translation seam. Returns
  /// whether the driver consumed it. Inert when the runtime is inactive.
  bool feedGesture(G2GestureEvent event) {
    if (!_active || _disposed) {
      return false;
    }
    return _handleGesture(event);
  }

  /// Replaces the display sleep policy (Tools settings) and applies it to
  /// the running arbiter.
  void updateSleepPolicy(DisplaySleepPolicy policy) {
    _sleepPolicy = policy;
    _arbiter?.updateSleepPolicy(policy);
  }

  /// A head lift from the IMU wake detector woke the wearer's attention.
  /// Inert when the runtime is inactive or the policy gates head wake off.
  void noteHeadPoseUp() {
    if (!_active || _disposed) {
      return;
    }
    _arbiter?.noteHeadPoseUp();
  }

  /// A spoken wake word ("hey ...") is wearer attention: it wakes the
  /// display regardless of the head-lift policy and resets the idle window.
  void noteVoiceWake() {
    if (!_active || _disposed) {
      return;
    }
    _arbiter?.noteActivity();
  }

  /// Rebuilds the seed after a clock, connection, battery, capture, or
  /// agent-count change. A HUD document from a bridge session owns the
  /// surface while it is current, so the seed returns only when nothing
  /// else holds it; it always picks up the latest state when it returns.
  /// Draws the current surface again after the lenses reconnect: a page
  /// rendered while they were down never reached the glasses.
  void repaint() {
    if (!_active || _disposed) {
      return;
    }
    _arbiter?.repaint();
  }

  /// Shows the phone's short notice about what the wearer just said
  /// (`compose.dart`). Waking the display is the point.
  void showNotice({
    required String title,
    String? quote,
    Duration ttl = const Duration(seconds: 8),
  }) {
    if (!_active || _disposed) {
      return;
    }
    _noticeRevision += 1;
    _arbiter?.noteActivity();
    _arbiter?.submit(
      composeDocument(
        title: title,
        quote: quote,
        ttl: ttl,
        nonce: 'notice-$_noticeRevision',
      ),
    );
  }

  void refreshSeed() {
    if (!_active || _disposed) {
      return;
    }
    _arbiter?.refreshHome();
  }

  HudDocument _buildSeed(SeedWidgetView? widget, int decisionsQueued) {
    _seedRevision += 1;
    final status = _seedStatus();
    return seedDocument(
      snapshot: SeedSnapshot(
        now: _clock(),
        glassesConnected: status.glassesConnected,
        ringConnected: status.ringConnected,
        phoneReady: status.phoneReady,
        capturing: status.capturing,
        offTheRecord: status.offTheRecord,
        micsPaused: status.micsPaused,
        agentsConnected: status.agentsConnected,
        decisionsQueued: decisionsQueued,
        glassesBatteryLevel: status.batteryLevel,
        wakePhrase: status.wakePhrase,
      ),
      widget: widget,
      nonce: 'seed-$_seedRevision',
    );
  }

  /// Ticks the seed's clock at each minute boundary. The tick is a normal
  /// refresh, so the time reaches the glasses as one in-place text update.
  void _scheduleMinuteTick() {
    _minuteTimer?.cancel();
    final now = _clock();
    final untilNextMinute = Duration(
      seconds: 60 - now.second,
      milliseconds: -now.millisecond,
    );
    _minuteTimer = Timer(untilNextMinute, () {
      if (!_active || _disposed) {
        return;
      }
      refreshSeed();
      _scheduleMinuteTick();
    });
  }

  /// Disposes the runtime; equivalent to [deactivate] plus a terminal flag.
  Future<void> dispose() async {
    _disposed = true;
    await deactivate();
  }
}
