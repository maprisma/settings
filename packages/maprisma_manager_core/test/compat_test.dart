import 'dart:convert';
import 'dart:io';

import 'package:maprisma_core_kit/net.dart';
import 'package:maprisma_manager_core/maprisma_manager_core.dart';
import 'package:test/test.dart';

import 'support.dart';

final class _FakeFetcher implements Fetcher {
  _FakeFetcher(this.reply);
  Reply? reply;
  Object? error;
  int calls = 0;

  @override
  Future<Reply> get(String url, {Map<String, String> headers = const {}, int maxBytes = 8 << 20, String? etag}) async {
    calls++;
    if (error != null) throw error!;
    return reply!;
  }
}

void main() {
  group('compat version & advisory matching', () {
    test('normalizes Arch epochs/pkgrels and compares versions', () {
      expect(normalizeCompatVersion('1:1.12.0-1.1'), '1.12.0');
      expect(compareCompatVersions('1:1.12.0-1.1', '1.12.0'), 0);
      expect(compareCompatVersions('1:1.12.0-1.1', '1.11.0'), greaterThan(0));
      expect(compareCompatVersions('0.5.0', '0.6.0'), lessThan(0));
    });

    test('matches valid advisories, skips malformed entries & control chars, and keeps stable keys across pkgrel', () {
      final manifest = {
        'schema': 1,
        'advisories': [
          'not-a-map',
          {
            'id': 'bad-min-version',
            'desktops': ['cosmic'],
            'trigger': {'package': 'cosmic-comp', 'min_version': 123}, // numeric: must skip, never throw
            'affected_apps': [{'id': 'bluetooth'}],
          },
          {
            'id': 'draft-should-skip',
            'severity': 'warning',
            'status': 'draft',
            'desktops': ['cosmic'],
            'trigger': {'package': 'cosmic-comp', 'min_version': '1.12.0'},
            'affected_apps': [{'id': 'bluetooth'}],
            'title': {'en': 'Draft only'},
          },
          {
            'id': 'cosmic-1.12-applets',
            'severity': 'warning',
            'status': 'fix_available',
            'desktops': ['cosmic'],
            'trigger': {'package': 'cosmic-comp', 'min_version': '1.12.0', 'max_version': null},
            'affected_apps': [
              {'id': 'bluetooth', 'fixed_in': '0.6.0'},
              {'id': 'wlan', 'fixed_in': '0.6.0'},
            ],
            'title': {'en': 'COSMIC\x1b[31m 1.12 applet fix'},
            'hint': {'en': 'Update applet\nfor COSMIC 1.12'},
          },
        ],
      };

      final findingsA = evaluateCompatAdvisories(
        manifest: manifest,
        desktop: 'cosmic',
        installedPackages: const {'cosmic-comp': '1:1.12.0-1.1'},
        installedApps: const {'bluetooth': '0.5.0', 'wlan': '0.6.0'},
        language: 'en',
      );
      final findingsB = evaluateCompatAdvisories(
        manifest: manifest,
        desktop: 'cosmic',
        installedPackages: const {'cosmic-comp': '1:1.12.0-2.1'}, // pkgrel rebuild
        installedApps: const {'bluetooth': '0.5.0', 'wlan': '0.6.0'},
        language: 'en',
      );
      expect(findingsA.length, 1);
      expect(findingsA.single['app'], 'bluetooth');
      expect(findingsA.single['kind'], 'fix_available');
      expect(findingsA.single['title'], isNot(contains('\x1b')));
      expect(findingsA.single['hint'], contains('0.6.0'));
      // Key remains identical across pkgrel rebuilds.
      expect(findingsA.single['key'], 'advisory:cosmic-1.12-applets:bluetooth');
      expect(findingsB.single['key'], findingsA.single['key']);
    });

    test('CompatService caches, invalidates on app update/language change, handles offline & non-Arch, defers on db.lck', () async {
      final world = World.create();
      addTearDown(world.dispose);
      addTearDown(() => configureLanguage('en'));

      final notifyLog = File('${world.dir}/notify.log');
      world.fake('pacman', 'echo "cosmic-comp 1:1.12.0-1.1"');
      world.fake('notify-send', 'echo "\$@" >> "${notifyLog.path}"');

      // Install `settings` with version 0.15.2.
      final settingsBin = File(world.paths.expand('{lib}/maprisma-settings/maprisma-settings'))
        ..createSync(recursive: true)
        ..writeAsStringSync('#!/bin/sh\n');
      Process.runSync('chmod', ['+x', settingsBin.path]);
      final verFile = File(world.paths.expand('{lib}/maprisma-settings/data/flutter_assets/version.json'))
        ..createSync(recursive: true)
        ..writeAsStringSync('{"version":"0.15.2"}');

      final feedBody = jsonEncode({
        'schema': 1,
        'advisories': [
          {
            'id': 'cosmic-1.12-test',
            'severity': 'warning',
            'status': 'fix_available',
            'desktops': ['cosmic'],
            'trigger': {'package': 'cosmic-comp', 'min_version': '1.12.0'},
            'affected_apps': [
              {'id': 'settings', 'fixed_in': '0.16.0'},
            ],
            'title': {'en': 'COSMIC 1.12 notice', 'de': 'COSMIC 1.12 Hinweis'},
            'hint': {'en': 'Update for COSMIC 1.12', 'de': 'Für COSMIC 1.12 aktualisieren'},
          },
        ],
      });

      final fetcher = _FakeFetcher(Reply(200, feedBody, etag: '"v1"'));
      final ctx = Ctx(
        paths: world.paths,
        environment: world.env(extra: {'XDG_CURRENT_DESKTOP': 'COSMIC'}),
        desktop: DesktopId.cosmic,
      );
      final svc = CompatService(
        ctx,
        fetcher: fetcher,
        pacmanPollInterval: Duration.zero,
        pacmanSettleDelay: Duration.zero,
        pacmanMaxWait: Duration.zero,
      );

      // 1. First check notifies once.
      final first = await svc.check(forceFeed: true, notify: true);
      expect((first['findings'] as List).length, 1);
      expect(notifyLog.readAsLinesSync().length, 1);

      // 2. Second check does not duplicate notification; banner dismiss only hides banner, not findings.
      await svc.check(forceFeed: false, notify: true);
      expect(notifyLog.readAsLinesSync().length, 1);
      final dismissed = await svc.dismiss({'banner': true});
      expect(dismissed['bannerDismissed'], isTrue);
      expect((dismissed['findings'] as List).length, 1);

      // 3. Language switch invalidates cached report immediately (reusing cached feed offline).
      fetcher.error = const SocketException('offline');
      configureLanguage('de');
      final deReport = await svc.status();
      expect(((deReport['findings'] as List).single as Map)['title'], 'COSMIC 1.12 Hinweis');

      // 4. Updating app to fixed version 0.16.0 clears finding immediately on status().
      verFile.writeAsStringSync('{"version":"0.16.0"}');
      final afterUpdate = await svc.status();
      expect((afterUpdate['findings'] as List), isEmpty);

      // 5. Locked pacman db.lck defers --wait-pacman check safely without false positives.
      final lockFile = File(world.paths.sys('/var/lib/pacman/db.lck'))..createSync(recursive: true);
      final deferred = await svc.check(waitForPacman: true, allowNetwork: false);
      expect(deferred['deferred'], 'pacman_locked');
      lockFile.deleteSync();
    });

    test('handles non-Arch system without pacman cleanly', () async {
      final world = World.create();
      addTearDown(world.dispose);
      final ctx = Ctx(paths: world.paths, environment: world.env(), desktop: DesktopId.hyprland);
      final svc = CompatService(ctx, fetcher: _FakeFetcher(Reply(200, '{"schema":1,"advisories":[]}')));
      final r = await svc.check(forceFeed: true);
      expect(r['packages'], isEmpty);
      expect(r['findings'], isEmpty);
    });

    test('handles 304 Not Modified, KDE Plasma API probe, and skips notifications when background is off', () async {
      final world = World.create();
      addTearDown(world.dispose);

      final notifyLog = File('${world.dir}/notify.log');
      world.fake('pacman', 'echo "plasma-desktop 7.0.0-1"');
      world.fake('notify-send', 'echo "\$@" >> "${notifyLog.path}"');

      // Install `tiling` with Plasma 6 metadata while Plasma 7 is reported.
      world.install('tiling');
      world.writeFile(
        '${world.paths.data}/kwin/scripts/maprisma-tiling/metadata.json',
        jsonEncode({'X-Plasma-API-Minimum-Version': '6.0'}),
      );
      // Disable background checks in settings.json.
      world.writeFile(world.paths.settingsFile, jsonEncode({'compat_background': false}));

      final fetcher = _FakeFetcher(Reply(200, '{"schema":1,"advisories":[]}', etag: '"e1"'));
      final ctx = Ctx(paths: world.paths, environment: world.env(desktop: 'KDE'), desktop: DesktopId.kde);
      final svc = CompatService(ctx, fetcher: fetcher);

      final first = await svc.check(forceFeed: true, notify: true);
      expect((first['findings'] as List).any((f) => (f as Map)['id'] == 'local-kde-tiling-api'), isTrue);
      // Background is disabled -> must NOT emit notification.
      expect(notifyLog.existsSync(), isFalse);

      // 304 Not Modified keeps cached feed cleanly.
      fetcher.reply = Reply(304, '', etag: '"e1"');
      final second = await svc.check(forceFeed: true);
      expect(second['feedStatus'], 'not_modified');
    });
  });
}
