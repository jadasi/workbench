/// The seed: the one screen the phone composes by itself (shell contract §1).
///
/// It is the arbiter's home document. Home-screen widgets (the `glance`
/// space) sit beneath its chrome, one at a time. The seed never carries
/// transcript, message, or notification text: only the clock, link and
/// capture state, agent counts, and one reach hint.
///
/// Shape rule: every chrome element is one short text line with a fixed
/// element id, so a clock tick, a link change, or a capture change is an
/// in-place text update and never a rebuild. Only a different widget (or a
/// widget with a different structure) rebuilds the page.
///
/// Pure Dart, no Flutter imports.
library;

import 'hud_document.dart';

/// The document id of the seed. The arbiter treats it as the lowest space:
/// anything an agent shows preempts it, and it returns when that ends.
const String seedDocumentId = 'seed';

/// The id of the seed's status block: time, links, capture, and agents.
const String seedStatusElementId = 'seed-status';

/// Reserved element-id prefix for the seed's own chrome. A glance widget may
/// not use it, so a widget can never collide with the seed.
const String seedElementPrefix = 'seed-';

/// Everything the seed shows. Counts and flags only; no content.
final class SeedSnapshot {
  const SeedSnapshot({
    required this.now,
    required this.glassesConnected,
    required this.ringConnected,
    required this.phoneReady,
    required this.capturing,
    required this.agentsConnected,
    required this.decisionsQueued,
    this.glassesBatteryLevel,
    this.wakePhrase,
    this.offTheRecord = false,
    this.micsPaused = false,
  });

  /// Local wall-clock time; only hours and minutes are shown.
  final DateTime now;
  final bool glassesConnected;
  final bool ringConnected;

  /// The phone's own link: whether its Bluetooth radio is usable.
  final bool phoneReady;

  /// Whether the microphones are streaming audio into the app.
  final bool capturing;

  /// The wearer paused sharing speech with agents.
  final bool offTheRecord;
  final bool micsPaused;
  final int agentsConnected;
  final int decisionsQueued;
  final int? glassesBatteryLevel;

  /// The voice wake phrase, when the app has one configured.
  final String? wakePhrase;
}

/// What the home screen shows under the chrome: the selected widget.
final class SeedWidgetView {
  const SeedWidgetView({
    required this.document,
    required this.position,
    required this.total,
  });

  /// The widget's own document (its blocks are placed inline).
  final HudDocument document;

  /// 1-based position of this widget among all widgets.
  final int position;
  final int total;
}

/// `HH:mm` local time, always five characters so a tick never changes the
/// element's width.
String seedTimeText(DateTime now) {
  final hour = now.hour.toString().padLeft(2, '0');
  final minute = now.minute.toString().padLeft(2, '0');
  return '$hour:$minute';
}

/// Generic reach hint used when no agent is connected to name.
const String seedGenericReachHint = 'Say the wake word';

/// Builds the seed document. [nonce] must differ per submission so the
/// arbiter's replay dedupe never drops a legitimate refresh.
HudDocument seedDocument({
  required SeedSnapshot snapshot,
  SeedWidgetView? widget,
  required String nonce,
}) {
  final battery = snapshot.glassesConnected
      ? switch (snapshot.glassesBatteryLevel) {
          final int level => ' $level%',
          null => '',
        }
      : '';
  final links =
      'Glasses ${snapshot.glassesConnected ? 'on' : 'off'}$battery · '
      'Ring ${snapshot.ringConnected ? 'on' : 'off'} · '
      'Phone ${snapshot.phoneReady ? 'on' : 'off'}';
  final wake = snapshot.wakePhrase;
  final reach = wake == null || wake.trim().isEmpty
      ? seedGenericReachHint
      : 'Say "$wake"';
  final agents =
      '${snapshot.agentsConnected} connected · '
      '${snapshot.decisionsQueued} queued';
  return HudDocument(
    documentId: seedDocumentId,
    priority: HudPriority.p3Ambient,
    nonce: nonce,
    blocks: <HudBlock>[
      // One block, three lines: the compiler spaces blocks apart, and one
      // block keeps the whole chrome to three rows and one in-place update.
      HudTextBlock(
        elementId: HudElementId.parse(seedStatusElementId),
        text:
            '${seedTimeText(snapshot.now)}\n'
            '$links\n'
            '${snapshot.micsPaused
                ? 'Mics paused'
                : !snapshot.capturing
                ? 'Mics off'
                : snapshot.offTheRecord
                ? 'Mics private'
                : 'Mics streaming'} · $agents',
        style: HudTextStyle.title,
      ),
      if (widget != null) ...widget.document.blocks,
      // The footer row carries the reach hint, and the widget position when
      // there is more than one widget. It is provenance-style text, so it
      // costs no body row.
      HudFooterBlock(
        elementId: HudElementId.parse('${seedElementPrefix}footer'),
        source: reach,
        freshness: widget != null && widget.total > 1
            ? '${widget.position} of ${widget.total} · swipe'
            : null,
      ),
    ],
  );
}
