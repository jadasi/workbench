// The phone-side shell state (Phase D3 to D5): preferences survive a
// restart, templates are stored app-private and mirrored, and removed
// endpoints are pruned.
import 'dart:convert';
import 'dart:io';

import 'package:even_g2_r1_poc/src/glass/hud_preferences.dart';
import 'package:even_g2_r1_poc/src/glass/hud_template_store.dart';
import 'package:even_g2_r1_poc/src/hud_shell_state.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

final class _Folder {
  bool available = true;
  final Map<String, String> files = <String, String>{};

  HudSharedDocuments get documents => HudSharedDocuments(
    available: () => available,
    read: (name) async => files[name],
    write: (name, content) async => files[name] = content,
  );
}

Map<String, dynamic> params() => <String, dynamic>{
  'type': 'object',
  'properties': <String, dynamic>{
    'title': <String, dynamic>{'type': 'string', 'maxLength': 20},
  },
  'required': <String>['title'],
};

Map<String, dynamic> body() => <String, dynamic>{
  'blocks': <Map<String, dynamic>>[
    <String, dynamic>{
      'id': 'head',
      'type': 'header',
      'props': <String, dynamic>{'title': r'${title}'},
    },
  ],
};

void main() {
  late Directory dir;
  late _Folder folder;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('hud-shell-state');
    folder = _Folder();
    SharedPreferences.setMockInitialValues(<String, Object>{});
  });

  tearDown(() => dir.deleteSync(recursive: true));

  Future<HudShellState> start() async {
    final state = HudShellState();
    await state.initialize(
      directory: dir,
      sharedPreferences: await SharedPreferences.getInstance(),
      shared: folder.documents,
    );
    return state;
  }

  test('preferences persist across a restart', () async {
    final first = await start();
    first.preferences.set(
      'endpoint-1',
      const HudEndpointPreferences(muted: true),
    );
    await first.dispose();
    final second = await start();
    expect(second.preferences.forEndpoint('endpoint-1').muted, isTrue);
    expect(second.preferences.forEndpoint('endpoint-2').muted, isFalse);
    await second.dispose();
  });

  test('a preference change calls the owner to refresh capabilities', () async {
    var refreshed = 0;
    final state = HudShellState(onPreferencesChanged: () => refreshed++);
    await state.initialize(
      directory: dir,
      sharedPreferences: await SharedPreferences.getInstance(),
      shared: folder.documents,
    );
    state.preferences.set('e', const HudEndpointPreferences(muted: true));
    expect(refreshed, 1);
    await state.dispose();
  });

  test('templates persist, mirror, and stay private to their endpoint', () async {
    final first = await start();
    expect(
      first.templates
          .save(
            'endpoint-1',
            name: 'gauge',
            version: 1,
            params: params(),
            body: body(),
          )
          .status,
      'saved',
    );
    await first.dispose();
    expect(folder.files.keys, <String>[hudTemplatesSharedFileName]);
    expect(File('${dir.path}/hud_templates.json').existsSync(), isTrue);

    final second = await start();
    expect(second.templates.ownedBy('endpoint-1').single.name, 'gauge');
    expect(second.templates.ownedBy('endpoint-2'), isEmpty);
    await second.dispose();
  });

  test('startup recovers from the shared mirror when the private copy is gone',
      () async {
    final first = await start();
    first.templates.save(
      'endpoint-1',
      name: 'gauge',
      version: 1,
      params: params(),
      body: body(),
    );
    await first.dispose();
    File('${dir.path}/hud_templates.json').deleteSync();
    final second = await start();
    expect(second.templates.ownedBy('endpoint-1').single.name, 'gauge');
    await second.dispose();
  });

  test('pruning drops templates and preferences of removed endpoints',
      () async {
    final state = await start();
    for (final id in ['endpoint-1', 'endpoint-2']) {
      state.templates.save(
        id,
        name: 'gauge',
        version: 1,
        params: params(),
        body: body(),
      );
      state.preferences.set(id, const HudEndpointPreferences(muted: true));
    }
    state.pruneTo(<String>{'endpoint-2'});
    expect(state.templates.ownedBy('endpoint-1'), isEmpty);
    expect(state.templates.ownedBy('endpoint-2'), hasLength(1));
    expect(state.preferences.forEndpoint('endpoint-1').muted, isFalse);
    expect(state.preferences.forEndpoint('endpoint-2').muted, isTrue);
    await state.dispose();
    final saved = jsonDecode(
      File('${dir.path}/hud_templates.json').readAsStringSync(),
    ) as Map;
    expect((saved['endpoints'] as Map).keys, <String>['endpoint-2']);
  });
}
