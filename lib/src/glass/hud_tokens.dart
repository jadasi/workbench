/// Design-system tokens for the G2 HUD: the ONLY file that may hold literal
/// intensity, pixel, and budget numbers (see docs/glass-driver/
/// G2_HUD_DESIGN_SYSTEM.md §2).
///
/// Values here are CALIBRATED: the B0b probes measured results are recorded
/// in docs/glass-driver/CALIBRATION.md and [HudTokens.isProvisional] is
/// false. The owner's golden review is the final approval gate and is tracked
/// there. No other renderer file may embed a literal intensity or pixel
/// value; it references a token instead.
///
/// Pure Dart, no Flutter imports.
library;

/// Intensity, grid, stroke, budget, and raster-typography tokens.
///
/// Intensity levels are 0..15 (G2 image/border levels; black = 0 = off =
/// transparent). The `textColor` brightness mapping (field 13) is dormant:
/// B0b probe 3 proved field 13 breaks the page on this firmware path, so
/// text hierarchy is position + borders only.
abstract final class HudTokens {
  const HudTokens._();

  /// False once the B0b calibration probes have recorded measured results
  /// and the final token values are set (see G2_HUD_DESIGN_SYSTEM.md §10).
  /// The owner's golden review is the remaining approval gate, tracked in
  /// docs/glass-driver/CALIBRATION.md.
  static const bool isProvisional = false;

  // --- Canvas -----------------------------------------------------------------

  /// Renderable page area per eye, in pixels.
  static const int canvasWidth = 576;
  static const int canvasHeight = 288;

  // --- Intensity (calibrated: B0b probe 1) ------------------------------------

  /// At most one element per screen may use this level.
  static const int intensityFocus = 15;

  /// Main content, values, titles.
  static const int intensityPrimary = 11;

  /// Labels, units, timestamps, captions.
  static const int intensitySecondary = 7;

  /// Separators, card borders, axis lines.
  static const int intensityRule = 4;

  /// Chart gridlines only; never text.
  static const int intensityGhost = 2;

  /// Absence (black = transparent).
  static const int intensityOff = 0;

  /// Maximum intensity level on G2 images and borders.
  static const int intensityMax = 15;

  /// Elements that must survive direct sunlight or a bright room never drop
  /// below this level (B0b probe 1: sun + max brightness distinguishes only
  /// L15/L11/L8/L6; the high-visibility floor is the lowest survivor).
  static const int intensityHighVisibilityFloor = 6;

  // --- Text brightness mapping (DORMANT: B0b probe 3) --------------------------

  /// B0b probe 3 proved field 13 (`textColor`) breaks the page on this
  /// firmware path, so these levels are never sent; they are kept only as
  /// the recorded mapping. Text hierarchy is position + borders only.

  /// `textColor` level for `focus`/`primary` text. Dormant — never send.
  static const int textLevelFocus = 4;

  /// `textColor` level for `secondary` text. Dormant — never send.
  /// Never allowed: ghost for text.
  static const int textLevelSecondary = 2;

  /// Mapped text levels must stay at least this far apart. Dormant.
  static const int textLevelMinSeparation = 2;

  // --- Grid (calibrated: B0b probe 6) ------------------------------------------

  /// Base layout unit, in pixels.
  static const int baseUnit = 8;

  /// Outer safe margin range, in pixels. B0b probe 6 verified the interior
  /// 8 px and 16 px borders render and stay distinguishable; token
  /// finalization keeps the conservative 16 px margin. A display-edge
  /// safe-area read (corner-placed payload) is an optional, non-blocking
  /// follow-up.
  static const int safeMarginMin = 8;
  static const int safeMarginMax = 16;

  /// Header: one row, title left, status glyphs right.
  static const int headerRowHeight = 32;

  /// Footer: one hint row (`tap select · hold focus · 2×tap back · ...`).
  static const int footerRowHeight = 32;

  /// Body height without a footer (7 rows of 32 px).
  static const int bodyHeight = 224;

  /// Body height with a footer present.
  static const int bodyHeightWithFooter = 192;

  /// Body split: half width (matches max image width).
  static const int bodySplitHalf = 288;

  /// Body split: third width.
  static const int bodySplitThird = 192;

  /// 2×2 dashboard tile size without a footer.
  static const int tileWidth = 288;
  static const int tileHeight = 112;

  /// 2×2 dashboard tile size with a footer present.
  static const int tileHeightWithFooter = 96;

  // --- Strokes and fills (calibrated: B0b probe 2) ------------------------------

  /// Data lines are at least this thick, in pixels.
  static const int dataLineMinPx = 2;

  /// 1 px strokes are only allowed at this intensity or brighter.
  static const int hairlineMinIntensity = intensityRule;

  /// Rule and secondary strokes never exceed this intensity (B0b probe 2:
  /// at L11 only a 3 px stroke was legible; the owner capped usable
  /// darkness at L7 so 1 px hairlines stay safe).
  static const int strokeIntensityCap = 7;

  // --- Lit-pixel budget (design target; B0c lint enforcement) -------------------

  /// Warn when lit area at `primary` or brighter exceeds this fraction.
  static const double litBudgetTarget = 0.15;

  /// Error above this fraction of screen area at `primary` or brighter.
  static const double litBudgetHardCap = 0.20;

  // --- Raster typography, figures only (calibrated: B0b probe 8) ---------------

  /// Raster type sizes (direction B, owner-chosen 2026-12-18): the Inter
  /// atlas faces in `preview/hud_atlas.dart`, pinned to these values by
  /// test. B0b probe 8 verified 8 px raster text is legible, so every size
  /// sits above that floor. Raster text is for numerals, axis labels, and
  /// short labels inside figures only (channel rule); prose is firmware
  /// text.
  /// `label`: 11 px semibold tracked caps (units, axis labels, provenance).
  static const int rasterLabelPx = 11;

  /// `status`: 15 px semibold (countdowns and readouts in chrome).
  static const int rasterStatusPx = 15;

  /// `value`: 24 px regular (figure values).
  static const int rasterValuePx = 24;

  /// `hero`: 64 px light numerals (the one big number: a stat, the stakes).
  static const int rasterHeroPx = 64;

  /// Preview face for firmware text: 20 px, matching the firmware font's
  /// measured advances. Never drawn on the glass (the firmware draws text).
  static const int firmwareTextPreviewPx = 20;

  /// Phosphor duotone icon sizes in the atlas, in pixels (no scaling).
  static const List<int> iconSizesPx = [20, 24, 32];

  /// Interaction glyph sizes in the atlas (P21 approved 16, 20, and 24 px).
  static const List<int> gestureGlyphSizesPx = [16, 20, 24];

  // --- Golden standard, direction B (owner-approved 2026-12-18) ---------------
  //
  // Measured by the design probes (CALIBRATION.md "Design probes P12–P20")
  // and approved with the direction B gallery
  // (docs/glass-driver/GOLDEN_STANDARD_PROPOSAL.md §10–11). Type sizes live
  // with the generated atlas (tool/hud_atlas/generate.mjs).

  /// Firmware text renders like raster L8 (P12). Not a ladder step: words
  /// sit between `primary` and `secondary`, so raster values lead.
  static const int firmwareTextLevel = 8;

  /// Firmware text line pitch, in pixels (history layout: 9 rows per full
  /// page, ~31 px each).
  static const int firmwareTextLinePx = 32;

  /// Two-ink icon tones (P21 column D): meaning ink at the top of the ladder
  /// over a near-dark body. Icon ink is a mark, not a focus element, so it
  /// does not count toward one-focus-per-screen.
  static const int iconInkLevel = intensityFocus;
  static const int iconBodyLevel = intensityGhost;

  /// Texture dots are at least this size (P20: 1 px dots visible but not
  /// legible; 2 px dots read).
  static const int textureDotMinPx = 2;

  /// Image send cost on direct BLE, measured on build 224 (P24): every
  /// image waits for the glasses' acknowledgement before the next send
  /// (Even Hub SDK), so one image costs a fixed round trip plus its bytes.
  /// Fitted to acknowledged sends of 209–2202 LZ4 bytes at 0/40 ms pacing:
  /// about 80 ms + bytes at 20 KB/s (209 B ≈ 90 ms, 2202 B ≈ 190 ms).
  static const int imageAckOverheadMs = 80;
  static const int imageBytesPerSecond = 20000;

  /// Header + 16-entry palette of the 4-bit BMP an image container carries.
  static const int imageBmpHeaderBytes = 118;

  /// Settle after a page rebuild before image fragments. A rebuild clears
  /// every image (P17), so all images are re-sent after it.
  static const int rebuildSettleMs = 750;

  // --- Shell: spaces and widgets (contract revision 8) -----------------------

  /// A home-screen widget refreshes its own content at most this often
  /// (owner, 2026-12-20). Faster updates coalesce to the latest one.
  static const int widgetRefreshMinMs = 8000;

  /// Widgets one endpoint may own on the home screen.
  static const int widgetsPerEndpointMax = 8;

  /// Components (counting nested ones) one widget may hold. The home
  /// screen has room for about two short text blocks under the seed's
  /// chrome; the arbiter also compiles the home screen and refuses a widget
  /// that would need a second page.
  static const int widgetMaxBlocks = 3;

  /// Widgets across every endpoint.
  static const int widgetsTotalMax = 24;

  /// After the wearer dismisses a non-decision document, the same
  /// `documentId` stays out of the display for this long (owner, 2026-12-20).
  static const int dismissCooldownMs = 60000;
}
