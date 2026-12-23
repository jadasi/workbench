// The Tools-page display preferences section (Phase D4): compact column,
// 48dp targets, grayscale, short labels, and the edits it reports.
import 'package:even_g2_r1_poc/src/glass/hud_document.dart';
import 'package:even_g2_r1_poc/src/glass/hud_preferences.dart';
import 'package:even_g2_r1_poc/src/ui/hud_preferences_settings.dart';
import 'package:even_g2_r1_poc/src/ui/workbench_theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

const List<HudPreferenceEndpoint> _endpoints = <HudPreferenceEndpoint>[
  HudPreferenceEndpoint(id: 'endpoint-1', label: 'Mock Agent'),
  HudPreferenceEndpoint(id: 'endpoint-2', label: 'Other Agent'),
];

Future<List<(String, HudEndpointPreferences)>> pump(
  WidgetTester tester,
  HudPreferences preferences, {
  Future<TimeOfDay?> Function(BuildContext, TimeOfDay)? pickTime,
}) async {
  await tester.binding.setSurfaceSize(const Size(390, 844));
  addTearDown(() => tester.binding.setSurfaceSize(null));
  final changes = <(String, HudEndpointPreferences)>[];
  await tester.pumpWidget(
    MaterialApp(
      theme: buildWorkBenchTheme(),
      home: Scaffold(
        body: StatefulBuilder(
          // The app rebuilds from the controller; the test rebuilds itself.
          builder: (context, setState) => SingleChildScrollView(
            child: HudPreferencesSettings(
              endpoints: _endpoints,
              preferences: preferences,
              onChanged: (id, value) {
                changes.add((id, value));
                setState(() => preferences.set(id, value));
              },
              pickTime: pickTime ?? (context, initial) async => initial,
            ),
          ),
        ),
      ),
    ),
  );
  return changes;
}

void main() {
  testWidgets('shows one titled subsection per endpoint with live status', (
    tester,
  ) async {
    final prefs = HudPreferences(now: () => DateTime(2026, 1, 1, 12));
    await pump(tester, prefs);
    expect(find.text('Display preferences'), findsOneWidget);
    expect(find.text('Mock Agent'), findsOneWidget);
    expect(find.text('Other Agent'), findsOneWidget);
    expect(find.text('Showing everything'), findsNWidgets(2));
    expect(find.text('Mute agent'), findsNWidgets(2));
    expect(find.text('Quiet hours'), findsNWidgets(2));
    // Start and end buttons only appear once quiet hours are on.
    expect(find.textContaining('Set start'), findsNothing);
  });

  testWidgets('uses the documented type hierarchy and grayscale', (
    tester,
  ) async {
    await pump(tester, HudPreferences());
    final theme = Theme.of(tester.element(find.byType(HudPreferencesSettings)));
    TextStyle? styleOf(String text) =>
        tester.widget<Text>(find.text(text).first).style;
    expect(styleOf('Display preferences'), theme.textTheme.titleMedium);
    expect(styleOf('Mock Agent'), theme.textTheme.titleSmall);
    expect(
      styleOf('Showing everything').toString(),
      theme.textTheme.bodySmall.toString(),
    );
    // No saturated colors anywhere in the section.
    for (final widget in tester.allWidgets.whereType<Text>()) {
      final color = widget.style?.color;
      if (color != null) {
        expect(HSLColor.fromColor(color).saturation, lessThan(0.05));
      }
    }
  });

  testWidgets('every interactive target is at least 48dp', (tester) async {
    final prefs = HudPreferences()
      ..set(
        'endpoint-1',
        const HudEndpointPreferences(
          quietHours: HudQuietHours(startMinute: 1320, endMinute: 420),
          quietHoursEnabled: true,
        ),
      );
    await pump(tester, prefs);
    for (final finder in <Finder>[
      find.byType(FilterChip),
      find.byType(OutlinedButton),
      find.byType(SwitchListTile),
    ]) {
      expect(finder, findsWidgets);
      for (final element in finder.evaluate()) {
        final size = tester.getSize(find.byWidget(element.widget));
        expect(size.height, greaterThanOrEqualTo(48), reason: '$finder');
      }
    }
  });

  testWidgets('mute reports a per-endpoint change and updates the status', (
    tester,
  ) async {
    final prefs = HudPreferences(now: () => DateTime(2026, 1, 1, 12));
    final changes = await pump(tester, prefs);
    await tester.tap(find.byKey(const ValueKey<String>('hud-mute-endpoint-1')));
    await tester.pump();
    expect(changes.single.$1, 'endpoint-1');
    expect(changes.single.$2.muted, isTrue);
    expect(find.text('Muted · only decisions show'), findsOneWidget);
    expect(find.text('Showing everything'), findsOneWidget);
  });

  testWidgets('space chips toggle membership', (tester) async {
    final prefs = HudPreferences(now: () => DateTime(2026, 1, 1, 12));
    final changes = await pump(tester, prefs);
    await tester.tap(
      find.byKey(const ValueKey<String>('hud-space-glance-endpoint-1')),
    );
    await tester.pump();
    expect(changes.single.$2.allowedSpaces, <HudSpace>{
      HudSpace.interrupt,
      HudSpace.focus,
    });
    expect(
      find.text('Showing alerts, focus and decisions'),
      findsOneWidget,
    );
    await tester.tap(
      find.byKey(const ValueKey<String>('hud-space-glance-endpoint-1')),
    );
    await tester.pump();
    expect(changes.last.$2.allowedSpaces.length, 3);
  });

  testWidgets('quiet hours switch on with the default range and edit it', (
    tester,
  ) async {
    final prefs = HudPreferences(now: () => DateTime(2026, 1, 1, 12));
    final changes = await pump(
      tester,
      prefs,
      pickTime: (context, initial) async => const TimeOfDay(hour: 23, minute: 30),
    );
    await tester.tap(
      find.byKey(const ValueKey<String>('hud-quiet-endpoint-1')),
    );
    await tester.pump();
    expect(changes.single.$2.quietHoursEnabled, isTrue);
    expect(
      changes.single.$2.quietHours,
      HudPreferencesSettings.defaultQuietHours,
    );
    expect(find.text('Set start 22:00'), findsOneWidget);
    expect(find.text('Set end 07:00'), findsOneWidget);

    await tester.ensureVisible(
      find.byKey(const ValueKey<String>('hud-quiet-start-endpoint-1')),
    );
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey<String>('hud-quiet-start-endpoint-1')));
    await tester.pump();
    expect(changes.last.$2.quietHours!.startMinute, 23 * 60 + 30);
    expect(changes.last.$2.quietHours!.endMinute, 7 * 60);
    expect(find.text('Set start 23:30'), findsOneWidget);
  });

  testWidgets('a cancelled time picker changes nothing', (tester) async {
    final prefs = HudPreferences()
      ..set(
        'endpoint-1',
        const HudEndpointPreferences(
          quietHours: HudQuietHours(startMinute: 1320, endMinute: 420),
          quietHoursEnabled: true,
        ),
      );
    final changes = await pump(
      tester,
      prefs,
      pickTime: (context, initial) async => null,
    );
    await tester.ensureVisible(
      find.byKey(const ValueKey<String>('hud-quiet-end-endpoint-1')),
    );
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey<String>('hud-quiet-end-endpoint-1')));
    await tester.pump();
    expect(changes, isEmpty);
  });

  testWidgets('quiet hours in effect show in the one-line status', (
    tester,
  ) async {
    final prefs = HudPreferences(now: () => DateTime(2026, 1, 1, 23))
      ..set(
        'endpoint-2',
        const HudEndpointPreferences(
          quietHours: HudQuietHours(startMinute: 1320, endMinute: 420),
          quietHoursEnabled: true,
        ),
      );
    await pump(tester, prefs);
    expect(
      find.text('Quiet hours now · only decisions and alerts show'),
      findsOneWidget,
    );
  });

  testWidgets('never shows an address or secret field', (tester) async {
    await pump(tester, HudPreferences());
    expect(find.byType(TextField), findsNothing);
  });
}
