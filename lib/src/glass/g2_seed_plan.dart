/// Plans the seed (the home screen, shell contract §1) as the direction-B
/// raster home screen (Phase D0; gallery scene `home_seed`).
///
/// The seed is a normal compiled document (`seed.dart`), so the layout the
/// driver receives carries its chrome as text. This planner recognizes that
/// layout by its reserved document id and element ids, reads the live
/// values back out of it, builds `homeSeedScene`, and converts the scene to
/// containers with the same scene-to-plan path the decision frame uses
/// (`g2PlanFromScene`). The seed document stays the source of truth: the
/// raster is a rendering of it, never a second state.
///
/// Home widgets: the screen is split. Time and link state keep the left
/// third; the current widget is planned from `PageLayout.panel` with the same
/// figure planner agent pages use, in the right two thirds. A widget refresh
/// or swipe changes only the containers whose content changed, unless the
/// widget's structure does.
///
/// Returns null when the layout is not the seed, is not on its first page,
/// cannot be parsed, or the scene breaks a firmware limit; the driver then
/// keeps the full-page text seed.
///
/// Pure Dart, no Flutter imports.
library;

import 'dart:isolate';
import 'dart:typed_data';

import 'g2_decision_plan.dart' show g2PlanFromScene;
import '../protocol/g2_protocol.dart'
    show G2ImageContainer, G2TextContainer;
import 'g2_driver.dart' show g2DriverProfile, g2ElementTextLines;
import 'glass_capabilities.dart';
import 'hud_compiler.dart' show homePanelColumns, homePanelRows;
import 'g2_page_plan.dart';
import 'page_layout.dart';
import 'preview/glass_scene.dart';
import 'preview/hud_type.dart' show HudFace, measureType;
import 'preview/scene_gallery.dart'
    show homePanelX, homePanelY, homeSeedScene;
import 'seed.dart';

final RegExp _timePattern = RegExp(r'^\d{2}:\d{2}$');
final RegExp _linksPattern = RegExp(
  r'^Glasses (on|off)(?: (\d{1,3})%)? · Ring (on|off) · Phone (on|off)$',
);
final RegExp _countsPattern = RegExp(
  r'^Mics (streaming|private|paused|off) · (\d+) connected · (\d+) queued$',
);
final RegExp _positionPattern = RegExp(r'(?:^| · )(\d+) of (\d+) · swipe$');

/// Whether [layout] is the seed's layout.
bool g2IsSeedLayout(PageLayout layout) =>
    layout.documentId == seedDocumentId &&
    layout.elementById(seedStatusElementId) != null;

/// The widest text a one-line firmware container (248 px) can show in the
/// body face; longer text is cut with an ellipsis so it never wraps into
/// the next row.
String _fit(String text, int width) {
  if (measureType(HudFace.body, text) <= width) {
    return text;
  }
  var cut = text.length;
  while (cut > 0 && measureType(HudFace.body, '${text.substring(0, cut)}…') > width) {
    cut -= 1;
  }
  return '${text.substring(0, cut).trimRight()}…';
}

/// Builds the live seed scene from [layout], or null when it is not a
/// parseable seed on page 0.
GlassScene? g2SeedScene(PageLayout layout, {required int pageIndex}) {
  if (pageIndex != 0 || !g2IsSeedLayout(layout)) {
    return null;
  }
  final status = layout.elementById(seedStatusElementId)!;
  final lines = (status.text ?? '').split('\n');
  if (lines.length != 3 || !_timePattern.hasMatch(lines[0])) {
    return null;
  }
  final links = _linksPattern.firstMatch(lines[1]);
  final counts = _countsPattern.firstMatch(lines[2]);
  if (links == null || counts == null) {
    return null;
  }

  final String reach;
  var position = 1;
  var total = 1;
  final text = layout.elementById('${seedElementPrefix}footer')?.text ?? '';
  final match = _positionPattern.firstMatch(text);
  if (match != null) {
    position = int.parse(match.group(1)!);
    total = int.parse(match.group(2)!);
    reach = text.substring(0, match.start);
  } else {
    reach = text;
  }
  return homeSeedScene(
    time: lines[0],
    glassesConnected: links.group(1) == 'on',
    glassesBattery: links.group(2) == null ? null : int.parse(links.group(2)!),
    ringConnected: links.group(3) == 'on',
    phoneReady: links.group(4) == 'on',
    capturing: counts.group(1) != 'off',
    micsPaused: counts.group(1) == 'paused',
    offTheRecord: counts.group(1) == 'private',
    agentsConnected: int.parse(counts.group(2)!),
    decisionsQueued: int.parse(counts.group(3)!),
    reachHint: _fit(reach, 240),
    widgetPosition: position,
    widgetTotal: total,
    fit: _fit,
  );
}

/// Plans [pageIndex] of [layout] as the raster seed, or null to keep the
/// full-page text seed.
G2PagePlan? planG2SeedPage(PageLayout layout, {required int pageIndex}) {
  final scene = g2SeedScene(layout, pageIndex: pageIndex);
  if (scene == null) {
    return null;
  }
  final chrome = g2PlanFromScene(scene);
  final panel = layout.panel;
  return chrome == null || panel == null ? chrome : _withPanel(chrome, panel);
}

/// The panel's grid on the G2: 12 x 32 px cells, figures rasterized.
final GlassDeviceProfile _panelProfile = GlassDeviceProfile(
  deviceId: 'g2-home-panel',
  displayName: 'G2 home panel',
  metrics: const DeviceMetrics(
    columnCount: homePanelColumns,
    rowCount: homePanelRows,
  ),
  capabilities: g2DriverProfile.capabilities,
  cellWidthPixels: g2DriverProfile.cellWidthPixels,
  cellHeightPixels: g2DriverProfile.cellHeightPixels,
);

/// Adds the widget panel's containers to the home [chrome]. The chrome keeps
/// its ids, so a clock tick still updates one container.
G2PagePlan? _withPanel(G2PagePlan chrome, PageLayout panel) {
  final figures = planG2Page(
    panel,
    pageIndex: 0,
    profile: _panelProfile,
    maxImages: 4 - chrome.images.length,
  );
  final texts = <G2TextContainer>[...chrome.texts];
  void add(int x, int y, int width, int height, String content) {
    final id = texts.length;
    texts.add(
      G2TextContainer(
        containerId: id,
        name: 'hud-t$id',
        x: homePanelX + x,
        y: homePanelY + y,
        width: width,
        height: height,
        content: content,
      ),
    );
  }

  final images = <G2PlannedImage>[...chrome.images];
  if (figures == null) {
    final cellH = _panelProfile.cellHeightPixels;
    final lines = List<String>.filled(homePanelRows, '');
    for (final element in panel.elementsOnPage(0)) {
      final words = g2ElementTextLines(element);
      for (var i = 0; i < words.length && i < element.rect.rowSpan; i++) {
        final row = element.rect.row + i;
        if (row < homePanelRows) lines[row] = words[i];
      }
    }
    add(
      0,
      0,
      homePanelColumns * _panelProfile.cellWidthPixels,
      homePanelRows * cellH,
      lines.join('\n').trimRight(),
    );
  } else {
    for (final t in figures.texts.skip(1)) {
      add(t.x, t.y, t.width, t.height, t.content);
    }
    for (final image in figures.images) {
      final c = image.container;
      final index = images.length + 1;
      images.add(
        G2PlannedImage(
          container: G2ImageContainer(
            containerId: 10 + index,
            name: 'hud-i$index',
            x: homePanelX + c.x,
            y: homePanelY + c.y,
            width: c.width,
            height: c.height,
          ),
          element: image.element,
          figureWidth: image.figureWidth,
          sliceX: image.sliceX,
        ),
      );
    }
  }
  if (texts.length > 8 || texts.length + images.length > 12) {
    return null;
  }
  return G2PagePlan(texts: texts, images: images);
}

/// Plans and paints the seed off the UI isolate (scene render and BMP
/// encode are pure CPU work). Null when the page is not a parseable seed or
/// the plan breaks a firmware limit.
Future<(G2PagePlan, List<Uint8List>)?> paintG2SeedInIsolate(
  PageLayout layout,
  int pageIndex,
) => Isolate.run(() {
  final plan = planG2SeedPage(layout, pageIndex: pageIndex);
  return plan == null ? null : (plan, buildG2PlanBitmaps(plan));
});
