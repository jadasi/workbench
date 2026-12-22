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

## Progress

| Slice | Status | Notes |
|---|---|---|
| D0 — the seed | Done in code (2026-12-20): text seed plus the direction-B raster seed (`rasterSeed`, on for G2, text seed is the fallback). Hardware hour skipped by owner decision (2026-12-22) | `seed.dart`, `g2_seed_plan.dart`, `homeSeedScene`, arbiter home builder, goldens in `test/glass/goldens/seed/` |
| D1 — spaces, arbitration, widgets | Done in code (2026-12-20); two-endpoint hardware check passed on build 233 (2026-12-22) | Arbiter rules, widgets, Agent HUD default on and persisted |
| D2 — wire revision 8 | Done (2026-12-20) | `space`, `ui.event`, `deferred`/`muted`, capabilities spaces; guide, schema, eval updated. `muted` is defined but produced only by D4 |
| D3 — agent templates | Done in code (2026-12-20) | Wire revision 9: `ui.template.save`/`delete`/`result`, `{type: "template"}` render form; registry, persistence, shared mirror, tools, eval, mock scenario `templates` |
| D4 — wearer preferences | Done in code (2026-12-20) | `hud_preferences.dart`, Tools-page section per endpoint, `muted` and quiet-hours `deferred`, capabilities effect |
| D5 — catalog growth | Done in code (2026-12-20) | `hud_telemetry.dart`, candidate list and export on the Tools page; promotion is an owner and code action (shell contract §5) |
| D6 — legacy retirement | Done in code (2026-12-20) | Glasses-side legacy UI removed; Agent HUD is the only glasses interface; see "Decisions made during D6" |
| D7 — hold menu | Done in code (2026-12-20) | Wire revision 12: `menuItems` (≤3, `low`/`med`), `ui.event` `menu`, `hold more` footer hint; global section Home only; 20 s timeout; owner hardware check passed on build 230 |
| D8 — catalog and input carry-overs | Done in code (2026-12-20) | Wire revision 10: `gauge`, `timeline`, `daystrip`, `qr`; multi-select `choice`; `bind` on `stat`. Hardware checked 2026-12-20: figures and multi-select good. Revision 11 removed `qr` (unscannable inside the lens) and added links that open on the phone |

### Owner hardware check of D1 two-endpoint contention on build 233 (2026-12-22)

The contend-a/contend-b two-endpoint run passed on a Pixel Fold
(Android 17 / API 37), a second device family outside the RedMagic
qualification. Both endpoints connected independently (endpoint A on
`127.0.0.1`, endpoint B on `127.0.0.2` — the distinct-IP-per-server rule
requires two loopback addresses, and both reach `adb reverse`). Alpha's
card and widget rendered; Beta's decision took the interrupt space and was
repainted on the glasses when the lenses connected (the `a7733e0` stale
repaint fix), `lint=0` throughout. The wearer answered "go" on the
glasses: `decision.response` reached only endpoint B with the request id
echoed, and a later dismiss of Alpha's card was reported as `ui.event` to
only endpoint A. No cross-endpoint traffic. The run also exposed two
device facts recorded elsewhere: the API 37 NNAPI STT abort gate (commit
`9fd9d34`) and the 30 s decision TTL counting from push time even while
the lenses were still connecting, which expired one decision before the
wearer could answer; the mock `MOCK_HUD_DECISION_TTL` knob covered the
rerun. The D0 hardware hour was skipped by owner decision.

### Owner hardware check of D8 (2026-12-20) and revision 11

The gauge, timeline, daystrip, and multi-select worked on the glasses
(Alpha and Beta picked and delivered). The owner rejected `qr`: a code
inside the lens cannot be scanned by the wearer or anyone else. Owner
direction: any link or external resource gets an "open on phone" option
that posts a phone notification whose tap opens the browser. Contract
revision 11 removes `qr` (component, encoder, painter, lint, tests) and adds
`url` on `list` items plus the `link {url, label?}` shorthand. Selecting a
link row posts the notification (channel "Links from glasses"); nothing
opens without the tap, only `https`/`http` addresses with a host and no
credentials are accepted (checked in Dart and again in Kotlin), and the
address and label are never logged. The owner still gets `ui.event` `open`.
Owner hardware check of build 229: selecting the link row posted the
notification, and tapping it opened the page in the phone browser.
Decisions 4 and 5 below describe the removed `qr` and are kept as history.

### Decisions made during D0 to D2 (owner asleep; review on return)

1. **Seed rendering (raster seed added, same day).** The seed is still the
   one compiled document in `seed.dart`; the G2 driver now renders it as the
   direction-B home screen. `g2_seed_plan.dart` recognizes the seed layout
   (document id `seed`, element `seed-status`), reads its live values back
   out of the compiled text, builds the live gallery scene `homeSeedScene`
   (new code beside `home_seed`; the static `home_seed` scene and every
   scene golden are unchanged, because the live scene adds the reach-hint
   text and the widget pager), and converts it with `g2PlanFromScene` like
   the decision frame. Gated by the new capability `rasterSeed` (on for G2);
   an unparseable layout, a non-first page, or a plan over a firmware limit
   falls back to the full-page text seed. The preview renderer takes the
   same path (`G2PreviewPath.seedFrame`), so previews match the glasses.
   Containers: 4 images (header mark, header status, hero time and counts,
   footer glyphs with the widget pager), 4 text (title, links, widget band,
   reach hint) plus the event capture: at the 4-image budget exactly.
   In-place behaviour, pinned by `test/glass/g2_seed_plan_test.dart`: the
   minute tick and agent/queue count changes repaint only the hero image;
   capture or ring changes rewrite only the links text; a battery change
   repaints the status strip and rewrites the links text; a widget swipe
   rewrites the widget text and repaints the footer pager. The shape key is
   identical across all of them, with or without a widget, glasses on or
   off. Decisions: (a) **home widgets render as text** in the two-row widget
   band (each element's text lines, a figure's text fallback), clipped to
   two rows with an ellipsis, not through the figure plan, which would need
   a fifth image container and a variable shape; figure widgets keep their
   text form on the home screen. (b) The reach hint sits in a text container
   right of the footer (the status strip stays constant-width: the battery
   label is measured as `000%` and shows `--%` when the glasses are off).
   (c) The link and microphone icons carry no state of their own; the text
   labels do (signal icon flips to the none glyph when the glasses are off).
   Seed goldens in `test/glass/goldens/seed/` were regenerated for the
   raster path. **Pending: the hardware hour**: raster seed on the glasses
   (stability of the 4-image page across minute ticks, swipe latency, hero
   legibility) before it is treated as qualified.
2. **Phone link** is the phone's Bluetooth radio being ready. **`n queued`**
   counts unanswered decisions: the one on the glasses plus any waiting.
3. **Reach hint.** With an agent connected the seed says `Say "Hey <name>"`,
   using the first configured agent name (the voice route is "hey" plus the
   agent name). With none connected it says `Say the wake word` and shows no
   name. The only fixed phrase in the app is the memo one, which is not the
   agent route.
4. **`space` lives on the document** (`doc.space`, like `priority`), and the
   flat tool form takes it as a top-level key. A decision is always
   `interrupt`; a `p0`/`p1` document with no `space` is `interrupt`; an
   explicit `focus` clamps priority to `p2`, so spaces never overlap.
5. **Preempted documents wait, not vanish.** A stronger space displacing a
   weaker document puts the weaker one back at the front of its endpoint's
   queue (it returns when the stronger one ends). The old arbiter dropped
   it. The queue also now advances before the fallback; before, a fallback
   document stranded everything queued.
6. **Last-interacted ties.** The newest request from the endpoint the wearer
   last touched takes the display from another endpoint's document of the
   same tier, except a pending decision. Without an interaction, equal tiers
   queue. Across endpoints the display picks strongest tier, then
   last-interacted endpoint, then oldest.
7. **Dismiss cool-down** applies to every non-decision document the wearer
   double-taps away (focus and interrupt), not agent `ui.clear`. A render in
   the window reports `deferred`.
8. **Widgets.** Three components and one home-screen page at most (checked by
   compiling the home screen), ids not starting `seed-`, 8 per endpoint, 24
   in total. Swipe down is next, swipe up previous, both wrap. Tap sends
   `ui.event open`. The home screen is the only place a widget shows;
   widget feedback is `deferred` until it shows, then `rendered`.
9. **`ui.event` kinds:** `open`, `page`, `dismiss`, `widget_focus`.
10. **Capabilities** `spaces` is a snapshot at `connection.ready` and on slice
    mode change, not re-sent on every space change. `preferences` and
    `templates` are fixed-shape placeholders.
11. **Every endpoint down** expires a decision on the glasses ("Decision ·
    expired", then the seed) and drops waiting decisions; one endpoint still
    up leaves them alone.
12. **Agent HUD** is on by default and persists (`agent_hud_enabled`). At
    startup it comes up even before the glasses connect; the seed appears
    when the link does. (The legacy branches this once referred to were removed
    in D6.)
13. **Eval.** Seven new golden cases (widgets, spaces, decision-not-widget);
    the scorer checks the requested space and widget limits.

### Decisions made during D3 to D5 (owner asleep; review on return)

1. **One revision bump for D3 to D5.** Contract revision 9 covers all wire
   changes: the template messages and render form, `muted` and quiet-hours
   `deferred` being produced, and the `preferences` and `templates` fields of
   `ui.capabilities` taking content (`templates.owned` entries became
   `{name, version, enabled}` objects, replacing the empty placeholder list).
2. **Template body form.** On the phone wire `body` is the document body in
   either nested `blocks` or the flat `root`/`components` form (the phone
   converts), plus optional `title`, `priority`, `space`, `ttl` defaults. The
   agent-facing tools use the flat form, so the agent never writes nested
   JSON. No `documentId`, `revision`, `dataModel`, or decisions.
3. **Agent contract stays three small tools:** `hud_template_save`,
   `hud_template_delete`, `hud_render_template` (the render form of a
   template is its own tool rather than extra optional fields on
   `hud_render`, whose `root`/`components` are required). The strict-mode
   optional-parameter cap is now checked per tool; the total across all
   seven tools is above the old 24-total figure, so a deployment that sends
   every tool in one strict request must re-verify the provider limit.
4. **Template identity.** Names are lower-case `[a-z][a-z0-9-]{0,31}` (also
   what makes the candidate file name safe), versions are 1 to 9999, a
   re-save of the same `name@version` replaces it, and a render without a
   version uses the highest one the endpoint owns. The 32-template limit
   counts distinct `name@version` entries. Params: at most 12, arrays of
   scalars at most 20 items, and every parameter is required or has a
   default (so a slot never resolves to nothing).
5. **Persistence key.** Templates and preferences are keyed by the
   endpoint's stable configured id, never the router token or an address.
   Editing an endpoint keeps its templates; removing it from the saved
   configuration prunes them (never at startup, where an empty
   configuration is a pending restore).
6. **Disabled, not lost.** A loaded or saved template that fails the
   re-validation is kept and marked disabled; the shared file is invalid
   only for structural faults (names, limits, params schema, slot grammar,
   size), never for lint or wire-parse failures, so a renderer change cannot
   cause a restore to discard templates. The injectable check seam in
   `HudTemplateRegistry` is what the tests use to simulate a revision change.
7. **Shared storage needs two Android channel methods** (`readHudDocument`,
   `writeHudDocument`) restricted to the exact names
   `workbench-hud-templates.json` and
   `workbench-template-candidate-<slug>.json`, JSON with `version: 1`, at
   most 2.6 million characters. The Kotlin compiles
   (`./gradlew :app:compileDebugKotlin`, no APK built), but the
   shared-folder flow has not run on a device: run it once (choose a folder,
   save a template, check the mirror file, delete the app-private copy,
   restart) before relying on the mirror.
8. **Preferences semantics.** Mute and a disallowed space report `muted`;
   quiet hours report `deferred` and only `interrupt` shows during them.
   A decision is always allowed. Nothing is queued or replayed after a
   preference lifts, and a hidden document does not use up its revision.
   Preferences also act on what is already showing: on a setting change
   and on a 30 s check while the HUD is on, the router removes the
   endpoint's non-decision documents (current, queued, widgets) that may no
   longer show, via the agent-clear path (no cool-down, no `ui.event`),
   tells the agent `muted`/`deferred` per id and forgets its revision. The
   check also re-sends capabilities when an endpoint's effect changed, so a
   quiet-hours boundary is announced within 30 s. A quiet-hours end
   restores nothing: agents send again.
9. **Telemetry keys** (see shell contract §5): by template name only, per
   contract revision, so a revision bump restarts candidate counting.
10. **Save and delete work with slice mode off** (they only touch storage);
    render does not.
11. **Eval.** Five `template` golden cases (two saves, three renders) with
    the saved template carried in the case; the scorer checks the same
    parse and lint path the phone uses.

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
- Glance: home-screen widgets (owner decision 2026-12-20, superseding the
  earlier rotating line): the seed shows one widget at a time, the wearer
  swipes between them, a widget refreshes at most every 8 s, and any
  endpoint may own several (8 per endpoint, 24 in total). Widgets show on
  the home screen only.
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

STATUS: done in code (2026-12-20), by explicit owner request ("please remove
legacy UI"). Each inherited glasses branch was removed:

| Legacy | Outcome |
|---|---|
| Hub soft-kiosk pulse page | Removed (pulse writer, visualizer page, gesture label). The seed carries capture state |
| R1 gesture display beside the pulse | Removed; gesture input still feeds the HUD |
| Agent-history selector and detail | Removed with check-ins and selected-agent Listen Mode. History stays on the phone; a built-in `focus` template is a follow-up |
| Memo paging and memo page | Removed. Memo finishes by five-second silence, disconnect, or the phone Finish memo button (D6 follow-up) |
| Queued-transcript tap actions | Removed, including tap-to-prioritize correction |
| Double-tap "agent update" | Removed |
| `Saved:`/`Sent:`/`Received:` glasses status pages (`GlassesStatusQueue`) | Removed. Acknowledgement contract unchanged; status shows in the Messages tab |
| Direct `G2Connection` writers (`sendText`, `clearText`, `showMemo`, test drawing, test detail thumb) | Removed with their encoders and tests |

#### Decisions made during D6 (owner asleep; review on return)

1. **The old gate is superseded.** The D6 plan said slice mode off must stay
   byte-for-byte until the Kokoro audio validation and the C1 comparisons had a
   shell baseline. The owner's explicit removal request overrides it. The new
   baseline: Agent HUD on shows the seed (and agent documents), off is a blank
   page. The Kokoro skill never asserted glasses display text, so its pass
   criteria did not change; the operator records which state was active (the
   runner does not read the HUD marker).
2. **Agent HUD off means blank.** The switch (Tools, Glasses display) stays,
   default on and persisted. Off tears down the runtime and leaves the
   glasses on a blank full-height text page (built with the rebuild command,
   because the startup create is accepted once per page session). It does not
   leave the EvenHub page: an app page session is what the audio stream and
   page recovery were built around. Hardware confirmation that audio streams
   with the blank page (rather than the old pulse page) is pending; the HUD's
   own full-page pages already run with audio on.
3. **The resting page is blank, not the pulse page.** Page exit, startup,
   restore after a firmware exit, and HUD off all land on it.
4. **Unreachable hooks removed (follow-up, 2026-12-20).** D6 first kept
   `requestAgentSummary`, `requestLastSentAgentSummary`, and the pipeline's
   collected-transcript and selected-agent VAD-mode hooks. They were deleted
   afterward with their tests and the Android summary validator tool. What
   stays: `routeTranscriptToSelectedAgent` (the phone Messages tab still sends
   a chosen agent's message through it), `correctCollectedTranscriptPreview`
   (phone Correct-and-send), inbound `summary.result` parsing, and
   `isLiveTranscriptCorrectionEligible`'s `explicitlyTargeted` parameter
   (tested; now always false in the pipeline). A re-exposed agent capability
   should be rebuilt against the wire contract, not revived from history.
5. **Kokoro stress case re-based.** The `continuous_agent_menu_stress` case
   opened the removed selector. It is now `continuous_five_minute_stress`:
   same five-minute speech, requiring continued G2 audio and capture markers
   after playback starts and no Android crash marker. The debug intents that
   opened the selector and sending fixtures were removed from the Android
   activity; the gesture-simulation intent that feeds the HUD stays.
6. **Messages-tab status, not glasses.** `Sending`/`Sent`/`Saved` still follow
   the acknowledgement contract (`TranscriptPreviewStatus`); only the glasses
   rendering of them is gone. AGENTS.md was rewritten to match.
7. **Phone legacy panels stay.** `home_page.dart` and
   `home_history_panel.dart` are untouched except for removing the manual
   text box and test buttons from the glasses-display tools card and
   renaming the diagnostics line (`Glasses page`, no pulse count).

#### Follow-ups from D6

Done (2026-12-20):

- Manual memo finish: an outlined **Finish memo** button with a one-line
  status on the phone Home tab, shown only while a memo is active, calling the
  memo service's existing finalize path (reason `phone_finish`).
- Removed the unreachable selected-agent, summary-request, and
  collected-transcript hooks (see decision 4).
- Docs updated: `LOCAL_AUDIO_PIPELINE.md`, `GEMMA_TRANSCRIPT_CORRECTION.md`,
  `VOICE_MEMO.md`, `VOICE_WEBSOCKET.md`, and the Kokoro log contract no longer
  describe Listen Mode or the one-second endpoint.

Open:

- A built-in `focus` template over the history index (the re-expressed
  agent-history selector).
- A minimal "Sent" confirmation as an agent/seed widget. It was not added: a
  seed hint needs a wire-visible acknowledgement signal and a new design
  decision, and the owner did not ask for one.
- A HUD-driven stress action for the Kokoro suite (for example a mock-server
  document pushed 15 s into playback).
- Retire or shrink the phone-side `home_history_panel.dart` and related
  `home_page.dart` presentation.
- `TranscriptCorrectionSupervisor.prioritize(segmentId)` has no app caller now
  that tap-to-prioritize is gone (its coordinator wrapper was removed); only
  its supervisor test uses it. Left for a focused correction-supervisor change.
- Physical validation: blank-page resting state with audio streaming, HUD
  off/on cycling, reconnect, and firmware page-exit recovery.

### D7 — the hold menu (contract: design system §6 v3.4, shell §4)

STATUS: done in code (2026-12-20, contract revision 12) from the owner's
answers; see `HOLD_MENU_DESIGN.md` "Built". Original proposal:
`HOLD_MENU_DESIGN.md` (one hold gesture, one list with a contextual section
and a global quick-menu section; agents contribute at most three
phone-validated `menuItems` per surface, selection emits `ui.event` kind
`menu` to the owning endpoint only; decisions are unaffected). Mockups:
`hold_menu_global`, `hold_menu_contextual`, `hold_menu_sheet` in the scene
gallery. Remaining before code: owner decision on the open questions, and a
hardware probe of hold latency and ring holds. Agents never claim the
gesture.

### D8 — catalog and input carry-overs

Done in code, 2026-12-20 (contract revision 10). Fixed-floor contracts
extended: wire, catalog, decisions, tokens and lint, agent contract.

- Multi-select as a Tier 3 `choice` variant (deferred from C):
  `multiple`, `minSelected`, `maxSelected`, `checkedOptionIds`; tap
  toggles, swipe moves focus, a final `Done` row submits; the answer is
  `choiceIds`.
- Remaining figures: `gauge`, `timeline`, `daystrip`, `qr` on the C2
  raster path (painters in `hud_figure_catalog_raster.dart`, encoder in
  `qr_encoder.dart`).
- `bind` extended to `stat` values (A2UI alignment, approved after C2):
  `GlassDriver.updateFigureValue`, one image repaint.

### Decisions made during D8 (owner asleep; review on return)

1. **One revision bump (9 to 10)** covers the four figures, multi-select, the
   `choiceIds` response field, and `bind` on `stat`.
2. **Number units are the agent's.** `timeline` `t` and `window` are plain
   numbers in any unit the agent picks, and the window's end labels
   (`startLabel`, `endLabel`) are strings the agent formats, so the phone
   never touches a time zone. `daystrip` is the exception: it is a day, so it
   takes hours of the day (0 to 24, fractions allowed) and labels its axis
   itself. Events or blocks outside their window or range are rejected,
   not clipped, so an agent finds out.
3. **Gauge** is a horizontal track, not a dial: the same marks as a bar, far
   cheaper to read at 11 px type. Thresholds are ticks, and reaching the last
   one adds the warning icon, so the state is never brightness alone. A value
   outside the range draws clamped.
4. **QR polarity.** The code is drawn as a lit field with unlit dark modules
   (scanners expect dark on light), at the largest whole-pixel module size
   (at least 2 px) that fits 128 px; the quiet zone is 4 modules, shrinking to
   2 before a module would drop below 2 px. It is the one deliberate filled
   figure, inside the lit-pixel budget (about 8 %). Not yet tried on
   hardware: whether a phone camera can read the glasses at all, and whether
   the inverted polarity is better, are open hardware questions. The encoder
   (byte mode, level M, versions 1 to 10, 213 bytes) matches an independent
   encoder module for module. The reference encoder pads a byte-aligned
   stream with a spurious zero byte, so the vectors were generated with that
   one line fixed and the standard padding is pinned by the published
   Reed-Solomon vector.
5. **`qr` has no label.** Words are firmware text (the channel rule): the
   agent puts a `text` beside it in a `row`. The planner gives a QR one
   square 128 px container however wide its cell is.
6. **Multi-select has no risk.** It is a `choice` variant; a `choice` has no
   `risk` and a `confirm` is never multiple, so a high-risk multi-select is
   unrepresentable rather than linted. It needs a `decisionId`.
7. **Checkboxes are raster, in the cursor column.** A toggle and a focus move
   each repaint the cursor image only. Text drivers show `●`/`○`. The
   footer reads `tap select` (toggle or submit). The `Done` row label says
   `Done (pick N more)` while below `minSelected`.
8. **Response shape.** A multi-select `decision.response` carries `choiceIds`
   (option order) with an empty `choiceId` and `confirmed: false`. A single
   answer never carries `choiceIds`.
9. **Stat bind.** A bound stat may omit its static `value`. A data patch
   reaches the driver as `updateFigureValue`, never a rebuild; a new value
   whose text fallback no longer fits its row is a rejected-update warning.
   Other figures stay unpatchable.
10. **Eval.** 16 new golden cases in five intents (`range-gauge`,
    `time-axis`, `scan-code`, `multi-select`, `live-stat`). Revision 11
    replaced the three `scan-code` cases with `open-link`.
11. **Not done:** new scene-gallery entries and goldens for the four
    figures and the multi-select frame (the owner approved the existing
    goldens, which do not change); a hardware run.

## Carried over from Phase C

- C1 item 1: the formal audio-test connect/disconnect preflight with
  Agent HUD on. Skipped by owner decision (2026-12-22).
- C4d: a hosted-model eval baseline (costs money; owner-gated). Skipped
  by owner decision (2026-12-22).
- Gateway server and multi-device routing stay out of D unless the owner
  pulls them in.

## Order

D0 → D1 → D2 (with D3's wire messages) → D3 → D4 → D5, with D7's design
work in parallel from the start. D6 retired the legacy glasses interface (the
Agent HUD is the default and the only glasses UI). D8 slots in where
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
