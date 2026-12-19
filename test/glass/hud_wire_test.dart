import 'package:even_g2_r1_poc/src/glass/hud_document.dart';
import 'package:even_g2_r1_poc/src/glass/hud_wire.dart';
import 'package:flutter_test/flutter_test.dart';

Map<String, dynamic> renderEnvelope({
  String documentId = 'doc-1',
  int revision = 1,
  Map<String, dynamic>? doc,
}) => {
  'type': 'ui.render',
  'documentId': documentId,
  'revision': revision,
  'doc': doc ??
      {
        'documentId': documentId,
        'blocks': [
          {
            'id': 'greeting',
            'type': 'text',
            'props': {'text': 'hello'},
          },
        ],
      },
};

void main() {
  group('parseHudWireInbound', () {
    test('parses ui.render into a versioned message', () {
      final message = parseHudWireInbound(renderEnvelope(revision: 3));
      expect(message, isA<UiRenderMessage>());
      final render = message as UiRenderMessage;
      expect(render.documentId, 'doc-1');
      expect(render.revision, 3);
      expect(render.document.documentId, 'doc-1');
      expect(render.document.blocks, hasLength(1));
    });

    test('parses decision.request like ui.render', () {
      final message = parseHudWireInbound({
        ...renderEnvelope(),
        'type': 'decision.request',
      });
      expect(message, isA<DecisionRequestMessage>());
      final request = message as DecisionRequestMessage;
      expect(request.documentId, 'doc-1');
      expect(request.revision, 1);
    });

    test('parses ui.clear', () {
      final message = parseHudWireInbound({
        'type': 'ui.clear',
        'documentId': 'doc-9',
      });
      expect(message, isA<UiClearMessage>());
      expect((message as UiClearMessage).documentId, 'doc-9');
    });

    test('parses ui.preview without envelope id or revision', () {
      final message = parseHudWireInbound({
        'type': 'ui.preview',
        'doc': {
          'documentId': 'preview-1',
          'blocks': [
            {
              'id': 't',
              'type': 'text',
              'props': {'text': 'preview'},
            },
          ],
        },
      });
      expect(message, isA<UiPreviewMessage>());
      expect((message as UiPreviewMessage).document.documentId, 'preview-1');
    });

    test('returns null for unknown and malformed envelope types', () {
      expect(parseHudWireInbound({'type': 'agent.checkIn'}), isNull);
      expect(parseHudWireInbound({'type': 42}), isNull);
      expect(parseHudWireInbound(<String, dynamic>{}), isNull);
    });

    test('rejects malformed envelopes with machine-readable codes', () {
      expect(
        () => parseHudWireInbound({
          'type': 'ui.render',
          'revision': 1,
          'doc': renderEnvelope()['doc'],
        }),
        throwsA(isA<HudWireException>().having(
          (error) => error.code,
          'code',
          HudWireErrorCode.malformed,
        )),
      );
      expect(
        () => parseHudWireInbound({
          'type': 'ui.render',
          'documentId': 'doc-1',
          'revision': -1,
          'doc': renderEnvelope()['doc'],
        }),
        throwsA(isA<HudWireException>().having(
          (error) => error.code,
          'code',
          HudWireErrorCode.malformed,
        )),
      );
      expect(
        () => parseHudWireInbound({
          'type': 'ui.clear',
        }),
        throwsA(isA<HudWireException>()),
      );
    });

    test('rejects documentId mismatch between envelope and document', () {
      expect(
        () => parseHudWireInbound(
          renderEnvelope(documentId: 'doc-1', revision: 1),
        ),
        returnsNormally,
      );
      expect(
        () => parseHudWireInbound({
          ...renderEnvelope(documentId: 'other-id'),
          'doc': {
            'documentId': 'doc-1',
            'blocks': [
              {
                'id': 't',
                'type': 'text',
                'props': {'text': 'x'},
              },
            ],
          },
        }),
        throwsA(isA<HudWireException>().having(
          (error) => error.code,
          'code',
          HudWireErrorCode.documentIdMismatch,
        )),
      );
    });

    test('rejects document revision that disagrees with the envelope', () {
      expect(
        () => parseHudWireInbound({
          ...renderEnvelope(revision: 4),
          'doc': {
            'documentId': 'doc-1',
            'revision': 5,
            'blocks': [
              {
                'id': 't',
                'type': 'text',
                'props': {'text': 'x'},
              },
            ],
          },
        }),
        throwsA(isA<HudWireException>().having(
          (error) => error.code,
          'code',
          HudWireErrorCode.revisionMismatch,
        )),
      );
    });
  });

  group('ui.update envelope', () {
    Map<String, dynamic> updateEnvelope({
      String documentId = 'doc-1',
      int revision = 2,
      List<Object?> patches = const [
        {'id': 'greeting', 'text': 'hi'},
      ],
    }) => {
      'type': 'ui.update',
      'documentId': documentId,
      'revision': revision,
      'patches': patches,
    };

    test('parses a component text patch', () {
      final message = parseHudWireInbound(updateEnvelope());
      expect(message, isA<UiUpdateMessage>());
      final update = message as UiUpdateMessage;
      expect(update.documentId, 'doc-1');
      expect(update.revision, 2);
      expect(update.patches, hasLength(1));
      final patch = update.patches.single as HudComponentTextPatch;
      expect(patch.componentId, 'greeting');
      expect(patch.text, 'hi');
    });

    test('parses a data-model patch and normalizes the path', () {
      final message = parseHudWireInbound(
        updateEnvelope(patches: [
          {'bind': r'$.metrics.temp', 'value': 42},
        ]),
      );
      final patch = (message as UiUpdateMessage).patches.single
          as HudDataPatch;
      expect(patch.path, r'$.metrics.temp');
      expect(patch.value, 42);
    });

    test('accepts null, string, number and boolean patch values', () {
      final message = parseHudWireInbound(
        updateEnvelope(patches: [
          {'bind': 'a', 'value': null},
          {'bind': 'b', 'value': 's'},
          {'bind': 'c', 'value': 1.5},
          {'bind': 'd', 'value': true},
        ]),
      ) as UiUpdateMessage;
      expect(message.patches, hasLength(4));
    });

    test('requires a patches list', () {
      expect(
        () => parseHudWireInbound({
          'type': 'ui.update',
          'documentId': 'doc-1',
          'revision': 2,
        }),
        throwsA(isA<HudWireException>().having(
          (error) => error.code,
          'code',
          HudWireErrorCode.malformed,
        )),
      );
    });

    test('rejects a patch that mixes component and data fields', () {
      expect(
        () => parseHudWireInbound(
          updateEnvelope(patches: [
            {'id': 'greeting', 'text': 'hi', 'bind': 'a'},
          ]),
        ),
        throwsA(isA<HudWireException>().having(
          (error) => error.code,
          'code',
          HudWireErrorCode.malformed,
        )),
      );
    });

    test('rejects a data patch without a value', () {
      expect(
        () => parseHudWireInbound(
          updateEnvelope(patches: [
            {'bind': 'metrics.temp'},
          ]),
        ),
        throwsA(isA<HudWireException>().having(
          (error) => error.code,
          'code',
          HudWireErrorCode.malformed,
        )),
      );
    });

    test('rejects a non-scalar patch value', () {
      expect(
        () => parseHudWireInbound(
          updateEnvelope(patches: [
            {'bind': 'a', 'value': {'nested': true}},
          ]),
        ),
        throwsA(isA<HudWireException>().having(
          (error) => error.code,
          'code',
          HudWireErrorCode.malformed,
        )),
      );
    });

    test('rejects unknown patch keys', () {
      expect(
        () => parseHudWireInbound(
          updateEnvelope(patches: [
            {'id': 'greeting', 'text': 'hi', 'style': 'title'},
          ]),
        ),
        throwsA(isA<HudWireException>().having(
          (error) => error.code,
          'code',
          HudWireErrorCode.unknownProp,
        )),
      );
    });

    test('rejects a malformed bind path in a data patch', () {
      expect(
        () => parseHudWireInbound(
          updateEnvelope(patches: [
            {'bind': 'user..name', 'value': 'x'},
          ]),
        ),
        throwsA(isA<HudWireException>().having(
          (error) => error.code,
          'code',
          HudWireErrorCode.invalidBind,
        )),
      );
    });
  });

  group('parseHudDocumentJson strictness', () {
    test('rejects unknown document and component fields', () {
      expect(
        () => parseHudDocumentJson({
          'documentId': 'doc-1',
          'blocks': const [],
          'surprise': true,
        }),
        throwsA(isA<HudWireException>().having(
          (error) => error.code,
          'code',
          HudWireErrorCode.unknownProp,
        )),
      );
      expect(
        () => parseHudDocumentJson({
          'documentId': 'doc-1',
          'blocks': [
            {
              'id': 't',
              'type': 'text',
              'props': {'text': 'x', 'colour': 'red'},
            },
          ],
        }),
        throwsA(isA<HudWireException>().having(
          (error) => error.code,
          'code',
          HudWireErrorCode.unknownProp,
        )),
      );
    });

    test('rejects unknown component types', () {
      expect(
        () => parseHudDocumentJson({
          'documentId': 'doc-1',
          'blocks': [
            {
              'id': 't',
              'type': 'carousel',
              'props': <String, dynamic>{},
            },
          ],
        }),
        throwsA(isA<HudWireException>().having(
          (error) => error.code,
          'code',
          HudWireErrorCode.unknownBlockType,
        )),
      );
    });

    test('parses bind on a text component and resolves it from dataModel',
        () {
      final document = parseHudDocumentJson({
        'documentId': 'doc-1',
        'dataModel': {
          'user': {'name': 'Ada'},
        },
        'blocks': [
          {
            'id': 't',
            'type': 'text',
            'props': {'text': 'fallback'},
            'bind': r'$.user.name',
          },
        ],
      });
      expect(document.binds, {'t': 'user.name'});
      final text = document.blocks.single as HudTextBlock;
      expect(text.text, 'Ada');
    });

    test('bound text keeps its static text when the path does not resolve',
        () {
      final document = parseHudDocumentJson({
        'documentId': 'doc-1',
        'dataModel': <String, Object?>{'other': 1},
        'blocks': [
          {
            'id': 't',
            'type': 'text',
            'props': {'text': 'fallback'},
            'bind': 'user.name',
          },
        ],
      });
      expect((document.blocks.single as HudTextBlock).text, 'fallback');
    });

    test('bound text may omit its static text', () {
      final document = parseHudDocumentJson({
        'documentId': 'doc-1',
        'dataModel': {
          'metrics': {'temp': 42},
        },
        'blocks': [
          {
            'id': 't',
            'type': 'text',
            'props': <String, dynamic>{},
            'bind': 'metrics.temp',
          },
        ],
      });
      expect((document.blocks.single as HudTextBlock).text, '42');
    });

    test('text without text or bind is malformed', () {
      expect(
        () => parseHudDocumentJson({
          'documentId': 'doc-1',
          'blocks': [
            {
              'id': 't',
              'type': 'text',
              'props': <String, dynamic>{},
            },
          ],
        }),
        throwsA(isA<HudWireException>().having(
          (error) => error.code,
          'code',
          HudWireErrorCode.malformed,
        )),
      );
    });

    test('rejects bind on a non-text component with invalidBind', () {
      expect(
        () => parseHudDocumentJson({
          'documentId': 'doc-1',
          'blocks': [
            {
              'id': 'h',
              'type': 'header',
              'props': {'title': 'x'},
              'bind': 'title.path',
            },
          ],
        }),
        throwsA(isA<HudWireException>().having(
          (error) => error.code,
          'code',
          HudWireErrorCode.invalidBind,
        )),
      );
    });

    test('rejects malformed bind paths with invalidBind', () {
      for (final bind in ['', 'user..name', 'user name', ' user.name ']) {
        expect(
          () => parseHudDocumentJson({
            'documentId': 'doc-1',
            'blocks': [
              {
                'id': 't',
                'type': 'text',
                'props': {'text': 'x'},
                'bind': bind,
              },
            ],
          }),
          throwsA(isA<HudWireException>().having(
            (error) => error.code,
            'code',
            HudWireErrorCode.invalidBind,
          )),
          reason: 'bind "$bind"',
        );
      }
    });

    test('decision blocks round-trip the agent name', () {
      final document = parseHudDocumentJson({
        'documentId': 'decision-agent',
        'blocks': [
          {
            'id': 'choice',
            'type': 'choice',
            'props': {
              'prompt': 'Proceed?',
              'options': [
                {'optionId': 'yes', 'label': 'Yes'},
                {'optionId': 'no', 'label': 'No'},
              ],
              'decisionId': 'decision-1',
              'agent': 'atlas',
            },
          },
          {
            'id': 'confirm',
            'type': 'confirm',
            'props': {
              'prompt': 'Erase?',
              'risk': 'high',
              'agent': 'hermes',
            },
          },
        ],
      });
      expect((document.blocks[0] as HudChoiceBlock).agent, 'atlas');
      expect((document.blocks[1] as HudConfirmBlock).agent, 'hermes');
      final json = hudDocumentToJson(document);
      final reparsed = parseHudDocumentJson(json);
      expect((reparsed.blocks[0] as HudChoiceBlock).agent, 'atlas');
      expect((reparsed.blocks[1] as HudConfirmBlock).agent, 'hermes');
    });

    test('maps HudDocument.validate failures to invalidDocument', () {
      expect(
        () => parseHudDocumentJson({
          'documentId': 'doc-1',
          'blocks': [
            {
              'id': 't',
              'type': 'text',
              'props': {'text': 'a'},
            },
            {
              'id': 't',
              'type': 'text',
              'props': {'text': 'b'},
            },
          ],
        }),
        throwsA(isA<HudWireException>().having(
          (error) => error.code,
          'code',
          HudWireErrorCode.invalidDocument,
        )),
      );
    });

    test('parses wire enums and rejects unknown values', () {
      final parsed = parseHudDocumentJson({
        'documentId': 'doc-1',
        'priority': 'p0',
        'ttl': 90,
        'nonce': 'n-1',
        'title': 'Title',
        'revision': 7,
        'dataModel': {'user': {'name': 'ada'}},
        'blocks': [
          {
            'id': 's',
            'type': 'status',
            'props': {'label': 'ok', 'state': 'success'},
          },
          {
            'id': 'c',
            'type': 'confirm',
            'props': {'prompt': 'send?', 'risk': 'high', 'stakes': 'irrev'},
          },
        ],
      });
      expect(parsed.priority, HudPriority.p0Interrupt);
      expect(parsed.ttl, const Duration(seconds: 90));
      expect(parsed.nonce, 'n-1');
      expect(parsed.title, 'Title');
      expect(parsed.revision, 7);
      expect(parsed.dataModel, {'user': {'name': 'ada'}});
      final confirm = parsed.blocks[1] as HudConfirmBlock;
      expect(confirm.risk, HudRisk.high);
      expect(confirm.stakes, 'irrev');
      expect(confirm.confirmLabel, 'Confirm');
      expect(confirm.cancelLabel, 'Cancel');

      expect(
        () => parseHudDocumentJson({
          'documentId': 'doc-1',
          'priority': 'p9',
          'blocks': [
            {
              'id': 't',
              'type': 'text',
              'props': {'text': 'x'},
            },
          ],
        }),
        throwsA(isA<HudWireException>()),
      );
    });
  });

  group('hudDocumentToJson round trip', () {
    test('serializes and reparses a document exercising every block type',
        () {
      final document = HudDocument(
        documentId: 'round-trip',
        priority: HudPriority.p1Urgent,
        ttl: const Duration(minutes: 2),
        nonce: 'nonce-1',
        title: 'Every block',
        revision: 12,
        dataModel: const {'k': 'v'},
        blocks: <HudBlock>[
          HudHeaderBlock(
            elementId: HudElementId.parse('header'),
            title: 'Header',
            statusIconIds: ['wifi', 'battery'],
            agent: 'atlas',
          ),
          HudBadgeBlock(
            elementId: HudElementId.parse('badge'),
            count: 3,
          ),
          HudTextBlock(
            elementId: HudElementId.parse('text'),
            text: 'prose',
            style: HudTextStyle.mono,
            emphasis: HudEmphasis.focus,
          ),
          HudKeyValueBlock(
            elementId: HudElementId.parse('kv'),
            entries: [
              HudKeyValueEntry(label: 'host', value: 'phone'),
            ],
          ),
          HudStatusBlock(
            elementId: HudElementId.parse('status'),
            label: 'linked',
            state: HudStatusState.active,
          ),
          HudProgressBlock(
            elementId: HudElementId.parse('progress'),
            fraction: 0.4,
            label: 'sync',
          ),
          HudListBlock(
            elementId: HudElementId.parse('list'),
            items: [
              HudListItem(itemId: HudElementId.parse('item-a'), text: 'A'),
            ],
            selectedItemId: HudElementId.parse('item-a'),
          ),
          HudChoiceBlock(
            elementId: HudElementId.parse('choice'),
            prompt: 'pick',
            options: [
              HudChoiceOption(
                optionId: HudElementId.parse('opt-a'),
                label: 'A',
              ),
              HudChoiceOption(
                optionId: HudElementId.parse('opt-b'),
                label: 'B',
              ),
            ],
            decisionId: 'decision-1',
            ttl: Duration(seconds: 30),
            nonce: 'choice-nonce',
          ),
          HudConfirmBlock(
            elementId: HudElementId.parse('confirm'),
            prompt: 'erase?',
            risk: HudRisk.medium,
            stakes: 'all data',
            decisionId: 'decision-2',
            ttl: Duration(seconds: 45),
            nonce: 'confirm-nonce',
          ),
          HudIconBlock(
            elementId: HudElementId.parse('icon'),
            iconId: 'bell',
          ),
          HudDividerBlock(elementId: HudElementId.parse('divider')),
          HudFooterBlock(
            elementId: HudElementId.parse('footer'),
            hints: [
              HudFooterHint(gesture: 'tap', label: 'select'),
            ],
            source: 'agent',
            freshness: 'live',
          ),
          HudStatBlock(
            elementId: HudElementId.parse('stat'),
            value: '42',
            unit: 'rpm',
            label: 'motor',
            delta: '+2',
            trend: [1, 2, 3],
          ),
          HudSparkBlock(
            elementId: HudElementId.parse('spark'),
            series: [1, 2, 3],
            label: 'trend',
            range: [0, 5],
          ),
          HudLineBlock(
            elementId: HudElementId.parse('line'),
            series: [
              HudLineSeries(name: 'cpu', points: [1, 2]),
            ],
            xLabel: 's',
            yLabel: '%',
          ),
          HudBarBlock(
            elementId: HudElementId.parse('bar'),
            bars: [HudBarEntry(label: 'a', value: 1)],
            orientation: HudBarOrientation.horizontal,
          ),
          HudStackBlock(
            elementId: HudElementId.parse('stack'),
            children: [
              HudTextBlock(
                elementId: HudElementId.parse('stacked'),
                text: 'in stack',
              ),
              HudRowBlock(
                elementId: HudElementId.parse('nested-row'),
                split: HudRowSplit.half,
                children: [
                  HudTextBlock(
                    elementId: HudElementId.parse('nested-rowed'),
                    text: 'in row',
                  ),
                  HudTilesBlock(
                    elementId: HudElementId.parse('nested-tiles'),
                    children: [
                      HudTextBlock(
                        elementId: HudElementId.parse('nested-tiled'),
                        text: 'in tiles',
                      ),
                    ],
                  ),
                ],
              ),
            ],
          ),
          HudCardBlock(
            elementId: HudElementId.parse('card'),
            title: 'card title',
            children: [
              HudTextBlock(
                elementId: HudElementId.parse('carded'),
                text: 'in card',
              ),
            ],
          ),
        ],
      );

      final json = hudDocumentToJson(document);
      final reparsed = parseHudDocumentJson(json);
      expect(hudDocumentToJson(reparsed), json);
      expect(reparsed.documentId, document.documentId);
      expect(reparsed.priority, document.priority);
      expect(reparsed.ttl, document.ttl);
      expect(reparsed.nonce, document.nonce);
      expect(reparsed.title, document.title);
      expect(reparsed.revision, document.revision);
      expect(reparsed.dataModel, document.dataModel);
      expect(reparsed.blocks, hasLength(document.blocks.length));
    });

    test('round-trips bind and the resolved data model', () {
      final document = parseHudDocumentJson({
        'documentId': 'bound',
        'dataModel': {
          'metrics': {'temp': 42},
        },
        'blocks': [
          {
            'id': 't',
            'type': 'text',
            'props': <String, dynamic>{},
            'bind': 'metrics.temp',
          },
        ],
      });
      final json = hudDocumentToJson(document);
      final block = (json['blocks'] as List).single as Map<String, dynamic>;
      expect(block['bind'], 'metrics.temp');
      expect((block['props'] as Map)['text'], '42');

      final reparsed = parseHudDocumentJson(json);
      expect(reparsed.binds, {'t': 'metrics.temp'});
      expect((reparsed.blocks.single as HudTextBlock).text, '42');
      expect(hudDocumentToJson(reparsed), json);
    });
  });

  group('HudRevisionRegistry', () {
    test('accepts the first revision and later ones; drops stale/duplicates',
        () {
      final registry = HudRevisionRegistry();
      expect(registry.checkAndRecord('doc-1', 1), isTrue);
      expect(registry.checkAndRecord('doc-1', 1), isFalse);
      expect(registry.checkAndRecord('doc-1', 0), isFalse);
      expect(registry.checkAndRecord('doc-1', 2), isTrue);
      expect(registry.checkAndRecord('doc-1', 5), isTrue);
      expect(registry.checkAndRecord('doc-1', 3), isFalse);
      expect(registry.lastAppliedRevision('doc-1'), 5);
    });

    test('tracks document ids independently', () {
      final registry = HudRevisionRegistry();
      expect(registry.checkAndRecord('doc-1', 9), isTrue);
      expect(registry.checkAndRecord('doc-2', 1), isTrue);
      expect(registry.checkAndRecord('doc-1', 1), isFalse);
      expect(registry.lastAppliedRevision('doc-2'), 1);
    });

    test('forget resets a document id to a fresh sequence', () {
      final registry = HudRevisionRegistry();
      registry.checkAndRecord('doc-1', 7);
      registry.forget('doc-1');
      expect(registry.lastAppliedRevision('doc-1'), isNull);
      expect(registry.checkAndRecord('doc-1', 1), isTrue);
    });

    test('clear drops all tracked ids', () {
      final registry = HudRevisionRegistry();
      registry.checkAndRecord('doc-1', 7);
      registry.checkAndRecord('doc-2', 3);
      registry.clear();
      expect(registry.lastAppliedRevision('doc-1'), isNull);
      expect(registry.lastAppliedRevision('doc-2'), isNull);
    });

    test('bounds tracked ids, forgetting the oldest past the cap', () {
      final registry = HudRevisionRegistry();
      for (var i = 0; i < HudRevisionRegistry.maximumTrackedDocuments; i++) {
        expect(
          registry.checkAndRecord('doc-$i', 1),
          isTrue,
          reason: 'doc-$i within cap',
        );
      }
      // One past the cap evicts the oldest insertion.
      expect(registry.checkAndRecord('overflow', 1), isTrue);
      expect(registry.lastAppliedRevision('doc-0'), isNull);
      expect(registry.lastAppliedRevision('doc-1'), 1);
      expect(registry.lastAppliedRevision('overflow'), 1);
    });
  });

  group('outbound builders', () {
    test('hudRenderedJson carries status, warnings, and lint', () {
      final json = hudRenderedJson(
        documentId: 'doc-1',
        status: HudRenderStatus.degraded,
        warnings: const ['truncated'],
        lint: const [],
      );
      expect(json['type'], 'ui.rendered');
      expect(json['documentId'], 'doc-1');
      expect(json['status'], 'degraded');
      expect(json['warnings'], ['truncated']);
      expect(json['lint'], isEmpty);
    });

    test('hudPreviewResultJson omits an absent budget', () {
      final withBudget = hudPreviewResultJson(
        png: '/tmp/preview.png',
        budget: const {'litPx': 100},
      );
      expect(withBudget['type'], 'ui.preview.result');
      expect(withBudget['png'], '/tmp/preview.png');
      expect(withBudget['budget'], {'litPx': 100});

      final withoutBudget = hudPreviewResultJson(png: '/tmp/preview.png');
      expect(withoutBudget.containsKey('budget'), isFalse);
    });

    test('decisionResponseJson carries the four pinned fields', () {
      final json = decisionResponseJson(
        decisionId: 'decision-1',
        nonce: 'nonce-1',
        choiceId: 'opt-a',
        confirmed: true,
      );
      expect(json['type'], 'decision.response');
      expect(json['decisionId'], 'decision-1');
      expect(json['nonce'], 'nonce-1');
      expect(json['choiceId'], 'opt-a');
      expect(json['confirmed'], isTrue);
    });
  });
}
