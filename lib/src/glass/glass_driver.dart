/// The glass driver contract: the boundary between the app and any glass
/// display device.
///
/// Design rules (see docs/glass-driver/):
/// - Drivers only ever see [PageLayout]; the semantic `HudDocument` never
///   crosses this boundary.
/// - Arbitration (priority, TTL, preemption, fallback) lives ABOVE drivers.
///   A driver executes operations; it never decides what wins.
/// - Display leases are a driver mechanism: the driver enforces grant/renew/
///   expiry, the arbiter owns the policy of who holds the lease.
/// - Audio is part of the contract from day one, but the controller's audio
///   pipeline keeps its existing wiring until the audio migration step;
///   adapters built before that step may bridge the legacy callback or return
///   an empty stream via [GlassDriverDefaults].
///
/// Pure Dart, no Flutter imports.
library;

import 'dart:async';
import 'dart:typed_data';

import 'glass_capabilities.dart';
import 'glass_gesture.dart';
import 'page_layout.dart';

/// Connection lifecycle of a glass driver.
enum GlassConnectionState {
  disconnected,
  connecting,
  connected,
  error,
}

/// Opaque connection target handed to a driver.
///
/// Scan/discovery UX stays in the controller; drivers receive already-
/// resolved targets. [hints] carries device-specific extras (for example a
/// G2 lens serial) without widening the interface.
final class GlassTarget {
  const GlassTarget({
    required this.driverId,
    this.serial,
    this.name,
    this.hints = const {},
  });

  final String driverId;
  final String? serial;
  final String? name;
  final Map<String, String> hints;

  @override
  String toString() =>
      'GlassTarget($driverId, serial: ${serial ?? '-'}, name: ${name ?? '-'})';
}

/// A display lease: exclusive-ish ownership of the page channel.
///
/// The arbiter acquires and renews leases; drivers enforce them (reject
/// renders/updates from a caller without a held lease when
/// [GlassCapabilities.leaseEnforcement] is set). Lease expiry emits
/// [GlassLeaseEvent] so the arbiter can re-acquire or fall back.
final class GlassLease {
  const GlassLease({
    required this.leaseId,
    required this.holderId,
    required this.acquiredAt,
    required this.expiresAt,
  });

  final String leaseId;
  final String holderId;
  final DateTime acquiredAt;
  final DateTime expiresAt;

  bool isExpired(DateTime now) => !now.isBefore(expiresAt);

  @override
  String toString() =>
      'GlassLease($leaseId, holder: $holderId, expires: $expiresAt)';
}

/// Result status of a lease operation.
enum GlassLeaseStatus {
  granted,
  renewed,
  released,
  rejectedHeldByOther,
  rejectedNoCapacity,
  expired,
  notFound,
}

final class GlassLeaseResult {
  const GlassLeaseResult({required this.status, this.lease});

  final GlassLeaseStatus status;
  final GlassLease? lease;
}

/// Result status of a render/update operation.
enum GlassOperationStatus {
  applied,
  appliedInPlace,
  rejectedNoLease,
  rejectedLeaseExpired,
  rejectedUnknownElement,
  rejectedTooLarge,
  unsupported,
  failed,
}

final class GlassOperationResult {
  const GlassOperationResult({required this.status, this.reason});

  final GlassOperationStatus status;
  final String? reason;

  bool get isApplied =>
      status == GlassOperationStatus.applied ||
      status == GlassOperationStatus.appliedInPlace;
}

/// Grayscale image payload for image elements and `updateImage`.
///
/// One byte per pixel, 0..255, row-major, `width * height` bytes. Device
/// adapters convert to their wire format (G2: 4-bit BMP via
/// `G2Bitmap.build4Bit`).
final class GlassImageData {
  const GlassImageData({
    required this.width,
    required this.height,
    required this.grayscale,
  });

  final int width;
  final int height;
  final Uint8List grayscale;

  @override
  String toString() => 'GlassImageData(${width}x$height)';
}

/// Codec of an audio frame streamed from the glass microphone.
enum GlassAudioCodec {
  /// LC3-encoded frames (G2 transport format).
  lc3,

  /// Decoded 16-bit PCM.
  pcm16,
}

/// One audio frame from the glass microphone.
///
/// NOTE: audio migrates last. The controller's audio pipeline keeps its
/// current wiring until that migration step; drivers implemented before it
/// may return an empty stream via [GlassDriverDefaults.audioFrames].
final class GlassAudioFrame {
  const GlassAudioFrame({
    required this.codec,
    required this.bytes,
    required this.receivedAt,
    this.sampleRate,
    this.channelCount = 1,
  });

  final GlassAudioCodec codec;
  final Uint8List bytes;
  final DateTime receivedAt;
  final int? sampleRate;
  final int channelCount;
}

/// Sealed event hierarchy emitted by glass drivers.
sealed class GlassEvent {
  const GlassEvent();
}

/// Connection state changed.
final class GlassConnectionEvent extends GlassEvent {
  const GlassConnectionEvent({
    required this.state,
    this.message,
    this.firmwareVersion,
  });

  final GlassConnectionState state;
  final String? message;

  /// Firmware identity when known (G2 baseline: 2.5.0.14; protocol is
  /// reverse-engineered against pinned firmware).
  final String? firmwareVersion;
}

/// A gesture, attributed to a target element when the driver could resolve
/// it (positional hit-test or binding resolution against the last rendered
/// layout).
final class GlassGestureEvent extends GlassEvent {
  const GlassGestureEvent({
    required this.gesture,
    this.targetElementId,
    this.action = LayoutAction.none,
  });

  final InputEvent gesture;

  /// Element the gesture was attributed to, when resolvable.
  final String? targetElementId;

  /// Action the binding resolved the gesture to, when resolvable.
  final LayoutAction action;
}

/// Battery level changed.
final class GlassBatteryEvent extends GlassEvent {
  const GlassBatteryEvent({required this.level, this.charging});

  /// 0..100.
  final int level;
  final bool? charging;
}

/// Lease state changed (granted/renewed/expired/released) or the driver
/// rejected an operation for lease reasons.
final class GlassLeaseEvent extends GlassEvent {
  const GlassLeaseEvent({
    required this.status,
    this.lease,
    this.holderId,
    this.message,
  });

  final GlassLeaseStatus status;
  final GlassLease? lease;
  final String? holderId;
  final String? message;
}

/// The glass driver contract.
///
/// Implementations: the G2 adapter (wraps `G2Connection`), future
/// enterprise-SDK drivers, [MockGlassDriver] for tests and hardware-free
/// development. Everything above the driver (arbiter, protocol, shell) talks
/// only to this interface.
abstract interface class GlassDriver {
  /// Stable device id (for example `g2`).
  String get driverId;

  /// Physical profile: grid geometry + capabilities.
  GlassDeviceProfile get profile;

  GlassConnectionState get state;

  /// Driver events (connection, gestures, battery, lease). Broadcast stream.
  Stream<GlassEvent> get events;

  /// Microphone audio frames. Migrated last; see the class-level note.
  Stream<GlassAudioFrame> get audioFrames;

  // --- Lifecycle -----------------------------------------------------------

  /// Connects to [target]. Implementations must not throw on connection
  /// failure; emit [GlassConnectionEvent] with [GlassConnectionState.error]
  /// instead.
  Future<void> connect(GlassTarget target);

  Future<void> disconnect();

  Future<void> dispose();

  // --- Lease / keep-alive ---------------------------------------------------

  /// Requests a display lease. Returns [GlassLeaseStatus.rejectedHeldByOther]
  /// when another holder owns the page channel and has not released it.
  Future<GlassLeaseResult> acquireLease({
    required String holderId,
    required Duration duration,
  });

  /// Extends [GlassLease.leaseId]; [holderId] must match the lease holder.
  Future<GlassLeaseResult> renewLease(String leaseId, String holderId);

  /// Voluntarily gives up the lease.
  Future<GlassLeaseResult> releaseLease(String leaseId, String holderId);

  /// Link-level keep-alive. No-op for drivers whose connection layer
  /// self-maintains (see [GlassDriverDefaults]).
  Future<void> keepAlive();

  // --- Page channel ----------------------------------------------------------

  /// Renders [layout] (all pages; page 0 visible unless the driver tracks a
  /// visible page). Returns a rejection when no valid lease is held and the
  /// driver enforces leases.
  Future<GlassOperationResult> renderPage(
    PageLayout layout, {
    String? leaseId,
  });

  /// Selects which page of the current layout is visible, without
  /// recompiling. No-op success when [pageIndex] is out of range.
  Future<GlassOperationResult> showPage(
    int pageIndex, {
    String? leaseId,
  });

  /// Replaces the text of element [elementId] in place. Must not reflow the
  /// page: return [GlassOperationStatus.rejectedTooLarge] when the new text
  /// does not fit the element's allocated rect, so the arbiter can decide to
  /// recompile instead.
  Future<GlassOperationResult> updateText(
    String elementId,
    String text, {
    String? leaseId,
  });

  /// Replaces the value of the `stat` figure [elementId] in place (design
  /// system §3 bind on stat values). A raster driver repaints only that
  /// figure's image; a text driver updates the stat's text fallback. The
  /// page shape never changes. Returns
  /// [GlassOperationStatus.rejectedTooLarge] when the new text fallback does
  /// not fit the element.
  Future<GlassOperationResult> updateFigureValue(
    String elementId,
    String value, {
    String? leaseId,
  });

  /// Replaces the image of element [elementId] in place.
  Future<GlassOperationResult> updateImage(
    String elementId,
    GlassImageData image, {
    String? leaseId,
  });

  /// Clears the page (returns the device to its default surface).
  Future<GlassOperationResult> clearPage({String? leaseId});
}

/// Convenience defaults for drivers that do not need every member.
///
/// `mixin GlassDriverDefaults implements GlassDriver` provides no-op
/// keep-alive and an empty audio stream; implement the rest.
mixin GlassDriverDefaults implements GlassDriver {
  @override
  Future<void> keepAlive() async {}

  @override
  Stream<GlassAudioFrame> get audioFrames => const Stream.empty();
}
