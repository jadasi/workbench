# Proposed golden standard for the G2 HUD

STATUS: adopted as the design standard (owner, 2026-12-18: "the design is
complete"). The §10 production-behaviour proposals (LZ4 in production,
allowlist extension, compiler port) remain gated on explicit owner
approval. `hud_tokens.dart` keeps only the calibrated B0b values; the
direction-B type and icon values live apart in
`lib/src/glass/preview/hud_type.dart` and the generated
`lib/src/glass/preview/hud_atlas.dart`, so committing the calibration can
never land them by accident.

What exists today, precisely:

- The 24 screens are **hand-composed `GlassScene` targets**
  (`lib/src/glass/preview/scene_gallery.dart`). They are not compiler
  output, and their content differs from the old sample documents. For
  example, the home screen gains a clock and the high-risk confirm gains a
  stakes amount.
- The old pipeline is unchanged: the 17 `HudDocument` samples, the
  compiler, the preview renderer (now `previewG2Page`), and the committed
  goldens.
  `tool/render_hud_preview.dart` still reports its old findings
  (`GLYPH_DROPPED`, `NO_FOOTER_ACTION`) on those samples.
- "Zero findings" means `GlassScene.check()`: firmware limits plus the lint
  codes that apply to a container plan. It is not `lintDocument` over
  compiled documents.

Source of truth stays `G2_HUD_DESIGN_SYSTEM.md` and `CALIBRATION.md`. This
document records what the new reference gallery shows, why, and what still
needs a hardware read.

## 1. What was wrong with the old gallery (root causes)

The owner's six defects trace to the preview pipeline itself, not to the
sample content:

| Defect | Root cause |
| --- | --- |
| Flat typography, invisible ladder | The renderer drew 1-bit black ink on white paper. It had no intensity levels and no scales. |
| Stretched spacing | Each 8 px glyph sat in a 12 px cell, so every letter, not just every word, had a 4 px gap. Glyph pixels at 2x also left 1 px seams. |
| Canvas not filled | The preview profile is 48x8 cells of 12x16 px, which is 576x**128**: under half the real 576x288 canvas. |
| Title at the bottom | The compiler maps `document.title` to `footerText`, and the renderer drew that below the border. |
| No glyph system | The preview font had no bitmaps outside ASCII. `·`, `●` and `▶` all rendered as `?`. |
| Filled selection band | An inverted row is a large lit block on glass. It breaks "outline, don't fill". |

## 2. The central decision: every pixel has a channel

On this firmware path the page is made of containers, and each kind of
container can do different things:

| Channel | Can do | Cannot do | Cost |
| --- | --- | --- | --- |
| **Firmware text** (≤8) | Words, digits, in-place updates with no image transfer | More than one size or brightness. Alignment. **Any punctuation or symbol**: `sanitizeG2DisplayText` turns everything except `[A-Za-z0-9 ]` into a space. | One packet, ~83 ms (community, host path) |
| **Text border** | One rectangle per text container at any level 0–15, width 0–5, radius 0–10 | Changing without a rebuild | Free |
| **Raster image** (≤4, 20–288 × 20–144) | Symbols, type scale, the full intensity ladder, figures, texture | Overlapping text (P4: opaque) | BMP bytes ÷ 7.2 KB/s |

From that, one rule produces the visual system:

> **Words are firmware text. Marks are raster. Emphasis is borders.**

- Hierarchy among words comes from position, grouping and borders, because
  firmware text has one level.
- Hierarchy among marks uses the ladder: focus L15, primary L11,
  secondary L7, rule L4, ghost L2.
- Secondary information, such as provenance, units or axis labels, goes to
  raster micro-labels. As firmware text it would be as loud as the content.
  The gallery shows this directly.

The preview now renders this model. `GlassScene` plans a page as text and
image containers and checks the firmware limits on every scene: container
counts, image size, no overlap, and one capture container. It renders on
black at levels 0–15 and writes `level * 17` grayscale, which is the same
palette `G2Bitmap.build4Bit` sends. It also reports the transfer budget.
The byte model reproduces all three P5 measurements exactly (2,166 /
16,246 / 20,854 B).

## 3. Visual system (what the gallery demonstrates)

- **Grid.**
  - Header y16–48: mark (32 px raster) · title (text) · status strip
    (raster, right-aligned).
  - Body from y48.
  - Footer y240–272. **The footer row is always occupied**: gesture hints
    on interactive screens, source and freshness on read-only screens.
  - The 16 px margin holds everywhere. Tiles are 264 px wide inside the
    288 px halves, so both the margin and the tile tokens hold.
- **Type scale (raster only).**
  - Label: 8 px tracked caps, 1x with +1 px tracking.
  - Value: 24 px, 3x.
  - Hero: a 5x7 dot-matrix face. Its 6 px dots sit on an 8 px pitch, so a
    numeral is 56 px tall.
  - Firmware text is previewed as the 8x8 face at 2x with proportional
    advance. That is wider than the real font, so wrapping is
    conservative.
- **Icons.**
  - 24 original two-ink pixel icons on a 16 px grid. `#` is meaning ink
    (primary or focus) and `+` is context ink (secondary), so both stay at
    or above the L6 sun floor.
  - Data-bearing icons encode state in the ink split: signal bars and
    battery charge are meaning ink, and the empty part is context ink.
  - Gesture glyphs replace gesture words in the footer: tap, hold,
    double-tap, swipe. Four hints then fit one 288 px strip.
- **Texture**, always at a regular pitch and never dithered:
  - Dashed ghost tracks behind bars and sparklines.
  - Single-pixel ghost dots in the unlit cells of the hero matrix.
  - Viewfinder corner brackets on tiles, with the focused tile at L15.
- **Focus.** There is one focus element per screen. It is either a 2 px
  L15 text border (the selected answer) or one raster element (the
  critical badge, the focused tile). A ▶ cursor column marks the row. No
  filled selection bands.
- **Decisions** (§5.3, §6) all use **one frame**:
  - Header: `<agent> asks`, the risk tag, and the countdown.
  - Subject band: an optional raster subject (action icon or stakes) plus
    the prompt.
  - Answers stacked, with a ▶ cursor and focus on the safe answer.
  - Footer: `hold focus · tap choose · 2×tap back`. High risk uses
    `hold arm · tap answer · 2×tap cancel`.

  Answer labels name the outcome ("Pay vendor"); the gesture lives in the
  footer, so no label reads as if holding confirms.
- **Gestures.** The gallery shows the §6 v3.1 model: tap = select, hold =
  focus, double-tap = back, swipe = pages. The compiler now emits that
  model on surfaces with proven hold delivery (`holdGestures` capability:
  hold claims focus, swipe pages) and keeps the degraded branch
  (swipe cycles focus) elsewhere; high-risk taps are gated on hold-to-focus
  or two consecutive focus swipes. Aesthetics does not change the bindings.

## 4. Render-speed research (facts, levers, unknowns)

Measured or recorded:

- Direct-BLE image throughput is ~7.2 KB/s and linear in bytes (P5 rerun-3).
- Writes go in 236-byte packets with `writeWithoutResponse`, each awaited,
  plus a fixed **8 ms** delay (`g2_connection.dart` `_enqueueLensPackets`).
  At 7.2 KB/s that is ~33 ms per packet, so roughly 25 ms of each packet is
  spent outside the pacing delay.
- Image fragments are 4096 B with field 5 `compressMode` hard-coded to 0.
  The enterprise SDK documents `compressMode` 0–2; the format is unknown
  (research 02 §3, open question g).
- Even Hub host path, community figures: ~104 ms per image send, ~83 ms per
  text update, ~165 ms per rebuild. The field guide reports ~25 KB/s.
- Text-update latency on direct BLE is **unmeasured**.

Cold-paint cost of the proposed gallery at today's 7.2 KB/s:

These bands describe today's 7.2 KB/s. They are **provisional, not rules**.
P14, P15 and P17 could each change them several times over, and the owner
asked for research before any speed rule.

| Band (today) | Raster bytes | Cold paint | Gallery screens |
| --- | --- | --- | --- |
| Fast | ≤ ~8 KB | ≤ ~1.2 s | choice, confirm, lists, briefing, chrome, notify, mosaic, errors, empty |
| Settles | ≤ ~25 KB | ≤ ~3.5 s | home dashboard, high-risk confirm, bars, cards |
| Slow | > 25 KB | ~5–7 s | tiles, trend, vitals, specimen |

Text paints first, and every raster element names a text fallback, so a
page reads before its raster arrives. At today's rate, multi-figure pages
suit pulled surfaces better than interrupts. That is an observation to
revisit after the probes, not a constraint.

**Per-gesture cost.** Focus drawn as a text border can change only through
a rebuild (CALIBRATION.md field-guide constraints). Until P17 shows whether
images survive a same-shape rebuild, assume each focus move costs the
750 ms settle plus every image again. Focus drawn only by the raster cursor
column re-sends one small image. `tool/render_glass_scenes.dart` reports
both figures:

| Screen | Border focus move | Cursor-only move |
| --- | --- | --- |
| agent_choice | ≈ 1.7 s | ≈ 0.1 s |
| confirm_decision | ≈ 1.8 s | ≈ 0.1 s |
| confirm_high_risk | ≈ 3.3 s | ≈ 0.1 s |
| history, queue, paged choice | — (cursor only) | ≈ 0.2–0.3 s |

Levers, ordered by expected gain. None of these is a rule yet; each needs a
probe:

1. **compressMode 1/2.** HUD bitmaps are mostly level 0, so even RLE would
   shrink them severalfold.
2. **Pipelined writes.** Queue several packets per connection event instead
   of awaiting each one, and test 0 / 4 / 8 ms pacing.
3. **Image persistence across a same-shape rebuild.** If images survive,
   chrome (mark, status, footer) costs nothing after the first paint.
4. **Crop to ink.** Image containers should be sized to their content.
   The gallery already does this; it is why the cursor column is 20 px
   wide.
5. Moving to the enterprise SDK: same page model, host-path throughput.

## 5. Questions for the owner

1. **Approve the channel rule** (§2) as the organizing principle.
2. **Focus: border or cursor?** The decision frame draws focus as both an
   L15 border and the ▶ cursor. The border is the strongest signal, but
   each move costs a rebuild (≈ 1.7–3.3 s at worst today). Cursor-only
   focus costs ≈ 0.1 s. Options:
   - keep both;
   - cursor-only, with the border reserved for the armed high-risk state;
   - wait for P17.
3. **Proposed tokens.** Label 1x/8 px sits below `rasterLabel` 12–14. A
   12–14 px label needs a second bitmap face. Also review value 3x, hero
   dot-matrix 56 px, 32 px icons as an exact 2x of the 16 px art, and the
   32 px firmware line pitch.
4. **Allowlist.** Extending `sanitizeG2DisplayText` to ASCII punctuation
   (`. , : ? ! % - / ( )`) and the P7 symbols would let prose and values
   read naturally. Until then, gallery prose has no punctuation, and
   anything with `%`, `:` or `.` is raster.
5. **nod.** The icons are original drawings in a nod-like style, not
   copied: the nod licence notice carries a personal name, which the
   privacy gate keeps out of this repository. Reuse needs an explicit
   decision on attribution.
6. **Texture.** Ghost dots and dashed tracks are unverified on glass and
   might shimmer. Keep them, or limit them to figures?

## 6. Hardware reads that would settle the open items

| Probe | Question |
| --- | --- |
| P12 | What level does firmware text render at, compared with L11 and L15 raster swatches? (The preview assumes L11.) |
| P13 | Which ASCII punctuation and P7 symbols render in firmware text? |
| P14 | Does `compressMode` 1/2 work, and what is its encoding? |
| P15 | KB/s with pacing at 0/4/8 ms and with pipelined writes |
| P16 | Text-update latency on direct BLE |
| P17 | Do images survive a same-shape rebuild? |
| P18 | Do L2 single-pixel dots and 1 px dashes read cleanly, or shimmer? |
| P19 | Are two-ink 16 px icons (L11/L7) legible at 1x in sun? |

## 7. What `HudDocument` cannot express yet

Approval commits to this compiler work. The gallery shows targets that the
current document model cannot produce:

| Screen | Gap |
| --- | --- |
| confirm_high_risk | `HudConfirmBlock` now carries `risk`, `ttl`, `nonce` (B0c slice 1) and `stakes` (B0c slice 6); stakes render as a frame text line above the prompt. The subject-band hero raster waits on the image path. |
| All decisions | The fixed decision frame (prompt, stacked answers, cursor) is now one compiler layout (B0c slice 5); deadline and risk ride the header status strip (slice 1). The subject band raster waits on the image path, and the agent-name header needs an agent field on decision blocks (wire B2). |
| choice_paged | §5.5 calls for a firmware list. Direct BLE has no list container, so the target is text plus a raster cursor. |
| Read-only footers | Provenance (source, freshness) now compiles to the footer (B0c slice 1). |
| Header status strip | Countdown and risk tags now render in the header status line (B0c slice 1). `statusIconIds` exist but nothing renders them for pixel drivers. |
| Figures | Stat, spark, line and bar now carry their series data in `PageLayout.figure` (B0c slice 4) next to the text fallback. Raster rendering waits on the image path. |
| Rows, tiles, cards | Rows now pack side-by-side (B0c slice 2). Tiles and cards still flatten to stack order, and image-container assignment is missing pending a raster image path (no `HudImageBlock` in the doc model yet). |
| Gestures | Aligned (B0c gesture slice): the compiler emits §6 hold = focus on `holdGestures` surfaces and keeps the degraded swipe-cycles-focus branch elsewhere; high-risk taps are gated on hold-to-focus or two consecutive focus swipes. |

## 8. What lands after approval

1. The compiler targets the scene model. `HudDocument` compiles to the
   container plan the gallery shows, with figure data carried in
   `PageLayout` and header and footer placed in their regions.
2. Golden PNGs regenerate from compiled documents. The `GlassScene`
   gallery becomes the expected output.
3. Document lint (`lintDocument`) and the scene checks run together in
   `tool/render_hud_preview.dart`.
4. `G2_HUD_DESIGN_SYSTEM.md` §2.4/§2.5/§8 absorb the approved parts of
   this document.

## 9. Owner decisions and round 2 (2026-12-18)

Decisions on §5:

1. **Channel rule: adopted.**
2. **Focus: cursor only.** First paint may be slow; moving focus must be
   fast. Decision answers keep a 1 px `rule` border, and the ▶ cursor (or a
   small dot) is the page's one focus element. A focus move re-sends only
   the cursor column, about 0.1 s.
   - A smaller indicator saves almost nothing. The column is already
     20 px, the image minimum. Moving a smaller image instead would change
     container geometry, which forces a rebuild. Below ~1 KB, the per-send
     overhead dominates.
3. **Proposed tokens: accepted.** Round 2 revisits raster type sizes; see
   "Fonts" below.
4. **Allowlist: test it.** Probe P13 is built.
5. **Icons.** nod icons may be used, with the owner's permission; the
   attribution line still needs a decision before commit. Phosphor
   duotone (MIT, `Copyright (c) 2023 Phosphor Icons`) is under evaluation.
   Its 0.2-opacity body plus full-weight stroke maps one-to-one onto the
   two-ink model.
6. **Texture: keep it**, scattered through designs, as long as the cost
   stays small.

### Fonts: findings

- The 8×8 pixel face was only ever the preview's stand-in. The firmware
  draws text in its own font. Its measured advances (`n` 11, `i` 4, `m` 16,
  digits mostly 12) fit a Helvetica-style sans at ~20 px. Nothing on this
  path lets us change it.
- **There is no performance reason for a pixel font.** An image costs width
  × height × 4 bits whatever is drawn: thin, thick, anti-aliased or pixel
  type cost the same raw bytes. A glyph atlas saves only phone CPU, which
  is already negligible.
- Compression would reward fewer lit pixels and fewer edges, but only
  slightly. Measured on the 24-screen gallery: raw 390 KB, LVGL RLE 61 KB,
  LZ4 46 KB, zlib 23 KB (17×). A dense anti-aliased page goes from 20.8 KB
  raw to 3.0 KB with zlib.
- Levers, by size:
  - compression (P14);
  - image reuse across rebuilds (P17);
  - packet and fragment pacing (P15: 8 ms after each packet and 40 ms
    between 4 KB fragments at design time; production now paces 0/40 per
    the 2026-12-18 owner decision);
  - image area and send count.
- Anti-aliasing suits a 16-level panel. In sun only four levels separate,
  so soft edges harden into a slightly bolder glyph. P20 checks this.

### Directions explored (two screens each, on the artifact page)

- **A · Pixel.** The round-1 style, now with cursor-only focus.
- **B · Phosphor.** Inter for firmware-text previews and raster type,
  Phosphor duotone icons, thin rails, a light 68 px hero, a dot cursor.
- **C · Instrument.** Inter for words, dot-matrix numbers (round dots
  with ghost centres), duotone icons, a caret cursor and a draining
  dot-countdown.
  - C's dashed answer underlines cannot ship as drawn: an image under a
    text row is not allowed. In a build, the answers go borderless.

Exploration renders are made by a scratch tool (resvg + Inter + Phosphor,
quantized to 16 levels). The chosen direction will need a pure-Dart path:
a pre-rasterized 4-bit glyph and icon atlas generated offline and
committed with its licence notices.

### Design probes built (app 1.0.0+205, Calibration probes → Design probes)

| Probe | Payload | Records |
| --- | --- | --- |
| P12 | Firmware text beside raster rows at L15/L11/L8/L6/L4 | the level firmware text matches |
| P13 | Raw indexed punctuation and symbols, lines p1–p5 | missing indexes |
| P14 | Self-labelled images: mode 0 raw, mode 1 LVGL-RLE, mode 1 zlib, mode 2 LZ4, mode 2 zlib | which names render |
| P15 | One 20.8 KB image at packet/fragment pauses 8/40, 4/40, 0/40, 0/0 ms | completeness on glass; write times in the log |
| P17 | Image, then a same-shape rebuild with no image | whether the image persists |
| P20 | Two pre-rendered legibility pages (type; icons, strokes, textures, focus marks) | unreadable rows, shimmer, preference |

Probe-only code paths:

- `G2Protocol.calibrationEncodedImageFragments` carries an explicit
  `compressMode`.
- `sendCalibrationImage` gains optional `compressMode`, packet and
  fragment delays, and text geometry.
- `sendCalibrationSameShapeRebuild` is new.

Every production write keeps its defaults (mode 0, 8 ms, 40 ms). Pre-rendered
P20 pages live in `lib/src/glass/design_probe_assets.dart` with their
licence notices.

Tooling note: `tool/install_android_workbench.sh` built and installed
1.0.0+205 (Android reports versionCode 205). It then stopped in model
staging, because `sha256sum --check --status` is not supported by the host's
`sha256sum` on macOS. The models from the previous install were already on
the phone.

## 10. Round 3 (2026-12-18): direction B chosen

Probe readings are recorded in CALIBRATION.md ("Design probes P12–P20").

- **Direction B (Phosphor) is the owner's choice**: Inter for all type,
  Phosphor duotone icons, thin rails, a light hero, and a dot cursor.
- **Interaction glyphs are custom, not hands**, built from dots and arrows:
  - tap: a dot in a dim ring;
  - hold: a dot in a heavy bright ring;
  - double-tap: two dots;
  - swipe: chevrons over a dotted track.
- **Icon contrast**: ink L15 over a body at L3 in the renders, pending
  P21's column choice.
- **Firmware text at L8** in every preview (P12). Raster values at L11 now
  outrank words, which suits B: the hero and the numbers lead.
- **Texture dots ≥ 2 px** (P20).

Proposals awaiting owner go-ahead (each changes production behaviour):

1. **LZ4 for production image sends** (P14). Encode every image container
   as an LZ4 block with `compressMode` 2. This is about 8.5× fewer bytes
   across the gallery. It changes the BLE image path, so it needs explicit
   approval plus the P22 timings.
2. **Extend `sanitizeG2DisplayText`** to the P13-verified set: ASCII
   punctuation, `● ○ ▶ ▷ … × – — ° ± € · $`, and not `✓`. This changes
   what transcripts and agent text show on the glasses.
3. **Pure-Dart port of B.** Generate a 4-bit Inter glyph atlas and a
   Phosphor subset offline, and commit them with their licence notices.
   `HudCanvas` then draws them, the compiler targets the scene model, and
   the goldens regenerate.

### Owner approvals (2026-12-18, after design review)

The owner closed the design phase ("the design is complete") and, on
review of this proposal, approved the two gated production changes:

1. **LZ4 in production: APPROVED.** `updateImageFragments` keeps the LZ4
   block default (mode 2 when it shrinks, raw mode 0 otherwise). P22 write
   timings become a follow-up hardware read, not a landing gate.
2. **Allowlist extension: APPROVED.** `sanitizeG2DisplayText` keeps the
   P13-verified set (everything except `✓`, which stays raster-only).
3. **Image-send pacing 0/40: APPROVED** (owner, after the P22 read).
   Production image fragments stream with no inter-packet pause and a
   40 ms pause between fragments: P15 showed the pauses are not needed for
   correctness on this pairing and P22 measured ~2.1x faster wall time at
   zero pacing. The owner pulls back if problems appear.

**P22 was read** the same day (app 1.0.0+207, times pulled from the
`calibration timing` logcat lines): LZ4 shrinks the probe page 4.18x and
writes it ~3.8x faster at either pacing, confirming the approved default;
the full table is in `CALIBRATION.md`. Nothing is left open from the
design stage.
**P21 was read** the same day: column D (ink L15 / body L2) looks best and
all round-2 gesture glyphs are approved, so the two-ink pairing is
finalized at 15/2 (`HudIconTone`). The nod-vs-Phosphor attribution line is
moot: Phosphor (MIT) is the committed icon set and no nod-style assets are
committed.
