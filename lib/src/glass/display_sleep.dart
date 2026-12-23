/// Display sleep policy and head-pose wake detection for the Agent HUD
/// (shell contract: the arbiter owns display policy; sleep is one state of
/// the single glasses surface, never a per-screen timer).
///
/// Sleep blanks the page through the driver while the arbiter keeps the
/// current document, its queue, and every countdown alive. Wake redraws the
/// current surface unchanged — the same "redraw without changing state"
/// semantic as the reconnect repaint. A document whose TTL expires while the
/// display sleeps expired because the wearer looked away.
///
/// Pure Dart, no Flutter imports.
library;

import 'dart:math' as math;

/// How long the HUD stays lit without wearer activity.
///
/// One policy, two idle windows: [idleTimeout] applies while the current
/// document is not an answerable decision; [decisionIdleTimeout] is longer
/// so a pending decision keeps the display available. Both are owner
/// settings (Tools), clamped by the controller.
final class DisplaySleepPolicy {
  const DisplaySleepPolicy({
    this.enabled = true,
    this.idleTimeout = const Duration(seconds: 15),
    this.decisionIdleTimeout = const Duration(seconds: 60),
    // Head-lift wake is skipped for now (owner decision, 2026-12-22): the
    // firmware streams the IMU at ~1 Hz regardless of the requested pace,
    // too slow for a reliable lift. Gesture and spoken wake-word wakes are
    // the shipped sources; the mechanism stays available behind this flag.
    this.headWakeEnabled = false,
  });

  /// False disables sleep entirely (the display never blanks on idle).
  final bool enabled;

  /// Idle window with no pending decision on the glasses.
  final Duration idleTimeout;

  /// Idle window while the current document is an answerable decision.
  final Duration decisionIdleTimeout;

  /// A head-lift (IMU pitch) wakes the display. Gesture and wear wakes are
  /// unconditional; this flag only gates the IMU source.
  final bool headWakeEnabled;

  DisplaySleepPolicy copyWith({
    bool? enabled,
    Duration? idleTimeout,
    Duration? decisionIdleTimeout,
    bool? headWakeEnabled,
  }) {
    return DisplaySleepPolicy(
      enabled: enabled ?? this.enabled,
      idleTimeout: idleTimeout ?? this.idleTimeout,
      decisionIdleTimeout: decisionIdleTimeout ?? this.decisionIdleTimeout,
      headWakeEnabled: headWakeEnabled ?? this.headWakeEnabled,
    );
  }
}

/// Turns gravity-normalized IMU samples into a "head up" wake signal.
///
/// The G2 IMU reports a gravity-normalized vector (|v| ≈ 1 at rest). The
/// pitch proxy is the z component: lifting the chin rotates the vector so z
/// rises relative to a slow baseline tracked at neutral posture. Detection
/// needs [consecutiveSamples] consecutive rises past [upThreshold] (debounce),
/// then latches until the head returns near the baseline, so one lift fires
/// once.
///
/// Calibration caveat (CALIBRATION.md): the G2 reports pitch/roll only. A
/// head lift is a pitch motion, so this works, but the firmware's z sign
/// convention is not yet confirmed on hardware: [polarity] +1 assumes z rises
/// on a lift; flip it to -1 if the probe shows the opposite.
final class HeadPoseWakeDetector {
  HeadPoseWakeDetector({
    this.upThreshold = 0.22,
    this.consecutiveSamples = 3,
    this.baselineAlpha = 0.02,
    this.polarity = 1,
    this.onHeadUp,
  });

  /// Pitch rise (in normalized-z units, ≈ sin of the angle) that counts as a
  /// lift. 0.22 ≈ 12.7°.
  final double upThreshold;

  /// Consecutive samples past the threshold before firing (debounce).
  final int consecutiveSamples;

  /// Low-pass factor for the neutral baseline; small = slow drift tracking.
  final double baselineAlpha;

  /// +1 when z rises on a head lift, -1 when it falls (unconfirmed sign).
  final int polarity;

  /// Fired once per lift, after the debounce.
  final void Function()? onHeadUp;

  double? _baseline;
  int _rising = 0;
  bool _latched = false;

  /// Feeds one gravity-normalized sample. Magnitude is re-normalized so a
  /// momentarily scaled report cannot fake a rise.
  void accept(double x, double y, double z) {
    final magnitude = math.sqrt(x * x + y * y + z * z);
    if (!magnitude.isFinite || magnitude <= 0) {
      return;
    }
    final zUnit = polarity * (z / magnitude);
    final baseline = _baseline ??= zUnit;
    if (_latched) {
      // Stay latched until the head is back near neutral, then re-arm.
      if (zUnit < baseline + upThreshold * 0.5) {
        _latched = false;
        _rising = 0;
        _baseline = baseline + (zUnit - baseline) * baselineAlpha;
      }
      return;
    }
    final rise = zUnit - baseline;
    if (rise >= upThreshold) {
      _rising += 1;
      if (_rising >= consecutiveSamples) {
        _latched = true;
        _rising = 0;
        onHeadUp?.call();
      }
    } else if (rise < upThreshold * 0.5) {
      // Clearly neutral: track the baseline and reset the streak. Inside the
      // hysteresis band the streak holds, so a wobble cannot reset a lift.
      _rising = 0;
      _baseline = baseline + (zUnit - baseline) * baselineAlpha;
    }
  }

  /// Drops the learned baseline (e.g. after a reconnect or posture change).
  void reset() {
    _baseline = null;
    _rising = 0;
    _latched = false;
  }
}
