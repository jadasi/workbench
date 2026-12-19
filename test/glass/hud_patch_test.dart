import 'package:even_g2_r1_poc/src/glass/hud_document.dart';
import 'package:even_g2_r1_poc/src/glass/hud_patch.dart';
import 'package:even_g2_r1_poc/src/glass/hud_wire.dart';
import 'package:flutter_test/flutter_test.dart';

HudElementId id(String value) => HudElementId.parse(value);

/// A dashboard-shaped document: one static text, one bound text, one bound
/// stat-like text, and a header, over a nested data model.
HudDocument dashboardDoc() => HudDocument(
  documentId: 'dash',
  dataModel: const {
    'metrics': {'temp': 42, 'label': 'Cabin'},
    'user': {'name': 'Ada'},
  },
  binds: const {'greeting': 'user.name', 'temp': 'metrics.temp'},
  blocks: <HudBlock>[
    HudTextBlock(elementId: id('greeting'), text: 'Ada'),
    HudTextBlock(elementId: id('temp'), text: '42'),
    HudTextBlock(elementId: id('static'), text: 'static text'),
    HudHeaderBlock(elementId: id('header'), title: 'Dashboard'),
  ],
);

HudComponentTextPatch textPatch(String componentId, String text) =>
    HudComponentTextPatch(componentId: componentId, text: text);

HudDataPatch dataPatch(String path, Object? value) =>
    HudDataPatch(path: path, value: value);

HudTextBlock textAt(HudDocument document, String elementId) =>
    document.blocks
        .whereType<HudTextBlock>()
        .firstWhere((block) => block.elementId.value == elementId);

void main() {
  group('component text patches', () {
    test('replace the text and produce one in-place update', () {
      final result = applyHudPatches(
        document: dashboardDoc(),
        patches: [textPatch('static', 'patched')],
      );
      expect(result.warnings, isEmpty);
      expect(result.textUpdates, [
        const HudTextUpdate(elementId: 'static', text: 'patched'),
      ]);
      expect(textAt(result.document, 'static').text, 'patched');
      // Style and emphasis survive the copy.
      expect(textAt(result.document, 'static').style, HudTextStyle.body);
    });

    test('warn unknownComponent for an id the document lacks', () {
      final result = applyHudPatches(
        document: dashboardDoc(),
        patches: [textPatch('ghost', 'x')],
      );
      expect(result.textUpdates, isEmpty);
      expect(result.warnings.single.code,
          HudPatchWarningCode.unknownComponent);
      expect(result.warnings.single.target, 'ghost');
    });

    test('warn unsupportedPatchTarget for a non-text component', () {
      final result = applyHudPatches(
        document: dashboardDoc(),
        patches: [textPatch('header', 'New title')],
      );
      expect(result.textUpdates, isEmpty);
      expect(result.warnings.single.code,
          HudPatchWarningCode.unsupportedPatchTarget);
    });

    test('stamp the supplied revision on the patched document', () {
      final result = applyHudPatches(
        document: dashboardDoc(),
        patches: [textPatch('static', 'x')],
        revision: 7,
      );
      expect(result.document.revision, 7);
    });

    test('keep the original document untouched', () {
      final original = dashboardDoc();
      applyHudPatches(
        document: original,
        patches: [textPatch('static', 'patched')],
      );
      expect(textAt(original, 'static').text, 'static text');
    });
  });

  group('data-model patches', () {
    test('re-resolve every component bound to the path', () {
      final result = applyHudPatches(
        document: dashboardDoc(),
        patches: [dataPatch('user.name', 'Grace')],
      );
      expect(result.warnings, isEmpty);
      expect(result.textUpdates, [
        const HudTextUpdate(elementId: 'greeting', text: 'Grace'),
      ]);
      expect(textAt(result.document, 'greeting').text, 'Grace');
      expect(
        HudDocument.resolveDataModelPath(
          result.document.dataModel,
          'user.name',
        ),
        'Grace',
      );
    });

    test('accept the \$. prefix and format scalars', () {
      final result = applyHudPatches(
        document: dashboardDoc(),
        patches: [dataPatch(r'$.metrics.temp', 43)],
      );
      expect(result.textUpdates, [
        const HudTextUpdate(elementId: 'temp', text: '43'),
      ]);
      expect(textAt(result.document, 'temp').text, '43');
    });

    test('format integral doubles without the trailing .0', () {
      final result = applyHudPatches(
        document: dashboardDoc(),
        patches: [dataPatch('metrics.temp', 42.0)],
      );
      expect(result.textUpdates.single.text, '42');
    });

    test('format booleans and null', () {
      final result = applyHudPatches(
        document: dashboardDoc(),
        patches: [
          dataPatch('metrics.label', true),
          dataPatch('user.name', null),
        ],
      );
      // metrics.label is not bound: invisible update warning only.
      expect(
        result.warnings.map((w) => w.code),
        contains(HudPatchWarningCode.unboundDataPath),
      );
      expect(
        result.textUpdates.singleWhere((u) => u.elementId == 'greeting').text,
        '',
      );
    });

    test('warn unknownDataPath for a path that does not resolve', () {
      final result = applyHudPatches(
        document: dashboardDoc(),
        patches: [dataPatch('metrics.humidity', 10)],
      );
      expect(result.textUpdates, isEmpty);
      expect(result.warnings.single.code, HudPatchWarningCode.unknownDataPath);
      // The data model did not grow a new key.
      expect(
        HudDocument.resolveDataModelPath(
          result.document.dataModel,
          'metrics.humidity',
        ),
        isNull,
      );
    });

    test('warn unboundDataPath when nothing binds the resolved path', () {
      final result = applyHudPatches(
        document: dashboardDoc(),
        patches: [dataPatch('metrics.label', 'Cockpit')],
      );
      expect(result.textUpdates, isEmpty);
      expect(result.warnings.single.code,
          HudPatchWarningCode.unboundDataPath);
      // The data model still updated.
      expect(
        HudDocument.resolveDataModelPath(
          result.document.dataModel,
          'metrics.label',
        ),
        'Cockpit',
      );
    });

    test('never mutate the original data model (copy-on-write)', () {
      final original = dashboardDoc();
      final before = Map<String, Object?>.from(
        original.dataModel!['metrics'] as Map,
      );
      applyHudPatches(
        document: original,
        patches: [dataPatch('metrics.temp', 99)],
      );
      expect(original.dataModel!['metrics'], before);
    });

    test('share untouched siblings of the patched spine', () {
      final original = dashboardDoc();
      final result = applyHudPatches(
        document: original,
        patches: [dataPatch('user.name', 'Grace')],
      );
      // The metrics spine was not on the patched path: same instance.
      expect(
        identical(result.document.dataModel!['metrics'], original.dataModel!['metrics']),
        isTrue,
      );
      // The user map was copied along the spine.
      expect(
        identical(result.document.dataModel!['user'], original.dataModel!['user']),
        isFalse,
      );
      expect(
        (result.document.dataModel!['user'] as Map)['name'],
        'Grace',
      );
    });
  });

  group('mixed patch lists', () {
    test('apply the good patches and warn the bad ones, in order', () {
      final result = applyHudPatches(
        document: dashboardDoc(),
        patches: [
          textPatch('ghost', 'x'),
          textPatch('static', 'patched'),
          dataPatch('nope.deep', 1),
          dataPatch('user.name', 'Grace'),
        ],
      );
      expect(result.warnings, hasLength(2));
      expect(result.textUpdates, hasLength(2));
      expect(textAt(result.document, 'static').text, 'patched');
      expect(textAt(result.document, 'greeting').text, 'Grace');
    });

    test('a later data patch wins over an earlier text patch on a bound '
        'component (the data model owns bound text)', () {
      final result = applyHudPatches(
        document: dashboardDoc(),
        patches: [
          textPatch('greeting', 'direct'),
          dataPatch('user.name', 'Grace'),
        ],
      );
      expect(result.textUpdates.last,
          const HudTextUpdate(elementId: 'greeting', text: 'Grace'));
      expect(textAt(result.document, 'greeting').text, 'Grace');
    });

    test('patches reach nested components inside containers', () {
      final document = HudDocument(
        documentId: 'nested',
        binds: const {'deep': 'a.b'},
        dataModel: const {
          'a': {'b': 'old'},
        },
        blocks: <HudBlock>[
          HudStackBlock(elementId: id('root'), children: <HudBlock>[
            HudRowBlock(
              elementId: id('row'),
              split: HudRowSplit.half,
              children: <HudBlock>[
                HudTextBlock(elementId: id('deep'), text: 'old'),
                HudTextBlock(elementId: id('other'), text: 'other'),
              ],
            ),
          ]),
        ],
      );
      final patched = applyHudPatches(
        document: document,
        patches: [dataPatch('a.b', 'new')],
      );
      final text = patched.textUpdates.single;
      expect(text.elementId, 'deep');
      expect(text.text, 'new');
      // The nested block was replaced, the containers rebuilt around it.
      final stack = patched.document.blocks.single as HudStackBlock;
      final row = stack.children.single as HudRowBlock;
      final deep = row.children
          .whereType<HudTextBlock>()
          .firstWhere((b) => b.elementId.value == 'deep');
      expect(deep.text, 'new');
      expect(
        row.children
            .whereType<HudTextBlock>()
            .firstWhere((b) => b.elementId.value == 'other')
            .text,
        'other',
      );
    });
  });

  group('parsed patches apply end to end', () {
    test('a ui.update envelope drives the applier', () {
      final message = parseHudWireInbound({
        'type': 'ui.update',
        'documentId': 'dash',
        'revision': 3,
        'patches': [
          {'bind': 'metrics.temp', 'value': 44},
        ],
      }) as UiUpdateMessage;
      final result = applyHudPatches(
        document: dashboardDoc(),
        patches: message.patches,
        revision: message.revision,
      );
      expect(result.document.revision, 3);
      expect(result.textUpdates.single.text, '44');
    });
  });
}