// Template persistence (Phase D3) and the candidate export (D5): the
// app-private copy wins, the shared mirror is validated before every use,
// and an invalid shared edit never replaces the last validated copy.
import 'dart:convert';
import 'dart:io';

import 'package:even_g2_r1_poc/src/glass/hud_template.dart';
import 'package:even_g2_r1_poc/src/glass/hud_template_store.dart';
import 'package:flutter_test/flutter_test.dart';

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

final class _Folder {
  bool available = true;
  final Map<String, String> files = <String, String>{};
  bool failWrites = false;

  HudSharedDocuments get documents => HudSharedDocuments(
    available: () => available,
    read: (name) async => files[name],
    write: (name, content) async {
      if (failWrites) {
        throw StateError('write failed');
      }
      files[name] = content;
    },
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

HudTemplatePersistence _persistence(
  HudTemplateRegistry registry,
  _MemoryFile file,
  _Folder? folder,
) => HudTemplatePersistence(
  registry: registry,
  privateFile: file,
  shared: folder?.documents,
);

HudTemplateResult save(
  HudTemplateRegistry registry, {
  String endpoint = 'endpoint-1',
  String name = 'gauge',
  int version = 1,
}) => registry.save(
  endpoint,
  name: name,
  version: version,
  params: params(),
  body: body(),
);

void main() {
  test('a save is written to the private file and the shared mirror', () async {
    final registry = HudTemplateRegistry();
    final file = _MemoryFile();
    final folder = _Folder();
    final store = _persistence(registry, file, folder);
    await store.load();
    expect(save(registry).status, 'saved');
    await store.flush();
    expect(file.text, isNotNull);
    final mirror = folder.files[hudTemplatesSharedFileName]!;
    expect(mirror, file.text);
    final decoded = jsonDecode(mirror) as Map;
    expect(decoded['version'], 1);
    expect((decoded['endpoints'] as Map).keys, <String>['endpoint-1']);
    expect(HudTemplatesSnapshot.parse(mirror), isNotNull);
  });

  test('the mirror holds templates only: no secrets or addresses', () async {
    final registry = HudTemplateRegistry();
    final file = _MemoryFile();
    final folder = _Folder();
    final store = _persistence(registry, file, folder);
    await store.load();
    save(registry);
    await store.flush();
    final text = folder.files[hudTemplatesSharedFileName]!.toLowerCase();
    for (final word in <String>['secret', 'token', 'password', 'authorization']) {
      expect(text, isNot(contains(word)));
    }
    expect(RegExp(r'\d+\.\d+\.\d+\.\d+').hasMatch(text), isFalse);
  });

  test('templates survive a restart from the private file', () async {
    final file = _MemoryFile();
    final first = HudTemplateRegistry();
    final store = _persistence(first, file, null);
    await store.load();
    save(first);
    save(first, endpoint: 'endpoint-2', name: 'other');
    await store.flush();

    final second = HudTemplateRegistry();
    await _persistence(second, file, null).load();
    expect(second.ownedBy('endpoint-1').single.name, 'gauge');
    expect(second.ownedBy('endpoint-2').single.name, 'other');
    expect(second.ownedBy('endpoint-1').single.enabled, isTrue);
  });

  test('restored templates are inert: nothing renders without a session',
      () async {
    final file = _MemoryFile();
    final first = HudTemplateRegistry();
    final store = _persistence(first, file, null);
    await store.load();
    save(first);
    await store.flush();
    var changes = 0;
    final second = HudTemplateRegistry(onChanged: () => changes++);
    await _persistence(second, file, null).load();
    // Loading stores templates; it never raises a render, and the registry
    // has no render path of its own.
    expect(second.lookup('endpoint-1', 'gauge', null), isNotNull);
    expect(changes, 0);
  });

  test('app-private data wins over a different shared copy', () async {
    final file = _MemoryFile();
    final folder = _Folder();
    final writer = HudTemplateRegistry();
    final writerStore = _persistence(writer, file, null);
    await writerStore.load();
    save(writer, name: 'mine');
    await writerStore.flush();

    final other = HudTemplateRegistry();
    final otherFile = _MemoryFile();
    final otherStore = _persistence(other, otherFile, null);
    await otherStore.load();
    save(other, name: 'theirs');
    await otherStore.flush();
    folder.files[hudTemplatesSharedFileName] = otherFile.text!;

    final restored = HudTemplateRegistry();
    final restoredStore = _persistence(restored, file, folder);
    await restoredStore.load();
    expect(restored.ownedBy('endpoint-1').map((t) => t.name), <String>['mine']);
    await restoredStore.syncShared();
    expect(
      (jsonDecode(folder.files[hudTemplatesSharedFileName]!) as Map)['endpoints']
          .toString(),
      contains('mine'),
    );
  });

  test('with no private copy a valid shared copy is recovered', () async {
    final folder = _Folder();
    final seed = HudTemplateRegistry();
    final seedFile = _MemoryFile();
    final seedStore = _persistence(seed, seedFile, null);
    await seedStore.load();
    save(seed);
    await seedStore.flush();
    folder.files[hudTemplatesSharedFileName] = seedFile.text!;

    final registry = HudTemplateRegistry();
    final file = _MemoryFile();
    final store = _persistence(registry, file, folder);
    await store.load();
    expect(registry.ownedBy('endpoint-1').single.name, 'gauge');
    expect(file.text, isNotNull, reason: 'recovery restores the private copy');
  });

  test('an invalid shared file is ignored and never overwritten empty',
      () async {
    final folder = _Folder();
    folder.files[hudTemplatesSharedFileName] = '{"version": 1, "endpoints": {';
    final registry = HudTemplateRegistry();
    final file = _MemoryFile();
    final store = _persistence(registry, file, folder);
    await store.load();
    expect(registry.isEmpty, isTrue);
    await store.syncShared();
    expect(
      folder.files[hudTemplatesSharedFileName],
      '{"version": 1, "endpoints": {',
    );
    // A real template replaces it with a validated document.
    save(registry);
    await store.flush();
    expect(HudTemplatesSnapshot.parse(folder.files[hudTemplatesSharedFileName]!),
        isNotNull);
  });

  test('shared validation rejects partial edits', () {
    expect(HudTemplatesSnapshot.parse('not json'), isNull);
    expect(HudTemplatesSnapshot.parse('{}'), isNull);
    expect(
      HudTemplatesSnapshot.parse('{"version":2,"endpoints":{}}'),
      isNull,
    );
    expect(
      HudTemplatesSnapshot.parse('{"version":1,"endpoints":{},"extra":1}'),
      isNull,
    );
    // A template entry with a bad name invalidates the whole file.
    final bad = jsonEncode(<String, Object?>{
      'version': 1,
      'endpoints': <String, Object?>{
        'e': <Object?>[
          <String, Object?>{
            'name': 'Bad Name',
            'version': 1,
            'params': params(),
            'body': body(),
          },
        ],
      },
    });
    expect(HudTemplatesSnapshot.parse(bad), isNull);
    // More than 32 templates for one endpoint is invalid.
    final many = jsonEncode(<String, Object?>{
      'version': 1,
      'endpoints': <String, Object?>{
        'e': <Object?>[
          for (var i = 0; i < 33; i++)
            <String, Object?>{
              'name': 't$i',
              'version': 1,
              'params': params(),
              'body': body(),
            },
        ],
      },
    });
    expect(HudTemplatesSnapshot.parse(many), isNull);
    expect(
      HudTemplatesSnapshot.parse('x' * (HudTemplatesSnapshot.maxCharacters + 1)),
      isNull,
    );
  });

  test('a loaded template that no longer lints is disabled, not dropped',
      () async {
    final file = _MemoryFile();
    final first = HudTemplateRegistry();
    final store = _persistence(first, file, null);
    await store.load();
    save(first);
    await store.flush();

    final second = HudTemplateRegistry(
      check: (_) => const HudTemplateCheck(error: 'invalid: changed'),
    );
    await _persistence(second, file, null).load();
    final owned = second.ownedBy('endpoint-1').single;
    expect(owned.enabled, isFalse);
    expect(second.lookup('endpoint-1', 'gauge', null), isNotNull);
  });

  test('a failing shared write never blocks the private copy', () async {
    final registry = HudTemplateRegistry();
    final file = _MemoryFile();
    final folder = _Folder()..failWrites = true;
    final store = _persistence(registry, file, folder);
    await store.load();
    save(registry);
    await store.flush();
    expect(file.text, isNotNull);
    expect(folder.files, isEmpty);
  });

  test('syncShared mirrors the private copy when a folder is chosen',
      () async {
    final registry = HudTemplateRegistry();
    final file = _MemoryFile();
    final folder = _Folder()..available = false;
    final store = _persistence(registry, file, folder);
    await store.load();
    save(registry);
    await store.flush();
    expect(folder.files, isEmpty);
    folder.available = true;
    await store.syncShared();
    expect(folder.files[hudTemplatesSharedFileName], file.text);
  });

  test('the file adapter replaces atomically and reads back', () async {
    final dir = await Directory.systemTemp.createTemp('hud-template-test');
    addTearDown(() => dir.delete(recursive: true));
    final adapter = HudPrivateTextFile(File('${dir.path}/sub/templates.json'));
    expect(await adapter.read(), isNull);
    await adapter.write('one');
    await adapter.write('two');
    expect(await adapter.read(), 'two');
    expect(dir.listSync(recursive: true).whereType<File>().length, 1);
  });

  group('candidate export', () {
    test('writes body and params only, to the named file', () async {
      final registry = HudTemplateRegistry();
      final file = _MemoryFile();
      final folder = _Folder();
      final store = _persistence(registry, file, folder);
      await store.load();
      save(registry);
      save(registry, version: 2);
      expect(await store.exportCandidate('gauge'), HudCandidateExportResult.exported);
      final text = folder.files['workbench-template-candidate-gauge.json']!;
      final decoded = jsonDecode(text) as Map;
      expect(decoded['name'], 'gauge');
      expect(decoded['templateVersion'], 2);
      expect(decoded.keys.toSet(), <String>{
        'version',
        'kind',
        'contractRevision',
        'name',
        'templateVersion',
        'params',
        'body',
      });
      expect(decoded['body'], body());
    });

    test('refuses without a folder, an unknown name, or a bad name',
        () async {
      final registry = HudTemplateRegistry();
      final store = _persistence(registry, _MemoryFile(), _Folder()..available = false);
      await store.load();
      save(registry);
      expect(await store.exportCandidate('gauge'), HudCandidateExportResult.noFolder);
      final folder = _Folder();
      final withFolder = _persistence(registry, _MemoryFile(), folder);
      expect(await withFolder.exportCandidate('missing'), HudCandidateExportResult.notFound);
      expect(await withFolder.exportCandidate('../evil'), HudCandidateExportResult.notFound);
      expect(folder.files, isEmpty);
    });

    test('a failing write reports failed', () async {
      final registry = HudTemplateRegistry();
      final folder = _Folder();
      final store = _persistence(registry, _MemoryFile(), folder);
      await store.load();
      save(registry);
      await store.flush();
      folder.failWrites = true;
      expect(await store.exportCandidate('gauge'), HudCandidateExportResult.failed);
    });
  });
}
