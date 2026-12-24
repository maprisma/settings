import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maprisma_manager/windows_apps.dart';
import 'package:maprisma_manager/windows_hardware.dart';
import 'package:maprisma_manager/windows_settings.dart';

void main() {
  const channel = MethodChannel('maprisma/settings/system');
  final bridge =
      TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger;
  tearDown(() => bridge.setMockMethodCallHandler(channel, null));
  testWidgets(
    'Device adjustments target the chosen endpoint and leave defaults alone',
    (tester) async {
      final commands = <MethodCall>[];
      bridge.setMockMethodCallHandler(channel, (call) async {
        commands.add(call);
        return [
          for (final name in ['Speakers', 'Headset', 'Mic'])
            {
              'id': name,
              'name': name,
              'input': name == 'Mic',
              'volume': 0.55,
              'muted': false,
            },
        ];
      });
      final changes = <int>[];
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: HardwareCard(
              page: 'devices',
              t: (en, de) => en,
              open: (_) async {},
              brightness: ([v]) async {
                if (v != null) changes.add(v);
                return v ?? 40;
              },
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byType(Slider), findsNWidgets(3));
      expect(commands.single.arguments, isNull);
      await tester.tap(find.text('Speakers').first);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Headset').last);
      await tester.pumpAndSettle();
      await tester.tap(find.byIcon(Icons.volume_up));
      await tester.pumpAndSettle();
      expect(commands.last.arguments, {'id': 'Headset', 'mute': true});
      await tester.tap(find.byIcon(Icons.mic));
      await tester.pumpAndSettle();
      expect(commands.last.arguments, {'id': 'Mic', 'mute': true});
      await tester.drag(find.byType(Slider).first, const Offset(100, 0));
      await tester.pumpAndSettle();
      expect(changes.single, greaterThan(40));
    },
  );
  testWidgets('Network and power status keep unknown hardware distinct', (
    tester,
  ) async {
    bridge.setMockMethodCallHandler(
      channel,
      (call) async => call.method == 'radios'
          ? {'wifi': true}
          : {'battery': 75, 'plugged': false, 'saver': true},
    );
    for (final page in ['radios', 'power']) {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: HardwareCard(
              key: ValueKey(page),
              page: page,
              t: (en, de) => en,
              open: (_) async {},
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      if (page == 'radios') {
        expect(find.text('Connected'), findsOneWidget);
        expect(find.text('Status unavailable'), findsOneWidget);
      } else {
        expect(find.textContaining('75%'), findsOneWidget);
        expect(find.text('On battery'), findsOneWidget);
      }
    }
  });
  testWidgets('App filters, theme persistence and compact navigation', (
    tester,
  ) async {
    final dir = Directory.systemTemp.createTempSync('settings-nav-test-');
    addTearDown(() => dir.deleteSync(recursive: true));
    final store = ManagedApps(dir);
    store.folder('mail').createSync();
    store.executable('mail').createSync();
    File('${store.folder("mail").path}/${ManagedApps.marker}')
        .writeAsStringSync('{"repo":"mail","tag":"v1.0.0"}');
    WindowsSettings app() => WindowsSettings(
      createManager: () => store,
      fetch: () async => (
        failed: 0,
        releases: [
          for (final name in ['Mail', 'Chords'])
            (
              name: name,
              tag: 'v2.0.0',
              uri: Uri.https('github.com', '/example'),
            ),
        ],
      ),
    );
    await tester.pumpWidget(app());
    await tester.pumpAndSettle();
    await tester.tap(find.text('Maprisma'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Updates'));
    await tester.pumpAndSettle();
    expect(find.text('Mail'), findsOneWidget);
    expect(find.text('Chords'), findsNothing);
    await tester.tap(find.textContaining(RegExp('^Available|^Verfügbar')));
    await tester.pumpAndSettle();
    expect(find.text('Mail'), findsNothing);
    expect(find.text('Chords'), findsOneWidget);
    await tester.tap(find.byIcon(Icons.brightness_auto_outlined));
    await tester.pumpAndSettle();
    await tester.tap(find.textContaining(RegExp('^Dark|^Dunkel')));
    await tester.pumpAndSettle();
    await tester.pumpWidget(const SizedBox());
    await tester.binding.setSurfaceSize(const Size(430, 640));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(app());
    await tester.pumpAndSettle();
    expect(find.byIcon(Icons.dark_mode_outlined), findsOneWidget);
    expect(find.byType(DropdownButton<int>), findsOneWidget);
  });
}
