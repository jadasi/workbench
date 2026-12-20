# Glass Driver Migration Plan

Incremental path from the Phase A interface layer to a driver-routed app,
ordered so every step is independently verifiable on hardware and
`wearable_controller.dart` edits stay minimal for upstream rebases.

## Status (Phase B, 2026-12-19)

Phase A Step 0 is done; the Phase B vertical slice
(`docs/glass-driver/PHASE_B_PLAN.md`) is complete on `phase-a/glass-driver`
except the items below:

- B0 probes and image pacing: done (0/40 ms production pacing with LZ4,
  smoke-validated on device build 208).
- B1 G2 adapter: `G2GlassDriver` + `G2HudPageSink` (contract tests, no BLE
  required for the driver layer).
- B2 HUD wire: pinned codec (`hud_wire.dart`), revision registry, `ui.update`
  patch application, decision TTL folding.
- B3 slice-mode gate: `GlassSliceRuntime` + minimal controller diff; ambient
  status fallback document. (The legacy writers it suspended were removed in
  D6; slice mode is now the Agent HUD on/off switch.)
- B4 hardware-free E2E: `HudSession` + in-process scenario suite +
  env-gated mock-server HUD rehearsal.
- C0 bridge wiring: `HudSession` is attached to the live voice bridge, one
  session per endpoint (`lib/src/glass/hud_bridge_router.dart`,
  `lib/src/websocket/voice_websocket_hud_bridge.dart`), with `ui.capabilities`
  and acknowledged `decision.response` feedback.
- B5 documentation: `PHASE_B_WIRE_FORMAT.md`, the additive
  `VOICE_WEBSOCKET.md` section, and this status.

Still open before Phase B is fully closed:

- Physical HUD validation on the Pixel/G2 pair (decision taps, TTL fallback,
  slice-mode cycle); the wiring is in place, so this is now C1.
- Golden review waits on calibrated tokens (owner-gated); B6 Hermes tools are
  external work — the Hermes bridge plugin is not in this repository.

## Step 0 — Interface layer (done on `phase-a/glass-driver`)

`lib/src/glass/` ships the contract, compiler, arbiter, mock driver, and
preview tooling with 81 passing tests (`flutter test test/glass`) and
committed PNG goldens. No app behavior changes yet; nothing imports the new
layer except tests and the preview tool.

## Step 1 — G2 adapter

Add `G2GlassDriver implements GlassDriver` wrapping `G2Connection`:

- Map connection lifecycle to `GlassConnectionEvent` (firmware identity
  reported; protocol is reverse-engineered against pinned firmware 2.5.0.14).
- `renderPage`: compile already happened above; the adapter draws the
  `PageLayout` through the existing full-page text path (576×288 px,
  `g2_text_layout.dart` measurements via a `GlyphMetrics` wrapper) and
  `G2Bitmap.build4Bit` for image elements.
- `updateText`/`updateImage`: in-place only; reject `rejectedTooLarge` when
  the new content does not fit the element rect.
- Leases: enforce locally (profile sets `leaseEnforcement`), emit
  `GlassLeaseEvent` on expiry.
- Gestures: emit `GlassGestureEvent` with `InputSurface.glassTemple` for
  temple gestures and `InputSurface.pairedRing` for Tri-Sync-relayed R1
  gestures (`source == 2`); keep raw wire type/name on the event for logs.
- Audio: return an empty stream via `GlassDriverDefaults` until the audio
  migration step.

Verify: run the app against a real G2 with the adapter selected behind a
feature flag; compare rendered pages against the legacy path with the
preview tooling.

## Step 2 — Thin `ui.render` slice to real hardware

Route one render path — the agent-driven HUD slice — through
`DisplayArbiter` + `G2GlassDriver` on hardware:

- Agent pushes a `HudDocument` (status, choice/confirm decisions, history
  list) instead of direct `G2Connection` page calls.
- Arbiter owns lease, priority, TTL, dedupe; gestures flow driver → arbiter.
- (The legacy fallback this once kept behind the flag was removed in D6.)

Verify on Pixel-class hardware: connect/disconnect cycle per the repo's
audio-test preflight rules, decision taps acknowledged, TTL fallback shown,
no capture/VAD/STT regression (the glass path must stay strictly downstream
of the durable speech pipeline).

## Step 3 — Legacy interface retirement (done in D6, 2026-12-20)

`INTERFACE_CHARTER.md` governed this step. The inherited glass interactions
belonged to a different interface vision, so they were **not ported as
screens**. Phase D6 removed them from the glasses:

1. Memo paging: retired; the compiler's generic multi-page paging covers it.
2. Agent-history selector and detail: removed. The agent-composed `focus`
   surface over the history index stays a follow-up.
3. Queued-transcript tap actions: removed; real decisions use Tier 3
   `decision.request`.
4. `_handleG2Gesture` now only forwards gestures to the HUD runtime; the
   controller keeps wiring (target resolution, flag checks, lifecycle).
5. Agent HUD off blanks the glasses; there is no legacy fallback.

Each branch lands with its own test and, where rendering changes, a refreshed
golden. Upstream rebases stay feasible because controller edits are deleted
branches, not rewritten structures.

## Step 4 — R1 input-source adapter

Coordinate `g2.connectRing` pairing with `R1Connection`'s direct BLE link so
ring gestures normalize into `InputEvent`s with the correct
`InputSurface` (`pairedRing` via relay, `direct` via the ring link).
Per-surface policy stays in the arbiter; no driver changes.

## Step 5 — Audio migration (last)

Move the microphone pipeline onto `GlassDriver.audioFrames` only after
steps 1–4 are stable:

- Adapter bridges LC3 frames into the existing decode/VAD/STT chain; the
  controller's audio wiring is replaced in one coordinated change.
- Everything upstream (durable WAV, VAD boundaries, STT, correction, agent
  delivery) is untouched; the migration swaps the frame source, not the
  pipeline.
- Re-run the physical Kokoro replay validation (checked-in skill) because
  transport and capture boundaries are in scope.

## Ground rules throughout

- No glass path may block capture, VAD, STT, correction, or agent delivery
  (same isolation rules as conversation analysis and the WebSocket bridge).
- Bump the Android build number before every build invocation that produces
  a new artifact.
- Validate on release builds, not just debug APKs.
- Goldens under `test/glass/goldens/` are review artifacts; inspect PNG diffs
  before accepting with `UPDATE_GOLDENS=1`.
