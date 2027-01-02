import 'dart:io';

import 'package:maprisma_manager_core/maprisma_manager_core.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

import 'support.dart';

void main() {
  test('26 apps with unique ids, a key path per component, known dependencies', () {
    expect(catalog, hasLength(26));
    final ids = {for (final a in catalog) a.id};
    expect(ids, hasLength(26));
    expect(ids, containsAll(['maprisma', 'control', 'quick-starter', 'launcher', 'theme', 'playground', 'bluetooth', 'hue', 'llm', 'wlan', 'narrator', 'video', 'tiling', 'icons', 'shell', 'settings', 'notifier', 'clipboard', 'dictation', 'display', 'pricewatch', 'chords', 'radio', 'ai-monitor']));
    expect(findApp('hue')!.name, 'Maprisma Lights');
    expect(findApp('clipboard')!.name, 'Maprisma Clipboard');
    for (final a in catalog) {
      for (final c in a.components) {
        expect(c.paths.where((p) => p.key), hasLength(1), reason: '${a.id}/${c.id}');
        for (final dep in c.dependsOn) {
          expect(findApp(dep.split('/').first), isNotNull, reason: dep);
        }
      }
      for (final dep in a.dependsOn) {
        expect(ids, contains(dep));
      }
    }
  });

  test('every template expands under a temp HOME; nothing points into the real home', () {
    final w = World.create();
    addTearDown(w.dispose);
    final paths = w.paths;
    for (final a in catalog) {
      final all = [
        for (final c in a.components) ...[for (final ip in c.paths) ip.path, for (final ip in c.paths) ?ip.target],
        for (final d in a.data) d.path,
        for (final r in a.runtime) r.path,
        for (final m in a.processes) m.path,
        ?a.bar.kdeAutostart,
        ?a.bar.kdeTrayExe,
      ];
      for (final t in all) {
        final e = paths.expand(t);
        expect(e.startsWith(w.dir), isTrue, reason: '${a.id}: $t -> $e');
      }
    }
  });

  test('Omarchy-shared data is marked never-delete', () {
    final shared = {
      for (final a in catalog)
        for (final d in a.data)
          if (d.sharedWithOmarchy) d.path,
    };
    expect(shared, {
      '{config}/hue-lights',
      '{config}/bluetooth-monitor',
      '{config}/ubruckhaus-wlan-monitor',
      '{config}/video-trans',
      '{data}/video-trans',
      '{homeShare}/kindle-reader',
      '{home}/.config/kindle-reader',
      '{data}/ai-monitor',
      '{config}/ai-monitor',
    });
    for (final a in catalog) {
      for (final d in a.data) {
        expect(d.neverDelete, d.sharedWithOmarchy || d.keep);
      }
    }
  });

  test('bar icons: COSMIC applet ids and KDE ids as the sources have them', () {
    expect(findApp('wlan')!.bar.cosmicApplet, 'io.github.ubruckhaus.CosmicMaprismaWlanMonitor');
    expect(findApp('wlan')!.bar.kdeId, 'maprisma-wlan-monitor');
    expect(findApp('control')!.bar.kdeId, 'maprisma-control');
    expect(findApp('narrator')!.bar.kdeId, 'com.maprisma.Narrator.Tray');
    expect(findApp('theme')!.bar.kdeId, 'maprisma-theme');
    expect(findApp('launcher')!.bar.kdeKind, KdeBarKind.widgetEntry);
    expect(findApp('manager')!.bar.kdeId, 'maprisma-manager');
    expect(findApp('manager')!.bar.cosmicApplet, 'io.github.ubruckhaus.CosmicMaprismaManager');
    expect(findApp('chords')!.bar.cosmicApplet, 'io.github.ubruckhaus.CosmicMaprismaChords');
    expect(findApp('chords')!.bar.kdeId, 'maprisma-chords');
    expect(findApp('chords')!.bar.iconName, 'io.github.ubruckhaus.CosmicMaprismaChords-symbolic');
    expect(findApp('radio')!.bar.cosmicApplet, 'io.github.ubruckhaus.CosmicMaprismaRadio');
    expect(findApp('radio')!.bar.kdeId, 'maprisma-radio');
    expect(findApp('radio')!.bar.iconName, 'io.github.ubruckhaus.CosmicMaprismaRadio-symbolic');
    expect(findApp('ai-monitor')!.bar.cosmicApplet, 'io.github.ubruckhaus.CosmicMaprismaAiMonitor');
    expect(findApp('ai-monitor')!.bar.kdeId, 'maprisma-ai-monitor');
    expect(findApp('ai-monitor')!.bar.iconName, 'io.github.ubruckhaus.CosmicMaprismaAiMonitor-symbolic');
    for (final id in ['maprisma', 'tiling', 'icons', 'shell']) {
      expect(findApp(id)!.bar.none, isTrue, reason: id);
    }
  });

  test('Price Watch: from GitHub, every file install-local lays down, its timer and service', () {
    final pw = findApp('pricewatch')!;
    expect(pw.name, 'Maprisma Price Watch');
    expect(pw.inputs.single.github, 'maprisma/price-watch');
    expect(pw.release, isNull); // like Playground: updates build the GitHub source with tools/install-local
    final c = pw.components.single;
    expect(c.install, ['tools/install-local']);
    expect(c.stopsOwnProcesses, isTrue);
    expect([for (final t in c.trees) t.path], ['{lib}/maprisma-price-watch']);
    const applet = 'io.github.ubruckhaus.CosmicMaprismaPriceWatch';
    expect({for (final ip in c.paths) ip.path}, {
      '{lib}/maprisma-price-watch/maprisma-price-watch',
      '{lib}/maprisma-price-watch/bin/maprisma-price-watch-core',
      '{lib}/maprisma-price-watch/lib/libapp.so',
      '{bin}/maprisma-price-watch',
      '{bin}/maprisma-price-watch-core',
      '{bin}/maprisma-price-watch-tray',
      '{bin}/maprisma-price-watch-applet',
      '{apps}/com.maprisma.PriceWatch.desktop',
      '{apps}/$applet.desktop',
      '{icons}/com.maprisma.PriceWatch.svg',
      '{data}/icons/hicolor/symbolic/apps/com.maprisma.PriceWatch-symbolic.svg',
      for (final s in ['', '-attention', '-drops', '-paused', '-running-active']) '{icons}/$applet$s-symbolic.svg',
      '{autostart}/$applet.Tray.desktop',
      '{units}/maprisma-price-watch.service',
      '{units}/maprisma-price-watch.timer',
    });
    // the timer is stopped first; both are the installer's (a remove drops the timer's enable link)
    expect([for (final u in pw.units) u.name], ['maprisma-price-watch.timer', 'maprisma-price-watch.service']);
    expect(pw.units.where((u) => u.runtime), isEmpty);
    for (final a in catalog) {
      for (final u in a.units) {
        expect(validUnitName.hasMatch(u.name), isTrue, reason: '${a.id}: ${u.name}');
      }
    }
    expect(pw.bar.cosmicApplet, applet);
    expect(pw.bar.kdeId, 'maprisma-price-watch');
    expect(pw.bar.kdeAutostart, '{autostart}/$applet.Tray.desktop');
    expect(pw.version.installedJson, '{lib}/maprisma-price-watch/data/flutter_assets/version.json');
  });

  test('AI Monitor: from GitHub, release tarball and every file packaging/install.sh writes', () {
    final ai = findApp('ai-monitor')!;
    expect(ai.name, 'Maprisma AI Journal');
    expect(ai.appIcon, 'com.maprisma.AiMonitor');
    expect(ai.open, ['{bin}/maprisma-ai-monitor']);
    expect(ai.inputs.single.repo, 'maprisma-ai-monitor');
    expect(ai.inputs.single.github, 'maprisma/ai-monitor');
    expect(ai.release, isNotNull);
    expect(ai.release!.supported, isTrue);
    expect(ai.release!.asset('0.1.0'), 'maprisma-ai-monitor-0.1.0-x86_64.tar.gz');
    expect(ai.release!.component, 'main');
    final c = ai.components.single;
    expect(c.flutter, FlutterEnv.dir);
    expect([for (final t in c.trees) t.path], ['{home}/.local/opt/maprisma-ai-monitor']);
    const applet = 'io.github.ubruckhaus.CosmicMaprismaAiMonitor';
    expect({for (final ip in c.paths) ip.path}, {
      '{home}/.local/opt/maprisma-ai-monitor/maprisma-ai-monitor',
      '{home}/.local/opt/maprisma-ai-monitor/bin/maprisma-ai-monitor-mcp',
      '{home}/.local/opt/maprisma-ai-monitor/bin/maprisma-ai-monitor-applet',
      '{home}/.local/opt/maprisma-ai-monitor/bin/maprisma-ai-monitor-tray',
      '{home}/.local/opt/maprisma-ai-monitor/lib/libapp.so',
      '{bin}/maprisma-ai-monitor',
      '{bin}/maprisma-ai-monitor-mcp',
      '{bin}/maprisma-ai-monitor-applet',
      '{bin}/maprisma-ai-monitor-tray',
      '{apps}/com.maprisma.AiMonitor.desktop',
      '{apps}/$applet.desktop',
      '{icons}/com.maprisma.AiMonitor.svg',
      '{data}/icons/hicolor/symbolic/apps/com.maprisma.AiMonitor-symbolic.svg',
      '{icons}/$applet-symbolic.svg',
      '{icons}/$applet-active-symbolic.svg',
      '{icons}/$applet-paused-symbolic.svg',
      '{autostart}/$applet.Tray.desktop',
    });
    expect(ai.bar.cosmicApplet, applet);
    expect(ai.bar.kdeId, 'maprisma-ai-monitor');
    expect(ai.bar.kdeAutostart, '{autostart}/$applet.Tray.desktop');
    expect(ai.version.installedJson, '{home}/.local/opt/maprisma-ai-monitor/data/flutter_assets/version.json');
    expect(ai.version.folderFile, 'flutter_app/pubspec.yaml');
  });

  test('AI Monitor source install command aborts if tools/build-release.py fails even with an older tarball in dist/', () async {
    final w = World.create();
    addTearDown(w.dispose);
    final repo = Directory(p.join(w.dir, 'ai-monitor-src'))..createSync(recursive: true);
    w.writeFile(p.join(repo.path, 'tools/build-release.py'), 'import sys; sys.exit(42)\n');
    // Put a valid older tarball with an install.sh that creates a marker file if executed.
    final stage = Directory(p.join(w.dir, 'stage/maprisma-ai-monitor-0.0.1'))..createSync(recursive: true);
    final marker = p.join(w.dir, 'ran-old-install');
    w.writeFile(p.join(stage.path, 'install.sh'), '#!/bin/sh\ntouch "$marker"\n', mode: '755');
    Directory(p.join(repo.path, 'dist')).createSync(recursive: true);
    final tarRes = Process.runSync('tar', ['-czf', p.join(repo.path, 'dist/maprisma-ai-monitor-0.0.1-x86_64.tar.gz'), '-C', p.join(w.dir, 'stage'), 'maprisma-ai-monitor-0.0.1']);
    expect(tarRes.exitCode, 0);

    final cmd = findApp('ai-monitor')!.components.single.install;
    final res = await Process.run(cmd.first, cmd.skip(1).toList(), workingDirectory: repo.path);
    expect(res.exitCode, 42);
    expect(File(marker).existsSync(), isFalse);
  });

  test('Flutter environment per app: Theme a folder, Narrator/Video the executable', () {
    expect(findApp('theme')!.components.single.flutter, FlutterEnv.dir);
    expect(findApp('narrator')!.components.single.flutter, FlutterEnv.executable);
    expect(findApp('video')!.components.single.flutter, FlutterEnv.executable);
  });

  test('interpreted helpers are matched by script path, not by interpreter', () {
    final wlan = findApp('wlan')!;
    expect(wlan.processes.where((m) => m.kind == MatchKind.script).map((m) => m.path), ['{data}/maprisma-wlan-monitor/scripts/wlan-monitor.py']);
    for (final a in catalog) {
      for (final m in a.processes) {
        expect(m.path, isNot(contains('python')), reason: a.id);
      }
    }
  });

  test('Maprisma Shell: Hyprland only; its qs instance is matched by config, not every Quickshell', () {
    final bar = findApp('shell')!;
    expect(bar.desktops, {DesktopId.hyprland});
    expect(bar.inputs.single.github, 'maprisma/shell');
    final m = bar.processes.single;
    const dir = '/h/.config/quickshell/maprisma-shell';
    ProcInfo proc(String exe, List<String> argv) => ProcInfo(1, 1000, exe, argv, 1);
    quickshellConfigRoot = '/h/.config/quickshell';
    addTearDown(() => quickshellConfigRoot = null);
    expect(processMatches(m, dir, proc('/usr/bin/quickshell', ['qs', '-c', 'maprisma-shell', '-n', '-d'])), isTrue);
    expect(processMatches(m, dir, proc('/usr/bin/quickshell', ['quickshell', '--config=maprisma-shell'])), isTrue);
    expect(processMatches(m, dir, proc('/usr/bin/quickshell', ['qs', '-p', '$dir/shell.qml'])), isTrue);
    expect(processMatches(m, dir, proc('/usr/bin/quickshell', ['qs', '-c', 'caelestia', '-n', '-d'])), isFalse);
    expect(processMatches(m, dir, proc('/usr/bin/nvim', ['nvim', '-c', 'maprisma-shell'])), isFalse);
    expect(processMatches(m, dir, proc('/usr/bin/quickshell', ['qs', '-p', '/elsewhere/maprisma-shell/shell.qml'])), isFalse);
    // a temp HOME's bar folder never claims the user's running `qs -c maprisma-shell`
    expect(processMatches(m, '/tmp/x/.config/quickshell/maprisma-shell', proc('/usr/bin/quickshell', ['qs', '-c', 'maprisma-shell'])), isFalse);
  });
}
