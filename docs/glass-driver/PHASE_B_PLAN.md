# Phase B plan: agent-driven HUD slice (SCREAMING_SNAKE_CASE)

STATUS: v3 — APPROVED with owner changes (2026-12-17). B0 (design system and
calibration) is the first, gating workstream. B6 (Hermes bridge tools) added.

v3.1 amendment (owner, 2026-12-17): gesture model pinned — tap = select,
hold = focus, double-tap = back. This supersedes the v3 high-risk
double-tap-plus-confirm-step flow; high-risk now requires hold-to-focus
before tap can answer. Hold delivery on the installed firmware is unverified
and becomes B0b probe item 9.

Phase A (`d23bc64`) built the `lib/src/glass/` interface layer: `GlassDriver`,
`HudDocument`/`PageLayout`, `HudCompiler`, `DisplayArbiter`, mock driver, and
golden preview tooling. Nothing app-facing uses it yet.

Phase B is the FIRST VERTICAL SLICE of agent-driven UI over the existing
voice WebSocket bridge, with the G2 page channel owned by `DisplayArbiter` +
a new `G2GlassDriver` behind a reversible slice-mode gate. Real-hardware
validation is DEFERRED to Phase C; Phase B is validated hardware-free against
a mock server and the mock driver — except the ~30-minute B0b calibration
probe, which runs ALONGSIDE B0c on provisional tokens and gates only the
final token values and the golden review (needs a build; ask the owner first).

## Goals

1. An agent can render UI on the G2 through additive wire extensions
   (`ui.render`, `ui.update`, `ui.clear`, `ui.preview`, `ui.rendered`,
   `decision.request`), and the phone can answer decisions
   (`decision.response`) over the same bridge.
2. The render path goes through `HudCompiler` → `DisplayArbiter` →
   `G2GlassDriver`, proving the Phase A contracts on real code paths.
3. A cohesive, owner-reviewed design system (tokens, grid, catalog, lint,
   preview) makes agent-generated UI look right by construction.
4. Legacy behavior is fully preserved when slice mode is off, and cleanly
   suspended (not raced) when it is on.
5. A real agent (Hermes) can drive the slice through bridge-plugin tools
   (B6), not only the mock harness.

## Non-goals (later phases)

- Shell home page, glance strip, Spaces, widgets (Phase C).
- Gateway server / multi-device routing (Phase D).
- Template save/registry, canvas ops, diagrams, remaining figures
  (`gauge`, `timeline`, `daystrip`, `qr`, `image`) — C/D. Schema slots are
  reserved in B and rejected with `NOT_YET_SUPPORTED`.
- Audio migration to the driver interface (LAST, per GLASS_MIGRATION_PLAN).
- R1 direct-link input (R1 remains Tri-Sync-relayed via G2 only).
- Wire-native list containers; lists stay paged text windows.
- Low-power KWS, iOS LC3 bridge.

## B0 — design system and calibration (GATING)

### B0a: `docs/glass-driver/G2_HUD_DESIGN_SYSTEM.md`

The spec the code follows; owner reviews before B2. Written from the handoff
review §§3–6 plus the v3 changes: intensity tokens, 8 px grid (header/body/
footer regions, body splits, 2×2 tile grid), stroke/fill/lit-budget rules,
raster typography, icon set, the three-tier component catalog (one schema),
text role + separate brightness emphasis, the agent decision ladder, preview
+ lint loop, reference gallery, deterministic degradation order, decision
TTL/replay contract, and choice paging for >4 options.

### B0b: calibration probe (~30 min on hardware, runs alongside B0c)

On PROVISIONAL tokens; gates only the final token values and the golden
review. Via the existing bitmap test path (`sendTestDrawing`/`updateImage`)
plus text pages. Results recorded in `docs/glass-driver/CALIBRATION.md`:

1. 16-step intensity ramp (indoor/outdoor/bright background) → final
   `focus`/`primary`/`secondary`/`rule`/`ghost` values.
2. Stroke visibility: 1/2/3 px at each candidate level.
3. `textColor` existence on the stock-firmware BLE path (probe only; needs
   the protobuf field added).
4. `zOrderIndex`: text over image?
5. Image transfer time: 64×64, 288×112, 288×144; four sequential tiles.
6. Safe area: edge visibility of 1 px borders at 0/8/16 px insets.
7. Glyph allowlist: box-drawing, arrows, blocks, bullets.
8. Raster font legibility at the three sizes.
9. Hold delivery: does the installed firmware emit hold start/release
   (protocol codes 9/10, unverified per `docs/G2_FIRMWARE_CONTROL.md`) while
   a Hub HUD page is displayed, on temple and ring? Plain hold was consumed
   by the global Menu shortcut on the July-tested firmware. Maps to Phase A
   `GestureKind.longPress` if delivered; fallback (swipe-cycles-focus,
   double-tap back/cancel) if not.
   *Rerun result (2026-12-18): delivered on the temple — `hold_start` /
   `hold_release` reached the app; ring untested (no ring paired). See
   `CALIBRATION.md` §P9.*

Until calibration completes, tokens stay marked `provisional` in code, in a
single `hud_tokens.dart`. No literal intensity or pixel value anywhere else.

### B0c: design-system code

`hud_tokens.dart`, grid/layout compiler extension, Tier 1 components, Tier 2
`stat`/`spark`/`line`/`bar`/`icon`, decisions, lint, and preview (Phase A
golden-preview renderer). Golden tests for every reference-gallery screen.
Runs alongside B0b; the golden review waits for calibrated tokens.
Rasterization: pure Dart (`package:image` + bundled bitmap font) is the safe
default; `dart:ui` off-screen rendering under a locked phone with foreground
service is unverified and must be proven by test before it may be used.

## B2 — additive wire types (ONE schema)

Single `HudDocument`-shaped schema; premade templates are named components,
not a second wire form. Structure/data split kept A2UI-style:

- `ui.render {documentId, revision, doc}` — full tree + initial data.
- `ui.update {documentId, revision, patches[]}` — data-model patches by
  bound path / component id; maps to `updateText`/`updateImage` so ticking
  data never rebuilds the page. Designed in B even if only `ui.render` is
  exercised.
- `ui.clear {documentId}` — release the surface.
- `ui.preview {doc}` → `ui.preview.result {png, lint[], budget}` — Phase A
  preview renderer, never touches the glasses.
- `ui.rendered {documentId, status: rendered|degraded|rejected, warnings[],
  lint[]}` — feedback, not just rejection.
- `decision.request` / `decision.response {decisionId, nonce, choiceId,
  confirmed}` — reuse the bounded FIFO + `message.accepted`-style ack
  discipline. Negative or missing ack never claims delivery.

Versioning and staleness:

- Every document carries a per-`documentId` **revision** that only
  increases, on both `ui.render` and `ui.update`. The phone drops stale or
  duplicate revisions; it never renders an older revision over a newer one.
- Decision responses past TTL are DROPPED on the phone (no send, no delivery
  claim). The bridge rejects late or replayed `(decisionId, nonce)`.

Wire identity: `documentId` on the wire (owner decision; not `surfaceId`).
Old servers/phones keep working: unknown inbound types keep today's swallow
behavior; old phones never send the new types. Field names are pinned by
B0a.

## B1 — G2GlassDriver adapter

New `lib/src/glass/g2_driver.dart` (pure Dart) + thin BLE wrapper in
`lib/src/ble/`.

- `G2PageSink` seam: the adapter renders into a sink, never into
  `G2Connection` directly; contract tests run without BLE. The BLE wrapper
  adapts `showFullPageText`, `sendRawPacket` (4bpp path), `exitFullPageText`.
- `renderPage(PageLayout)`; `updateText`/`updateImage` in-place-only,
  rejecting `rejectedTooLarge` (already in the Phase A `GlassOperationStatus`
  enum).
- Lease acquire/renew/release with Phase A statuses; keep-alive mapped to the
  existing page heartbeat.
- Gesture translation: `G2GestureEvent` → `GlassGestureEvent` with
  `InputSurface.glassTemple` / `InputSurface.pairedRing` (Tri-Sync
  `source == 2`), target ids from binding resolution.
- Battery: `decodeG2BatteryStatus` deltas → `GlassBatteryEvent`.
- Audio stream: defined, empty until the audio migration.

## B3 — slice-mode gate in the controller

Minimal-diff settings toggle (repo rule: minimise edits to
`wearable_controller.dart`).

- Slice mode ON + active HUD session: legacy page writes (transcript pulse via
  `GlassesStatusQueue.showPage`, selector detail via `showFullPageText`,
  `sendTestDetailThumb`) SUSPENDED, not raced; arbiter + driver own the
  channel.
- Ambient status document (connection + battery) holds the lease as fallback.
- Slice mode OFF returns to legacy behavior immediately. Per-session default;
  persisted only on explicit opt-in.
- Phone-side Messages UI and the entire audio pipeline untouched.
- `_handleG2Gesture` gains one early branch forwarding to the arbiter when
  slice mode is on.

## B4 — hardware-free E2E harness

Extend `tool/mock_voice_websocket_server.dart` (or sibling) to push
`ui.render`/`ui.update`/`decision.request` and capture `decision.response`.
Scripted scenarios: render a card; tick a `stat` via `ui.update` asserted on
driver calls without page rebuild; answer a decision; TTL-expire to fallback;
stale/duplicate revision dropped; late decision response dropped; page a list
window.

## B5 — documentation

- `docs/glass-driver/PHASE_B_WIRE_FORMAT.md`, generated from or kept in sync
  with the B0a schema.
- Additive section in `docs/VOICE_WEBSOCKET.md`.
- Status update in `docs/glass-driver/GLASS_MIGRATION_PLAN.md`.

## B6 — Hermes bridge tools (added in v3)

`hud_render` / `hud_preview` tools in the Hermes bridge plugin, so a real
agent can drive the slice:

- `hud_render`: pushes `ui.render`/`ui.update` to the agent endpoint and
  waits for `ui.rendered` feedback (including `degraded`/`rejected` with
  lint codes), so the agent can self-correct.
- `hud_preview`: calls `ui.preview` and returns the PNG (path for the agent
  to inspect) plus lint, without touching the glasses.

Depends on B2 wire types + B0c preview; can start as soon as those land,
independent of B1/B3/B4.

## Sequence and gates

B0a (spec, owner review) → B0b ∥ B0c (calibration alongside design-system
code on provisional tokens) → B2 → B1 → B4 → B3 → B5, with B6 unlocked by
B2+B0c (parallel track).

Every step: `flutter analyze` clean; `flutter test` green except the 5 known
environmental loopback failures; goldens regenerated only for intentional
renderer changes. No Android build except the B0b probe (build-number rule,
ask owner first).

Phase B is done when:

- Every reference-gallery screen has a golden PNG the owner reviewed.
- Lint catches each rule with a test.
- The mock-server script renders, ticks a `stat` via `ui.update` without page
  rebuild, answers a decision, and expires a TTL to fallback.
- Calibration is complete and tokens are no longer provisional.
- The design-system doc is owner-approved.
- Paging for choices with more than 4 options is defined in the spec and
  tested.
- `flutter analyze` clean; tests green apart from known loopback failures.

## Reconciliation with Phase A names (reviewer caveat)

The review did not read `lib/src/glass/`. Where Phase A already defines a
name, Phase A wins:

| Review term | Phase A / decided name | Note |
|---|---|---|
| document / doc | `HudDocument` | Keep. Flat block list today; B0c may add container blocks (`stack`/`row`/`tiles`/`card`) as new `HudBlock` subclasses — names stay Phase-A-style. |
| component `{id, type, props, bind?}` | `HudBlock {elementId, ...}` + `HudElementId` | Wire `type` maps to block subclass; `props` become typed fields. `bind` is new (A2UI data model) — no Phase A equivalent; add without renaming. |
| surfaceId | `documentId` (owner decision, v3) | Wire field is `documentId`; arbiter dedupe by (documentId, nonce) untouched. |
| revision | NEW | Per-documentId monotonic revision; phone drops stale/duplicate. |
| emphasis `primary/secondary/focus` | `HudTextStyle` stays the ROLE; emphasis is a separate brightness setting (owner decision, v3) | Role gives the default emphasis (title→primary, body→primary, caption→secondary). `mono` is dropped from the wire; legacy mono content rasterizes in figure contexts or degrades to body. |
| status `ok/warn/bad/idle` | `HudStatusState` (`neutral/active/success/warning/critical`) | Map: ok→success, warn→warning, bad→critical, idle→neutral. Wire uses Phase A names. |
| decision `confirm`/`choice` | `HudConfirmBlock` / `HudChoiceBlock` | Already carry `decisionId`, default-focus-cancel. Add `risk`, `ttl`, `nonce` fields in B0c; keep names. Gesture model (v3.1): tap = select, hold = focus, double-tap = back; high-risk requires hold-to-focus before tap can answer. Hold delivery verified on the rerun (B0b probe 9, 2026-12-18); ring untested. |
| `notify`/`glance` templates | no Phase A equivalent | New named components (Tier 1.5) or templates slot; pinned in B0a. |
| preview/lint | Phase A preview renderer + `tool/render_hud_preview.dart` | Reuse; lint is new. |
| arbiter fallback/TTL | `DisplayArbiter` (TTL expiry → fallback, `checkExpiry`) | Exists; B reuses as-is. |
| `updateText`/`updateImage` | `GlassDriver` methods with `rejectedTooLarge` | Exists; `ui.update` targets these. |
| `ui.clear` | `GlassDriver.clearPage` + arbiter dismiss | Exists underneath; wire type is new. |

## Main risk

Page-channel contention between legacy writers and the driver — the slice-mode
gate suppresses legacy writes while on, never races them. Deferred hardware
validation moves contention risk to Phase C, whose first real slice round must
check: card renders, decision ack, TTL fallback, swipe paging, status strip,
page survival with screen locked, and raster-under-locked-phone if `dart:ui`
was chosen (else moot).