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
  'header_badge_footer',
  'vitals_stack',
  'trend_line',
  'usage_bars',
  'card_vitals',
  'row_pair',
  'tiles_overview',
  'nested_dashboard',
  'status_mosaic',
  'list_with_footer',
  'emphasis_hierarchy',
  'mixed_dashboard',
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
    case 'header_badge_footer':
      return headerBadgeFooterSample();
    case 'vitals_stack':
      return vitalsStackSample();
    case 'trend_line':
      return trendLineSample();
    case 'usage_bars':
      return usageBarsSample();
    case 'card_vitals':
      return cardVitalsSample();
    case 'row_pair':
      return rowPairSample();
    case 'tiles_overview':
      return tilesOverviewSample();
    case 'nested_dashboard':
      return nestedDashboardSample();
    case 'status_mosaic':
      return statusMosaicSample();
    case 'list_with_footer':
      return listWithFooterSample();
    case 'emphasis_hierarchy':
      return emphasisHierarchySample();
    case 'mixed_dashboard':
      return mixedDashboardSample();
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

/// Header with agent and status glyphs, an inline badge, and gesture hints.
HudDocument headerBadgeFooterSample() {
  return HudDocument(
    documentId: 'sample-header-badge-footer',
    blocks: <HudBlock>[
      HudHeaderBlock(
        elementId: HudElementId.parse('hdr-main'),
        title: 'Work Bench',
        agent: 'Hermes',
        statusIconIds: <String>['battery', 'signal'],
      ),
      HudBadgeBlock(
        elementId: HudElementId.parse('badge-queue'),
        count: 3,
      ),
      HudTextBlock(
        elementId: HudElementId.parse('txt-note'),
        text: 'Three corrections are waiting for review.',
      ),
      HudFooterBlock(
        elementId: HudElementId.parse('ftr-hints'),
        hints: <HudFooterHint>[
          HudFooterHint(gesture: 'tap', label: 'select'),
          HudFooterHint(gesture: 'hold', label: 'focus'),
          HudFooterHint(gesture: 'double-tap', label: 'back'),
        ],
      ),
    ],
  );
}

/// Stack of stat and spark blocks: the classic vitals column.
HudDocument vitalsStackSample() {
  return HudDocument(
    documentId: 'sample-vitals-stack',
    blocks: <HudBlock>[
      HudStackBlock(
        elementId: HudElementId.parse('stack-vitals'),
        children: <HudBlock>[
          HudStatBlock(
            elementId: HudElementId.parse('stat-cpu'),
            value: '42',
            unit: '%',
            label: 'CPU',
            delta: '+3',
          ),
          HudStatBlock(
            elementId: HudElementId.parse('stat-mem'),
            value: '6.2',
            unit: 'GB',
            label: 'Memory',
          ),
          HudSparkBlock(
            elementId: HudElementId.parse('spark-temp'),
            label: 'Temp',
            series: <double>[34, 35, 36, 35.5, 36, 37, 36.5, 36],
          ),
        ],
      ),
    ],
  );
}

/// Two labelled line-chart series with axis labels.
HudDocument trendLineSample() {
  return HudDocument(
    documentId: 'sample-trend-line',
    blocks: <HudBlock>[
      HudLineBlock(
        elementId: HudElementId.parse('line-trend'),
        xLabel: 'minutes',
        yLabel: 'percent',
        series: <HudLineSeries>[
          HudLineSeries(
            name: 'cpu',
            points: <double>[20, 35, 30, 45, 60, 55, 40, 42],
          ),
          HudLineSeries(
            name: 'memory',
            points: <double>[50, 52, 55, 58, 60, 62, 61, 62],
          ),
        ],
      ),
    ],
  );
}

/// Horizontal bar chart of storage-style usage.
HudDocument usageBarsSample() {
  return HudDocument(
    documentId: 'sample-usage-bars',
    blocks: <HudBlock>[
      HudBarBlock(
        elementId: HudElementId.parse('bars-usage'),
        orientation: HudBarOrientation.horizontal,
        bars: <HudBarEntry>[
          HudBarEntry(label: 'Disk', value: 64),
          HudBarEntry(label: 'Cache', value: 28),
          HudBarEntry(label: 'Logs', value: 12),
        ],
      ),
    ],
  );
}

/// A titled card wrapping a stat and a spark.
HudDocument cardVitalsSample() {
  return HudDocument(
    documentId: 'sample-card-vitals',
    blocks: <HudBlock>[
      HudCardBlock(
        elementId: HudElementId.parse('card-vitals'),
        title: 'Vitals',
        children: <HudBlock>[
          HudStatBlock(
            elementId: HudElementId.parse('stat-hr'),
            value: '72',
            unit: 'bpm',
            label: 'Heart rate',
          ),
          HudSparkBlock(
            elementId: HudElementId.parse('spark-hr'),
            series: <double>[70, 72, 75, 73, 71, 72, 74, 72],
          ),
        ],
      ),
    ],
  );
}

/// A half/half row with two text children.
HudDocument rowPairSample() {
  return HudDocument(
    documentId: 'sample-row-pair',
    blocks: <HudBlock>[
      HudRowBlock(
        elementId: HudElementId.parse('row-pair'),
        split: HudRowSplit.half,
        children: <HudBlock>[
          HudTextBlock(
            elementId: HudElementId.parse('txt-left'),
            text: 'Capture idle',
            emphasis: HudEmphasis.primary,
          ),
          HudTextBlock(
            elementId: HudElementId.parse('txt-right'),
            text: 'Queue empty',
            emphasis: HudEmphasis.secondary,
          ),
        ],
      ),
    ],
  );
}

/// A four-tile overview grid of stats.
HudDocument tilesOverviewSample() {
  return HudDocument(
    documentId: 'sample-tiles-overview',
    blocks: <HudBlock>[
      HudTilesBlock(
        elementId: HudElementId.parse('tiles-overview'),
        children: <HudBlock>[
          HudStatBlock(
            elementId: HudElementId.parse('tile-cpu'),
            value: '42',
            unit: '%',
            label: 'CPU',
          ),
          HudStatBlock(
            elementId: HudElementId.parse('tile-mem'),
            value: '6.2',
            unit: 'GB',
            label: 'Memory',
          ),
          HudStatBlock(
            elementId: HudElementId.parse('tile-net'),
            value: '120',
            unit: 'kb/s',
            label: 'Network',
          ),
          HudStatBlock(
            elementId: HudElementId.parse('tile-up'),
            value: '9d',
            label: 'Uptime',
          ),
        ],
      ),
    ],
  );
}

/// Three container levels: stack > card > stack (the depth limit).
HudDocument nestedDashboardSample() {
  return HudDocument(
    documentId: 'sample-nested-dashboard',
    blocks: <HudBlock>[
      HudStackBlock(
        elementId: HudElementId.parse('stack-outer'),
        children: <HudBlock>[
          HudCardBlock(
            elementId: HudElementId.parse('card-status'),
            title: 'Status',
            children: <HudBlock>[
              HudStackBlock(
                elementId: HudElementId.parse('stack-inner'),
                children: <HudBlock>[
                  HudTextBlock(
                    elementId: HudElementId.parse('txt-link'),
                    text: 'Link stable',
                  ),
                  HudStatusBlock(
                    elementId: HudElementId.parse('status-batt'),
                    label: 'Battery 82%',
                    state: HudStatusState.success,
                  ),
                ],
              ),
            ],
          ),
        ],
      ),
    ],
  );
}

/// One status block per state: the full glyph/brightness vocabulary.
HudDocument statusMosaicSample() {
  return HudDocument(
    documentId: 'sample-status-mosaic',
    blocks: <HudBlock>[
      HudStatusBlock(
        elementId: HudElementId.parse('status-neutral'),
        label: 'Idle',
        state: HudStatusState.neutral,
      ),
      HudStatusBlock(
        elementId: HudElementId.parse('status-active'),
        label: 'Streaming',
        state: HudStatusState.active,
      ),
      HudStatusBlock(
        elementId: HudElementId.parse('status-success'),
        label: 'Saved',
        state: HudStatusState.success,
      ),
      HudStatusBlock(
        elementId: HudElementId.parse('status-warning'),
        label: 'Retry pending',
        state: HudStatusState.warning,
      ),
      HudStatusBlock(
        elementId: HudElementId.parse('status-critical'),
        label: 'Link lost',
        state: HudStatusState.critical,
      ),
    ],
  );
}

/// An interactive list with the footer hints it requires (no
/// NO_FOOTER_ACTION finding).
HudDocument listWithFooterSample() {
  return HudDocument(
    documentId: 'sample-list-footer',
    blocks: <HudBlock>[
      HudListBlock(
        elementId: HudElementId.parse('list-queue'),
        items: <HudListItem>[
          HudListItem(
            itemId: HudElementId.parse('queue-item-1'),
            text: 'Correction ready',
          ),
          HudListItem(
            itemId: HudElementId.parse('queue-item-2'),
            text: 'Export pending',
          ),
          HudListItem(
            itemId: HudElementId.parse('queue-item-3'),
            text: 'Sync complete',
          ),
        ],
        selectedItemId: HudElementId.parse('queue-item-1'),
      ),
      HudFooterBlock(
        elementId: HudElementId.parse('ftr-queue'),
        hints: <HudFooterHint>[
          HudFooterHint(gesture: 'swipe', label: 'scroll'),
          HudFooterHint(gesture: 'tap', label: 'open'),
        ],
      ),
    ],
  );
}

/// The three emphasis levels on three text rows.
HudDocument emphasisHierarchySample() {
  return HudDocument(
    documentId: 'sample-emphasis-hierarchy',
    blocks: <HudBlock>[
      HudTextBlock(
        elementId: HudElementId.parse('txt-primary'),
        text: 'Primary: the current task',
        emphasis: HudEmphasis.primary,
      ),
      HudTextBlock(
        elementId: HudElementId.parse('txt-secondary'),
        text: 'Secondary: supporting context',
        emphasis: HudEmphasis.secondary,
      ),
      HudTextBlock(
        elementId: HudElementId.parse('txt-focus'),
        text: 'Focus: the selected row',
        emphasis: HudEmphasis.focus,
      ),
    ],
  );
}

/// Header, key-values, progress, a stat, and footer hints together: the
/// full ambient dashboard.
HudDocument mixedDashboardSample() {
  return HudDocument(
    documentId: 'sample-mixed-dashboard',
    title: 'Dashboard',
    blocks: <HudBlock>[
      HudHeaderBlock(
        elementId: HudElementId.parse('hdr-dash'),
        title: 'Session',
        agent: 'Hermes',
      ),
      HudKeyValueBlock(
        elementId: HudElementId.parse('kv-dash'),
        entries: <HudKeyValueEntry>[
          HudKeyValueEntry(label: 'Device', value: 'G2 demo'),
          HudKeyValueEntry(label: 'Battery', value: '82%'),
        ],
      ),
      HudProgressBlock(
        elementId: HudElementId.parse('progress-sync'),
        fraction: 0.4,
        label: 'Sync',
      ),
      HudStatBlock(
        elementId: HudElementId.parse('stat-segments'),
        value: '17',
        label: 'Segments',
      ),
      HudFooterBlock(
        elementId: HudElementId.parse('ftr-dash'),
        hints: <HudFooterHint>[
          HudFooterHint(gesture: 'double-tap', label: 'back'),
        ],
      ),
    ],
  );
}
