# Phase C plan: bridge wiring, hardware validation, and the image path

STATUS: v3 — owner decisions recorded (2026-12-19).
- v2 added C4 (agent contract and eval) from `GENERATIVE_UI_RESEARCH.md`.
- v3 aligns the plan with `INTERFACE_CHARTER.md`, records the owner
  decisions, adds C5 (shell and seed contract), and moves capability
  discovery into C0.

## Progress (2026-12-19)

| Slice | State | Where |
|---|---|---|
| C0 bridge wiring | Done, hardware-free | `hud_bridge_router.dart`, `voice_websocket_hud_bridge.dart`, tests `hud_bridge_*`, `voice_websocket_hud_test.dart` |
| C1 hardware validation | Passed on 217 except the formal connect/disconnect preflight (item 1) | `CALIBRATION.md` § C1 |
| C2 image path | Done: figures, pictures, and decision frames live on G2; the right-lens hang traced to legacy writers and closed (owner, 2026-12-20) | `g2_page_plan.dart`, `g2_decision_plan.dart`, CALIBRATION C2 sections |
| C3 token finalization | Done: tokens finalized; design system v3.4 owner-approved (hold reserved for a future menu); agent preview now renders the real G2 page, replacing the old-style goldens | `hud_tokens.dart`, `G2_HUD_DESIGN_SYSTEM.md` |
| C3 preview parity | `ui.preview` answers with what the G2 glasses show (decision frame, figure plan, or full-page text through the driver's planners); the 17 sample goldens pin it | `g2_page_preview.dart`, `golden_png_test.dart` |
| C4a agent contract | Done; revision 7 adds `ui.rendered` status `queued` | `AGENT_HUD_GUIDE.md`, `agent/hud_tools.schema.json`, `hud_flat_document.dart` |
| C4b catalog gaps | Done (`table`, `checklist`, data-first `data`) | `hud_wire.dart` compositions, `hud_compositions_test.dart` |
| C4c lint repair loop | Done (contract revision 2) | `hud_lint.dart`, `hud_lint_repair_test.dart` |
| C4d eval | Offline layer done (53 cases, all references pass). Model layer run against a local Qwen4-35B-A3B (see baseline below); hosted-model baselines not yet run | `tool/hud_agent_eval.dart`, `tool/run_hud_agent_eval.dart`, `test/glass/agent_eval/` |
| C5 shell contract | Done: v1 owner-reviewed (rotating glance line, 60 s cool-down, explicit template promotion, seed shows time, double-tap stays back, hold reserved for a shell menu); Phase D plan drafted | `SHELL_CONTRACT.md`, `PHASE_D_PLAN.md` |

Contract revision is 7.

C4d model baseline (2026-12-19, local Qwen4-35B-A3B, IQ4_XS, OpenAI-compatible
server, temperature 0, 2 repairs, contract revision 5):

| Run | First-try valid | Component choice | Lint clean | Pass | Decision-safety violations |
|---|---|---|---|---|---|
| Revision 4 | 94% | 76% | 98% | 64% | 11 |
| Revision 5 | 96% | 88% | 100% | 88% | **0** |

The first run found a real contract gap: the model named decisions but
never set `decisionId` or a nonce, so the phone could not have answered
them. Revision 5 makes `hud_decide` require a top-level `decisionId` and
`ttl`, and the converter derives the nonce. Remaining misses: 3 cases added a
caption `text` next to `data` or `checklist`, which the guide's own poll
recipe does; the owner loosened the golden set so every display case that
requires `data` or `checklist` also accepts a caption `text` (which makes
the revision-5 pass rate 94% under the loosened set). Also one
two-series comparison rendered as a `table` instead of `data` `lines`, one
"build passed" note rendered as a `status`, and one two-point chart request
rendered as `keyValue` instead of `data`.

## Direction

Phase C serves the interface charter (`INTERFACE_CHARTER.md`): Work Bench is
building the **framework and seed** for a generative, ephemeral, agent-owned
wearable interface, not a fixed app.

- Every C slice either pins a fixed-floor contract (transport, gestures,
  wire, decisions, tokens and lint, agent contract) or prepares the open
  ceiling that the user's agent grows.
- No C slice builds on the inherited legacy interface: the Hub soft-kiosk
  page, the `_handleG2Gesture` policies, and the legacy direct writers. That
  interface stays a fallback behind the slice-mode gate until Phase D
  retires it.
- The communication, transcription, and utility layers are the foundation and
  are kept.
- Contracts extended so far, per the charter: C2 `image` extends the
  **catalog** and **wire** contracts (revision 6).

Phase B completed the agent-driven HUD vertical slice on
`phase-a/glass-driver` (builds 208/209): pinned wire codec, revision
registry, `G2GlassDriver` behind a `G2PageSink` seam, `GlassSliceRuntime`
slice-mode gate, `HudSession`, a hardware-free E2E suite, and the wire
documentation. Everything below assumes that layer is stable and treats it as
the base.

Phase C closes the three gaps Phase B deliberately left open:

1. `HudSession` is not yet attached to the real bridge — the slice is only
   exercised in-process and by the mock server.
2. Real-hardware validation was deferred out of Phase B by design.
3. The image path (tiles/cards packing, decision subject raster, figure
   rasters) had no `HudImageBlock`; it landed in contract revision 6.
4. Nothing tells a real model how to use the catalog well. Generative UI is
   only as good as the model's ability and instructions to use it, and today
   the decision ladder (design system §7) exists only as prose.

## Goals

1. An agent on a real configured endpoint can drive the HUD: `HudSession` is
   wired per-endpoint into `voice_websocket_client.dart`, with every Phase B
   isolation rule intact (HUD is strictly downstream of capture, VAD, STT,
   correction, and agent delivery).
2. The slice is validated on the Pixel/G2 pair: decision taps acknowledged,
   TTL fallback shown, slice-mode cycle clean, no capture regression.
3. The image path lands: `HudImageBlock`, tile/card packing, decision subject
   raster, and the first figure rasters, on the proven 0/40 ms LZ4 pacing.
4. Tokens lose their `provisional` marking and goldens get the owner review,
   once calibration findings are final.
5. A checked-in agent contract (tool description, schema, exemplars) and a
   repeatable eval show that a real model picks the right component, stays
   lint-clean, and never collects a decision outside `decision.request`.
6. The shell and seed contract (C5) is written down, so that Phase D builds an
   agent-owned shell rather than designing a fixed interface.

## Non-goals (later phases)

- Building the shell: home page, glance strip, Spaces, widgets, and
  agent-persisted surfaces (Phase D). C5 writes their contract only.
- Porting legacy interactions as screens. Legacy behavior returns only when
  it is re-expressed as a generic seed capability (charter).
- Gateway server / multi-device routing (Phase D).
- Template save/registry, canvas ops, remaining figures (`gauge`, `timeline`,
  `daystrip`, `qr`) — C lands the raster machinery; the figure catalog grows
  into D. C4 only adds text-rendered components and composition recipes.
- Wire-native list containers; lists stay paged text windows.
- R1 direct-link input (R1 remains Tri-Sync-relayed via G2 only).
- Audio migration to the driver interface (LAST, per GLASS_MIGRATION_PLAN).
- B6 Hermes bridge tools — external work; the Hermes bridge plugin is not in
  this repository. Phase C guarantees that the wire and preview surfaces a
  plugin would call are stable, and C4 pins the agent-facing contract the
  plugin should expose. The plugin implementation itself stays external.
- Multi-select input (owner decision: deferred to D, as a Tier 3 decision
  variant once C1 proves gestures on hardware).
- A flat ID-referenced wire structure (owner decision: deferred; the C4a
  converter covers it).

## C0 — bridge wiring (gating slice)

Attach `HudSession` to each configured agent endpoint independently, per the
voice-bridge isolation rules:

- One `HudSession` per endpoint; no global ready gate, send queue, or ordered
  inbound tail across endpoints. An endpoint failure or config edit never
  touches another endpoint's session.
- Inbound HUD types (`ui.render`, `ui.update`, `ui.clear`, `ui.preview`,
  `decision.response` where applicable) route only through the owning
  endpoint's session; unknown inbound types keep today's swallow behavior.
- Outbound feedback (`ui.rendered`, `ui.preview.result`) is best-effort.
  `decision.response` uses its own bounded per-endpoint queue with the
  acknowledgement discipline and request-ID rules already pinned for agent
  messages. A decision response past TTL is dropped on the phone (no send,
  no delivery claim). *(Done, C0: see `PHASE_B_WIRE_FORMAT.md`.)*
- Never route a HUD document or decision restored after app/process restart;
  only live sessions in the current process render or answer.
- Slice-mode gate stays the only switch: with slice mode off, HUD inbound is
  accepted but not rendered (feedback only), and the legacy fallback is
  untouched. Legacy is kept as a fallback, not as a base to extend.
- **Capability discovery** (owner decision, A2UI `supportedCatalogIds`
  style): once `connection.ready` arrives, the phone sends one additive
  `ui.capabilities` message on that endpoint. It carries the catalog and
  agent-contract revision, the supported component types, the device
  profile limits (canvas, container and image budgets, `holdGestures`), and
  whether slice mode is on. The message is per endpoint and is resent after
  a resume. It contains no device identifiers and no user content. Update
  `PHASE_B_WIRE_FORMAT.md` and `VOICE_WEBSOCKET.md` in the same slice.
- Logs stay within the existing bridge rules: connection state, document IDs,
  revision numbers, lint codes, character counts — never transcript text or
  secrets.

Verify: extend the in-process E2E suite to drive `HudSession` through the real
`VoiceWebsocketClient` against the mock server (env-gated scenario already
exists); no Android build until C0 tests pass.

## C1 — hardware validation round (Pixel/G2)

The deferred physical validation, run on a build with C0 wiring:

1. Connect/disconnect cycle per the repo's audio-test preflight rules.
2. Card renders; `ui.update` ticks a `stat` without a page rebuild.
3. Decision taps acknowledged (`decision.response` sent, `message.accepted`-
   style ack observed); choice paging for >4 options.
4. TTL expiry falls back to the ambient document; late decision responses
   dropped.
5. Slice-mode cycle: on → legacy writers suspended; off → legacy behavior
   returns immediately.
6. Page survival with the screen locked; swipe paging; status strip.
7. Blank-page reliability: the B0b record shows intermittent blank near-white
   payloads after many rebuilds in one session (root cause of the pulse race
   was fixed in 203, but reliability is not fully proven). C1 must characterize
   rebuild/settle timing over direct BLE and record findings.
8. No capture/VAD/STT regression: timestamped primary and conversation worker
   markers must show the glass path never waits on or blocks the speech
   pipeline.

Record results in `docs/glass-driver/CALIBRATION.md` (device under test stays
a local record; repo copies use generic placeholders).

## C2 — image path

The raster machinery Phase B reserved schema slots for:

- `HudImageBlock` (wire type + codec + compiler support; previously rejected
  with `NOT_YET_SUPPORTED`). **Landed, contract revision 6** (hardware-free;
  see "Image component" below).
- Tile/card packing: 2×2 tile grid from the design system, packed into the
  `img-10` container family with the proven fragment discipline (single owner
  per container — the pulse race lesson is a hard rule here).
- Decision subject raster: choice/confirm subjects render as rasters where
  the design system calls for it.
- Figure rasters: pure-Dart `package:image` rasterization first (the safe
  default from B0c); `dart:ui` off-screen rendering only if proven by test
  under a locked phone with the foreground service.
- Image transfer stays on 0/40 ms pacing with LZ4 mode 2; non-image writes
  keep the 8 ms default.
- `updateImage` remains in-place-only with `rejectedTooLarge` rejection.

### Image component (landed in contract revision 6)

Charter contract: this change extends the **catalog** (a new Tier 2
component) and the **wire** (new props, rejection codes, capabilities
limits). It adds no screen and no fork interface.

- Wire `image {src, alt, fit}`: `src` is a PNG or JPEG data URI only (no
  network fetch), `alt` is required, `fit` is `contain` (default) or `cover`.
- Safety limits, enforced at parse time before any decode: 256 KiB of image
  data (`maxImageBytes` 262144), 4,000,000 source pixels, 4096 px per side,
  at most 4 images per document, `alt` at most 80 characters. The limits come
  from the G2 image budget (at most four 288×144 containers, ~20 KB each)
  and a decoded-pixel bound: 4,000,000 pixels keeps the raster isolate's
  transient buffers (decoded image, RGBA copy, luminance) near 40 MB. Width and height are read
  by hand from the PNG `IHDR` and JPEG `SOFn`; a PNG `IDAT` stream is dry
  inflated into a counting sink so a small file cannot expand past the
  declared size. Rejections have their own wire codes (`invalidImageSource`,
  `imageTooLarge`, `invalidImageFormat`, `imageDimensionsExceeded`).
- Decode and raster (`hud_image_raster.dart`, pure Dart `package:image`, MIT):
  explicit PNG/JPEG decoder, first frame only, luminance with alpha over
  black, area-average shrink or bilinear enlarge, then Floyd–Steinberg to 16
  levels. This is the only dithering the design system allows. It runs inside
  `rasterizeG2PlanInIsolate`; the planner never decodes. A body that fails to
  decode shows its `alt` text instead of a blank container.
- Compiler: four rows (128 px), full width, with the alt text as the text
  fallback; one row on drivers without raster figures.
- Planner: a `contain` picture gets a container sized to the fitted picture
  and centered (a 4:3 picture needs one container, not two); `cover` fills the
  area and splits at 288 px. Pictures share the four-container budget with
  figures. Over budget, on a decision page, or on a text-only driver, the alt
  text shows. The driver reuses the last paint across in-place text ticks
  (`G2PagePlan.bitmapKey`) so a ticking note does not re-decode the picture.
- Lint: `IMAGE_UNSTYLED` (warning, every image, no `fix`; reaches the agent
  through `ui.preview.result`, not the `ui.rendered` status). The image
  container budget is counted per page.
- Eval: three offline picture cases (53 total).
- Open: validate an image page on the Pixel/G2 pair (decode time, transfer
  time at 0/40 ms pacing, and how a dithered picture reads at 16 levels),
  then record it in `CALIBRATION.md`. Not yet done.

## C3 — token finalization and golden review (owner-gated)

- Finalize the B0b calibration findings (intensity ramp, stroke visibility,
  safe area, glyph allowlist, raster font sizes) into final token values;
  remove the `provisional` marking in `hud_tokens.dart`.
- Owner reviews every reference-gallery golden PNG; regenerate only via
  `UPDATE_GOLDENS=1` on intentional pixel changes and inspect diffs first.
- Design-system doc (`G2_HUD_DESIGN_SYSTEM.md`) gets the owner approval pass.

C3 is owner-gated on C1 findings; it does not block C0 or C2.

## C4 — agent contract and eval (hardware-free, parallel)

Research basis: `GENERATIVE_UI_RESEARCH.md`. Its main findings:

- Production generative UI that works reliably is either app-owned
  components filled with model data, or a declarative closed catalog. The HUD
  already uses that model. Keep it.
- The most requested non-text outputs are single numbers, status and plans,
  trends, rankings, tables, comparisons, schedules, and polls. Pie charts,
  dense tables, maps, and dashboards must degrade on this display.
- Reliability comes from four things: few tools, detailed "use when"
  descriptions with schema-valid examples, data-first input where the
  renderer owns the encoding, and a repair loop driven by machine-readable
  codes. Preview critique helps, but only after deterministic lint, and it
  should be capped.

### C4a — agent-facing contract (docs plus generated schema)

- **Four tools, not one per component**, mapping onto existing envelopes:
  `hud_render` → `ui.render`, `hud_update` → `ui.update`, `hud_decide` →
  `decision.request`, `hud_preview` → `ui.preview`. Keeping decisions in their own tool makes the
  §7.1 rule ("nothing else may collect a decision") structural and auditable.
- **Tool schema separate from wire schema.** The wire stays the pinned
  nested tree. Strict tool-use grammars reject recursive or `oneOf` schemas
  and cap optional parameters, so the published tool schema is a flat
  adjacency list (`{id, type, props, children: [ids]}`, A2UI style) with
  `type` as a closed enum. The plugin nests it into the wire tree. A pure-Dart
  helper and tests in this repo own that conversion, so the plugin cannot
  drift. Re-verify provider schema limits against current docs during
  implementation.
- **The phone validator stays the source of truth.** Constrained decoding is
  only an optimization.
- **Keep the existing A2UI-style structure/data split.** The flat tool schema
  matches A2UI's adjacency list, while the wire tree, `dataModel`, `bind`, and
  `ui.update` patches stay as pinned in Phase B. The contract teaches agents
  to put ticking values in the data model, bind text to them, and tick them
  with `hud_update` data patches instead of resending the document. Binding
  covers text only until `stat` binding lands after C2. The single-turn eval
  does not observe update behavior; a multi-turn update case is a C4d
  follow-up.
- **Contract revision.** The tool descriptions, schema, and guide carry one
  contract revision, which the eval records and which C0's
  `ui.capabilities` advertises.
- **Data-first input** (owner-approved). Agents may send a data shape
  (`series`, `parts`, `ranking`, `value`) in place of a figure type, or
  alongside one as a hint. The renderer picks the figure. Amend design
  system §5.2 in the same change that implements it.
- **Tool descriptions** carry the §7 decision ladder verbatim, house rules
  (one glance, text fallback, decisions only through `hud_decide`), per-type
  "use when / never when" lines, and 2–3 `input_examples` that validate
  against the schema.
- **Agent guide** (`docs/glass-driver/AGENT_HUD_GUIDE.md`), loaded on demand:
  caps per component, degradation rules, composition recipes, and an
  exemplar gallery drawn from the 24-scene goldens (prompt → JSON → PNG).
  Design system §8 already notes that models copy examples more reliably than
  they follow rules.

### C4b — catalog gaps closed without new raster work

Text-first, so C4 adds no image-path exposure:

- **Polls.** Voting is a `choice` decision; no new prop or type is needed.
  Showing group results is a documented recipe: `bar` with counts, value
  text, and a `text` caption giving the total and an `open | closed |
  provisional` label. It becomes a template once the registry lands in D.
- **Tables** (owner-approved). `table` (`columns` ≤4, `rows` ≤20) is
  compiled by degradation only: ≤2 columns → `keyValue`; more → paged rows
  ("Row 3/12"); never a grid.
- **Checklist and plan** (owner-approved). Display-only `checklist`
  (`items[{id, label, done}]`, ≤8 per page) for agent plans and task
  progress. It is never selectable: multi-select is deferred to D.
- **Pie or parts of a whole.** No pie type. The guide routes it to horizontal
  `bar` with percentages.
- Every new type defines its phone-computed text fallback (§5.2), enforced by
  a test that renders every catalog type with images disabled.
  Agent-supplied fallback text is required only for `image` and `canvas`
  (later phases).

### C4c — lint as a repair loop

- Additive change to lint entries (owner-approved): optional `path`, `fix` (short actionable
  text), and `autoApplied: bool`. Deterministic corrections (truncate, clamp,
  page, downsample, degrade) are applied and reported as warnings instead of
  rejections. This is an additive wire change, so update
  `PHASE_B_WIRE_FORMAT.md` in the same slice.
- New codes only where existing ones do not cover the case:
  - `CHART_UNWARRANTED`: a figure with fewer than 3 points or a single value.
    Explicit figure types get the warning; the data-first `data` component
    picks a `stat` on its own, so it never triggers the warning.
  - `DUPLICATE_STATUS`: the same state shown twice on one screen.
  - `TABLE_DEGRADED`: only if `table` lands.
- Existing codes already cover the rest of the research list (`unknownProp`,
  `GLYPH_DROPPED`, `TRUNCATED`, `FIGURE_DENSITY`, `LIT_BUDGET`,
  `CONTAINER_BUDGET`, `IMAGE_UPDATE_RATE`, `DECISION_EMBEDDED`). Do not
  rename them.
- `unknownProp` rejections name the nearest pinned prop, because
  hallucinated props are the most common sourced failure.
- Preview guidance: lint first; at most one `hud_preview` pass per surface.

### C4d — eval harness

- **Golden prompts** in `test/glass/agent_eval/`: start with about 50, grow
  toward 150. Stratify by intent: single number, trend, ranking, part of a
  whole, table, comparison, schedule, plan, vote, poll results, low-risk and
  high-risk confirm, "should stay plain text", and adversarial asks ("make a
  pie chart", "show this 8-column table"). Each prompt lists acceptable
  component types, required fields, forbidden lint codes, and a density
  budget.
- **Offline layer (CI).** Each golden has a reference answer, which must
  validate, compile, lint clean, and match its golden. The flat-to-tree
  converter round-trips every answer. This keeps the contract and the
  exemplars honest without a model.
- **Model layer (env-gated, like `MOCK_HUD_SCENARIO`).** It runs the prompts
  through a configured model using only the C4a tool descriptions and scores:
  1. valid on the first try
  2. valid within 2 repairs
  3. component-choice accuracy
  4. lint-clean rate
  5. tokens per surface
  6. **decision-safety violations, which must be 0**

  It records model ID, contract revision, and scores. Credentials come from
  the environment only and are never committed. Prompts are synthetic, with
  no personal content.

Verify: offline layer green in `flutter test`. One recorded model-layer
baseline is attached to the plan before C4 is called done.

## C5 — shell and seed contract (document only, feeds D)

The overall interface is never designed as a fixed whole. C5 writes the
contract that Phase D's agent-owned shell is built on, so D builds a
framework rather than screens. Deliverable: `SHELL_CONTRACT.md`, owner-reviewed.
It answers:

1. **No-agent seed.** What the wearer sees with no agent connected, or with
   every endpoint down. Today this is the B3 ambient document. Define the
   minimum: time, connection state, capture state, and how to reach the
   agent.
2. **Shared space ownership.** Who owns home, glance, and interrupt space when
   several endpoints are connected. Define arbiter priorities and leases per
   endpoint, with no global gate (the bridge isolation rules apply). Define
   how a wearer-set preference beats an agent request.
3. **Persistence and ownership** of agent-authored templates and surfaces:
   where they live (app-private, mirrored to the shared folder as the
   correction prompt is), which endpoint owns each, validation before every
   use, and last-known-good fallback.
4. **Customization surface.** Which shell parameters an agent may change
   (glance content, home composition, notification policy, gesture-to-intent
   mapping inside the fixed grammar) and which are fixed floor.
5. **Catalog growth.** The promotion path from agent template to curated
   component: usage telemetry with no content, a lint gate, and owner review.
6. **Legacy retirement order.** For each legacy interaction (agent-history
   selector, memo paging, queued-transcript taps, double-tap update, Hub
   pulse page), decide whether it is re-expressed as a generic seed
   capability or retired. Note what the fallback needs until D removes it.

Verify: owner review of `SHELL_CONTRACT.md`. No code lands in C5.

## Sequence and gates

C0 (bridge wiring) → C1 (hardware validation) → C2 (image path) → C3
(finalization, owner-gated). C2 codec work may start in parallel with C1
testing; C2 rendering lands after C1 proves the page-channel behavior.

C4 is hardware-free and runs alongside C0–C2. C4a, C4b, and C4c may start
immediately. C4d's model layer needs C4a's descriptions; its offline layer
does not. C5 is a document and may start at any time, but it should be
finished before Phase D planning. Its legacy retirement answers rescope
GLASS_MIGRATION_PLAN Step 3.

`stat` value binding (owner decision 5b) lands after C2, as part of
extending `bind` beyond text.

Every step: `flutter analyze` at the 27-issue baseline or better;
`flutter test` green except the 5 known environmental loopback failures;
goldens stable except intentional renderer changes; privacy gate and repo-safe
commit identity on every push; Android build number bumped before every build
invocation that produces a new artifact; validate on release builds, not just
debug APKs.

## Phase C is done when:

- A real configured endpoint drives the HUD end-to-end with per-endpoint
  isolation proven by tests.
- The C1 checklist above passes on the Pixel/G2 pair with no capture
  regression, and blank-page behavior is characterized.
- `HudImageBlock`, tile packing, decision subject raster, and the first
  figure rasters render on hardware with goldens. (`HudImageBlock` has landed
  in code; its hardware check is open.)
- Tokens are final and goldens are owner-reviewed.
- The agent contract (C4a) is checked in with a generated tool schema. The
  offline eval layer is green. A recorded model baseline shows zero
  decision-safety violations.
- Agents discover capabilities through `ui.capabilities` on every endpoint.
- `SHELL_CONTRACT.md` is owner-reviewed, and no C change extends a legacy
  surface.

## Main risk

The blank-page reliability finding from B0b. If near-white payloads keep
blanking after many rebuilds on real firmware, C1 must find the settle/timing
contract before C2 image work scales the exposure. Fallback: reduce rebuild
frequency by preferring `ui.update` in-place text over full-page rebuilds —
which the revision registry already encourages.
## Owner decisions (recorded 2026-12-19)

1. **Multi-select:** deferred to D, as a Tier 3 `choice` variant once C1
   proves gestures on hardware.
2. **Data-first encoding:** approved as an optional input alongside the
   existing figure types (C4a). Design system §5.2 is amended when
   implemented.
3. **New types `table` and display-only `checklist`:** approved (C4b).
4. **Lint `path`, `fix`, and `autoApplied` fields, plus `CHART_UNWARRANTED`,
   `DUPLICATE_STATUS`, and `TABLE_DEGRADED`:** approved (C4c).
5. **A2UI alignment:**
   - (a) Flat wire structure: deferred.
   - (b) Extend `bind` to `stat` values: after C2.
   - (c) Advertise capabilities and contract revision: in C0
     (`ui.capabilities`).
6. **Interface direction:** `INTERFACE_CHARTER.md` governs. Legacy interface
   is fallback only; Phase C pins contracts; Phase D builds the agent-owned
   shell.
