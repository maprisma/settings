// Hostile-input tests for the fixes from the agy review (round 1) of Maprisma Settings 0.14.1.
import 'dart:convert';
import 'dart:io';

import 'package:maprisma_manager_core/maprisma_manager_core.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

import 'support.dart';

void _fakeHyprctl(World w, {bool rejectNonEmpty = false, int reloadSleep = 0, bool failReload = false}) {
  w.fake('hyprctl', '''
echo "\$*" >> "\$HOME/hyprctl.log"
case "\$1" in
  binds) echo "" ;;
  configerrors)
    ${rejectNonEmpty ? r'if [ -s "$HOME/.config/hypr/maprisma-settings-shortcuts.lua" ]; then echo "Lua syntax error"; fi' : ''}
    ;;
  reload) ${reloadSleep > 0 ? 'sleep $reloadSleep;' : ''} ${failReload ? 'exit 1;' : ''} echo "ok" ;;
  dispatch|eval) echo "ok" ;;
  *) exit 0 ;;
esac
''');
}

Map<String, dynamic> _custom(String id, String key, String kind, String value, {String? then}) => {
      'id': id,
      'mods': ['SUPER'],
      'key': key,
      'then': ?then,
      'description': id,
      'action_kind': kind,
      'action_value': value,
    };

void main() {
  tearDown(() => configureLanguage('en'));

  group('Omarchy table values fit their key', () {
    test("Omarchy's own default bindings stay accepted", () {
      for (final e in [
        '{ omarchy = "browser" }',
        '{ omarchy = "browser --private" }',
        '{ omarchy = "terminal-tmux" }',
        '{ menu = "learn.keybindings" }',
        '{ panel = "omarchy.audio" }',
        '{ ipc = "notifications.dismissAll" }',
        '{ ipc = "omarchy.dock.apps" }',
        '{ audio = "mute-toggle" }',
        '{ brightness = "raise" }',
        '{ panel_at = "right:2" }',
        '{ tui = "btop" }',
        '{ webapp = "https://app.hey.com/messages/new?display=standalone&new_window=true" }',
        '{ launch = "foot -e btop" }',
        '{ launch = "/usr/share/applications/zen.desktop:new-private-window" }',
        '{ launch = "spotify", focus = "Spotify" }',
      ]) {
        expect(isSafeOmarchyExpr(e), isTrue, reason: e);
      }
    });

    test('shell syntax in an unquoted value is refused', () {
      for (final e in [
        r'{ omarchy = "$(touch pwned)" }',
        r'{ omarchy = "browser; rm -rf ~" }',
        r'{ omarchy = "browser `id`" }',
        r'{ ipc = "$(touch pwned)" }',
        r'{ ipc = "a.$(id)" }',
        r'{ panel = "-q" }',
        r'{ panel_at = "right:$(id)" }',
        r'{ audio = "$(id)" }',
        r'{ brightness = "$(id)" }',
        r'{ menu = "x y" }',
        r'{ launch = "" }',
      ]) {
        expect(isSafeOmarchyExpr(e), isFalse, reason: e);
      }
    });

    test('Lua escapes in a value are unescaped once (no stray backslash in the command)', () {
      final t = omarchyTableAction(r'{ tui = "a\"b\\c" }');
      expect(t, isNotNull);
      expect(t!.$2, r'a"b\c');
    });

    test('a rendered two-step bind quotes tui values and keeps launch focus as Omarchy does', () {
      final w = World.create();
      addTearDown(w.dispose);
      final svc = w.core(desktop: 'Hyprland').shortcuts;
      final lua = svc.renderLua({
        'custom': [
          _custom('t1', 'U', 'omarchy_expr', r'{ tui = "x$(id)" }', then: 'O'),
          _custom('t2', 'I', 'omarchy_expr', '{ launch = "spotify", focus = "Spotify" }', then: 'P'),
        ],
      });
      expect(lua, contains(r"omarchy-launch-tui 'x$(id)'"));
      expect(lua, contains("omarchy-launch-or-focus 'Spotify' 'uwsm-app -- spotify'"));
    });
  });

  group('helper-call parsing stays bounded', () {
    test('modulo by zero does not throw', () {
      const text = 'for i = 1, 3 do\n'
          '  local key = i % 0\n'
          '  create_bind("SUPER + " .. key, hl.dsp.exec_cmd("x"))\n'
          'end\n';
      expect(() => parseHelperLuaBindings(text, 'binds.lua', const {}), returnsNormally);
    });

    test('five nested loops do not multiply without bound', () {
      final buf = StringBuffer();
      for (var d = 0; d < 5; d++) {
        buf.writeln('for v$d = 1, 40 do');
      }
      buf.writeln('  create_bind("SUPER + " .. v0, hl.dsp.exec_cmd("x"))');
      for (var d = 0; d < 5; d++) {
        buf.writeln('end');
      }
      final sw = Stopwatch()..start();
      final binds = parseHelperLuaBindings(buf.toString(), 'binds.lua', const {});
      expect(binds.length, lessThanOrEqualTo(2000));
      expect(sw.elapsed, lessThan(const Duration(seconds: 5)));
    });

    test('deeply nested key expressions do not overflow the stack', () {
      final nested = '${'{' * 5000}"SUPER + A"${'}' * 5000}';
      final text = 'for i = 1, 2 do\n  create_bind($nested, hl.dsp.exec_cmd("x"))\nend\n';
      expect(() => parseHelperLuaBindings(text, 'binds.lua', const {}), returnsNormally);
    });

    test('an overflowing loop start skips the loop instead of inventing iterations', () {
      const text = 'for i = 99999999999999999999999, 10 do\n'
          '  create_bind("SUPER + " .. i, hl.dsp.exec_cmd("x"))\n'
          'end\n';
      expect(parseHelperLuaBindings(text, 'binds.lua', const {}), isEmpty);
    });
  });

  group('unreadable folders and odd manifests', () {
    late World w;
    setUp(() {
      w = World.create();
      _fakeHyprctl(w);
    });
    tearDown(() => w.dispose());

    test('a manifest with a non-list kinds and an unreadable plugin folder do not break targets', () async {
      final pluginsDir = p.join(w.home, '.config/omarchy/plugins');
      w.writeFile(p.join(pluginsDir, 'odd/manifest.json'), jsonEncode({'id': 'odd.plugin', 'name': 'Odd', 'kinds': 'panel'}));
      w.writeFile(p.join(pluginsDir, 'ok/manifest.json'), jsonEncode({'id': 'ok.plugin', 'name': 'Ok', 'kinds': ['panel']}));
      final locked = Directory(p.join(pluginsDir, 'locked'))..createSync(recursive: true);
      File(p.join(locked.path, 'manifest.json')).writeAsStringSync('{}');
      Process.runSync('chmod', ['000', locked.path]);
      addTearDown(() => Process.runSync('chmod', ['755', locked.path]));
      final core = w.core(desktop: 'Hyprland', extra: {'XDG_DATA_DIRS': p.join(w.home, 'none')});
      final res = await core.call('shortcuts.targets');
      final ids = [for (final a in (res['apps'] as List).cast<Map<String, dynamic>>()) a['desktop_id']];
      expect(ids, contains('ok.plugin'));
    });

    test('an unreadable or looping applications folder does not break the app list', () {
      final apps = Directory(p.join(w.home, '.local/share/applications'))..createSync(recursive: true);
      File(p.join(apps.path, 'good.desktop')).writeAsStringSync('[Desktop Entry]\nType=Application\nName=Good\nExec=good\n');
      Link(p.join(apps.path, 'loop')).createSync(apps.path);
      final locked = Directory(p.join(apps.path, 'locked'))..createSync();
      Process.runSync('chmod', ['000', locked.path]);
      addTearDown(() => Process.runSync('chmod', ['755', locked.path]));
      expect(desktopFilesUnder(apps).map((f) => p.basename(f.path)), contains('good.desktop'));
      expect(listDirSafe(locked), isEmpty);
    });

    test('a relative XDG_DATA_DIRS entry is ignored', () {
      final svc = w.core(desktop: 'Hyprland', extra: {'XDG_DATA_DIRS': 'relative/share'}).shortcuts;
      Directory(p.join(Directory.current.path, 'relative/share/applications')).existsSync();
      expect(() => svc.listDesktopApps(), returnsNormally);
    });
  });

  group('saves', () {
    late World w;
    setUp(() => w = World.create());
    tearDown(() => w.dispose());

    test('a symlinked shortcuts Lua file is refused, not replaced', () async {
      _fakeHyprctl(w);
      final hypr = Directory(p.join(w.home, '.config/hypr'))..createSync(recursive: true);
      File(p.join(hypr.path, 'hyprland.lua')).writeAsStringSync('-- main\n');
      final target = File(p.join(w.home, 'elsewhere.lua'))..writeAsStringSync('-- keep\n');
      Link(p.join(hypr.path, shortcutsLuaName)).createSync(target.path);
      final core = w.core(desktop: 'Hyprland');
      await expectLater(
        core.call('shortcuts.add', {'mods': ['SUPER', 'SHIFT'], 'key': 'X', 'description': 'x', 'action_kind': 'command', 'action_value': 'echo hi'}),
        throwsA(isA<RouteError>()),
      );
      expect(target.readAsStringSync(), '-- keep\n');
      expect(FileSystemEntity.isLinkSync(p.join(hypr.path, shortcutsLuaName)), isTrue);
    });

    test('a dangling hypr-user.lua link is refused instead of hooking hyprland.lua', () async {
      _fakeHyprctl(w);
      final hypr = Directory(p.join(w.home, '.config/hypr'))..createSync(recursive: true);
      // hyprland.lua loads hypr-user.lua (Maprisma's setup), so that link is the hook file.
      final main = File(p.join(hypr.path, 'hyprland.lua'))..writeAsStringSync('-- main\npcall(require, "hypr-user")\n');
      Link(p.join(hypr.path, 'hypr-user.lua')).createSync(p.join(w.home, 'missing.lua'));
      final core = w.core(desktop: 'Hyprland');
      await expectLater(
        core.call('shortcuts.add', {'mods': ['SUPER', 'SHIFT'], 'key': 'X', 'description': 'x', 'action_kind': 'command', 'action_value': 'echo hi'}),
        throwsA(isA<RouteError>()),
      );
      expect(main.readAsStringSync(), '-- main\npcall(require, "hypr-user")\n');
      expect(File(p.join(hypr.path, shortcutsLuaName)).existsSync(), isFalse);
    });

    test('two overlapping saves both end up in the state (one at a time)', () async {
      _fakeHyprctl(w, reloadSleep: 1);
      File(p.join(w.home, '.config/hypr/hyprland.lua'))
        ..createSync(recursive: true)
        ..writeAsStringSync('-- main\n');
      final core = w.core(desktop: 'Hyprland');
      final a = core.call('shortcuts.add', {'mods': ['SUPER', 'SHIFT'], 'key': 'J', 'description': 'a', 'action_kind': 'command', 'action_value': 'echo a'});
      final b = core.call('shortcuts.add', {'mods': ['SUPER', 'SHIFT'], 'key': 'K', 'description': 'b', 'action_kind': 'command', 'action_value': 'echo b'});
      await Future.wait([a, b]);
      final lua = File(p.join(w.home, '.config/hypr', shortcutsLuaName)).readAsStringSync();
      expect(lua, contains('echo a'));
      expect(lua, contains('echo b'));
    });

    test('a failed undo keeps its entry for another try', () async {
      _fakeHyprctl(w);
      File(p.join(w.home, '.config/hypr/hyprland.lua'))
        ..createSync(recursive: true)
        ..writeAsStringSync('-- main\n');
      final core = w.core(desktop: 'Hyprland');
      await core.call('shortcuts.add', {'mods': ['SUPER', 'SHIFT'], 'key': 'J', 'description': 'a', 'action_kind': 'command', 'action_value': 'echo a'});
      _fakeHyprctl(w, failReload: true);
      await expectLater(core.call('shortcuts.undo'), throwsA(isA<RouteError>()));
      final got = await core.call('shortcuts.get');
      expect(got['canUndo'], isTrue);
    });
  });
}
