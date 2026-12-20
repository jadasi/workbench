// Catalog telemetry (Phase D5): local counters per contract revision, bounded,
// content free, with promotion candidates across sessions.
import 'dart:convert';

import 'package:even_g2_r1_poc/src/glass/display_arbiter.dart';
import 'package:even_g2_r1_poc/src/glass/glass_driver.dart';
import 'package:even_g2_r1_poc/src/glass/hud_bridge_router.dart';
import 'package:even_g2_r1_poc/src/glass/hud_lint.dart';
import 'package:even_g2_r1_poc/src/glass/hud_telemetry.dart';
import 'package:even_g2_r1_poc/src/glass/hud_template.dart';
import 'package:even_g2_r1_poc/src/glass/hud_template_store.dart';
import 'package:even_g2_r1_poc/src/glass/hud_wire.dart';
import 'package:even_g2_r1_poc/src/glass/mock/mock_glass_driver.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../tool/hud_e2e_scenarios.dart';

HudLintFinding finding(HudLintCode code) => HudLintFinding(
  code: code,
  severity: HudLintSeverity.warning,
  message: 'secret transcript text',
);

void main() {
  group('counters', () {
    test('count component types, lint codes, events and templates', () {
      final telemetry = HudTelemetry(contractRevision: 9)
        ..recordComponents(<String>['header', 'data', 'data', 'mystery'])
        ..recordLint(<HudLintFinding>[
          finding(HudLintCode.chartUnwarranted),
          finding(HudLintCode.chartUnwarranted),
          finding(HudLintCode.truncated),
        ])
        ..recordEvent('degraded')
        ..recordEvent('not-an-event')
        ..recordTemplateRender('gauge', sessionKey: 's1')
        ..recordTemplateRender('gauge', sessionKey: 's1');
      final counters = telemetry.countersFor();
      expect(counters['components'], <String, int>{'header': 1, 'data': 2});
      expect(counters['lint'], <String, int>{
        'CHART_UNWARRANTED': 2,
        'TRUNCATED': 1,
      });
      expect(counters['events'], <String, int>{'degraded': 1});
      expect(counters['templates'], <String, int>{'gauge': 2});
    });

    test('counts are kept per contract revision', () {
      final eight = HudTelemetry(contractRevision: 8)
        ..recordComponents(<String>['text']);
      final nine = HudTelemetry(contractRevision: 9)..load(eight.encode());
      nine.recordComponents(<String>['text', 'text']);
      expect(nine.countersFor(8)['components'], <String, int>{'text': 1});
      expect(nine.countersFor(9)['components'], <String, int>{'text': 2});
      expect(nine.revisions.toSet(), <int>{8, 9});
    });

    test('at most four revisions are kept, the oldest drop first', () {
      var text = '';
      for (var revision = 1; revision <= 6; revision++) {
        final telemetry = HudTelemetry(contractRevision: revision)
          ..load(text.isEmpty ? null : text)
          ..recordComponents(<String>['text']);
        text = telemetry.encode();
      }
      final loaded = HudTelemetry(contractRevision: 6)..load(text);
      expect(loaded.revisions.toList()..sort(), <int>[3, 4, 5, 6]);
    });

    test('distinct template names are capped; extras count as overflow', () {
      final telemetry = HudTelemetry(contractRevision: 9);
      for (var i = 0; i < HudTelemetry.maxTemplateNames + 5; i++) {
        telemetry.recordTemplateRender('t$i', sessionKey: 's');
      }
      expect(
        telemetry.countersFor()['templates']!.length,
        HudTelemetry.maxTemplateNames,
      );
      expect(telemetry.templateOverflow(), 5);
      // A known name still counts after the cap.
      telemetry.recordTemplateRender('t0', sessionKey: 's2');
      expect(telemetry.countersFor()['templates']!['t0'], 2);
    });

    test('counters saturate', () {
      final telemetry = HudTelemetry(contractRevision: 9)
        ..load(
          jsonEncode(<String, Object?>{
            'version': 1,
            'revisions': <String, Object?>{
              '9': <String, Object?>{
                'components': <String, int>{'text': HudTelemetry.counterCap},
              },
            },
          }),
        )
        ..recordComponents(<String>['text']);
      expect(
        telemetry.countersFor()['components']!['text'],
        HudTelemetry.counterCap,
      );
    });

    test('stored data contains no content, only names and counts', () {
      final telemetry = HudTelemetry(contractRevision: 9)
        ..recordLint(<HudLintFinding>[finding(HudLintCode.truncated)])
        ..recordTemplateRender('gauge', sessionKey: 'session-secret');
      final text = telemetry.encode();
      expect(text, isNot(contains('secret')));
      expect(text, isNot(contains('transcript')));
      expect(text, contains('gauge'));
    });
  });

  group('storage', () {
    test('round trips and survives a restart', () {
      final first = HudTelemetry(contractRevision: 9)
        ..recordComponents(<String>['data'])
        ..recordTemplateRender('gauge', sessionKey: 's1')
        ..recordTemplateRender('gauge', sessionKey: 's2');
      final second = HudTelemetry(contractRevision: 9)..load(first.encode());
      expect(second.countersFor(), first.countersFor());
      expect(second.candidates(), isEmpty);
    });

    test('malformed input loads nothing, unknown keys drop', () {
      for (final text in <String?>[
        null,
        '',
        'nope',
        '{"version":2,"revisions":{}}',
        'x' * (256 * 1024 + 1),
      ]) {
        expect((HudTelemetry()..load(text)).revisions, isEmpty, reason: '$text');
      }
      final telemetry = HudTelemetry(contractRevision: 9)
        ..load(
          '{"version":1,"revisions":{"9":{"components":{"text":2,"evil":9},'
          '"lint":{"NOPE":3},"templates":{"Bad Name":{"renders":1,'
          '"sessions":1}}}}}',
        );
      final counters = telemetry.countersFor();
      expect(counters['components'], <String, int>{'text': 2});
      expect(counters['lint'], isEmpty);
      expect(counters['templates'], isEmpty);
    });

    test('the persistence coalesces writes and flushes on dispose', () async {
      final file = _MemoryFile();
      final telemetry = HudTelemetry(contractRevision: 9);
      final persistence = HudTelemetryPersistence(
        telemetry: telemetry,
        file: file,
        delay: const Duration(milliseconds: 30),
      );
      for (var i = 0; i < 20; i++) {
        telemetry.recordComponents(<String>['text']);
      }
      expect(file.writes, 0);
      await Future<void>.delayed(const Duration(milliseconds: 80));
      expect(file.writes, 1);
      telemetry.recordComponents(<String>['text']);
      await persistence.dispose();
      expect(file.writes, 2);
      expect(
        (HudTelemetry(contractRevision: 9)..load(file.text))
            .countersFor()['components'],
        <String, int>{'text': 21},
      );
    });
  });

  group('promotion candidates', () {
    test('need at least three sessions, not just many renders', () {
      final telemetry = HudTelemetry(contractRevision: 9);
      for (var i = 0; i < 10; i++) {
        telemetry.recordTemplateRender('busy', sessionKey: 's1');
      }
      for (final session in <String>['s1', 's2', 's3']) {
        telemetry.recordTemplateRender('steady', sessionKey: session);
      }
      final candidates = telemetry.candidates();
      expect(candidates.map((c) => c.name), <String>['steady']);
      expect(candidates.single.sessions, 3);
    });
  });

  group('through the bridge', () {
    late MockGlassDriver driver;
    late DisplayArbiter arbiter;
    late _Outbound outbound;
    late HudBridgeRouter router;
    late HudTelemetry telemetry;
    late HudTemplateRegistry registry;

    setUp(() async {
      final clock = DateTime.utc(2026, 1, 1, 12);
      driver = MockGlassDriver(clock: () => clock);
      await driver.connect(const GlassTarget(driverId: 'preview'));
      arbiter = DisplayArbiter(driver: driver, now: () => clock);
      arbiter.start();
      await Future<void>.delayed(Duration.zero);
      outbound = _Outbound();
      telemetry = HudTelemetry(contractRevision: hudContractRevision);
      registry = HudTemplateRegistry();
      router = HudBridgeRouter(
        outbound: outbound,
        now: () => clock,
        templates: registry,
        telemetry: telemetry,
      );
      router.attachArbiter(arbiter);
    });

    tearDown(() async {
      await router.dispose();
      await arbiter.dispose();
      await driver.dispose();
    });

    Future<void> send(Map<String, Object?> message) async {
      await router.handleInbound('ep-a', message);
      await Future<void>.delayed(Duration.zero);
    }

    test('a render counts its component types', () async {
      await send(cardRenderJson());
      expect(telemetry.countersFor()['components'], <String, int>{
        'header': 1,
        'text': 2,
      });
    });

    test('a rejected render counts the event and no components', () async {
      await send(<String, Object?>{
        'type': 'ui.render',
        'documentId': 'x',
        'revision': 1,
        'doc': <String, Object?>{
          'documentId': 'x',
          'blocks': <Object>[
            <String, Object>{'id': 'a', 'type': 'nope', 'props': <String, Object>{}},
          ],
        },
      });
      expect(telemetry.countersFor()['events'], <String, int>{'rejected': 1});
      expect(telemetry.countersFor()['components'], isEmpty);
    });

    test('a template used in three live sessions becomes a candidate',
        () async {
      await send(widgetTemplateSaveJson(name: 'count-widget'));
      for (var session = 1; session <= 3; session++) {
        // A fresh connection.ready starts a new session for the endpoint.
        router.endpointReady('ep-a', resumed: false);
        await send(
          templateRenderJson(
            documentId: 'w$session',
            name: 'count-widget',
            data: <String, Object?>{'title': 'T', 'count': session},
          ),
        );
      }
      final candidates = telemetry.candidates();
      expect(candidates.single.name, 'count-widget');
      expect(candidates.single.sessions, 3);
      expect(candidates.single.renders, 3);
    });

    test('a resumed connection stays in the same session', () async {
      await send(widgetTemplateSaveJson(name: 'count-widget'));
      for (var i = 1; i <= 3; i++) {
        router.endpointReady('ep-a', resumed: true);
        await send(
          templateRenderJson(
            documentId: 'w$i',
            name: 'count-widget',
            data: <String, Object?>{'title': 'T', 'count': i},
          ),
        );
      }
      expect(telemetry.candidates(), isEmpty);
      expect(telemetry.countersFor()['templates'], <String, int>{
        'count-widget': 3,
      });
    });

    test('an unwarranted chart is counted by its lint code', () async {
      await send(<String, Object?>{
        'type': 'ui.render',
        'documentId': 'trend',
        'revision': 1,
        'doc': <String, Object?>{
          'documentId': 'trend',
          'blocks': <Object>[
            <String, Object>{
              'id': 's',
              'type': 'spark',
              'props': <String, Object>{
                'series': <num>[1, 2],
                'label': 'Two points',
              },
            },
          ],
        },
      });
      // Document-level lint counts even though the agent hears only the
      // layout lint with `ui.rendered`.
      expect(telemetry.countersFor()['lint'], <String, int>{
        'CHART_UNWARRANTED': 1,
      });
    });
  });

  group('candidate export through the store', () {
    test('only held templates can be exported, body and params only',
        () async {
      final registry = HudTemplateRegistry();
      final shared = <String, String>{};
      final store = HudTemplatePersistence(
        registry: registry,
        privateFile: _MemoryFile(),
        shared: HudSharedDocuments(
          available: () => true,
          read: (name) async => shared[name],
          write: (name, content) async => shared[name] = content,
        ),
      );
      await store.load();
      final save = widgetTemplateSaveJson(name: 'count-widget');
      registry.save(
        'ep-a',
        name: 'count-widget',
        version: 1,
        params: save['params'],
        body: save['body'],
      );
      await store.flush();
      expect(
        await store.exportCandidate('count-widget'),
        HudCandidateExportResult.exported,
      );
      final exported = jsonDecode(
        shared['workbench-template-candidate-count-widget.json']!,
      ) as Map;
      expect(exported.keys, isNot(contains('data')));
      expect(exported['params'], save['params']);
    });
  });
}

final class _MemoryFile implements HudTextFile {
  String? text;
  int writes = 0;

  @override
  Future<String?> read() async => text;

  @override
  Future<void> write(String value) async {
    writes++;
    text = value;
  }
}

final class _Outbound implements HudBridgeOutbound {
  final List<Map<String, Object?>> messages = <Map<String, Object?>>[];

  @override
  void sendFeedback(String endpointId, Map<String, Object?> message) =>
      messages.add(message);

  @override
  void sendDecision(
    String endpointId,
    Map<String, Object?> message, {
    required DateTime expiresAt,
    void Function(bool delivered)? onDelivery,
  }) {}
}
