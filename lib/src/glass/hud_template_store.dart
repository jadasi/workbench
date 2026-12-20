/// Durable storage for agent templates and the owner-review candidate export
/// (Phase D3 and D5, shell contract §3 and §5).
///
/// Follows the transcript-correction prompt pattern:
///
/// - The app-private JSON file is the working copy. Every save and delete
///   rewrites it from the validated in-memory registry, atomically.
/// - When a shared folder is selected, a mirror
///   (`workbench-hud-templates.json`) is rewritten from that same validated
///   state. The mirror carries templates only: no secrets, no data, no
///   transcripts, no addresses; endpoints appear by their configured ids.
/// - The shared file is read only for recovery, and only when the app-private
///   copy is absent or unreadable. Existing app-private data always wins.
///   Recovered text is validated before use. An invalid, partial, or
///   hand-edited shared file is ignored and never replaces the last
///   validated copy; it is also not overwritten while the registry has
///   nothing to mirror.
/// - Nothing here renders. A restored template is inert until a live session
///   renders it.
///
/// Pure Dart (dart:io only for the file adapter).
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'hud_telemetry.dart';
import 'hud_template.dart';
import 'hud_wire.dart';

/// The shared file the template mirror lives in.
const String hudTemplatesSharedFileName = 'workbench-hud-templates.json';

/// The shared file a promotion candidate is exported to.
String hudTemplateCandidateFileName(String name) =>
    'workbench-template-candidate-$name.json';

/// A small text document: read it, replace it.
abstract interface class HudTextFile {
  Future<String?> read();
  Future<void> write(String text);
}

/// An app-private file, replaced atomically (temp file, then rename).
final class HudPrivateTextFile implements HudTextFile {
  HudPrivateTextFile(this.file);

  final File file;

  @override
  Future<String?> read() async {
    try {
      if (!await file.exists()) {
        return null;
      }
      return await file.readAsString();
    } on Object {
      return null;
    }
  }

  @override
  Future<void> write(String text) async {
    await file.parent.create(recursive: true);
    final temp = File('${file.path}.tmp');
    await temp.writeAsString(text, flush: true);
    await temp.rename(file.path);
  }
}

/// Named documents in the selected shared folder. All three are injected so
/// the store stays free of platform code and testable.
final class HudSharedDocuments {
  const HudSharedDocuments({
    required this.available,
    required this.read,
    required this.write,
  });

  /// Whether a shared folder is selected right now.
  final bool Function() available;
  final Future<String?> Function(String fileName) read;
  final Future<void> Function(String fileName, String content) write;
}

/// What an export of a candidate did.
enum HudCandidateExportResult { exported, noFolder, notFound, failed }

/// Persists a [HudTemplateRegistry] and exports promotion candidates.
final class HudTemplatePersistence {
  HudTemplatePersistence({
    required this.registry,
    required HudTextFile privateFile,
    HudSharedDocuments? shared,
    void Function(String message)? log,
  }) : _private = privateFile,
       _shared = shared,
       _log = log {
    registry.onChanged = scheduleSave;
  }

  final HudTemplateRegistry registry;
  final HudTextFile _private;
  final HudSharedDocuments? _shared;
  final void Function(String message)? _log;

  bool _dirty = false;
  bool _writing = false;
  bool _loaded = false;
  Completer<void>? _idle;

  /// Loads the app-private copy. When it is absent or invalid, falls back to
  /// a validated shared recovery copy (if a folder is selected). Call it
  /// once at startup, before endpoints connect or after, then refresh the
  /// capabilities the agents saw.
  Future<void> load() async {
    final privateText = await _private.read();
    final privateSnapshot = privateText == null
        ? null
        : HudTemplatesSnapshot.parse(privateText);
    if (privateSnapshot != null) {
      registry.load(privateSnapshot);
      _loaded = true;
      _log?.call('[WorkBench][HudTemplates] state=loaded source=private');
      return;
    }
    _loaded = true;
    if (privateText != null) {
      _log?.call('[WorkBench][HudTemplates] state=private_invalid');
    }
    await _recoverFromShared();
  }

  Future<void> _recoverFromShared() async {
    final shared = _shared;
    if (shared == null || !shared.available()) {
      return;
    }
    try {
      final text = await shared.read(hudTemplatesSharedFileName);
      final snapshot = text == null ? null : HudTemplatesSnapshot.parse(text);
      if (snapshot == null) {
        _log?.call(
          '[WorkBench][HudTemplates] state=shared_ignored '
          'found=${text != null}',
        );
        return;
      }
      registry.load(snapshot);
      await _private.write(registry.encode());
      _log?.call('[WorkBench][HudTemplates] state=loaded source=shared');
    } on Object catch (error) {
      _log?.call(
        '[WorkBench][HudTemplates] state=shared_recovery_failed '
        'error=${error.runtimeType}',
      );
    }
  }

  /// Called after a shared folder is chosen: recovers from it when the
  /// private copy is absent, otherwise mirrors the private copy to it.
  Future<void> syncShared() async {
    final shared = _shared;
    if (shared == null || !shared.available()) {
      return;
    }
    if (registry.isEmpty && await _private.read() == null) {
      await _recoverFromShared();
    }
    await _mirror();
  }

  /// Schedules a rewrite of the private file and the mirror. Writes never
  /// overlap and a burst of changes coalesces into one more write.
  void scheduleSave() {
    if (!_loaded) {
      return;
    }
    _dirty = true;
    if (_writing) {
      return;
    }
    _writing = true;
    _idle = Completer<void>();
    unawaited(_drain());
  }

  Future<void> _drain() async {
    try {
      while (_dirty) {
        _dirty = false;
        final text = registry.encode();
        // Only a document that parses again is ever written.
        if (HudTemplatesSnapshot.parse(text) == null) {
          _log?.call('[WorkBench][HudTemplates] state=write_skipped');
          continue;
        }
        try {
          await _private.write(text);
        } on Object catch (error) {
          _log?.call(
            '[WorkBench][HudTemplates] state=private_write_failed '
            'error=${error.runtimeType}',
          );
        }
        await _mirror(text);
      }
    } finally {
      _writing = false;
      _idle?.complete();
    }
  }

  Future<void> _mirror([String? text]) async {
    final shared = _shared;
    if (shared == null || !shared.available()) {
      return;
    }
    try {
      if (registry.isEmpty) {
        // Do not overwrite a shared file we could not validate with an
        // empty one: it may be a hand edit worth keeping.
        final existing = await shared.read(hudTemplatesSharedFileName);
        if (existing != null && HudTemplatesSnapshot.parse(existing) == null) {
          _log?.call('[WorkBench][HudTemplates] state=mirror_kept_invalid');
          return;
        }
      }
      await shared.write(hudTemplatesSharedFileName, text ?? registry.encode());
    } on Object catch (error) {
      _log?.call(
        '[WorkBench][HudTemplates] state=mirror_failed '
        'error=${error.runtimeType}',
      );
    }
  }

  /// Completes when every scheduled write has finished.
  Future<void> flush() async {
    while (_writing) {
      await _idle?.future;
    }
  }

  /// Writes the template named [name] (body and params, no data) to the
  /// shared folder as `workbench-template-candidate-<name>.json`, for owner
  /// review. When several endpoints own that name, the highest version wins.
  /// The exported document is re-parsed before it is written.
  Future<HudCandidateExportResult> exportCandidate(String name) async {
    final shared = _shared;
    if (shared == null || !shared.available()) {
      return HudCandidateExportResult.noFolder;
    }
    if (!isValidHudTemplateName(name)) {
      return HudCandidateExportResult.notFound;
    }
    HudTemplate? best;
    for (final (_, template) in registry.all) {
      if (template.name == name &&
          (best == null || template.version > best.version)) {
        best = template;
      }
    }
    if (best == null) {
      return HudCandidateExportResult.notFound;
    }
    final text = const JsonEncoder.withIndent('  ').convert(<String, Object?>{
      'version': 1,
      'kind': 'template-candidate',
      'contractRevision': hudContractRevision,
      'name': best.name,
      'templateVersion': best.version,
      'params': best.paramsJson,
      'body': best.bodyJson,
    });
    try {
      HudTemplate.build(
        name: best.name,
        version: best.version,
        params: best.paramsJson,
        body: best.bodyJson,
        contractRevision: hudContractRevision,
      );
      await shared.write(hudTemplateCandidateFileName(best.name), text);
      _log?.call('[WorkBench][HudTemplates] state=candidate_exported');
      return HudCandidateExportResult.exported;
    } on Object catch (error) {
      _log?.call(
        '[WorkBench][HudTemplates] state=candidate_export_failed '
        'error=${error.runtimeType}',
      );
      return HudCandidateExportResult.failed;
    }
  }
}

/// Persists [HudTelemetry] counters to an app-private file, coalescing
/// bursts: at most one write per [delay]. A failed write loses nothing but
/// the latest counts and never affects rendering.
final class HudTelemetryPersistence {
  HudTelemetryPersistence({
    required this.telemetry,
    required HudTextFile file,
    this.delay = const Duration(seconds: 10),
  }) : _file = file {
    telemetry.onChanged = _schedule;
  }

  final HudTelemetry telemetry;
  final HudTextFile _file;
  final Duration delay;
  Timer? _timer;
  bool _disposed = false;

  Future<void> load() async {
    try {
      telemetry.load(await _file.read());
    } on Object {
      telemetry.load(null);
    }
  }

  void _schedule() {
    if (_disposed || _timer != null) {
      return;
    }
    _timer = Timer(delay, () {
      _timer = null;
      unawaited(flush());
    });
  }

  /// Writes the counters now.
  Future<void> flush() async {
    _timer?.cancel();
    _timer = null;
    try {
      await _file.write(telemetry.encode());
    } on Object {
      // Telemetry is best effort.
    }
  }

  Future<void> dispose() async {
    final pending = _timer != null;
    _disposed = true;
    if (pending) {
      await flush();
    }
    _timer?.cancel();
  }
}
