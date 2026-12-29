import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maprisma_manager/windows_presets.dart';
import 'package:maprisma_manager/windows_settings.dart';

void main() {
  testWidgets('Presets opens directly and appears after Theme in the sidebar', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(1100, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      WindowsSettings(page: 'presets', createManager: () => null),
    );
    await tester.pump();
    expect(find.byType(WindowsPresetsPage), findsOneWidget);
    final theme = find.widgetWithText(ListTile, 'Theme');
    final presets = find.widgetWithText(ListTile, 'Presets');
    expect(
      tester.getTopLeft(theme).dy,
      lessThan(tester.getTopLeft(presets).dy),
    );
    await tester.tap(find.widgetWithText(ChoiceChip, 'Grid'));
    await tester.pump();
    expect(
      tester
          .widget<ChoiceChip>(find.widgetWithText(ChoiceChip, 'Grid'))
          .selected,
      isTrue,
    );
  });
  testWidgets('reads native preset cards and refreshes after a change', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(1100, 1000));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final dir = Directory.systemTemp.createTempSync('presets-panel-');
    addTearDown(() => dir.deleteSync(recursive: true));
    final file = File('${dir.path}/config.json');
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: WindowsPresetsPage(
            manager: null,
            t: (en, de) => en,
            onGet: () {},
            configFile: file,
          ),
        ),
      ),
    );
    Future<void> waitFor(String label) async {
      for (var i = 0; i < 50 && find.text(label).evaluate().isEmpty; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
        await tester.pump();
      }
      expect(find.text(label), findsOneWidget);
    }

    await waitFor('No saved presets yet.');
    await tester.tap(find.text('Create preset'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextFormField), 'Studio');
    await tester.pump();
    await tester.tap(find.text('Save'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    await waitFor('Studio');
    await tester.ensureVisible(find.text('Studio'));
    await tester.tap(find.text('Studio'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('Edit preset'));
    await tester.tap(find.text('Edit preset'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextFormField), 'Studio revised');
    await tester.pump();
    await tester.tap(find.text('Save'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    await waitFor('Studio revised');
    expect(file.readAsStringSync(), contains('Studio revised'));
    file.writeAsStringSync(
      '{"default_cap":2,"default_layouts":{"2":"stacked"},"presets":[{"id":1},{"id":2,"name":"Writing","mode":"app-preset","app_preset":{"autostart":true,"windows":[{"display_name":"Editor"}]}}]}',
    );
    await tester.tap(find.text('Refresh'));
    await waitFor('Writing');
    await tester.ensureVisible(find.text('Writing'));
    await tester.tap(find.text('Writing'));
    await tester.pumpAndSettle();
    expect(find.text('Editor'), findsOneWidget);
    expect(find.text('Enabled'), findsOneWidget);
    file.writeAsStringSync('{broken');
    await tester.ensureVisible(find.text('Refresh'));
    await tester.tap(find.text('Refresh'));
    await waitFor('Could not read the Presets configuration.');
  });
}
