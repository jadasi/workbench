// Wearer preferences (Phase D4, contract revision 9): the verdict rules,
// quiet hours with an injectable clock, mute, allowed spaces, persistence,
// and the effect agents see on the wire.
import 'package:even_g2_r1_poc/src/glass/display_arbiter.dart';
import 'package:even_g2_r1_poc/src/glass/glass_driver.dart';
import 'package:even_g2_r1_poc/src/glass/hud_bridge_router.dart';
import 'package:even_g2_r1_poc/src/glass/hud_document.dart';
import 'package:even_g2_r1_poc/src/glass/hud_preferences.dart';
import 'package:even_g2_r1_poc/src/glass/hud_wire.dart';
import 'package:even_g2_r1_poc/src/glass/mock/mock_glass_driver.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../tool/hud_e2e_scenarios.dart';

HudDocument parse(Map<String, Object?> message) =>
    (parseHudWireInbound(message)! as UiRenderMessage).document;

HudDocument focusDoc() => parse(cardRenderJson());
HudDocument widgetDoc() =>
    parse(widgetRenderJson(documentId: 'w', title: 'T', value: 'V'));
HudDocument alertDoc() => parse(alertRenderJson());
HudDocument decisionDoc() => (parseHudWireInbound(decisionRequestJson())!
        as DecisionRequestMessage)
    .document;

HudPreferences at(int hour, [int minute = 0]) => HudPreferences(
  now: () => DateTime(2026, 1, 1, hour, minute),
);

HudEndpointPreferences quiet(int start, int end) => HudEndpointPreferences(
  quietHours: HudQuietHours(startMinute: start, endMinute: end),
  quietHoursEnabled: true,
);

void main() {
  group('defaults', () {
    test('change nothing', () {
      final prefs = at(12);
      for (final doc in [focusDoc(), widgetDoc(), alertDoc(), decisionDoc()]) {
        expect(prefs.verdictFor('e', doc), HudPreferenceVerdict.allow);
      }
      expect(prefs.effectFor('e').effect, 'none');
      expect(prefs.effectFor('e').allowedSpaces, <String>[
        'interrupt',
        'focus',
        'glance',
      ]);
    });

    test('the fixture documents live in the spaces the tests assume', () {
      expect(focusDoc().effectiveSpace, HudSpace.focus);
      expect(widgetDoc().effectiveSpace, HudSpace.glance);
      expect(alertDoc().effectiveSpace, HudSpace.interrupt);
      expect(decisionDoc().effectiveSpace, HudSpace.interrupt);
    });
  });

  group('mute', () {
    test('hides everything except decisions', () {
      final prefs = at(12)..set('e', const HudEndpointPreferences(muted: true));
      expect(prefs.verdictFor('e', focusDoc()), HudPreferenceVerdict.muted);
      expect(prefs.verdictFor('e', widgetDoc()), HudPreferenceVerdict.muted);
      expect(prefs.verdictFor('e', alertDoc()), HudPreferenceVerdict.muted);
      expect(prefs.verdictFor('e', decisionDoc()), HudPreferenceVerdict.allow);
      expect(prefs.effectFor('e').effect, 'muted');
      expect(prefs.effectFor('e').allowedSpaces, isEmpty);
    });

    test('is per endpoint', () {
      final prefs = at(12)..set('a', const HudEndpointPreferences(muted: true));
      expect(prefs.verdictFor('a', focusDoc()), HudPreferenceVerdict.muted);
      expect(prefs.verdictFor('b', focusDoc()), HudPreferenceVerdict.allow);
    });
  });

  group('allowed spaces', () {
    test('a hidden space mutes its documents, interrupts included', () {
      final prefs = at(12)
        ..set(
          'e',
          const HudEndpointPreferences(allowedSpaces: {HudSpace.glance}),
        );
      expect(prefs.verdictFor('e', widgetDoc()), HudPreferenceVerdict.allow);
      expect(prefs.verdictFor('e', focusDoc()), HudPreferenceVerdict.muted);
      expect(prefs.verdictFor('e', alertDoc()), HudPreferenceVerdict.muted);
      // A decision may always show: the agent may need consent.
      expect(prefs.verdictFor('e', decisionDoc()), HudPreferenceVerdict.allow);
      expect(prefs.effectFor('e').effect, 'restricted');
      expect(prefs.effectFor('e').allowedSpaces, <String>['glance']);
    });

    test('an empty set hides every non-decision space', () {
      final prefs = at(12)
        ..set('e', const HudEndpointPreferences(allowedSpaces: <HudSpace>{}));
      expect(prefs.verdictFor('e', widgetDoc()), HudPreferenceVerdict.muted);
      expect(prefs.verdictFor('e', decisionDoc()), HudPreferenceVerdict.allow);
    });
  });

  group('quiet hours', () {
    test('defer everything except interrupts and decisions', () {
      final prefs = at(23)..set('e', quiet(22 * 60, 7 * 60));
      expect(prefs.verdictFor('e', focusDoc()), HudPreferenceVerdict.deferred);
      expect(prefs.verdictFor('e', widgetDoc()), HudPreferenceVerdict.deferred);
      expect(prefs.verdictFor('e', alertDoc()), HudPreferenceVerdict.allow);
      expect(prefs.verdictFor('e', decisionDoc()), HudPreferenceVerdict.allow);
      expect(prefs.effectFor('e').effect, 'quietHours');
      expect(prefs.effectFor('e').allowedSpaces, <String>['interrupt']);
    });

    test('a range crossing midnight covers both sides of it', () {
      HudPreferenceVerdict verdictAt(int hour, int minute) =>
          (at(hour, minute)..set('e', quiet(22 * 60, 7 * 60))).verdictFor(
            'e',
            focusDoc(),
          );
      expect(verdictAt(21, 59), HudPreferenceVerdict.allow);
      expect(verdictAt(22, 0), HudPreferenceVerdict.deferred);
      expect(verdictAt(0, 30), HudPreferenceVerdict.deferred);
      expect(verdictAt(6, 59), HudPreferenceVerdict.deferred);
      expect(verdictAt(7, 0), HudPreferenceVerdict.allow);
      expect(verdictAt(12, 0), HudPreferenceVerdict.allow);
    });

    test('a same-day range is half open', () {
      HudPreferenceVerdict verdictAt(int hour, int minute) =>
          (at(hour, minute)..set('e', quiet(13 * 60, 14 * 60))).verdictFor(
            'e',
            focusDoc(),
          );
      expect(verdictAt(12, 59), HudPreferenceVerdict.allow);
      expect(verdictAt(13, 0), HudPreferenceVerdict.deferred);
      expect(verdictAt(13, 59), HudPreferenceVerdict.deferred);
      expect(verdictAt(14, 0), HudPreferenceVerdict.allow);
    });

    test('equal start and end means off, never the whole day', () {
      final prefs = at(3)..set('e', quiet(6 * 60, 6 * 60));
      expect(prefs.verdictFor('e', focusDoc()), HudPreferenceVerdict.allow);
      expect(prefs.effectFor('e').effect, 'none');
    });

    test('switched off keeps the range but applies nothing', () {
      final prefs = at(23)
        ..set(
          'e',
          const HudEndpointPreferences(
            quietHours: HudQuietHours(startMinute: 1320, endMinute: 420),
          ),
        );
      expect(prefs.verdictFor('e', focusDoc()), HudPreferenceVerdict.allow);
      expect(prefs.forEndpoint('e').quietHours, isNotNull);
    });

    test('follows the injected clock', () {
      var now = DateTime(2026, 1, 1, 12);
      final prefs = HudPreferences(now: () => now)
        ..set('e', quiet(22 * 60, 7 * 60));
      expect(prefs.verdictFor('e', focusDoc()), HudPreferenceVerdict.allow);
      now = DateTime(2026, 1, 1, 23);
      expect(prefs.verdictFor('e', focusDoc()), HudPreferenceVerdict.deferred);
    });

    test('quiet hours inside a restricted set report quietHours', () {
      final prefs = at(23)
        ..set(
          'e',
          quiet(22 * 60, 7 * 60).copyWith(
            allowedSpaces: {HudSpace.interrupt, HudSpace.focus},
          ),
        );
      expect(prefs.effectFor('e').effect, 'quietHours');
      expect(prefs.effectFor('e').allowedSpaces, <String>['interrupt']);
    });
  });

  group('storage', () {
    test('round trips every field and survives a restart', () {
      final first = at(12)
        ..set(
          'e',
          quiet(1320, 420).copyWith(
            allowedSpaces: {HudSpace.focus},
            muted: true,
          ),
        )
        ..set('other', const HudEndpointPreferences(muted: true));
      final second = at(12)..load(first.encode());
      final restored = second.forEndpoint('e');
      expect(restored.allowedSpaces, <HudSpace>{HudSpace.focus});
      expect(restored.muted, isTrue);
      expect(restored.quietHoursEnabled, isTrue);
      expect(restored.quietHours, const HudQuietHours(startMinute: 1320, endMinute: 420));
      expect(second.forEndpoint('other').muted, isTrue);
    });

    test('default preferences are not stored', () {
      final prefs = at(12)
        ..set('e', const HudEndpointPreferences(muted: true))
        ..set('e', const HudEndpointPreferences());
      expect(prefs.encode(), contains('"endpoints":{}'));
    });

    test('malformed or oversized input loads nothing', () {
      for (final text in <String?>[
        null,
        '',
        'not json',
        '[]',
        '{"version":2,"endpoints":{}}',
        '{"version":1,"endpoints":[]}',
        'x' * (64 * 1024 + 1),
      ]) {
        final prefs = at(12)..load(text);
        expect(prefs.forEndpoint('e').isDefault, isTrue, reason: '$text');
      }
    });

    test('bad fields fall back to the default for that field', () {
      final prefs = at(12)
        ..load(
          '{"version":1,"endpoints":{"e":{"spaces":["focus","bogus"],'
          '"quietEnabled":true,"quietStart":99999,"quietEnd":"x",'
          '"muted":"yes"}}}',
        );
      final loaded = prefs.forEndpoint('e');
      expect(loaded.allowedSpaces, <HudSpace>{HudSpace.focus});
      expect(loaded.quietHours, isNull);
      expect(loaded.muted, isFalse);
      // Enabled with no valid range applies nothing.
      expect(prefs.verdictFor('e', focusDoc()), HudPreferenceVerdict.allow);
    });

    test('pruneTo forgets endpoints that are no longer configured', () {
      final prefs = at(12)
        ..set('a', const HudEndpointPreferences(muted: true))
        ..set('b', const HudEndpointPreferences(muted: true))
        ..pruneTo(<String>{'b'});
      expect(prefs.forEndpoint('a').isDefault, isTrue);
      expect(prefs.forEndpoint('b').muted, isTrue);
    });

    test('a change notifies the owner', () {
      var changes = 0;
      HudPreferences(onChanged: () => changes++)
        .set('e', const HudEndpointPreferences(muted: true));
      expect(changes, 1);
    });
  });

  group('over the wire', () {
    late MockGlassDriver driver;
    late DisplayArbiter arbiter;
    late _Outbound outbound;
    late HudBridgeRouter router;
    late HudPreferences prefs;
    var clock = DateTime(2026, 1, 1, 12);

    setUp(() async {
      clock = DateTime(2026, 1, 1, 12);
      driver = MockGlassDriver(clock: () => clock);
      await driver.connect(const GlassTarget(driverId: 'preview'));
      arbiter = DisplayArbiter(driver: driver, now: () => clock);
      arbiter.start();
      await Future<void>.delayed(Duration.zero);
      outbound = _Outbound();
      prefs = HudPreferences(now: () => clock);
      router = HudBridgeRouter(
        outbound: outbound,
        now: () => clock,
        preferences: prefs,
      );
      router.attachArbiter(arbiter);
      outbound.feedback.clear();
    });

    tearDown(() async {
      await router.dispose();
      await arbiter.dispose();
      await driver.dispose();
    });

    Future<void> send(String endpoint, Map<String, Object?> message) async {
      await router.handleInbound(endpoint, message);
      await Future<void>.delayed(Duration.zero);
    }

    List<Object?> statuses(String endpoint) => [
      for (final m in outbound.of(endpoint, 'ui.rendered')) m['status'],
    ];

    test('mute reports muted and nothing reaches the glasses', () async {
      prefs.set('ep-a', const HudEndpointPreferences(muted: true));
      await send('ep-a', cardRenderJson());
      expect(statuses('ep-a'), <Object?>['muted']);
      expect(arbiter.currentDocument, isNull);
    });

    test('quiet hours report deferred and nothing reaches the glasses',
        () async {
      clock = DateTime(2026, 1, 1, 23);
      prefs.set('ep-a', quiet(22 * 60, 7 * 60));
      await send('ep-a', cardRenderJson());
      expect(statuses('ep-a'), <Object?>['deferred']);
      expect(arbiter.currentDocument, isNull);
    });

    test('an interrupt alert shows during quiet hours', () async {
      clock = DateTime(2026, 1, 1, 23);
      prefs.set('ep-a', quiet(22 * 60, 7 * 60));
      await send('ep-a', alertRenderJson());
      expect(statuses('ep-a'), isNot(contains('deferred')));
      expect(arbiter.currentDocument, isNotNull);
    });

    test('a decision shows even when muted', () async {
      prefs.set('ep-a', const HudEndpointPreferences(muted: true));
      await send('ep-a', decisionRequestJson());
      expect(statuses('ep-a'), isNot(contains('muted')));
      expect(arbiter.currentDocument, isNotNull);
    });

    test('one endpoint\'s preferences never touch another endpoint', () async {
      prefs.set('ep-a', const HudEndpointPreferences(muted: true));
      await send('ep-b', cardRenderJson());
      expect(statuses('ep-b'), isNot(contains('muted')));
      expect(arbiter.currentDocument, isNotNull);
    });

    test('a held-back document does not use up its revision', () async {
      prefs.set('ep-a', const HudEndpointPreferences(muted: true));
      await send('ep-a', cardRenderJson(revision: 5));
      prefs.set('ep-a', const HudEndpointPreferences());
      outbound.feedback.clear();
      await send('ep-a', cardRenderJson(revision: 5));
      expect(statuses('ep-a'), isNot(contains('rejected')));
      expect(arbiter.currentDocument, isNotNull);
    });

    test('capabilities carry only the effect, never the settings', () async {
      prefs.set('ep-a', quiet(22 * 60, 7 * 60).copyWith(muted: false));
      clock = DateTime(2026, 1, 1, 23);
      router.endpointReady('ep-a', resumed: true);
      final caps = outbound.of('ep-a', 'ui.capabilities').last;
      final preferences = caps['preferences']! as Map;
      expect(preferences['effect'], 'quietHours');
      expect(preferences['allowedSpaces'], <String>['interrupt']);
      expect(preferences.keys.toSet(), <String>{'effect', 'allowedSpaces'});
      final text = caps.toString();
      expect(text, isNot(contains('1320')));
      expect(text, isNot(contains('quietStart')));
      expect(text, isNot(contains('muted: ')));
    });

    test('a preference change is re-announced to ready endpoints', () async {
      router.endpointReady('ep-a', resumed: true);
      outbound.feedback.clear();
      prefs.set('ep-a', const HudEndpointPreferences(muted: true));
      router.refreshCapabilities();
      final caps = outbound.of('ep-a', 'ui.capabilities').single;
      expect((caps['preferences']! as Map)['effect'], 'muted');
    });

    test('muting removes what the endpoint already shows', () async {
      await send('ep-a', cardRenderJson());
      expect(arbiter.currentDocument, isNotNull);
      outbound.feedback.clear();
      prefs.set('ep-a', const HudEndpointPreferences(muted: true));
      router.preferencesChanged();
      await Future<void>.delayed(Duration.zero);
      expect(arbiter.currentDocument, isNull);
      final rendered = outbound.of('ep-a', 'ui.rendered').single;
      expect(rendered['documentId'], 'status-card');
      expect(rendered['status'], 'muted');
      // The agent is told nothing but the effect, and no wearer dismiss
      // event or cool-down follows an agent-side removal.
      expect(outbound.of('ep-a', 'ui.event'), isEmpty);
      prefs.set('ep-a', const HudEndpointPreferences());
      outbound.feedback.clear();
      await send('ep-a', cardRenderJson());
      expect(statuses('ep-a'), isNot(contains('deferred')));
      expect(statuses('ep-a'), isNot(contains('rejected')));
      expect(arbiter.currentDocument, isNotNull);
    });

    test('muting removes the endpoint\'s widgets and queued documents',
        () async {
      await send('ep-a', widgetRenderJson(documentId: 'w1', title: 'A', value: 'x'));
      await send('ep-a', widgetRenderJson(documentId: 'w2', title: 'B', value: 'y'));
      await send('ep-a', cardRenderJson(documentId: 'first'));
      await send('ep-a', cardRenderJson(documentId: 'second'));
      expect(arbiter.widgetCountFor('h1'), 2);
      outbound.feedback.clear();
      prefs.set('ep-a', const HudEndpointPreferences(muted: true));
      router.preferencesChanged();
      await Future<void>.delayed(Duration.zero);
      expect(arbiter.widgetCountFor('h1'), 0);
      expect(arbiter.currentDocument, isNull);
      expect(
        {for (final m in outbound.of('ep-a', 'ui.rendered')) m['documentId']},
        <Object?>{'w1', 'w2', 'first', 'second'},
      );
      expect(statuses('ep-a').toSet(), <Object?>{'muted'});
    });

    test('muting keeps a decision and leaves other endpoints alone', () async {
      await send('ep-a', decisionRequestJson());
      await send('ep-b', cardRenderJson());
      await send('ep-b', widgetRenderJson(documentId: 'w', title: 'T', value: 'v'));
      outbound.feedback.clear();
      prefs.set('ep-a', const HudEndpointPreferences(muted: true));
      router.preferencesChanged();
      await Future<void>.delayed(Duration.zero);
      expect(arbiter.currentDocument?.hasDecision, isTrue);
      expect(outbound.of('ep-a', 'ui.rendered'), isEmpty);
      expect(outbound.of('ep-b', 'ui.rendered'), isEmpty);
      expect(arbiter.widgetCountFor('h2'), 1);
    });

    test('hiding a space removes only that space', () async {
      await send('ep-a', widgetRenderJson(documentId: 'w', title: 'T', value: 'v'));
      await send('ep-a', cardRenderJson());
      outbound.feedback.clear();
      prefs.set(
        'ep-a',
        const HudEndpointPreferences(allowedSpaces: {HudSpace.focus}),
      );
      router.preferencesChanged();
      await Future<void>.delayed(Duration.zero);
      expect(arbiter.widgetCountFor('h1'), 0);
      expect(arbiter.currentDocument?.documentId, endsWith('status-card'));
      expect(
        outbound.of('ep-a', 'ui.rendered').single['documentId'],
        'w',
      );
    });

    test('quiet hours starting removes focus but keeps an interrupt alert',
        () async {
      prefs.set('ep-a', quiet(22 * 60, 7 * 60));
      router.endpointReady('ep-a', resumed: true);
      await send('ep-a', cardRenderJson());
      expect(arbiter.currentDocument, isNotNull);
      outbound.feedback.clear();

      // Not yet quiet: a tick changes nothing and re-sends nothing.
      router.tickPreferences();
      expect(arbiter.currentDocument, isNotNull);
      expect(outbound.feedback, isEmpty);

      clock = DateTime(2026, 1, 1, 22, 1);
      router.tickPreferences();
      await Future<void>.delayed(Duration.zero);
      expect(arbiter.currentDocument, isNull);
      expect(outbound.of('ep-a', 'ui.rendered').single['status'], 'deferred');
      final caps = outbound.of('ep-a', 'ui.capabilities').single;
      expect((caps['preferences']! as Map)['effect'], 'quietHours');

      // A second tick inside the same effect re-sends nothing.
      outbound.feedback.clear();
      router.tickPreferences();
      expect(outbound.feedback, isEmpty);

      // An interrupt alert still shows, and a tick leaves it alone.
      await send('ep-a', alertRenderJson());
      expect(arbiter.currentDocument, isNotNull);
      outbound.feedback.clear();
      router.tickPreferences();
      expect(arbiter.currentDocument, isNotNull);
      expect(outbound.of('ep-a', 'ui.rendered'), isEmpty);

      // Quiet hours ending announces the lifted effect.
      clock = DateTime(2026, 1, 2, 7, 1);
      router.tickPreferences();
      final lifted = outbound.of('ep-a', 'ui.capabilities').single;
      expect((lifted['preferences']! as Map)['effect'], 'none');
    });

    test('ui.update to a removed document is rejected like any unknown one',
        () async {
      await send('ep-a', cardRenderJson());
      prefs.set('ep-a', const HudEndpointPreferences(muted: true));
      router.preferencesChanged();
      await Future<void>.delayed(Duration.zero);
      outbound.feedback.clear();
      await send('ep-a', statTickJson(revision: 2));
      expect(statuses('ep-a'), <Object?>['rejected']);
    });

    test('the periodic check runs only while the HUD is attached', () async {
      expect(HudBridgeRouter.preferenceCheckInterval, lessThanOrEqualTo(
        const Duration(minutes: 1),
      ));
      router.attachArbiter(null);
      // Detached: nothing to apply, nothing throws.
      router.tickPreferences();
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
