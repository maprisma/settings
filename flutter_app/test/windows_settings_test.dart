import 'dart:io';

import 'package:maprisma_manager/windows_apps.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maprisma_manager/windows_catalog.dart';
import 'package:maprisma_manager/windows_settings.dart';

void main() {
  test('Only public stable Windows x64 ZIP assets from the correct repo', () {
    const name = 'Maprisma-Mail-Windows-x64.zip';
    final asset = {
      'state': 'uploaded',
      'name': name,
      'browser_download_url':
          'https://github.com/maprisma/mail/releases/download/v1/$name',
    };
    final release = {
      'tag_name': 'v1',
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
}
