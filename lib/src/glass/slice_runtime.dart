/// B3 slice-mode runtime: when slice mode is on, the arbiter + G2 driver
/// own the glasses channel and the legacy full-page writers are suspended.
///
/// The runtime owns nothing the controller already owns — it wraps a
/// [GlassDriver] (in production a [G2GlassDriver] over the BLE
/// connection's page sink), an ambient status document that holds the lease
/// as the fallback surface, and gesture forwarding for the controller's
/// early `_handleG2Gesture` branch. Slice mode off disposes everything and
/// returns the channel to the legacy writers immediately.
///
/// Pure Dart, no Flutter imports.
library;

import 'dart:async';

import '../protocol/g2_protocol.dart';
import 'display_arbiter.dart';
import 'glass_driver.dart';
import 'hud_document.dart';

/// The document id of the ambient status surface.
const String ambientStatusDocumentId = 'ambient-status';

/// Connection + battery snapshot the ambient document renders from.
typedef AmbientStatusSnapshot = ({
  bool connected,
  int? batteryLevel,
  bool? charging,
});

/// Builds the ambient status document: link state plus battery level.
///
/// p3 ambient priority and a fresh [nonce] per refresh so the arbiter's
/// submission-dedupe window never drops a legitimate status update.
HudDocument ambientStatusDocument({
  required AmbientStatusSnapshot status,
  String nonce = 'ambient',
}) {
  final batteryText = switch (status.batteryLevel) {
    final int level =>
      '$level%${status.charging == true ? ' · charging' : ''}',
    null => 'battery unknown',
  };
  return HudDocument(
    documentId: ambientStatusDocumentId,
    title: 'G2',
    priority: HudPriority.p3Ambient,
    nonce: nonce,
    blocks: <HudBlock>[
      HudStatusBlock(
        elementId: HudElementId.parse('link'),
        label: 'G2 link',
        state: status.connected
            ? HudStatusState.active
            : HudStatusState.neutral,
      ),
      HudTextBlock(
        elementId: HudElementId.parse('battery'),
        text: batteryText,
      ),
    ],
  );
}

/// Owns the glass channel while slice mode is on.
///
/// Lifecycle: [activate] connects the driver, starts the arbiter, and
/// submits the ambient document; [deactivate] tears both down so the
/// legacy writers can resume. [feedGesture] forwards raw G2 gestures to the
/// driver's translation seam; [refreshAmbient] re-submits the ambient
/// document on connection/battery changes, but never over a HUD document
/// from a bridge session (those own the surface while they are current).
final class GlassSliceRuntime {
  GlassSliceRuntime({
    required GlassDriver driver,
    required bool Function(G2GestureEvent event) handleGesture,
    required AmbientStatusSnapshot Function() ambientStatus,
    required void Function(String message) log,
    DateTime Function()? clock,
  }) : _driver = driver,
       _handleGesture = handleGesture,
       _ambientStatus = ambientStatus,
       _log = log,
       _clock = clock ?? DateTime.now;

  final GlassDriver _driver;
  final bool Function(G2GestureEvent event) _handleGesture;
  final AmbientStatusSnapshot Function() _ambientStatus;
  final void Function(String message) _log;
  final DateTime Function() _clock;

  DisplayArbiter? _arbiter;
  int _ambientRevision = 0;
  bool _active = false;
  bool _disposed = false;

  /// True between [activate] and [deactivate]: the runtime owns the
  /// channel and legacy page writes must stay suspended.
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
      fallbackDocument: ambientStatusDocument(
        status: _ambientStatus(),
        nonce: 'ambient-fallback',
      ),
      onWarning: _log,
      now: _clock,
    );
    _arbiter = arbiter;
    await _driver.connect(GlassTarget(driverId: _driver.driverId));
    arbiter.start();
    _active = true;
    _submitAmbient();
    _log('[WorkBench][SliceMode] state=runtime_active');
  }

  /// Tears the runtime down. The legacy writers may resume as soon as this
  /// completes; slice mode off must not leave the lease held.
  Future<void> deactivate() async {
    if (!_active) {
      return;
    }
    _active = false;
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

  /// Re-submits the ambient document after a connection or battery change.
  ///
  /// A HUD document from a bridge session owns the surface while it is
  /// current, so ambient refreshes never replace it; the ambient document
  /// returns only when nothing else holds the surface.
  void refreshAmbient() {
    if (!_active || _disposed) {
      return;
    }
    final current = _arbiter?.currentDocument;
    if (current != null && current.documentId != ambientStatusDocumentId) {
      return;
    }
    _submitAmbient();
  }

  void _submitAmbient() {
    _ambientRevision += 1;
    _arbiter?.submit(
      ambientStatusDocument(
        status: _ambientStatus(),
        nonce: 'ambient-$_ambientRevision',
      ),
    );
  }

  /// Disposes the runtime; equivalent to [deactivate] plus a terminal flag.
  Future<void> dispose() async {
    _disposed = true;
    await deactivate();
  }
}
