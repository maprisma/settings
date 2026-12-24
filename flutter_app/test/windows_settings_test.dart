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
      WindowsSettings(fetch: () async => (failed: 1, releases: <WinRelease>[])),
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
}
