# Glass Driver Interface (Phase A)

The `lib/src/glass/` layer decouples glass devices from the app. Three
rules shape everything:

1. **Drivers only see physical layouts.** The semantic `HudDocument` never
   crosses the driver boundary; the shared compiler converts it to a
   `PageLayout` for the target device profile.
2. **Arbitration lives above drivers.** `DisplayArbiter` is the only caller
   of driver render operations. Drivers enforce leases and execute; they
   never decide what wins.
3. **Everything in `lib/src/glass/` is pure Dart** (no Flutter imports) so
   the compiler, arbiter, mock driver, and preview tooling stay testable
   outside a Flutter context.

## Semantic model: `HudDocument`

A prioritized, optionally expiring bundle of blocks — the unit of
arbitration. Validation mirrors the G2 safety limits so a document that
validates also fits the strictest current driver:

- 2000 total UTF-8 text bytes (`g2MaximumTextPageUtf8Bytes` parity),
- ≤24 blocks, ≤8 choice options, ≤32 list items,
- control characters rejected (tab/newline allowed),
- unique element ids matching `^[a-zA-Z][a-zA-Z0-9_-]{0,63}$`.

Block kinds: text, key/value, status (shape + label, never color alone),
progress, list, choice, confirm, icon, divider. `HudPriority` runs p0
(interrupt) to p3 (ambient). `withSelection` returns a copy with an
interactive block's focus moved — the original stays intact so replay dedupe
remains meaningful.

Confirm decisions default focus to **cancel**: an accidental tap or a timeout
never confirms.

## Physical model: `PageLayout`

The compiled render plan drivers execute:

- **Cell grid, not pixels.** `DeviceMetrics` describes columns/rows; device
  profiles map cells to pixels (G2 full-page text goes through
  `g2_text_layout.dart`). Compiler and arbiter stay device-blind.
- `LayoutElement` carries kind, cell rect, page index, stable element id,
  sub-rows, status, progress, decision id, focus id, truncation flag.
- **Declarative gesture bindings.** `GestureBinding(kind, action,
  targetElementId?)`; element-scoped bindings win over global ones, first
  match decides. `PageLayout.resolve` returns a `GestureResolution` with the
  action and target — the same resolver the driver uses for attribution and
  the arbiter uses for policy, so attribution stays idempotent.
- Multi-page documents carry all pages; `showPage` selects the visible page
  without recompiling.
- `expiresAt` (from document TTL) and `footerText` (document title) ride
  along.

## Capabilities: `GlassDeviceProfile`

`GlassCapabilities` flags what a device can do: text pages (mandatory),
bitmaps, list containers, choice gestures, paging, color, lease enforcement,
positional input, in-place text/image updates. The compiler degrades
capability gaps *before* the wire: no list containers → paged text window;
no paging → truncated window with ellipsis; no choice gestures → no
selection bindings emitted.

`GlyphMetrics` lets adapters supply real font measurements; the default
counts runes as one cell.

## The driver contract: `GlassDriver`

- **Lifecycle**: `connect(GlassTarget)`, `disconnect`, `dispose`.
  Connection failure emits `GlassConnectionEvent(error)`, never throws.
  Scan/discovery UX stays in the controller; drivers receive resolved
  targets, with device-specific extras in `hints`.
- **Leases**: `acquireLease(holderId, duration)`, `renewLease`,
  `releaseLease`, plus `keepAlive()`. Statuses cover granted/renewed/
  released/rejected-held-by-other/rejected-no-capacity/expired/not-found.
  Lease *expiry* emits `GlassLeaseEvent` so the arbiter re-acquires or falls
  back. The driver enforces leases; the arbiter owns the policy of who holds
  one.
- **Page channel**: `renderPage(layout)`, `showPage(index)`, `clearPage`.
- **In-place updates**: `updateText(elementId, text)` and
  `updateImage(elementId, image)`. In-place only: text that does not fit the
  element's rect is rejected `rejectedTooLarge` (never reflowed), so the
  arbiter can decide to recompile instead.
- **Events**: broadcast `Stream<GlassEvent>` — connection, gesture (with
  driver-side target attribution), battery, lease.
- **Audio**: `Stream<GlassAudioFrame>` (LC3 or PCM16) is part of the contract
  from day one, but migrates last. `GlassDriverDefaults` gives adapters a
  no-op keep-alive and an empty audio stream until then; the controller's
  audio pipeline keeps its existing wiring.

## The shared compiler: `HudCompiler`

One compiler parameterized by profile sits between arbiter and drivers:

- Word-boundary wrapping with hard-split for over-long words (fragments glue
  without inserted spaces); explicit newlines preserved. Top-level
  `wrapTextCells` so adapters reuse the exact same decisions.
- Multi-page flow with per-page ellipsis continuation markers; truncation on
  non-paging devices.
- Selection windows centered on the focused item, flagged truncated when the
  window hides neighbors.
- Emits gesture bindings: scoped selection/tap bindings for interactive
  elements, global paging bindings for multi-page layouts, global double-tap
  dismiss when choice gestures exist.

## The arbiter: `DisplayArbiter`

The only component that calls driver render operations:

- **Priority preemption**: a higher-priority document preempts; same or
  lower priority replaces same-id documents or queues.
- **Bounded queue** (FIFO within a priority tier, capped, drops the tail).
- **(documentId, nonce) dedupe** against replays.
- **TTL expiry** → fallback document or page clear; expired queue entries
  pruned.
- **Gesture policy**: selection moves recompile via `withSelection`
  (`selectionMove` renders), taps emit `ArbiterDecision` (decisionId,
  choiceId, confirmed) for the protocol layer to route back, double-tap
  dismisses, swipes page multi-page layouts via `showPage`.
- **Lease management** on behalf of the app: acquire on start, renew on a
  ticker, re-acquire on expiry.
- Driver gesture events flow into `onGesture`; the driver's attribution is
  advisory — the arbiter re-resolves against the layout it last rendered.

## Mock driver and preview tooling

`MockGlassDriver` implements the full contract in memory: lease enforcement,
in-place updates with size rejection, an operation log for audits, gesture
injection with binding-based attribution, and battery injection.

`lib/src/glass/preview/` renders any `PageLayout` the way the G2 glasses draw
it (`previewG2Page`: decision frame, figure plan, or full-page text through
the driver's own planners, painted by the gallery's `GlassScene` and written
with a hand-rolled stored-deflate PNG encoder; no dart:io, no dependencies).
The public-domain 8x8 font (attribution kept in `preview_font.dart`) still
serves the raster marks. `tool/render_hud_preview.dart` writes showcase
samples; `test/glass/golden_png_test.dart` byte-compares goldens and
regenerates with `UPDATE_GOLDENS=1`. Goldens are committed review artifacts:
a diff means a real compiled-layout or G2 plan change.
