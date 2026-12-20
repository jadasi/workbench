import 'package:even_g2_r1_poc/src/ui/home_page.dart';
import 'package:even_g2_r1_poc/src/ui/workbench_theme.dart';
import 'package:even_g2_r1_poc/src/wearable_controller.dart';
import 'package:flutter/material.dart';
import 'package:flutter_reactive_ble/flutter_reactive_ble.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('Tools page scrolls end to end at 390x844 without exceptions', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(390, 844));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    ReactiveBlePlatform.instance = _FakeReactiveBlePlatform();
    await tester.pumpWidget(
      MaterialApp(
        theme: buildWorkBenchTheme(),
        home: HomePage(controller: WearableController()),
      ),
    );
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(find.byTooltip('Tools'));
    await tester.pump();

    final list = find.byWidgetPredicate(
      (widget) =>
          widget is ListView && widget.padding == const EdgeInsets.all(16),
    );
    expect(list, findsOneWidget);
    expect(tester.takeException(), isNull);
    // Walk the whole list so every lazily built section lays out at phone width.
    for (var i = 0; i < 40; i++) {
      await tester.drag(list, const Offset(0, -400));
      await tester.pump();
      expect(tester.takeException(), isNull, reason: 'after scroll $i');
    }
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  });
}

final class _FakeReactiveBlePlatform extends ReactiveBlePlatform {
  @override
  Stream<BleStatus> get bleStatusStream => Stream.value(BleStatus.ready);
  @override
  Future<void> initialize() async {}
  @override
  Future<void> deinitialize() async {}
}
