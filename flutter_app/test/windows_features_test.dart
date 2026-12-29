import 'dart:io';

import 'package:maprisma_manager/windows_settings.dart';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maprisma_manager/windows_apps.dart';
import 'package:maprisma_manager/windows_catalog.dart';
import 'package:maprisma_manager/windows_features.dart';

String en(String a, String b) => a;

class _Apps extends ManagedApps {
  _Apps(super.root);
  @override
  String? installed(String repo) =>
      repo == 'mail' || repo == 'radio' ? 'v1.0.0' : null;
}

void main() {
  testWidgets('Key picker saves the selected chord for the managed app', (
    tester,
  ) async {
    final root = Directory.systemTemp.createTempSync('settings-picker-');
    addTearDown(() => root.deleteSync(recursive: true));
    final bridge =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    bridge.setMockMethodCallHandler(desktopChannel, (call) async => true);
    addTearDown(() => bridge.setMockMethodCallHandler(desktopChannel, null));
    final keys = AppKeys();
    await keys.restore(_Apps(root), (_) {});
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => keys.edit(context, 'mail', en),
              child: const Text('Choose'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Choose'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('M'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    expect(keys.label('mail', en), 'Ctrl + Alt + M');
    keys.dispose();
    final restored = AppKeys();
    await restored.restore(_Apps(root), (_) {});
    expect(restored.label('mail', en), 'Ctrl + Alt + M');
    restored.dispose();
  });
  testWidgets('Motion preview does not write Windows settings', (tester) async {
    final bridge =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final calls = <String>[];
    bridge.setMockMethodCallHandler(desktopChannel, (call) async {
      calls.add(call.method);
      if (call.method == 'read') return {'animation': true, 'opacity': 255};
      return true;
    });
    addTearDown(() => bridge.setMockMethodCallHandler(desktopChannel, null));
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: DesktopTools(section: 4, t: en, open: (_) async {}),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Preview motion'));
    await tester.pumpAndSettle();
    expect(calls, ['read']);
    await tester.tap(find.byType(Switch));
    await tester.pumpAndSettle();
    expect(calls, ['read', 'animation', 'read']);
  });

  testWidgets(
    'Categories show only the eligible apps in each update confirmation',
    (tester) async {
      final root = Directory.systemTemp.createTempSync('settings-groups-');
      addTearDown(() => root.deleteSync(recursive: true));
      tester.view.physicalSize = const Size(1500, 1700);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        WindowsSettings(
          page: 'maprisma',
          createManager: () => _Apps(root),
          fetch: () async => (
            failed: 0,
            releases: [
              for (final repo in ['mail', 'radio'])
                (
                  name: windowsApps[repo]!,
                  tag: 'v2.0.0',
                  uri: Uri.https('github.com', '/maprisma/$repo/releases'),
                ),
            ],
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byType(FilterChip).first);
      await tester.pumpAndSettle();
      final actions = find.textContaining(
        RegExp(r'(Update group|Gruppe aktualisieren) .1.'),
      );
      expect(actions, findsNWidgets(2));
      await tester.tap(actions.first);
      await tester.pumpAndSettle();
      final dialog = find.byType(AlertDialog);
      expect(
        find.descendant(of: dialog, matching: find.textContaining('Mail')),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: dialog,
          matching: find.textContaining('Audio Atlas'),
        ),
        findsNothing,
      );
    },
  );
  testWidgets('Power plans change only when selected', (tester) async {
    final requests = <String?>[];
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: DesktopTools(
            section: 5,
            t: en,
            open: (_) async {},
            readPower: ([plan]) async {
              requests.add(plan);
              return {
                'plans': [
                  {
                    'ElementName': 'Balanced',
                    'InstanceID': 'A',
                    'IsActive': plan == null,
                  },
                  {
                    'ElementName': 'Power saver',
                    'InstanceID': 'B',
                    'IsActive': plan == 'B',
                  },
                ],
                'batteries': [
                  {'full': 40000, 'design': 50000},
                ],
              };
            },
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.textContaining('80.0%'), findsOneWidget);
    expect(requests, [null]);
    await tester.tap(find.text('Power saver'));
    await tester.pumpAndSettle();
    expect(requests, [null, 'B']);
  });

  test('Every Windows repo has a category and updates stay in their group', () {
    expect(windowsApps.keys.map(groupFor), isNot(contains(WinGroup.other)));
    expect(groupFor('llm-monitor'), WinGroup.ai);
    expect(groupFor('wlan-monitor'), WinGroup.desktop);
    final releases = [
      for (final entry in windowsApps.entries)
        (
          name: entry.value,
          tag: 'v2.0.0',
          uri: Uri.https('github.com', '/maprisma/${entry.key}/releases'),
        ),
    ];
    expect(groupUpdates(WinGroup.media, releases).map((r) => r.name), [
      'Audio Atlas',
      'Chords',
    ]);
    expect(
      groupUpdates(WinGroup.office, releases.where((r) => r.name != 'Mail')),
      isEmpty,
    );
  });
  test('Health uses full capacity and rejects unavailable readings', () {
    expect(batteryHealth(40000, 50000), 80);
    expect(batteryHealth(0xffffffff, 50000), isNull);
    expect(batteryHealth(40000, 0), isNull);
  });
  test('Shortcut storage permits modifier combinations with letters only', () {
    expect(validChord(0x341), isTrue);
    expect(chordLabel(0x341), 'Ctrl + Alt + A');
    expect(validChord(0x041), isFalse);
    expect(validChord(0x35b), isFalse);
  });
  testWidgets(
    'Restores shortcuts and marks conflicts without dropping saved choices',
    (tester) async {
      final root = Directory.systemTemp.createTempSync('settings-keys-');
      addTearDown(() => root.deleteSync(recursive: true));
      File('${root.path}/hotkeys.json')
          .writeAsStringSync('{"mail":833,"radio":834,"bad":7}');
      final bridge =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      bridge.setMockMethodCallHandler(
        desktopChannel,
        (call) async => (call.arguments as List).last != 834,
      );
      addTearDown(() => bridge.setMockMethodCallHandler(desktopChannel, null));
      final keys = AppKeys();
      await keys.restore(_Apps(root), (_) {});
      expect(keys.label('mail', en), 'Ctrl + Alt + A');
      expect(keys.label('radio', en), contains('in use'));
      expect(keys.reserved('mail', 834), isTrue);
      expect(keys.reserved('radio', 834), isFalse);
      Directory('${root.path}/hotkeys.json.tmp').createSync();
      expect(await keys.remove('mail'), isFalse);
      expect(keys.saved.keys, ['radio']);
      keys.dispose();
    },
  );
  for (final keep in [true, false]) {
    testWidgets(
      'Resolution preview ${keep ? "keeps confirmed change" : "times out and restores"}',
      (tester) async {
        final calls = <String>[];
        final bridge =
            TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
        bridge.setMockMethodCallHandler(desktopChannel, (call) async {
          calls.add(call.method);
          if (call.method == 'read') {
            return {
              'screens': [
                {
                  'name': 'Display 1',
                  'mode': '800 x 600',
                  'hz': 60,
                  'modes': [1, '1024 x 768'],
                },
              ],
            };
          }
          return true;
        });
        addTearDown(
          () => bridge.setMockMethodCallHandler(desktopChannel, null),
        );
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: DesktopTools(section: 2, t: en, open: (_) async {}),
            ),
          ),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byTooltip('Resolution'));
        await tester.pumpAndSettle();
        await tester.tap(find.byType(CheckedPopupMenuItem<int>));
        await tester.pump(const Duration(milliseconds: 500));
        await tester.pumpAndSettle();
        expect(find.text('Keep resolution?'), findsOneWidget);
        if (keep) {
          await tester.tap(find.text('Keep'));
        } else {
          await tester.pump(const Duration(seconds: 15));
        }
        await tester.pumpAndSettle();
        expect(calls, ['read', 'display', keep ? 'keep' : 'restore', 'read']);
      },
    );
  }
}
