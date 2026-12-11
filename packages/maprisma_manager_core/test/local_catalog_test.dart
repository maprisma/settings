import 'dart:convert';
import 'dart:io';

import 'package:maprisma_manager_core/maprisma_manager_core.dart';
import 'package:test/test.dart';

import 'support.dart';

void main() {
  late World w;
  setUp(() {
    w = World.create();
    w.fake('pacman', 'exit 1');
  });
  tearDown(() {
    setLocalCatalog(const []);
    w.dispose();
  });

  test('loads rust_applet and rust_standalone entries from local-apps.json and deduplicates discovery', () async {
    w.writeFile(
      w.paths.localAppsFile,
      jsonEncode({
        'apps': [
          {
            'id': 'private-applet',
            'name': 'Maprisma Private Applet',
            'preset': 'rust_applet',
            'repo': 'maprisma-private-applet',
            'github': 'maprisma/private-applet',
            'suffix': 'PrivateApplet',
            'binary': 'maprisma-private-applet',
            'scripts': ['helper.py'],
            'data': [
              {'path': '{config}/maprisma-private-applet', 'note': 'local config'},
            ],
            'units': [
              {'name': 'maprisma-private-applet.service'},
            ],
          },
          {
            'id': 'private-amp',
            'name': 'Maprisma Private Amp',
            'preset': 'rust_standalone',
            'repo': 'maprisma-private-amp',
            'github': 'maprisma/private-amp',
            'binary': 'maprisma-private-amp',
            'appId': 'io.github.ubruckhaus.MaprismaPrivateAmp',
            'morePaths': [
              {'path': '{icons}/io.github.ubruckhaus.MaprismaPrivateAmp-active-symbolic.svg', 'kind': 'file'},
            ],
            'data': ['{config}/maprisma-private-amp'],
          },
        ],
      }),
    );

    w.repo('maprisma-private-applet');
    w.repo('maprisma-private-amp');

    final core = w.core(desktop: 'Hyprland');
    expect(findApp('private-applet'), isNotNull);
    expect(findApp('private-amp'), isNotNull);

    w.install('private-applet');
    w.install('private-amp');

    final list = await core.call('apps.list');
    final applet = appOf(list, 'private-applet');
    expect(applet['state'], 'installed');
    expect(applet['bar']['has'], isTrue);
    expect(applet['sources']['inputs'][0]['github']['repo'], 'maprisma/private-applet');

    final amp = appOf(list, 'private-amp');
    expect(amp['state'], 'installed');
    expect(amp['bar']['has'], isTrue);
    expect(amp['sources']['inputs'][0]['github']['repo'], 'maprisma/private-amp');

    // Local catalog entries must not reappear as unknown discovered apps.
    final discovered = ((list['discovered'] as Map)['apps'] as List).cast<Map<String, dynamic>>();
    expect(discovered.where((d) => d['name'] == 'maprisma-private-applet' || d['name'] == 'maprisma-private-amp'), isEmpty);

    // Bar editor on Hyprland sees both tray entries.
    final bar = await core.call('bar.get');
    final barApps = {
      for (final area in (bar['areas'] as Map).values)
        for (final e in area as List)
          if (e is Map && e['app'] != null) e['app'],
      for (final e in (bar['out'] as List? ?? const []))
        if (e is Map && e['app'] != null) e['app'],
    };
    expect(barApps, containsAll(['private-applet', 'private-amp']));
  });

  test('ignores missing, malformed, oversized, and colliding local-apps.json entries safely', () {
    expect(loadLocalCatalog(w.paths), isEmpty);

    final warnings = <String>[];
    w.writeFile(w.paths.localAppsFile, '{not json');
    expect(loadLocalCatalog(w.paths, onWarning: warnings.add), isEmpty);
    expect(warnings, isNotEmpty);

    warnings.clear();
    w.writeFile(
      w.paths.localAppsFile,
      jsonEncode([
        // Collides with built-in id
        {
          'id': 'wlan',
          'name': 'Shadow WLAN',
          'preset': 'rust_standalone',
          'repo': 'maprisma-wlan-shadow',
          'binary': 'maprisma-wlan-shadow',
          'appId': 'io.github.ubruckhaus.Shadow',
        },
        // Collides with selfApp
        {
          'id': 'settings',
          'name': 'Shadow Settings',
          'preset': 'rust_standalone',
          'repo': 'maprisma-shadow',
          'binary': 'maprisma-shadow',
          'appId': 'io.github.ubruckhaus.Shadow',
        },
        // Invalid template placeholder
        {
          'id': 'bad-tpl',
          'name': 'Bad Template',
          'repo': 'maprisma-bad',
          'paths': [
            {'path': '{nonexistent}/x', 'kind': 'file'},
          ],
        },
        // Valid custom entry
        {
          'id': 'custom-ok',
          'name': 'Custom OK',
          'repo': 'maprisma-custom-ok',
          'paths': [
            {'path': '{bin}/maprisma-custom-ok', 'kind': 'executable'},
          ],
        },
        // Duplicate of earlier local entry
        {
          'id': 'custom-ok',
          'name': 'Custom Dup',
          'repo': 'maprisma-custom-dup',
          'paths': [
            {'path': '{bin}/maprisma-custom-dup', 'kind': 'executable'},
          ],
        },
      ]),
    );

    final loaded = loadLocalCatalog(w.paths, onWarning: warnings.add);
    expect(loaded.map((e) => e.id).toList(), ['custom-ok']);
    expect(warnings, hasLength(4));

    // Oversized file is ignored cleanly
    warnings.clear();
    File(w.paths.localAppsFile).writeAsStringSync('[${' ' * (256 * 1024 + 16)}]');
    expect(loadLocalCatalog(w.paths, onWarning: warnings.add), isEmpty);
    expect(warnings.single, contains('exceeds'));
  });

  test('unit names: one plain name, its file in {units}; a glob, an option or a path is refused', () {
    Map<String, dynamic> entry(String id, Object unit) => {
          'id': id,
          'name': 'Maprisma $id',
          'preset': 'custom',
          'repo': 'maprisma-$id',
          'paths': [{'path': '{bin}/maprisma-$id', 'kind': 'executable'}],
          'units': [unit],
        };
    w.writeFile(
      w.paths.localAppsFile,
      jsonEncode({
        'apps': [
          entry('ok', {'name': 'maprisma-ok.timer', 'file': '{units}/maprisma-ok.timer'}),
          entry('glob', '*.timer'),
          entry('option', '--now'),
          entry('path', '../x.service'),
          entry('elsewhere', {'name': 'maprisma-x.service', 'file': '{config}/maprisma-x.service'}),
        ],
      }),
    );
    final warnings = <String>[];
    final loaded = loadLocalCatalog(w.paths, onWarning: warnings.add);
    expect(loaded.map((e) => e.id), ['ok']);
    expect(warnings, hasLength(4));
    for (final u in ['*.timer', '--now', '../x.service']) {
      expect(validUnitName.hasMatch(u), isFalse, reason: u);
    }
  });

  test('local-apps.json: a link or a FIFO is ignored, never followed or waited on', () async {
    final real = '${w.dir}/elsewhere.json';
    File(real).writeAsStringSync(jsonEncode({'apps': []}));
    Link(w.paths.localAppsFile).createSync(real, recursive: true);
    final warnings = <String>[];
    expect(loadLocalCatalog(w.paths, onWarning: warnings.add), isEmpty);
    expect(warnings.single, contains('not a regular file'));
    Link(w.paths.localAppsFile).deleteSync();
    expect((await Process.run('mkfifo', [w.paths.localAppsFile])).exitCode, 0);
    warnings.clear();
    expect(loadLocalCatalog(w.paths, onWarning: warnings.add), isEmpty);
    expect(warnings.single, contains('not a regular file'));
  });

  test('discovered.add_to_catalog infers a Rust applet entry, persists it, and moves it out of discovered', () async {
    final repoDir = w.repo('maprisma-demo-tool');
    w.writeFile('$repoDir/Cargo.toml', '[package]\nname = "maprisma-demo-tool"\nversion = "0.1.0"\n');
    w.writeFile('$repoDir/data/io.github.ubruckhaus.CosmicMaprismaDemoTool.desktop', '[Desktop Entry]\n');
    w.writeFile('$repoDir/data/icons/maprisma-demo-tool.svg', '<svg/>');

    final core = w.core(desktop: 'Hyprland');
    final before = await core.call('apps.list');
    final discBefore = ((before['discovered'] as Map)['apps'] as List).cast<Map<String, dynamic>>();
    expect(discBefore.any((d) => d['name'] == 'maprisma-demo-tool'), isTrue);

    final added = await core.call('discovered.add_to_catalog', {'name': 'maprisma-demo-tool'});
    expect(added['added'], isTrue);
    expect(added['id'], 'demo-tool');
    expect(findApp('demo-tool'), isNotNull);

    final after = await core.call('apps.list');
    expect(appOf(after, 'demo-tool')['name'], 'Maprisma Demo Tool');
    final discAfter = ((after['discovered'] as Map)['apps'] as List).cast<Map<String, dynamic>>();
    expect(discAfter.any((d) => d['name'] == 'maprisma-demo-tool'), isFalse);

    // Persisted cleanly in local-apps.json
    final persisted = jsonDecode(File(w.paths.localAppsFile).readAsStringSync()) as Map;
    final apps = (persisted['apps'] as List).cast<Map>();
    expect(apps.single['id'], 'demo-tool');
    expect(apps.single['suffix'], 'DemoTool');
    expect(apps.single['appIcon'], 'maprisma-demo-tool');
  });
}
