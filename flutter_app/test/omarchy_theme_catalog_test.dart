import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maprisma_manager/omarchy_theme_catalog.dart';
import 'package:path/path.dart' as p;

List<int> _buildZip(Map<String, List<int>> files) {
  final archive = Archive();
  for (final e in files.entries) {
    archive.addFile(ArchiveFile(e.key, e.value.length, e.value));
  }
  return ZipEncoder().encode(archive);
}

void main() {
  test('parseOmarchyCatalogJson validates entries and skips archived or invalid items', () {
    final json = jsonEncode({
      'schema_version': 1,
      'themes': [
        {
          'slug': 'tokyo-night',
          'name': 'Tokyo Night',
          'repo': 'https://github.com/omacom/tokyo-night-theme',
          'commit': '1901d71d3e4271b132641e89cb5d0fbaab6d13e5',
          'mode': 'dark',
          'stars': 42,
          'colors': {'background': '#1a1b26', 'accent': '#7aa2f7', 'bad': 'red'},
          'preview': {
            'thumb': 'https://cdn.themes.omarchy.org/v1/previews/tokyo-night/abc/480.webp',
            'src': 'https://evil.example.com/1200.webp',
          },
          'backgrounds': {'count': 2, 'total_bytes': 12345},
        },
        {
          'slug': 'archived-one',
          'name': 'Old',
          'repo': 'https://github.com/user/old',
          'commit': '1901d71d3e4271b132641e89cb5d0fbaab6d13e5',
          'archived': true,
        },
        {
          'slug': 'bad-commit',
          'name': 'Bad',
          'repo': 'https://github.com/user/bad',
          'commit': 'not-a-sha',
        },
        {
          'slug': 'con',
          'name': 'Reserved',
          'repo': 'https://github.com/user/con',
          'commit': '1901d71d3e4271b132641e89cb5d0fbaab6d13e5',
        },
      ],
    });

    final parsed = parseOmarchyCatalogJson(json);
    expect(parsed.length, 1);
    final t = parsed.single;
    expect(t.slug, 'tokyo-night');
    expect(t.stars, 42);
    expect(t.colors, {'background': '#1a1b26', 'accent': '#7aa2f7'});
    expect(
      t.thumbUrl,
      'https://cdn.themes.omarchy.org/v1/previews/tokyo-night/abc/480.webp',
    );
    expect(t.previewUrl, isNull);
  });

  test('OmarchyThemeCatalog.load uses cache and falls back to stale cache offline', () async {
    final dir = Directory.systemTemp.createTempSync('omarchy-cat-');
    addTearDown(() => dir.deleteSync(recursive: true));

    var fetchCalls = 0;
    var failNetwork = false;
    final payload = utf8.encode(
      jsonEncode({
        'schema_version': 1,
        'themes': [
          {
            'slug': 'lumon',
            'name': 'Lumon',
            'repo': 'https://github.com/OldJobobo/omarchy-lumon-theme',
            'commit': 'eb3b5671f0582679be3d8d3769147568dfe01ee6',
            'mode': 'dark',
          },
        ],
      }),
    );

    final catalog = OmarchyThemeCatalog(
      dir,
      fetcher: (uri, {required allowedHosts, maxBytes = 0, allowGitHubCodeloadRedirect = false, onProgress}) async {
        fetchCalls++;
        if (failNetwork) throw const SocketException('Offline');
        return payload;
      },
    );

    final first = await catalog.load();
    expect(first.entries.single.slug, 'lumon');
    expect(first.fromCache, isFalse);
    expect(fetchCalls, 1);

    final cached = await catalog.load();
    expect(cached.fromCache, isTrue);
    expect(cached.stale, isFalse);
    expect(fetchCalls, 1);

    failNetwork = true;
    final forcedOffline = await catalog.load(force: true);
    expect(forcedOffline.fromCache, isTrue);
    expect(forcedOffline.stale, isTrue);
    expect(forcedOffline.entries.single.slug, 'lumon');
  });

  test('install extracts only recognized theme assets and blocks unsafe archive paths', () async {
    final dir = Directory.systemTemp.createTempSync('omarchy-zip-');
    addTearDown(() => dir.deleteSync(recursive: true));

    final goodZip = _buildZip({
      'omarchy-lumon-theme-abc/colors.toml': utf8.encode('accent = "#60cdff"\nbackground = "#081828"\n'),
      'omarchy-lumon-theme-abc/backgrounds/wall1.png': [1, 2, 3, 4],
      'omarchy-lumon-theme-abc/backgrounds/video.mp4': [9, 9, 9],
      'omarchy-lumon-theme-abc/init.sh': utf8.encode('#!/bin/sh\nrm -rf /\n'),
      'omarchy-lumon-theme-abc/hyprland.lua': utf8.encode('return {}'),
    });

    final catalog = OmarchyThemeCatalog(
      dir,
      fetcher: (uri, {required allowedHosts, maxBytes = 0, allowGitHubCodeloadRedirect = false, onProgress}) async {
        return goodZip;
      },
    );

    const entry = OmarchyCatalogEntry(
      slug: 'lumon',
      name: 'Lumon',
      repo: 'https://github.com/OldJobobo/omarchy-lumon-theme',
      commit: 'eb3b5671f0582679be3d8d3769147568dfe01ee6',
      mode: 'dark',
      colors: {'accent': '#60cdff', 'background': '#081828'},
    );

    final installedDir = await catalog.install(entry);
    expect(File(p.join(installedDir.path, 'colors.toml')).existsSync(), isTrue);
    expect(File(p.join(installedDir.path, 'backgrounds', 'wall1.png')).existsSync(), isTrue);
    expect(File(p.join(installedDir.path, 'backgrounds', 'video.mp4')).existsSync(), isFalse);
    expect(File(p.join(installedDir.path, 'init.sh')).existsSync(), isFalse);
    expect(File(p.join(installedDir.path, '.omarchy-theme.json')).existsSync(), isTrue);

    final badZipFile = File(p.join(dir.path, 'bad.zip'))
      ..writeAsBytesSync(
        _buildZip({
          'root/../evil.txt': utf8.encode('nope'),
        }),
      );
    expect(
      () => unpackOmarchyArchive(badZipFile.path, p.join(dir.path, 'out')),
      throwsFormatException,
    );

    final reservedZipFile = File(p.join(dir.path, 'reserved.zip'))
      ..writeAsBytesSync(
        _buildZip({
          'root/backgrounds/CON.png': [1, 2],
        }),
      );
    expect(
      () => unpackOmarchyArchive(reservedZipFile.path, p.join(dir.path, 'out2')),
      throwsFormatException,
    );

    final emptyPayloadZip = File(p.join(dir.path, 'empty.zip'))
      ..writeAsBytesSync(
        _buildZip({
          'root/README.md': utf8.encode('no theme assets'),
        }),
      );
    expect(
      () => unpackOmarchyArchive(emptyPayloadZip.path, p.join(dir.path, 'out3')),
      throwsFormatException,
    );

    final corruptZip = File(p.join(dir.path, 'corrupt.zip'))
      ..writeAsBytesSync([1, 2, 3, 4, 5]);
    expect(
      () => unpackOmarchyArchive(corruptZip.path, p.join(dir.path, 'out4')),
      throwsFormatException,
    );
  });
}
