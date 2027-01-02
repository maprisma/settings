import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';
import 'package:maprisma_core_kit/update.dart' show readInstalledAppVersion;
import 'package:path/path.dart' as p;

import 'windows_catalog.dart';

export 'windows_catalog.dart' show parseTag, newer;

const executables = {
  'maprisma': 'maprisma.exe',
  'ai-monitor': 'maprisma_ai_monitor.exe',
  'radio': 'maprisma_radio.exe',
  'bluetooth-monitor': 'Maprisma-Bluetooth-Monitor.exe',
  'chords': 'maprisma_chords.exe',
  'hue-lights': 'Maprisma-Lights.exe',
  'llm-monitor': 'Maprisma-LLM-Monitor.exe',
  'mail': 'maprisma_mail.exe',
  'presets': 'Maprisma-Presets.exe',
  'wlan-monitor': 'Maprisma-WLAN-Monitor.exe',
};

typedef Download = Future<String> Function(
  String repo,
  WinRelease release,
  File zip,
  void Function(double) progress,
);

Future<String> downloadRelease(
  String repo,
  WinRelease release,
  File zip,
  void Function(double) progress,
) async {
  final client = HttpClient()
    ..userAgent = 'Maprisma-Settings'
    ..connectionTimeout = const Duration(seconds: 15)
    ..findProxy = HttpClient.findProxyFromEnvironment;
  Future<HttpClientResponse> get(Uri uri) async {
    final request = await client
        .getUrl(uri)
        .timeout(const Duration(seconds: 20));
    final response = await request.close().timeout(const Duration(seconds: 30));
    if (response.statusCode != 200) {
      throw HttpException('HTTP ${response.statusCode}');
    }
    return response;
  }

  try {
    // Always recheck the selected release online before installing, even for cached rows.
    final data = await latestWindowsRelease(
      client,
      repo,
    ).timeout(const Duration(seconds: 30));
    if (windowsAsset(repo, data) != release) {
      throw const FormatException('Release changed');
    }
    final asset = (data['assets'] as List).whereType<Map>().singleWhere(
      (a) => a['browser_download_url'] == release.uri.toString(),
    );
    final digest = asset['digest'];
    final size = asset['size'];
    if (digest is! String ||
        !RegExp(r'^sha256:[0-9a-f]{64}$').hasMatch(digest) ||
        size is! int ||
        size <= 0 ||
        size > 256 * 1024 * 1024) {
      throw const FormatException('Invalid package metadata');
    }
    final response = await get(release.uri);
    int received = 0;
    final sink = zip.openWrite();
    try {
      await sink.addStream(
        response.timeout(const Duration(seconds: 30)).map((bytes) {
          received += bytes.length;
          if (received > size) throw const FormatException('Oversized package');
          progress(received / size);
          return bytes;
        }),
      );
    } finally {
      await sink.close();
    }
    if (received != size) throw const FormatException('Incomplete download');
    return digest;
  } finally {
    client.close(force: true);
  }
}

void unpack(String path, String digest, String destination) {
  final bytes = File(path).readAsBytesSync();
  if ('sha256:${sha256.convert(bytes)}' != digest) {
    throw const FormatException('Checksum mismatch');
  }
  final files = ZipDecoder().decodeBytes(bytes);
  int total = 0;
  for (final item in files) {
    final parts = item.name
        .replaceAll('\\', '/')
        .replaceFirst(RegExp(r'/$'), '')
        .split('/');
    if (item.isSymbolicLink ||
        parts.any(
          (part) =>
              part.isEmpty ||
              part.contains(':') ||
              part.endsWith('.') ||
              part.endsWith(' ') ||
              RegExp(
                r'^(con|prn|aux|nul|com[0-9]|lpt[0-9])(\.|$)',
                caseSensitive: false,
              ).hasMatch(part),
        )) {
      throw const FormatException('Unsafe ZIP path');
    }
    if (!item.isFile) continue;
    if (item.size < 0 || item.size > 256 * 1024 * 1024) {
      throw const FormatException('Large file');
    }
    final content = item.content;
    if (content.length != item.size) {
      throw const FormatException('Invalid file size');
    }
    total += content.length;
    if (total > 1024 * 1024 * 1024) throw const FormatException('Too large');
    final file = File(p.joinAll([destination, ...parts]));
    file.parent.createSync(recursive: true);
    file.createSync(exclusive: true);
    file.writeAsBytesSync(content);
  }
}

typedef AppBackup = ({String repo, String tag, String path, DateTime date});

class ManagedApps {
  ManagedApps(this.root, {this.download = downloadRelease});
  static ManagedApps? local() {
    final base = Platform.environment['LOCALAPPDATA'];
    return Platform.isWindows && base != null
        ? ManagedApps(Directory(p.join(base, 'Maprisma', 'Settings', 'Apps')))
        : null;
  }

  final Directory root;
  final Download download;
  File get _autoFlag => File(p.join(root.path, '.automatic-updates'));
  bool get automatic => _autoFlag.existsSync();
  set automatic(bool enabled) {
    if (enabled) {
      _autoFlag.createSync(recursive: true);
    } else if (automatic) {
      _autoFlag.deleteSync();
    }
  }

  Iterable<WinRelease> updates(Catalog catalog) sync* {
    for (final release in catalog.releases) {
      final parts = release.uri.pathSegments;
      if (parts.length < 2 || parts.first != 'maprisma') continue;
      final repo = parts[1];
      if (!executables.containsKey(repo) || windowsApps[repo] != release.name) {
        continue;
      }
      final current = installed(repo);
      if (current != null && !paused(repo) && newer(release.tag, current)) {
        yield release;
      }
    }
  }

  Directory folder(String repo) {
    if (!executables.containsKey(repo)) throw ArgumentError(repo);
    return Directory(p.join(root.path, repo));
  }

  bool occupied(String repo) =>
      FileSystemEntity.typeSync(folder(repo).path, followLinks: false) !=
      FileSystemEntityType.notFound;
  Directory get backups => Directory(p.join(root.path, 'Backups'));
  File executable(String repo) =>
      File(p.join(folder(repo).path, executables[repo]!));
  static const marker = '.maprisma-settings.json';

  String? installed(String repo) {
    return _receipt(folder(repo), repo);
  }

  String? _receipt(Directory dir, String repo) {
    try {
      if (FileSystemEntity.typeSync(dir.path, followLinks: false) !=
              FileSystemEntityType.directory ||
          FileSystemEntity.typeSync(
                p.join(dir.path, executables[repo]!),
                followLinks: false,
              ) !=
              FileSystemEntityType.file) {
        return null;
      }
      final receipt = File(p.join(dir.path, marker));
      if (FileSystemEntity.typeSync(receipt.path, followLinks: false) !=
              FileSystemEntityType.file ||
          receipt.lengthSync() > 4096) {
        return null;
      }
      final info = jsonDecode(receipt.readAsStringSync());
      if (info is Map &&
          info['repo'] == repo &&
          info['tag'] is String &&
          parseTag(info['tag']) != null) {
        final receiptTag = info['tag'] as String;
        final version = readInstalledAppVersion(
          fallback: receiptTag,
          executable: p.join(dir.path, executables[repo]!),
        );
        final actual = parseTag(version);
        return actual == null || actual == parseTag(receiptTag)
            ? receiptTag
            : 'v$actual';
      }
    } on FileSystemException {
      return null;
    } on FormatException {
      return null;
    }
    return null;
  }

  Future<void> launch(String repo) async {
    if (installed(repo) == null) throw StateError('Missing app');
    await Process.start(
      executable(repo).path,
      [],
      workingDirectory: folder(repo).path,
      mode: ProcessStartMode.detached,
    );
  }

  Directory remove(String repo, String expected) {
    if (installed(repo) != expected) throw StateError('App changed');
    final backups = Directory(p.join(root.path, 'Backups'))
      ..createSync(recursive: true);
    if (FileSystemEntity.typeSync(backups.path, followLinks: false) !=
        FileSystemEntityType.directory) {
      throw StateError('Invalid backup directory');
    }
    var time = DateTime.now().microsecondsSinceEpoch;
    String target;
    do {
      target = p.join(backups.path, '$repo-${time++}');
    } while (FileSystemEntity.typeSync(target, followLinks: false) !=
        FileSystemEntityType.notFound);
    return folder(repo).renameSync(target);
  }

  Future<void> install(
    String repo,
    WinRelease release,
    void Function(double) progress,
  ) async {
    folder(repo);
    final previous = installed(repo);
    if (release.name != windowsApps[repo] ||
        parseTag(release.tag) == null ||
        (previous != null && !newer(release.tag, previous))) {
      throw StateError('Invalid update');
    }
    if (previous == null && occupied(repo)) throw StateError('Folder occupied');
    root.createSync(recursive: true);
    final work = root.createTempSync('.staging-');
    try {
      final zip = File(p.join(work.path, 'package.zip'));
      final digest = await download(repo, release, zip, progress);
      final stage = Directory(p.join(work.path, 'app'))..createSync();
      await Isolate.run(() => unpack(zip.path, digest, stage.path));
      if (!File(p.join(stage.path, executables[repo]!)).existsSync()) {
        throw const FormatException('Executable missing');
      }
      File(p.join(stage.path, marker))
          .writeAsStringSync(jsonEncode({'repo': repo, 'tag': release.tag}));
      if (_receipt(stage, repo) != release.tag) {
        throw const FormatException('Package version does not match release');
      }
      _activate(repo, previous, stage);
    } finally {
      if (work.existsSync()) work.deleteSync(recursive: true);
    }
  }

  void _activate(String repo, String? previous, Directory stage) {
    final dir = folder(repo);
    final backup = previous == null ? null : remove(repo, previous);
    try {
      if (FileSystemEntity.typeSync(dir.path, followLinks: false) !=
          FileSystemEntityType.notFound) {
        throw StateError('Folder occupied');
      }
      stage.renameSync(dir.path);
    } catch (_) {
      if (backup != null && !occupied(repo)) {
        try {
          backup.renameSync(dir.path);
        } on FileSystemException {
          // Preserve the original failure. The previous version stays in Backups.
        }
      }
      rethrow;
    }
  }

  static const _hold = '.pause-updates';
  bool paused(String repo) =>
      File(p.join(folder(repo).path, _hold)).existsSync();

  void resume(String repo) {
    if (installed(repo) != null && paused(repo)) {
      File(p.join(folder(repo).path, _hold)).deleteSync();
    }
  }

  List<AppBackup> history() {
    final entries = <AppBackup>[];
    if (FileSystemEntity.typeSync(backups.path, followLinks: false) !=
        FileSystemEntityType.directory) {
      return entries;
    }
    for (final dir
        in backups.listSync(followLinks: false).whereType<Directory>()) {
      final name = p.basename(dir.path);
      final pos = name.lastIndexOf('-');
      if (pos <= 0) continue;
      final repo = name.substring(0, pos);
      final time = int.tryParse(name.substring(pos + 1));
      if (!executables.containsKey(repo) ||
          time == null ||
          time < 0 ||
          time > 8640000000000000000) {
        continue;
      }
      final tag = _receipt(dir, repo);
      if (tag != null) {
        entries.add((
          repo: repo,
          tag: tag,
          path: dir.path,
          date: DateTime.fromMicrosecondsSinceEpoch(time),
        ));
      }
    }
    return entries..sort((a, b) => b.date.compareTo(a.date));
  }

  void restore(AppBackup selected, String? expected) {
    final repo = selected.repo;
    if (!history().contains(selected) ||
        installed(repo) != expected ||
        (expected == null && occupied(repo))) {
      throw StateError('Backup or installation changed');
    }
    final source = Directory(selected.path);
    final hold = File(p.join(source.path, _hold));
    final created = !hold.existsSync();
    if (created) hold.createSync(exclusive: true);
    try {
      _activate(repo, expected, source);
    } catch (_) {
      if (created && hold.existsSync()) hold.deleteSync();
      rethrow;
    }
  }
}
