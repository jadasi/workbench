/// The gateway against the simulated phone: real protocol, HUD validator,
/// arbiter, and driver on both ends.
library;

import 'dart:convert';
import 'dart:io';

import 'package:even_g2_r1_poc/src/glass/hud_wire.dart';
import 'package:even_g2_r1_poc/src/websocket/speech_sharing.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../tool/gateway/backends.dart';
import '../../tool/gateway/life_log.dart';
import '../../tool/gateway/reminders.dart';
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

  test('a timer set by voice reaches the glasses when it is due', () async {
    final folder = Directory.systemTemp.createTempSync('reminders');
    final file = File('${folder.path}/reminders.json');
    final glasses = Glasses(
      WidgetStore(),
      LifeLog(),
      reminders: ReminderStore(file),
    );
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
      folder.deleteSync(recursive: true);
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

    await phone.say('Hey Hermes, remind me to stretch in 20 minutes');
    await until(() => glasses.reminders.pending.length == 1, 'the reminder');
    expect(
      ReminderStore(file).pending.single.text,
      'stretch',
      reason: 'survives a gateway restart',
    );

    final due = glasses.reminders.pending.single.at;
    await gateway.fireReminders(due.subtract(const Duration(seconds: 5)));
    expect(glasses.reminders.pending, hasLength(1), reason: 'not yet due');
    await gateway.fireReminders(due);
    expect(glasses.reminders.pending, isEmpty);
    await until(
      () => phone.sink.words.join().contains('stretch'),
      'the reminder on the glasses',
    );
  });

  test('speech is shared only when granted, and can be taken back', () async {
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
    List<String> heard() => [
      for (final u in glasses.lifeLog.since(const Duration(hours: 1))) u.text,
    ];

    await phone.say('nothing is shared by default');
    phone.grant(shareSpeech: true);
    await phone.say('the meeting moved to friday');
    await until(() => heard().isNotEmpty, 'the shared segment');
    expect(heard(), ['the meeting moved to friday']);

    await phone.say('Hey Hermes, off the record.');
    expect(phone.preferences.sharingPaused, isTrue);
    await until(
      () => phone.sink.words.join().contains('Off the record'),
      'the notice',
    );
    await phone.say('this stays private');
    await phone.say('Hey Hermes, go back on the record');
    await phone.say('and this is shared again');
    await until(() => heard().length == 2, 'sharing to resume');
    expect(heard().last, 'and this is shared again');

    await phone.say('Hey Hermes, forget the last ten minutes');
    await until(() => heard().isEmpty, 'the purge');
  });

  test('a follow-up needs the grant, an answer, and no wake word', () async {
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
    List<String> items() => [
      for (final i in glasses.widgets.find('shopping')?.items ?? []) i.text,
    ];

    await phone.say('Hey Hermes, make a shopping list and add milk');
    await until(() => shown().contains('○ milk'), 'the list');
    expect(await phone.say('add eggs please'), 'saved (no agent addressed)');

    phone.grant(followUp: true);
    await phone.say('Hey Hermes, add ham');
    await until(() => items().contains('ham'), 'ham');
    await Future<void>.delayed(const Duration(milliseconds: 200));
    expect(await phone.say('add rice'), 'sent to Hermes');
    await until(() => items().contains('rice'), 'the follow-up');
    expect(items(), isNot(contains('eggs')));
  });

  test('the Shopify source feeds a stats widget, from a fake store', () async {
    final shop = await HttpServer.bind('127.0.0.1', 0);
    addTearDown(() => shop.close(force: true));
    final today = DateTime.now().toUtc().toIso8601String();
    shop.listen((request) async {
      expect(request.headers.value('x-shopify-access-token'), 'synthetic');
      request.response.headers.contentType = ContentType.json;
      request.response.write(
        jsonEncode({
          'data': {
            'orders': {
              'pageInfo': {'hasNextPage': false, 'endCursor': null},
              'nodes': [
                for (final amount in ['1200.00', '34.50'])
                  {
                    'createdAt': today,
                    'cancelledAt': null,
                    'displayFulfillmentStatus': 'UNFULFILLED',
                    'currentTotalPriceSet': {
                      'shopMoney': {
                        'amount': amount,
                        'currencyCode': 'USD',
                      },
                    },
                  },
              ],
            },
          },
        }),
      );
      await request.response.close();
    });
    final result = await Process.run(
      'dart',
      ['run', 'tool/gateway/examples/shopify_stats.dart'],
      environment: {
        'SHOPIFY_STORE': 'example.myshopify.com',
        'SHOPIFY_ADMIN_TOKEN': 'synthetic',
        'SHOPIFY_BASE_URL': 'http://127.0.0.1:${shop.port}',
      },
    );
    expect(result.exitCode, 0, reason: '${result.stderr}');
    final metrics =
        (jsonDecode('${result.stdout}') as Map)['metrics'] as List;
    expect(metrics.first['value'], '1,235');
    expect(metrics[1]['value'], '2');
  }, timeout: const Timeout(Duration(minutes: 2)));

  test('local commands match whole utterances only', () {
    expect(parseLocalSpeechCommand('off the record'), isA<OffTheRecord>());
    expect(
      (parseLocalSpeechCommand('delete the last 5 minutes.')! as ForgetRecent)
          .window,
      const Duration(minutes: 5),
    );
    expect(
      (parseLocalSpeechCommand('forget the past hour')! as ForgetRecent).window,
      const Duration(hours: 1),
    );
    for (final other in [
      'remind me to go back on the record store',
      'forget about milk',
      'delete the last item',
    ]) {
      expect(parseLocalSpeechCommand(other), isNull, reason: other);
    }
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
