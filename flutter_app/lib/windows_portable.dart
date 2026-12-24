import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import 'windows_apps.dart';

typedef PortableApp = ({
  String repo,
  String path,
  String? version,
  bool missing,
});

/// Read metadata only. Never run a selected program or write into its folder.
Future<String?> portableVersion(File exe) async {
  final json = File(
    p.join(exe.parent.path, 'data', 'flutter_assets', 'version.json'),
  );
  try {
    if (await FileSystemEntity.type(json.path, followLinks: false) ==
            FileSystemEntityType.file &&
        await json.length() < 16384) {
      final info = jsonDecode(await json.readAsString());
      final value = info is Map ? info['version'] : null;
      if (value is String && parseTag(value) != null) {
        return parseTag(value).toString();
      }
    }
  } on FileSystemException {
    /* Try Windows product metadata below. */
  } on FormatException {
    /* Fall back to the executable. */
  }
  final windows = Platform.environment['SystemRoot'];
  if (!Platform.isWindows || windows == null) return null;
  try {
    final result = await Process.run(
      p.join(
        windows,
        'System32',
        'WindowsPowerShell',
        'v1.0',
        'powershell.exe',
      ),
      [
        '-WindowStyle',
        'Hidden',
        '-NoProfile',
        '-NonInteractive',
        '-Command',
        r'[System.Diagnostics.FileVersionInfo]::GetVersionInfo($env:MAPRISMA_SELECTED_APP).ProductVersion',
      ],
      environment: {'MAPRISMA_SELECTED_APP': exe.path},
    ).timeout(const Duration(seconds: 6));
    final value = result.stdout.toString().trim().replaceFirstMapped(
      RegExp(r'^(\d+\.\d+\.\d+)\.\d+$'),
      (m) => m[1]!,
    );
    return result.exitCode == 0 ? parseTag(value)?.toString() : null;
  } on TimeoutException {
    return null;
  } on ProcessException {
    return null;
  }
}

class PortableLinks {
  PortableLinks(this.root);
  final Directory root;
  File _link(String repo) {
    if (!executables.containsKey(repo)) throw ArgumentError(repo);
    return File(p.join(root.path, 'Links', '$repo.txt'));
  }

  String repoFor(String path) {
    final name = p.basename(path).toLowerCase();
    final repo = executables.entries
        .where((e) => e.value.toLowerCase() == name)
        .firstOrNull
        ?.key;
    if (repo == null || !p.isAbsolute(path) || p.isWithin(root.path, path)) {
      throw const FormatException('Unknown or managed executable');
    }
    return repo;
  }

  Future<void> add(String path) async {
    final exe = File(path);
    final repo = repoFor(path);
    final real = await exe.resolveSymbolicLinks();
    await root.create(recursive: true);
    if (await FileSystemEntity.type(real, followLinks: false) !=
            FileSystemEntityType.file ||
        repoFor(real) != repo ||
        p.isWithin(await root.resolveSymbolicLinks(), real)) {
      throw const FormatException('Invalid link');
    }
    final link = _link(repo);
    await link.parent.create(recursive: true);
    await link.writeAsString(real);
  }

  void forget(String repo) => _link(repo).deleteSync();

  Future<List<PortableApp>> read() async {
    final apps = <PortableApp>[];
    for (final repo in executables.keys) {
      final link = _link(repo);
      if (!await link.exists()) continue;
      try {
        if (await link.length() > 32768) continue;
        final path = (await link.readAsString()).trim();
        if (repoFor(path) != repo) continue;
        final exe = File(path);
        final missing = !await exe.exists();
        apps.add((
          repo: repo,
          path: path,
          version: missing ? null : await portableVersion(exe),
          missing: missing,
        ));
      } on FileSystemException {
        continue;
      } on FormatException {
        continue;
      }
    }
    return apps;
  }
}
