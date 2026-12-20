/// Phase C0 glue between the voice bridge and the glasses HUD router.
///
/// [VoiceWebSocketConnections] reports each endpoint's HUD envelopes and
/// lifecycle to this bridge, which forwards them to a [HudBridgeRouter].
/// The router's outbound feedback and decisions go back through the same
/// connections, always to the endpoint that owns them. Nothing here shares
/// a queue, timer, or ready gate across endpoints.
library;

import 'dart:convert';
import 'dart:isolate';

import '../glass/display_arbiter.dart';
import '../glass/g2_driver.dart';
import '../glass/hud_bridge_router.dart';
import '../glass/hud_compiler.dart';
import '../glass/hud_document.dart';
import '../glass/hud_preferences.dart';
import '../glass/hud_telemetry.dart';
import '../glass/hud_template.dart';
import '../glass/preview/g2_page_preview.dart';
import 'voice_websocket_connections.dart';

final class VoiceWebSocketHudBridge
    implements VoiceWebSocketHudListener, HudBridgeOutbound {
  VoiceWebSocketHudBridge({
    void Function(String message)? log,
    HudTemplateRegistry? templates,
    HudPreferences? preferences,
    HudTelemetry? telemetry,
  }) {
    router = HudBridgeRouter(
      outbound: this,
      capabilities: g2DriverProfile.capabilities,
      preview: renderPreviewDataUri,
      log: log,
      templates: templates,
      preferences: preferences,
      telemetry: telemetry,
    );
  }

  late final HudBridgeRouter router;

  /// Set once the connections registry exists; it is constructed with this
  /// bridge as its listener.
  VoiceWebSocketConnections? connections;

  /// Attaches the slice runtime's arbiter (slice mode on) or detaches it.
  void attachArbiter(DisplayArbiter? arbiter) => router.attachArbiter(arbiter);

  /// Re-sends `ui.capabilities` to every ready endpoint (the loaded
  /// templates changed).
  void refreshCapabilities() => router.refreshCapabilities();

  /// The wearer changed a display preference: withdraw what may no longer
  /// show and announce the new effect to every ready endpoint.
  void preferencesChanged() => router.preferencesChanged();

  @override
  void hudEnvelope(String endpointId, Map<String, dynamic> envelope) =>
      router.enqueueInbound(endpointId, envelope);

  @override
  void endpointReady(String endpointId, {required bool resumed}) =>
      router.endpointReady(endpointId, resumed: resumed);

  @override
  void endpointConnectionLost(String endpointId) =>
      router.endpointDisconnected(endpointId);

  @override
  void endpointRemoved(String endpointId) =>
      router.removeEndpoint(endpointId);

  @override
  void sendFeedback(String endpointId, Map<String, Object?> message) {
    connections?.sendHudFeedback(endpointId, message);
  }

  @override
  void sendDecision(
    String endpointId,
    Map<String, Object?> message, {
    required DateTime expiresAt,
    void Function(bool delivered)? onDelivery,
  }) {
    final connections = this.connections;
    if (connections == null) {
      onDelivery?.call(false);
      return;
    }
    connections.sendDecisionResponse(
      endpointId,
      message,
      expiresAt: expiresAt,
      onDelivery: onDelivery,
    );
  }

  Future<void> dispose() => router.dispose();
}

/// Renders [document] as the G2 glasses would show it and returns it as a
/// `data:image/png;base64,` URI. A remote agent cannot open a phone file
/// path, so the bridge carries the preview inline in `ui.preview.result`'s
/// `png` field. The image is the 576x288 level canvas drawn by the same
/// planners the driver uses (decision frame, figure plan, or full-page text;
/// design system §3), so it matches the glasses. Pure Dart; never touches
/// the glasses.
///
/// Rendering runs on a short-lived isolate so compile and PNG encoding never
/// occupy the isolate that services BLE and audio callbacks.
Future<String?> renderPreviewDataUri(HudDocument document) =>
    Isolate.run(() => _renderPreviewDataUri(document));

String _renderPreviewDataUri(HudDocument document) {
  final now = DateTime.now();
  final layout = HudCompiler(profile: g2DriverProfile).compile(
    document,
    now: now,
  );
  final png = previewG2Page(layout, now: now).toPng();
  return 'data:image/png;base64,${base64Encode(png)}';
}
