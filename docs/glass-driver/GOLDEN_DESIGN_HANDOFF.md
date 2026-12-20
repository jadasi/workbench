# Handoff: set a better golden standard for the G2 HUD

You are an agentic designer working in the Work Bench repository (the
Flutter app checked out at your workspace root). The repository owner
has just closed the B0b glass-driver calibration phase. Your job is the
next phase: **redefine the golden reference gallery so it stands as a real
visual standard for the G2 monochrome HUD.** The current gallery is
functionally correct but design-wise weak; the owner's verdict was "a solid
start but design/aesthetics wise very lacking." You propose; the owner is
the final aesthetic judge and approves the new standard.

## What the product is

Work Bench streams speech-to-text transcripts to Even Realities G2 smart
glasses. The glass display is a **monochrome 16-level waveguide** (576×288
preview canvas, 8 px base unit, public-domain 8×8 bitmap font, intensity
0–15 where 0 = transparent). There is **no color and no per-glyph
brightness on this firmware path**: hierarchy must come from the intensity
ladder, type scale, position, spacing, and borders. Everything you produce
is judged against that constraint — monochrome is the medium, not a
limitation to apologize for.

## What the "goldens" are

- `lib/src/glass/hud_document.dart` — semantic content model (what the app
  wants to show).
- `lib/src/glass/hud_compiler.dart` — compiles documents into `PageLayout`
  (cells, elements, bindings). Device-blind.
- `lib/src/glass/page_layout.dart` — layout primitives (`CellRect`,
  `LayoutElement`, element kinds, statuses).
- `lib/src/glass/preview/g2_page_preview.dart` — pure-Dart G2 preview:
  layouts → the driver's decision-frame, figure-plan, or full-page-text path
  → 576×288 level canvas → PNG. This is what the 17 sample goldens are (the
  former cell-grid `hud_preview_renderer.dart` was retired in C3).
- `lib/src/glass/preview/preview_samples.dart` — the 17-key showcase
  gallery (`previewSampleKeys`).
- `lib/src/glass/hud_lint.dart` — design-system lint codes;
  `tool/render_hud_preview.dart` prints findings per sample.
- `test/glass/golden_png_test.dart` + `test/glass/goldens/*.png` — the
  committed reference gallery. Regenerate with
  `UPDATE_GOLDENS=1 flutter test test/glass/golden_png_test.dart`.

## Observed weaknesses (owner's brief, grounded in the current PNGs)

Look at `test/glass/goldens/` yourself, but these are the known defects:

1. **Flat typography.** Every role — title, label, value, hero — renders at
   the same 1× 8 px size. `emphasis_hierarchy.png`, whose entire purpose is
   to demonstrate hierarchy, shows three visually identical lines.
2. **The intensity ladder is invisible.** The calibrated ladder
   (focus 15 / primary 11 / secondary 7 / rule 4 / ghost 2 / off 0) is not
   expressed in the preview at all; every stroke and glyph is one ink
   weight. The design system's central visual tool is missing from the
   standard.
3. **Stretched word spacing.** Lines are padded to the container width,
   producing huge inter-word gaps that read as broken wireframe text.
4. **Canvas not filled.** Content clusters in the top half or half the
   container; large dead areas remain. No deliberate whitespace rhythm.
5. **Region structure missing.** Header/title/footer placement is wrong or
   absent (in `status_dashboard.png` the title sits at the canvas bottom);
   one thin rectangle is the only structural device. No header/body/footer
   separation, no card or tile treatment.
6. **No glyph system.** Status markers are ad-hoc; the field-verified
   glyph set and the footer gesture hint line (`tap select · hold focus ·
   2×tap back · swipe more`) are not demonstrated.

## Hard constraints (non-negotiable)

- **Source of truth:** `docs/glass-driver/G2_HUD_DESIGN_SYSTEM.md`
  (normative design system) and `docs/glass-driver/CALIBRATION.md`
  (measured hardware results). Read both first. If your design contradicts
  either, change the design or ask the owner — do not silently override.
- **Tokens are calibrated and frozen:** `lib/src/glass/hud_tokens.dart`
  (`isProvisional = false`). Do not change existing token values; new
  design values need owner approval before landing.
- **Never send or render `textColor` (field 13):** it breaks the page on
  this firmware (probe P3). `textLevel*` tokens are dormant. Hierarchy via
  position, borders, intensity, scale only.
- **Glyph allowlist:** `▓` and `░` fail on hardware (P7). Use the
  field-verified set `● ○ ▶ ▷ ■ □ ✓ · …` plus box-drawing/arrows as
  recorded in CALIBRATION.md P7. App text goes through
  `sanitizeG2DisplayText`.
- **Font orientation is pinned:** the 8×8 table is LSB-first (bit 0 =
  leftmost). `test/glass/preview_font_orientation_test.dart` guards it.
  Never touch the blit direction in either consumer.
- **Calibrated visibility rules:** high-visibility elements ≥ L6
  (`intensityHighVisibilityFloor`); rule/secondary strokes ≤ L7
  (`strokeIntensityCap`); hairlines ≥ L4; data lines ≥ 2 px; 16 px safe
  margin; 8 px base unit grid.
- **Renderer stays pure Dart** (no Flutter imports). Sample content stays
  generic demonstration data — no names, accounts, locations, transcripts
  (privacy gate; these PNGs are committed).
- **Do not touch the BLE send path, compiler semantics, or app UI** for
  aesthetics. Aesthetic work lives in samples, compiler layout decisions,
  and renderer primitives. No Android build is needed for this task; if one
  ever becomes needed, increment the `pubspec.yaml` build number first.

## Design goals

- Express the full intensity ladder and a real type scale (label / value /
  hero from `raster*` tokens) so hierarchy is visible at a glance.
- 8 px grid rhythm: consistent 16 dp section padding, 12 dp between groups,
  8 dp between related items, mirrored in glass cells.
- Fill the canvas deliberately: header row, body, optional footer; tiles
  and cards that tile cleanly (288×112 / 288×96); whitespace as design.
- Demonstrate every component kind in the design system §component table
  across the gallery: dashboard, choice, confirm, list, briefing/paging,
  vitals, trend, bars, cards, mosaic, emphasis hierarchy.
- Keep every page legible at 1× (8 px) on real glass (probe P8) — the
  preview renders at 2× scale; judge final legibility at 1×.
- Show the gesture footer and status glyphs so the standard includes
  interaction affordances.

## Workflow

1. Read the three docs, `hud_tokens.dart`, `page_layout.dart`,
   `hud_document.dart`, `hud_compiler.dart`, `g2_page_preview.dart`,
   `hud_lint.dart`, and the current goldens.
2. Iterate fast without committing artifacts:
   `dart run tool/render_hud_preview.dart "$(mktemp -d)/hud"` writes PNGs
   to a scratch dir outside the repository and prints lint findings per
   sample. Use that dir for eyeball checks; delete it when done.
3. Drive gallery lint findings to zero — the lint codes are the design
   system's enforceable teeth.
4. When a sample set is ready: regenerate goldens with
   `UPDATE_GOLDENS=1 flutter test test/glass/golden_png_test.dart`, then
   run `flutter analyze` and `flutter test`. Baseline: 673 passed with 5
   known environmental failures in `test/voice_websocket_connections_test.dart`
   (host drops non-default loopback addresses) — those five are not yours.
5. Present a before/after gallery summary to the owner with the key design
   decisions and the reasoning per constraint. Iterate on owner feedback.
   The owner approves the new standard before the goldens become normative.

## Deliverables

- An improved sample gallery (existing 17 keys, extended if a component
  kind lacks coverage) rendered at the new standard.
- Renderer/compiler/sample changes that express the ladder, type scale,
  grid rhythm, region structure, and glyph system.
- Zero gallery lint findings; green `flutter analyze` and test suite.
- A short before/after write-up for owner approval, and updates to
  `G2_HUD_DESIGN_SYSTEM.md` wherever the gallery now defines the standard.

Start by reading the docs and rendering the current gallery. The owner is
available for taste questions; constraints above are not up for debate.