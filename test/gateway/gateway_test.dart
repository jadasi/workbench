/// The gateway against the simulated phone: real protocol, HUD validator,
/// arbiter, and driver on both ends.
library;

import 'dart:io';

import 'package:even_g2_r1_poc/src/glass/hud_wire.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../tool/gateway/backends.dart';
import '../../tool/gateway/life_log.dart';
import '../../tool/gateway/server.dart';
import '../../tool/gateway/tools.dart';
import '../../tool/gateway/widgets.dart';
import '../../tool/sim/phone.dart';

Future<void> until(bool Function() done, [String what = 'condition']) async {
  for (var i = 0; i < 400; i++) {
    if (done()) return;
    await Future<void>.delayed(const Duration(milliseconds: 25));
  }
  fail('timed out waiting for $what');
}

void main() {
  group('widget documents', () {
    final now = DateTime(2026, 3, 10, 9, 30);

    HudWidgetState checklist(int count) {
      final w = HudWidgetState(
        id: 'shopping-list',
        title: 'Shopping list',
        kind: WidgetKind.checklist,
        updatedAt: now,
      );
      for (var i = 0; i < count; i++) {
        w.items.add(ChecklistItem('i$i', 'Item number $i', done: i.isEven));
      }
      return w;
    }

    HudWidgetState stats() => HudWidgetState(
      id: 'store',
      title: 'Store',
      kind: WidgetKind.stats,
      updatedAt: now,
    )..metrics = [
      {
        'label': 'Sales today',
        'value': '4,210',
        'unit': r'$',
        'delta': '+12%',
        'trend': [1, 3, 2, 5, 8],
      },
      {'label': 'Orders', 'value': '63'},
      {'label': 'Visitors', 'value': '1,904'},
    ];

    HudWidgetState agenda(String view) => HudWidgetState(
      id: 'calendar',
      title: 'Calendar',
      kind: WidgetKind.agenda,
      updatedAt: now,
    )
      ..agendaView = view
      ..events = [
        for (var h = 9; h < 17; h += 2)
          {
            'start': DateTime(2026, 3, 10, h).toIso8601String(),
            'end': DateTime(2026, 3, 10, h + 1).toIso8601String(),
            'title': 'Meeting at $h',
          },
      ];

    for (final (name, widget) in [
      ('empty checklist', checklist(0)),
      ('short checklist', checklist(3)),
      ('long checklist', checklist(40)),
      ('stats', stats()),
      ('day', agenda('day')),
      ('upcoming', agenda('upcoming')),
    ]) {
      test('$name passes the phone validator', () {
        final home = widget.homeDocument(now);
        expect((home['blocks']! as List).length, lessThanOrEqualTo(3));
        for (final document in [home, widget.viewDocument(now)]) {
          final parsed = parseHudWireInbound(<String, dynamic>{
            'type': 'ui.render',
            'documentId': document['documentId'],
            'revision': 1,
            'doc': <String, dynamic>{...document, 'revision': 1},
          });
          expect(parsed, isA<UiRenderMessage>());
        }
      });
    }

    test('a widget that missed two refreshes says it is stale', () {
      final widget = stats()..refreshEvery = const Duration(minutes: 5);
      final later = now.add(const Duration(minutes: 11));
      expect(widget.homeDocument(later).toString(), contains('stale 09:30'));
      expect(widget.homeDocument(now).toString(), isNot(contains('stale')));
    });
  });

  test('widgets survive a restart', () {
    final dir = Directory.systemTemp.createTempSync('gateway-store-');
    addTearDown(() => dir.deleteSync(recursive: true));
    final file = File('${dir.path}/widgets.json');
    final store = WidgetStore(file);
    final list = store.obtain('my shopping list widget', WidgetKind.checklist);
    list.items.add(ChecklistItem(list.nextItemId(), 'milk', done: true));
    store.save();

    final again = WidgetStore(file).find('shopping')!;
    expect(again.id, 'shopping-list');
    expect(again.items.single.done, isTrue);
    expect(again.nextItemId(), 'i2');
  });

  test('conversations split on silence and purge by time', () {
    final dir = Directory.systemTemp.createTempSync('gateway-log-');
    addTearDown(() => dir.deleteSync(recursive: true));
    final log = LifeLog(dir);
    final start = DateTime(2026, 3, 10, 9);
    void say(int seconds, String text) =>
        log.add(Utterance(start.add(Duration(seconds: seconds)), text));
    say(0, 'first talk');
    say(600, 'second talk');
    say(620, 'more of it');

    expect(log.conversation().map((u) => u.text), [
      'second talk',
      'more of it',
    ]);
    expect(log.conversation(skip: 1).single.text, 'first talk');
    expect(log.purgeSince(start.add(const Duration(seconds: 500))), 2);
    expect(LifeLog(dir).search('talk').single.text, 'first talk');
  });

  test('a spoken shopping list reaches the glasses and can be edited', () async {
    final glasses = Glasses(WidgetStore(), LifeLog());
    final tools = gatewayTools(glasses);
    final gateway = Gateway(
      glasses: glasses,
      tools: tools,
      backends: {'Hermes': ScriptedBackend(glasses, tools)},
      secret: 'synthetic-token',
      mcpToken: 'synthetic-mcp',
    );
    await gateway.start('127.0.0.1', 0);
    final phone = SimPhone();
    addTearDown(() async {
      await phone.stop();
      await gateway.stop();
    });
    await phone.start([
      SimServer(
        host: '127.0.0.1',
        port: gateway.port,
        secret: 'synthetic-token',
        agents: const ['Hermes'],
      ),
    ]);
    await until(() => glasses.phone?.sliceMode ?? false, 'capabilities');

    String shown() => phone.sink.words.join('\n');
    ChecklistItem item(String name) =>
        findItem(glasses.widgets.find('shopping')!.items, name)!;

    await phone.say(
      'Hey Hermes, create a shopping list widget and add milk, eggs, and ham.',
    );
    await until(() => shown().contains('○ milk'), 'the list');
    expect(shown(), contains('○ ham'));

    await phone.say(
      'Hey Hermes, mark milk and eggs as checked on the shopping list.',
    );
    await until(() => shown().contains('● eggs'), 'checks');
    expect(item('milk').done, isTrue);
    expect(item('ham').done, isFalse);

    await phone.say('Hey Hermes, add rice and bananas.');
    await until(() => shown().contains('rice'), 'the addition');
    await phone.say(
      'Hey Hermes, organize the shopping list by the order I would find them '
      'in Costco.',
    );
    await until(
      () => glasses.widgets.find('shopping')!.items.first.text == 'bananas',
      'aisle order',
    );
  });

  test('MCP and the socket refuse a wrong secret', () async {
    final glasses = Glasses(WidgetStore(), LifeLog());
    final gateway = Gateway(
      glasses: glasses,
      tools: gatewayTools(glasses),
      backends: const {},
      secret: 'synthetic-token',
      mcpToken: 'synthetic-mcp',
    );
    await gateway.start('127.0.0.1', 0);
    addTearDown(gateway.stop);
    final base = 'http://127.0.0.1:${gateway.port}';

    Future<int> post(String token, {String? origin}) async {
      final client = HttpClient();
      addTearDown(() => client.close(force: true));
      final request = await client.postUrl(Uri.parse('$base/mcp'));
      request.headers.set('authorization', 'Bearer $token');
      if (origin != null) request.headers.set('origin', origin);
      request.write('{"jsonrpc":"2.0","id":1,"method":"tools/list"}');
      return (await request.close()).statusCode;
    }

    expect(await post('synthetic-mcp'), 200);
    expect(await post('synthetic-token'), 401);
    expect(await post('synthetic-mcp', origin: 'http://example.invalid'), 401);
    await expectLater(
      WebSocket.connect('ws://127.0.0.1:${gateway.port}/ws'),
      throwsA(isA<WebSocketException>()),
    );
  });
}
