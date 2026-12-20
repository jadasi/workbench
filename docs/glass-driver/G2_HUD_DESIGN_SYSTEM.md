# G2 HUD design system (SCREAMING_SNAKE_CASE)

STATUS: v3.4 — owner-approved (2026-12-20); D8 (2026-12-20, contract
revision 10) implemented the `gauge`, `timeline`, and `daystrip` rows of
§5.2, the multi-select decision, and `bind` on `stat`, all inside the v3.4
rules and pending the owner's golden review. Contract revision 11
(2026-12-20) removed `qr` after the hardware check (a code inside the lens
cannot be scanned by anyone) and added links: a `list` row with a `url`
opens on the phone. C3 finalized the tokens (v3.3);
v3.4 takes hold out of the input model (§6): tap = select, swipe = focus,
double-tap = back, and hold is reserved for a future menu. v3.1 was
owner-approved (2026-12-17); v3.2 added decision receipts and reachable
focus. Every token is calibrated
(`HudTokens.isProvisional = false`); nothing in this document is provisional.

Scope: agent-driven UI on G2 (576×288 green-on-black HUD) rendered through
`HudDocument` → `HudCompiler` → `DisplayArbiter` → `G2GlassDriver`. Phase B
covers Tier 1 components, Tier 2 `stat`/`spark`/`line`/`bar`/`icon`,
decisions, data updates, lint, and preview. Template registry, canvas ops,
diagrams, and the remaining figures are C/D; their schema slots are reserved
and rejected with `NOT_YET_SUPPORTED`.

## 1. Hardware constraints the design obeys

Sources: Even Hub `glasses-ui`/`design-guidelines`, `research/02-even-flutter-sdk.md`,
workbench protocol code. Items marked ⚠ are unverified on workbench's
stock-firmware BLE path and are probed in B0b.

| Fact | Design consequence |
|---|---|
| 576×288 per eye; black = off = transparent; lit pixels glow over the world; no background/fill property | Brightness is the only emphasis channel. Outline, don't fill. Lit area costs see-through, comfort, and power. |
| Images and borders: 16 levels (0–15). Text `textColor` (SDK ≥0.0.14, field 13) breaks the page on this firmware path (P3); firmware text renders at L8 (P12) | Sun keeps only L15/L11/L8/L6 apart (P1). Text hierarchy comes from position, grouping, and borders only. |
| One proportional LVGL firmware font: no size, weight, or alignment; unsupported glyphs silently dropped. About 32 px rows (`g2_text_layout` history layout = 9 visible rows) | Large numbers, bold, true alignment, and multiple sizes need raster. Text components align columns via `g2_text_layout` glyph metrics plus space padding. Restrict text to the tested glyph allowlist. |
| ≤12 containers: ≤8 text/list, ≤4 image; one event-capture container (text/list only). Verified on direct BLE (P23): four image containers render, ids and names unique per page, kept clear of `img-10` | The compiler and the G2 planner pack components into containers. Agents never count containers. |
| Image container 20–288 × 20–144 px, 4 bpp, LZ4 (mode 2) at 0/40 ms pacing. Each image waits for its acknowledgement: about 80 ms plus 20 KB/s (measured, build 224). A rebuild clears every image (P17); a text update or one image update leaves the others standing (P23) | Four 288×144 images tile the full screen. Images cost a round trip each: ticking values go in text; a focus move or a countdown tick re-sends one small image; rebuilds are for screen changes. |
| Borders (text/list only): width 0–5, colour 0–15, radius 0–10, padding 0–32 | Cards and focus rings are borders. Never filled panels. |
| Images composite opaque over text (P4) | Text and image containers never overlap. |
| List: ≤20 items × ≤64 bytes, firmware-scrolled, no in-place update | Good for choices and menus; bad for live data. |
| Text limits: 1000 chars on create/rebuild, 2000 on update; ~400–500 fill the screen | Hard ceiling on prose density. `HudDocument.maximumTextBytes` = 2000 stays the gate. |

## 2. Tokens

Agents never send pixels, raw intensity numbers, fonts, or sizes — only
tokens. The linter rejects raw values outside the canvas tier (§7, rung 6).
All numeric values here live in exactly one file, `hud_tokens.dart`, and are
calibrated (B0b, the design probes P12–P22, and the C2 hardware runs).

### 2.1 Intensity (calibrated)

| Token | Level | Use |
|---|---|---|
| `focus` | 15 | At most one element per screen. The thing the user needs now: the selected choice, the alert, the active value. |
| `primary` | 11 | Main content, values, titles |
| `secondary` | 7 | Labels, units, timestamps, captions |
| `rule` | 4 | Separators, card borders, axis lines |
| `ghost` | 2 | Chart gridlines only; never text |
| `off` | 0 | Absence |

Two calibrated bounds (B0b probes 1–2): anything that must survive sunlight
or a bright room stays at or above `intensityHighVisibilityFloor` (6); rule
and secondary strokes never exceed `strokeIntensityCap` (7), so 1 px
hairlines stay safe. Firmware text renders at **L8** (P12): words sit below
raster `primary`, so raster values and marks outrank text.

`textColor` (field 13) is dormant: it breaks the page on this firmware path
(P3, control-vs-level rerun). Text emphasis maps to position, grouping, and
borders only, never brightness.

Principle: one bright thing. Brightness means attention. A screen where
everything is bright has no hierarchy and blocks the world.

### 2.2 Grid

- Base unit 8 px. Outer safe margin calibrated at the conservative 16 px
  (B0b P6: interior 8 px and 16 px borders render and stay distinguishable;
  a display-edge safe-area read is an optional, non-blocking follow-up).
  Region heights below assume the 16 px top/bottom margin (16+32+224+16 =
  288; with footer 16+32+192+32+16 = 288). If the margin ever changes, body
  heights grow to keep the canvas filled.
- Regions:
  - Header: one 32 px row, title left, status glyphs right.
  - Body: 224 px (7 rows), or 192 px if the footer is present.
  - Footer: one 32 px row. A hint bar showing what each available gesture
    does, e.g. `tap select · swipe focus · 2×tap back`.
- Body splits: `full`, `half` (288 px; matches max image width), `third`
  (192 px).
- Tile grid (dashboards): 2×2 tiles of 288×112 in the body (288×96 with a
  footer). Each tile maps to at most one image container, so a four-figure
  dashboard uses exactly the four image slots.
- Header/footer may be omitted only by `notify` and full-screen reading.

### 2.3 Strokes, fills, raster style

- Data lines are at least 2 px (calibrated, B0b P2). 1 px only for `rule` or
  brighter, and rule/secondary strokes never exceed L7 (`strokeIntensityCap`).
- No filled rectangles larger than the `focus` selection marker or bar marks.
  Bars may be outlined or filled; prefer outlined when there are more than 6.
- Anti-alias with the 16 levels. Never dither UI or figures: dither noise
  shimmers on a HUD. Floyd–Steinberg is allowed only for `image` (photos).
- Lit-pixel budget: warn above 15 % of screen area at `primary` or
  brighter, error above 20 % (`litBudgetTarget`, `litBudgetHardCap`). The
  reference gallery lights 0.7–7.5 %. The linter computes this on the
  rendered preview.
- No motion. Only the existing audio-activity pulse animates. Transitions are
  instant.

### 2.4 Raster typography and the channel rule (adopted)

- **Channel rule** (owner-adopted): *words are firmware text; marks are
  raster; emphasis is borders.* Firmware text carries prose at one size and
  one level (L8), so hierarchy among words comes from position, grouping and
  borders. Hierarchy among marks uses the ladder: focus 15, primary 11,
  secondary 7, rule 4, ghost 2. Secondary information (provenance, units,
  axis labels) goes to raster micro-labels; as firmware text it would be as
  loud as the content.
- Direction B type (owner-chosen), drawn from the generated 4-bit Inter
  atlas (`lib/src/glass/preview/hud_type.dart`, `tool/hud_atlas/`):
  `label` 11 px tracked caps, `status` 15 px, `value` 24 px, `hero` 64 px
  light numerals. Firmware text previews as the 20 px body face, matching
  the firmware font's measured advances.
- Rule: prose is always firmware text (crisp, cheap, updateable). Raster text
  is only for numerals, axis labels, and short labels inside figures.

### 2.5 Icons (adopted: Phosphor duotone)

- Direction B uses **Phosphor duotone** icons (MIT; notice in
  `third_party/phosphor-icons/`) generated offline into a 4-bit subset atlas
  (`tool/hud_atlas/` → `lib/src/glass/preview/hud_atlas.dart`). Two-ink
  model: meaning ink (signal, charge, alerts) at `focus` (15); context ink
  (the unlit remainder, decorative bodies) at `ghost` (2). P21 read: the
  15/2 pair (column D) reads best of six, so `HudIconTone` pins ink =
  `intensityFocus`, body = `intensityGhost`.
- Interaction glyphs are custom, not hands: tap = dot in a dim ring; hold =
  dot in a heavy bright ring; double-tap = two dots; swipe = chevrons over a
  dotted track.
- Texture is allowed at a regular pitch, never dithered: dashed ghost tracks
  behind bars and sparklines, 2 px ghost dots in unlit hero cells,
  viewfinder corner brackets on tiles with the focused tile at L15. P20:
  texture dots ≥ 2 px.
- Sizes (tokens, pinned to the atlas by test): icons at 20, 24, and 32 px
  (`iconSizesPx`); interaction glyphs at 16, 20, and 24 px
  (`gestureGlyphSizesPx`). The original pixel-art set is retired.

### 2.6 Raster type scale and transport timing (C3)

| Token | Value | Use |
|---|---|---|
| `rasterLabelPx` | 11 | Tracked-caps labels: units, axis labels, provenance |
| `rasterStatusPx` | 15 | Countdowns and readouts in the header status strip |
| `rasterValuePx` | 24 | Figure values |
| `rasterHeroPx` | 64 | The one big number: a stat hero, a decision's stakes |
| `firmwareTextPreviewPx` | 20 | Preview of firmware text only; the firmware draws real text |
| `imageAckOverheadMs` / `imageBytesPerSecond` | 80 ms / 20 KB/s | Cost of one acknowledged image send |
| `rebuildSettleMs` | 750 | Settle after a page rebuild before its images |

Transport rules the G2 connection enforces (C2 hardware): a page with
image containers rebuilds at least 1 s after the previous rebuild; each
image waits up to 1.5 s for its acknowledgement and a miss stops that page
send; image sends never overlap and keep a 100 ms floor; a decision frame's
countdown repaints once a second as one status image. One writer per
container: no legacy writer (transcript status, gesture label, visualizer
pulse) may touch a page the HUD or a probe built from containers; the
right-lens hangs seen in C2 followed exactly such a write.

## 3. Document model and wire contract

One schema. A document is a `HudDocument`: a tree of components
(`{id, type, props, bind?}`) plus a data model. Phase A's flat `HudBlock`
list becomes a tree in B0c via container blocks (§5.4); wire `type` maps to
the block subclass, `props` become typed fields, and Phase A names are kept
(`HudDocument`, `HudBlock`, `HudElementId`, `HudTextStyle`, `HudStatusState`,
`decisionId`).

Wire identity and versioning:

- `documentId` on the wire (not `surfaceId`). It is the stable logical
  identity; the arbiter's (documentId, nonce) dedupe is unchanged.
- Every document carries a per-`documentId` revision that only increases, on
  both `ui.render` and `ui.update`. The phone drops stale or duplicate
  revisions and never renders an older revision over a newer one.

Wire types (additive; unknown inbound types keep today's swallow behavior):

| Type | Direction | Payload |
|---|---|---|
| `ui.render` | in | `{documentId, revision, doc}` — full tree + initial data |
| `ui.update` | in | `{documentId, revision, patches[]}` — data-model patches by bound path / component id; maps to `updateText`/`updateImage` |
| `ui.clear` | in | `{documentId}` — release the surface |
| `ui.preview` | in | `{doc}` — phone renders what the G2 glasses would show (the driver's own planners); never touches the glasses |
| `ui.preview.result` | out | `{png, lint[], budget}` |
| `ui.rendered` | out | `{documentId, status: rendered\|degraded\|rejected, warnings[], lint[]}` |
| `decision.request` | in | decision document (§6) |
| `decision.response` | out | `{decisionId, nonce, choiceId, confirmed}` |

`ui.update` exists so a ticking dashboard never rebuilds the page; only
`ui.render` is exercised in B's mock scenarios, but the split is designed now
because changing it after agents ship payloads is expensive.

`ui.preview` is the glasses, not a lookalike: `previewG2Page`
(`lib/src/glass/preview/g2_page_preview.dart`) compiles the document with the
G2 profile and takes the driver's own decision path in the driver's order: a
stand-alone decision becomes the decision frame (`planG2DecisionPage`), a
page with figures or pictures becomes the figure plan (`planG2Page`), and
every other page is the full-page firmware text surface (`flattenG2Page`,
the driver's flattener). The plan is drawn through the same `GlassScene`
painter as the reference gallery: firmware text at L8 (`firmwareTextLevel`)
in the Inter body face with its borders and line capacity, and image
containers decoded from the exact BMP bytes `buildG2PlanBitmaps` sends, so
raster pixels match to the level. Full-page text keeps the firmware
container's 4 px inset, and a paged text document also shows the scrollbar
thumb. The result is the 576×288, 16-level canvas written as
`level × 17` grayscale. Preview == glass: a change to a planner changes the
preview and the 17 sample goldens (`test/glass/goldens/`) together, and
`tool/render_hud_preview.dart` writes the same images. Rasterization is pure
Dart (bundled atlas faces). `dart:ui` off-screen rendering (`PictureRecorder`
→ `toImage`) under a locked phone with the foreground service is unverified;
a test proving it must land before it may be used.

Degradation order (the compiler applies it deterministically, so output stays
consistent):

1. Drop `ghost` gridlines.
2. Shorten labels.
3. Downsample series.
4. Convert lowest-priority figures to their text fallback.
5. Paginate the body (footer shows `swipe more`).
6. Reject with a reason.

## 4. Text: role and emphasis

Two separate axes (owner decision, v3):

- Role — Phase A's `HudTextStyle` enum: `title`, `body`, `caption`. It gives
  the default emphasis and the firmware-text treatment. `mono` is dropped
  from the wire; legacy mono content rasterizes in figure contexts or degrades
  to `body`.
- Emphasis — a separate brightness setting: `primary` | `secondary` |
  `focus`. Defaults from role: `title`→primary, `body`→primary,
  `caption`→secondary. `focus` is allowed on at most one element per screen
  (lint `MULTIPLE_FOCUS`).

Status states use Phase A's `HudStatusState`: wire `ok`→`success`,
`warn`→`warning`, `bad`→`critical`, `idle`→`neutral`. State is shown by glyph
plus brightness, never colour alone.

## 5. Component catalog: one schema, three tiers

### 5.1 Tier 1: core (firmware text; cheap; updateable via `updateText`)

| Component | Key props (tokens only) | Notes |
|---|---|---|
| `header` | `title`, `status[]` (icon names), `agent` | Always row 0 |
| `text` | `text`, `emphasis`, `maxLines` | Truncates with `…` and warns (`TRUNCATED`) |
| `kv` | `rows[{k, v, emphasis?}]`, `columns: 1\|2` | Pixel-aligned value column via `g2_text_layout` |
| `status` | `items[{icon, label, state}]` | State = glyph + brightness (`HudStatusState`) |
| `badge` | `count` or `label` | Inline in the header |
| `progress` | `value 0–1`, `label?` | Text bar with `━─`; promoted to raster when in a tile |
| `list` | `items[{id, label, url?}]` (≤20, ≤63 B) | Firmware list; selection via firmware. A row with a `url` is a link (contract revision 11): selecting it posts an "Open on phone" notification that opens the address in the phone browser on tap. The glasses never show or fetch the address. `link {url, label?}` is the one-row shorthand |
| `footer` | `hints[{gesture, label}]` | Auto-generated from available actions if omitted |

Mapping to Phase A blocks: `text`→`HudTextBlock`, `kv`→`HudKeyValueBlock`,
`status`→`HudStatusBlock`, `progress`→`HudProgressBlock`, `list`→
`HudListBlock`, `icon`→`HudIconBlock`, divider→`HudDividerBlock`. `header`,
`badge`, `footer`, and the figures are new block types in B0c.

### 5.2 Tier 2: figures (raster; data plus encoding in, house style out)

The agent never draws. It supplies data and a chart type; the phone renders in
house style. Each figure has a defined text fallback (e.g. `stat` becomes
`label: value unit ▲delta`) for drivers without images or when the image
budget is exhausted.

| Component | Props | Phase |
|---|---|---|
| `stat` | `value`, `unit?`, `label`, `delta?`, `trend?` (spark data) | B |
| `spark` | `series[number]`, `label?`, `range?` | B |
| `line` | `series[{name, points}]` (≤3), `x`, `y` axis hints | B |
| `bar` | `bars[{label, value}]` (≤12), `orientation` | B |
| `icon` | `name`, `size` | B (from §2.5) |
| `gauge` | `value`, `min`, `max`, `thresholds?`, `label?`, `unit?` | D8, contract revision 10 (implemented). Outlined track filled to the value, threshold ticks that notch the fill, reading above, range ends below; a reading at the last threshold adds the warning icon so state never rides on brightness alone |
| `timeline` | `events[{t, label, emphasis}]`, `window`, `now?`, `startLabel?`, `endLabel?` | D8, contract revision 10 (implemented). Discs on a 2 px rule axis (size and level by emphasis), labels alternate above and below, dotted `now` line; a colliding label is dropped, its marker stays |
| `daystrip` | `range[startHour, endHour]`, `blocks[{start, end, label, emphasis}]`, `now?` | D8, contract revision 10 (implemented). Outlined blocks in up to three lanes (focus block gets a heavy outline), hour axis with ticks, dotted `now` line |
| `image` | `src` (PNG/JPEG data URI), `alt`, `fit` | C2, contract revision 6; dithered; lint marks it unstyled (`IMAGE_UNSTYLED`). Limits and rejection codes: `PHASE_B_WIRE_FORMAT.md` |

Multiple series are separated by intensity (`primary`, `secondary`, `rule`)
and by dash pattern, never by colour.

`bind` (§3) reaches `stat` values as of contract revision 10: the stat's
`value` comes from the data model, and a data patch repaints only that
figure's image (the page shape never changes). The other figures are not
patchable; they re-render.

### 5.3 Tier 3: decisions (fixed, never customizable)

See §6. Agents cannot restyle, wrap, or embed a decision inside a custom
layout (lint `DECISION_EMBEDDED`).

### 5.4 Layout containers (composition only)

`stack` (vertical), `row` (splits: `half`, `third`, `twoThirds`), `tiles`
(2×2), `card` (border `rule`, radius token, optional title). That's all. No
absolute positioning outside the canvas tier. Containers are new `HudBlock`
subclasses in B0c; the compiler packs them into device containers and agents
never count containers.

### 5.5 Choice paging (>4 options)

Defined now so the done-gate is testable:

- ≤4 options: render inline in the choice block (Tier 3), firmware
  selection.
- 5–8 options: render as a firmware `list` component (≤20 items fits); the
  decision machinery still applies (selection + `decision.response` on
  confirm). `HudDocument.maximumOptions` = 8 stays the validation ceiling.
- \>8 options: rejected by `HudDocument.validate()` with a reason; the agent
  gets `ui.rendered status: rejected` and must paginate or split the decision.

## 6. Decisions

- `confirm`: `decisionId`, `nonce`, `prompt`, `risk: low|med|high`, `ttl`,
  `default: cancel`.
- `choice`: `decisionId`, `nonce`, `prompt`, `options[{id, label}]` (paging
  per §5.5), `ttl`.
- Decisions always render identically and always show the agent name and a
  countdown. Timeout means cancel. This is the Sentinel principle: the user
  must be able to trust what an approval screen looks like.
- Multi-select (D8, contract revision 10): a Tier 3 `choice` variant with
  `multiple: true`, `minSelected`, `maxSelected`. The grammar does not
  change: swipe moves focus, tap toggles the focused option, and a final
  `Done` row, reached by swipe, submits on tap. Each option shows a
  checkbox in the cursor column (heavy bright outline when focused, filled
  when checked), so a toggle and a focus move repaint the cursor image only.
  Limits are enforced on the phone (a check past `maxSelected` and a `Done`
  below `minSelected` are ignored; the `Done` label says how many more).
  The answer is one `decision.response` with `choiceIds`. A multi-select
  has no `risk` (it is a `choice`, and `confirm` is never multiple), so a
  high-risk multi-select cannot be expressed.
- Gesture model (owner, v3.4, 2026-12-20): **tap = select, swipe = focus,
  double-tap = back. Hold opens the shell's hold menu** (D7, contract
  revision 12; `HOLD_MENU_DESIGN.md`) and does nothing during a decision.
  It is still not an input requirement: every menu action has another path,
  so designs must never need it. A surface with agent `menuItems` shows
  `hold more` in its footer. Single tap answers with the focused
  option; swipe up and down move focus (and the list window with it);
  double-tap backs out / cancels; a read-only paged screen swipes pages.
  The superseded v3.1 model (hold = focus) and its v3.2 notes stay below
  for the record.
- v3.1 model (superseded by v3.4): tap = select, hold = focus, double-tap =
  back, swipe pages.
- v3.2 amendment (owner, 2026-12-19, after the first C1 hardware run):
  - Hold cycles focus and wraps, so every option stays reachable.
  - On a decision with only one page, swipe up and down also move focus,
    because there is nothing to page. These swipes never count toward
    arming a high-risk confirm where hold is proven.
  - After an answer, the decision is replaced by a receipt:
    `<answer> · sending` until the agent acknowledges, then
    `<answer> · sent` (or `· not delivered` on rejection, or when no
    acknowledgement arrives by the decision deadline) for about two
    seconds, then the surface falls back. Delivery is never claimed before
    the acknowledgement.
- High-risk confirm requires two consecutive focus swipes (arming) before a
  tap can answer; the cursor shows the armed state as a dot in a heavy ring.
  A stray tap alone can never confirm `risk: high`, and an ignored tap
  breaks the streak. `risk: low` and `med` answer on a single tap of the
  focused option. (v3.1 armed with hold-to-focus instead.)
- Hold delivery on the installed firmware is **verified** (B0b probe 9
  rerun, 2026-12-18, firmware 2.5.0.14 over direct BLE): temple holds
  produced ordered, unconsumed `hold_start` (9) / `hold_release` (10)
  pairs on the app's decoded event stream. The July-firmware
  Menu-consumption behavior did not reproduce here. Degraded branch
  (endpoints where hold delivery is not proven, e.g. ring): swipe
  cycles focus, double-tap backs out / cancels; high-risk then requires
  two consecutive swipes onto the option before tap answers.
- TTL and replay contract (owner decision, v3):
  - Decision responses past TTL are dropped on the phone: no send, no
    delivery claim, and the surface falls back.
  - The bridge rejects late or replayed `(decisionId, nonce)`; the phone
    treats a rejection as terminal for that decision and never retries with
    the same nonce.
  - `decision.response` reuses the bounded FIFO and `message.accepted`-style
    acknowledgement discipline of agent messages. A negative or missing ack
    never claims the decision was delivered.

## 7. Premade or custom: the agent's decision ladder

Verbatim in the agent-facing tool description and skill doc. Enforce what the
validator can.

1. Asking the user to approve or choose? Use `confirm`/`choice`. Always.
   Nothing else may collect a decision.
2. A glance or notification? Use the `notify`/`glance` templates.
3. A saved template fits? Send `{type: "template", name, data}`. Cheapest and
   most consistent option. (Landed in contract revision 9, Phase D3:
   `ui.template.save` and the `{type: "template"}` render form; see
   `PHASE_B_WIRE_FORMAT.md`.)
4. Showing numbers or trends? Use a Tier 2 figure. Pick from the closed list.
5. A new layout? Compose Tier 1 and Tier 2 components inside
   `stack`/`row`/`tiles`/`card`. If it will be shown again, save it as a
   template (C).
6. Nothing above can express it? Use `canvas` (C/D): vector ops (`line`,
   `rect`, `arc`, `path`, `label`) in a tile's coordinate space, token styles
   only, lint budget applied. Tagged custom in telemetry so the catalog's
   gaps are visible. (Schema slot reserved in B, rejected `NOT_YET_SUPPORTED`.)
7. Real imagery only: `image` (C2: a PNG or JPEG data URI the wearer needs to
   see, with required `alt` text; never for data).

Custom becomes premade: a custom layout saved as a template has a name, a
params schema, a composition body, and a version. It must pass lint to be
saved. Frequently used agent templates get reviewed and promoted into the
curated catalog. The catalog grows from real use, not guesswork.

Diagrams (C/D, likely gateway-side because they need graph layout): a small
Mermaid-like subset — flowchart (≤8 nodes), sequence (≤4 actors, ≤8
messages), state (≤6 states). Auto-laid-out, rendered in house style into ≤2
tiles. Beyond those limits, degrade to text with a "view on phone" hint.

## 8. Fast, consistent custom design: the preview and lint loop

The mechanism behind "on the fly, always looks good":

- `ui.preview {doc}` → `ui.preview.result {png, lint[], budget}`. Renders
  what the G2 glasses would show (§3: the driver's decision-frame, figure-plan,
  and full-page-text paths); never touches the glasses. Multimodal
  agents should preview any custom composition before rendering it. B6's
  `hud_preview` tool exposes this to real agents.

Lint rules (first draft; each error or warning carries a machine-readable
code):

- `MULTIPLE_FOCUS`: more than one `focus` element (error)
- `LIT_BUDGET`: lit-pixel area over budget (error above the hard cap, warning
  near it)
- `TRUNCATED`: text cut to fit (warning, with the number of characters dropped)
- `GLYPH_DROPPED`: characters outside the tested firmware glyph allowlist
  (warning; replaced)
- `CONTAINER_BUDGET`: more than 8 text or 4 image containers after packing
  (degrade, then warn)
- `FIGURE_DENSITY`: e.g. more than 12 bars, or a line with more points than
  pixel columns (downsample, then warn)
- `RAW_STYLE`: raw intensity/pixel values outside `canvas` (error)
- `DECISION_EMBEDDED`: a decision nested inside a custom layout (error)
- `NO_FOOTER_ACTION`: an interactive surface without hint coverage (warning)
- `IMAGE_UPDATE_RATE`: image-bound data updated faster than the transfer
  budget (warning; coalesced)
- `STALE_REVISION`: an `ui.update`/`ui.render` revision older than or equal
  to the last applied revision for that `documentId` (dropped, warning to the
  sender)
- `IMAGE_UNSTYLED`: an `image` component (warning, always, informational and
  without a `fix`; the one raster outside house style, dithered and unmarked)

Reference gallery: the adopted standard is the 24-screen `GlassScene`
gallery in `test/glass/goldens/scenes/`, rendered at 576×288 and levels
0–15 by `lib/src/glass/preview/` (`scene_gallery.dart`, `hud_canvas.dart`,
`hud_type.dart`), checked by `test/glass/scene_golden_test.dart` and
reported with transfer budgets by `tool/render_glass_scenes.dart`. Each
scene is a hand-composed target the compiler must eventually reproduce
(§7 of `GOLDEN_STANDARD_PROPOSAL.md` lists the document-model gaps).
`GlassScene.check()` enforces firmware limits plus the applicable lint
codes; `tool/render_hud_preview.dart` additionally runs `lintDocument`
over compiled documents. Models copy examples more reliably than they
follow rules. Minimum set, all present in the scene gallery:

- notify
- glance
- agent reply (short and long/paged)
- kv summary
- status board
- 2×2 dashboard
- stat + spark
- bar comparison
- line trend
- list picker
- confirm (low and high risk)
- choice (inline and paged >4 options)
- progress of an agent task
- error/degraded state
- empty state

## 9. B6: Hermes bridge tools

- `hud_render`: pushes `ui.render`/`ui.update` to the agent endpoint and
  waits for `ui.rendered` feedback (including `degraded`/`rejected` with lint
  codes), so a real agent can self-correct.
- `hud_preview`: calls `ui.preview` and returns the PNG path plus lint,
  without touching the glasses.

## 10. Calibration status and open items

B0b closed 2026-12-18: every probe P1–P11 has a recorded result in
`CALIBRATION.md`, `hud_tokens.dart` carries the calibrated values with
`isProvisional = false`, and no literal intensity or pixel value may appear
anywhere else in the renderer. The design probes P12–P22 are read and recorded (CALIBRATION.md),
including P21 (icon contrast pairs, round-2 gesture glyphs) and P22
(LZ4 vs raw write times) built in app 1.0.0+206. The owner approved LZ4
in production image sends and the P13 allowlist extension on 2026-12-18
(`GOLDEN_STANDARD_PROPOSAL.md` §10).
- `textColor` and `zOrderIndex` behaviors (B0b probes 3 and 4) are both
  resolved: field 13 breaks the page (control-vs-level rerun result),
  and images composite opaque over text (P4). Text emphasis therefore
  maps to position/prefix conventions only, never brightness or z-order.
- Hold delivery (B0b probe 9): **verified** on the rerun (2026-12-18) —
  firmware 2.5.0.14 emits hold start/release (codes 9/10) on the temple
  over the direct-BLE path. v3.4 still leaves hold unbound (reserved for a
  future menu), so the binding is available when that use is settled. Ring
  holds remain untested (no ring paired). Since v3.4 the swipe branch
  (swipe moves focus, two swipes arm, double-tap back/cancel) is the model
  on every endpoint.
## 11. Golden standard (adopted)

The owner adopted the reference gallery on 2026-12-18 ("the design is
complete"): 24 hardware-shaped `GlassScene` screens in
`test/glass/goldens/scenes/`, rendered at 576×288 and levels 0–15 with a
cold-paint budget per screen. Its organizing rule is **words are firmware
text, marks are raster, emphasis is borders**; §2.4, §2.5 and §8 absorb the
approved parts. `GOLDEN_STANDARD_PROPOSAL.md` remains the decision log
(rounds 1–3 plus the owner approvals) and the source of the document-model
gap list (§7) that B0c compiler convergence must close.
