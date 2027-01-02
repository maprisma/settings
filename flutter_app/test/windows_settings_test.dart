import 'package:flutter/services.dart';
import 'package:maprisma_manager/windows_portable.dart';

import 'dart:io';

import 'package:maprisma_manager/windows_apps.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maprisma_manager/windows_catalog.dart';
import 'package:maprisma_manager/windows_settings.dart';

void main() {
  testWidgets('Theme gallery previews, applies and restores a Settings palette', (tester) async {
    const themeChannel = MethodChannel('maprisma/settings/theme');
    final bridge = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    bridge.setMockMethodCallHandler(themeChannel, (call) async => switch (call.method) {
      'capabilities' => <String, Object?>{'build': 22631, 'supports_window_colors': true},
      'fonts' => <String>['Segoe UI', 'Cascadia Mono'],
      'apply' => <String, Object?>{'applied': <String>[], 'skipped': <String>[], 'failed': <String>[], 'has_backup': false},
      _ => null,
    });
    addTearDown(() => bridge.setMockMethodCallHandler(themeChannel, null));
    final dir = Directory.systemTemp.createTempSync('settings-gallery-');
    addTearDown(() => dir.deleteSync(recursive: true));
    final store = ManagedApps(dir);
    final preference = File('${dir.path}/appearance.txt')..writeAsStringSync('light');
    WindowsSettings app() => WindowsSettings(page: 'theme', createManager: () => store);
    await tester.pumpWidget(app());
    await tester.pumpAndSettle();
    expect(tester.widget<MaterialApp>(find.byType(MaterialApp)).themeMode, ThemeMode.light);

    final search = find.byKey(const ValueKey('theme-search'));
    await tester.enterText(search, 'zen');
    await tester.pumpAndSettle();
    expect(tester.widget<Text>(find.byKey(const ValueKey('theme-big-name'))).data, 'Zen');
    expect(preference.readAsStringSync(), 'light');
    final apply = find.byKey(const ValueKey('theme-apply'));
    await tester.ensureVisible(apply);
    await tester.tap(apply);
    await tester.pumpAndSettle();
    expect(preference.readAsStringSync(), 'zen');
    final applied = tester.widget<MaterialApp>(find.byType(MaterialApp)).darkTheme!.colorScheme;
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpWidget(app());
    await tester.pumpAndSettle();
    final restored = tester.widget<MaterialApp>(find.byType(MaterialApp));
    expect(restored.themeMode, ThemeMode.dark);
    expect(restored.darkTheme!.colorScheme, applied);
    expect(tester.widget<FilledButton>(find.byKey(const ValueKey('theme-apply'))).onPressed, isNull);
  });

  for (final (page, heading) in [
    ('appearance', 'Appearance'),
    ('power', 'System'),
    ('unknown', 'Windows'),
  ]) {
    testWidgets('Windows startup page $page opens $heading', (tester) async {
      const channel = MethodChannel('maprisma/settings/system');
      const desktop = MethodChannel('maprisma/settings/desktop');
      final bridge = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      bridge.setMockMethodCallHandler(desktop, (_) async => {'animation': true});
      addTearDown(() => bridge.setMockMethodCallHandler(desktop, null));
      bridge.setMockMethodCallHandler(channel, (_) async => {'plugged': true});
      addTearDown(() => bridge.setMockMethodCallHandler(channel, null));
      await tester.pumpWidget(
        WindowsSettings(page: page, createManager: () => null, readPower: ([plan]) async => {'plans': []}),
      );
      await tester.pumpAndSettle();
      final selected = tester.widgetList<ListTile>(find.byType(ListTile))
          .singleWhere((tile) => tile.selected);
      final german = Platform.localeName.toLowerCase().startsWith('de');
      expect((selected.title! as Text).data,
          german && heading == 'Appearance' ? 'Darstellung' : heading);
    });
  }

  testWidgets('Apps opens the installed inventory with per-app actions', (tester) async {
    await tester.pumpWidget(WindowsSettings(page: 'apps', createManager: () => null,
        readInstalledApps: () async => [{'name':'Fixture editor','id':'fixture','version':'1','publisher':'Fixture'}]));
    await tester.pumpAndSettle();
    final tile=find.widgetWithText(ListTile, 'Fixture editor');
    expect(tile,findsOneWidget);
    await tester.tap(find.descendant(of:tile,matching:find.byType(PopupMenuButton<String>)));
    await tester.pumpAndSettle();
    expect(find.text(Platform.localeName.startsWith('de') ? 'Tastenkombinationen' : 'Keyboard shortcuts'),findsOneWidget);
  });

  for (final page in ['shortcuts', 'maprisma']) {
    testWidgets('Windows startup page $page opens Maprisma and loads catalog', (tester) async {
      var fetched = 0;
      await tester.pumpWidget(
        WindowsSettings(
          page: page,
          createManager: () => null,
          fetch: () async {
            fetched++;
            return (
              failed: 0,
              releases: [
                (
                  name: 'Mail',
                  tag: 'v1.0.0',
                  uri: Uri.https(
                    'github.com',
                    '/maprisma/mail/releases/download/v1.0.0/app.zip',
                  ),
                ),
              ],
            );
          },
        ),
      );
      await tester.pumpAndSettle();
      final selected = tester.widgetList<ListTile>(find.byType(ListTile))
          .singleWhere((tile) => tile.selected);
      expect((selected.title! as Text).data, 'Maprisma');
      expect(fetched, 1);
      expect(find.byType(CircularProgressIndicator), findsNothing);
      expect(find.text('Mail'), findsOneWidget);
    });
  }

  test('Only public stable Windows x64 ZIP assets from the correct repo', () {
    const name = 'Maprisma-Mail-Windows-x64.zip';
    final asset = {
      'state': 'uploaded',
      'name': name,
      'browser_download_url':
          'https://github.com/maprisma/mail/releases/download/v1.0.0/$name',
    };
    final release = {
      'tag_name': 'v1.0.0',
      'assets': [asset],
    };
    expect(windowsAsset('mail', release)?.name, 'Mail');
    expect(windowsAsset('mail', {...release, 'prerelease': true}), isNull);
    expect(windowsAsset('unknown', release), isNull);
    for (final invalid in [
      'Linux.AppImage',
      'macOS.zip',
      'Windows-arm64.zip',
      '$name.sha256',
    ]) {
      asset['name'] = invalid;
      expect(windowsAsset('mail', release), isNull);
    }
    asset['name'] = name;
    asset['browser_download_url'] = 'https://example.com/$name';
    expect(windowsAsset('mail', release), isNull);
  });
  testWidgets(
    'Search opens native settings, catalog is lazy and downloads via browser',
    (tester) async {
      Uri? opened;
      int calls = 0;
      final uri = Uri.https('github.com', '/example');
      await tester.pumpWidget(
        WindowsSettings(
          createManager: () => null,
          fetch: () async {
            calls++;
            return (failed: 0, releases: [(name: 'Mail', tag: 'v1', uri: uri)]);
          },
          open: (u) async {
            opened = u;
            return true;
          },
        ),
      );
      await tester.enterText(find.byType(TextField), 'resolution');
      await tester.pumpAndSettle();
      await tester.tap(find.byIcon(Icons.monitor));
      expect(opened.toString(), 'ms-settings:display');
      expect(calls, 0);
      await tester.tap(find.text('Maprisma'));
      await tester.pumpAndSettle();
      expect(calls, 1);
      await tester.tap(find.text('Mail'));
      expect(opened, uri);
    },
  );
  testWidgets('Offline catalog gives one recovery message', (tester) async {
    await tester.pumpWidget(
      WindowsSettings(
        createManager: () => null,
        fetch: () async => (failed: 1, releases: <WinRelease>[]),
      ),
    );
    await tester.tap(find.text('Maprisma'));
    await tester.pumpAndSettle();
    expect(
      find.textContaining(RegExp('connection|Verbindung')),
      findsOneWidget,
    );
    expect(
      find.textContaining(RegExp('No results|Keine Treffer')),
      findsNothing,
    );
  });
  testWidgets('Managed card asks before installing and lets the user cancel', (
    tester,
  ) async {
    final dir = Directory.systemTemp.createTempSync('settings-widget-');
    addTearDown(() => dir.deleteSync(recursive: true));
    final store = ManagedApps(dir);
    await tester.pumpWidget(
      WindowsSettings(
        createManager: () => store,
        fetch: () async => (
          failed: 0,
          releases: [
            (
              name: 'Mail',
              tag: 'v1.0.0',
              uri: Uri.https(
                'github.com',
                '/maprisma/mail/releases/download/v1.0.0/app.zip',
              ),
            ),
          ],
        ),
      ),
    );
    await tester.tap(find.text('Maprisma'));
    await tester.pumpAndSettle();
    final button = find.textContaining(RegExp(r'^Install(ieren)?$'));
    await tester.ensureVisible(button);
    await tester.tap(button);
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsOneWidget);
    await tester.tap(find.textContaining(RegExp('Cancel|Abbrechen')));
    await tester.pumpAndSettle();
    expect(dir.listSync(), isEmpty);
  });

  testWidgets('Local apps opens offline and shows a restorable backup', (
    tester,
  ) async {
    final dir = Directory.systemTemp.createTempSync('settings-local-ui-');
    addTearDown(() => dir.deleteSync(recursive: true));
    final store = ManagedApps(dir);
    store.folder('mail').createSync();
    store.executable('mail').createSync();
    File('${store.folder("mail").path}/${ManagedApps.marker}')
        .writeAsStringSync('{"repo":"mail","tag":"v1.0.0"}');
    store.remove('mail', 'v1.0.0');
    await tester.pumpWidget(
      WindowsSettings(
        createManager: () => store,
        fetch: () async => (failed: 1, releases: <WinRelease>[]),
      ),
    );
    await tester.tap(find.text('Maprisma'));
    await tester.pumpAndSettle();
    await tester.tap(find.byIcon(Icons.folder_copy_outlined));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.byIcon(Icons.add_link), findsOneWidget);
    await tester.ensureVisible(find.byIcon(Icons.restore));
    await tester.tap(find.byIcon(Icons.restore));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    await tester.tap(
      find.textContaining(RegExp(r'^(Restore|Wiederherstellen)$')),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    expect(store.installed('mail'), 'v1.0.0');
  });

  test(
    'Discovery stays in common app folders, skips managed and unrelated copies',
    () async {
      final dir = Directory.systemTemp.createTempSync('settings-discover-');
      addTearDown(() => dir.deleteSync(recursive: true));
      final managed = Directory('${dir.path}/Maprisma-managed');
      final expected = File(
        '${dir.path}/Maprisma-Mail-Windows-x64/maprisma_mail.exe',
      )..createSync(recursive: true);
      File('${dir.path}/Other/maprisma.exe').createSync(recursive: true);
      File('${managed.path}/maprisma.exe').createSync(recursive: true);
      File('${dir.path}/unknown.exe').createSync();
      final result = await discoverPortable(managed, locations: [dir, dir]);
      expect(
        FileSystemEntity.identicalSync(result.single.path, expected.path),
        isTrue,
      );
    },
  );
  testWidgets('Dashboard reads the PC and changes sound only on interaction', (
    tester,
  ) async {
    const channel = MethodChannel('maprisma/settings/system');
    final bridge =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final calls = <MethodCall>[];
    bridge.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      return {
        'memory': 8589934592,
        'free': 1073741824,
        'capacity': 2147483648,
        'volume': 0.5,
        'muted': call.method == 'mute',
      };
    });
    addTearDown(() => bridge.setMockMethodCallHandler(channel, null));
    await tester.pumpWidget(WindowsSettings(createManager: () => null));
    await tester.pumpAndSettle();
    expect(find.textContaining('8.0 GiB RAM'), findsOneWidget);
    expect(find.text('50%'), findsOneWidget);
    expect(calls.single.method, 'snapshot');
    await tester.tap(find.byIcon(Icons.volume_up));
    await tester.pumpAndSettle();
    expect(calls.last.method, 'mute');
    expect(calls.last.arguments, true);
    await tester.drag(find.byType(Slider), const Offset(70, 0));
    await tester.pumpAndSettle();
    expect(calls.last.method, 'volume');
    expect(calls.last.arguments, isA<double>());
  });
  testWidgets('Dashboard shows pending managed updates without applying them', (
    tester,
  ) async {
    final dir = Directory.systemTemp.createTempSync('settings-overview-');
    addTearDown(() => dir.deleteSync(recursive: true));
    final store = ManagedApps(dir);
    store.folder('mail').createSync();
    store.executable('mail').createSync();
    File('${store.folder("mail").path}/${ManagedApps.marker}')
        .writeAsStringSync('{"repo":"mail","tag":"v1.0.0"}');
    store.automatic = true;
    await tester.pumpWidget(
      WindowsSettings(
        createManager: () => store,
        fetch: () async => (
          failed: 0,
          releases: [
            (
              name: 'Mail',
              tag: 'v2.0.0',
              uri: Uri.https(
                'github.com',
                '/maprisma/mail/releases/download/v2.0.0/package.zip',
              ),
            ),
          ],
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.textContaining(RegExp('1 [Uu]pdate')), findsOneWidget);
    expect(store.installed('mail'), 'v1.0.0');
  });
}
