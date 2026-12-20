import 'package:even_g2_r1_poc/src/audio/voice_memo_models.dart';
import 'package:even_g2_r1_poc/src/ui/home_page.dart';
import 'package:even_g2_r1_poc/src/ui/workbench_theme.dart';
import 'package:even_g2_r1_poc/src/wearable_controller.dart';
import 'package:flutter/material.dart';
import 'package:flutter_reactive_ble/flutter_reactive_ble.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  Future<void> pumpHome(WidgetTester tester, WearableController c) async {
    await tester.binding.setSurfaceSize(const Size(390, 844));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    ReactiveBlePlatform.instance = _FakeReactiveBlePlatform();
    await tester.pumpWidget(
      MaterialApp(
        theme: buildWorkBenchTheme(),
        home: HomePage(controller: c),
      ),
    );
    await tester.pump(const Duration(milliseconds: 300));
  }

  testWidgets('Finish memo is hidden without an active memo', (tester) async {
    await pumpHome(tester, _MemoController());
    expect(find.text('Finish memo'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Finish memo shows while active and finishes the memo', (
    tester,
  ) async {
    final controller = _MemoController()..status = VoiceMemoStatus.listening;
    await pumpHome(tester, controller);

    expect(find.text('Voice memo · Listening'), findsOneWidget);
    final button = find.byKey(const ValueKey<String>('finish-memo-button'));
    expect(button, findsOneWidget);
    expect(tester.getSize(button).height, greaterThanOrEqualTo(48));
    // The connection button remains the only filled button.
    expect(find.byType(FilledButton), findsOneWidget);

    await tester.tap(button);
    await tester.pump();
    expect(controller.finishCalls, 1);
    expect(controller.status, VoiceMemoStatus.finalizing);
    expect(find.text('Voice memo · Finalizing'), findsOneWidget);
    expect(tester.widget<OutlinedButton>(button).onPressed, isNull);

    controller.end();
    await tester.pump();
    expect(find.text('Finish memo'), findsNothing);
    expect(tester.takeException(), isNull);
  });
}

final class _MemoController extends WearableController {
  VoiceMemoStatus? status;
  int finishCalls = 0;

  @override
  bool get voiceMemoActive => status != null;
  @override
  VoiceMemoStatus? get activeVoiceMemoStatus => status;
  @override
  void finishVoiceMemo() {
    finishCalls++;
    status = VoiceMemoStatus.finalizing;
    notifyListeners();
  }

  void end() {
    status = null;
    notifyListeners();
  }
}

final class _FakeReactiveBlePlatform extends ReactiveBlePlatform {
  @override
  Stream<BleStatus> get bleStatusStream => Stream.value(BleStatus.ready);
  @override
  Future<void> initialize() async {}
  @override
  Future<void> deinitialize() async {}
}
