# Glass Driver Seam Map

Where glass-device coupling lives today, and what the Phase A
`lib/src/glass/` layer replaces. Line numbers are from the
`phase-a/glass-driver` branch and drift with edits; the symbol names are
the stable anchors.

## Current coupling points

### `lib/src/wearable_controller.dart` (3,842 lines)

The app's monolithic controller talks to glass devices directly:

- **Gesture state machine**: `_handleG2Gesture` (line ~2149) consumes
  `G2GestureEvent`s and owns every interaction policy today: agent-history
  selector up/down/open, memo paging, queued-transcript tap actions. It is
  registered as `onGesture` (line ~496) and also called inline (line ~512).
  This is the policy that moves *above* drivers into `DisplayArbiter`.
- **Render calls**: full-page text, image, and clear calls go straight to
  `G2Connection`; there is no lease, no priority, no TTL anywhere.
- **Audio wiring**: microphone frames flow through controller callbacks;
  this stays untouched until the audio migration step (see
  `GLASS_MIGRATION_PLAN.md`).

### `lib/src/ble/g2_connection.dart` (2,880 lines)

The first `GlassDriver` adapter target. Owns BLE transport, the G2 wire
protocol, page rendering, and gesture emission. It already contains the
device-side mechanics the driver contract formalizes:

- Gesture parsing: `G2GestureEvent` with wire types 0=single tap,
  1=swipe up, 2=swipe down, 3=double tap; `isFromR1 => source == 2`
  (Tri-Sync relay from the R1 ring).
- Bitmaps: `G2Bitmap.build4Bit` (4bpp BMP) for image pages; observed image
  sizes 20–288 × 20–144 px.
- Full-page text area: 576×288 px (`G2Protocol.fullPageTextWidth` and
  friends in `lib/src/protocol/g2_protocol.dart`), measured by the pure
  text engine in `lib/src/protocol/g2_text_layout.dart`.
- Ring pairing: `g2.connectRing` pairs the R1 through the glasses; the
  bond UUID `dev.opensourceglasses/r1_bond` also appears in
  `lib/src/ble/r1_connection.dart`.

### `lib/src/ble/r1_connection.dart` (797 lines)

The ring's own BLE link (`startGlassesHandoff`, line ~462). R1 gestures can
arrive two ways: relayed by the glasses on the G2 stream (`source == 2`) or
over the ring's direct link. Both must funnel into one normalized
`InputEvent` space with `InputSurface.pairedRing` vs `InputSurface.direct`
recorded; arbitration above the driver applies per-surface policy.

### `lib/src/ble/g2_page_render_safety.dart`

Existing page-render validation (`g2MaximumTextPageUtf8Bytes = 2000` and
friends). Phase A generalizes these limits into `HudDocument` validation
(same 2000-byte budget, plus block/option/item counts and element-id
rules) so documents are rejected before compilation, on every device.

### `lib/src/protocol/g2_protocol.dart`, `g2_text_layout.dart`

Wire format and text measurement. These stay as-is: the G2 adapter wraps
them. The HUD compiler consumes `GlyphMetrics` so wrapping decisions can
match the physical font instead of rune counts.

## What Phase A adds

`lib/src/glass/` (pure Dart, no Flutter imports):

| File | Role |
| --- | --- |
| `glass_gesture.dart` | `InputSurface`, `GestureKind`, `InputEvent`, `normalizeGestureKind` |
| `hud_document.dart` | Semantic `HudDocument` + blocks + validation + `withSelection` |
| `page_layout.dart` | Physical `PageLayout`, cell grid, gesture bindings + resolver |
| `glass_capabilities.dart` | `GlassDeviceProfile`, `GlassCapabilities`, glyph metrics |
| `glass_driver.dart` | `GlassDriver` contract: lease, render, in-place updates, events, audio |
| `hud_compiler.dart` | Shared semantic→physical compiler (wrapping, paging, windows) |
| `display_arbiter.dart` | Priority/TTL/dedupe/queue/gesture policy above drivers |
| `mock/mock_glass_driver.dart` | In-memory driver for tests and hardware-free dev |
| `preview/` | 8x8 font, PNG encoder, preview renderer, sample documents |

Design rationale and the full contract: `GLASS_DRIVER_INTERFACE.md`.
Migration order: `GLASS_MIGRATION_PLAN.md`.
