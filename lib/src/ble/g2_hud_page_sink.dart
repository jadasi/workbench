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

import 'dart:typed_data';

import '../glass/g2_driver.dart';
import '../glass/g2_page_plan.dart';
import '../protocol/g2_protocol.dart' show G2ImageContainer;
import 'g2_connection.dart';

/// A [G2PageSink] backed by a live [G2Connection].
final class G2HudPageSink implements G2PageSink {
  G2HudPageSink({
    required G2Connection connection,
    this.inPlaceMultiContainer = false,
  }) : _connection = connection;

  final G2Connection _connection;

  /// Apply a same-shape plan as in-place container updates (changed text
  /// containers, then changed images) instead of a full rebuild. Off until
  /// the P23 probe shows that text and single-image updates leave the
  /// other containers standing on the device (CALIBRATION.md).
  final bool inPlaceMultiContainer;

  String? _planShape;
  final Map<int, String> _planTexts = <int, String>{};
  final Map<int, int> _planBitmapHashes = <int, int>{};

  @override
  Future<void> showPage(G2SinkPage page) {
    _forgetPlan();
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
    _forgetPlan();
    // blankDisplay, not exitFullPageText: HUD surfaces are usually
    // multi-container pages, which exitFullPageText leaves standing.
    return _connection.blankDisplay();
  }

  // Plan sends run one at a time: a countdown tick and a focus move that
  // overlap would otherwise interleave their in-place updates and leave the
  // diff state describing neither.
  Future<void> _planTail = Future<void>.value();

  @override
  Future<void> showPlan(G2PagePlan plan, List<Uint8List> bitmaps) {
    final next = _planTail.then((_) => _showPlan(plan, bitmaps));
    _planTail = next.then<void>((_) {}, onError: (Object _) {});
    return next;
  }

  Future<void> _showPlan(G2PagePlan plan, List<Uint8List> bitmaps) async {
    final hashes = <int, int>{
      for (var i = 0; i < plan.images.length; i++)
        plan.images[i].container.containerId: Object.hashAll(bitmaps[i]),
    };
    final samePage =
        inPlaceMultiContainer &&
        plan.shapeKey == _planShape &&
        _connection.isMultiContainerPageCurrent;
    if (!samePage) {
      await _connection.sendMultiContainerPage(
        texts: plan.texts,
        images: <(G2ImageContainer, Uint8List)>[
          for (var i = 0; i < plan.images.length; i++)
            (plan.images[i].container, bitmaps[i]),
        ],
        label: 'hud plan',
        owner: 'hud',
      );
    } else {
      for (final text in plan.texts) {
        if (text.isEventCapture || _planTexts[text.containerId] == text.content) {
          continue;
        }
        await _connection.updateMultiContainerText(
          text.containerId,
          text.content,
          label: 'hud plan',
        );
      }
      for (var i = 0; i < plan.images.length; i++) {
        final container = plan.images[i].container;
        if (_planBitmapHashes[container.containerId] ==
            hashes[container.containerId]) {
          continue;
        }
        await _connection.updateMultiContainerImage(
          container,
          bitmaps[i],
          label: 'hud plan',
        );
      }
    }
    _planShape = plan.shapeKey;
    _planTexts
      ..clear()
      ..addAll(<int, String>{
        for (final text in plan.texts) text.containerId: text.content,
      });
    _planBitmapHashes
      ..clear()
      ..addAll(hashes);
  }

  void _forgetPlan() {
    _planShape = null;
    _planTexts.clear();
    _planBitmapHashes.clear();
  }
}
