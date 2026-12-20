# Phase D plan: the agent-owned shell

STATUS: v1 — owner-reviewed (2026-12-20); the owner's answers are in
"Owner decisions" at the end. Governing direction:
`INTERFACE_CHARTER.md`. Contract: `SHELL_CONTRACT.md` v1 (owner-reviewed
2026-12-20). Design system: `G2_HUD_DESIGN_SYSTEM.md` v3.4.

## Direction

Phase C pinned the fixed floor: driver, wire contract (revision 7),
catalog, decisions, gestures, tokens, lint, the agent contract and eval, and
the image path (figures, pictures, decision frames) on G2. Phase D builds
the small fixed frame that agent-made surfaces live in, the shell, and then
retires the interface inherited from the fork. The phone composes exactly
one screen by itself (the seed). Everything else comes from agents.

Each slice names the fixed-floor contract it extends (charter rule).

## Slices

### D0 — the seed (contract: shell §1)

The arbiter's fallback document becomes the seed: local time (minutes),
glasses/ring/phone link state with text labels, capture state with a text
label, `n connected` and `n queued` agents, and the wake-phrase hint.

- The time ticks once a minute as an in-place text update (never a
  rebuild); link and capture changes update in place.
- The seed never shows transcript, message, or notification text.
- With every endpoint down, pending decisions show as expired.
- Verify: goldens for the seed states; hardware run with Agent HUD on for a
  full hour (seed only), sampling memory once a minute.

### D1 — spaces and arbitration (contract: shell §2)

`interrupt` > `focus` > `glance` > `seed`, mapped onto the existing arbiter
priorities, with per-endpoint queues and no global ordering.

- Within a space, the newest request from the endpoint the wearer last
  touched wins; others wait in their own endpoint's queue (reported as
  `queued`, contract revision 7).
- A wearer dismiss (double-tap) holds that `documentId` out of `focus` for
  60 s unless it is a decision.
- Glance: one rotating line. Each endpoint owns at most one item; the line
  shows one item at a time at full width, rotating on a new token
  (proposed 8 s); a single item does not rotate. Rotation is an in-place
  text update. Open design question for D1: where the line sits (on the
  seed only, or also as a strip under `focus`).
- Verify: arbiter unit tests for every ordering rule; two mock endpoints on
  hardware contending for each space.

### D2 — wire revision 8 (contract: shell §4 discovery, §7)

Additive, behind one contract revision bump:

- `ui.event {documentId, kind, elementId?}` outbound to the owning endpoint
  only: open, page, dismiss.
- `ui.rendered.status` gains `deferred` (wearer preference or space rule)
  and `muted`.
- `ui.capabilities` gains spaces and their current owner (yours or other),
  the wearer's preference effect for this endpoint, and owned templates.
- Agent guide, tool schema export, and eval cases updated in the same
  change.

### D3 — agent templates (contract: shell §3)

- `ui.template.save` / `ui.template.delete` / `ui.template.result`, and the
  `{type: "template", name, data}` render form already reserved.
- Lint at save and again at render; a template that stops linting after a
  revision change is disabled and its owner told by name.
- Storage follows the correction-prompt pattern: app-private, a validated
  mirror in the selected shared folder as `workbench-hud-templates.json`
  (no secrets, no user content), and an invalid edit never replaces the
  last validated copy.
- Ownership `<endpoint>/<name>@<version>`; sharing across endpoints only by
  explicit promotion (owner decision). Limits: 32 templates per endpoint,
  8 KB each.
- No restore routing: nothing renders after a restart except the seed.

### D4 — wearer preferences (contract: shell §2)

A Tools-page section per endpoint: allowed spaces, quiet hours (interrupts
only), and mute. Phone-only, survives restarts, reaches agents only as its
effect (`deferred`, `muted`). Follows the phone UI/UX rules in `AGENTS.md`.

### D5 — catalog growth (contract: shell §5)

Local-only telemetry (component, template, and lint-code counts per
revision; no content or ids), promotion candidates listed on the Tools page,
and export of a candidate (body and params, no data) for owner review.
Promotions bump the contract revision and add goldens.

### D6 — legacy retirement (contract: shell §6)

Remove each inherited branch once its replacement ships:

| Legacy | Replacement |
|---|---|
| Hub soft-kiosk pulse page | The seed's capture label; a voice-level glance item if wanted |
| R1 gesture display beside the pulse | None (phone log only) |
| Agent-history selector and detail | A built-in `focus` template over the history index |
| Memo paging | Compiler paging |
| Queued-transcript tap actions | `decision.request` for real decisions; the rest retire |
| Double-tap "agent update" | Retired; agents offer refresh as a tap target |
| Direct `G2Connection` writers | Driver and arbiter only |

Gate: slice mode off must stay byte-for-byte until the Kokoro audio
validation and the C1 comparisons have a replacement baseline on the
shell. Agent HUD then becomes the default and persists across restarts.
Retirement of the audio pulse waits for the audio migration
(`GLASS_MIGRATION_PLAN.md`, LAST).

### D7 — the hold menu (contract: design system §6 v3.4, shell §4)

Hold is reserved for one shell-owned menu. D7 is a design slice first:
contextual menu (actions for the current surface) versus global quick menu
(jump to the seed, mute, a pinned agent), or both under one gesture.
Deliverable: two or three gallery mockups and a hardware probe of hold
latency, then an owner decision before any code. Agents may later add
items through `ui.capabilities`; they never claim the gesture.

### D8 — catalog and input carry-overs

- Multi-select as a Tier 3 `choice` variant (deferred from C).
- Remaining figures: `gauge`, `timeline`, `daystrip`, `qr` on the C2
  raster path.
- `bind` extended to `stat` values (A2UI alignment, approved after C2).

## Carried over from Phase C

- C1 item 1: the formal audio-test connect/disconnect preflight with
  Agent HUD on.
- C4d: a hosted-model eval baseline (costs money; owner-gated).
- Gateway server and multi-device routing stay out of D unless the owner
  pulls them in.

## Order

D0 → D1 → D2 (with D3's wire messages) → D3 → D4 → D5, with D7's design
work in parallel from the start. D6 retires each legacy branch as its
replacement lands, ending with Agent HUD as the default. D8 slots in where
the catalog needs it.

## Owner decisions (2026-12-20)

1. Glance widgets show on the home screen (the seed) only.
2. Agent HUD becomes the default and persists at the end of D1, and the
   legacy UI is removed (D6) — the owner asked for removal explicitly.
3. No automatic rotation between widgets: the wearer swipes through them on
   the home screen. Widgets belong to projects more than agents, so one
   agent may own several. A widget refreshes its own content at most every
   8 s.
4. D7 designs the contextual menu and the global quick menu together.
