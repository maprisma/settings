import 'dart:io';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maprisma_manager/windows_apps.dart';
import 'package:maprisma_manager/windows_catalog.dart';
import 'package:maprisma_manager/windows_settings.dart';
import 'package:maprisma_manager/windows_shell.dart';

void main() {
  final bridge =
      TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger;
  late Directory dir;
  late ManagedApps store;
  final downloads = <String>[];
  WinRelease release(String repo, [String tag = 'v2.0.0']) => (
    name: windowsApps[repo]!,
    tag: tag,
    uri: Uri.https(
      'github.com',
      '/maprisma/$repo/releases/download/$tag/app.zip',
    ),
  );
  void seed(String repo) {
    store.folder(repo).createSync();
    store.executable(repo).createSync();
    File('${store.folder(repo).path}/${ManagedApps.marker}')
        .writeAsStringSync('{"repo":"$repo","tag":"v1.0.0"}');
  }

  setUp(() {
    downloads.clear();
    dir = Directory.systemTemp.createTempSync('settings-shell-test-');
    store = ManagedApps(
      dir,
      download: (repo, r, zip, progress) async {
        downloads.add(repo);
        if (repo == 'mail') throw const FormatException('Test failure');
        final data = ZipEncoder().encode(
          Archive()..addFile(ArchiveFile.string(executables[repo]!, 'test')),
        );
        await zip.writeAsBytes(data);
        return 'sha256:${sha256.convert(data)}';
      },
    );
  });
  tearDown(() {
    bridge.setMockMethodCallHandler(shellChannel, null);
    dir.deleteSync(recursive: true);
  });

  test(
    'Batch continues after failure and skips missing and paused apps',
    () async {
      seed('mail');
      seed('radio');
      seed('chords');
      File('${store.folder("radio").path}/.pause-updates').createSync();
      final result = await updateBatch(
        store,
        [
          release('mail'),
          release('radio'),
          release('chords'),
          release('maprisma'),
        ],
        (_, v) {},
        active: () => true,
      );
      expect(result.failed, ['Mail']);
      expect(result.updated, ['Chords']);
      expect(result.skipped, ['Audio Atlas', 'Maprisma']);
      expect(downloads, ['mail', 'chords']);
      expect(store.installed('mail'), 'v1.0.0');
      expect(store.installed('chords'), 'v2.0.0');
    },
  );

  test('Notices opt in, deduplicate releases, and never install', () async {
    seed('mail');
    int checks = 0;
    final seen = <String>[];
    final service = UpdateNotices(
      store,
      () async {
        checks++;
        return (failed: 0, releases: [release('mail')]);
      },
      (names) async {
        seen.addAll(names);
        return true;
      },
      (_) => true,
    );
    addTearDown(service.dispose);
    await service.check();
    expect(checks, 0);
    service.enable(true);
    await service.check();
    await service.check();
    expect(seen, ['Mail']);
    await service.check((failed: 0, releases: [release('mail', 'v3.0.0')]));
    expect(seen, ['Mail', 'Mail']);
    service.enable(false);
    await service.check();
    expect(checks, 2);
    expect(downloads, isEmpty);
  });

  testWidgets('Shortcut toggles respect existing unrelated links', (
    tester,
  ) async {
    final commands = <MethodCall>[];
    bridge.setMockMethodCallHandler(shellChannel, (call) async {
      commands.add(call);
      if (call.arguments['location'] == 'desktop')
        return LinkState.conflict.index;
      return call.method == 'create'
          ? LinkState.owned.index
          : LinkState.absent.index;
    });
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ShortcutDialog(
            links: AppShortcuts.managed(store, 'radio'),
            t: (a, b) => a,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(
      tester.widget<SwitchListTile>(find.byType(SwitchListTile).last).onChanged,
      isNull,
    );
    await tester.tap(find.text('Start menu'));
    await tester.pumpAndSettle();
    expect(commands.last.method, 'create');
    expect(commands.last.arguments['title'], 'Maprisma Audio Atlas');
    expect(
      tester.widget<SwitchListTile>(find.byType(SwitchListTile).first).value,
      isTrue,
    );
    await tester.tap(find.text('Start menu'));
    await tester.pumpAndSettle();
    expect(commands.last.method, 'remove');
  });

  testWidgets(
    'Update all lists approved apps and cancellation starts no downloads',
    (tester) async {
      seed('mail');
      seed('chords');
      await tester.pumpWidget(
        WindowsSettings(
          createManager: () => store,
          fetch: () async =>
              (failed: 0, releases: [release('mail'), release('chords')]),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Maprisma'));
      await tester.pumpAndSettle();
      await tester.tap(
        find.textContaining(RegExp('Update all |Alle aktualisieren ')),
      );
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsOneWidget);
      expect(find.textContaining('Mail  →'), findsOneWidget);
      await tester.tap(find.textContaining(RegExp('Cancel|Abbrechen')));
      await tester.pumpAndSettle();
      expect(downloads, isEmpty);
    },
  );

  testWidgets(
    'Hourly checks stop on disable and redisplay after clearing stale updates',
    (tester) async {
      seed('mail');
      int checks = 0, shown = 0;
      bridge.setMockMethodCallHandler(shellChannel, (call) async => null);
      final service = UpdateNotices(
        store,
        () async {
          checks++;
          return (failed: 0, releases: [release('mail')]);
        },
        (names) async {
          shown++;
          return true;
        },
        (_) => true,
      );
      service.enable(true);
      await tester.pump(const Duration(minutes: 59));
      expect(checks, 0);
      await tester.pump(const Duration(minutes: 1));
      expect(checks, 1);
      expect(shown, 1);
      await tester.pump(const Duration(hours: 1));
      expect(checks, 2);
      expect(shown, 1);
      await service.clear();
      await tester.pump(const Duration(hours: 1));
      expect(shown, 2);
      service.enable(false);
      await tester.pump(const Duration(hours: 1));
      expect(checks, 3);
      service.dispose();
    },
  );
  test('Invalid release URLs are ineligible for batch and notifications', () {
    seed('mail');
    expect(
      store.updates((
        failed: 0,
        releases: [
          (
            name: 'Mail',
            tag: 'v2.0.0',
            uri: Uri.https('github.com', '/example'),
          ),
        ],
      )),
      isEmpty,
    );
  });
}
