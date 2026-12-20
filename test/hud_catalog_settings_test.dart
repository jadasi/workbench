// The Tools-page template candidate list (Phase D5).
import 'package:even_g2_r1_poc/src/glass/hud_template_store.dart';
import 'package:even_g2_r1_poc/src/hud_shell_state.dart';
import 'package:even_g2_r1_poc/src/ui/hud_catalog_settings.dart';
import 'package:even_g2_r1_poc/src/ui/workbench_theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

const List<HudPromotionCandidate> _candidates = <HudPromotionCandidate>[
  HudPromotionCandidate(name: 'gauge', sessions: 5, renders: 12),
  HudPromotionCandidate(name: 'trend-card', sessions: 3, renders: 3),
];

Future<List<String>> pump(
  WidgetTester tester, {
  bool hasFolder = true,
  HudCandidateExportResult result = HudCandidateExportResult.exported,
}) async {
  await tester.binding.setSurfaceSize(const Size(390, 844));
  addTearDown(() => tester.binding.setSurfaceSize(null));
  final exported = <String>[];
  await tester.pumpWidget(
    MaterialApp(
      theme: buildWorkBenchTheme(),
      home: Scaffold(
        body: SingleChildScrollView(
          child: HudCatalogSettings(
            candidates: _candidates,
            hasSharedFolder: hasFolder,
            onExport: (name) async {
              exported.add(name);
              return result;
            },
          ),
        ),
      ),
    ),
  );
  return exported;
}

void main() {
  testWidgets('lists each candidate with its session and render counts', (
    tester,
  ) async {
    await pump(tester);
    expect(find.text('Template candidates'), findsOneWidget);
    expect(find.text('gauge'), findsOneWidget);
    expect(find.text('5 sessions · 12 renders'), findsOneWidget);
    expect(find.text('trend-card'), findsOneWidget);
    expect(find.text('Export candidate'), findsNWidgets(2));
  });

  testWidgets('export reports the file it wrote and exports that name only', (
    tester,
  ) async {
    final exported = await pump(tester);
    await tester.tap(find.byKey(const ValueKey<String>('hud-export-gauge')));
    await tester.pump();
    await tester.pump();
    expect(exported, <String>['gauge']);
    expect(
      find.text('Exported workbench-template-candidate-gauge.json'),
      findsOneWidget,
    );
  });

  testWidgets('without a shared folder export is disabled and says why', (
    tester,
  ) async {
    final exported = await pump(tester, hasFolder: false);
    final button = tester.widget<OutlinedButton>(
      find.byKey(const ValueKey<String>('hud-export-gauge')),
    );
    expect(button.onPressed, isNull);
    expect(find.text('Choose a shared folder to export.'), findsNWidgets(2));
    expect(exported, isEmpty);
  });

  testWidgets('a failed export is reported', (tester) async {
    await pump(tester, result: HudCandidateExportResult.failed);
    await tester.tap(find.byKey(const ValueKey<String>('hud-export-gauge')));
    await tester.pump();
    await tester.pump();
    expect(find.text('Export failed'), findsOneWidget);
  });

  testWidgets('targets are at least 48dp', (tester) async {
    await pump(tester);
    for (final element in find.byType(OutlinedButton).evaluate()) {
      expect(
        tester.getSize(find.byWidget(element.widget)).height,
        greaterThanOrEqualTo(48),
      );
    }
  });
}
