/// Plans a decision page as the G2 decision frame (design system §6,
/// gallery direction B; Phase C2 "decision subject raster").
///
/// The frame is built by `decisionFrameScene` in the reference gallery, the
/// same code the `agent_choice`, `confirm_high_risk`, and `choice_paged`
/// goldens pin, then converted to firmware containers:
///
/// - the proven 1×1 `evt-0` event-capture container (P23) instead of the
///   gallery's prompt capture,
/// - every scene text container as a firmware text container, borders and
///   padding included (ids 1…),
/// - every scene image container (header status, subject hero, cursor
///   column, footer glyphs) painted once from the scene's full-canvas render
///   and cropped (ids 11…, clear of `img-10`).
///
/// Every live value keeps the container shape: a focus move changes only
/// the cursor column's pixels, a countdown tick only the header status, so
/// the in-place sink sends one small image and never rebuilds.
///
/// Pure Dart, no Flutter imports.
library;

import 'dart:typed_data';

import '../protocol/g2_protocol.dart' show G2ImageContainer, G2TextContainer;
import 'g2_page_plan.dart';
import 'hud_lint.dart' show HudLintSeverity;
import 'page_layout.dart';
import 'preview/glass_scene.dart';
import 'preview/scene_gallery.dart' show decisionFrameScene;

/// The single decision element on [pageIndex] of [layout] (a choice or list
/// carrying a decision id), or null when the page holds none, or holds
/// anything else besides it.
LayoutElement? g2DecisionElement(PageLayout layout, int pageIndex) {
  LayoutElement? decision;
  for (final element in layout.elementsOnPage(pageIndex)) {
    final isDecision =
        element.decisionId != null &&
        (element.kind == LayoutElementKind.choice ||
            element.kind == LayoutElementKind.list);
    if (isDecision) {
      if (decision != null) {
        return null;
      }
      decision = element;
      continue;
    }
    // Decisions stand alone (lint DECISION_EMBEDDED); anything else on the
    // page keeps the proven text frame.
    return null;
  }
  return decision;
}

/// Formats a remaining time as `m:ss` (the decision frame countdown).
String g2DecisionCountdown(Duration remaining) {
  final seconds = remaining.isNegative ? 0 : remaining.inSeconds;
  return '${seconds ~/ 60}:${(seconds % 60).toString().padLeft(2, '0')}';
}

/// Builds the decision frame scene for [pageIndex] of [layout] at [now], or
/// null when the page is not a stand-alone decision.
GlassScene? g2DecisionScene(
  PageLayout layout, {
  required int pageIndex,
  required DateTime now,
}) {
  final element = g2DecisionElement(layout, pageIndex);
  if (element == null || element.subRows.isEmpty) {
    return null;
  }
  final answers = <String>[for (final row in element.subRows) row.label];
  var focused = element.subRows.indexWhere((row) => row.selected);
  if (focused < 0) {
    focused = element.subRows.indexWhere(
      (row) => row.itemId == element.focusItemId,
    );
  }
  final expiresAt = layout.expiresAt;
  final highRisk = element.decisionRisk == 'high';
  return decisionFrameScene(
    agent: element.agent ?? '',
    prompt: element.decisionPrompt ?? element.text ?? '',
    answers: answers,
    focused: focused < 0 ? 0 : focused,
    deadline: expiresAt == null
        ? null
        : g2DecisionCountdown(expiresAt.difference(now)),
    highRisk: highRisk,
    armed:
        highRisk &&
        layout.armedDecisionId != null &&
        layout.armedDecisionId == element.decisionId,
    stakes: element.stakes,
    checked: element.subRows.any((row) => row.checked != null)
        ? <bool?>[for (final row in element.subRows) row.checked]
        : null,
  );
}

/// Converts [scene] to a firmware container plan with pre-painted images,
/// or returns null when the scene breaks a firmware limit.
G2PagePlan? g2PlanFromScene(GlassScene scene) {
  if (scene.check().any((f) => f.severity == HudLintSeverity.error)) {
    return null;
  }
  final texts = <G2TextContainer>[G2TextContainer.eventCapture];
  for (var i = 0; i < scene.texts.length; i++) {
    final t = scene.texts[i];
    texts.add(
      G2TextContainer(
        containerId: i + 1,
        name: 'hud-t${i + 1}',
        x: t.rect.x,
        y: t.rect.y,
        width: t.rect.width,
        height: t.rect.height,
        content: t.text,
        borderWidth: t.borderWidth,
        borderColor: t.borderWidth > 0 ? t.borderLevel : 0,
        borderRadius: t.borderRadius,
        paddingLength: t.padding,
      ),
    );
  }
  final canvas = scene.render();
  final images = <G2PlannedImage>[];
  for (var i = 0; i < scene.images.length; i++) {
    final r = scene.images[i].rect;
    final levels = Uint8List(r.width * r.height);
    for (var y = 0; y < r.height; y++) {
      for (var x = 0; x < r.width; x++) {
        levels[y * r.width + x] = canvas.levelAt(r.x + x, r.y + y);
      }
    }
    images.add(
      G2PlannedImage.prepainted(
        container: G2ImageContainer(
          containerId: 11 + i,
          name: 'hud-i${i + 1}',
          x: r.x,
          y: r.y,
          width: r.width,
          height: r.height,
        ),
        levels: levels,
      ),
    );
  }
  if (texts.length + images.length > 12) {
    return null;
  }
  return G2PagePlan(
    texts: List<G2TextContainer>.unmodifiable(texts),
    images: List<G2PlannedImage>.unmodifiable(images),
  );
}

/// Plans [pageIndex] of [layout] as the decision frame at [now], or null to
/// keep the text frame.
G2PagePlan? planG2DecisionPage(
  PageLayout layout, {
  required int pageIndex,
  required DateTime now,
}) {
  final scene = g2DecisionScene(layout, pageIndex: pageIndex, now: now);
  return scene == null ? null : g2PlanFromScene(scene);
}
