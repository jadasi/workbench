# G2 HUD Calibration Record (B0b)

Findings for the probes in [PHASE_B_PLAN.md](PHASE_B_PLAN.md) §B0b, run
through the in-app **Calibration probes** page (Tools → Glasses display →
Calibration probes). Each probe sends a deterministic payload over the
existing G2 display path; the app log carries only probe labels, byte
counts, and write timings — never personal content.

- Device under test: `<phone>` + `<g2-serial>` (record locally, never here)
- Firmware: 2.5.0.14 (pinned)
- App revision: 1.0.0+200 (B0b rerun build), 1.0.0+202 (rerun-3b,
  inverted P11), 1.0.0+203 (pulse-race fix — verified: P11/P8 render),
  1.0.0+204 (font-bit-order fix — see P11; hardware re-read pending)
- Date: 2026-12-17 (run 1), 2026-12-18 (rerun: P1/P2/P3/P5/P6/P7/P9/P10;
  rerun-3: P1/P5/P6/P11 on app 1.0.0+201; rerun-3b: P1/P6/P8/P11)

Candidate wire fields (inferred from SDK `TextContainerProperty` order,
**observation decides**):

- `textColor` brightness 0–4 → text object field **13** (SDK 0.0.14+)
- `zOrderIndex` → text object field **11** (SDK 0.0.12+, all-or-nothing
  per page, unique values)

Rerun note — display reliability: the rerun observed intermittent blank
pages. P1 displayed nothing; the first P10 run displayed every corner
except TR; a later P10 run displayed nothing; P6 displayed nothing. P2,
P5, P7, and P9 payloads displayed normally. The rerun-3 session (same
day, after reconnecting the phone) blanked P11 and only partially
displayed P5 ("only a few of them showed"), but P6 and the P1 ladder did
display. Blanking is intermittent across sessions and not tied to a
specific payload. Results below come from the successful displays
(payloads are self-identifying by label). Blank-page reliability is a B2
concern (rebuild + settle timing over direct BLE) and is recorded with
the wire findings.

Rerun-3b observation (2026-12-18, same session, revised same day): after
15+ page rebuilds in one app session (P6, 7× P5, P1, P10 sweeps, then
3× P11 and 2× P8), near-white image payloads **stopped painting** while
the page text still updated ("the glasses title changes"). Every attempt
completed a full rebuild + settle + all fragments at normal ~3 s /
7.2 KB/s timing with clean BLE acknowledgements and no app-side errors.

A recovery attempt revised the initial "firmware display-state wedge"
reading: after a full G2 disconnect/reconnect (session counter reset
confirmed in the RX log), P1 still displayed but P6 and P11 still
blanked — the failure survived reconnect and was **not** whole-pipeline.
The same dark P1 ramp rendered at 09:41 while P6/P8/P11 (near-white
fields) blanked before and after on the byte-identical send path. A
third session then inverted the polarity reading entirely: P6 rendered
while P1, P8, and P11 blanked. Blank/no-blank therefore tracks **neither
session state nor bitmap polarity**.

Root cause found (2026-12-18, app 1.0.0+203): the Hub visualizer pulse
writer and the calibration probes share the **same `img-10` image
container**. With audio streaming, `_handleAudioAnalysis` reschedules a
pulse `updateImage` write at least every 350 ms whenever the quantized
activity level changes; `sendCalibrationImage`/`sendCalibrationTextPage`/
`sendCalibrationOverlayPage` set `_pageCreated = true` without suspending
that writer, so pulse writes (each with their own fragment session)
interleave with the probe's multi-fragment stream into one container.
Firmware reassembly of the probe image is corrupted while the page
rebuild text still renders — exactly the observed "title updates, image
blank" signature, intermittent and payload-independent, surviving
reconnect. Fix: a `_calibrationDisplayActive` flag suspends pulse
scheduling, sending, and in-flight pulses (`isCurrent`) for the duration
of every probe send; the next audio-analysis snapshot resumes pulses
automatically. **Confirmed on device (app 1.0.0+203, rerun-4):** with the
fix, P11 and P8 render cleanly and the blanking is gone. B2's page arbiter
must still enforce a **single-writer rule per image container** (pause the
visualizer for every full-page push, not just reconnect recovery).

## P1 — Intensity ramp

Run 1 payload: 288×144, 16 horizontal bands, one per 4-bit level (15 top →
0 bottom), via fragmented `updateImage`.

| Condition | Distinct levels observed | Notes |
| --- | --- | --- |
| Indoor | gradient smooth; top ~4 bands indistinct | owner wants bigger steps, favoring the dim ("transparent") end |
| Outdoor | superseded | measured on the 8-band rerun ladder instead (rerun-3) |
| Bright sun | superseded | measured on the 8-band rerun ladder instead (rerun-3) |

Rerun payload: 8 labeled bands `L15 L11 L8 L6 L4 L2 L1 L0` top →
bottom — wider steps clustered toward the dim end, each band stamped with
its level in contrasting ink.

Rerun result (owner, authoritative): the P1 page itself **never showed**
(standalone display failure — see the rerun reliability note), but the
same ramp sent via the P10 sweep displayed and **all levels looked
good**: the widened steps toward the dim end resolved cleanly. The P1
page-layout failure is a delivery/display issue, not an encoding issue;
the band design itself is validated.

| Condition | Distinct levels observed | Notes |
| --- | --- | --- |
| Indoor | all 8 bands distinct (via P10 ramp) | P1 standalone page blank; rerun-2 reliability |
| Bright room, panel 40% | all 8 bands distinct | rerun-3, 2026-12-18 |
| Bright sun, panel max | top 4 bands only: L15/L11/L8/L6 | L4/L2/L1/L0 indistinguishable |

Rerun-3 result (owner, authoritative, 2026-12-18): staring into the sun
at max panel brightness, only the **top 4 bands** (L15, L11, L8, L6) are
distinguishable; at 40% panel brightness in a bright room **all 8 bands**
are fine. Owner decision: **keep high-visibility elements at L6 or
above** — L6 is the dimmest sun-legible band.

Result → focus/primary/secondary/rule/ghost token levels: the ladder is
validated in both conditions. Normal/bright-room use can span the full
range; any element that must survive sunlight gets a **≥ L6 floor**, now
encoded as `HudTokens.intensityHighVisibilityFloor`. Remaining before the
owner's golden review: none — the P11 mirror read is resolved (see P11).

## P2 — Stroke visibility

Run 1 payload: 1/2/3 px ink strokes at levels 15/11/7/4/2/0 on a white
field. Observation: 5 groupings visible (level 15 on white is invisible by
construction), "only the thickest 3 are legible" — ambiguous between "3
thickest groups" and "3 px strokes only".

Rerun payload: 15 labeled rows `L<level> <thickness>px`
(levels 11/7/4/2/0 × 1/2/3 px), label in the left gutter, stroke right.

Rerun result (owner, authoritative): all rows legible **except that only
the 3 px stroke was legible at level 11**; owner caps usable darkness at
L7 ("I'd cap it at l7"). One anomaly, confirmed systematic in a follow-up
question: the label letters **appeared mirrored, but in the right order**,
and the P5 size stamps were mirrored too — while P10's corner ramps
landed at their declared corners (no whole-image flip) and the P2 row
order was correct. Glyphs mirrored with layout and order intact pointed
away from `build4Bit` (a nibble-order bug would scramble pixel pairs,
not mirror glyphs); the disambiguating test was **P11** (below). RESOLVED:
the mirroring was a source-side font blit bug (LSB-first table blitted
MSB-first), not firmware — see the P11 root-cause paragraphs. Does not
invalidate the stroke/level findings above, which were read from position
and thickness, not label text.

| Level | 1 px | 2 px | 3 px |
| --- | --- | --- | --- |
| 15 | n/a (invisible on white) | n/a | n/a |
| 11 | no | no | yes |
| 7 | legible | legible | legible |
| 4 | legible | legible | legible |
| 2 | legible | legible | legible |
| 0 | legible | legible | legible |

Result → minimum visible stroke width per token: at L11 the floor is 3
px; at L7 and darker, 1 px is legible. Owner decision: **cap rule /
secondary stroke levels at L7** so 1 px hairlines stay safe. Mirrored
label letters recorded as an open observation (see above).

## P3 — textColor existence

Run 1 payload: five full-page text pages, `LEVEL 0`…`LEVEL 4`, candidate
field 13, 2.5 s apart. Observation: no text-color levels discernible;
owner suspected render wait time.

- Field 13 accepted by firmware: PENDING rerun disambiguation (resolved
  by the rerun result below)
- Perceptibly distinct levels: none observed in run 1

Rerun payload: a control page **without** field 13 first
(`P3 CONTROL - no field 13`), then the five level pages 3 s apart. If the
control renders and the levels do not, field 13 breaks the page; if all
render identically, field 13 is ignored.

Rerun result (owner, authoritative): **no display for any level**; the
control page **did display**. Control rendered without field 13, every
level page blanked → **field 13 breaks the page**. Definitive, not a
blank-page-reliability artifact: the control proves the page shape
delivered while the field-13 pages did not.

- Field 13 accepted by firmware: **no — pages carrying field 13 do not
  render** (control-vs-level disambiguation, rerun 2026-12-18)
- Perceptibly distinct levels: n/a — no level page rendered

Result → **no textColor on this path**; hierarchy stays position +
borders only (per design-system §2). Note the panel itself is a
16-shade monochrome (greenish) display, so "color" can only ever mean
brightness.

## P4 — zOrderIndex (text over image)

Run 1 payload: full-height text container over a centered 288×144 ramp
image; sent twice per pair (z 0 then z 1), two pairs run. Observation:
only the ramp was visible in both orders — text never rendered over the
image.

- Declaration order (z=0): text renders `hidden` (behind opaque image)
- z-order 1: text renders `hidden` (behind opaque image)
- All-or-nothing confirmed: not observable — field 11 gave no visible
  effect in either direction

Result → whether text-over-image may be used: **no**. Image containers
composite opaque over text; this matches the on-device field guide
("never overlap image and text containers"). HUD rule: image and text
containers occupy disjoint regions.

## P5 — Image transfer timing

Run 1 payload: one 144×72 reference, then four sequential 144×72 tiles
(1.5 s apart); connection log records measured fragment-stream write time
(750 ms post-rebuild settle excluded). All four tiles looked the same
size, each taking about a second to appear.

| Size | Bytes | Write time (ms) | Notes |
| --- | --- | --- | --- |
| 64×64 | ~2.2 K | not measured this run | single fragment; existing test-drawing path |
| 144×72 (×5) | 5302 | 697–777 | 2 fragments each |
| 288×144 (×8) | 20854 | 2866–3179 | 6 fragments each |

Effective direct-BLE throughput ≈ 7 KB/s (field guide reports ≈ 25 KB/s
via the Even-app host path). Per-frame image budget for the HUD: a single
144×72 tile is sub-second (~1 fps ceiling); a full 288×144 canvas is ~3 s
(~0.3 fps). Image-heavy HUD motion must stay small (gutters, cursors) or
text-driven; multi-tile full-page frames tear (tiles paint sequentially).

Run-1 gap: the probe only sent identical 144×72 tiles — the owner's "all
four tiles looked the same size" is expected, because the planned size
sweep was never sent (the "64x64 reference" also sent a 144×72 tile).
Rerun payload: the planned sweep first — 64×64, 288×112, 288×144, each
stamped with its dimensions — then the four sequential tiles.

Rerun result (owner, authoritative): **all appeared to display** — the
size sweep and all four tiles rendered. Per-size write timings were not
reported by the wearer; the measured values live in the phone's
connection log, so the 64×64 and 288×112 timing rows above stay
unmeasured until those numbers are pulled from the log or a future run.
The size-vs-time relationship is therefore still inferred from run 1
(≈ 7 KB/s) rather than measured across the sweep.

Rerun-3 addendum (2026-12-18, timings recovered from the phone's
logcat `calibration timing` lines after the session):

| Size | Bytes | Write time (ms) | Throughput |
| --- | --- | --- | --- |
| 64×64 | 2166 | 291 | ≈ 7.4 KB/s |
| 144×72 tile (×4) | 5302 | 723 / 754 / 764 / 737 | ≈ 7.0–7.3 KB/s |
| 288×112 | 16246 | 2262 | ≈ 7.2 KB/s |
| 288×144 | 20854 | 2905 | ≈ 7.2 KB/s |

Write time is **linear in byte count** at a stable ≈ 7.2 KB/s across all
four sizes — the ≈ 7 KB/s direct-BLE budget from run 1 is confirmed by
measurement, not just inference. (The same session logged the P6
288×144 page at 2886 ms, consistent.) Display reliability in rerun-3:
"only a few of them showed" — partial blanking again; the timings above
are BLE-write measurements and are independent of what rendered.

## P6 — Safe area

Run 1 payload: three 1 px borders at 0/8/16 px insets on white.
Observation: two borders visible; inset identity unconfirmed (see the
placement finding below — the image did not land at its declared
geometry, so inset mapping from this run is unreliable).

- Inset 0 visible: coincides with the image border by design — not
  distinguishable as a separate line (owner predicted this)
- Inset 8 visible: yes (one of two interior lines, rerun-3)
- Inset 16 visible: yes (one of two interior lines, rerun-3)

Rerun result (2026-12-18 rerun-2, owner, authoritative): **nothing is
displayed** — the borders page blanked entirely. With placement resolved
by the P10 rerun (declared geometry honored), this is most likely the
same intermittent blank-page failure rather than a borders-specific
finding; a re-read is still required.

Rerun-3 result (2026-12-18, owner, authoritative): the page **displayed**
— a white box with **two** interior border lines visible; the owner
expected the 0 px line to be lost at the box edge, and it was. Two new
observations:

1. **Default placement is centered.** The box appeared centered on the
   display, not filling it. This is expected geometry, not a fault: the
   image container is 288×144 on a 576×288 display, so it can never fill
   the display, and the probe sends no explicit offset — the firmware
   centers it. New wire finding: `updateImage` with no declared position
   renders centered.
2. The display's **own** safe area (how close content can get to the
   physical display edge before it is cut off or dim) is still untested:
   a single 288×144 container cannot span the display, and centered
   placement keeps all borders away from the edge. Testing it needs the
   P10-style corner placement of this payload.

Result → safe margin assumption (16 px): the interior 8 px and 16 px
borders render and are distinguishable from each other; the 0 px border
is only meaningful when the image edge itself is the thing under test
(corner placement). Full display-edge safe-area read: PENDING optional
follow-up (corner-placed safeArea payload); does not block token
finalization, which uses the conservative 16 px margin already.

## P7 — Glyph allowlist

Run 1 payload: raw (unsanitized) text page with box-drawing `─ │ ┌ ┐ └ ┘`,
arrows `→ ← ↑ ↓`, blocks `█ ▓ ▒ ░`, bullets `• · □ ■`. Observation: all
four lines rendered; "4 for each except just 2 blocks" — read as: every
family rendered except the blocks line, where only 2 of the 4 block glyphs
appeared (which 2 is unconfirmed).

| Glyph class | Renders | Becomes box/blank |
| --- | --- | --- |
| Box drawing | all 6 (per run-1 reading) | |
| Arrows | all 4 | |
| Blocks | 2 of 4 (unconfirmed) | 2 of 4 |
| Bullets | all 4 | |

Rerun payload: every probe glyph now carries its 1-based index
(`block 1█ 2▓ 3▒ 4░`), so the rerun identifies exactly which glyphs fail
instead of counting them.

Rerun result (owner, authoritative): all lines displayed; **blocks 2 and
4 fail** — `2▓` and `4░` do not render, while `1█` and `3▒` do. Box
drawing, arrows, and bullets all render (consistent with run 1). The
allowlist decision is now per-glyph: exclude `▓` and `░`; `█` and `▒`
are field-verified present.

Result → update `sanitizeG2DisplayText` allowlist decision: keep the
current conservative allowlist for app text (the probe page is the only
unsanitized path). The field-verified glyph set `● ○ ▶ ▷ ■ □ ✓ · …` is a
candidate extension for HUD status glyphs, pending owner review. Blocks
stay excluded.

## P8 — Raster font legibility

Run 1 payload: bundled 8×8 preview font at 1×/2×/3× on white. Observation:
all three sizes readable.

- Smallest readable size at normal distance: `1x`
- Result → raster font floor for the HUD: 1× (8 px) is legible; design
  system keeps 1× for compact rows and 2×/3× for emphasis.

## P9 — Hold delivery (codes 9/10)

Run 1 payload: text page `HOLD TEST`, then temple holds of ~2 s. Owner
observation (authoritative): **hold did not work** — the probe monitor
only detected swipe up/down; no hold response appeared on the glasses or
the phone. Ring: n/a (no ring paired).

An earlier revision of this entry claimed captured logcat showed type 9/10
events during the holds and concluded delivery worked. That claim is
**unreconciled** with the wearer observation and cannot stand as a result:
the run-1 decoder named codes 9/10 only `unknown_9`/`unknown_10`, and
consumed events never reached the visible-gesture state the monitor reads,
so neither screen could confirm a hold while the wearer was watching.
Hold delivery stays **UNVERIFIED** until the rerun settles it.

Rerun instrumentation (built): `decodeG2Gesture` now names codes 9/10/11
(`hold_start`/`hold_release`/`tap_then_hold`), and `G2Connection` exposes
the last decoded event regardless of consumption
(`lastDecodedGesture*`); the probe monitor shows name, type, and consumed
flag for every event. A hold that arrives but is consumed by firmware or
the app now shows on the phone as `hold_start ... consumed=true`; a hold
that never arrives shows as nothing between swipes.

| Question | Result |
| --- | --- |
| Temple hold → ordered hold_start (9) / hold_release (10) reaching the app | **yes** — rerun monitor showed hold start and release |
| Hold consumed by firmware (global Menu) with no app event | no — events reached the app monitor |
| Ring hold | n/a — no ring paired |

Rerun result (owner, authoritative): the monitor line showed **hold
start and hold release** during the temple holds, `consumed=false`, and
the pairs arrived in order (start → release). The run-1 "hold did not
work" reading is superseded: firmware 2.5.0.14 delivers holds over the
direct-BLE path, unconsumed and ordered, and the rerun instrumentation
(named codes + consumed-event exposure) made them visible.

Result → gesture mapping: hold delivery is **proven** — ordered,
unconsumed 9/10 pairs — so the v3.1 primary model (tap = select,
hold = focus, double-tap = back) is the confirmed working model; the
swipe-cycles-focus fallback stays documented only as the degraded
branch for endpoints where delivery is not proven (e.g. ring, untested).

## P10 — Image placement (added after run 1)

Run 1 observation: **every** probe image appeared small and in the
bottom-right third of the visible display, not at its declared centered
geometry (288×144 ramp centered at 144,72 would span half the canvas).
Candidate explanations, to be separated by the corner sweep:

1. the rebuild ignores image-container geometry and the firmware keeps
   the POC page's image slot (256,208,64×64), scaling oversized images
   into it;
2. the full-width text container (0,0,576,190) pushes or clips the image;
3. projection/FOV offset (the visible area is not the full canvas).

Rerun payload: the labeled ramp at the four corners
(0,0 / 288,0 / 0,144 / 288,144), then centered with the same text layout
as P1, 2.5 s apart. Record where each ramp lands.

Rerun result (owner, authoritative): on the successful P10 run **every
corner ramp displayed at its declared position except TR** (top-right),
which was missing; a later P10 run displayed nothing at all (same
intermittent blank-page failure as P1/P6). Findings:

- Declared image-container geometry **is honored** on this path: ramps
  landed at the corners they were sent to, not in one fixed slot.
  Explanation (1) — "firmware keeps the POC page's image slot" — is
  **ruled out**.
- The single TR miss and the fully blank run are delivery/display
  failures, not placement rules; B2 must treat image pushes as
  best-effort with repaint/verify, not fire-and-forget.
- Run 1's "small, bottom-right third" reading is most consistent with
  explanation (3) (projection/FOV offset) plus run-1 delivery quirks;
  coordinates themselves are usable.

Design impact: full-canvas image pages remain possible on the direct-BLE
path; the constraint is reliability (blank pages, dropped corners), not
geometry. Keep the disjoint text/image rule from P4.

## P11 — Mirror orientation (added after the 2026-12-18 rerun)

The rerun showed rasterized labels (P2) and size stamps (P5) appearing
mirrored, while P10's corner ramps landed at their declared corners and
the P2 row order stayed correct — so the mirroring is not a whole-image
flip at the placement level, and the bundled font table is standard
MSB-left VGA data. The existing field-verified image paths
(`testPattern`, `audioActivityPulse`) are symmetric and never exercised
horizontal orientation, so this could not be resolved from prior evidence.

Probe payload (built): one unambiguous 288×144 frame — solid block in
the top-left corner, right-pointing triangle (vertical edge left, apex
right), and the digits `2345` at 2×.

| Observation | Conclusion |
| --- | --- |
| Block right + triangle pointing left + text reversed | whole-image horizontal mirror |
| Block left + triangle right + glyphs flipped in place | per-glyph render artifact |
| All as declared | no reproducible mirroring; rerun labels were a perception/timing artifact |

Result (rerun-3, 2026-12-18): **nothing displayed** — the app reported
the send completed, but the page blanked; this is another instance of
the intermittent blank-page failure (the payload is unit-tested and uses
the same `build4Bit` + `sendCalibrationImage` path as the P10 ramps that
displayed; its `calibration timing` log line could not be recovered
because the phone dropped off ADB mid-session). The mirror question is
**still open — needs a re-read**; if it blanks again, retry a few times
since blanking is intermittent, not payload-specific. If mirroring is
real, every rasterized HUD label/figure in B2+ inherits it and the
display path needs a correction step (or mirrored-source convention);
the token and stroke findings are unaffected because they were read from
position and thickness.

Rerun-3b update (2026-12-18): three more P11 sends blanked during the
near-white paint-failure window, and one more blanked on the inverted
dark-field build (1.0.0+202) in a session where P6 rendered while P1
blanked — polarity is irrelevant. The intermittent blanking is now
attributed to the visualizer-pulse/`img-10` container race (see the
rerun-3b reliability note and its root-cause paragraph); the fix ships
in app 1.0.0+203. P11 stays inverted to a dark field with white ink
(same geometry and unambiguous reading) for the verification re-read.

Rerun-4 result (2026-12-18, app 1.0.0+203, owner, authoritative): with the
visualizer-pulse fix, P11 finally rendered and gave the decisive reading:
**block top-left and triangle apex right** (both procedural shapes correct),
but the digits `2345` were **mirrored in place** with order preserved. The
companion P8 raster page (`AGHM 0123`) showed the same per-glyph mirroring.
On the decision table this is "block left + triangle right + glyphs flipped
in place" — but a per-glyph *render* artifact is physically impossible for a
raster pipeline (mirroring glyphs would mirror the block/triangle too), so
the only self-consistent explanation was that **the source glyphs themselves
were mirrored**.

Root cause (found 2026-12-18 — our bug, not the firmware's): the bundled
`kFont8x8Basic` table is byte-faithful to the upstream public-domain
font8x8 (Daniel Hepper), which stores each scanline **bit 0 = leftmost
pixel** (LSB-first). The table header comment wrongly claimed "bit 7 the
leftmost pixel," and both consumers — `calibration_probe.dart` `_paintText`
(the glasses raster path) and `hud_preview_renderer.dart` `_drawGlyph` (the
phone preview + goldens) — blitted **MSB-first** (`1 << (7 - column)`),
mirroring every glyph in the source. The polarity theory and the
firmware-decode theory are both ruled out: the source BMP round-trips
correctly through `build4Bit` (the P11 block/triangle landed exactly as
declared) and the firmware renders the raster verbatim. The same bug also
mirrored the text in the phone-side preview and in every committed golden.

Fix: blit LSB-first (`1 << column`) in both consumers and correct the header
comment. Verified by rendering the directional glyphs (`<`, `>`, `/`, `2`,
`5`, `F`, `G`, `L`) under both conventions — only LSB-first produces the
true shapes — and pinned by a new orientation regression test
(`test/glass/preview_font_orientation_test.dart`). Shipped in app
1.0.0+204; the hardware re-read (P11/P8) is the remaining confirmation,
and the goldens are regenerated with the corrected blit.

Result → **rasterized-text mirroring is resolved as a source-side font blit
bug; no firmware correction step or mirrored-source convention is needed.**
B2 rasterizes text with the corrected `_paintText`/`_drawGlyph` path and the
mirroring cannot recur (the orientation test pins it). The P2/P5/P8/P11
"mirrored labels" observations were all this single bug; the stroke/level/
geometry findings they accompanied are unaffected.

## Wire findings from run 1 (not probe-specific)

- **Fragment acknowledgements**: the firmware ACKed every image fragment
  with the container id, name, session, total size (20854), zero-based
  fragment index (omitted when 0), fragment size (4096), and a constant
  field-8 value of 4 (decode pending). Current sends are fire-and-forget;
  B2 can gate reliability on these ACKs.
- **Application fragment limit confirmed**: one image-update message above
  4096 bytes is silently dropped (run-1 pre-fix failure: 20854-byte ramp
  never rendered; fragmented 6×4096 render fine).
- **Rebuild + image works on the direct-BLE path**: the field guide's
  "image channel binds to the startup page; rebuilds break pushes"
  constraint is an Even-app-host artifact; here rebuild → 750 ms settle →
  fragments renders reliably.
- **Rerun: intermittent blank pages** (2026-12-18): P1, P6, one P10 run,
  and (unconfirmed) the P3 control page displayed nothing, while other
  probes in the same session displayed fine. Same-session variance rules
  out a payload-format cause; the leading diagnosis is the visualizer-
  pulse/`img-10` container race in the rerun-3b reliability note (fix in
  1.0.0+203, verification pending). Until confirmed, treat image pages as
  best-effort and add repaint/verify (or fragment-ACK gating, above) in
  B2, plus the single-writer rule per image container.
- **Panel**: 16-shade monochrome (greenish); "color" in any UI discussion
  means brightness only.

## Field-guide constraints adopted for B2 design

From the on-device-verified `even-g2-development` field guide (SDK
0.0.10–0.0.12 host path; direct-BLE divergences noted above):

- ≤8 text containers, ≤4 image containers (each ≤288×144), ≤12 total per
  page; image dimensions must match the container exactly.
- Same-shape rebuilds redraw near-seamlessly; shape-changing rebuilds
  visibly clear the screen. Reserve shape changes for screen switches.
- Text updates cost 200–2000 ms on glass; design for a ~2–5 updates/s
  ceiling (discrete steps, not animation).
- Missing glyphs render as nothing (`⌖`, `▸` absent; `● ○ ▶ ▷ ■ □ ✓ · …`
  verified present). Screenshot-verify any new glyph.
- Swipes chip container borders; pages with borders must repaint on every
  gesture.
- IMU reports pitch/roll only (no yaw); head-yaw UX needs a fallback.

## Completion gate

B0b is complete when P1–P10 all have recorded results, final token values
are in `hud_tokens.dart` with `isProvisional = false`, and the golden set
is regenerated with the final tokens and owner-reviewed.

Status after the 2026-12-18 rerun-4 session:

- **P11 mirror orientation: RESOLVED and hardware-confirmed** — the
  rasterized-text mirroring was a source-side font blit bug (LSB-first
  table blitted MSB-first), not the firmware; fixed in both consumers,
  pinned by an orientation regression test, and the goldens are
  regenerated with the corrected blit. Owner re-read on app 1.0.0+204
  (2026-12-18): everything renders correctly on the glass.
- **Tokens finalized**: `isProvisional = false`, ≥ L6 high-visibility floor
  (`intensityHighVisibilityFloor`), L7 rule/secondary stroke cap
  (`strokeIntensityCap`).
- **Goldens**: regenerated with the corrected blit + final tokens and
  owner-reviewed (2026-12-18). Owner verdict: functionally correct and a
  solid start, but design/aesthetics are very lacking; the gallery must
  not stand as the visual standard. Aesthetic re-baselining is delegated
  to an agentic design pass — see `GOLDEN_DESIGN_HANDOFF.md`. The
  calibration gate (measured results, tokens, orientation) is closed;
  the design standard is an open follow-up owned by that pass.
- Optional, non-blocking: display-edge safe-area read via corner-placed P6
  payload.

Resolved by the rerun: P2 stroke floors, P3 (field 13 breaks the page —
definitive), P7 per-glyph blocks, P9 (ordered unconsumed 9/10 pairs),
P10 (declared geometry honored). Resolved by rerun-3: P1 (sun: top 4
bands L15/L11/L8/L6; bright room 40%: all 8; high-vis floor L6), P5
(per-size write timings recovered — linear ≈ 7.2 KB/s), P6 (page
displayed; 8 px + 16 px borders visible; 0 px coincides with the image
edge; default placement centers the container).
## Design probes P12–P20 (golden standard, app 1.0.0+205)

Owner readings, authoritative (2026-12-18). Payloads and rationale are in
[GOLDEN_STANDARD_PROPOSAL.md](GOLDEN_STANDARD_PROPOSAL.md) §9.

| Probe | Result | Consequence |
| --- | --- | --- |
| P12 firmware text level | Firmware text matches raster **L8** | Words sit below raster `primary` (L11); raster values and marks outrank text. The preview draws firmware text at L8. |
| P13 punctuation allowlist | Everything renders **except `✓`** (p4 index 5): `. , : ; ? ! % - / ( ) ' " + @ # & * = _ ~ ● ○ ▶ ▷ … × – — ° ± € $ ·` | Extending `sanitizeG2DisplayText` is evidence-backed; `✓` stays raster-only. |
| P14 compressMode | **Mode 0 raw and mode 2 with an LZ4 block render.** Mode 1 (LVGL RLE, zlib) and mode 2 zlib do not. | LZ4 is the stock-firmware image compression. Gallery images shrink 390 KB → 46 KB. |
| P15 pacing | All four sends (packet/fragment 8/40, 4/40, 0/40, 0/0 ms) rendered intact | The pauses are not needed for correctness on this pairing. Write times rotated out of the log; P22 re-measures them on screen. |
| P17 image persistence | A same-shape rebuild **clears the image** | Every rebuild re-sends every image. Interaction must update in place (cursor-only focus); rebuilds are for screen changes. |
| P20 legibility | Everything very legible. 1 px texture dots visible but not legible; 2 px dots good. Two-ink icons want more contrast: ink 15 / body 6 read best of three, with a darker body still preferred. | Texture dots ≥ 2 px. Icon body darker; P21 picks the pair. |

Follow-ups built in app 1.0.0+206: **P21** (icon contrast pairs a–f and the
round-2 gesture glyphs) and **P22** (LZ4 vs raw write times at default and
zero pacing, shown on the probe page).

## Design probes P21–P22 (app 1.0.0+206)

**P21 read** (owner, 2026-12-18): column **D** looks best — with the probe
page's a–f ordering (15/6, 15/4, 15/3, 15/2, 11/3, 11/2) that is meaning ink
L15 over body L2 — and all round-2 gesture glyphs (tap, hold, double-tap,
swipe, at 20/24/16 px) are approved. The two-ink icon pairing is finalized
at 15/2; `HudIconTone` in `hud_type.dart` already implements it (ink =
`intensityFocus`, body = `intensityGhost`).

**P22 read** (owner ran the probe 2026-12-18; times pulled from the
`calibration timing` logcat lines on the reconnected Pixel, app
1.0.0+207). One 288x144 page, 20,854 bytes raw:

| Send | Pacing (packet/fragment) | Wire bytes | Write time |
| --- | --- | --- | --- |
| raw (mode 0) | 8/40 ms | 20,854 | 2,873 ms |
| LZ4 (mode 2) | 8/40 ms | 4,993 | 757 ms |
| raw (mode 0) | 0/0 ms | 20,854 | 1,358 ms |
| LZ4 (mode 2) | 0/0 ms | 4,993 | 353 ms |

Consequences:

- LZ4 shrinks this dense page 4.18x (20,854 -> 4,993 bytes, 23.9%) and
  writes it ~3.8x faster at either pacing. The approved production LZ4
  default (GOLDEN_STANDARD_PROPOSAL.md §10) is confirmed by measurement.
- Wire throughput is pacing-bound, not compression-bound: ~6.6–7.3 KB/s
  at 8/40 ms pacing and ~14.1–15.4 KB/s at zero pacing, raw or LZ4. The
  pauses cost ~2.1x wall time, and P15 already showed they are not needed
  for correctness on this pairing. **Owner decision 2026-12-18: production
  image sends now pace at 0/40 ms** (no inter-packet pause, 40 ms between
  fragments) with the LZ4 default; the owner pulls back if problems
  appear.
- `HudTokens.imageBytesPerSecond = 7200` matches the raw old-default
  pacing rate (7.26 KB/s), so the transfer-time estimates built on it are
  now a conservative bound rather than a match.

## C1 — decision path on hardware (app 1.0.0+211)

Pixel/G2 with the R1 ring, Agent HUD on, the mock voice WebSocket server on
the computer reached through `adb reverse tcp:8787 tcp:8787`, scenario
`decision` (contract revision 5, two options, 300 s TTL).

- `ui.capabilities` arrived on ready with `contract_revision=5`,
  `slice_mode=true`, 23 components; the decision rendered with lint 0.
- Swipe down then swipe up on a one-page decision moved focus down and back
  (design system §6, v3.2); the highlight visibly followed.
- Single tap answered the focused option. The server received
  `decision.response` with `choice_id=go` and a request ID, and acked it.
- The glasses showed the receipt `go · sending`, then `go · sent`, and
  cleared it after about 2 s. The wearer confirmed every step.

Earlier on 1.0.0+210 the tap answered with no visible feedback and swipe did
not move focus, which produced the v3.2 amendment (receipts, hold wrap,
one-page swipe focus).

### C1 round 2 (app 1.0.0+212 to 1.0.0+215)

Passed, wearer-confirmed:

- Hold moves focus and wraps from the last option to the first; a tap
  answers (`choice_id=halt` received and acked).
- Six-option decision (`choices`) pages four options at a time; the answer
  reached the server.
- TTL expiry falls back to the ambient document.
- A 20-line titled document (`paged`) shows every line, a blank row between
  lines, the title on the last row, and swipe paging with the indicator.
- The ambient status page appears as soon as Agent HUD turns on.

Defects found and fixed in this round:

- 212: live transcripts drew over the Agent HUD. The status queue had one
  pause owner, and the memo/history sync that runs on every connection and
  battery change released the slice pause. Slice mode now holds the queue
  with its own flag. While Agent HUD was on, six transcript updates were
  suppressed and none reached the glasses.
- 212: turning Agent HUD off left the last HUD page up until the next legacy
  write. Off now takes the page down and redraws the legacy state; observed
  about 0.3 s after the switch.
- 213: the compiler used all nine rows while the G2 driver keeps the last
  for the title, so the last line of every titled page disappeared (lines 4,
  9, 14, and 19 of 20). New `titleFooterRow` capability.
- 214: paged documents lost the separator row when only one row was left.
  Multi-page documents now keep every separator; one-page documents still
  pack tight; decisions never page for spacing. The `mixed_dashboard` golden
  changed (its stat line moves to page 2).
- 215: the ambient render on activation raced the asynchronous lease grant
  and was rejected with no retry, leaving the glasses blank until the next
  battery or connection change. A render without a lease now acquires one.

Test-rig notes: an `adb reverse` rule is lost whenever the phone's USB
debugging link drops, and reapplying it with more than one device attached
needs an explicit `-s <android-serial>`. The mock now waits for
`ui.capabilities` with `sliceMode: true` before pushing.

### C1 round 3 (app 1.0.0+215 to 1.0.0+216)

- 216, passed: `live` scenario, one card render plus 90 `ui.update` stat
  ticks at 2 s with the phone screen locked. All 91 messages were
  acknowledged `rendered`, no update hit a non-current document, and the
  wearer saw every tick change in place with no interruption.
- 215, defect fixed in 216: after the mock server restarted, the previous
  session's TTL-less `paged` document stayed current with no owner, the new
  card queued behind it at equal priority, and 60 of 60 ticks were refused
  as non-current. A fresh (non-resumed) `connection.ready` now dismisses
  that endpoint's documents.
- Speech evidence for the locked run was lost: Android's log buffer kept
  only about five minutes of app lines under audio logging. Later runs
  stream the app log to a file.

### C1 round 4 (app 1.0.0+216 to 1.0.0+217)

- 216, defect fixed in 217: the arbiter's replay protection keyed every
  submission on `documentId#nonce`, so plain `ui.render` documents (no
  nonce) all shared `id#` and every re-render after the first was ignored
  (119 of 120). Only nonce-bearing documents are deduped now; revision
  ordering stays in the wire layer.
- 217, passed: `stress` scenario, 120 full page rebuilds at 1 s alternating
  two layouts (a card and a six-line paged log) on one document id. All 120
  acknowledged `rendered`; no duplicate drops, render rejections, or write
  failures; the wearer saw no blank or near-white page and the page changed
  every time. This closes the B0b blank-page concern for this rate and
  firmware.
- 217, speech pipeline during the same window (app log streamed to a
  temporary file, deleted after analysis): four VAD turns, VAD end to
  transcription queued in 5–6 ms, STT decode 1.6–3.7 s for 11.8–17.1 s
  windows (round 3 without HUD writes: 1.8–2.9 s for 15–18 s windows), no
  capture gap over the 5 s summary interval, and conversation analysis
  queued independently. The glass path did not wait on or block the speech
  pipeline.

C1 status: every checklist item passed on 1.0.0+217 except item 1, the
formal audio-test connect/disconnect preflight, which was not run as part of
these HUD rounds.
Open contract question: a queued render currently sends no `ui.rendered`;
a `queued` status would need a contract revision.

## P23 — Multiple containers (C2, app 1.0.0+218)

Payload: one event-capture container, a 576×32 header text container (id 1),
and 288×128 image containers with ids 11–14 (`p23-img1`…`p23-img4`) in a 2×2
grid below the header, sent with `rebuildMultiContainerPage` (page field 1 =
total container count) and per-container LZ4 fragments at 0/40 ms pacing
with a 100 ms floor between images.

| Step | Result (owner, authoritative) |
| --- | --- |
| 1. Header + two image containers | Both tiles rendered |
| 2. Header + four image containers | All four tiles rendered |
| 3. Header text update only (`updateContainerText`, id 1) | Text changed; all four tiles stayed |
| 4. Replace tile 3 only | Tile 3 changed; tiles 1, 2, and 4 stayed |
| 5. Gestures on the page | Tap, swipe (through the event-capture container), and hold start/release all reached the phone |

Image write times: 27/39 ms (step 1), 20/39/34/31 ms (step 2), 38 ms (step 4)
per 288×128 LZ4 tile, far below the 7.2 KB/s planning bound.

The page left the screen during step 5 because the inherited tap policy
(Agent HUD off) opened the history selector, not because of the firmware.

Consequences:

- Up to four image containers per page work on the direct-BLE path, with
  ids and names unique per page and kept clear of `img-10`.
- In-place text updates and single-container image updates leave every
  other container standing, so figure pages update without a rebuild:
  `G2HudPageSink.inPlaceMultiContainer` is on, and G2 sets
  `rasterFigures: true`.
- A 32 px-tall text container renders one firmware text line.
- Gestures keep working on multi-container pages.

### C2 figure page on hardware (app 1.0.0+219 to 1.0.0+221)

`figures` scenario: a full-width trend stat and a three-bar horizontal chart
(four 288×96 image containers), a text note ticked in place 30 times at 2 s,
and the title row.

- 219–220, defect: the right lens went dark at the first draw and the link
  dropped about 20 s later (the beep). The right lens acknowledged only two
  of the four images, then sent nothing (no text acks, heartbeats, or status)
  until the link timed out. In both failures the image page rebuild went
  out about 100 ms after the ambient text page rebuild; a static run whose
  previous page had been up for 25 s acknowledged all four images and
  survived 74 s. Text updates and the missing container name were not the
  cause (a text page answers every update with the same code 8).
- 221, passed once (not a fix; see "C2 image-path stability" below): a
  multi-container rebuild now waits at least 1 s after the previous page
  rebuild, and a text or visualizer rebuild waits the same after a
  multi-container one. Both charts rendered, all 30 ticks
  updated the note in place, all 31 messages were acknowledged, and the link
  stayed up. Image writes took 19–46 ms each.
- Multi-container text upgrades now carry the container name (SDK contract)
  as well as the id.

### C2 agent picture on hardware (app 1.0.0+222)

`image` scenario: a synthetic 240×180 PNG (a radial disc with rings at radii
24, 48, and 72 px) sent as an `image` component with `fit: contain`, plus a
text note ticked in place 20 times at 2 s.

- Passed: the picture showed as one 171×128 image container beside the note
  (wearer saw the disc and two rings; the radius-24 ring is nearly the same
  level as the disc there, so two standing out is the expected render), all
  20 ticks updated in place, all 21 messages were acknowledged, and the link
  stayed up.
- The dithered picture took 178 ms to write against 19–46 ms for a figure
  container: Floyd–Steinberg noise defeats most of LZ4. Fine for pictures
  that change rarely; pictures should not be re-sent on a tick, and the
  driver's bitmap reuse across in-place text updates keeps them from being.

### C2 image-path stability (open, app 1.0.0+223 to 1.0.0+224)

P24 (the decision frame) passed in full on its first clean run on 223:
borders stayed clean under swipes, cursor-only updates and once-a-second
status updates left every other container standing. Later runs failed:

- 223 run 3: the right lens went silent right after the high-risk frame
  rebuild (21 s after the previous rebuild, so the 1 s rebuild gap held) and
  the link dropped about 20 s later.
- 224 (every image now waits for its EvenHub command-4 acknowledgement): run
  1 passed with each image acknowledged in about 80–120 ms; run 2 died on an
  ordinary single-fragment countdown image, 15 s after the last rebuild,
  with about 1 s idle between sends.

So neither rebuild spacing (221) nor send pacing (224) is the cause; both
stay because the SDK requires them and they give a clean failure signal.
Every failure with logs (219, 220, 224) ends with the same lone right-lens
notification fragment, `Fragment: AA 12 <seq> 00 01 01 E0 02`, then
silence: the right lens dies while sending a service-0xE0 notification,
most likely the acknowledgement of the image it just received. The
fragment never appears in passing runs. Failures land after roughly 3–40
multi-container image updates in one connection; text updates (90+) and the
visualizer pulse's `img-10` updates (thousands) never trigger it. The LZ4
encoder was checked against the end-of-block rules (last 5 bytes literal, no
match starting in the last 12 bytes) and conforms.

Actions: `rasterFigures` is off again for G2 (figures and pictures keep
their text fallback) and `rasterDecisions` stays off until a soak
qualifies the path. Legacy id-1 text writes (the visible-gesture label and
its clear) are suppressed while a multi-container page is up; one wrote
into the P24 page. Probe P25 soaks the path unattended (one rebuild, then
one image update per second to failure or 300) and bisects one variable per
run: `img-10` control, container id 11, four containers, and raw (no LZ4).

### C2 decision frame through the HUD (app 1.0.0+225 to 1.0.0+226)

- 225: P24 rerun and P25 soak runs (img-10, id 11, four containers) all
  completed without the right-lens hang. Exact P25 counts rotated out of the
  log buffer; the wearer stopped two runs early. The one substantive change
  in 225 is that legacy id-1 text writes (the visible-gesture label and its
  clear) and legacy status text no longer write into multi-container pages;
  one such write landed just before the 223 run-3 hang, so it is the leading
  explanation, not a proven root cause.
- 226 (rasterFigures and rasterDecisions on): two `decision` scenario runs
  through the HUD. The frame drew as five text and three image containers;
  the countdown ticked once a second as single status-image updates; a
  selection move repainted only the cursor image; taps answered (`halt`,
  then `go`) with the receipt. The second run left the frame up for about
  two minutes: 134 acknowledged image updates, no acknowledgement timeout,
  no right-lens crash fragment, no disconnect.
- Still open: hold-wrap and high-risk arming through the HUD, a longer
  soak (the 300-update P25 bar was not recorded), and the `raw` P25 run.

### C2 image-path stability: owner conclusion (2026-12-20)

Owner observation: both right-lens hangs the wearer saw came just after they
spoke, which is exactly when the legacy interface (Agent HUD off) would draw
transcript status or the visible-gesture label. With those legacy writes
blocked from multi-container pages (build 225), the hang has not recurred.
The owner treats the bug as fixed and hold-to-arm and hold-wrap through the
HUD as working; no further soak is required before relying on the image
path. The single-writer rule is now part of the design system (§2.6).
