import 'dart:io';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maprisma_manager/windows_apps.dart';
import 'package:maprisma_manager/windows_catalog.dart';

void main() {
  late Directory temp;
  late ManagedApps manager;
  String path = 'maprisma_mail.exe';
  bool corrupt = false;
  WinRelease release(String tag) =>
      (name: 'Mail', tag: tag, uri: Uri.https('github.com', '/example'));
  Future<void> install(String tag) =>
      manager.install('mail', release(tag), (_) {});
  setUp(() {
    temp = Directory.systemTemp.createTempSync('settings-test-');
    path = 'maprisma_mail.exe';
    corrupt = false;
    manager = ManagedApps(
      temp,
      download: (repo, release, file, progress) async {
        final archive = Archive()
          ..addFile(ArchiveFile.string(path, release.tag));
        final bytes = ZipEncoder().encode(archive);
        await file.writeAsBytes(bytes);
        return corrupt ? 'invalid' : 'sha256:${sha256.convert(bytes)}';
      },
    );
  });
  tearDown(() => temp.deleteSync(recursive: true));
  test(
    'Installed versions, update, backup, downgrade refusal and removal',
    () async {
      await install('v1.0.0');
      expect(manager.installed('mail'), 'v1.0.0');
      await install('v1.1.0');
      expect(manager.installed('mail'), 'v1.1.0');
      expect(Directory('${temp.path}/Backups').listSync(), hasLength(1));
      await expectLater(install('v1.0.0'), throwsStateError);
      final backup = manager.remove('mail', 'v1.1.0');
      expect(manager.installed('mail'), isNull);
      expect(
        File('${backup.path}/maprisma_mail.exe').readAsStringSync(),
        'v1.1.0',
      );
    },
  );
  test('Failed verification preserves installed files', () async {
    await install('v1.0.0');
    corrupt = true;
    await expectLater(install('v1.1.0'), throwsFormatException);
    expect(manager.installed('mail'), 'v1.0.0');
    expect(temp.listSync(), hasLength(1));
  });
  test('Refuses traversal and unexpected executables', () async {
    for (final invalid in [
      '../../escaped',
      '../escaped',
      'C:/bad',
      'other.exe',
    ]) {
      path = invalid;
      await expectLater(install('v1.0.0'), throwsFormatException);
      expect(temp.listSync(), isEmpty);
    }
  });
  test('Never replaces an unmanaged folder', () async {
    final folder = manager.folder('mail')..createSync();
    final content = File('${folder.path}/existing')..writeAsStringSync('keep');
    await expectLater(install('v1.0.0'), throwsStateError);
    expect(content.readAsStringSync(), 'keep');
    expect(() => manager.remove('mail', 'v1.0.0'), throwsStateError);
  });
  test('Every public app maps to a known Windows executable', () {
    expect(executables.keys, unorderedEquals(windowsApps.keys));
    expect(newer('v1.10.0', 'v1.9.9+23'), isTrue);
    expect(newer('v1.0.0', 'v1.0.0+1'), isFalse);
  });
  test(
    'Automatic updates are opt-in and limited to newer managed apps',
    () async {
      expect(manager.automatic, isFalse);
      manager.automatic = true;
      expect(ManagedApps(temp).automatic, isTrue);
      final next = (
        name: 'Mail',
        tag: 'v2.0.0',
        uri: Uri.https(
          'github.com',
          '/maprisma/mail/releases/download/v2.0.0/package.zip',
        ),
      );
      final data = (failed: 0, releases: [next]);
      expect(manager.updates(data), isEmpty);
      await install('v1.0.0');
      expect(manager.updates(data), [next]);
      await install('v2.0.0');
      expect(manager.updates(data), isEmpty);
      manager.automatic = false;
      expect(manager.automatic, isFalse);
    },
  );
}
