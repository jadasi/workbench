/// The phone-side state of the agent-owned shell that is not part of the
/// glasses pipeline (Phase D3 to D5): agent templates, the wearer's
/// per-endpoint preferences, and local catalog telemetry. The controller
/// owns one instance, hands its parts to the HUD bridge, and exposes it to
/// the Tools page.
///
/// Everything here is app-private. Templates are mirrored to the selected
/// shared folder (see `hud_template_store.dart`); preferences and telemetry
/// never leave the phone.
library;

import 'dart:io';

import 'package:shared_preferences/shared_preferences.dart';

import 'glass/hud_preferences.dart';
import 'glass/hud_telemetry.dart';
import 'glass/hud_template.dart';
import 'glass/hud_template_store.dart';

/// SharedPreferences key holding every endpoint's preferences as JSON.
const String hudPreferencesKey = 'hud_preferences_v1';

/// A template used across enough sessions to propose for promotion.
final class HudPromotionCandidate {
  const HudPromotionCandidate({
    required this.name,
    required this.sessions,
    required this.renders,
  });

  final String name;
  final int sessions;
  final int renders;
}

final class HudShellState {
  HudShellState({
    DateTime Function()? now,
    this.onPreferencesChanged,
    this.onChanged,
    void Function(String message)? log,
  }) : _log = log {
    preferences = HudPreferences(now: now, onChanged: _preferencesChanged);
  }

  final void Function(String message)? _log;

  /// Called after the wearer changes preferences, so the owner can refresh
  /// the capabilities connected agents see.
  final void Function()? onPreferencesChanged;

  /// Called when anything the Tools page shows changed.
  final void Function()? onChanged;

  final HudTemplateRegistry templates = HudTemplateRegistry();
  final HudTelemetry telemetry = HudTelemetry();
  late final HudPreferences preferences;

  HudTemplatePersistence? _templateStore;
  HudTelemetryPersistence? _telemetryStore;
  SharedPreferences? _prefs;

  /// Loads templates (private, else validated shared recovery), preferences
  /// and telemetry. Call before endpoints connect, then refresh the
  /// capabilities.
  Future<void> initialize({
    required Directory directory,
    required SharedPreferences sharedPreferences,
    required HudSharedDocuments shared,
  }) async {
    _prefs = sharedPreferences;
    preferences.load(sharedPreferences.getString(hudPreferencesKey));
    _telemetryStore = HudTelemetryPersistence(
      telemetry: telemetry,
      file: HudPrivateTextFile(File('${directory.path}/hud_telemetry.json')),
    );
    await _telemetryStore!.load();
    _templateStore = HudTemplatePersistence(
      registry: templates,
      privateFile: HudPrivateTextFile(
        File('${directory.path}/hud_templates.json'),
      ),
      shared: shared,
      log: _log,
    );
    await _templateStore!.load();
    // Templates change while the Tools page is open. Counters change on
    // every render, so they do not notify; the page reads them on rebuild.
    final scheduleSave = templates.onChanged;
    templates.onChanged = () {
      scheduleSave?.call();
      onChanged?.call();
    };
    onChanged?.call();
  }

  void _preferencesChanged() {
    final prefs = _prefs;
    if (prefs != null) {
      // Best effort; the in-memory state already applies.
      prefs.setString(hudPreferencesKey, preferences.encode());
    }
    onPreferencesChanged?.call();
    onChanged?.call();
  }

  /// A folder was chosen or the app restarted with one: recover or mirror.
  Future<void> syncShared() async => _templateStore?.syncShared();

  /// Drops state of endpoints the wearer removed from the configuration.
  /// Never call it from startup: an empty configuration there is a pending
  /// restore, not a removal.
  void pruneTo(Set<String> configuredEndpointIds) {
    templates.pruneTo(configuredEndpointIds);
    preferences.pruneTo(configuredEndpointIds);
  }

  /// Templates used across at least three sessions that this phone still
  /// holds, most used first.
  List<HudPromotionCandidate> candidates() {
    final held = <String>{for (final (_, t) in templates.all) t.name};
    return <HudPromotionCandidate>[
      for (final usage in telemetry.candidates())
        if (held.contains(usage.name))
          HudPromotionCandidate(
            name: usage.name,
            sessions: usage.sessions,
            renders: usage.renders,
          ),
    ];
  }

  Future<HudCandidateExportResult> exportCandidate(String name) async =>
      await _templateStore?.exportCandidate(name) ??
      HudCandidateExportResult.failed;

  Future<void> dispose() async {
    await _templateStore?.flush();
    await _telemetryStore?.dispose();
  }
}
