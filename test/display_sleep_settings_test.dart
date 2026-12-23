// The Tools-page display sleep card (owner decision, 2026-12-22): idle and
// decision timeout fields, the head-lift wake switch, and one filled primary
// Save action reporting the edited values.
import 'package:even_g2_r1_poc/src/glass/display_sleep.dart';
import 'package:even_g2_r1_poc/src/ui/display_sleep_settings.dart';
import 'package:even_g2_r1_poc/src/ui/workbench_theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

typedef SleepSave =
    Future<void> Function({
      int? idleSeconds,
      int? decisionSeconds,
      bool? headWakeEnabled,
    });

Future<List<Map<String, Object?>>> pump(
  WidgetTester tester, {
  DisplaySleepPolicy policy = const DisplaySleepPolicy(),
}) async {
  await tester.binding.setSurfaceSize(const Size(390, 844));
  addTearDown(() => tester.binding.setSurfaceSize(null));
  final saves = <Map<String, Object?>>[];
  await tester.pumpWidget(
    MaterialApp(
      theme: buildWorkBenchTheme(),
      home: Scaffold(
        body: SingleChildScrollView(
          child: DisplaySleepSettings(
            policy: policy,
            onSave: ({
              int? idleSeconds,
              int? decisionSeconds,
              bool? headWakeEnabled,
            }) async {
              saves.add(<String, Object?>{
                'idleSeconds': idleSeconds,
                'decisionSeconds': decisionSeconds,
                'headWakeEnabled': headWakeEnabled,
              });
            },
          ),
        ),
      ),
    ),
  );
  return saves;
}

void main() {
  testWidgets('shows the current policy and saves the edited values', (
    tester,
  ) async {
    final saves = await pump(
      tester,
      policy: const DisplaySleepPolicy(
        idleTimeout: Duration(seconds: 20),
        decisionIdleTimeout: Duration(seconds: 90),
        headWakeEnabled: false,
      ),
    );

    expect(find.text('Glasses display sleep'), findsOneWidget);
    final idleField = tester.widget<TextFormField>(
      find.byKey(const ValueKey<String>('display-sleep-idle-field')),
    );
    expect(idleField.controller?.text, '20');
    final decisionField = tester.widget<TextFormField>(
      find.byKey(const ValueKey<String>('display-sleep-decision-field')),
    );
    expect(decisionField.controller?.text, '90');
    final headWake = tester.widget<SwitchListTile>(
      find.byKey(const ValueKey<String>('display-sleep-head-wake')),
    );
    expect(headWake.value, isFalse);

    await tester.enterText(
      find.byKey(const ValueKey<String>('display-sleep-idle-field')),
      '30',
    );
    await tester.tap(
      find.byKey(const ValueKey<String>('display-sleep-head-wake')),
    );
    await tester.tap(
      find.byKey(const ValueKey<String>('save-display-sleep-button')),
    );
    await tester.pumpAndSettle();

    expect(saves, hasLength(1));
    expect(saves.single['idleSeconds'], 30);
    expect(saves.single['decisionSeconds'], 90);
    expect(saves.single['headWakeEnabled'], isTrue);
    expect(tester.takeException(), isNull);
  });

  testWidgets('refuses to save an out-of-range idle timeout', (
    tester,
  ) async {
    final saves = await pump(tester);

    await tester.enterText(
      find.byKey(const ValueKey<String>('display-sleep-idle-field')),
      '2',
    );
    await tester.tap(
      find.byKey(const ValueKey<String>('save-display-sleep-button')),
    );
    await tester.pumpAndSettle();

    expect(saves, isEmpty);
    expect(find.text('Enter 5–300 seconds.'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
