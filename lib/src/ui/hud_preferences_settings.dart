import 'package:flutter/material.dart';

import '../glass/hud_document.dart';
import '../glass/hud_preferences.dart';

/// One agent endpoint the wearer can set display preferences for.
final class HudPreferenceEndpoint {
  const HudPreferenceEndpoint({required this.id, required this.label});

  /// The endpoint's stable configured id (the preference key).
  final String id;

  /// What the wearer calls it: the agent names, never an address.
  final String label;
}

/// Tools-page section: per-endpoint display preferences (Phase D4, shell
/// contract §2). Which spaces may show, quiet hours, and a mute. The
/// settings stay on the phone; the agent only learns their effect.
final class HudPreferencesSettings extends StatelessWidget {
  const HudPreferencesSettings({
    required this.endpoints,
    required this.preferences,
    required this.onChanged,
    this.pickTime = _defaultPickTime,
    super.key,
  });

  final List<HudPreferenceEndpoint> endpoints;
  final HudPreferences preferences;
  final void Function(String endpointId, HudEndpointPreferences value)
  onChanged;

  /// Time picker seam, so tests do not drive a dialog.
  final Future<TimeOfDay?> Function(BuildContext context, TimeOfDay initial)
  pickTime;

  static Future<TimeOfDay?> _defaultPickTime(
    BuildContext context,
    TimeOfDay initial,
  ) => showTimePicker(context: context, initialTime: initial);

  static const HudQuietHours defaultQuietHours = HudQuietHours(
    startMinute: 22 * 60,
    endMinute: 7 * 60,
  );

  static String formatMinute(int minute) =>
      '${(minute ~/ 60).toString().padLeft(2, '0')}:'
      '${(minute % 60).toString().padLeft(2, '0')}';

  static const Map<HudSpace, String> _spaceLabels = <HudSpace, String>{
    HudSpace.interrupt: 'Alerts',
    HudSpace.focus: 'Focus',
    HudSpace.glance: 'Widgets',
  };

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Card(
      key: const ValueKey<String>('tools-hud-preferences'),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Text('Display preferences', style: theme.textTheme.titleMedium),
            const SizedBox(height: 4),
            Text(
              'Choose what each agent may show on the glasses. Decisions '
              'always show. Agents only learn that a document was held back.',
              style: theme.textTheme.bodySmall,
            ),
            const SizedBox(height: 12),
            Text(
              preferences.micsPaused
                  ? 'Listening paused · glasses audio is discarded'
                  : 'Listening to the glasses mics',
              style: theme.textTheme.bodyMedium,
            ),
            const SizedBox(height: 8),
            OutlinedButton(
              key: const ValueKey<String>('hud-pause-listening'),
              onPressed: () =>
                  preferences.micsPaused = !preferences.micsPaused,
              child: Text(
                preferences.micsPaused ? 'Resume listening' : 'Pause listening',
              ),
            ),
            SwitchListTile(
              key: const ValueKey<String>('hud-live-drafts'),
              contentPadding: EdgeInsets.zero,
              title: const Text('Show words while speaking'),
              subtitle: Text(
                'Only after an agent\'s wake phrase',
                style: theme.textTheme.bodySmall,
              ),
              value: preferences.liveDrafts,
              onChanged: (value) => preferences.liveDrafts = value,
            ),
            if (preferences.sharingPaused) ...<Widget>[
              const SizedBox(height: 12),
              Text(
                'Off the record · speech is not shared with agents',
                style: theme.textTheme.bodyMedium,
              ),
              const SizedBox(height: 8),
              OutlinedButton(
                key: const ValueKey<String>('hud-resume-sharing'),
                onPressed: () => preferences.sharingPaused = false,
                child: const Text('Resume sharing'),
              ),
            ],
            for (final endpoint in endpoints) ...<Widget>[
              const SizedBox(height: 16),
              _endpointSection(context, endpoint),
            ],
          ],
        ),
      ),
    );
  }

  Widget _endpointSection(BuildContext context, HudPreferenceEndpoint endpoint) {
    final theme = Theme.of(context);
    final prefs = preferences.forEndpoint(endpoint.id);
    final quiet = prefs.quietHours ?? defaultQuietHours;
    final effect = preferences.effectFor(endpoint.id);
    final status = switch (effect.effect) {
      'muted' => 'Muted · only decisions show',
      'quietHours' => 'Quiet hours now · only decisions and alerts show',
      'restricted' =>
        'Showing ${effect.allowedSpaces.map(_label).join(', ')} and decisions',
      _ => 'Showing everything',
    };
    final key = endpoint.id;
    return Column(
      key: ValueKey<String>('hud-preferences-$key'),
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Text(
          endpoint.label,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: theme.textTheme.titleSmall,
        ),
        const SizedBox(height: 4),
        Text(
          status,
          key: ValueKey<String>('hud-preferences-status-$key'),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: theme.textTheme.bodySmall,
        ),
        SwitchListTile(
          key: ValueKey<String>('hud-mute-$key'),
          contentPadding: EdgeInsets.zero,
          title: const Text('Mute agent'),
          subtitle: Text(
            'Hold back everything except decisions.',
            style: theme.textTheme.bodySmall,
          ),
          value: prefs.muted,
          onChanged: (value) =>
              onChanged(endpoint.id, prefs.copyWith(muted: value)),
        ),
        SwitchListTile(
          key: ValueKey<String>('hud-share-speech-$key'),
          contentPadding: EdgeInsets.zero,
          title: const Text('Share all speech'),
          subtitle: Text(
            'Send this server everything heard, not only requests to it.',
            style: theme.textTheme.bodySmall,
          ),
          value: prefs.shareSpeech,
          onChanged: (value) =>
              onChanged(endpoint.id, prefs.copyWith(shareSpeech: value)),
        ),
        SwitchListTile(
          key: ValueKey<String>('hud-follow-up-$key'),
          contentPadding: EdgeInsets.zero,
          title: const Text('Reply without "Hey"'),
          subtitle: Text(
            'For 20 seconds after an answer, the next words go back to it.',
            style: theme.textTheme.bodySmall,
          ),
          value: prefs.followUp,
          onChanged: (value) =>
              onChanged(endpoint.id, prefs.copyWith(followUp: value)),
        ),
        const SizedBox(height: 4),
        Text('Allowed spaces', style: theme.textTheme.bodyMedium),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: <Widget>[
            for (final space in HudSpace.values)
              FilterChip(
                key: ValueKey<String>('hud-space-${space.name}-$key'),
                label: Text(_spaceLabels[space]!),
                selected: prefs.allowedSpaces.contains(space),
                onSelected: (selected) {
                  final next = <HudSpace>{...prefs.allowedSpaces};
                  selected ? next.add(space) : next.remove(space);
                  onChanged(endpoint.id, prefs.copyWith(allowedSpaces: next));
                },
              ),
          ],
        ),
        SwitchListTile(
          key: ValueKey<String>('hud-quiet-$key'),
          contentPadding: EdgeInsets.zero,
          title: const Text('Quiet hours'),
          subtitle: Text(
            '${formatMinute(quiet.startMinute)} to '
            '${formatMinute(quiet.endMinute)} · only decisions and alerts '
            'show',
            style: theme.textTheme.bodySmall,
          ),
          value: prefs.quietHoursEnabled,
          onChanged: (value) => onChanged(
            endpoint.id,
            prefs.copyWith(quietHours: quiet, quietHoursEnabled: value),
          ),
        ),
        if (prefs.quietHoursEnabled)
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: <Widget>[
              OutlinedButton(
                key: ValueKey<String>('hud-quiet-start-$key'),
                onPressed: () async {
                  final picked = await pickTime(
                    context,
                    TimeOfDay(
                      hour: quiet.startMinute ~/ 60,
                      minute: quiet.startMinute % 60,
                    ),
                  );
                  if (picked != null) {
                    onChanged(
                      endpoint.id,
                      prefs.copyWith(
                        quietHours: HudQuietHours(
                          startMinute: picked.hour * 60 + picked.minute,
                          endMinute: quiet.endMinute,
                        ),
                      ),
                    );
                  }
                },
                child: Text('Set start ${formatMinute(quiet.startMinute)}'),
              ),
              OutlinedButton(
                key: ValueKey<String>('hud-quiet-end-$key'),
                onPressed: () async {
                  final picked = await pickTime(
                    context,
                    TimeOfDay(
                      hour: quiet.endMinute ~/ 60,
                      minute: quiet.endMinute % 60,
                    ),
                  );
                  if (picked != null) {
                    onChanged(
                      endpoint.id,
                      prefs.copyWith(
                        quietHours: HudQuietHours(
                          startMinute: quiet.startMinute,
                          endMinute: picked.hour * 60 + picked.minute,
                        ),
                      ),
                    );
                  }
                },
                child: Text('Set end ${formatMinute(quiet.endMinute)}'),
              ),
            ],
          ),
      ],
    );
  }

  static String _label(String space) => switch (space) {
    'interrupt' => 'alerts',
    'focus' => 'focus',
    _ => 'widgets',
  };
}
