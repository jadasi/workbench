/// Gesture and input-source models shared by glass drivers and input sources.
///
/// This library is pure Dart (no Flutter imports) so drivers, the HUD
/// compiler, the mock driver, and preview tooling stay testable outside a
/// Flutter context.
library;

/// The physical origin of a gesture.
///
/// G2 temple gestures arrive on the glasses' own BLE stream. R1 ring gestures
/// are relayed by the glasses (Tri-Sync, `source == 2` on the G2 stream) and
/// may also arrive over the ring's own direct BLE link. Both funnel into the
/// same [GestureKind] space; [surface] records where the gesture came from so
/// arbitration above the driver can apply per-surface policy.
enum InputSurface {
  /// The glass device's own touch surface (G2 temple gestures).
  glassTemple,

  /// An input device paired through the glasses (R1 ring via Tri-Sync).
  pairedRing,

  /// An input device connected directly to the phone.
  direct,

  /// The phone itself (screen, hardware buttons).
  phone,

  /// The origin could not be determined.
  unknown,
}

/// A discrete input action, normalized across glass and input-source hardware.
///
/// G2/R1 wire gesture types map as: `0 -> singleTap`, `1 -> swipeUp`,
/// `2 -> swipeDown`, `3 -> doubleTap`, `9 -> longPress` (hold_start).
/// Devices with positional input can add the swipeLeft/swipeRight kinds.
enum GestureKind {
  singleTap,
  doubleTap,
  longPress,
  swipeUp,
  swipeDown,
  swipeLeft,
  swipeRight,
  unknown,
}

/// A normalized input event with the origin surface recorded.
///
/// [targetElementId] is filled by the emitter when it can attribute the
/// gesture to a rendered UI element (positional hit-test, or binding
/// resolution against the last rendered [PageLayout]). It is `null` for
/// gestures that no rendered element claims.
final class InputEvent {
  const InputEvent({
    required this.kind,
    required this.surface,
    required this.occurredAt,
    this.targetElementId,
    this.rawType,
    this.rawName,
  });

  final GestureKind kind;
  final InputSurface surface;
  final DateTime occurredAt;

  /// Stable element id from the semantic HUD document / physical page layout
  /// that the gesture was attributed to, when resolvable.
  final String? targetElementId;

  /// Device-specific gesture type code, preserved for logging and legacy
  /// migration paths. Never interpreted above the driver.
  final int? rawType;

  /// Device-specific gesture name (for example `single_tap`), preserved for
  /// logs. Never interpreted above the driver.
  final String? rawName;

  @override
  String toString() =>
      'InputEvent(kind: $kind, surface: $surface, '
      'target: ${targetElementId ?? '-'}, raw: $rawType/$rawName)';
}

/// Maps a device wire gesture type to a normalized [GestureKind].
///
/// `deviceGestureType` is the raw integer carried by the device protocol
/// (G2/R1: 0 single tap, 1 swipe up, 2 swipe down, 3 double tap, 9
/// hold_start). Unknown codes normalize to [GestureKind.unknown] rather
/// than throwing, so a firmware gesture change degrades instead of
/// crashing the input path.
GestureKind normalizeGestureKind(int deviceGestureType, {String? deviceName}) {
  switch (deviceGestureType) {
    case 0:
      return GestureKind.singleTap;
    case 1:
      return GestureKind.swipeUp;
    case 2:
      return GestureKind.swipeDown;
    case 3:
      return GestureKind.doubleTap;
    case 9:
      // G2 hold_start (docs/G2_FIRMWARE_CONTROL.md; delivery proven on
      // firmware 2.5.0.14 by B0b probe 9). The matching hold_release (10)
      // is consumed by driver-side start/release pairing and must not
      // surface as a second gesture, so it falls through to unknown.
      return GestureKind.longPress;
  }
  final name = deviceName?.toLowerCase().replaceAll(RegExp('[_\\s-]'), '');
  if (name != null) {
    for (final kind in GestureKind.values) {
      if (kind == GestureKind.unknown) {
        continue;
      }
      if (name == kind.name.toLowerCase()) {
        return kind;
      }
    }
  }
  return GestureKind.unknown;
}
