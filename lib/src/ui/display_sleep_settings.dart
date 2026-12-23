import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../glass/display_sleep.dart';

/// Tools card for the glasses display sleep policy (owner decision,
/// 2026-12-22): idle timeout, the longer pending-decision timeout, and the
/// head-lift wake source. One filled primary action; grayscale throughout.
final class DisplaySleepSettings extends StatefulWidget {
  const DisplaySleepSettings({
    required this.policy,
    required this.onSave,
    super.key,
  });

  final DisplaySleepPolicy policy;
  final Future<void> Function({
    int? idleSeconds,
    int? decisionSeconds,
    bool? headWakeEnabled,
  })
  onSave;

  @override
  State<DisplaySleepSettings> createState() => _DisplaySleepSettingsState();
}

class _DisplaySleepSettingsState extends State<DisplaySleepSettings> {
  final _formKey = GlobalKey<FormState>();
  late final TextEditingController _idleController;
  late final TextEditingController _decisionController;
  late bool _headWake;
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    _idleController = TextEditingController(
      text: '${widget.policy.idleTimeout.inSeconds}',
    );
    _decisionController = TextEditingController(
      text: '${widget.policy.decisionIdleTimeout.inSeconds}',
    );
    _headWake = widget.policy.headWakeEnabled;
  }

  @override
  void didUpdateWidget(DisplaySleepSettings oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.policy.idleTimeout.inSeconds !=
        int.tryParse(_idleController.text)) {
      _idleController.text = '${widget.policy.idleTimeout.inSeconds}';
    }
    if (widget.policy.decisionIdleTimeout.inSeconds !=
        int.tryParse(_decisionController.text)) {
      _decisionController.text =
          '${widget.policy.decisionIdleTimeout.inSeconds}';
    }
    _headWake = widget.policy.headWakeEnabled;
  }

  @override
  void dispose() {
    _idleController.dispose();
    _decisionController.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    if (_saving || !(_formKey.currentState?.validate() ?? false)) {
      return;
    }
    setState(() => _saving = true);
    try {
      await widget.onSave(
        idleSeconds: int.parse(_idleController.text.trim()),
        decisionSeconds: int.parse(_decisionController.text.trim()),
        headWakeEnabled: _headWake,
      );
    } on Object {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Could not save display sleep.')),
        );
      }
    } finally {
      if (mounted) {
        setState(() => _saving = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Text(
              'Glasses display sleep',
              style: theme.textTheme.titleMedium,
            ),
            const SizedBox(height: 4),
            Text(
              'The Agent HUD blanks after idle and wakes on a tap, a swipe, '
              'or "hey" plus an agent name. What is on the glasses stays as '
              'it was.',
              style: theme.textTheme.bodyMedium,
            ),
            const SizedBox(height: 12),
            Form(
              key: _formKey,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  TextFormField(
                    key: const ValueKey<String>('display-sleep-idle-field'),
                    controller: _idleController,
                    enabled: !_saving,
                    keyboardType: TextInputType.number,
                    inputFormatters: <TextInputFormatter>[
                      FilteringTextInputFormatter.digitsOnly,
                    ],
                    decoration: const InputDecoration(
                      labelText: 'Idle timeout (seconds)',
                      helperText: '5–300. How long the HUD stays lit with '
                          'no head or touch activity.',
                    ),
                    validator: (value) {
                      final seconds = int.tryParse((value ?? '').trim());
                      if (seconds == null || seconds < 5 || seconds > 300) {
                        return 'Enter 5–300 seconds.';
                      }
                      return null;
                    },
                  ),
                  const SizedBox(height: 8),
                  TextFormField(
                    key: const ValueKey<String>(
                      'display-sleep-decision-field',
                    ),
                    controller: _decisionController,
                    enabled: !_saving,
                    keyboardType: TextInputType.number,
                    inputFormatters: <TextInputFormatter>[
                      FilteringTextInputFormatter.digitsOnly,
                    ],
                    decoration: const InputDecoration(
                      labelText: 'Pending decision timeout (seconds)',
                      helperText: '10–600. Longer window while a decision '
                          'awaits an answer; its own deadline still applies.',
                    ),
                    validator: (value) {
                      final seconds = int.tryParse((value ?? '').trim());
                      if (seconds == null || seconds < 10 || seconds > 600) {
                        return 'Enter 10–600 seconds.';
                      }
                      return null;
                    },
                  ),
                  const SizedBox(height: 8),
                  SwitchListTile(
                    key: const ValueKey<String>('display-sleep-head-wake'),
                    value: _headWake,
                    onChanged: _saving
                        ? null
                        : (value) => setState(() => _headWake = value),
                    title: const Text('Head lift wakes the display'),
                    subtitle: const Text(
                      'Experimental: the glasses motion sensor streams '
                      'slowly, so lifts wake late. Tap, swipe, and the '
                      'spoken wake word always wake it.',
                    ),
                    contentPadding: EdgeInsets.zero,
                  ),
                ],
              ),
            ),
            const SizedBox(height: 12),
            FilledButton(
              key: const ValueKey<String>('save-display-sleep-button'),
              onPressed: _saving ? null : _save,
              child: const Text('Save sleep settings'),
            ),
          ],
        ),
      ),
    );
  }
}
