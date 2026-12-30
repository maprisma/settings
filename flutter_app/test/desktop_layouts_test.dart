import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maprisma_manager/desktop_layouts.dart';
import 'package:maprisma_manager/windows_preset_store.dart';
import 'package:maprisma_manager/windows_presets.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const first = {'id': 1, 'name': 'Pair', 'layout': 'side-by-side', 'cap': 2};
  const second = {'id': 2, 'name': 'Focus', 'layout': 'one-window', 'cap': 1};
  const apps = {'id': 3, 'name': 'Other', 'mode': 'app-preset'};
  const config = {
    'presets': [first, second, apps],
  };
  late WindowsPresetStore store;
  late DesktopLayouts layouts;
  final calls = <List>[];
  late String desktop;
  late int result;
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  setUp(() {
    final dir = Directory.systemTemp.createTempSync('settings-layout-');
    store = WindowsPresetStore(
      File('${dir.path}/config.json')..writeAsStringSync(jsonEncode(config)),
    );
    desktop = 'A';
    calls.clear();
    result = 2;
    layouts = DesktopLayouts(store);
    messenger.setMockMethodCallHandler(DesktopLayouts.channel, (call) async {
      if (call.method == 'presetDesktop') return desktop;
      expect(call.method, 'presetLayout');
      calls.add(call.arguments as List);
      return result;
    });
    addTearDown(() {
      layouts.dispose();
      messenger.setMockMethodCallHandler(DesktopLayouts.channel, null);
      dir.deleteSync(recursive: true);
    });
  });
  test(
    'missing desktop ID never widens a local layout to all desktops',
    () async {
      desktop = '';
      await layouts.start();
      await expectLater(
        layouts.apply(first, config, everywhere: false),
        throwsStateError,
      );
      expect(calls, isEmpty);
      expect(layouts.hasAssignments, isFalse);
      await layouts.apply(first, config, everywhere: true);
      expect(calls.single.last, '*');
      expect(layouts.shared, 1);
    },
  );

  test('desktop overrides survive a restart and leave other desktops and apps alone', () async {
    await layouts.start();
    await layouts.apply(first, config, everywhere: true);
    expect(calls.single, ['side-by-side', 2, 0.5, 8, '', '*']);
    desktop = 'B';
    await layouts.apply(second, config, everywhere: false);
    expect(calls.last.last, 'B');
    layouts.dispose();
    layouts = DesktopLayouts(store);
    await layouts.start();
    expect(layouts.active, 2);
    expect(calls.last.first, 'one-window');
    desktop = 'A';
    await layouts.checkDesktop();
    expect(layouts.active, 1);
    expect(calls.last.last, 'A');
    expect(calls.last.first, 'side-by-side');
    final count = calls.length;
    await layouts.checkDesktop();
    expect(calls, hasLength(count));
    await expectLater(
      layouts.apply(apps, config, everywhere: true),
      throwsStateError,
    );
    result = -1;
    await expectLater(
      layouts.apply(second, config, everywhere: true),
      throwsStateError,
    );
    expect(layouts.hasOverrides, isTrue);
    expect(layouts.shared, 1);
    layouts.clear();
    expect(layouts.hasAssignments, isFalse);
    expect(store.read(), config);
  });
  testWidgets(
    'This desktop is the default and replacing overrides requires confirmation',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(1100, 1100));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: WindowsPresetsPage(
              t: (en, de) => en,
              manager: null,
              onGet: () {},
              configFile: store.file,
              layouts: layouts,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<ChoiceChip>(find.widgetWithText(ChoiceChip, 'This desktop'))
            .selected,
        isTrue,
      );
      Future<void> tap(String label) async {
        await tester.ensureVisible(find.text(label));
        await tester.tap(find.text(label));
        await tester.pumpAndSettle();
      }

      await tap('Pair');
      await tap('Apply layout');
      expect(calls.single.last, 'A');
      await tap('All desktops');
      await tap('Apply layout');
      await tap('Cancel');
      expect(calls, hasLength(1));
      await tap('Apply layout');
      await tap('Apply to all');
      expect(calls.last.last, '*');
      expect(layouts.hasOverrides, isFalse);
      await tap('Clear all assignments');
      expect(layouts.active, isNull);
      await tester.pumpWidget(const SizedBox());
    },
  );
}
