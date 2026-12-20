/// Device capability profiles and text metrics for the glass layer.
///
/// A [GlassDeviceProfile] describes a device's physical grid and what its
/// driver can render. The HUD compiler consumes it to degrade gracefully
/// (for example: no list containers -> paged text window), so capability
/// gaps are resolved before anything reaches the wire.
///
/// Pure Dart, no Flutter imports.
library;

import 'page_layout.dart';

/// What a driver can render and do. The compiler checks these before
/// emitting structures the device cannot show.
final class GlassCapabilities {
  const GlassCapabilities({
    required this.textPages,
    this.bitmaps = false,
    this.listContainers = false,
    this.choiceGestures = false,
    this.holdGestures = false,
    this.paging = false,
    this.color = false,
    this.leaseEnforcement = false,
    this.positionalInput = false,
    this.inPlaceTextUpdate = false,
    this.inPlaceImageUpdate = false,
    this.titleFooterRow = false,
    this.rasterFigures = false,
    this.rasterDecisions = false,
    this.rasterSeed = false,
  });

  /// Full-page text rendering at all (every glass driver must have this).
  final bool textPages;

  /// Bitmap/image containers.
  final bool bitmaps;

  /// Dedicated list containers (G2 currently lacks them; lists render as
  /// paged text windows until the protocol grows list containers).
  final bool listContainers;

  /// Gesture-targeted choice/decision UI (selection + confirm bindings).
  final bool choiceGestures;

  /// Hold (long-press) delivery is proven on this surface, so the compiler
  /// emits the design-system §6 v3.1 primary gesture model (hold = focus).
  /// When false, the compiler keeps the degraded branch (swipe cycles focus)
  /// for endpoints where hold delivery is unproven. Verified on G2 temple
  /// firmware 2.5.0.14 (B0b probe 9 rerun, 2026-12-18); other surfaces
  /// qualify only after their own probe.
  final bool holdGestures;

  /// Multi-page navigation bindings (swipe paging).
  final bool paging;

  /// Color rendering (G2 and most HUDs are monochrome; status must carry a
  /// text label regardless).
  final bool color;

  /// The driver enforces display leases locally (rejects renders from
  /// non-lease holders).
  final bool leaseEnforcement;

  /// Input carries position, so gestures can be hit-tested to elements
  /// natively instead of via binding resolution.
  final bool positionalInput;

  /// `updateText` can replace text in place without a full page rebuild.
  final bool inPlaceTextUpdate;

  /// `updateImage` can replace an image in place.
  final bool inPlaceImageUpdate;

  /// The driver draws the document title on the last grid row, so the
  /// compiler keeps that row free of content whenever a title is present.
  /// Without this, the last content row of every page is silently dropped.
  final bool titleFooterRow;

  /// The driver rasterizes Tier 2 figures (`stat`, `spark`, `line`, `bar`)
  /// into image containers (Phase C2). The compiler then gives each figure
  /// the rows its raster needs instead of one text-fallback row. Off until
  /// the multi-container page path is qualified on the device.
  final bool rasterFigures;

  /// The driver paints decisions as the gallery decision frame (Phase C2):
  /// header status, subject hero, bordered answers, a raster cursor column,
  /// and gesture glyphs, with focus moves and countdown ticks applied as
  /// single-image updates. Off until the frame is qualified on the device.
  final bool rasterDecisions;

  /// The driver paints the seed (home screen) as the gallery `home_seed`
  /// composition (Phase D0): hero time, status strip, link and widget text,
  /// footer pager. The minute tick, count changes, and widget swipes are
  /// in-place updates of one or two containers. Falls back to the full-page
  /// text seed when the plan breaks a limit.
  final bool rasterSeed;
}

/// A glyph measurement hook used by the compiler.
///
/// The default implementation counts runes as one cell each. Device adapters
/// can supply real metrics (the G2 adapter wraps `g2_text_layout.dart`) so
/// wrapping decisions match the physical font.
abstract class GlyphMetrics {
  const GlyphMetrics();

  /// Width of [value] in cells, including trailing spaces.
  int textWidthCells(String value);

  /// Maximum text width in cells for one content row.
  int get maxTextWidthCells;
}

/// Default metrics: every rune is one cell wide.
final class MonospaceGlyphMetrics implements GlyphMetrics {
  const MonospaceGlyphMetrics({required this.maxColumns});

  final int maxColumns;

  @override
  int textWidthCells(String value) => value.runes.length;

  @override
  int get maxTextWidthCells => maxColumns;
}

/// A device's physical profile: grid geometry plus capabilities.
final class GlassDeviceProfile {
  const GlassDeviceProfile({
    required this.deviceId,
    required this.displayName,
    required this.metrics,
    required this.capabilities,
    this.cellWidthPixels = 0,
    this.cellHeightPixels = 0,
    this.glyphMetrics,
  });

  /// Stable device id (for example `g2`, `mock`, `sdk-hud`).
  final String deviceId;

  /// Human-readable name for logs and UI.
  final String displayName;

  /// Cell grid of the renderable page area.
  final DeviceMetrics metrics;

  final GlassCapabilities capabilities;

  /// Physical cell size, used by preview tooling. Zero for devices whose
  /// adapter computes pixels from its own layout engine.
  final int cellWidthPixels;
  final int cellHeightPixels;

  /// Optional glyph metrics override; defaults to [MonospaceGlyphMetrics]
  /// over [metrics].columnCount.
  final GlyphMetrics? glyphMetrics;

  GlyphMetrics resolveGlyphMetrics() =>
      glyphMetrics ?? MonospaceGlyphMetrics(maxColumns: metrics.columnCount);
}

/// Reference profile used by the mock driver, preview renderer, and golden
/// tests. Chosen to mirror the G2 full-page text budget: 8 content rows.
const GlassDeviceProfile previewTestProfile = GlassDeviceProfile(
  deviceId: 'preview',
  displayName: 'Preview HUD',
  metrics: DeviceMetrics(columnCount: 48, rowCount: 8),
  capabilities: GlassCapabilities(
    textPages: true,
    bitmaps: true,
    listContainers: true,
    choiceGestures: true,
    paging: true,
    leaseEnforcement: true,
    inPlaceTextUpdate: true,
  ),
  cellWidthPixels: 12,
  cellHeightPixels: 16,
);
