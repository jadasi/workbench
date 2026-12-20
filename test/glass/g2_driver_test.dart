import 'dart:typed_data';

import 'package:even_g2_r1_poc/src/glass/g2_driver.dart';
import 'package:even_g2_r1_poc/src/glass/g2_page_plan.dart';
import 'package:even_g2_r1_poc/src/glass/glass_capabilities.dart';
import 'package:even_g2_r1_poc/src/glass/glass_driver.dart';
import 'package:even_g2_r1_poc/src/glass/glass_gesture.dart';
import 'package:even_g2_r1_poc/src/glass/hud_compiler.dart';
import 'package:even_g2_r1_poc/src/glass/hud_document.dart';
import 'package:even_g2_r1_poc/src/glass/page_layout.dart';
import 'package:even_g2_r1_poc/src/protocol/g2_protocol.dart';
import 'package:flutter_test/flutter_test.dart';

/// Records every sink call; can be made to throw to simulate transport
/// failures.
final class _FakeSink implements G2PageSink {
  final List<G2SinkPage> pages = <G2SinkPage>[];
  final List<(G2PagePlan, List<Uint8List>)> plans =
      <(G2PagePlan, List<Uint8List>)>[];

  @override
  Future<void> showPlan(G2PagePlan plan, List<Uint8List> bitmaps) async {
    final error = failure;
    if (error != null) {
      throw error;
    }
    plans.add((plan, bitmaps));
  }
  final List<G2SinkImage> images = <G2SinkImage>[];
  int clears = 0;
  Object? failure;

  @override
  Future<void> showPage(G2SinkPage page) async {
    final error = failure;
    if (error != null) {
      throw error;
    }
    pages.add(page);
  }

  @override
  Future<void> showImage(G2SinkImage image) async {
    final error = failure;
    if (error != null) {
      throw error;
    }
    images.add(image);
  }

  @override
  Future<void> clearPage() async {
    final error = failure;
    if (error != null) {
      throw error;
    }
    clears += 1;
  }
}

const String _holder = 'arbiter-test';

/// Lets pending microtasks (broadcast event delivery) settle.
Future<void> pump() => Future<void>.delayed(Duration.zero);

LayoutElement element(
  String id, {
  required LayoutElementKind kind,
  int column = 0,
  int row = 0,
  int columnSpan = 48,
  int rowSpan = 1,
  String? text,
  List<LayoutSubRow> subRows = const <LayoutSubRow>[],
  int pageIndex = 0,
}) {
  return LayoutElement(
    elementId: id,
    kind: kind,
    rect: CellRect(
      column: column,
      row: row,
      columnSpan: columnSpan,
      rowSpan: rowSpan,
    ),
    pageIndex: pageIndex,
    text: text,
    subRows: subRows,
  );
}

PageLayout page({
  required List<LayoutElement> elements,
  int pageCount = 1,
  List<GestureBinding> bindings = const <GestureBinding>[],
  String? footerText,
  String? focusElementId,
}) {
  return PageLayout(
    layoutId: 'layout-1',
    documentId: 'doc-1',
    metrics: g2DriverProfile.metrics,
    pageCount: pageCount,
    elements: elements,
    bindings: bindings,
    focusElementId: focusElementId,
    footerText: footerText,
  );
}

void main() {
  late _FakeSink sink;
  late G2GlassDriver driver;
  late DateTime clock;
  late List<GlassEvent> events;

  /// Connected driver with a granted lease held by [_holder].
  Future<GlassLease> connected() async {
    final result = await driver.acquireLease(
      holderId: _holder,
      duration: const Duration(seconds: 30),
    );
    return result.lease!;
  }

  setUp(() async {
    sink = _FakeSink();
    clock = DateTime.utc(2026, 1, 1, 12);
    driver = G2GlassDriver(sink: sink, clock: () => clock);
    events = <GlassEvent>[];
    driver.events.listen(events.add);
    await driver.connect(const GlassTarget(driverId: 'g2'));
  });

  tearDown(() async {
    await driver.dispose();
  });

  group('profile', () {
    test('is the calibrated 48x9 G2 grid', () {
      expect(g2DriverProfile.deviceId, 'g2');
      expect(g2DriverProfile.metrics.columnCount, 48);
      expect(g2DriverProfile.metrics.rowCount, 9);
      expect(g2DriverProfile.cellWidthPixels, 12);
      expect(g2DriverProfile.cellHeightPixels, 32);
    });

    test('declares the proven G2 capability set', () {
      final capabilities = g2DriverProfile.capabilities;
      expect(capabilities.textPages, isTrue);
      expect(capabilities.bitmaps, isTrue);
      expect(capabilities.listContainers, isFalse);
      expect(capabilities.choiceGestures, isTrue);
      // Hold is reserved for a future menu (owner, 2026-12-20): swipe moves
      // focus and two swipes arm high risk.
      expect(capabilities.holdGestures, isFalse);
      expect(capabilities.paging, isTrue);
      expect(capabilities.color, isFalse);
      expect(capabilities.leaseEnforcement, isTrue);
      expect(capabilities.positionalInput, isFalse);
      expect(capabilities.inPlaceTextUpdate, isTrue);
      expect(capabilities.inPlaceImageUpdate, isTrue);
    });
  });

  group('lifecycle', () {
    test('connect emits connecting then connected', () async {
      expect(
        events.whereType<GlassConnectionEvent>().map((e) => e.state),
        containsAllInOrder(<GlassConnectionState>[
          GlassConnectionState.connecting,
          GlassConnectionState.connected,
        ]),
      );
      expect(driver.state, GlassConnectionState.connected);
      expect(driver.driverId, 'g2');
    });

    test('setConnectionState forwards wrapper link changes', () async {
      await driver.setConnectionState(
        GlassConnectionState.error,
        message: 'link lost',
      );
      expect(driver.state, GlassConnectionState.error);
      expect(
        events.last,
        isA<GlassConnectionEvent>()
            .having((e) => e.state, 'state', GlassConnectionState.error)
            .having((e) => e.message, 'message', 'link lost'),
      );
    });

    test('disconnect clears the rendered layout', () async {
      final lease = await connected();
      await driver.renderPage(
        page(elements: <LayoutElement>[
          element('t', kind: LayoutElementKind.text, text: 'hello'),
        ]),
        leaseId: lease.leaseId,
      );
      expect(driver.currentLayout, isNotNull);
      await driver.disconnect();
      expect(driver.state, GlassConnectionState.disconnected);
      expect(driver.currentLayout, isNull);
      expect(driver.visiblePageIndex, 0);
    });
  });

  group('lease', () {
    test('acquire grants and emits', () async {
      final result = await driver.acquireLease(
        holderId: _holder,
        duration: const Duration(seconds: 30),
      );
      expect(result.status, GlassLeaseStatus.granted);
      expect(result.lease, isNotNull);
      expect(result.lease!.leaseId, 'g2-lease-1');
      expect(events.last, isA<GlassLeaseEvent>());
    });

    test('same holder re-acquiring renews', () async {
      await connected();
      final result = await driver.acquireLease(
        holderId: _holder,
        duration: const Duration(seconds: 30),
      );
      expect(result.status, GlassLeaseStatus.renewed);
    });

    test('other holder is rejected while a lease is held', () async {
      await connected();
      final result = await driver.acquireLease(
        holderId: 'other',
        duration: const Duration(seconds: 30),
      );
      expect(result.status, GlassLeaseStatus.rejectedHeldByOther);
    });

    test('renew validates holder and id', () async {
      final lease = await connected();
      final wrongHolder = await driver.renewLease(lease.leaseId, 'other');
      expect(wrongHolder.status, GlassLeaseStatus.rejectedHeldByOther);
      final unknown = await driver.renewLease('g2-lease-99', _holder);
      expect(unknown.status, GlassLeaseStatus.notFound);
      final renewed = await driver.renewLease(lease.leaseId, _holder);
      expect(renewed.status, GlassLeaseStatus.renewed);
      expect(renewed.lease!.expiresAt, clock.add(const Duration(seconds: 30)));
    });

    test('renewing an expired lease reports expiry', () async {
      final lease = await connected();
      clock = clock.add(const Duration(seconds: 31));
      final result = await driver.renewLease(lease.leaseId, _holder);
      expect(result.status, GlassLeaseStatus.expired);
      expect(
        events.last,
        isA<GlassLeaseEvent>()
            .having((e) => e.status, 'status', GlassLeaseStatus.expired),
      );
    });

    test('release clears the lease and emits', () async {
      final lease = await connected();
      final result = await driver.releaseLease(lease.leaseId, _holder);
      expect(result.status, GlassLeaseStatus.released);
      final missing = await driver.renewLease(lease.leaseId, _holder);
      expect(missing.status, GlassLeaseStatus.notFound);
    });

    test('page operations without a held lease are rejected', () async {
      final result = await driver.renderPage(
        page(elements: <LayoutElement>[]),
      );
      expect(result.status, GlassOperationStatus.rejectedNoLease);
      expect(sink.pages, isEmpty);
    });

    test('operations on an expired lease are rejected', () async {
      final lease = await connected();
      clock = clock.add(const Duration(seconds: 31));
      final result = await driver.renderPage(
        page(elements: <LayoutElement>[
          element('t', kind: LayoutElementKind.text, text: 'hello'),
        ]),
        leaseId: lease.leaseId,
      );
      expect(result.status, GlassOperationStatus.rejectedLeaseExpired);
      expect(sink.pages, isEmpty);
    });
  });

  group('renderPage', () {
    test('renders a single text element', () async {
      final lease = await connected();
      final result = await driver.renderPage(
        page(elements: <LayoutElement>[
          element('t', kind: LayoutElementKind.text, text: 'hello'),
        ]),
        leaseId: lease.leaseId,
      );
      expect(result.status, GlassOperationStatus.applied);
      expect(sink.pages.single.text, 'hello');
      expect(sink.pages.single.pageIndex, 0);
      expect(sink.pages.single.pageCount, 1);
      expect(driver.currentLayout, isNotNull);
      expect(driver.visiblePageIndex, 0);
    });

    test('stacks elements top-down with blank-row gaps', () async {
      final lease = await connected();
      await driver.renderPage(
        page(elements: <LayoutElement>[
          element('a', kind: LayoutElementKind.text, row: 0, text: 'alpha'),
          element('b', kind: LayoutElementKind.text, row: 2, text: 'beta'),
        ]),
        leaseId: lease.leaseId,
      );
      expect(sink.pages.single.text, 'alpha\n\nbeta');
    });

    test('marks selected rows and indents unselected ones', () async {
      final lease = await connected();
      await driver.renderPage(
        page(
          elements: <LayoutElement>[
            element(
              'c',
              kind: LayoutElementKind.choice,
              row: 0,
              rowSpan: 2,
              subRows: const <LayoutSubRow>[
                LayoutSubRow(itemId: 'yes', label: 'Yes', selected: true),
                LayoutSubRow(itemId: 'no', label: 'No'),
              ],
            ),
          ],
        ),
        leaseId: lease.leaseId,
      );
      expect(sink.pages.single.text, '▶ Yes\n  No');
    });

    test('renders key/value rows with values and bare labels', () async {
      final lease = await connected();
      await driver.renderPage(
        page(
          elements: <LayoutElement>[
            element(
              'kv',
              kind: LayoutElementKind.keyValues,
              row: 0,
              rowSpan: 2,
              subRows: const <LayoutSubRow>[
                LayoutSubRow(itemId: 'cpu', label: 'CPU', value: '42%'),
                LayoutSubRow(itemId: 'mem', label: 'MEM'),
              ],
            ),
          ],
        ),
        leaseId: lease.leaseId,
      );
      expect(sink.pages.single.text, 'CPU: 42%\nMEM');
    });

    test('anchors the footer text on the last row', () async {
      final lease = await connected();
      await driver.renderPage(
        page(
          elements: <LayoutElement>[
            element('t', kind: LayoutElementKind.text, row: 0, text: 'body'),
          ],
          footerText: 'Session',
        ),
        leaseId: lease.leaseId,
      );
      final lines = sink.pages.single.text.split('\n');
      expect(lines.first, 'body');
      expect(lines.last, 'Session');
    });

    test('sanitizes firmware-unsupported glyphs to spaces', () async {
      final lease = await connected();
      await driver.renderPage(
        page(elements: <LayoutElement>[
          element(
            't',
            kind: LayoutElementKind.text,
            row: 0,
            text: 'café ✓',
          ),
        ]),
        leaseId: lease.leaseId,
      );
      expect(sink.pages.single.text, 'caf   ');
    });

    test('degrades content past the 9-row budget', () async {
      final lease = await connected();
      final elements = <LayoutElement>[
        for (var row = 0; row < 12; row++)
          element(
            't$row',
            kind: LayoutElementKind.text,
            row: row,
            text: 'row $row',
          ),
      ];
      await driver.renderPage(page(elements: elements), leaseId: lease.leaseId);
      final lines = sink.pages.single.text.split('\n');
      expect(lines.length, 9);
      expect(lines.first, 'row 0');
      expect(lines.last, 'row 8');
    });

    test('renders page 0 of a multi-page layout with the indicator', () async {
      final lease = await connected();
      await driver.renderPage(
        page(
          pageCount: 3,
          elements: <LayoutElement>[
            element('a', kind: LayoutElementKind.text, row: 0, text: 'p0'),
            element(
              'b',
              kind: LayoutElementKind.text,
              row: 0,
              text: 'p1',
              pageIndex: 1,
            ),
          ],
        ),
        leaseId: lease.leaseId,
      );
      expect(sink.pages.single.text, 'p0');
      expect(sink.pages.single.pageCount, 3);
    });

    test('fails when the driver is not connected', () async {
      final lease = await connected();
      await driver.setConnectionState(GlassConnectionState.error);
      final result = await driver.renderPage(
        page(elements: <LayoutElement>[
          element('t', kind: LayoutElementKind.text, text: 'hello'),
        ]),
        leaseId: lease.leaseId,
      );
      expect(result.status, GlassOperationStatus.failed);
      expect(sink.pages, isEmpty);
    });

    test('maps sink failures to failed', () async {
      final lease = await connected();
      sink.failure = StateError('ble write stalled');
      final result = await driver.renderPage(
        page(elements: <LayoutElement>[
          element('t', kind: LayoutElementKind.text, text: 'hello'),
        ]),
        leaseId: lease.leaseId,
      );
      expect(result.status, GlassOperationStatus.failed);
      expect(result.reason, contains('ble write stalled'));
    });
  });

  group('showPage', () {
    test('selects another page without recompiling', () async {
      final lease = await connected();
      await driver.renderPage(
        page(
          pageCount: 2,
          elements: <LayoutElement>[
            element('a', kind: LayoutElementKind.text, row: 0, text: 'p0'),
            element(
              'b',
              kind: LayoutElementKind.text,
              row: 0,
              text: 'p1',
              pageIndex: 1,
            ),
          ],
        ),
        leaseId: lease.leaseId,
      );
      final result = await driver.showPage(1, leaseId: lease.leaseId);
      expect(result.status, GlassOperationStatus.applied);
      expect(driver.visiblePageIndex, 1);
      expect(sink.pages.last.text, 'p1');
      expect(sink.pages.last.pageIndex, 1);
      expect(sink.pages.last.pageCount, 2);
    });

    test('out-of-range pages are a no-op success', () async {
      final lease = await connected();
      await driver.renderPage(
        page(elements: <LayoutElement>[
          element('a', kind: LayoutElementKind.text, row: 0, text: 'p0'),
        ]),
        leaseId: lease.leaseId,
      );
      final before = sink.pages.length;
      final result = await driver.showPage(5, leaseId: lease.leaseId);
      expect(result.status, GlassOperationStatus.applied);
      expect(driver.visiblePageIndex, 0);
      expect(sink.pages.length, before);
    });

    test('without a rendered layout the page is unknown', () async {
      final lease = await connected();
      final result = await driver.showPage(0, leaseId: lease.leaseId);
      expect(result.status, GlassOperationStatus.rejectedUnknownElement);
    });
  });

  group('updateText', () {
    Future<GlassOperationResult> update(
      GlassLease lease,
      String elementId,
      String text,
    ) {
      return driver.updateText(elementId, text, leaseId: lease.leaseId);
    }

    test('fits the rect and re-sends the page in place', () async {
      final lease = await connected();
      await driver.renderPage(
        page(elements: <LayoutElement>[
          element(
            'stat',
            kind: LayoutElementKind.stat,
            row: 0,
            columnSpan: 24,
            text: '41%',
          ),
          element('note', kind: LayoutElementKind.text, row: 1, text: 'calm'),
        ]),
        leaseId: lease.leaseId,
      );
      final result = await update(lease, 'stat', '42%');
      expect(result.status, GlassOperationStatus.appliedInPlace);
      expect(sink.pages.last.text, '42%\ncalm');
      // The layout copy advanced; the untouched element survives.
      expect(driver.currentLayout!.elementById('stat')!.text, '42%');
      expect(driver.currentLayout!.elementById('note')!.text, 'calm');
    });

    test('rejects text needing more rows than the rect allows', () async {
      final lease = await connected();
      await driver.renderPage(
        page(elements: <LayoutElement>[
          element('t', kind: LayoutElementKind.text, rowSpan: 2, text: 'a\nb'),
        ]),
        leaseId: lease.leaseId,
      );
      final before = sink.pages.length;
      final result = await update(lease, 't', 'a\nb\nc');
      expect(result.status, GlassOperationStatus.rejectedTooLarge);
      expect(sink.pages.length, before);
    });

    test('rejects lines wider than the element rect', () async {
      final lease = await connected();
      await driver.renderPage(
        page(elements: <LayoutElement>[
          element('t', kind: LayoutElementKind.text, columnSpan: 5, text: 'abc'),
        ]),
        leaseId: lease.leaseId,
      );
      final result = await update(lease, 't', 'abcdef');
      expect(result.status, GlassOperationStatus.rejectedTooLarge);
    });

    test('unknown element and missing layout are rejected', () async {
      final lease = await connected();
      final noLayout = await update(lease, 'ghost', 'x');
      expect(noLayout.status, GlassOperationStatus.rejectedUnknownElement);
      await driver.renderPage(
        page(elements: <LayoutElement>[
          element('t', kind: LayoutElementKind.text, text: 'a'),
        ]),
        leaseId: lease.leaseId,
      );
      final unknown = await update(lease, 'ghost', 'x');
      expect(unknown.status, GlassOperationStatus.rejectedUnknownElement);
    });

    test('without a lease the update is rejected', () async {
      final result = await driver.updateText('t', 'x');
      expect(result.status, GlassOperationStatus.rejectedNoLease);
    });
  });

  group('updateImage', () {
    GlassImageData raster(int width, int height) => GlassImageData(
      width: width,
      height: height,
      grayscale: Uint8List(width * height),
    );

    test('fits the rect and blits at the rect pixel origin', () async {
      final lease = await connected();
      await driver.renderPage(
        page(elements: <LayoutElement>[
          element(
            'fig',
            kind: LayoutElementKind.image,
            column: 4,
            row: 2,
            columnSpan: 24,
            rowSpan: 4,
          ),
        ]),
        leaseId: lease.leaseId,
      );
      final image = raster(288, 128);
      final result = await driver.updateImage(
        'fig',
        image,
        leaseId: lease.leaseId,
      );
      expect(result.status, GlassOperationStatus.appliedInPlace);
      final blit = sink.images.single;
      expect(blit.elementId, 'fig');
      expect(blit.xPixels, 4 * 12);
      expect(blit.yPixels, 2 * 32);
      expect(blit.image, same(image));
    });

    test('rejects rasters larger than the element rect', () async {
      final lease = await connected();
      await driver.renderPage(
        page(elements: <LayoutElement>[
          element(
            'fig',
            kind: LayoutElementKind.image,
            columnSpan: 12,
            rowSpan: 2,
          ),
        ]),
        leaseId: lease.leaseId,
      );
      // 12 cells * 12 px = 144 px wide, 2 * 32 = 64 px tall.
      final result = await driver.updateImage(
        'fig',
        raster(145, 32),
        leaseId: lease.leaseId,
      );
      expect(result.status, GlassOperationStatus.rejectedTooLarge);
      expect(sink.images, isEmpty);
    });

    test('unknown element is rejected', () async {
      final lease = await connected();
      await driver.renderPage(
        page(elements: <LayoutElement>[
          element('t', kind: LayoutElementKind.text, text: 'a'),
        ]),
        leaseId: lease.leaseId,
      );
      final result = await driver.updateImage(
        'ghost',
        raster(24, 32),
        leaseId: lease.leaseId,
      );
      expect(result.status, GlassOperationStatus.rejectedUnknownElement);
    });
  });

  group('clearPage', () {
    test('clears the sink and the rendered layout', () async {
      final lease = await connected();
      await driver.renderPage(
        page(elements: <LayoutElement>[
          element('t', kind: LayoutElementKind.text, text: 'hello'),
        ]),
        leaseId: lease.leaseId,
      );
      final result = await driver.clearPage(leaseId: lease.leaseId);
      expect(result.status, GlassOperationStatus.applied);
      expect(sink.clears, 1);
      expect(driver.currentLayout, isNull);
      expect(driver.visiblePageIndex, 0);
    });

    test('maps sink failures to failed', () async {
      final lease = await connected();
      sink.failure = StateError('exit refused');
      final result = await driver.clearPage(leaseId: lease.leaseId);
      expect(result.status, GlassOperationStatus.failed);
    });
  });

  group('gesture translation', () {
    List<GlassGestureEvent> gestures() =>
        events.whereType<GlassGestureEvent>().toList(growable: false);

    test('temple taps normalize with the temple surface', () async {
      expect(
        driver.handleGesture(
          const G2GestureEvent(type: 0, source: 1, name: 'single_tap'),
        ),
        isTrue,
      );
      expect(
        driver.handleGesture(
          const G2GestureEvent(type: 3, source: 0, name: 'double_tap'),
        ),
        isTrue,
      );
      expect(
        driver.handleGesture(
          const G2GestureEvent(type: 9, source: 1, name: 'hold_start'),
        ),
        isTrue,
      );
      await pump();
      expect(
        gestures().map((e) => e.gesture.kind),
        <GestureKind>[
          GestureKind.singleTap,
          GestureKind.doubleTap,
          GestureKind.longPress,
        ],
      );
      expect(
        gestures().every((e) => e.gesture.surface == InputSurface.glassTemple),
        isTrue,
      );
    });

    test('Tri-Sync source 2 attributes to the paired ring', () async {
      driver.handleGesture(
        const G2GestureEvent(type: 1, source: 2, name: 'swipe_up'),
      );
      await pump();
      expect(gestures().single.gesture.surface, InputSurface.pairedRing);
      expect(gestures().single.gesture.kind, GestureKind.swipeUp);
    });

    test('preserves raw type and name for logging', () async {
      driver.handleGesture(
        const G2GestureEvent(type: 2, source: 1, name: 'swipe_down'),
      );
      await pump();
      final event = gestures().single;
      expect(event.gesture.rawType, 2);
      expect(event.gesture.rawName, 'swipe_down');
    });

    test('lifecycle notifications are consumed without emitting', () async {
      for (var type = 4; type <= 7; type++) {
        expect(
          driver.handleGesture(
            G2GestureEvent(type: type, source: 1, name: 'lifecycle_$type'),
          ),
          isTrue,
        );
      }
      await pump();
      expect(gestures(), isEmpty);
    });

    test('unrecognized codes are not consumed and never emitted', () async {
      // hold_release (10) must not surface as a second gesture.
      expect(
        driver.handleGesture(
          const G2GestureEvent(type: 10, source: 1, name: 'hold_release'),
        ),
        isFalse,
      );
      expect(
        driver.handleGesture(
          const G2GestureEvent(type: 99, source: 1, name: 'future_code'),
        ),
        isFalse,
      );
      await pump();
      expect(gestures(), isEmpty);
    });

    test('resolves targets and actions against the rendered layout', () async {
      final lease = await connected();
      await driver.renderPage(
        page(
          elements: <LayoutElement>[
            element(
              'c',
              kind: LayoutElementKind.choice,
              rowSpan: 2,
              subRows: const <LayoutSubRow>[
                LayoutSubRow(itemId: 'yes', label: 'Yes'),
              ],
            ),
          ],
          bindings: const <GestureBinding>[
            GestureBinding(
              kind: GestureKind.singleTap,
              action: LayoutAction.selectFocused,
              targetElementId: 'c',
            ),
          ],
          focusElementId: 'c',
        ),
        leaseId: lease.leaseId,
      );
      driver.handleGesture(
        const G2GestureEvent(type: 0, source: 1, name: 'single_tap'),
      );
      await pump();
      final event = gestures().single;
      expect(event.targetElementId, 'c');
      expect(event.action, LayoutAction.selectFocused);
      expect(event.gesture.targetElementId, 'c');
    });

    test('gestures without a rendered layout resolve to nothing', () async {
      driver.handleGesture(
        const G2GestureEvent(type: 0, source: 1, name: 'single_tap'),
      );
      await pump();
      final event = gestures().single;
      expect(event.targetElementId, isNull);
      expect(event.action, LayoutAction.none);
    });
  });

  group('battery', () {
    test('emits on change only', () async {
      driver.handleBatteryStatus(const G2BatteryStatus(level: 55));
      driver.handleBatteryStatus(const G2BatteryStatus(level: 55));
      await pump();
      expect(events.whereType<GlassBatteryEvent>().length, 1);
      driver.handleBatteryStatus(const G2BatteryStatus(level: 54));
      await pump();
      expect(events.whereType<GlassBatteryEvent>().length, 2);
      driver.handleBatteryStatus(
        const G2BatteryStatus(level: 54, charging: true),
      );
      await pump();
      expect(events.whereType<GlassBatteryEvent>().length, 3);
      final last = events.whereType<GlassBatteryEvent>().last;
      expect(last.level, 54);
      expect(last.charging, isTrue);
    });
  });

  group('compiler integration', () {
    test('raster-figure devices send figure pages as a container plan',
        () async {
      // C2: with rasterFigures on, a page holding figures goes to the sink
      // as text + image containers (one bitmap per image); text pages keep
      // the full-page text surface.
      final rasterProfile = GlassDeviceProfile(
        deviceId: g2DriverProfile.deviceId,
        displayName: g2DriverProfile.displayName,
        metrics: g2DriverProfile.metrics,
        cellWidthPixels: g2DriverProfile.cellWidthPixels,
        cellHeightPixels: g2DriverProfile.cellHeightPixels,
        capabilities: const GlassCapabilities(
          textPages: true,
          bitmaps: true,
          choiceGestures: true,
          holdGestures: true,
          paging: true,
          leaseEnforcement: true,
          inPlaceTextUpdate: true,
          inPlaceImageUpdate: true,
          titleFooterRow: true,
          rasterFigures: true,
        ),
      );
      final rasterSink = _FakeSink();
      final rasterDriver = G2GlassDriver(
        sink: rasterSink,
        profile: rasterProfile,
        clock: () => clock,
      );
      await rasterDriver.connect(const GlassTarget(driverId: 'g2'));
      final lease = (await rasterDriver.acquireLease(
        holderId: 'test',
        duration: const Duration(minutes: 1),
      )).lease!;
      final compiler = HudCompiler(profile: rasterProfile);
      final figures = compiler.compile(
        HudDocument(
          documentId: 'figs',
          title: 'Host',
          blocks: <HudBlock>[
            HudStatBlock(
              elementId: HudElementId.parse('cpu'),
              label: 'CPU',
              value: '42',
              unit: '%',
              trend: const <double>[20, 35, 30, 45],
            ),
            HudTextBlock(
              elementId: HudElementId.parse('note'),
              text: 'all systems nominal',
            ),
          ],
        ),
        now: clock,
      );
      final result = await rasterDriver.renderPage(
        figures,
        leaseId: lease.leaseId,
      );
      expect(result.status, GlassOperationStatus.applied);
      expect(rasterSink.pages, isEmpty);
      final (plan, bitmaps) = rasterSink.plans.single;
      expect(bitmaps, hasLength(plan.images.length));
      for (var i = 0; i < bitmaps.length; i++) {
        final meta = G2Bitmap.validateG2Image(bitmaps[i]);
        expect(meta.width, plan.images[i].container.width);
        expect(meta.height, plan.images[i].container.height);
      }

      final text = compiler.compile(
        HudDocument(
          documentId: 'words',
          blocks: <HudBlock>[
            HudTextBlock(elementId: HudElementId.parse('t'), text: 'hi'),
          ],
        ),
        now: clock,
      );
      await rasterDriver.renderPage(text, leaseId: lease.leaseId);
      expect(rasterSink.pages, hasLength(1));
      expect(rasterSink.plans, hasLength(1));
      await rasterDriver.dispose();
    });

    test('the title footer row never hides a content line', () async {
      // Regression (C1 hardware, build 212): the compiler used all nine
      // rows while the driver kept the last one for the title, so the last
      // line of every page disappeared under it.
      final lease = await connected();
      final document = HudDocument(
        documentId: 'doc-paged',
        title: 'Log',
        blocks: <HudBlock>[
          for (var i = 0; i < 20; i++)
            HudTextBlock(
              elementId: HudElementId.parse('line-$i'),
              text: 'log line $i',
            ),
        ],
      );
      final layout = HudCompiler(profile: g2DriverProfile).compile(
        document,
        now: clock,
      );
      expect(layout.pageCount, greaterThan(1));
      await driver.renderPage(layout, leaseId: lease.leaseId);
      for (var page = 1; page < layout.pageCount; page++) {
        await driver.showPage(page, leaseId: lease.leaseId);
      }
      final shown = sink.pages.map((page) => page.text).join('\n');
      for (var i = 0; i < 20; i++) {
        expect(shown, contains('log line $i'), reason: 'line $i dropped');
      }
      for (final page in sink.pages) {
        // Every content line keeps its blank separator row (no two log
        // lines are adjacent), and the title anchors the last row.
        final rows = page.text.split('\n');
        for (var r = 1; r < rows.length - 1; r++) {
          expect(
            rows[r].startsWith('log line') &&
                rows[r - 1].startsWith('log line'),
            isFalse,
            reason: 'adjacent lines without a gap: ${page.text}',
          );
        }
        expect(page.text.split('\n').last, 'Log');
        expect(
          page.text.split('\n').length,
          lessThanOrEqualTo(g2DriverProfile.metrics.rowCount),
        );
      }
    });

    test('compiled G2 documents render through the sink', () async {
      final lease = await connected();
      final document = HudDocument(
        documentId: 'doc-integration',
        title: 'Status',
        blocks: <HudBlock>[
          HudTextBlock(
            elementId: HudElementId.parse('note'),
            text: 'all systems nominal',
          ),
          HudChoiceBlock(
            elementId: HudElementId.parse('ask'),
            prompt: 'Proceed?',
            options: <HudChoiceOption>[
              HudChoiceOption(optionId: HudElementId.parse('go'), label: 'Go'),
              HudChoiceOption(
                optionId: HudElementId.parse('halt'),
                label: 'Halt',
              ),
            ],
            decisionId: 'decision-1',
          ),
        ],
      );
      final layout = HudCompiler(profile: g2DriverProfile).compile(
        document,
        now: clock,
      );
      final result = await driver.renderPage(
        layout,
        leaseId: lease.leaseId,
      );
      expect(result.status, GlassOperationStatus.applied);
      final text = sink.pages.single.text;
      expect(text, contains('all systems nominal'));
      expect(text, contains('Proceed?'));
      expect(text, contains('Go'));
      expect(text, contains('Halt'));
      // The document title anchors the footer row.
      expect(text.split('\n').last, 'Status');
    });
  });
}
