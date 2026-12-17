/// Showcase [HudDocument]s for the preview renderer, golden tests, and the
/// preview tool.
///
/// All content is generic demonstration data: no personal names, accounts,
/// locations, device identities, or transcripts. Keep it that way — these
/// documents are rendered into committed golden PNGs.
///
/// Pure Dart, no Flutter imports.
library;

import '../hud_document.dart';

/// Stable keys for the sample set, in render order.
const List<String> previewSampleKeys = <String>[
  'status_dashboard',
  'agent_choice',
  'confirm_decision',
  'history_list',
  'long_briefing',
];

/// The full sample set, keyed by [previewSampleKeys].
Map<String, HudDocument> previewSampleDocuments() => <String, HudDocument>{
  for (final key in previewSampleKeys) key: previewSampleDocument(key),
};

/// Builds the sample named [key]. Throws [ArgumentError] for unknown keys.
HudDocument previewSampleDocument(String key) {
  switch (key) {
    case 'status_dashboard':
      return statusDashboardSample();
    case 'agent_choice':
      return agentChoiceSample();
    case 'confirm_decision':
      return confirmDecisionSample();
    case 'history_list':
      return historyListSample();
    case 'long_briefing':
      return longBriefingSample();
    default:
      throw ArgumentError.value(key, 'key', 'Unknown preview sample.');
  }
}

/// Connection + battery + capture progress: the ambient dashboard.
HudDocument statusDashboardSample() {
  return HudDocument(
    documentId: 'sample-status-dashboard',
    title: 'Work Bench',
    blocks: <HudBlock>[
      HudStatusBlock(
        elementId: HudElementId.parse('status-link'),
        label: 'Connected',
        state: HudStatusState.active,
      ),
      HudKeyValueBlock(
        elementId: HudElementId.parse('kv-device'),
        entries: <HudKeyValueEntry>[
          HudKeyValueEntry(label: 'Device', value: 'G2 demo'),
          HudKeyValueEntry(label: 'Battery', value: '82%'),
        ],
      ),
      HudProgressBlock(
        elementId: HudElementId.parse('progress-capture'),
        fraction: 0.65,
        label: 'Capture',
      ),
    ],
  );
}

/// A decision the agent needs an answer to, with two options.
HudDocument agentChoiceSample() {
  return HudDocument(
    documentId: 'sample-agent-choice',
    title: 'Agent request',
    priority: HudPriority.p1Urgent,
    blocks: <HudBlock>[
      HudChoiceBlock(
        elementId: HudElementId.parse('choice-send'),
        prompt: 'Send the corrected transcript to the agent?',
        options: <HudChoiceOption>[
          HudChoiceOption(
            optionId: HudElementId.parse('choice-send-yes'),
            label: 'Send it',
          ),
          HudChoiceOption(
            optionId: HudElementId.parse('choice-send-no'),
            label: 'Keep local',
          ),
        ],
        decisionId: 'decision-send-1',
      ),
    ],
  );
}

/// A confirm/cancel decision. Focus defaults to cancel.
HudDocument confirmDecisionSample() {
  return HudDocument(
    documentId: 'sample-confirm-decision',
    title: 'Confirm',
    priority: HudPriority.p1Urgent,
    blocks: <HudBlock>[
      HudConfirmBlock(
        elementId: HudElementId.parse('confirm-delete'),
        prompt: 'Delete the last saved memo?',
        decisionId: 'decision-delete-1',
      ),
    ],
  );
}

/// A selectable history list with a focused item mid-window.
HudDocument historyListSample() {
  return HudDocument(
    documentId: 'sample-history-list',
    title: 'History',
    blocks: <HudBlock>[
      HudListBlock(
        elementId: HudElementId.parse('list-history'),
        items: <HudListItem>[
          for (var i = 1; i <= 6; i++)
            HudListItem(
              itemId: HudElementId.parse('history-item-$i'),
              text: 'Entry $i of the demo list',
            ),
        ],
        selectedItemId: HudElementId.parse('history-item-3'),
      ),
    ],
  );
}

/// Long prose that must page on a paging device (and truncate on a
/// non-paging one).
HudDocument longBriefingSample() {
  const String prose =
      'The demo briefing walks through every block kind the HUD compiler '
      'knows how to place. It exists to prove that multi-page documents '
      'split cleanly across pages, that the page indicator stays readable, '
      'and that a non-paging device degrades to a truncated window instead '
      'of overflowing. '
      'Second paragraph: the preview renderer draws exactly what the '
      'compiled layout says, cell by cell, using the public-domain 8x8 '
      'font, so a golden diff means a real layout change. '
      'Third paragraph: agents can push documents with a priority and a '
      'time-to-live; the arbiter preempts, queues, expires, and falls back '
      'without ever blocking capture or transcription.';
  return HudDocument(
    documentId: 'sample-long-briefing',
    title: 'Briefing',
    priority: HudPriority.p3Ambient,
    ttl: const Duration(minutes: 5),
    blocks: <HudBlock>[
      HudTextBlock(
        elementId: HudElementId.parse('briefing-text'),
        text: prose,
      ),
    ],
  );
}
