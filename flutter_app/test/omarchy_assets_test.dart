import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:maprisma_manager/omarchy_theme_catalog.dart';

void main() {
  const sha = '00f0526ba500a1586acefc0c1936096e363f1aa5';
  OmarchyCatalogEntry theme(bool video) => parseOmarchyCatalogJson(
    jsonEncode({
      'schema_version': 1,
      'themes': [
        {
          'slug': 'aura',
          'name': 'Aura',
          'commit': sha,
          'repo': 'https://github.com/bjarneo/omarchy-aura-theme',
          'backgrounds': {'has_video': false},
          if (video) 'installed_files': ['backgrounds/intros/moon.mp4'],
        },
      ],
    }),
  ).single;
  Map<String, Object> blob(
    String path, {
    int size = 1,
    String mode = '100644',
  }) => {'path': path, 'type': 'blob', 'mode': mode, 'size': size};
  late Directory root;
  late List<String> calls;
  setUp(() {
    root = Directory.systemTemp.createTempSync('theme-assets-');
    calls = [];
  });
  tearDown(() => root.deleteSync(recursive: true));
  OmarchyThemeCatalog catalog(List<Object> tree, {bool truncated = false}) =>
      OmarchyThemeCatalog(
        root,
        fetcher:
            (
              uri, {
              required allowedHosts,
              maxBytes = 0,
              allowGitHubCodeloadRedirect = false,
              onProgress,
            }) async {
              calls.add(uri.host);
              expect(allowedHosts, {uri.host});
              expect(uri.pathSegments.join('/'), contains(sha));
              if (uri.host == 'github.com') {
                throw const OmarchyResponseTooLarge();
              }
              if (uri.host == 'api.github.com') {
                expect(uri.queryParameters['recursive'], '1');
                return utf8.encode(
                  jsonEncode({'tree': tree, 'truncated': truncated}),
                );
              }
              expect(uri.host, 'raw.githubusercontent.com');
              expect(uri.pathSegments.take(3), [
                'bjarneo',
                'omarchy-aura-theme',
                sha,
              ]);
              expect(maxBytes, 1);
              return [42];
            },
      );
  for (final video in [true, false]) {
    test(
      video
          ? 'skip ZIP for nested intro videos'
          : 'retry oversized ZIP selectively',
      () async {
        final dir = await catalog([
          blob('colors.toml'),
          blob('backgrounds/moon #1.webp'),
          blob('backgrounds/intros/moon.mp4', size: maxArchiveBytes + 1),
          blob('script.sh'),
          {'path': 'extras', 'type': 'commit', 'mode': '160000'},
        ]).install(theme(video));
        expect(calls, [
          if (!video) 'github.com',
          'api.github.com',
          'raw.githubusercontent.com',
          'raw.githubusercontent.com',
        ]);
        expect(File('${dir.path}/backgrounds/moon #1.webp').readAsBytesSync(), [
          42,
        ]);
        expect(File('${dir.path}/.omarchy-theme.json').existsSync(), isTrue);
      },
    );
  }
  test(
    'reject unsafe or incomplete trees before downloading any assets',
    () async {
      for (final invalid in [
        blob('../colors.toml'),
        blob('backgrounds/a\\b.png'),
        blob('COLORS.toml'),
        blob('preview.png', mode: '120000'),
        blob('preview.png', size: 17000000),
      ]) {
        await expectLater(
          catalog([blob('colors.toml'), invalid]).install(theme(true)),
          throwsFormatException,
        );
      }
      await expectLater(
        catalog([blob('colors.toml')], truncated: true).install(theme(true)),
        throwsFormatException,
      );
      expect(calls, everyElement('api.github.com'));
      expect(root.listSync(), isEmpty);
    },
  );
}
