import 'package:flutter/material.dart';

import '../glass/hud_template_store.dart';
import '../hud_shell_state.dart';

/// Tools-page section: templates that agents render across many sessions
/// are promotion candidates (Phase D5, shell contract §5). The wearer can
/// export one (body and params, never data) to the shared folder for owner
/// review. The phone never promotes anything by itself.
final class HudCatalogSettings extends StatefulWidget {
  const HudCatalogSettings({
    required this.candidates,
    required this.hasSharedFolder,
    required this.onExport,
    super.key,
  });

  final List<HudPromotionCandidate> candidates;
  final bool hasSharedFolder;
  final Future<HudCandidateExportResult> Function(String name) onExport;

  @override
  State<HudCatalogSettings> createState() => _HudCatalogSettingsState();
}

final class _HudCatalogSettingsState extends State<HudCatalogSettings> {
  final Map<String, String> _status = <String, String>{};
  String? _exporting;

  Future<void> _export(String name) async {
    setState(() => _exporting = name);
    String message;
    try {
      message = switch (await widget.onExport(name)) {
        HudCandidateExportResult.exported =>
          'Exported workbench-template-candidate-$name.json',
        HudCandidateExportResult.noFolder => 'Choose a shared folder first',
        HudCandidateExportResult.notFound => 'That template is gone',
        HudCandidateExportResult.failed => 'Export failed',
      };
    } on Object {
      message = 'Export failed';
    }
    if (!mounted) {
      return;
    }
    setState(() {
      _exporting = null;
      _status[name] = message;
    });
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Card(
      key: const ValueKey<String>('tools-hud-catalog'),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Text('Template candidates', style: theme.textTheme.titleMedium),
            const SizedBox(height: 4),
            Text(
              'Templates used in at least three sessions. Export one to '
              'review it for the built-in catalog. Nothing is shared '
              'without your export.',
              style: theme.textTheme.bodySmall,
            ),
            for (final candidate in widget.candidates) ...<Widget>[
              const SizedBox(height: 16),
              Text(
                candidate.name,
                key: ValueKey<String>('hud-candidate-${candidate.name}'),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.titleSmall,
              ),
              const SizedBox(height: 4),
              Text(
                '${candidate.sessions} sessions · ${candidate.renders} renders',
                style: theme.textTheme.bodySmall,
              ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: <Widget>[
                  OutlinedButton(
                    key: ValueKey<String>('hud-export-${candidate.name}'),
                    onPressed: !widget.hasSharedFolder || _exporting != null
                        ? null
                        : () => _export(candidate.name),
                    child: const Text('Export candidate'),
                  ),
                ],
              ),
              if (!widget.hasSharedFolder)
                Padding(
                  padding: const EdgeInsets.only(top: 4),
                  child: Text(
                    'Choose a shared folder to export.',
                    style: theme.textTheme.bodySmall,
                  ),
                )
              else if (_status[candidate.name] != null)
                Padding(
                  padding: const EdgeInsets.only(top: 4),
                  child: Text(
                    _status[candidate.name]!,
                    key: ValueKey<String>('hud-export-status-${candidate.name}'),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodySmall,
                  ),
                ),
            ],
          ],
        ),
      ),
    );
  }
}
