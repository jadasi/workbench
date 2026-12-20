# Interface charter: framework and seed for agentic wearables

STATUS: v1 — owner direction (2026-12-19). Every UI, interface, or interaction
change in this repository cites this charter and names the seed contract it
extends.

## Vision

Work Bench is becoming a new interface for wearables built for agentic use.
That interface is **generative and ephemeral**. The user's agent composes
it, changes it, and grows it as the user's needs change. This repository
does not design a fixed app. It builds the **framework and the seed**:

- **The framework** is the minimum standards and protocols that every
  agent-made surface runs on: the BLE transport, the touch and gesture
  grammar, the HUD wire protocol, the UI component framework, decision safety,
  and display budgets.
- **The seed** is the smallest default experience that makes the device
  usable and safe before, or without, an agent customizing it.

As much as possible is exposed to the user's agent. Only what must hold for
safety, reliability, and legibility stays fixed.

## Fixed floor, open ceiling

The closed component catalog does not contradict "expose everything to the
agent". It is the floor the agent builds on.

| Fixed floor (framework owns it; no agent can change it) | Open ceiling (agent owns and grows it) |
|---|---|
| Driver contract, BLE transport, and pacing | What is shown, when, and for which task |
| Gesture grammar and input bindings (design system §6) | Composition of Tier 1 and Tier 2 components |
| Tier 3 decisions: rendering, nonce, TTL, acknowledgement | Data, bindings, and live updates |
| Tokens, glyph allowlist, lint, and budgets | Saved templates (Phase D registry) |
| Surface ownership and the arbiter; per-endpoint isolation | Agent-made layouts via `canvas` (later) |
| System status the wearer must always be able to trust: connection state, the agent name on decisions, and the ambient fallback | Home, glance, and space content (Phase D shell) |
| Preview and lint loop, and the agent contract revision | Growth of the catalog: templates that are used often are promoted into it |

The ceiling grows through templates, then canvas, then promotion of
agent-made patterns into the curated catalog. The floor changes only through
an owner-reviewed revision of the design system or wire format.

## What this repository inherited, and what we keep

This repository was forked from a project with a different interface vision:
a fixed soft-kiosk Hub page with hand-built gesture policies. Its
communication, transcription, and utility layers are valuable. Its interface
is not a foundation.

### Keep: the foundation

Build on these freely. The isolation rules in `AGENTS.md` continue to apply.

- BLE and protocol: `lib/src/ble/g2_connection.dart`,
  `lib/src/ble/r1_connection.dart`, `lib/src/protocol/` (including
  `g2_text_layout.dart` and `g2_lz4.dart`), page-render safety limits, and
  reconnect and recovery.
- Audio: LC3 capture, durable WAV, VAD, on-device STT, and the background
  service.
- Gemma transcript correction, conversation analysis, and speaker profiles.
- The voice WebSocket bridge and its per-endpoint isolation and
  acknowledgement contract.
- Durable storage, the history index, and shared-folder export.
- The privacy gate, the Kokoro audio validation skill, and the accelerator
  and correction gates.

### Legacy interface: removed on the glasses (Phase D6)

The glasses-side legacy interface is gone. The Agent HUD is the only glasses
interface, and with it off the glasses show nothing from Work Bench. Removed:

- The Hub soft-kiosk pulse page and its R1 gesture display.
- The `_handleG2Gesture` policies in `wearable_controller.dart`: the
  agent-history selector, memo paging, queued-transcript tap actions, and
  double-tap agent updates. The handler now only forwards gestures to the HUD.
- The legacy direct writers to `G2Connection` (text, memo, test image, clear),
  the `Saved:`/`Sent:`/`Received:` status pages, and the agent check-in and
  selected-agent Listen Mode controls that lived in the selector.

Still legacy, phone side only: `home_page.dart` and `home_history_panel.dart`
are legacy presentation (retire or reduce them in a later slice). The settings
screens (audio, correction, conversation analysis, WebSocket, keyword
highlight) are utility configuration: keep and maintain them, but do not
invest in them as product UI.

A removed behavior returns only if it is re-expressed through the seed
contracts as a generic capability that serves this vision. Example: memo
paging became the compiler's generic paging, not a ported memo screen.

### New-vision work already in place

- `lib/src/glass/`: the driver contract, `HudDocument`, compiler, arbiter,
  wire codec, `HudSession`, and slice runtime.
- `G2_HUD_DESIGN_SYSTEM.md`, calibration, and tokens.
- The 24-scene reference gallery. It is **house style and an exemplar set
  for agents, not a fixed app UI**. Its screens show what agents can compose.
  They are not screens the app must ship.

## Rules for interface work

1. Name the seed contract that the change extends: the driver, wire, catalog,
   decisions, gestures, tokens and lint, the agent contract, or the shell.
2. Never add a feature by extending a legacy surface. If a legacy behavior is
   needed, re-express it as a generic seed capability.
3. Prefer exposing a capability to the agent over hard-coding a screen.
   Hard-code only floor items and the no-agent seed defaults.
4. Everything an agent can do must be discoverable (capabilities and contract
   revision), previewable, and lint-checked.
5. The glass and agent interface stays strictly downstream of capture, VAD,
   STT, correction, and agent delivery.

## When the overall interface gets designed

It is never designed as a fixed whole. It is specified in two steps:

- **Phase C** pins the contracts that the generative interface stands on.
  These are the bridge wiring with capability discovery (C0), hardware truth
  (C1), the image path (C2), final tokens (C3), and the agent contract and
  eval (C4). C5 is the shell and seed contract, written as a document only.
- **Phase D** builds the shell on that contract: the no-agent seed home, the
  glance strip, spaces, the template registry, agent-authored and persisted
  surfaces, multi-endpoint ownership of shared space, and catalog promotion.
  It also retires the legacy interface (glasses side done in D6).

## Follow-ups

- Resolved 2026-12-19: `AGENTS.md` has an Interface charter section, and its
  phone UI/UX rule is scoped to the companion app. `README.md` describes this
  direction; the Hub soft-kiosk it called the legacy fallback was removed in D6.
