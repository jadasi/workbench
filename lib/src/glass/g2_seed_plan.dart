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
/// Home widgets: the widget's own elements sit below the seed chrome in the
/// layout. The raster seed shows the current widget's text (each element's
/// text lines; a figure contributes its text fallback) in the reserved
/// two-row widget band, so a swipe is one text update plus the footer pager.
/// A widget that needs more than two rows is clipped to two. Figure widgets
/// therefore keep their text form on the home screen; the figure plan path
/// is for agent documents.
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
import 'g2_driver.dart' show g2ElementTextLines;
import 'g2_page_plan.dart';
import 'page_layout.dart';
import 'preview/glass_scene.dart';
import 'preview/hud_type.dart' show HudFace, measureType;
import 'preview/scene_gallery.dart' show homeSeedScene;
import 'seed.dart';

final RegExp _timePattern = RegExp(r'^\d{2}:\d{2}$');
final RegExp _linksPattern = RegExp(
  r'^Glasses (on|off)(?: (\d{1,3})%)? · Ring (on|off) · Phone (on|off)$',
);
final RegExp _countsPattern = RegExp(
  r'^Mics (streaming|off) · (\d+) connected · (\d+) queued$',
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

  String? reach;
  var position = 1;
  var total = 1;
  final widgetLines = <String>[];
  for (final element in layout.elements) {
    if (element.elementId == '${seedElementPrefix}footer') {
      final text = element.text ?? '';
      final match = _positionPattern.firstMatch(text);
      if (match != null) {
        position = int.parse(match.group(1)!);
        total = int.parse(match.group(2)!);
        reach = text.substring(0, match.start);
      } else {
        reach = text;
      }
    } else if (element.elementId == seedStatusElementId ||
        element.elementId.startsWith(seedElementPrefix)) {
      continue;
    } else {
      widgetLines.addAll(g2ElementTextLines(element));
    }
  }
  return homeSeedScene(
    time: lines[0],
    glassesConnected: links.group(1) == 'on',
    glassesBattery: links.group(2) == null ? null : int.parse(links.group(2)!),
    ringConnected: links.group(3) == 'on',
    phoneReady: links.group(4) == 'on',
    capturing: counts.group(1) == 'streaming',
    agentsConnected: int.parse(counts.group(2)!),
    decisionsQueued: int.parse(counts.group(3)!),
    reachHint: reach == null ? null : _fit(reach, 240),
    widgetLines: <String>[
      for (final line in widgetLines.take(2)) _fit(line.trim(), 528),
    ],
    widgetPosition: position,
    widgetTotal: total,
  );
}

/// Plans [pageIndex] of [layout] as the raster seed, or null to keep the
/// full-page text seed.
G2PagePlan? planG2SeedPage(PageLayout layout, {required int pageIndex}) {
  final scene = g2SeedScene(layout, pageIndex: pageIndex);
  return scene == null ? null : g2PlanFromScene(scene);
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
