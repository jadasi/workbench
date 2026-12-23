/// The G2 HUD reference gallery in direction B (owner-approved 2026-12-18),
/// as hardware-shaped [GlassScene]s.
///
/// Every screen follows one grid (G2_HUD_DESIGN_SYSTEM.md §2.2):
///
/// ```
///   y  16 ┌ header ── mark(img) · title(text) ············ status(img) ┐
///   y  48 ├ body ─────────────────────────────────────────────────────┤
///   y 240 ├ footer ── gesture hints, or source and freshness (img) ─────┤
///   y 272 └ 16 px safe margin ────────────────────────────────────────┘
/// ```
///
/// Channel rule (adopted): words are firmware text (one font, measured at
/// L8), marks are raster (Inter labels/values/hero, Phosphor duotone icons,
/// gesture glyphs, rails, figures), emphasis is borders. Focus is the cursor
/// alone, so moving it re-sends one small image and never rebuilds.
///
/// All content is generic demonstration data: no names, accounts,
/// locations, device identities, or transcripts.
///
/// Pure Dart, no Flutter imports.
library;

import '../hud_tokens.dart';
import 'glass_scene.dart';
import 'hud_canvas.dart';
import 'hud_marks.dart';
import 'hud_type.dart';

// --- Ladder shorthands (tokens only) -----------------------------------------

const int _focus = HudTokens.intensityFocus;
const int _primary = HudTokens.intensityPrimary;
const int _secondary = HudTokens.intensitySecondary;
const int _rule = HudTokens.intensityRule;
const int _ghost = HudTokens.intensityGhost;
const int _off = HudTokens.intensityOff;
const int _dot = HudTokens.textureDotMinPx;

// --- Grid ----------------------------------------------------------------------

const int _m = HudTokens.safeMarginMax; // 16
const int _u = HudTokens.baseUnit; // 8
const int _w = HudTokens.canvasWidth; // 576
const int _contentW = _w - 2 * _m; // 544
const int _headerY = _m; // 16
const int _headerH = HudTokens.headerRowHeight; // 32
const int _bodyY = _headerY + _headerH; // 48
const int _footerY = HudTokens.canvasHeight - _m - HudTokens.footerRowHeight;
const int _row = HudTokens.firmwareTextLinePx; // 32
const int _half = HudTokens.bodySplitHalf; // 288

// --- Raster primitives ------------------------------------------------------------

int _labelWidth(String text) =>
    measureType(HudFace.label, text, tracking: 1.2, caps: true);

/// An anti-aliased filled disc (cursor dots, state dots, page dots).
void _disc(HudCanvas c, double cx, double cy, double r, int level) =>
    hudDisc(c, cx, cy, r, level);

/// An anti-aliased ring of [thickness] at radius [r] (outer edge).
void _ring(
  HudCanvas c,
  double cx,
  double cy,
  double r,
  double thickness,
  int level,
) {
  for (var y = (cy - r - 1).floor(); y <= (cy + r + 1).ceil(); y++) {
    for (var x = (cx - r - 1).floor(); x <= (cx + r + 1).ceil(); x++) {
      final dx = x + 0.5 - cx;
      final dy = y + 0.5 - cy;
      var d = dx * dx + dy * dy;
      // Newton square root, as hudDisc does (no dart:math in this file).
      var root = d <= 0 ? 0.0 : d;
      for (var i = 0; d > 0 && i < 12; i++) {
        root = 0.5 * (root + d / root);
      }
      d = root;
      final outer = (r + 0.5 - d).clamp(0.0, 1.0);
      final inner = (d - (r - thickness) + 0.5).clamp(0.0, 1.0);
      final v = (outer * inner * level).round();
      if (v > 0 &&
          x >= 0 &&
          y >= 0 &&
          x < c.width &&
          y < c.height &&
          v > c.levelAt(x, y)) {
        c.setPixel(x, y, v);
      }
    }
  }
}

/// A progress rail: 2 px track at `rule`, the done part at `primary`, and
/// 2 px ghost ticks every tenth below it.
void _rail(HudCanvas c, int x, int y, int width, double fraction) {
  c.hLine(x, y, width, _rule, thickness: 2);
  c.hLine(x, y, (width * fraction).round(), _primary, thickness: 2);
  for (var i = 0; i <= 10; i++) {
    c.fillRect(x + (i * (width - _dot)) ~/ 10, y + 6, _dot, _dot, _ghost);
  }
}

/// Sparkline: 2 px data line with an end marker and a dotted ghost baseline.
void _spark(
  HudCanvas c,
  List<double> series,
  PixelRect r, {
  int level = _primary,
  bool baseline = true,
  int dash = 0,
}) =>
    hudSpark(c, series, r, level: level, baseline: baseline, dash: dash);

// --- Chrome ---------------------------------------------------------------------

/// A status-strip item: an icon, a short line legend, and/or a label.
final class _Status {
  const _Status({
    this.icon,
    this.label,
    this.value = false,
    this.level = _secondary,
    this.legendDash = -1,
    this.template,
  });

  final String? icon;
  final String? label;

  /// When set, [width] measures this instead of [label], so a live value
  /// (a ticking countdown, a moving position readout) keeps one width and
  /// the page keeps its container shape.
  final String? template;

  /// Draw [label] in the 15 px status face (countdowns) instead of caps.
  final bool value;
  final int level;

  /// >= 0 draws a 14 px line legend before the label (0 = solid).
  final int legendDash;

  int get width {
    var w = 0;
    if (icon != null) {
      w += 20;
    }
    if (legendDash >= 0) {
      w += 14;
    }
    if (label != null) {
      if (w > 0) {
        w += 5;
      }
      final measured = template ?? label!;
      w += value ? measureType(HudFace.status, measured) : _labelWidth(measured);
    }
    return w;
  }
}

typedef _Chrome = ({List<SceneText> texts, List<SceneImage> images});

/// Header: mark icon (raster), title (firmware text), right-aligned status
/// strip (raster). Either raster piece may be omitted to free an image slot.
_Chrome _header(
  String title, {
  String? mark = 'sparkle',
  List<_Status> status = const [],
  String? statusFallback,
}) {
  final images = <SceneImage>[];
  const markW = 28;
  final titleX = mark == null ? _m : _m + markW + _u;
  var statusWidth = 0;
  if (status.isNotEmpty) {
    for (final item in status) {
      statusWidth += item.width;
    }
    statusWidth += (status.length - 1) * 10;
    statusWidth = statusWidth < 20 ? 20 : statusWidth;
  }
  if (mark != null) {
    images.add(
      SceneImage(
        id: 'hdr-mark',
        rect: const PixelRect(_m, _headerY, markW, _headerH),
        fallback: '',
        paint: (c, r) => c.icon(mark, r.x, r.y + 4, size: 24),
      ),
    );
  }
  if (status.isNotEmpty) {
    final x = _w - _m - statusWidth;
    images.add(
      SceneImage(
        id: 'hdr-status',
        rect: PixelRect(x, _headerY, statusWidth, _headerH),
        fallback: statusFallback ?? '',
        paint: (c, r) {
          var cursor = r.x;
          for (final item in status) {
            if (item.icon != null) {
              c.icon(item.icon!, cursor, r.y + 6);
              cursor += 20;
            }
            if (item.legendDash >= 0) {
              final y = r.y + 15;
              if (item.legendDash == 0) {
                c.hLine(cursor, y, 14, item.level, thickness: 2);
              } else {
                c.dashedHLine(
                  cursor,
                  y,
                  14,
                  item.level,
                  dash: item.legendDash,
                  gap: 2,
                  thickness: 2,
                );
              }
              cursor += 14;
            }
            if (item.label != null) {
              if (item.icon != null || item.legendDash >= 0) {
                cursor += 5;
              }
              cursor += item.value
                  ? c.type(
                      HudFace.status,
                      item.label!,
                      cursor,
                      r.y + 22,
                      item.level,
                    )
                  : c.label(item.label!, cursor, r.y + 21, level: item.level);
            }
            cursor += 10;
          }
        },
      ),
    );
  }
  final titleRight = status.isEmpty ? _w - _m : _w - _m - statusWidth - _u;
  return (
    texts: <SceneText>[
      SceneText(
        id: 'hdr-title',
        rect: PixelRect(titleX, _headerY, titleRight - titleX, _headerH),
        text: title,
      ),
    ],
    images: images,
  );
}

/// One footer hint: a gesture glyph and its action.
final class _Hint {
  const _Hint(this.gesture, this.action);

  final String gesture;
  final String action;
}

// Gesture model: G2_HUD_DESIGN_SYSTEM.md §6 v3.1 — tap = select, hold =
// focus, double-tap = back, swipe pages. Glyphs: dots and arrows (round 3).
const _tapSelect = _Hint('tap', 'select');
const _tapOpen = _Hint('tap', 'open');
const _tapChoose = _Hint('tap', 'choose');
const _tapAnswer = _Hint('tap', 'answer');
// Hold is reserved for a future menu (owner, 2026-12-20): focus moves by
// swipe, and two swipes arm a high-risk confirm.
const _swipeFocus = _Hint('swipe', 'focus');
const _swipeArm = _Hint('swipe', 'arm');
const _backHint = _Hint('double', 'back');
const _cancelHint = _Hint('double', 'cancel');
const _swipeMore = _Hint('swipe', 'more');
const _swipeWidgets = _Hint('swipe', 'widgets');

const int _hintIcon = 22;
const int _hintGap = 10;

/// Footer: gesture glyph + label pairs, then an optional pager, in one
/// 288 px raster strip. The text fallback spells the hints out. Throws when
/// the hints do not fit: the strip would clip them silently.
SceneImage _footer(List<_Hint> hints, {int page = 0, int pages = 1}) {
  var width = pages > 1 ? pages * 12 : -_hintGap;
  for (final hint in hints) {
    width += _hintIcon + _labelWidth(hint.action) + _hintGap;
  }
  if (width > _half) {
    throw StateError('Footer hints need $width px; the strip is $_half px.');
  }
  return SceneImage(
    id: 'ftr',
    rect: const PixelRect(_m, _footerY, _half, _headerH),
    fallback: hints.map((h) => h.action).join('  '),
    paint: (c, r) {
      var x = r.x;
      for (final hint in hints) {
        c.icon(
          'gesture-${hint.gesture}',
          x,
          r.y + 6,
          ink: _primary,
          body: _rule,
        );
        x += _hintIcon;
        x += c.label(hint.action, x, r.y + 21);
        x += _hintGap;
      }
      if (pages > 1) {
        for (var i = 0; i < pages; i++) {
          _disc(
            c,
            x + 3.0 + i * 12,
            r.y + 16.0,
            i == page ? 3.5 : 2,
            i == page ? _primary : _rule,
          );
        }
      }
    },
  );
}

/// Read-only footer: who produced this page and how fresh it is.
SceneImage _provenance(String source, String freshness) => SceneImage(
  id: 'ftr-source',
  rect: const PixelRect(_m, _footerY, _half, _headerH),
  fallback: '$source  $freshness',
  paint: (c, r) {
    c.icon('robot', r.x, r.y + 6, ink: _secondary, body: _ghost);
    var x = r.x + 26;
    x += c.label(source, x, r.y + 21);
    x += c.label('  ·  ', x, r.y + 21, level: _rule);
    c.label(freshness, x, r.y + 21, level: _rule + 2);
  },
);

/// Cursor column: a bright dot on the focused row (the page's one focus
/// element), small dim dots on the others.
SceneImage _cursor(
  int x,
  int y,
  int rows,
  int focused, {
  int pitch = _row,
  int rowHeight = _row,
  bool armed = false,
  int? dots,
  List<bool?>? checks,
}) {
  return SceneImage(
    id: 'cursor',
    rect: PixelRect(x, y, 20, (rows - 1) * pitch + rowHeight),
    fallback: '',
    focus: true,
    paint: (c, r) {
      for (var i = 0; i < (dots ?? rows); i++) {
        final cy = r.y + i * pitch + rowHeight / 2;
        final checked = checks != null && i < checks.length ? checks[i] : null;
        if (checked != null) {
          // Multi-select option (Phase D8): a checkbox in the cursor column.
          // The focused box is heavy and bright; a checked box is filled.
          // Toggling or moving focus repaints this one image only.
          final top = (cy - 6).round();
          final focusedRow = i == focused;
          final level = focusedRow ? _focus : _secondary;
          c.strokeRect(r.x + 3, top, 13, 13, level, thickness: focusedRow ? 2 : 1);
          if (checked) {
            c.fillRect(r.x + 6, top + 3, 7, 7, focusedRow ? _focus : _primary);
          }
          continue;
        }
        if (armed && i == focused) {
          // Armed high-risk answer: the hold glyph's dot in a heavy ring.
          _ring(c, r.x + 9.0, cy, 8.5, 2.2, _focus);
          _disc(c, r.x + 9.0, cy, 3, _focus);
          continue;
        }
        _disc(
          c,
          r.x + 8.0,
          cy,
          i == focused ? 5 : 2,
          i == focused ? _focus : _rule,
        );
      }
    },
  );
}

GlassScene _scene(
  String key,
  String summary, {
  required _Chrome header,
  List<SceneText> texts = const [],
  List<SceneImage> images = const [],
  SceneImage? footer,
  int footerHints = 0,
  bool interactive = false,
  String? cursorImageId,
}) => GlassScene(
  key: key,
  summary: summary,
  texts: [...header.texts, ...texts],
  images: [...header.images, ...images, ?footer],
  interactive: interactive,
  footerHints: footerHints,
  cursorImageId: cursorImageId,
);

// --- Gallery ----------------------------------------------------------------------

/// Gallery keys in review order: the 17 original keys, then the design
/// system §8 minimum set they did not cover.
const List<String> sceneGalleryKeys = <String>[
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
  'notify',
  'glance',
  'confirm_high_risk',
  'choice_paged',
  'agent_progress',
  'error_state',
  'empty_state',
  'home_seed',
  'hold_menu_global',
  'hold_menu_contextual',
  'hold_menu_sheet',
];

GlassScene sceneGalleryScene(String key) {
  final builder = _builders[key];
  if (builder == null) {
    throw ArgumentError.value(key, 'key', 'Unknown gallery scene.');
  }
  return builder();
}

final Map<String, GlassScene Function()> _builders = {
  'status_dashboard': _statusDashboard,
  'agent_choice': _agentChoice,
  'confirm_decision': _confirmDecision,
  'history_list': _historyList,
  'long_briefing': _longBriefing,
  'header_badge_footer': _headerBadgeFooter,
  'vitals_stack': _vitalsStack,
  'trend_line': _trendLine,
  'usage_bars': _usageBars,
  'card_vitals': _cardVitals,
  'row_pair': _rowPair,
  'tiles_overview': _tilesOverview,
  'nested_dashboard': _nestedDashboard,
  'status_mosaic': _statusMosaic,
  'list_with_footer': _listWithFooter,
  'emphasis_hierarchy': _emphasisHierarchy,
  'mixed_dashboard': _mixedDashboard,
  'notify': _notify,
  'glance': _glance,
  'confirm_high_risk': _confirmHighRisk,
  'choice_paged': _choicePaged,
  'agent_progress': _agentProgress,
  'error_state': _errorState,
  'empty_state': _emptyState,
  'home_seed': _homeSeed,
  'hold_menu_global': _holdMenuGlobal,
  'hold_menu_contextual': _holdMenuContextual,
  'hold_menu_sheet': _holdMenuSheet,
};

const List<_Status> _ambientStatus = <_Status>[
  _Status(icon: 'cell-signal-high'),
  _Status(icon: 'microphone'),
  _Status(icon: 'battery-high', label: '82%'),
];

GlassScene _statusDashboard() {
  return _scene(
    'status_dashboard',
    'Home glance: time, connection, and capture at a look. No footer; '
        'nothing here asks for input.',
    header: _header(
      'Work Bench',
      status: _ambientStatus,
      statusFallback: 'Link 3 of 4  82%',
    ),
    images: [
      SceneImage(
        id: 'hero-time',
        rect: const PixelRect(_m, _bodyY + _u, 248, 104),
        fallback: '09:41',
        paint: (c, r) {
          c.type(HudFace.hero, '9:41', r.x - 2, r.y + 64, _primary);
          c.label('Thu  Dec 18', r.x, r.y + 92);
        },
      ),
      SceneImage(
        id: 'rail-capture',
        rect: const PixelRect(_m, 288 - _m - 40, 256, 40),
        fallback: 'Capture 65%',
        paint: (c, r) {
          c.label('Capture', r.x, r.y + 12);
          const pct = '65%';
          c.label(pct, r.x + 248 - _labelWidth(pct), r.y + 12, level: _primary);
          _rail(c, r.x, r.y + 22, 248, 0.65);
        },
      ),
    ],
    texts: const [
      SceneText(
        id: 'txt-state',
        rect: PixelRect(312, _bodyY + _u, 248, 2 * _row),
        text: 'Connected\nListening',
      ),
      SceneText(
        id: 'txt-pending',
        rect: PixelRect(312, 288 - _m - 48, 248, 48),
        text: '3 waiting',
        borderWidth: 1,
        borderLevel: _secondary,
        borderRadius: 8,
        padding: 7,
      ),
    ],
  );
}

/// The seed (shell contract §1, Phase D0) in direction B: the design target
/// for the home screen. Time leads; link, capture, and agent counts sit
/// beside and under it as text labels; one widget fills the bottom band at
/// full width, and the footer says how to move between widgets. The
/// shipped seed is the firmware-text equivalent (`seed.dart`); this scene is
/// what a raster seed would draw. Synthetic values only.
GlassScene _homeSeed() {
  const bandY = _bodyY + _u + 104 + _u;
  return _scene(
    'home_seed',
    'The seed: time, link and capture as text labels, agent counts, and one '
        'home widget at full width. Swipe moves between widgets.',
    header: _header(
      'Work Bench',
      status: _ambientStatus,
      statusFallback: 'Link 3 of 4  82%',
    ),
    images: [
      SceneImage(
        id: 'hero-time',
        rect: const PixelRect(_m, _bodyY + _u, 248, 104),
        fallback: '09:41  2 connected  0 queued',
        paint: (c, r) {
          c.type(HudFace.hero, '9:41', r.x - 2, r.y + 64, _primary);
          c.label('2 connected · 0 queued', r.x, r.y + 92);
        },
      ),
    ],
    texts: const [
      SceneText(
        id: 'txt-links',
        rect: PixelRect(312, _bodyY + _u, 248, 3 * _row),
        text: 'Glasses on 86%\nRing on · Phone on\nMics streaming',
      ),
      SceneText(
        id: 'txt-widget',
        rect: PixelRect(_m, bandY, _contentW, 2 * _row),
        text: 'Build\npassing, 41 tests',
        eventCapture: true,
      ),
    ],
    footer: _footer(const [_tapOpen, _swipeWidgets]),
    footerHints: 2,
    interactive: true,
  );
}

/// The live seed (shell contract §1, Phase D0): the `home_seed` composition
/// drawn from live values, so the glasses show the direction-B home screen.
///
/// Container shape is stable for every input, so each change is an in-place
/// update of as few containers as possible:
///
/// - the minute tick or a count change repaints only `hero-time`;
/// - a link change rewrites only the `txt-links` text;
/// - a widget swipe rewrites only the `txt-widget` text and repaints the
///   footer pager;
/// - a battery or glasses-link change repaints only the header status.
///
/// Containers: 3 images (header status, hero, footer), 5 texts (title,
/// links, widget, reach hint) plus the driver's event capture. [time] is
/// `HH:mm`, always five characters. [widgetLines] holds at most two lines of
/// the current home widget (the text of its elements; figures contribute
/// their text fallback). Only [widgetTotal] above one shows a pager and the
/// swipe hint. Values only; no content beyond what the caller passes.
/// Width of the home screen's left column, and the widget panel's origin.
const int homeSeedColumnWidth = 184;
const int homePanelX = 216;
const int homePanelY = 16;

GlassScene homeSeedScene({
  required String time,
  required bool glassesConnected,
  int? glassesBattery,
  required bool ringConnected,
  required bool phoneReady,
  required bool capturing,
  required int agentsConnected,
  required int decisionsQueued,
  bool offTheRecord = false,
  bool micsPaused = false,
  String? reachHint,
  int widgetPosition = 1,
  int widgetTotal = 1,
  String Function(String line, int width)? fit,
}) {
  String line(String text) => fit?.call(text, homeSeedColumnWidth) ?? text;
  final glassesText =
      'Glasses ${glassesConnected ? 'on' : 'off'}'
      '${glassesConnected && glassesBattery != null ? ' $glassesBattery%' : ''}';
  final pages = widgetTotal.clamp(1, 8);
  final agents = agentsConnected == 0
      ? 'No agent'
      : '$agentsConnected ${agentsConnected == 1 ? 'agent' : 'agents'}';
  return _scene(
    'home_seed_live',
    'The live seed: time and link state in the left third, the current home '
        'widget in the right two thirds.',
    header: const (texts: <SceneText>[], images: <SceneImage>[]),
    images: [
      SceneImage(
        id: 'hero-time',
        rect: const PixelRect(_m, _m, homeSeedColumnWidth, 80),
        fallback: time,
        paint: (c, r) => c.type(HudFace.hero, time, r.x - 2, r.y + 64, _primary),
      ),
    ],
    texts: [
      SceneText(
        id: 'txt-links',
        rect: const PixelRect(_m, 112, homeSeedColumnWidth, 4 * _row),
        eventCapture: true,
        text: [
          line(glassesText),
          line(
            phoneReady
                ? 'Ring ${ringConnected ? 'on' : 'off'}'
                : 'Phone radio off',
          ),
          line(
            micsPaused
                ? 'Mics paused'
                : !capturing
                ? 'Mics off'
                : offTheRecord
                ? 'Off the record'
                : 'Mics on',
          ),
          line(
            decisionsQueued == 0
                ? agents
                : '$agents · $decisionsQueued ask',
          ),
        ].join('\n'),
      ),
      SceneText(
        id: 'txt-reach',
        rect: const PixelRect(312, _footerY, 248, _headerH),
        text: reachHint == null || reachHint.isEmpty ? ' ' : reachHint,
      ),
    ],
    footer: _footer(
      widgetTotal > 1 ? const [_tapOpen, _swipeWidgets] : const [_tapOpen],
      page: (widgetPosition - 1).clamp(0, pages - 1),
      pages: pages,
    ),
    footerHints: 2,
    interactive: true,
  );
}

/// The one decision frame (§5.3, §6): every decision renders identically.
///
/// - Header: `<agent> asks` as text, no mark; the status strip carries the
///   risk tag (high only) and the countdown.
/// - Subject band: an optional raster subject (action icon or stakes) and
///   the prompt as text.
/// - Answers: stacked rows with a quiet `rule` border; the dot cursor is the
///   only focus and starts on the safe answer.
/// - Footer: hold focus/arm, tap answer, double-tap back/cancel.
GlassScene _decision(
  String key,
  String summary, {
  required String agent,
  required String deadline,
  required String prompt,
  required List<String> answers,
  required int focused,
  bool highRisk = false,
  int bandHeight = 2 * _row,
  SceneImage Function(PixelRect band)? subject,
  int subjectWidth = 0,
}) {
  const answerH = 34;
  const answerGap = 6;
  const bandY = _bodyY + _u;
  final answersY = bandY + bandHeight + _u;
  final promptX = _m + (subject == null ? 0 : subjectWidth + _u * 2);
  return _scene(
    key,
    summary,
    header: _header(
      '$agent asks',
      mark: null,
      status: <_Status>[
        if (highRisk)
          const _Status(
            icon: 'lock-simple',
            label: 'High risk',
            level: _primary,
          ),
        _Status(icon: 'timer', label: deadline, value: true, level: _primary),
      ],
      statusFallback: '${highRisk ? 'High risk  ' : ''}$deadline',
    ),
    texts: [
      SceneText(
        id: '$key-prompt',
        rect: PixelRect(promptX, bandY, _w - _m - promptX, bandHeight),
        text: prompt,
        eventCapture: true,
      ),
      for (var i = 0; i < answers.length; i++)
        SceneText(
          id: 'answer-$i',
          rect: PixelRect(
            _m + 28,
            answersY + i * (answerH + answerGap),
            300,
            answerH,
          ),
          text: answers[i],
          borderWidth: 1,
          borderLevel: _rule,
          borderRadius: 8,
          padding: 4,
        ),
    ],
    images: [
      if (subject != null)
        subject(PixelRect(_m, bandY, subjectWidth, bandHeight)),
      _cursor(
        _m,
        answersY,
        answers.length,
        focused,
        pitch: answerH + answerGap,
        rowHeight: answerH,
      ),
    ],
    footer: _footer(
      highRisk
          ? const [_swipeArm, _tapAnswer, _cancelHint]
          : const [_swipeFocus, _tapChoose, _backHint],
    ),
    footerHints: 3,
    interactive: true,
    cursorImageId: 'cursor',
  );
}

GlassScene _agentChoice() => _decision(
  'agent_choice',
  'An agent asks a question with 2–4 answers. Agent, deadline, and '
      'focus are always visible; a timeout answers nothing.',
  agent: 'Hermes',
  deadline: '0:42',
  prompt: 'Send the corrected transcript to the agent?',
  answers: const ['Send it', 'Keep local'],
  focused: 1,
);

GlassScene _confirmDecision() => _decision(
  'confirm_decision',
  'Low or medium risk confirm: the same frame, with the action as the '
      'subject. Focus starts on Cancel.',
  agent: 'Hermes',
  deadline: '0:30',
  prompt: 'Delete the last saved memo?\nIt cannot be restored.',
  answers: const ['Delete', 'Cancel'],
  focused: 1,
  subjectWidth: 36,
  subject: (band) => SceneImage(
    id: 'subject',
    rect: PixelRect(band.x, band.y, 36, 40),
    fallback: '',
    paint: (c, r) => c.icon('trash', r.x, r.y + 2, size: 32),
  ),
);

GlassScene _confirmHighRisk() => _decision(
  'confirm_high_risk',
  'High-risk confirm: hold arms the focused answer, then tap answers, so '
      'a stray tap never pays. The stakes are the largest thing on screen.',
  agent: 'Hermes',
  deadline: '0:55',
  prompt: 'Pay vendor\nending 4412',
  answers: const ['Pay vendor', 'Cancel'],
  focused: 1,
  highRisk: true,
  bandHeight: 80,
  subjectWidth: 272,
  subject: (band) => SceneImage(
    id: 'subject',
    rect: PixelRect(band.x, band.y, 272, band.height),
    fallback: 'Amount 240.00',
    paint: (c, r) {
      c.label('Amount', r.x, r.y + 10);
      c.type(HudFace.hero, '240.00', r.x - 2, r.y + 74, _primary);
    },
  ),
);

GlassScene _choicePaged() {
  const listY = _bodyY + _row + _u;
  return _scene(
    'choice_paged',
    'A choice with 5–8 answers: the decision frame with a list window. Swipe '
        'pages; the position readout replaces paging dots.',
    header: _header(
      'Codex asks',
      mark: null,
      status: const [
        _Status(label: '2 of 6'),
        _Status(icon: 'timer', label: '1:30', value: true, level: _primary),
      ],
      statusFallback: '2 of 6  90s',
    ),
    texts: const [
      SceneText(
        id: 'paged-prompt',
        rect: PixelRect(_m, _bodyY, _contentW, _row),
        text: 'Which branch should I rebase onto?',
      ),
      SceneText(
        id: 'paged-options',
        rect: PixelRect(_m + 28, listY, _contentW - 28, 4 * _row),
        text: 'main\nrelease/4\nrelease/3\nhotfix/login',
        eventCapture: true,
      ),
    ],
    images: [_cursor(_m, listY, 4, 1)],
    footer: _footer(const [_swipeFocus, _tapChoose, _backHint]),
    footerHints: 3,
    interactive: true,
    cursorImageId: 'cursor',
  );
}

/// The live decision frame (design system §6, gallery direction B) built
/// from real decision data, so the glasses paint the same screen the
/// `agent_choice`, `confirm_high_risk`, and `choice_paged` goldens pin.
///
/// - Inline: up to the answers that fit as bordered rows under the prompt
///   (the `_decision` geometry); otherwise the `choice_paged` list window of
///   four borderless rows with an `n of m` readout.
/// - High risk: lock tag in the header, the stakes value as the subject
///   hero, the arm/answer/cancel footer, and [armed] draws the focused
///   cursor dot inside a heavy ring.
/// - Multi-select (Phase D8): [checked] aligns with [answers] (null for a row
///   with no checkbox, such as the final `Done` row). Each checkbox is drawn
///   in the cursor column, so a toggle and a focus move both repaint only
///   that one image; the footer reads `tap select` for toggle and submit.
/// - Live values keep one width ([deadline], the `n of m` readout), so a
///   ticking countdown or a focus move never changes the container shape:
///   a focus move repaints only the cursor column, a tick only the status.
GlassScene decisionFrameScene({
  required String agent,
  required String prompt,
  required List<String> answers,
  required int focused,
  String? deadline,
  bool highRisk = false,
  bool armed = false,
  String? stakes,
  List<bool?>? checked,
}) {
  if (answers.isEmpty) {
    throw ArgumentError.value(answers, 'answers', 'needs at least one answer');
  }
  final focus = focused.clamp(0, answers.length - 1);
  final title = '${agent.trim().isEmpty ? 'Agent' : agent.trim()} asks';
  String widest(String value) => value.replaceAll(RegExp(r'[0-9]'), '0');

  // Subject hero: the stakes value as the largest thing on screen.
  String? stakesLabel;
  String? stakesValue;
  final stakesText = stakes?.trim();
  if (highRisk && stakesText != null && stakesText.isNotEmpty) {
    final split = stakesText.lastIndexOf(' ');
    final last = split < 0 ? stakesText : stakesText.substring(split + 1);
    if (RegExp(r'[0-9]').hasMatch(last) &&
        measureType(HudFace.hero, last) <= 272) {
      stakesValue = last;
      stakesLabel = split < 0 ? null : stakesText.substring(0, split);
    } else {
      stakesLabel = stakesText;
    }
  }
  final hasSubject = stakesValue != null || stakesLabel != null;

  // Inline when every answer fits as a bordered row above the footer.
  const answerH = 34;
  const answerGap = 6;
  const bandY = _bodyY + _u;
  final promptX = hasSubject ? _m + 272 + _u * 2 : _m;
  final promptW = _w - _m - promptX;
  var promptLines = 0;
  for (final line in prompt.split('\n')) {
    final w = measureType(HudFace.body, line);
    promptLines += w <= promptW ? 1 : (w + promptW - 1) ~/ promptW;
  }
  promptLines = promptLines.clamp(1, 2);
  final bandHeight = hasSubject ? 80 : promptLines * _row;
  final answersY = bandY + bandHeight + _u;
  final inline =
      answersY + answers.length * (answerH + answerGap) - answerGap <=
      _footerY - _u;

  final paged = !inline && answers.length > 4;
  final windowStart = inline ? 0 : (focus ~/ 4) * 4;
  final windowRows = inline
      ? answers.length
      : (answers.length < 4 ? answers.length : 4);
  final status = <_Status>[
    if (highRisk)
      const _Status(icon: 'lock-simple', label: 'High risk', level: _primary),
    if (paged)
      _Status(
        label: '${focus + 1} of ${answers.length}',
        template: widest('${answers.length} of ${answers.length}'),
      ),
    if (deadline != null)
      _Status(
        icon: 'timer',
        label: deadline,
        value: true,
        level: _primary,
        template: widest(deadline),
      ),
  ];
  final header = _header(
    title,
    mark: null,
    status: status,
    statusFallback: <String>[
      if (highRisk) 'High risk',
      if (paged) '${focus + 1} of ${answers.length}',
      ?deadline,
    ].join('  '),
  );
  final footer = _footer(
    highRisk
        ? const [_swipeArm, _tapAnswer, _cancelHint]
        : checked != null
        ? const [_swipeFocus, _tapSelect, _backHint]
        : paged
        ? const [_swipeFocus, _tapChoose, _backHint]
        : const [_swipeFocus, _tapChoose, _backHint],
  );

  if (inline) {
    return _scene(
      'decision_frame',
      'Live decision frame (inline answers).',
      header: header,
      texts: [
        SceneText(
          id: 'decision-prompt',
          rect: PixelRect(promptX, bandY, promptW, bandHeight),
          text: prompt,
          eventCapture: true,
        ),
        for (var i = 0; i < answers.length; i++)
          SceneText(
            id: 'answer-$i',
            rect: PixelRect(
              _m + 28,
              answersY + i * (answerH + answerGap),
              300,
              answerH,
            ),
            text: answers[i],
            borderWidth: 1,
            borderLevel: _rule,
            borderRadius: 8,
            padding: 4,
          ),
      ],
      images: [
        if (hasSubject)
          SceneImage(
            id: 'subject',
            rect: PixelRect(_m, bandY, 272, bandHeight),
            fallback: stakesText ?? '',
            paint: (c, r) {
              if (stakesValue == null) {
                c.type(HudFace.value, stakesLabel!, r.x, r.y + 40, _primary);
                return;
              }
              if (stakesLabel != null) {
                c.label(stakesLabel, r.x, r.y + 10);
              }
              c.type(HudFace.hero, stakesValue, r.x - 2, r.y + 74, _primary);
            },
          ),
        _cursor(
          _m,
          answersY,
          answers.length,
          focus,
          pitch: answerH + answerGap,
          rowHeight: answerH,
          armed: armed,
          checks: checked,
        ),
      ],
      footer: footer,
      footerHints: 3,
      interactive: true,
      cursorImageId: 'cursor',
    );
  }

  const listY = _bodyY + _row + _u;
  final visible = answers.sublist(
    windowStart,
    (windowStart + 4).clamp(0, answers.length),
  );
  return _scene(
    'decision_frame',
    'Live decision frame (list window).',
    header: header,
    texts: [
      SceneText(
        id: 'decision-prompt',
        rect: const PixelRect(_m, _bodyY, _contentW, _row),
        text: prompt.split('\n').first,
      ),
      SceneText(
        id: 'decision-options',
        rect: PixelRect(_m + 28, listY, _contentW - 28, windowRows * _row),
        text: visible.join('\n'),
        eventCapture: true,
      ),
    ],
    images: [
      // Fixed height (the shape), dots only for the rows on this window.
      _cursor(
        _m,
        listY,
        windowRows,
        focus - windowStart,
        armed: armed,
        dots: visible.length,
        checks: checked == null
            ? null
            : checked.sublist(
                windowStart,
                (windowStart + 4).clamp(0, checked.length),
              ),
      ),
    ],
    footer: footer,
    footerHints: 3,
    interactive: true,
    cursorImageId: 'cursor',
  );
}

GlassScene _historyList() {
  const listY = _bodyY + _u;
  return _scene(
    'history_list',
    'A long list with the focused item mid-window. The position readout '
        'replaces a scrollbar.',
    header: _header(
      'History',
      mark: 'list-bullets',
      status: const [_Status(label: '3 of 6')],
      statusFallback: '3 of 6',
    ),
    texts: const [
      SceneText(
        id: 'list-history',
        rect: PixelRect(_m + 28, listY, _contentW - 28, 4 * _row),
        text:
            'Entry 2 of the demo list\nEntry 3 of the demo list\n'
            'Entry 4 of the demo list\nEntry 5 of the demo list',
        eventCapture: true,
      ),
    ],
    images: [_cursor(_m, listY, 4, 1)],
    footer: _footer(const [_swipeFocus, _tapOpen, _backHint]),
    footerHints: 3,
    interactive: true,
    cursorImageId: 'cursor',
  );
}

GlassScene _longBriefing() {
  return _scene(
    'long_briefing',
    'Paged reading. One idea per line; the pager and swipe hint say there '
        'is more.',
    header: _header(
      'Briefing',
      mark: 'chat-text',
      status: const [_Status(label: '1 of 3')],
      statusFallback: '1 of 3',
    ),
    texts: const [
      SceneText(
        id: 'briefing-text',
        rect: PixelRect(_m, _bodyY + _u, _contentW, 5 * _row + _u),
        text:
            'The build passed on every target.\n'
            'Two pull requests wait for review.\n'
            'The release branch freezes on Friday.\n'
            'Shared runner storage is at 64%.\n'
            'No incidents since Monday.',
        eventCapture: true,
      ),
    ],
    footer: _footer(const [_swipeMore, _backHint], page: 0, pages: 3),
    footerHints: 2,
    interactive: true,
  );
}

GlassScene _headerBadgeFooter() {
  return _scene(
    'header_badge_footer',
    'The full chrome: agent mark, title, badge, and the canonical '
        'four-gesture footer.',
    header: _header(
      'Work Bench',
      status: const [_Status(icon: 'tray', label: '3', level: _primary)],
      statusFallback: '3 waiting',
    ),
    texts: const [
      SceneText(
        id: 'txt-note',
        rect: PixelRect(_m, _bodyY + _u, _contentW, 2 * _row),
        text: 'Three corrections are waiting for review.',
        eventCapture: true,
      ),
    ],
    footer: _footer(const [_tapSelect, _swipeFocus, _backHint]),
    footerHints: 3,
    interactive: true,
  );
}

GlassScene _vitalsStack() {
  return _scene(
    'vitals_stack',
    'Stacked stats: label, value, delta. Values are raster: they lead the '
        'words (L11 over L8) and carry units and signs.',
    header: _header('Vitals', mark: 'heartbeat'),
    images: [
      SceneImage(
        id: 'stats',
        rect: const PixelRect(_m, _bodyY + _u, 272, 144),
        fallback: 'CPU 42%  Memory 6.2 GB',
        paint: (c, r) {
          c.label('CPU', r.x, r.y + 12);
          var x = c.type(HudFace.value, '42%', r.x, r.y + 42, _primary);
          c.icon('trend-up', r.x + x + 12, r.y + 24);
          c.label('+3', r.x + x + 36, r.y + 40);
          c.hLine(r.x, r.y + 62, 256, _rule);
          c.label('Memory', r.x, r.y + 88);
          x = c.type(HudFace.value, '6.2', r.x, r.y + 118, _primary);
          c.label('GB', r.x + x + 6, r.y + 117);
          c.label('of 16', r.x + 140, r.y + 117, level: _rule + 2);
        },
      ),
      SceneImage(
        id: 'spark-temp',
        rect: const PixelRect(_m + _half, _bodyY + _u, 256, 144),
        fallback: 'Temp 34 to 37 C',
        paint: (c, r) {
          c.label('Temp', r.x, r.y + 12);
          c.type(HudFace.value, '36°C', r.x, r.y + 42, _primary);
          _spark(c, const [
            34,
            35,
            36,
            35.5,
            36,
            37,
            36.5,
            36,
          ], PixelRect(r.x, r.y + 60, 240, 56));
          c.label('8 h', r.x, r.y + 138, level: _rule + 2);
          c.label(
            'Now',
            r.x + 240 - _labelWidth('Now'),
            r.y + 138,
            level: _rule + 2,
          );
        },
      ),
      _provenance('Host monitor', 'live'),
    ],
  );
}

GlassScene _trendLine() {
  const chart = PixelRect(_m, _bodyY + _u, _contentW, 144);
  const cpu = <double>[20, 35, 30, 45, 60, 55, 40, 42];
  const mem = <double>[50, 52, 55, 58, 60, 62, 61, 62];
  void paintChart(HudCanvas c, PixelRect _) {
    final plot = PixelRect(chart.x + 32, chart.y + 8, chart.width - 40, 108);
    for (final v in const [0, 25, 50, 75, 100]) {
      final y = plot.bottom - 1 - (v * (plot.height - 1)) ~/ 100;
      if (v % 50 == 0) {
        c.label('$v', chart.x, y + 4);
      }
      if (v == 0) {
        c.hLine(plot.x, y, plot.width, _rule);
      } else {
        c.dashedHLine(
          plot.x,
          y,
          plot.width,
          _ghost,
          dash: _dot,
          gap: 6,
          thickness: _dot,
        );
      }
    }
    // Two series separated by intensity and dash, never colour.
    _spark(
      c,
      mem,
      PixelRect(
        plot.x,
        plot.y + (plot.height * 38) ~/ 100,
        plot.width,
        (plot.height * 12) ~/ 100 + 6,
      ),
      level: _secondary,
      baseline: false,
      dash: 6,
    );
    _spark(
      c,
      cpu,
      PixelRect(
        plot.x,
        plot.y + (plot.height * 40) ~/ 100,
        plot.width,
        (plot.height * 40) ~/ 100,
      ),
      baseline: false,
    );
    c.label('-40 min', plot.x, plot.bottom + 18);
    c.label('Now', plot.right - _labelWidth('Now'), plot.bottom + 18);
  }

  return _scene(
    'trend_line',
    'Two series over time: solid primary vs dashed secondary over a ghost '
        'grid, one chart stitched across two image containers.',
    header: _header(
      'Load',
      mark: null,
      status: const [
        _Status(legendDash: 0, label: 'CPU 42', level: _primary),
        _Status(legendDash: 4, label: 'Mem 62'),
      ],
      statusFallback: 'CPU 42  Memory 62',
    ),
    images: [
      SceneImage(
        id: 'chart-left',
        rect: PixelRect(chart.x, chart.y, 272, chart.height),
        fallback: 'CPU 20 to 60  Memory 50 to 62',
        paint: paintChart,
      ),
      SceneImage(
        id: 'chart-right',
        rect: PixelRect(chart.x + 272, chart.y, 272, chart.height),
        fallback: '',
        paint: paintChart,
      ),
      _provenance('Host monitor', 'percent · last 40 min'),
    ],
  );
}

GlassScene _usageBars() {
  const rowsY = _bodyY + _u;
  const bars = <(String, int)>[
    ('Disk', 64),
    ('Media', 41),
    ('Cache', 28),
    ('Logs', 12),
    ('Other', 6),
  ];
  return _scene(
    'usage_bars',
    'Horizontal bars on the 32 px text row grid: labels stay firmware text, '
        'bars and values are raster.',
    header: _header(
      'Storage',
      mark: null,
      status: const [_Status(label: '104 / 128 GB')],
      statusFallback: '104 of 128 GB',
    ),
    texts: const [
      SceneText(
        id: 'bar-labels',
        rect: PixelRect(_m, rowsY, 112, 5 * _row),
        text: 'Disk\nMedia\nCache\nLogs\nOther',
      ),
    ],
    images: [
      for (final (id, first, count) in const [
        ('bars-a', 0, 3),
        ('bars-b', 3, 2),
      ])
        SceneImage(
          id: id,
          rect: PixelRect(_m + 128, rowsY + first * _row, _half, count * _row),
          fallback: first == 0 ? 'Disk 64%  Media 41%  Cache 28%' : '',
          paint: (c, r) {
            const track = 216;
            for (var i = 0; i < bars.length; i++) {
              final (_, value) = bars[i];
              final y = rowsY + i * _row + 13;
              c.dashedHLine(
                r.x,
                y + 2,
                track,
                _ghost,
                dash: _dot,
                gap: 4,
                thickness: _dot,
              );
              c.fillRect(
                r.x,
                y,
                (value * track) ~/ 100,
                6,
                i == 0 ? _primary : _secondary,
              );
              c.label(
                '$value%',
                r.x + track + 12,
                y + 7,
                level: i == 0 ? _primary : _secondary,
              );
            }
          },
        ),
      _provenance('Storage agent', '1 min ago'),
    ],
  );
}

GlassScene _cardVitals() {
  return _scene(
    'card_vitals',
    'Cards in both channels: a raster card (hero + spark) beside a bordered '
        'text card. Borders are the cheap intensity channel.',
    header: _header('Health', mark: 'heartbeat'),
    images: [
      SceneImage(
        id: 'card-hr',
        rect: const PixelRect(_m, _bodyY + _u, 264, 144),
        fallback: 'Heart rate 72 bpm',
        paint: (c, r) {
          c.strokeRect(r.x, r.y, r.width, r.height, _rule, radius: 8);
          c.label('Heart rate', r.x + 14, r.y + 22);
          final x = c.type(HudFace.hero, '72', r.x + 12, r.y + 88, _primary);
          c.label('bpm', r.x + 18 + x, r.y + 88);
          _spark(c, const [
            70,
            72,
            75,
            73,
            71,
            72,
            74,
            72,
          ], PixelRect(r.x + 150, r.y + 40, 98, 50));
          c.label('Resting  avg 71', r.x + 14, r.y + 126, level: _rule + 2);
        },
      ),
      _provenance('Health agent', '5 min ago'),
    ],
    texts: const [
      SceneText(
        id: 'card-sleep',
        rect: PixelRect(_m + 280, _bodyY + _u, 264, 144),
        text: 'Sleep 7h 20m\nReadiness: good\nBedtime 23:10',
        borderWidth: 1,
        borderLevel: _rule,
        borderRadius: 8,
        padding: 11,
      ),
    ],
  );
}

GlassScene _rowPair() {
  SceneImage glyph(String id, int x, String icon, int ink) => SceneImage(
    id: id,
    rect: PixelRect(x, _bodyY + _u, 24, 48),
    fallback: '',
    paint: (c, r) => c.icon(icon, r.x + 2, r.y + 14, ink: ink),
  );
  return _scene(
    'row_pair',
    'A half/half row. Each half is glyph + bordered text; the brighter '
        'border marks the half that matters now.',
    header: _header('Pipeline'),
    images: [
      glyph('glyph-left', _m, 'pause-circle', _secondary),
      glyph('glyph-right', _m + 280, 'check-circle', HudTokens.iconInkLevel),
      _provenance('Work Bench', 'live'),
    ],
    texts: const [
      SceneText(
        id: 'txt-left',
        rect: PixelRect(_m + 32, _bodyY + _u, 232, 48),
        text: 'Capture idle',
        borderWidth: 1,
        borderLevel: _rule,
        borderRadius: 8,
        padding: 7,
      ),
      SceneText(
        id: 'txt-right',
        rect: PixelRect(_m + 312, _bodyY + _u, 232, 48),
        text: 'Queue empty',
        borderWidth: 1,
        borderLevel: _secondary,
        borderRadius: 8,
        padding: 7,
      ),
    ],
  );
}

GlassScene _tilesOverview() {
  SceneImage tile(
    String id,
    int x,
    int y,
    String label,
    String value,
    String unit,
    List<double> trend, {
    bool focus = false,
  }) => SceneImage(
    id: id,
    rect: PixelRect(x, y, 264, 88),
    fallback: '$label $value $unit',
    focus: focus,
    paint: (c, r) {
      c.strokeRect(
        r.x,
        r.y,
        r.width,
        r.height,
        focus ? _focus : _rule,
        thickness: focus ? 2 : 1,
        radius: 8,
      );
      c.label(label, r.x + 14, r.y + 22);
      final w = c.type(
        HudFace.value,
        value,
        r.x + 13,
        r.y + 54,
        focus ? _focus : _primary,
      );
      if (unit.isNotEmpty) {
        c.label(unit, r.x + 19 + w, r.y + 53);
      }
      _spark(c, trend, PixelRect(r.x + 150, r.y + 16, 98, 40));
      c.label(
        focus ? 'Above target' : 'Nominal',
        r.x + 14,
        r.y + 76,
        level: focus ? _primary : _rule + 2,
      );
    },
  );
  return _scene(
    'tiles_overview',
    'The 2x2 dashboard: four raster tiles, one per image container. Refresh '
        'a tile, not the page; a rebuild re-sends all four.',
    header: _header('Overview', mark: null),
    images: [
      tile('tile-cpu', _m, _bodyY + _u, 'CPU', '42%', '', const [
        20,
        35,
        30,
        45,
        60,
        55,
        40,
        42,
      ], focus: true),
      tile('tile-mem', _m + 280, _bodyY + _u, 'Memory', '6.2', 'GB', const [
        5.1,
        5.4,
        5.6,
        5.9,
        6.0,
        6.2,
        6.1,
        6.2,
      ]),
      tile('tile-net', _m, _bodyY + _u + 96, 'Network', '120', 'KB/s', const [
        80,
        95,
        140,
        110,
        90,
        130,
        125,
        120,
      ]),
      tile('tile-up', _m + 280, _bodyY + _u + 96, 'Uptime', '9', 'days', const [
        1,
        2,
        3,
        4,
        5,
        6,
        7,
        9,
      ]),
    ],
  );
}

GlassScene _nestedDashboard() {
  return _scene(
    'nested_dashboard',
    'Stack > card > stack. A bordered text card cannot hold icons, so its '
        'label and glyphs sit outside the border.',
    header: _header('Status'),
    images: [
      SceneImage(
        id: 'card-label',
        rect: const PixelRect(_m, _bodyY + _u, _half, 24),
        fallback: '',
        paint: (c, r) => c.label('Link and power', r.x, r.y + 16),
      ),
      SceneImage(
        id: 'card-glyphs',
        rect: const PixelRect(_m, _bodyY + 40, 24, 2 * _row + 16),
        fallback: '',
        paint: (c, r) {
          c.icon('cell-signal-high', r.x + 2, r.y + 14);
          c.icon('battery-high', r.x + 2, r.y + 14 + _row);
        },
      ),
      _provenance('Work Bench', 'live'),
    ],
    texts: const [
      SceneText(
        id: 'card-status',
        rect: PixelRect(_m + 32, _bodyY + 40, _contentW - 32, 2 * _row + 16),
        text: 'Link stable\nBattery 82%',
        borderWidth: 1,
        borderLevel: _rule,
        borderRadius: 8,
        padding: 7,
      ),
    ],
  );
}

GlassScene _statusMosaic() {
  const states = <String>[
    'Idle',
    'Streaming',
    'Saved',
    'Retry pending',
    'Link lost',
  ];
  return _scene(
    'status_mosaic',
    'The five states: each is a glyph plus a brightness, and the label '
        'always says it in words. Only critical inverts.',
    header: _header('States'),
    images: [
      for (final (id, first, count) in const [
        ('state-glyphs-a', 0, 3),
        ('state-glyphs-b', 3, 2),
      ])
        SceneImage(
          id: id,
          rect: PixelRect(_m, _bodyY + _u + first * _row, 32, count * _row),
          fallback: '',
          focus: first > 0,
          paint: (c, r) {
            int rowY(int i) => _bodyY + _u + i * _row + 6;
            c.icon('circle', r.x + 4, rowY(0), ink: _secondary, body: _off);
            _disc(c, r.x + 14.0, rowY(1) + 10.0, 6, _primary);
            c.icon('check-circle', r.x + 4, rowY(2));
            c.icon('warning', r.x + 4, rowY(3));
            // Critical: a focus-level badge with the mark cut out.
            c.fillRect(r.x + 2, rowY(4) - 2, 24, 24, _focus);
            c.fillRect(r.x + 12, rowY(4) + 2, 4, 10, _off);
            c.fillRect(r.x + 12, rowY(4) + 14, 4, 4, _off);
          },
        ),
    ],
    texts: [
      SceneText(
        id: 'state-labels',
        rect: const PixelRect(_m + 40, _bodyY + _u, 360, 5 * _row),
        text: states.join('\n'),
      ),
    ],
  );
}

GlassScene _listWithFooter() {
  const listY = _bodyY + _u;
  const rowIcons = <(String, bool)>[
    ('check-circle', true),
    ('clock', false),
    ('check-circle', true),
    ('pencil-simple', true),
  ];
  return _scene(
    'list_with_footer',
    'A work queue: per-row status icons and the cursor share one raster '
        'column, so moving focus repaints one small image.',
    header: _header(
      'Queue',
      mark: 'tray',
      status: const [_Status(label: '1 of 6')],
      statusFallback: '1 of 6',
    ),
    images: [
      SceneImage(
        id: 'queue-column',
        rect: const PixelRect(_m, listY, 52, 4 * _row),
        fallback: '',
        focus: true,
        paint: (c, r) {
          for (var i = 0; i < rowIcons.length; i++) {
            final cy = r.y + i * _row + _row / 2;
            _disc(c, r.x + 8.0, cy, i == 0 ? 5 : 2, i == 0 ? _focus : _rule);
            final (icon, bright) = rowIcons[i];
            c.icon(
              icon,
              r.x + 26,
              r.y + i * _row + 6,
              ink: bright ? HudTokens.iconInkLevel : 8,
              body: HudTokens.iconBodyLevel,
            );
          }
        },
      ),
    ],
    texts: const [
      SceneText(
        id: 'list-queue',
        rect: PixelRect(_m + 60, listY, _contentW - 60, 4 * _row),
        text:
            'Correction ready\nExport pending\nSync complete\n'
            'Draft reply saved',
        eventCapture: true,
      ),
    ],
    footer: _footer(const [_swipeFocus, _tapOpen, _backHint]),
    footerHints: 3,
    interactive: true,
    cursorImageId: 'queue-column',
  );
}

GlassScene _emphasisHierarchy() {
  return _scene(
    'emphasis_hierarchy',
    'The specimen: the intensity ladder and the type scale side by side. '
        'Firmware text sits at L8, under raster values at L11.',
    header: _header('Hierarchy'),
    images: [
      SceneImage(
        id: 'type-scale',
        rect: const PixelRect(_m, _bodyY + _u, 264, 144),
        fallback: '',
        focus: true,
        paint: (c, r) {
          final w = c.type(HudFace.hero, '42', r.x - 2, r.y + 54, _focus);
          c.label('Hero 64', r.x + w + 12, r.y + 24, level: _primary);
          c.label('light · focus', r.x + w + 12, r.y + 40);
          final v = c.type(HudFace.value, 'Value', r.x, r.y + 92, _primary);
          c.label('24 · primary', r.x + v + 12, r.y + 90);
          c.label('Label 11 · secondary', r.x, r.y + 118);
          c.hLine(r.x, r.y + 132, 248, _rule);
        },
      ),
      SceneImage(
        id: 'ladder',
        rect: const PixelRect(_m + 280, _bodyY + _u, 264, 144),
        fallback: '',
        paint: (c, r) {
          const steps = <(String, int)>[
            ('Focus', _focus),
            ('Primary', _primary),
            ('Firmware text', HudTokens.firmwareTextLevel),
            ('Secondary', _secondary),
            ('Sun floor', HudTokens.intensityHighVisibilityFloor),
            ('Rule', _rule),
            ('Ghost', _ghost),
          ];
          for (var i = 0; i < steps.length; i++) {
            final (name, level) = steps[i];
            final y = r.y + 4 + i * 20;
            c.fillRect(r.x, y, 56, 12, level);
            c.label('L$level', r.x + 68, y + 10, level: _primary);
            c.label(name, r.x + 104, y + 10);
          }
        },
      ),
    ],
    texts: const [
      SceneText(
        id: 'txt-firmware',
        rect: PixelRect(_m, _bodyY + _u + 152, _contentW, 32),
        text: 'Firmware text: one size, one level (L8).',
      ),
    ],
  );
}

GlassScene _mixedDashboard() {
  const kvY = _bodyY + _u;
  return _scene(
    'mixed_dashboard',
    'Text-first dashboard: raster key column, firmware value column. '
        'Values tick through text updates; nothing here needs a repaint.',
    header: _header(
      'Session',
      mark: null,
      status: _ambientStatus,
      statusFallback: 'Link 3 of 4  82%',
    ),
    images: [
      SceneImage(
        id: 'kv-keys',
        rect: const PixelRect(_m, kvY, 112, 3 * _row),
        fallback: '',
        paint: (c, r) {
          for (final (i, k) in const ['Device', 'Segments', 'Sync'].indexed) {
            c.label(k, r.x, r.y + i * _row + 20);
          }
        },
      ),
      SceneImage(
        id: 'rail-sync',
        rect: const PixelRect(_m + 360, kvY + 2 * _row, 184, _row),
        fallback: 'Sync 40%',
        paint: (c, r) {
          _rail(c, r.x, r.y + 14, 140, 0.4);
          c.label('40%', r.x + 152, r.y + 19, level: _primary);
        },
      ),
    ],
    texts: const [
      SceneText(
        id: 'kv-values',
        rect: PixelRect(_m + 120, kvY, 232, 3 * _row),
        text: 'G2 demo\n17\nUploading…',
        eventCapture: true,
      ),
    ],
    footer: _footer(const [_backHint]),
    footerHints: 1,
    interactive: true,
  );
}

GlassScene _notify() {
  return GlassScene(
    key: 'notify',
    summary:
        'A notification: one bordered card at the top, the rest of the '
        'view left clear. No header or footer; it times out.',
    images: [
      SceneImage(
        id: 'notify-icon',
        rect: const PixelRect(_m, _m, 40, 80),
        fallback: '',
        paint: (c, r) => c.icon('envelope-simple', r.x + 2, r.y + 24, size: 32),
      ),
    ],
    texts: const [
      SceneText(
        id: 'notify-card',
        rect: PixelRect(_m + 48, _m, 432, 80),
        text: 'Build bot\nRelease candidate is ready.',
        borderWidth: 1,
        borderLevel: _secondary,
        borderRadius: 8,
        padding: 7,
      ),
    ],
  );
}

GlassScene _glance() {
  return GlassScene(
    key: 'glance',
    summary:
        'The quietest surface: time and the next thing, low in the view. '
        'Almost all of the display stays see-through.',
    images: [
      SceneImage(
        id: 'glance',
        rect: const PixelRect(_m, 288 - _m - 72, _half, 72),
        fallback: '09:41  Standup in 12 min',
        paint: (c, r) {
          final w = c.type(HudFace.value, '9:41', r.x, r.y + 28, _primary);
          c.icon(
            'calendar-blank',
            r.x + w + 16,
            r.y + 10,
            ink: _secondary,
            body: _ghost,
          );
          c.label('Standup', r.x + w + 42, r.y + 18, level: _primary);
          c.label('in 12 min', r.x + w + 42, r.y + 32);
          c.dashedHLine(
            r.x,
            r.y + 46,
            240,
            _rule,
            dash: _dot,
            gap: 4,
            thickness: _dot,
          );
          c.label('Next · Review at 11', r.x, r.y + 66);
        },
      ),
    ],
    texts: const [],
  );
}

GlassScene _agentProgress() {
  const stepsY = _bodyY + _u;
  return _scene(
    'agent_progress',
    'An agent task in flight: steps as glyphs (done, running, waiting), one '
        'rail, one sentence of status.',
    header: _header('Codex is working', mark: 'robot'),
    images: [
      SceneImage(
        id: 'step-glyphs',
        rect: const PixelRect(_m, stepsY, 24, 3 * _row),
        fallback: '',
        paint: (c, r) {
          c.icon('check-circle', r.x + 2, r.y + 6, ink: _secondary);
          _disc(c, r.x + 12.0, r.y + _row + 16.0, 6, _primary);
          c.icon('circle', r.x + 2, r.y + 2 * _row + 6, ink: _rule, body: _off);
        },
      ),
      SceneImage(
        id: 'rail-tests',
        rect: const PixelRect(_m + _half, stepsY + _row, 256, 48),
        fallback: 'Tests 128 of 340',
        paint: (c, r) {
          c.label('Tests', r.x, r.y + 12);
          c.label(
            '128/340',
            r.x + 248 - _labelWidth('128/340'),
            r.y + 12,
            level: _primary,
          );
          _rail(c, r.x, r.y + 22, 248, 128 / 340);
        },
      ),
    ],
    texts: const [
      SceneText(
        id: 'steps',
        rect: PixelRect(_m + 32, stepsY, 240, 3 * _row),
        text: 'Build\nRun tests\nPackage',
      ),
      SceneText(
        id: 'progress-note',
        rect: PixelRect(_m, stepsY + 3 * _row + _u, _contentW, _row),
        text: 'About 2 minutes left.',
        eventCapture: true,
      ),
    ],
    footer: _footer(const [_Hint('tap', 'details'), _Hint('double', 'stop')]),
    footerHints: 2,
    interactive: true,
  );
}

GlassScene _errorState() {
  return _scene(
    'error_state',
    'Degraded: what broke, what the system is doing about it, and the one '
        'thing the wearer can do. The badge is the only focus.',
    header: _header(
      'Work Bench',
      status: const [
        _Status(icon: 'cell-signal-none'),
        _Status(icon: 'battery-high', label: '82%'),
      ],
      statusFallback: 'No link  82%',
    ),
    images: [
      SceneImage(
        id: 'error-badge',
        rect: const PixelRect(_m, _bodyY + _u, 56, 56),
        fallback: 'Error',
        focus: true,
        paint: (c, r) {
          c.strokeRect(r.x, r.y, 56, 56, _focus, thickness: 2, radius: 8);
          c.icon(
            'warning',
            r.x + 12,
            r.y + 12,
            size: 32,
            ink: _focus,
            body: _rule,
          );
        },
      ),
    ],
    texts: const [
      SceneText(
        id: 'error-text',
        rect: PixelRect(_m + 72, _bodyY + _u, _contentW - 72, 3 * _row),
        text:
            'Link to the agent server lost.\nRetrying in 5 s.\n'
            'Your transcript is saved.',
        eventCapture: true,
      ),
    ],
    footer: _footer(const [_Hint('tap', 'retry'), _backHint]),
    footerHints: 2,
    interactive: true,
  );
}

GlassScene _emptyState() {
  return _scene(
    'empty_state',
    'Nothing to do: one mark, one sentence, and when that will change.',
    header: _header('Inbox', mark: 'tray'),
    images: [
      SceneImage(
        id: 'empty-mark',
        rect: const PixelRect(_m, _bodyY + 2 * _u, 64, 64),
        fallback: '',
        paint: (c, r) {
          c.brackets(r.x, r.y, 56, 56, _rule, arm: 8, thickness: _dot);
          c.icon('check-circle', r.x + 12, r.y + 12, size: 32);
        },
      ),
    ],
    texts: const [
      SceneText(
        id: 'empty-text',
        rect: PixelRect(_m + 80, _bodyY + 2 * _u, _contentW - 80, 2 * _row),
        text: 'All clear.\nNext digest at 8 pm.',
      ),
    ],
  );
}

// --- Hold menu mockups (D7 design, HOLD_MENU_DESIGN.md) ---------------------------

/// The hold menu: one firmware text list plus one raster column that carries
/// the cursor dot and, between the contextual and global sections, a dashed
/// rule. Focus moves repaint only that column (cursor-only update).
GlassScene _holdMenu(
  String key,
  String summary, {
  required String title,
  required List<String> items,
  required int focused,
  int contextual = 0,
  String? count,
}) {
  const listY = _bodyY + _u;
  final rows = items.length;
  return _scene(
    key,
    summary,
    header: _header(
      title,
      mark: 'tray',
      status: [if (count != null) _Status(label: count)],
      statusFallback: count,
    ),
    images: [
      SceneImage(
        id: 'cursor',
        rect: PixelRect(_m, listY, 20, rows * _row),
        fallback: '',
        focus: true,
        paint: (c, r) {
          for (var i = 0; i < rows; i++) {
            final cy = r.y + i * _row + _row / 2;
            _disc(c, r.x + 8.0, cy, i == focused ? 5 : 2,
                i == focused ? _focus : _rule);
          }
          if (contextual > 0 && contextual < rows) {
            c.dashedHLine(r.x, r.y + contextual * _row, 18,
                _secondary, dash: 4, gap: 4, thickness: 2);
          }
        },
      ),
    ],
    texts: [
      SceneText(
        id: '$key-list',
        rect: PixelRect(_m + 28, listY, _contentW - 28, rows * _row),
        text: items.join('\n'),
        eventCapture: true,
      ),
    ],
    footer: _footer(const [_swipeFocus, _tapSelect, _backHint]),
    footerHints: 3,
    interactive: true,
    cursorImageId: 'cursor',
  );
}

GlassScene _holdMenuGlobal() => _holdMenu(
  'hold_menu_global',
  'Hold on the home screen: only the global quick menu, four fixed items '
      '(Home, mute all for 1 h, quiet hours, one pinned project); Agent HUD '
      'status rides in the header. Swipe moves the dot, tap selects, '
      'double-tap closes.',
  title: 'Menu',
  items: const [
    'Home',
    'Mute all for 1 h',
    'Quiet hours · off',
    'Atlas project',
  ],
  focused: 1,
  count: 'HUD on',
);

GlassScene _holdMenuContextual() => _holdMenu(
  'hold_menu_contextual',
  'Hold over an agent focus surface: three contextual items above a rule, '
      'the global items below it, one list; the section break is a short dashed rule in the cursor column. The window shows four rows (the '
      'image budget caps the cursor column at 144 px); swiping past the '
      'edge pages it.',
  title: 'Menu · Codex',
  items: const [
    'Pin as widget',
    'Mute Codex',
    'Open on phone',
    'Home',
  ],
  focused: 0,
  contextual: 3,
  count: '1 of 7',
);

GlassScene _holdMenuSheet() {
  // Variant: a bottom sheet over the focus surface. The surface text stays
  // readable above the sheet; three rows plus More, the rest behind More.
  const sheetY = 98;
  return _scene(
    'hold_menu_sheet',
    'Variant: a bordered sheet over the lower half of the focus surface. '
        'Context stays visible; three rows plus More, so it suits the '
        'contextual items better than the full global list.',
    header: _header('Build status', mark: 'robot'),
    texts: const [
      SceneText(
        id: 'sheet-surface',
        rect: PixelRect(_m, _bodyY + _u, _contentW, _row),
        text: 'Tests are green. Package step is next.',
      ),
      SceneText(
        id: 'sheet-list',
        rect: PixelRect(_m + 28, sheetY, 300, 4 * _row + 12),
        text: 'Pin as widget\nMute Codex\nOpen on phone\nMore',
        borderWidth: 1,
        borderLevel: _secondary,
        borderRadius: 8,
        padding: 4,
        eventCapture: true,
      ),
    ],
    images: [
      SceneImage(
        id: 'cursor',
        rect: const PixelRect(_m, sheetY + 4, 20, 4 * _row),
        fallback: '',
        focus: true,
        paint: (c, r) {
          for (var i = 0; i < 4; i++) {
            final cy = r.y + i * _row + _row / 2;
            _disc(c, r.x + 8.0, cy, i == 0 ? 5 : 2, i == 0 ? _focus : _rule);
          }
        },
      ),
    ],
    footer: _footer(const [_swipeFocus, _tapSelect, _backHint]),
    footerHints: 3,
    interactive: true,
    cursorImageId: 'cursor',
  );
}
