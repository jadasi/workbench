/// Thin BLE adapter: implements the G2 driver's [G2PageSink] seam over
/// `G2Connection`'s full-page text primitives.
///
/// This wrapper deliberately carries no HUD policy: the driver decides
/// what to render, and this class only translates the flattened sink
/// output into `showFullPageText` / `exitFullPageText` calls with the
/// production defaults. Gesture, battery, and connection-state forwarding
/// from `G2Connection` into the driver live with the controller wiring
/// (PHASE_B_PLAN.md §B3).
library;

import '../glass/g2_driver.dart';
import 'g2_connection.dart';

/// A [G2PageSink] backed by a live [G2Connection].
final class G2HudPageSink implements G2PageSink {
  G2HudPageSink({required G2Connection connection})
    : _connection = connection;

  final G2Connection _connection;

  @override
  Future<void> showPage(G2SinkPage page) {
    return _connection.showFullPageText(
      page.text,
      showPageIndicator: page.pageCount > 1,
      pageIndex: page.pageIndex,
      pageCount: page.pageCount,
      // Same calibrated row budget the driver flattens against, so a
      // layout that passed the driver's cap also passes the wire frame
      // validation instead of failing late.
      maximumTextRows: g2DriverProfile.metrics.rowCount,
      displayOwner: 'hud',
    );
  }

  @override
  Future<void> showImage(G2SinkImage image) async {
    // The 4bpp image-container path needs a z-ordered page rebuild
    // (calibration pattern: settle delay, fragment pacing, physical
    // qualification), and the document model has no HudImageBlock yet.
    // Phase C wires the rebuild+fragment path here. Until then fail
    // loudly so the driver reports `failed` and the arbiter warns,
    // instead of silently dropping a blit.
    throw StateError(
      'HUD image blit (${image.elementId} '
      '${image.image.width}x${image.image.height}) is not wired: '
      'awaiting the Phase C image path',
    );
  }

  @override
  Future<void> clearPage() {
    return _connection.exitFullPageText();
  }
}
