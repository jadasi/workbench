/// Shared wire-JSON builders for the B4 hardware-free E2E harness.
///
/// One source of truth for the scripted `ui.render` / `ui.update` /
/// `decision.request` payloads: the mock voice server pushes them
/// (`MOCK_HUD_SCENARIO`) and the in-process E2E test asserts on the same
/// bytes. All values are synthetic; nothing here may carry a personal
/// identifier.
///
/// Pure Dart, no Flutter or dart:io imports (`package:image` builds the
/// synthetic test picture).
library;

import 'dart:convert';
import 'dart:math' as math;

import 'package:image/image.dart' as img;

/// A status card render: header, a `stat` text line, and a body note. The
/// `stat` element is the `ui.update` tick target.
Map<String, Object?> cardRenderJson({
  String documentId = 'status-card',
  int revision = 1,
  String statText = 'CPU 41%',
}) {
  return <String, Object?>{
    'type': 'ui.render',
    'documentId': documentId,
    'revision': revision,
    'doc': <String, Object?>{
      'documentId': documentId,
      'revision': revision,
      'title': 'Status',
      'blocks': <Map<String, Object>>[
        <String, Object>{'id': 'head', 'type': 'header', 'props': {'title': 'Status'}},
        <String, Object>{'id': 'stat', 'type': 'text', 'props': {'text': statText}},
        <String, Object>{
          'id': 'note',
          'type': 'text',
          'props': {'text': 'all systems nominal'},
        },
      ],
    },
  };
}

/// Ticks the card's `stat` text in place; never rebuilds the page.
Map<String, Object?> statTickJson({
  String documentId = 'status-card',
  int revision = 2,
  String statText = 'CPU 63%',
}) {
  return <String, Object?>{
    'type': 'ui.update',
    'documentId': documentId,
    'revision': revision,
    'patches': <Map<String, Object>>[
      <String, Object>{'id': 'stat', 'text': statText},
    ],
  };
}

/// A decision document in the versioned envelope (design system §6).
Map<String, Object?> decisionRequestJson({
  String documentId = 'decision-doc',
  int revision = 1,
  String decisionId = 'decision-1',
  String nonce = 'nonce-1',
  int ttlSeconds = 30,
  List<(String, String)> options = const <(String, String)>[
    ('go', 'Go'),
    ('halt', 'Halt'),
  ],
  String prompt = 'Proceed?',
}) {
  return <String, Object?>{
    'type': 'decision.request',
    'documentId': documentId,
    'revision': revision,
    'doc': <String, Object?>{
      'documentId': documentId,
      'revision': revision,
      'ttl': ttlSeconds,
      'blocks': <Map<String, Object>>[
        <String, Object>{
          'id': 'ask',
          'type': 'choice',
          'props': <String, Object>{
            'prompt': prompt,
            'options': <Map<String, Object>>[
              for (final (optionId, label) in options)
                <String, Object>{'optionId': optionId, 'label': label},
            ],
            'decisionId': decisionId,
            'nonce': nonce,
          },
        },
      ],
    },
  };
}

/// A list window: [itemCount] items, paged by the compiler when the device
/// window is smaller.
Map<String, Object?> listWindowJson({
  String documentId = 'list-doc',
  int revision = 1,
  int itemCount = 10,
}) {
  return <String, Object?>{
    'type': 'ui.render',
    'documentId': documentId,
    'revision': revision,
    'doc': <String, Object?>{
      'documentId': documentId,
      'title': 'Items',
      'blocks': <Map<String, Object>>[
        <String, Object>{
          'id': 'items',
          'type': 'list',
          'props': <String, Object>{
            'items': <Map<String, Object>>[
              for (var i = 0; i < itemCount; i++)
                <String, Object>{'itemId': 'item-$i', 'text': 'Item $i'},
            ],
          },
        },
      ],
    },
  };
}

/// A preview request: the phone renders via the Phase A renderer and never
/// touches the glasses.
Map<String, Object?> previewJson({String documentId = 'preview-doc'}) {
  return <String, Object?>{
    'type': 'ui.preview',
    'doc': <String, Object?>{
      'documentId': documentId,
      'title': 'Preview',
      'blocks': <Map<String, Object>>[
        <String, Object>{
          'id': 't',
          'type': 'text',
          'props': {'text': 'preview content'},
        },
      ],
    },
  };
}

/// A text document taller than the 8-row window: [lineCount] one-line text
/// blocks force the compiler to page, so a swipe exercises `nextPage`.
Map<String, Object?> pagedTextJson({
  String documentId = 'paged-doc',
  int revision = 1,
  int lineCount = 10,
}) {
  return <String, Object?>{
    'type': 'ui.render',
    'documentId': documentId,
    'revision': revision,
    'doc': <String, Object?>{
      'documentId': documentId,
      'title': 'Log',
      'blocks': <Map<String, Object>>[
        for (var i = 0; i < lineCount; i++)
          <String, Object>{
            'id': 'line-$i',
            'type': 'text',
            'props': {'text': 'log line $i'},
          },
      ],
    },
  };
}

/// A figure page (C2): a trend stat, a horizontal bar chart, and a text
/// note that `ui.update` ticks in place. On a raster-figure device the
/// figures become image containers and the note a text container.
Map<String, Object?> figuresRenderJson({
  String documentId = 'figures-doc',
  int revision = 1,
}) {
  return <String, Object?>{
    'type': 'ui.render',
    'documentId': documentId,
    'revision': revision,
    'doc': <String, Object?>{
      'documentId': documentId,
      'revision': revision,
      'title': 'Host',
      'blocks': <Map<String, Object>>[
        <String, Object>{
          'id': 'cpu',
          'type': 'stat',
          'props': <String, Object>{
            'label': 'CPU',
            'value': '42',
            'unit': '%',
            'delta': '+3',
            'trend': <double>[20, 35, 30, 45, 60, 55, 40, 42],
          },
        },
        <String, Object>{
          'id': 'disk',
          'type': 'bar',
          'props': <String, Object>{
            'orientation': 'horizontal',
            'bars': <Map<String, Object>>[
              <String, Object>{'label': 'Disk', 'value': 64},
              <String, Object>{'label': 'Media', 'value': 41},
              <String, Object>{'label': 'Logs', 'value': 12},
            ],
          },
        },
        <String, Object>{
          'id': 'note',
          'type': 'text',
          'props': <String, Object>{'text': 'Tick 0'},
        },
      ],
    },
  };
}

/// A synthetic test picture (C2 `image`): a soft radial disc with rings on
/// black, 240×180, as a PNG data URI. Procedural, never a photo or capture.
String syntheticPictureDataUri() {
  final picture = img.Image(width: 240, height: 180, numChannels: 1);
  for (var y = 0; y < picture.height; y++) {
    for (var x = 0; x < picture.width; x++) {
      final dx = x - 120.0;
      final dy = y - 90.0;
      final r = math.sqrt(dx * dx + dy * dy);
      final disc = r < 80 ? (1 - r / 80) * 255 : 0.0;
      final ring = (r % 24) < 3 && r < 88 ? 180.0 : 0.0;
      final v = math.max(disc, ring).round().clamp(0, 255);
      picture.setPixelRgb(x, y, v, v, v);
    }
  }
  return 'data:image/png;base64,${base64.encode(img.encodePng(picture))}';
}

/// An image page (C2): a header, the synthetic picture, and a note that
/// `ui.update` ticks in place beside it.
Map<String, Object?> imageRenderJson({
  String documentId = 'image-doc',
  int revision = 1,
}) {
  return <String, Object?>{
    'type': 'ui.render',
    'documentId': documentId,
    'revision': revision,
    'doc': <String, Object?>{
      'documentId': documentId,
      'revision': revision,
      'title': 'Picture',
      'blocks': <Map<String, Object>>[
        <String, Object>{
          'id': 'pic',
          'type': 'image',
          'props': <String, Object>{
            'src': syntheticPictureDataUri(),
            'alt': 'Test pattern: rings on a disc',
          },
        },
        <String, Object>{
          'id': 'note',
          'type': 'text',
          'props': <String, Object>{'text': 'Tick 0'},
        },
      ],
    },
  };
}

/// D8 figures (contract revision 10): a gauge, a timeline and a day strip.
Map<String, Object?> chartsRenderJson({
  String documentId = 'charts-doc',
  int revision = 1,
}) {
  return <String, Object?>{
    'type': 'ui.render',
    'documentId': documentId,
    'revision': revision,
    'doc': <String, Object?>{
      'documentId': documentId,
      'revision': revision,
      'title': 'Today',
      'blocks': <Map<String, Object>>[
        <String, Object>{
          'id': 'load',
          'type': 'gauge',
          'props': <String, Object>{
            'value': 72,
            'label': 'Load',
            'unit': '%',
            'thresholds': <int>[60, 80],
          },
        },
        <String, Object>{
          'id': 'events',
          'type': 'timeline',
          'props': <String, Object>{
            'events': <Map<String, Object>>[
              <String, Object>{'t': 5, 'label': 'Build'},
              <String, Object>{'t': 40, 'label': 'Deploy', 'emphasis': 'focus'},
            ],
            'window': <int>[0, 60],
            'now': 20,
            'startLabel': '-20m',
            'endLabel': '+40m',
          },
        },
        <String, Object>{
          'id': 'day',
          'type': 'daystrip',
          'props': <String, Object>{
            'range': <int>[8, 18],
            'blocks': <Map<String, Object>>[
              <String, Object>{'start': 9.5, 'end': 10.25, 'label': 'Standup'},
              <String, Object>{
                'start': 13,
                'end': 14.5,
                'label': 'Review',
                'emphasis': 'focus',
              },
            ],
            'now': 12,
          },
        },
      ],
    },
  };
}

/// A link the wearer can open on the phone (contract revision 11), with a
/// synthetic address.
Map<String, Object?> linkRenderJson({
  String documentId = 'charts-doc',
  int revision = 1,
}) {
  return <String, Object?>{
    'type': 'ui.render',
    'documentId': documentId,
    'revision': revision,
    'doc': <String, Object?>{
      'documentId': documentId,
      'revision': revision,
      'title': 'Release notes',
      'blocks': <Map<String, Object>>[
        <String, Object>{
          'id': 'summary',
          'type': 'text',
          'props': <String, Object>{'text': 'Build 41 shipped. Notes are ready.'},
        },
        <String, Object>{
          'id': 'notes',
          'type': 'link',
          'props': <String, Object>{
            'url': 'https://example.com/',
            'label': 'Open notes on phone',
          },
        },
      ],
    },
  };
}

/// A multi-select decision (contract revision 10): pick one or two.
Map<String, Object?> multiSelectRequestJson({
  String documentId = 'multi-doc',
  int revision = 1,
  String decisionId = 'decision-multi',
  String nonce = 'nonce-multi',
  int ttlSeconds = 30,
}) {
  return <String, Object?>{
    'type': 'decision.request',
    'documentId': documentId,
    'revision': revision,
    'doc': <String, Object?>{
      'documentId': documentId,
      'revision': revision,
      'ttl': ttlSeconds,
      'blocks': <Map<String, Object>>[
        <String, Object>{
          'id': 'pick',
          'type': 'choice',
          'props': <String, Object>{
            'prompt': 'Which sources?',
            'options': <Map<String, Object>>[
              <String, Object>{'optionId': 'a', 'label': 'Alpha'},
              <String, Object>{'optionId': 'b', 'label': 'Beta'},
              <String, Object>{'optionId': 'c', 'label': 'Gamma'},
            ],
            'decisionId': decisionId,
            'nonce': nonce,
            'multiple': true,
            'minSelected': 1,
            'maxSelected': 2,
          },
        },
      ],
    },
  };
}

/// A focus card with hold-menu items (contract revision 12): one `low`
/// item that acts on select and one `med` item that asks to confirm.
Map<String, Object?> menuCardRenderJson({
  String documentId = 'menu-card',
  int revision = 1,
}) {
  return <String, Object?>{
    'type': 'ui.render',
    'documentId': documentId,
    'revision': revision,
    'doc': <String, Object?>{
      'documentId': documentId,
      'revision': revision,
      'title': 'Build',
      'menuItems': <Map<String, Object>>[
        <String, Object>{'id': 'snooze', 'label': 'Snooze 10 min'},
        <String, Object>{'id': 'rerun', 'label': 'Rerun build', 'risk': 'med'},
      ],
      'blocks': <Map<String, Object>>[
        <String, Object>{
          'id': 'state',
          'type': 'text',
          'props': <String, Object>{'text': 'Build 41 failed: 2 tests'},
        },
        <String, Object>{
          'id': 'hint',
          'type': 'text',
          'props': <String, Object>{
            'text': 'Hold for options',
            'style': 'caption',
          },
        },
      ],
    },
  };
}

/// A home-screen widget (`space: glance`, contract revision 8): a title and
/// one value line. The value line (`value`) is the refresh target.
Map<String, Object?> widgetRenderJson({
  required String documentId,
  required String title,
  required String value,
  int revision = 1,
}) {
  return <String, Object?>{
    'type': 'ui.render',
    'documentId': documentId,
    'revision': revision,
    'doc': <String, Object?>{
      'documentId': documentId,
      'revision': revision,
      'space': 'glance',
      'blocks': <Map<String, Object>>[
        <String, Object>{
          'id': 'title',
          'type': 'text',
          'props': {'text': title},
        },
        <String, Object>{
          'id': 'value',
          'type': 'text',
          'props': {'text': value},
        },
      ],
    },
  };
}

/// An urgent non-decision alert (`space: interrupt`, contract revision 8).
Map<String, Object?> alertRenderJson({
  String documentId = 'alert-doc',
  int revision = 1,
  String text = 'Build failed on main',
}) {
  return <String, Object?>{
    'type': 'ui.render',
    'documentId': documentId,
    'revision': revision,
    'doc': <String, Object?>{
      'documentId': documentId,
      'revision': revision,
      'space': 'interrupt',
      'ttl': 60,
      'blocks': <Map<String, Object>>[
        <String, Object>{
          'id': 'head',
          'type': 'header',
          'props': {'title': 'Alert'},
        },
        <String, Object>{'id': 'msg', 'type': 'text', 'props': {'text': text}},
      ],
    },
  };
}

/// Releases a document's surface.
Map<String, Object?> clearJson(String documentId) {
  return <String, Object?>{
    'type': 'ui.clear',
    'documentId': documentId,
  };
}

/// `ui.template.save` for a home-screen widget template (contract revision
/// 9): a title and a count, shown as a two-component widget. The same shape
/// an agent would save with `hud_template_save`.
Map<String, Object?> widgetTemplateSaveJson({
  String name = 'count-widget',
  int version = 1,
}) {
  return <String, Object?>{
    'type': 'ui.template.save',
    'name': name,
    'version': version,
    'params': <String, Object?>{
      'type': 'object',
      'properties': <String, Object?>{
        'title': <String, Object?>{'type': 'string', 'maxLength': 24},
        'count': <String, Object?>{
          'type': 'integer',
          'minimum': 0,
          'maximum': 999,
        },
        'noun': <String, Object?>{'type': 'string', 'default': 'items'},
      },
      'required': <String>['title', 'count'],
    },
    'body': <String, Object?>{
      'space': 'glance',
      'blocks': <Map<String, Object>>[
        <String, Object>{
          'id': 'title',
          'type': 'text',
          'props': <String, Object>{'text': r'${title}'},
        },
        <String, Object>{
          'id': 'value',
          'type': 'text',
          'props': <String, Object>{'text': r'${count} ${noun}'},
        },
      ],
    },
  };
}

/// Renders a saved template with [data] (the `{type: "template"}` form).
Map<String, Object?> templateRenderJson({
  required String documentId,
  required String name,
  required Map<String, Object?> data,
  int revision = 1,
}) {
  return <String, Object?>{
    'type': 'ui.render',
    'documentId': documentId,
    'revision': revision,
    'doc': <String, Object?>{'type': 'template', 'name': name, 'data': data},
  };
}

/// One scripted mock-server step: push [message] after [step] * step delay.
final class HudScenarioStep {
  const HudScenarioStep(this.step, this.message);

  /// Zero-based position in the scenario sequence.
  final int step;
  final Map<String, Object?> message;
}

/// The scripted message sequence for a `MOCK_HUD_SCENARIO` name, or null
/// for an unknown name. The mock server spaces steps by
/// `MOCK_HUD_STEP_MS` (default 500 ms).
///
/// [revisionBase] is added to every revision. The mock server passes a
/// time-based base so a restarted server always sends newer revisions than
/// the phone has already applied; tests keep the default of 0.
/// [decisionTtlSeconds] sets how long the scripted decision stays answerable.
/// [liveTicks] sets the step count of the `live` and `stress` scenarios.
List<HudScenarioStep>? hudScenarioScript(
  String scenario, {
  int revisionBase = 0,
  int decisionTtlSeconds = 30,
  int liveTicks = 10,
}) {
  final r = revisionBase;
  switch (scenario) {
    case 'card':
      return <HudScenarioStep>[
        HudScenarioStep(0, cardRenderJson(revision: r + 1)),
      ];
    case 'tick':
      return <HudScenarioStep>[
        HudScenarioStep(0, cardRenderJson(revision: r + 1)),
        HudScenarioStep(1, statTickJson(revision: r + 2)),
      ];
    case 'home':
      // Three widgets owned by one endpoint (widgets belong to projects),
      // then refreshes of the first one faster than the 8 s widget refresh
      // limit, so only the latest value lands. Swipe on the home screen to
      // move between widgets.
      return <HudScenarioStep>[
        HudScenarioStep(
          0,
          widgetRenderJson(
            documentId: 'widget-build',
            title: 'Build',
            value: 'passing, 41 tests',
            revision: r + 1,
          ),
        ),
        HudScenarioStep(
          1,
          widgetRenderJson(
            documentId: 'widget-next',
            title: 'Next',
            value: 'standup in 20 min',
            revision: r + 1,
          ),
        ),
        HudScenarioStep(
          2,
          widgetRenderJson(
            documentId: 'widget-queue',
            title: 'Queue',
            value: '3 jobs waiting',
            revision: r + 1,
          ),
        ),
        for (var i = 1; i <= liveTicks; i++)
          HudScenarioStep(
            2 + i,
            <String, Object?>{
              'type': 'ui.update',
              'documentId': 'widget-build',
              'revision': r + 1 + i,
              'patches': <Map<String, Object>>[
                <String, Object>{'id': 'value', 'text': 'run $i, passing'},
              ],
            },
          ),
      ];
    case 'spaces':
      // A focus surface, an urgent interrupt alert over it, the alert
      // cleared (focus returns), then the focus surface cleared (home
      // returns). Spread the steps with MOCK_HUD_STEP_MS=4000 to watch it.
      return <HudScenarioStep>[
        HudScenarioStep(0, cardRenderJson(revision: r + 1)),
        HudScenarioStep(1, alertRenderJson(revision: r + 1)),
        HudScenarioStep(2, clearJson('alert-doc')),
        HudScenarioStep(3, clearJson('status-card')),
      ];
    case 'templates':
      // Contract revision 9: save a widget template once, then render it
      // twice with different data. The phone answers with ui.template.result
      // (saved) and one ui.rendered per widget.
      return <HudScenarioStep>[
        HudScenarioStep(0, widgetTemplateSaveJson()),
        HudScenarioStep(
          1,
          templateRenderJson(
            documentId: 'widget-tickets',
            name: 'count-widget',
            revision: r + 1,
            data: <String, Object?>{'title': 'Tickets', 'count': 17},
          ),
        ),
        HudScenarioStep(
          2,
          templateRenderJson(
            documentId: 'widget-builds',
            name: 'count-widget',
            revision: r + 1,
            data: <String, Object?>{
              'title': 'Builds',
              'count': 4,
              'noun': 'failing',
            },
          ),
        ),
      ];
    case 'decision':
      return <HudScenarioStep>[
        HudScenarioStep(
          0,
          decisionRequestJson(
            revision: r + 1,
            nonce: 'nonce-${r + 1}',
            ttlSeconds: decisionTtlSeconds,
          ),
        ),
      ];
    case 'stale':
      return <HudScenarioStep>[
        HudScenarioStep(0, cardRenderJson(revision: r + 2)),
        // Older revision: the phone must drop it with rejected feedback.
        HudScenarioStep(1, cardRenderJson(revision: r + 1)),
      ];
    case 'list':
      return <HudScenarioStep>[
        HudScenarioStep(0, listWindowJson(revision: r + 1)),
      ];
    case 'choices':
      // More than four options: the compiler pages the choice (C1 item 3).
      return <HudScenarioStep>[
        HudScenarioStep(
          0,
          decisionRequestJson(
            revision: r + 1,
            decisionId: 'decision-choices',
            nonce: 'nonce-${r + 1}',
            ttlSeconds: decisionTtlSeconds,
            prompt: 'Pick a color',
            options: const <(String, String)>[
              ('red', 'Red'),
              ('orange', 'Orange'),
              ('yellow', 'Yellow'),
              ('green', 'Green'),
              ('blue', 'Blue'),
              ('violet', 'Violet'),
            ],
          ),
        ),
      ];
    case 'paged':
      // Taller than the window: swipe pages (C1 item 6).
      return <HudScenarioStep>[
        HudScenarioStep(0, pagedTextJson(revision: r + 1, lineCount: 20)),
      ];
    case 'live':
      // A card, then [liveTicks] in-place stat ticks (C1 items 2 and 6).
      return <HudScenarioStep>[
        HudScenarioStep(0, cardRenderJson(revision: r + 1)),
        for (var i = 1; i <= liveTicks; i++)
          HudScenarioStep(
            i,
            statTickJson(revision: r + 1 + i, statText: 'Tick $i'),
          ),
      ];
    case 'figures':
      // C2: figures as image containers, then [liveTicks] in-place text
      // ticks on the note beside them.
      return <HudScenarioStep>[
        HudScenarioStep(0, figuresRenderJson(revision: r + 1)),
        for (var i = 1; i <= liveTicks; i++)
          HudScenarioStep(
            i,
            <String, Object?>{
              'type': 'ui.update',
              'documentId': 'figures-doc',
              'revision': r + 1 + i,
              'patches': <Map<String, Object>>[
                <String, Object>{'id': 'note', 'text': 'Tick $i'},
              ],
            },
          ),
      ];
    case 'charts':
      // D8 figures on hardware: a gauge, timeline and day strip; the same
      // document then becomes a link to open on the phone (revision 11);
      // then a multi-select decision.
      // Spread the steps with MOCK_HUD_STEP_MS=20000 to look at each.
      return <HudScenarioStep>[
        HudScenarioStep(0, chartsRenderJson(revision: r + 1)),
        HudScenarioStep(1, linkRenderJson(revision: r + 2)),
        HudScenarioStep(2, clearJson('charts-doc')),
        HudScenarioStep(
          2,
          multiSelectRequestJson(
            revision: r + 1,
            nonce: 'nonce-multi-${r + 1}',
            ttlSeconds: decisionTtlSeconds,
          ),
        ),
      ];
    case 'contend-a':
      // Two-endpoint contention, endpoint A (run with contend-b on a second
      // endpoint, same MOCK_HUD_STEP_MS): a focus card and a widget at once.
      return <HudScenarioStep>[
        HudScenarioStep(
          0,
          cardRenderJson(revision: r + 1, statText: 'Alpha card'),
        ),
        HudScenarioStep(
          0,
          widgetRenderJson(
            documentId: 'alpha-widget',
            title: 'Alpha',
            value: '2 tasks open',
            revision: r + 1,
          ),
        ),
      ];
    case 'contend-b':
      // Endpoint B, one step behind A: its own focus card and widget, then
      // a decision over everything, then it clears its card so A's returns.
      return <HudScenarioStep>[
        HudScenarioStep(
          1,
          cardRenderJson(revision: r + 1, statText: 'Beta card'),
        ),
        HudScenarioStep(
          1,
          widgetRenderJson(
            documentId: 'beta-widget',
            title: 'Beta',
            value: '1 alert',
            revision: r + 1,
          ),
        ),
        HudScenarioStep(
          2,
          decisionRequestJson(
            revision: r + 1,
            nonce: 'nonce-contend-${r + 1}',
            ttlSeconds: decisionTtlSeconds,
            prompt: 'Beta: deploy?',
          ),
        ),
        HudScenarioStep(4, clearJson('status-card')),
      ];
    case 'menu':
      // Contract revision 12: a card with hold-menu items. Hold, pick
      // Snooze (sent at once) or Rerun build (confirm first).
      return <HudScenarioStep>[
        HudScenarioStep(0, menuCardRenderJson(revision: r + 1)),
      ];
    case 'link':
      // Contract revision 11: a link the wearer opens on the phone. Tap it
      // on the glasses, then tap the phone notification.
      return <HudScenarioStep>[
        HudScenarioStep(0, linkRenderJson(revision: r + 1)),
      ];
    case 'image':
      // C2: an agent picture as image containers, then [liveTicks] in-place
      // text ticks beside it.
      return <HudScenarioStep>[
        HudScenarioStep(0, imageRenderJson(revision: r + 1)),
        for (var i = 1; i <= liveTicks; i++)
          HudScenarioStep(
            i,
            <String, Object?>{
              'type': 'ui.update',
              'documentId': 'image-doc',
              'revision': r + 1 + i,
              'patches': <Map<String, Object>>[
                <String, Object>{'id': 'note', 'text': 'Tick $i'},
              ],
            },
          ),
      ];
    case 'stress':
      // [liveTicks] full page rebuilds, alternating two layouts, to
      // characterize blank-page reliability (C1 item 7).
      return <HudScenarioStep>[
        for (var i = 0; i < liveTicks; i++)
          HudScenarioStep(
            i,
            i.isEven
                ? cardRenderJson(
                    documentId: 'stress-doc',
                    revision: r + 1 + i,
                    statText: 'Rebuild ${i + 1}',
                  )
                : pagedTextJson(
                    documentId: 'stress-doc',
                    revision: r + 1 + i,
                    lineCount: 6,
                  ),
          ),
      ];
    default:
      return null;
  }
}
