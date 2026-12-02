// Hostile-input / regression tests for Maprisma Settings 0.15.0: the Hyprland hook on Omarchy
// (hyprland.lua, a stale hypr-user.lua, idempotent, symlinks refused, under the lock), the
// temporary files of atomicWrite (unguessable, exclusive, never through a symlink), files opened
// first and checked on the opened descriptor (lock file, capped reads), and the Apps page's
// leftover Lows (not valid UTF-8 opens and autostarts, folder listings stop at the cap).
import 'dart:convert';
import 'dart:io';

import 'package:maprisma_manager_core/maprisma_manager_core.dart';
import 'package:maprisma_manager_core/src/ai/posix.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

import 'fakes.dart';
import 'support.dart';

void main() {
  late World w;
  setUp(() {
    w = World.create();
    fakeHypr(w);
  });
  tearDown(() => w.dispose());

  String hypr(String name) => p.join(w.home, '.config/hypr', name);
  Matcher refused() => throwsA(isA<RouteError>().having((e) => e.code, 'code', 'refused'));
  int count(String text, String part) => part.allMatches(text).length;
  const omarchyMain = '-- Omarchy\ndofile((os.getenv("OMARCHY_PATH") or "/usr/share/omarchy") .. "/default/hypr/bootstrap.lua")\nrequire("hypr.monitors")\n';
  const oldRequire = 'pcall(require, "hypr-manager") -- Maprisma Settings: Displays, Input devices, Animations (keep last)';

  group('Hyprland hook on Omarchy', () {
    test('a stale hypr-user.lua (made by 0.14.x, never loaded) no longer takes the hook: hyprland.lua does, once', () async {
      w.writeFile(hypr('hyprland.lua'), omarchyMain);
      w.writeFile(hypr('hypr-user.lua'), '-- Personal Hyprland settings, loaded last (from hyprland.lua)\n\n$oldRequire\n');
      final core = w.core(desktop: 'Hyprland');
      await core.call('input.set', {'key': 'repeat_rate', 'value': 40});
      await core.call('input.set', {'key': 'repeat_rate', 'value': 45});
      final main = File(hypr('hyprland.lua')).readAsStringSync();
      expect(main, startsWith(omarchyMain));
      expect(count(main, 'hypr-manager.lua")'), 1);
      expect(main, contains('pcall(dofile, "${hypr('hypr-manager.lua')}")'));
      // the old file is left as it was
      expect(File(hypr('hypr-user.lua')).readAsStringSync(), contains(oldRequire));
      expect(File(hypr('hypr-manager.lua')).readAsStringSync(), contains('45'));
    });

    test('a hyprland.lua that loads hypr-user.lua keeps the hook in hypr-user.lua', () async {
      w.writeFile(hypr('hyprland.lua'), '-- main\npcall(require, "hypr-user")\n');
      w.writeFile(hypr('hypr-user.lua'), '-- mine\n');
      await w.core(desktop: 'Hyprland').call('input.set', {'key': 'repeat_rate', 'value': 40});
      expect(File(hypr('hyprland.lua')).readAsStringSync(), '-- main\npcall(require, "hypr-user")\n');
      expect(File(hypr('hypr-user.lua')).readAsStringSync(), contains(oldRequire));
    });

    test('a commented-out hook line does not count: the live line is added (once)', () async {
      w.writeFile(hypr('hyprland.lua'), '$omarchyMain-- pcall(dofile, "${hypr('hypr-manager.lua')}")\n');
      final core = w.core(desktop: 'Hyprland');
      await core.call('input.set', {'key': 'repeat_rate', 'value': 40});
      await core.call('input.set', {'key': 'repeat_rate', 'value': 41});
      final main = File(hypr('hyprland.lua')).readAsStringSync();
      expect(RegExp(r'^pcall\(dofile, ', multiLine: true).allMatches(main).length, 1);
      expect(loadsHyprManager(main), isTrue);
    });

    test('a symlinked hyprland.lua is refused before hyprland.json or hypr-manager.lua is written', () async {
      final real = p.join(w.home, 'dotfiles', 'hyprland.lua');
      w.writeFile(real, omarchyMain);
      Directory(hypr('')).createSync(recursive: true);
      Link(hypr('hyprland.lua')).createSync(real);
      await expectLater(w.core(desktop: 'Hyprland').call('input.set', {'key': 'repeat_rate', 'value': 40}), refused());
      expect(File(real).readAsStringSync(), omarchyMain);
      expect(File(hypr('hypr-manager.lua')).existsSync(), isFalse);
      expect(File(p.join(w.home, '.config/maprisma-settings/hyprland.json')).existsSync(), isFalse);
    });

    test('the hook is added under the state lock: two pages changing at once add one line', () async {
      w.writeFile(hypr('hyprland.lua'), omarchyMain);
      final core = w.core(desktop: 'Hyprland');
      await Future.wait([
        core.call('input.set', {'key': 'repeat_rate', 'value': 40}),
        core.call('animations.set', {'key': 'windows.speed', 'value': 2}),
        core.call('displays.store', {'output': 'HDMI-A-1', 'scale': 1.25}),
      ]);
      expect(count(File(hypr('hyprland.lua')).readAsStringSync(), 'hypr-manager.lua")'), 1);
    });

    test('Shortcuts use the same choice: hyprland.lua on Omarchy even with a stale hypr-user.lua', () async {
      w.writeFile(hypr('hyprland.lua'), omarchyMain);
      w.writeFile(hypr('hypr-user.lua'), '-- stale\n');
      w.fake('hyprctl', 'case "\$1" in binds) echo "" ;; configerrors) ;; *) echo ok ;; esac\n');
      await w.core(desktop: 'Hyprland').call('shortcuts.add',
          {'mods': ['SUPER', 'SHIFT'], 'key': 'X', 'description': 'x', 'action_kind': 'command', 'action_value': 'echo hi'});
      expect(File(hypr('hyprland.lua')).readAsStringSync().split('\n').any(hasShortcutsHookMarker), isTrue);
      expect(File(hypr('hypr-user.lua')).readAsStringSync(), '-- stale\n');
    });

    test('hyprHookFile: neither file, only one, both', () {
      final dir = hypr('');
      expect(hyprHookFile(dir), isNull);
      w.writeFile(hypr('hypr-user.lua'), '');
      expect(hyprHookFile(dir), hypr('hypr-user.lua'));
      w.writeFile(hypr('hyprland.lua'), '-- require("hypr-user") commented out\n');
      expect(hyprHookFile(dir), hypr('hyprland.lua'));
      w.writeFile(hypr('hyprland.lua'), 'require("hypr-user")\n');
      expect(hyprHookFile(dir), hypr('hypr-user.lua'));
      File(hypr('hypr-user.lua')).deleteSync();
      expect(hyprHookFile(dir), hypr('hyprland.lua'));
    });
  });

  group('atomicWrite: temporary files', () {
    test('a symlink planted at the old predictable temp name is never written through', () {
      final dir = p.join(w.home, 'cfg');
      Directory(dir).createSync(recursive: true);
      final victim = p.join(w.home, 'victim.txt');
      File(victim).writeAsStringSync('keep');
      // 0.14.x wrote to exactly this name (no O_EXCL, following links)
      Link(p.join(dir, '.out.json.maprisma-settings.$pid.tmp')).createSync(victim);
      atomicWrite(p.join(dir, 'out.json'), 'new');
      expect(File(victim).readAsStringSync(), 'keep');
      expect(File(p.join(dir, 'out.json')).readAsStringSync(), 'new');
      final left = Directory(dir).listSync().map((e) => p.basename(e.path)).where((n) => n.endsWith('.tmp') && !n.contains('.$pid.tmp'));
      expect(left, isEmpty);
    });

    test('temp names are unguessable and a symlink at the target is replaced, not followed', () {
      final dir = p.join(w.home, 'cfg');
      Directory(dir).createSync(recursive: true);
      final victim = p.join(w.home, 'victim.txt');
      File(victim).writeAsStringSync('keep');
      Link(p.join(dir, 'out.json')).createSync(victim);
      atomicWrite(p.join(dir, 'out.json'), 'new');
      expect(File(victim).readAsStringSync(), 'keep');
      expect(FileSystemEntity.isLinkSync(p.join(dir, 'out.json')), isFalse);
      expect(File(p.join(dir, 'out.json')).readAsStringSync(), 'new');
    });

    test('mode: exact bits when given, the umask\'s otherwise', () {
      final f = p.join(w.home, 'cfg', 'private.conf');
      atomicWriteBytesTo(f, utf8.encode('x'), mode: 0x180);
      expect(File(f).statSync().mode & 0x1ff, 0x180);
      atomicWrite(f, 'y', mode: 0x1a4);
      expect(File(f).statSync().mode & 0x1ff, 0x1a4);
    });

    test('Posix.writeNew refuses an existing file and a symlink (O_EXCL | O_NOFOLLOW)', () {
      final f = p.join(w.home, 'exists');
      File(f).writeAsStringSync('old');
      expect(Posix.instance.writeNew(f, utf8.encode('new')), isFalse);
      expect(File(f).readAsStringSync(), 'old');
      final l = p.join(w.home, 'dangling');
      Link(l).createSync(p.join(w.home, 'created-through-link'));
      expect(Posix.instance.writeNew(l, utf8.encode('new')), isFalse);
      expect(File(p.join(w.home, 'created-through-link')).existsSync(), isFalse);
    });
  });

  group('opened first, checked on the opened file', () {
    test('readTextCapped: a FIFO never blocks, a link is refused with followLinks: false', () async {
      final fifo = p.join(w.home, 'fifo');
      expect(Process.runSync('mkfifo', [fifo]).exitCode, 0);
      expect(readTextCapped(File(fifo)), isNull);
      expect(readBytesCapped(File(fifo)), isNull);
      final real = p.join(w.home, 'real.txt');
      File(real).writeAsStringSync('hi');
      final link = p.join(w.home, 'link.txt');
      Link(link).createSync(real);
      expect(readTextCapped(File(link)), 'hi');
      expect(readTextCapped(File(link), followLinks: false), isNull);
      File(real).writeAsStringSync('x' * 2000);
      expect(readTextCapped(File(real), maxBytes: 1000), isNull);
    });

    test('openOwnRegular: a FIFO, a symlink and a folder give null at once; a regular file opens', () {
      final fifo = p.join(w.home, 'lockfifo');
      expect(Process.runSync('mkfifo', [fifo]).exitCode, 0);
      expect(Posix.instance.openOwnRegular(fifo), isNull);
      final real = p.join(w.home, 'elsewhere');
      final link = p.join(w.home, 'locklink');
      Link(link).createSync(real);
      expect(Posix.instance.openOwnRegular(link), isNull);
      expect(File(real).existsSync(), isFalse);
      Directory(p.join(w.home, 'lockdir')).createSync();
      expect(Posix.instance.openOwnRegular(p.join(w.home, 'lockdir')), isNull);
      final raf = Posix.instance.openOwnRegular(p.join(w.home, 'lockfile'));
      expect(raf, isNotNull);
      raf!.lockSync(FileLock.exclusive);
      raf.closeSync();
    });

    test('the state lock: a FIFO there is refused at once (never blocks), a regular one works', () async {
      final lock = p.join(w.paths.managerState, 'lock');
      Directory(w.paths.managerState).createSync(recursive: true);
      expect(Process.runSync('mkfifo', [lock]).exitCode, 0);
      await expectLater(withStateLock(w.paths, () async => 1).timeout(const Duration(seconds: 5)), refused());
      File(lock).deleteSync();
      expect(await withStateLock(w.paths, () async => 2), 2);
      expect(FileSystemEntity.typeSync(lock, followLinks: false), FileSystemEntityType.file);
    });
  });

  group('Apps page Lows', () {
    test('an entry that is not valid UTF-8 opens and autostarts (bytes copied unchanged), not "missing"', () async {
      final marker = p.join(w.home, 'opened');
      w.writeFile(p.join(w.fakeBin, 'latinapp'), '#!/bin/sh\necho ok > "$marker"\n', mode: '755');
      final bytes = [...utf8.encode('[Desktop Entry]\nType=Application\nName=Caf'), 0xe9, ...utf8.encode('\nExec=latinapp\n')];
      Directory(w.paths.apps).createSync(recursive: true);
      File(p.join(w.paths.apps, 'latin.desktop')).writeAsBytesSync(bytes);
      final core = w.core(extra: {'XDG_DATA_DIRS': '/usr/share'});
      final ids = [for (final a in ((await core.call('system_apps.list'))['apps'] as List).cast<Map>()) a['id']];
      expect(ids, contains('latin.desktop'));
      await core.call('system_apps.autostart', {'id': 'latin.desktop', 'on': true});
      expect(File(p.join(w.paths.autostart, 'latin.desktop')).readAsBytesSync(), bytes);
      final apps = ((await core.call('system_apps.list'))['apps'] as List).cast<Map<String, dynamic>>();
      expect(apps.firstWhere((a) => a['id'] == 'latin.desktop')['autostart'], isTrue);
      expect((await core.call('system_apps.open', {'id': 'latin.desktop'}))['opened'], isTrue);
      for (var i = 0; i < 50 && !File(marker).existsSync(); i++) {
        await Future<void>.delayed(const Duration(milliseconds: 100));
      }
      expect(File(marker).existsSync(), isTrue);
    });

    test('listDirCapped stops at the cap and reads an unreadable folder as empty', () async {
      final dir = Directory(p.join(w.home, 'many'))..createSync();
      for (var i = 0; i < 60; i++) {
        File(p.join(dir.path, 'f$i.desktop')).writeAsStringSync('');
      }
      expect((await listDirCapped(dir, 25)).length, 25);
      expect((await listDirCapped(dir, 1000)).length, 60);
      expect(await listDirCapped(Directory(p.join(w.home, 'nope')), 10), isEmpty);
      expect(maxListedEntries, 20000);
    });
  });

  group('agy round 1 (Appearance)', () {
    List<String> log(String n) {
      final f = File(p.join(w.home, n));
      return f.existsSync() ? f.readAsLinesSync() : const [];
    }

    void gs(String key, String value) => w.writeFile(p.join(w.home, 'gs', key), '$value\n');

    test('cursor: an option-like or path-like theme from gsettings never reaches hyprctl, a path or hyprland.json', () async {
      fakeAppearance(w, omarchy: true);
      w.writeFile(hypr('hyprland.lua'), omarchyMain);
      for (final bad in ["'--batch'", "'../../../etc'", "''", "'/tmp/x'"]) {
        gs('cursor-theme', bad);
        File(p.join(w.home, '.config/maprisma-settings/hyprland.json')).parent.createSync(recursive: true);
        File(p.join(w.home, '.config/maprisma-settings/hyprland.json')).writeAsStringSync('{}');
        final core = w.core(desktop: 'Hyprland');
        final got = await core.call('appearance.get');
        expect((got['cursor'] as Map)['theme'], 'default', reason: bad);
        await core.call('appearance.set', {'key': 'cursor.size', 'value': 32});
        expect(log('hyprctl.log').last, 'setcursor default 32', reason: bad);
        final state = jsonDecode(File(p.join(w.home, '.config/maprisma-settings/hyprland.json')).readAsStringSync()) as Map;
        expect(state['cursor'], {'theme': 'default', 'size': 32, 'hyprcursor': false}, reason: bad);
      }
    });

    test('cursor (KDE): a bad kcminputrc theme falls back to breeze_cursors; values go after "--"', () async {
      fakeAppearance(w, kde: true);
      w.writeFile(p.join(w.home, '.config/kcminputrc'), '[Mouse]\ncursorTheme=-x\ncursorSize=999999\n');
      final core = w.core(desktop: 'KDE');
      final got = await core.call('appearance.get');
      expect(got['cursor'], allOf(containsPair('theme', 'breeze_cursors'), containsPair('size', 24)));
      await core.call('appearance.set', {'key': 'cursor.size', 'value': 48});
      expect(log('kwrite.log').last, '--file kcminputrc --group Mouse --key cursorSize -- 48');
      expect(log('plasma.log').last, 'breeze_cursors');
    });

    test('font families: option-like and control-character names are not offered (so never set)', () async {
      fakeAppearance(w);
      w.fake('fc-list', "printf -- '--delete\\nEvil\\177Name\\nInter\\n-x,alias\\n'");
      final r = await w.core(desktop: 'GNOME').call('appearance.get');
      expect((r['fonts'] as Map)['families'], ['Inter']);
      expect(AppearanceFontsService.saneFamily('-x'), isFalse);
      expect(AppearanceFontsService.saneFamily('A\nB'), isFalse);
      expect(AppearanceFontsService.saneFamily('Noto Sans'), isTrue);
    });

    test('gsettings values lose control characters: no line can be added to settings.ini', () async {
      expect(AppearanceFontsService.gvParse("'Evil\r[Settings]\x1b 11'"), 'Evil[Settings] 11');
      fakeAppearance(w);
      w.writeFile(p.join(w.home, '.config/gtk-3.0/settings.ini'), '[Settings]\ngtk-font-name=Cantarell 11\ngtk-theme-name=Adwaita\n');
      gs('font-name', "'Cantarell\r 11'");
      await w.core(desktop: 'GNOME').call('appearance.set', {'key': 'interface.size', 'value': 12});
      final ini = File(p.join(w.home, '.config/gtk-3.0/settings.ini')).readAsStringSync();
      expect(ini, '[Settings]\ngtk-font-name=Cantarell 12\ngtk-theme-name=Adwaita\n');
    });

    test('foot.ini: a monospace family with fontconfig syntax is not written there', () async {
      fakeAppearance(w);
      w.fake('fc-list', "printf 'Evil:size=99\\nHack\\n'");
      const foot = '[main]\nfont=Hack:size=11\n';
      w.writeFile(p.join(w.home, '.config/foot/foot.ini'), foot);
      final core = w.core(desktop: 'Hyprland');
      await core.call('appearance.set', {'key': 'monospace.family', 'value': 'Evil:size=99'});
      expect(File(p.join(w.home, '.config/foot/foot.ini')).readAsStringSync(), foot);
      await core.call('appearance.set', {'key': 'monospace.family', 'value': 'Hack'});
    });

    group('shell.toml', () {
      String toml() => p.join(w.home, '.config/omarchy/shell.toml');
      setUp(() {
        fakeAppearance(w, omarchy: true);
        w.writeFile(hypr('hyprland.lua'), omarchyMain);
      });

      test('too large or not UTF-8: refused and left as it was (never replaced by our lines alone)', () async {
        final core = w.core(desktop: 'Hyprland');
        final big = '[font]\nbase-size = 14\n${'# x\n' * 300000}';
        w.writeFile(toml(), big);
        await expectLater(core.call('appearance.set', {'key': 'shell.text', 'value': '#112233'}), refused());
        expect(File(toml()).readAsStringSync(), big);
        final bytes = [...utf8.encode('[font]\nbase-size = 14\n# caf'), 0xe9, 10];
        File(toml()).writeAsBytesSync(bytes);
        await expectLater(core.call('appearance.set', {'key': 'shell.text', 'value': '#112233'}), refused());
        await expectLater(core.call('appearance.reset', {'group': 'shellText'}), refused());
        expect(File(toml()).readAsBytesSync(), bytes);
      });

      test('a symlink or FIFO is refused at once; a regular file is written in place (same file)', () async {
        final core = w.core(desktop: 'Hyprland');
        final real = p.join(w.home, 'elsewhere.toml');
        w.writeFile(real, '[font]\nbase-size = 14\n');
        Directory(p.dirname(toml())).createSync(recursive: true);
        Link(toml()).createSync(real);
        await expectLater(core.call('appearance.set', {'key': 'shell.text', 'value': '#112233'}), refused());
        expect(File(real).readAsStringSync(), '[font]\nbase-size = 14\n');
        Link(toml()).deleteSync();
        expect(Process.runSync('mkfifo', [toml()]).exitCode, 0);
        await expectLater(core.call('appearance.set', {'key': 'shell.text', 'value': '#112233'}).timeout(const Duration(seconds: 5)), refused());
        File(toml()).deleteSync();
        w.writeFile(toml(), '[font]\nbase-size = 14\n');
        final before = Process.runSync('stat', ['-c', '%i', toml()]).stdout;
        await core.call('appearance.set', {'key': 'shell.text', 'value': '#112233'});
        expect(Process.runSync('stat', ['-c', '%i', toml()]).stdout, before);
        expect(File(toml()).readAsStringSync(), allOf(contains('base-size = 14'), contains('text = "#112233" # maprisma-settings')));
      });
    });

    test('modes: a private (0600) hyprland.lua and terminal config stay private when rewritten', () async {
      fakeAppearance(w, omarchy: true);
      w.writeFile(hypr('hyprland.lua'), omarchyMain);
      Process.runSync('chmod', ['600', hypr('hyprland.lua')]);
      await w.core(desktop: 'Hyprland').call('input.set', {'key': 'repeat_rate', 'value': 40});
      expect(File(hypr('hyprland.lua')).readAsStringSync(), contains('hypr-manager.lua")'));
      expect(File(hypr('hyprland.lua')).statSync().mode & 0x1ff, 0x180);
      final f = p.join(w.home, 'private.conf');
      File(f).writeAsStringSync('a');
      Process.runSync('chmod', ['640', f]);
      atomicWrite(f, 'b');
      expect(File(f).statSync().mode & 0x1ff, 0x1a0);
    });

    test('non-finite numbers in configs and gsettings read as none (appearance.get still answers)', () async {
      fakeAppearance(w);
      w.fake('kitty', 'exit 0');
      w.writeFile(p.join(w.home, '.config/kitty/kitty.conf'), 'font_size ${'9' * 400}\n');
      gs('text-scaling-factor', 'NaN');
      gs('font-name', "'Cantarell ${'9' * 400}'");
      final r = await w.core(desktop: 'GNOME').call('appearance.get');
      expect(jsonEncode(r), isA<String>());
      expect((r['text'] as Map)['scale'], isNull);
      expect(((r['text'] as Map)['terminals'] as List).single['size'], isNull);
      expect(((r['fonts'] as Map)['interface'] as Map)['size'], isNull);
      expect(AppearanceFontsService.finite('Infinity'), isNull);
      expect(AppearanceFontsService.finite('12.5'), 12.5);
    });
  });
}
