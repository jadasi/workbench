// Agent templates (Phase D3, contract revision 9): structure, limits,
// ownership, substitution, lint at save and render, and the wire flow
// through the bridge router.
import 'dart:convert';

import 'package:even_g2_r1_poc/src/glass/display_arbiter.dart';
import 'package:even_g2_r1_poc/src/glass/glass_capabilities.dart';
import 'package:even_g2_r1_poc/src/glass/hud_bridge_router.dart';
import 'package:even_g2_r1_poc/src/glass/hud_telemetry.dart';
import 'package:even_g2_r1_poc/src/glass/hud_template.dart';
import 'package:even_g2_r1_poc/src/glass/hud_wire.dart';
import 'package:even_g2_r1_poc/src/glass/mock/mock_glass_driver.dart';
import 'package:even_g2_r1_poc/src/glass/glass_driver.dart';
import 'package:flutter_test/flutter_test.dart';

Map<String, dynamic> params() => <String, dynamic>{
  'type': 'object',
  'properties': <String, dynamic>{
    'title': <String, dynamic>{'type': 'string', 'maxLength': 20},
    'value': <String, dynamic>{
      'type': 'integer',
      'minimum': 0,
      'maximum': 100,
    },
    'unit': <String, dynamic>{'type': 'string', 'default': '%'},
  },
  'required': <String>['title', 'value'],
};

Map<String, dynamic> body() => <String, dynamic>{
  'blocks': <Map<String, dynamic>>[
    <String, dynamic>{
      'id': 'head',
      'type': 'header',
      'props': <String, dynamic>{'title': r'${title}'},
    },
    <String, dynamic>{
      'id': 'n',
      'type': 'data',
      'props': <String, dynamic>{
        'label': r'Level ${title}',
        'value': r'${value}',
        'unit': r'${unit}',
      },
    },
  ],
  'space': 'glance',
};

HudTemplateResult save(
  HudTemplateRegistry registry, {
  String endpoint = 'ep-a',
  String name = 'gauge',
  int version = 1,
  Object? p,
  Object? b,
}) => registry.save(
  endpoint,
  name: name,
  version: version,
  params: p ?? params(),
  body: b ?? body(),
);

void main() {
  group('save', () {
    test('a valid template is saved and owned by its endpoint', () {
      final registry = HudTemplateRegistry();
      final result = save(registry);
      expect(result.status, 'saved');
      expect(registry.ownedBy('ep-a').single.name, 'gauge');
      expect(registry.ownedBy('ep-a').single.enabled, isTrue);
      expect(registry.ownedBy('ep-b'), isEmpty);
    });

    test('the flat root and components form is accepted', () {
      final registry = HudTemplateRegistry();
      final result = save(
        registry,
        b: <String, dynamic>{
          'root': <String>['n'],
          'components': <Map<String, dynamic>>[
            <String, dynamic>{
              'id': 'n',
              'type': 'data',
              'props': <String, dynamic>{
                'label': r'${title}',
                'value': r'${value}',
              },
            },
          ],
        },
      );
      expect(result.status, 'saved', reason: '${result.warnings}');
    });

    test('an enum holding null or an object is rejected, never thrown', () {
      final registry = HudTemplateRegistry();
      for (final values in <List<Object?>>[
        <Object?>[null, 'y'],
        <Object?>[<String, Object?>{}],
        <Object?>[<Object?>[]],
      ]) {
        final result = save(
          registry,
          p: <String, dynamic>{
            'type': 'object',
            'properties': <String, dynamic>{
              'title': <String, dynamic>{'type': 'string', 'enum': values},
            },
            'required': <String>['title'],
          },
        );
        expect(result.status, 'rejected', reason: '$values');
      }
    });

    test('names and versions are validated', () {
      final registry = HudTemplateRegistry();
      for (final name in <String>['Gauge', '1gauge', 'a b', 'a/b', '']) {
        expect(save(registry, name: name).status, 'rejected', reason: name);
      }
      expect(save(registry, name: 'g' * 33).status, 'rejected');
      expect(save(registry, name: 'g' * 32).status, 'saved');
      expect(save(registry, version: 0).status, 'rejected');
      expect(save(registry, name: 'v2', version: 10000).status, 'rejected');
    });

    test('a params schema outside the subset is rejected', () {
      final registry = HudTemplateRegistry();
      Map<String, dynamic> withProp(Map<String, dynamic> prop) =>
          <String, dynamic>{
            'type': 'object',
            'properties': <String, dynamic>{'title': prop},
            'required': <String>['title'],
          };
      final bad = <Map<String, dynamic>>[
        <String, dynamic>{'type': 'object'},
        <String, dynamic>{'type': 'string', r'$ref': '#/x'},
        <String, dynamic>{'type': 'array'},
        <String, dynamic>{
          'type': 'array',
          'items': <String, dynamic>{'type': 'array'},
        },
        <String, dynamic>{'type': 'null'},
        <String, dynamic>{'type': 'string', 'items': <String, dynamic>{}},
        <String, dynamic>{'type': 'string', 'maxLength': 5000},
      ];
      for (final prop in bad) {
        expect(
          save(registry, p: withProp(prop)).status,
          'rejected',
          reason: '$prop',
        );
      }
      // An optional parameter needs a default.
      final optional = <String, dynamic>{
        'type': 'object',
        'properties': <String, dynamic>{
          'title': <String, dynamic>{'type': 'string'},
        },
      };
      expect(save(registry, p: optional).status, 'rejected');
      // A required name that is not declared.
      expect(
        save(
          registry,
          p: <String, dynamic>{
            'type': 'object',
            'properties': <String, dynamic>{},
            'required': <String>['ghost'],
          },
        ).status,
        'rejected',
      );
    });

    test('slots must name declared parameters and stay out of ids', () {
      final registry = HudTemplateRegistry();
      Map<String, dynamic> one(String id, String type, String text) =>
          <String, dynamic>{
            'blocks': <Map<String, dynamic>>[
              <String, dynamic>{
                'id': id,
                'type': type,
                'props': <String, dynamic>{'text': text},
              },
            ],
          };
      expect(
        save(registry, b: one('t', 'text', r'${ghost}')).status,
        'rejected',
      );
      expect(
        save(registry, b: one(r'${title}', 'text', 'x')).status,
        'rejected',
      );
      expect(save(registry, b: one('t', 'text', r'${')).status, 'rejected');
      expect(
        save(registry, b: one('t', 'text', r'${title}')).status,
        'saved',
      );
    });

    test('an array parameter fills a whole value only', () {
      final registry = HudTemplateRegistry();
      final arrayParams = <String, dynamic>{
        'type': 'object',
        'properties': <String, dynamic>{
          'series': <String, dynamic>{
            'type': 'array',
            'items': <String, dynamic>{'type': 'number'},
            'maxItems': 8,
          },
        },
        'required': <String>['series'],
      };
      Map<String, dynamic> spark(String series) => <String, dynamic>{
        'blocks': <Map<String, dynamic>>[
          <String, dynamic>{
            'id': 's',
            'type': 'spark',
            'props': <String, dynamic>{'series': series, 'label': 'Trend'},
          },
        ],
      };
      expect(
        save(registry, p: arrayParams, b: spark(r'${series}')).status,
        'saved',
      );
      expect(
        save(registry, p: arrayParams, b: spark(r'x ${series}')).status,
        'rejected',
      );
    });

    test('a decision component never belongs in a template', () {
      final registry = HudTemplateRegistry();
      final result = save(
        registry,
        b: <String, dynamic>{
          'blocks': <Map<String, dynamic>>[
            <String, dynamic>{
              'id': 'ask',
              'type': 'confirm',
              'props': <String, dynamic>{'prompt': r'${title}'},
            },
          ],
        },
      );
      expect(result.status, 'rejected');
      expect(result.warnings.single, startsWith('decision:'));
    });

    test('a template that does not lint is rejected with its findings', () {
      final registry = HudTemplateRegistry();
      final result = save(
        registry,
        b: <String, dynamic>{
          'blocks': <Map<String, dynamic>>[
            for (final id in <String>['a', 'b'])
              <String, dynamic>{
                'id': id,
                'type': 'text',
                'props': <String, dynamic>{
                  'text': r'${title}',
                  'emphasis': 'focus',
                },
              },
          ],
        },
      );
      expect(result.status, 'rejected');
      expect(result.lint.map((f) => f.code.wireName), contains('MULTIPLE_FOCUS'));
      expect(registry.ownedBy('ep-a'), isEmpty);
    });

    test('a body that fails the wire parser is rejected', () {
      final registry = HudTemplateRegistry();
      final result = save(
        registry,
        b: <String, dynamic>{
          'blocks': <Map<String, dynamic>>[
            <String, dynamic>{
              'id': 'x',
              'type': 'mystery',
              'props': <String, dynamic>{},
            },
          ],
        },
      );
      expect(result.status, 'rejected');
    });

    test('size is at most 8 KB of params and body', () {
      final registry = HudTemplateRegistry();
      final big = body();
      (big['blocks'] as List).add(<String, dynamic>{
        'id': 'pad',
        'type': 'text',
        'props': <String, dynamic>{'text': 'x' * 9000},
      });
      final result = save(registry, b: big);
      expect(result.status, 'rejected');
      expect(result.warnings.single, startsWith('size:'));
    });

    test('32 templates per endpoint; replacing one at the limit works', () {
      final registry = HudTemplateRegistry();
      for (var i = 0; i < hudTemplatesPerEndpointMax; i++) {
        expect(save(registry, name: 't$i').status, 'saved');
      }
      expect(save(registry, name: 'one-more').status, 'rejected');
      expect(save(registry, name: 't0').status, 'saved');
      expect(save(registry, name: 't0', version: 2).status, 'rejected');
      // Another endpoint has its own allowance.
      expect(save(registry, endpoint: 'ep-b', name: 'one-more').status, 'saved');
      expect(registry.countFor('ep-a'), hudTemplatesPerEndpointMax);
    });

    test('capabilities advertise the same limits as the code', () {
      final caps = hudCapabilitiesJson(
        sliceMode: true,
        capabilities: const GlassCapabilities(textPages: true),
      );
      final templates = caps['templates'] as Map;
      expect(templates['maxPerEndpoint'], hudTemplatesPerEndpointMax);
      expect(templates['maxBytes'], hudTemplateMaxBytes);
    });
  });

  group('substitution', () {
    HudTemplate built() => HudTemplate.build(
      name: 'gauge',
      version: 1,
      params: params(),
      body: body(),
      contractRevision: hudContractRevision,
    );

    test('a whole-value slot keeps its type, text slots format values', () {
      final doc = built().expand(
        documentId: 'd',
        revision: 2,
        data: <String, dynamic>{'title': 'CPU', 'value': 41},
      );
      final blocks = doc['blocks'] as List;
      final data = (blocks[1] as Map)['props'] as Map;
      expect(data['value'], 41);
      expect(data['unit'], '%');
      expect(data['label'], 'Level CPU');
      expect(((blocks[0] as Map)['props'] as Map)['title'], 'CPU');
      expect(doc['space'], 'glance');
      expect(doc['documentId'], 'd');
    });

    test('data containing a slot is not substituted again', () {
      final doc = built().expand(
        documentId: 'd',
        revision: 1,
        data: <String, dynamic>{'title': r'${value}', 'value': 5},
      );
      final props = ((doc['blocks'] as List)[0] as Map)['props'] as Map;
      expect(props['title'], r'${value}');
    });

    test('data is validated against the params', () {
      final t = built();
      void bad(Object? data, String why) => expect(
        () => t.expand(documentId: 'd', revision: 1, data: data),
        throwsA(isA<HudTemplateException>()),
        reason: why,
      );
      bad(<String, dynamic>{'title': 'x'}, 'missing required');
      bad(<String, dynamic>{'title': 'x', 'value': 'high'}, 'wrong type');
      bad(<String, dynamic>{'title': 'x', 'value': 101}, 'range');
      bad(<String, dynamic>{'title': 'x' * 21, 'value': 1}, 'maxLength');
      bad(<String, dynamic>{'title': 'x', 'value': 1, 'extra': 1}, 'unknown');
      bad('text', 'not an object');
    });

    test('an error message never repeats the data value', () {
      try {
        built().expand(
          documentId: 'd',
          revision: 1,
          data: <String, dynamic>{'title': 'secret-token-123', 'value': 'x'},
        );
        fail('expected a data error');
      } on HudTemplateException catch (error) {
        expect(error.message, isNot(contains('secret-token-123')));
      }
    });
  });

  group('registry', () {
    test('lookup picks the highest version and the exact one on request', () {
      final registry = HudTemplateRegistry();
      save(registry);
      save(registry, version: 3);
      save(registry, version: 2);
      expect(registry.lookup('ep-a', 'gauge', null)!.version, 3);
      expect(registry.lookup('ep-a', 'gauge', 2)!.version, 2);
      expect(registry.lookup('ep-a', 'gauge', 9), isNull);
    });

    test('another endpoint can never see, replace or delete a template', () {
      final registry = HudTemplateRegistry();
      save(registry);
      expect(registry.lookup('ep-b', 'gauge', null), isNull);
      expect(registry.delete('ep-b', 'gauge', null).status, 'rejected');
      expect(save(registry, endpoint: 'ep-b').status, 'saved');
      expect(registry.countFor('ep-a'), 1);
      expect(registry.countFor('ep-b'), 1);
      expect(registry.delete('ep-a', 'gauge', null).status, 'deleted');
      expect(registry.lookup('ep-b', 'gauge', null), isNotNull);
    });

    test('delete one version or all versions', () {
      final registry = HudTemplateRegistry();
      save(registry);
      save(registry, version: 2);
      expect(registry.delete('ep-a', 'gauge', 1).status, 'deleted');
      expect(registry.ownedBy('ep-a').map((t) => t.version), <int>[2]);
      expect(registry.delete('ep-a', 'gauge', null).status, 'deleted');
      expect(registry.isEmpty, isTrue);
    });

    test('a template that stops linting is disabled, not lost', () {
      var broken = false;
      final registry = HudTemplateRegistry(
        check: (template) => broken
            ? const HudTemplateCheck(error: 'invalid: renderer changed')
            : template.check(),
      );
      save(registry);
      expect(registry.ownedBy('ep-a').single.enabled, isTrue);
      broken = true;
      final template = registry.lookup('ep-a', 'gauge', null)!;
      expect(registry.revalidate('ep-a', template).ok, isFalse);
      final owned = registry.ownedBy('ep-a').single;
      expect(owned.enabled, isFalse);
      expect(registry.lookup('ep-a', 'gauge', null), isNotNull);
      // Saving it again after the fix enables it.
      broken = false;
      expect(save(registry).status, 'saved');
      expect(registry.ownedBy('ep-a').single.enabled, isTrue);
    });

    test('pruneTo drops endpoints that are no longer configured', () {
      final registry = HudTemplateRegistry();
      save(registry);
      save(registry, endpoint: 'ep-b');
      registry.pruneTo(<String>{'ep-b'});
      expect(registry.endpointIds, <String>['ep-b']);
    });
  });

  group('over the wire', () {
    late MockGlassDriver driver;
    late DisplayArbiter arbiter;
    late _Outbound outbound;
    late HudBridgeRouter router;
    late HudTemplateRegistry registry;
    late HudTelemetry telemetry;
    var clock = DateTime.utc(2026, 1, 1, 12);

    setUp(() async {
      clock = DateTime.utc(2026, 1, 1, 12);
      driver = MockGlassDriver(clock: () => clock);
      await driver.connect(const GlassTarget(driverId: 'preview'));
      arbiter = DisplayArbiter(driver: driver, now: () => clock);
      arbiter.start();
      await Future<void>.delayed(Duration.zero);
      outbound = _Outbound();
      registry = HudTemplateRegistry();
      telemetry = HudTelemetry();
      router = HudBridgeRouter(
        outbound: outbound,
        now: () => clock,
        templates: registry,
        telemetry: telemetry,
      );
      router.attachArbiter(arbiter);
      outbound.feedback.clear();
    });

    tearDown(() async {
      await router.dispose();
      await arbiter.dispose();
      await driver.dispose();
    });

    Future<void> send(String endpoint, Map<String, dynamic> message) async {
      await router.handleInbound(endpoint, message);
      await Future<void>.delayed(Duration.zero);
    }

    Map<String, dynamic> saveMessage({String name = 'gauge', int version = 1}) =>
        <String, dynamic>{
          'type': 'ui.template.save',
          'name': name,
          'version': version,
          'params': params(),
          'body': body(),
        };

    Map<String, dynamic> renderMessage({
      String documentId = 'cpu',
      int revision = 1,
      String name = 'gauge',
      Object? data,
      Map<String, dynamic> extra = const <String, dynamic>{},
    }) => <String, dynamic>{
      'type': 'ui.render',
      'documentId': documentId,
      'revision': revision,
      'doc': <String, dynamic>{
        'type': 'template',
        'name': name,
        'data': data ?? <String, dynamic>{'title': 'CPU', 'value': 41},
        ...extra,
      },
    };

    test('save replies with ui.template.result', () async {
      await send('ep-a', saveMessage());
      final result = outbound.of('ep-a', 'ui.template.result').single;
      expect(result['status'], 'saved');
      expect(result['name'], 'gauge');
      expect(result['version'], 1);
    });

    test('save works with slice mode off, render does not', () async {
      router.attachArbiter(null);
      outbound.feedback.clear();
      await send('ep-a', saveMessage());
      expect(outbound.of('ep-a', 'ui.template.result').single['status'], 'saved');
      await send('ep-a', renderMessage());
      final rendered = outbound.of('ep-a', 'ui.rendered').single;
      expect(rendered['status'], 'rejected');
    });

    test('a saved template renders twice with different data', () async {
      await send('ep-a', saveMessage());
      await send('ep-a', renderMessage(documentId: 'cpu'));
      await send(
        'ep-a',
        renderMessage(
          documentId: 'mem',
          data: <String, dynamic>{'title': 'MEM', 'value': 63, 'unit': 'GB'},
        ),
      );
      final statuses = [
        for (final m in outbound.of('ep-a', 'ui.rendered')) m['documentId'],
      ];
      expect(statuses, containsAll(<String>['cpu', 'mem']));
      expect(
        outbound.of('ep-a', 'ui.rendered').map((m) => m['status']),
        isNot(contains('rejected')),
      );
    });

    test('render of an unknown or another endpoint\'s template is rejected',
        () async {
      await send('ep-a', saveMessage());
      outbound.feedback.clear();
      await send('ep-b', renderMessage());
      final rendered = outbound.of('ep-b', 'ui.rendered').single;
      expect(rendered['status'], 'rejected');
      expect((rendered['warnings'] as List).single,
          startsWith('template-not-found:'));
      expect(outbound.of('ep-a', 'ui.rendered'), isEmpty);
    });

    test('bad data is rejected without burning the revision', () async {
      await send('ep-a', saveMessage());
      outbound.feedback.clear();
      await send(
        'ep-a',
        renderMessage(data: <String, dynamic>{'title': 'CPU'}),
      );
      expect(outbound.of('ep-a', 'ui.rendered').single['status'], 'rejected');
      outbound.feedback.clear();
      await send('ep-a', renderMessage());
      expect(
        outbound.of('ep-a', 'ui.rendered').map((m) => m['status']),
        isNot(contains('rejected')),
      );
    });

    test('a disabled template is rejected by name at render', () async {
      var broken = false;
      final guarded = HudTemplateRegistry(
        check: (template) => broken
            ? const HudTemplateCheck(error: 'invalid: renderer changed')
            : template.check(),
      );
      final guardedRouter = HudBridgeRouter(
        outbound: outbound,
        now: () => clock,
        templates: guarded,
        telemetry: telemetry,
      )..attachArbiter(arbiter);
      addTearDown(guardedRouter.dispose);
      await guardedRouter.handleInbound('ep-a', saveMessage());
      broken = true;
      outbound.feedback.clear();
      await guardedRouter.handleInbound('ep-a', renderMessage());
      final rendered = outbound.of('ep-a', 'ui.rendered').single;
      expect(rendered['status'], 'rejected');
      final warning = (rendered['warnings'] as List).single as String;
      expect(warning, startsWith('template-disabled: gauge@1'));
      expect(telemetry.countersFor()['events']!['templateDisabled'], 1);
    });

    test('a template cannot be used by preview or decision forms', () {
      final render = renderMessage();
      expect(
        () => parseHudWireInbound(<String, dynamic>{
          'type': 'ui.preview',
          'doc': render['doc'],
        }),
        throwsA(isA<HudWireException>()),
      );
      expect(
        () => parseHudWireInbound(<String, dynamic>{
          ...render,
          'type': 'decision.request',
        }),
        throwsA(isA<HudWireException>()),
      );
    });

    test('capabilities list owned templates, never their bodies', () async {
      await send('ep-a', saveMessage());
      router.endpointReady('ep-a', resumed: true);
      final caps = outbound.of('ep-a', 'ui.capabilities').last;
      final templates = caps['templates'] as Map;
      expect(templates['owned'], <Map<String, Object?>>[
        <String, Object?>{'name': 'gauge', 'version': 1, 'enabled': true},
      ]);
      expect(jsonEncode(caps), isNot(contains('title')));
      router.endpointReady('ep-b', resumed: true);
      expect(
        (outbound.of('ep-b', 'ui.capabilities').last['templates'] as Map)['owned'],
        isEmpty,
      );
    });

    test('refreshCapabilities re-sends to ready endpoints only', () async {
      router.endpointReady('ep-a', resumed: true);
      outbound.feedback.clear();
      router.refreshCapabilities();
      expect(outbound.of('ep-a', 'ui.capabilities'), hasLength(1));
      expect(outbound.of('ep-b', 'ui.capabilities'), isEmpty);
    });

    test('telemetry counts template use per session, names only', () async {
      await send('ep-a', saveMessage());
      for (var i = 1; i <= 3; i++) {
        await send('ep-a', renderMessage(revision: i));
      }
      final counters = telemetry.countersFor();
      expect(counters['templates'], <String, int>{'gauge': 3});
      // One session so far: not yet a promotion candidate.
      expect(telemetry.candidates(), isEmpty);
      expect(counters['components']!['header'], 3);
      expect(jsonEncode(counters), isNot(contains('CPU')));
    });
  });
}

final class _Outbound implements HudBridgeOutbound {
  final List<(String, Map<String, Object?>)> feedback =
      <(String, Map<String, Object?>)>[];

  @override
  void sendFeedback(String endpointId, Map<String, Object?> message) =>
      feedback.add((endpointId, message));

  @override
  void sendDecision(
    String endpointId,
    Map<String, Object?> message, {
    required DateTime expiresAt,
    void Function(bool delivered)? onDelivery,
  }) {}

  List<Map<String, Object?>> of(String endpointId, String type) => [
    for (final (id, message) in feedback)
      if (id == endpointId && message['type'] == type) message,
  ];
}
