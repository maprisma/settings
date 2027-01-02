import 'dart:io';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maprisma_manager/app.dart';
import 'package:maprisma_manager/windows_apps.dart';
import 'package:maprisma_manager/windows_catalog.dart';
import 'package:maprisma_manager/windows_settings.dart';
import 'package:maprisma_ui/update.dart';

Map<String, dynamic> release(
  String tag, {
  String file = 'Maprisma-Mail-Windows-x64.zip',
}) => {
  'tag_name': tag,
  'assets': [
    {
      'name': file,
      'state': 'uploaded',
      'browser_download_url':
          'https://github.com/maprisma/mail/releases/download/$tag/$file',
    },
  ],
};

void main() {
  test('Select the newest stable Windows ZIP despite Linux-only releases', () {
    final wanted = release('v1.10.0');
    final items = [
      release('v1.11.0', file: 'Maprisma-Mail.AppImage'),
      release('v1.9.9'),
      {...release('v2.0.0'), 'draft': true},
      {...release('v3.0.0'), 'prerelease': true},
      release('v4.0.0-rc.1'),
      release('v5'),
      release('latest'),
      wanted,
    ];
    expect(selectWindowsRelease('mail', items), same(wanted));
    expect(selectWindowsRelease('mail', items.reversed.toList()), same(wanted));
    expect(selectWindowsRelease('mail', [items.first]), isNull);
    expect(selectWindowsRelease('chords', items), isNull);
  });

  test(
    'Use packaged version for managed apps and refuse mismatched downloads',
    () async {
      final root = Directory.systemTemp.createTempSync('settings-versions-');
      addTearDown(() => root.deleteSync(recursive: true));
      String manifest = '1.0.0';
      final manager = ManagedApps(
        root,
        download: (repo, release, zip, progress) async {
          final archive = Archive()
            ..addFile(ArchiveFile.string('maprisma_mail.exe', 'mail'))
            ..addFile(
              ArchiveFile.string(
                'data/flutter_assets/version.json',
                '{"version":"$manifest"}',
              ),
            );
          final bytes = ZipEncoder().encode(archive);
          await zip.writeAsBytes(bytes);
          return 'sha256:${sha256.convert(bytes)}';
        },
      );
      Future<void> install(String tag) =>
          manager.install('mail', windowsAsset('mail', release(tag))!, (_) {});
      await install('v1.0.0');
      File('${manager.folder('mail').path}/${ManagedApps.marker}')
          .writeAsStringSync('{"repo":"mail","tag":"v0.9.0"}');
      expect(manager.installed('mail'), 'v1.0.0');
      await expectLater(install('v1.0.0'), throwsStateError);
      await expectLater(install('v1.1.0'), throwsFormatException);
      expect(manager.installed('mail'), 'v1.0.0');
      expect(manager.history(), isEmpty);
      manifest = '1.1.0';
      await install('v1.1.0');
      expect(manager.installed('mail'), 'v1.1.0');
      expect(manager.history().single.tag, 'v1.0.0');
    },
  );

  testWidgets('Windows header always lets users check Settings itself', (
    tester,
  ) async {
    final updater = settingsUpdater();
    addTearDown(updater.dispose);
    expect(updater.app.repo, 'maprisma/settings');
    expect(updater.app.assetPrefix, 'Maprisma-Settings');
    await tester.pumpWidget(
      WindowsSettings(createManager: () => null, updater: updater),
    );
    await tester.pumpAndSettle();
    expect(find.byType(UpdateHeaderButton), findsOneWidget);
    await tester.tap(find.byIcon(Icons.system_update_alt_outlined));
    await tester.pumpAndSettle();
    expect(find.byType(UpdateSettingsSection), findsOneWidget);
    expect(
      find.byKey(const ValueKey('maprisma-update-check-now')),
      findsOneWidget,
    );
  });

  testWidgets('Manual refresh requests fresh catalog data', (tester) async {
    var calls = 0;
    await tester.pumpWidget(
      WindowsSettings(
        createManager: () => null,
        fetch: () async {
          calls++;
          return (
            failed: 0,
            releases: [windowsAsset('mail', release('v1.0.$calls'))!],
          );
        },
      ),
    );
    await tester.tap(find.text('Maprisma'));
    await tester.pumpAndSettle();
    expect(calls, 1);
    await tester.tap(
      find.byTooltip(
        Platform.localeName.startsWith('de')
            ? 'Jetzt nach Updates suchen'
            : 'Check for updates now',
      ),
    );
    await tester.pumpAndSettle();
    expect(calls, 2);
    expect(find.textContaining('v1.0.2'), findsOneWidget);
  });
}
