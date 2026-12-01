// Hostile-input tests for the fixes ported from the Settings Manager plugin's review (1.5.1–1.5.3).
import 'dart:convert';
import 'dart:io';

import 'package:maprisma_manager_core/maprisma_manager_core.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

import 'support.dart';

void _fakeHyprctl(World w, {bool configErrorsFails = false, bool rejectNonEmpty = false}) {
  w.fake('hyprctl', '''
echo "\$*" >> "\$HOME/hyprctl.log"
case "\$1" in
  binds) echo "" ;;
  configerrors)
    ${configErrorsFails ? 'exit 3' : ''}
    ${rejectNonEmpty ? r'if [ -s "$HOME/.config/hypr/maprisma-settings-shortcuts.lua" ]; then echo "Lua syntax error"; fi' : ''}
    ;;
  reload|dispatch|eval) echo "ok" ;;
  *) exit 0 ;;
esac
''');
}

const _hostilePath = r'/tmp/x$(touch pwned)`id`;rm -rf ~ "q" '"'"'.desktop';

void main() {
  tearDown(() => configureLanguage('en'));

  group('launch targets are shell-quoted', () {
    late World w;
    setUp(() {
      w = World.create();
      _fakeHyprctl(w);
    });
    tearDown(() => w.dispose());

    test('o.bind { launch = } gets a single-quoted target (Omarchy runs it through a shell)', () async {
      final core = w.core(desktop: 'Hyprland');
      await core.call('shortcuts.add', {
        'mods': ['SUPER', 'SHIFT'],
        'key': 'J',
        'description': 'Hostile',
        'action_kind': 'launch',
        'action_value': _hostilePath,
      });
      final lua = File(p.join(w.home, '.config/hypr', shortcutsLuaName)).readAsStringSync();
      final line = lua.split('\n').firstWhere((l) => l.contains('launch ='));
      // The Lua string holds shellQuote(path): the shell sees one literal word.
      final m = RegExp(r'launch = "((?:\\.|[^"\\])*)"').firstMatch(line);
      expect(m, isNotNull);
      final luaValue = m!.group(1)!.replaceAll(r'\"', '"').replaceAll(r'\\', r'\');
      expect(luaValue, shellQuote(_hostilePath));
      // Run what Omarchy would run (with echo in place of uwsm-app): the path comes back verbatim, nothing executes.
      final res = Process.runSync('/bin/sh', ['-c', 'printf %s $luaValue'], workingDirectory: w.home);
      expect(res.stdout, _hostilePath);
      expect(File(p.join(w.home, 'pwned')).existsSync(), isFalse);
    });

    test('a two-step launch is quoted as well', () async {
      final core = w.core(desktop: 'Hyprland');
      await core.call('shortcuts.add', {
        'mods': ['SUPER'],
        'key': 'K',
        'then': 'L',
        'description': 'Hostile two-step',
        'action_kind': 'launch',
        'action_value': _hostilePath,
      });
      final lua = File(p.join(w.home, '.config/hypr', shortcutsLuaName)).readAsStringSync();
      expect(lua, contains(escapeLuaString('uwsm-app -- ${shellQuote(_hostilePath)}')));
    });

    test('an AppImage without a .desktop file becomes a quoted command; Exec lines stay commands', () {
      const prog = r'/home/u/Apps/x$(id).AppImage';
      expect(syntheticShortcutTarget(exec: prog, program: prog), ('command', shellQuote(prog)));
      expect(syntheticShortcutTarget(program: prog), ('command', shellQuote(prog)));
      expect(syntheticShortcutTarget(desktopPath: '/a/b.desktop', exec: prog, program: prog), ('launch', '/a/b.desktop'));
      expect(syntheticShortcutTarget(exec: 'editor --new-window'), ('command', 'editor --new-window'));
      expect(syntheticShortcutTarget(), isNull);
    });
  });

  group('unsupported Omarchy expressions never reach the shell', () {
    test('single binds become a no-op, two-step binds a comment', () {
      final w = World.create();
      addTearDown(w.dispose);
      final svc = w.core(desktop: 'Hyprland').shortcuts;
      // Not an "object.method": refused outright (agy r1), so it never reaches o.bind or a submap.
      const expr = r'{ ipc = "$(touch pwned)" }';
      expect(isSafeOmarchyExpr(expr), isFalse);
      final state = {
        'custom': [
          {'id': 'sc1', 'mods': ['SUPER'], 'key': 'U', 'description': 'one', 'action_kind': 'omarchy_expr', 'action_value': expr},
          {'id': 'sc2', 'mods': ['SUPER'], 'key': 'I', 'then': 'O', 'description': 'two', 'action_kind': 'omarchy_expr', 'action_value': expr},
        ],
      };
      final lua = svc.renderLua(state);
      expect(lua, isNot(contains(r'hl.exec_cmd("{')));
      expect(lua, isNot(contains(r'$(touch pwned)')));
    });
  });

  group('save rollback', () {
    late World w;
    setUp(() => w = World.create());
    tearDown(() => w.dispose());

    test('a rejected save removes the hook it added and the Lua file that did not exist', () async {
      _fakeHyprctl(w, rejectNonEmpty: true);
      final hyprUser = File(p.join(w.home, '.config/hypr/hypr-user.lua'))..createSync(recursive: true);
      hyprUser.writeAsStringSync('-- user\n');
      final core = w.core(desktop: 'Hyprland');
      await expectLater(
        core.call('shortcuts.add', {
          'mods': ['SUPER', 'SHIFT'],
          'key': 'X',
          'description': 'Broken',
          'action_kind': 'command',
          'action_value': 'echo hi',
        }),
        throwsA(isA<RouteError>()),
      );
      expect(hyprUser.readAsStringSync(), '-- user\n');
      expect(File(p.join(w.home, '.config/hypr', shortcutsLuaName)).existsSync(), isFalse);
    });

    test('a failing configerrors check stops the save before anything is written', () async {
      _fakeHyprctl(w, configErrorsFails: true);
      final hyprUser = File(p.join(w.home, '.config/hypr/hypr-user.lua'))..createSync(recursive: true);
      hyprUser.writeAsStringSync('-- user\n');
      final core = w.core(desktop: 'Hyprland');
      await expectLater(
        core.call('shortcuts.add', {
          'mods': ['SUPER', 'SHIFT'],
          'key': 'Y',
          'description': 'x',
          'action_kind': 'command',
          'action_value': 'echo hi',
        }),
        throwsA(isA<RouteError>()),
      );
      expect(hyprUser.readAsStringSync(), '-- user\n');
      expect(File(p.join(w.home, '.config/hypr', shortcutsLuaName)).existsSync(), isFalse);
      final log = File(p.join(w.home, 'hyprctl.log')).readAsStringSync();
      expect(log, isNot(contains('reload')));
    });

    test('hook detection matches our exact marker only', () {
      expect(hasShortcutsHookMarker('pcall(dofile, "x") $hookMarker'), isTrue);
      expect(hasShortcutsHookMarker('pcall(dofile, "x") $hookMarker   '), isTrue);
      expect(hasShortcutsHookMarker('pcall(dofile, "x") $hookMarker-old'), isFalse);
      expect(hasShortcutsHookMarker('-- maprisma-settings-shortcuts-extra'), isFalse);
    });
  });

  group('discovery bounds', () {
    late World w;
    setUp(() {
      w = World.create();
      _fakeHyprctl(w);
    });
    tearDown(() => w.dispose());

    test('Omarchy plugin ids must start alphanumeric (never an omarchy-shell option)', () async {
      final pluginsDir = p.join(w.home, '.config/omarchy/plugins');
      for (final id in ['-q', '.hidden', '_x', 'ok.plugin']) {
        w.writeFile(p.join(pluginsDir, 'f$id/manifest.json'), jsonEncode({'id': id, 'name': id, 'kinds': ['panel']}));
      }
      final core = w.core(desktop: 'Hyprland', extra: {'XDG_DATA_DIRS': p.join(w.home, 'none')});
      final res = await core.call('shortcuts.targets');
      final ids = [for (final a in (res['apps'] as List).cast<Map<String, dynamic>>()) a['desktop_id']];
      expect(ids, contains('ok.plugin'));
      expect(ids, isNot(contains('-q')));
      expect(ids, isNot(contains('.hidden')));
      expect(ids, isNot(contains('_x')));
    });

    test('an applications folder with thousands of files is read only up to the cap', () {
      final dir = Directory(p.join(w.home, 'apps'))..createSync(recursive: true);
      for (var i = 0; i < maxDesktopFilesPerDir + 50; i++) {
        File(p.join(dir.path, 'a$i.desktop')).writeAsStringSync('[Desktop Entry]\nType=Application\nName=A$i\nExec=a$i\n');
      }
      final svc = w.core(desktop: 'Hyprland').shortcuts;
      final apps = svc.listDesktopApps([dir]);
      expect(apps.length, lessThanOrEqualTo(maxDesktopFilesPerDir));
    });

    test('a huge numeric for-loop bound in hyprland.lua does not throw', () {
      final text = 'for i = 1, 99999999999999999999999 do\n'
          '  o.bind("SUPER + " .. i, "Workspace " .. i, "true")\n'
          'end\n';
      expect(() => parseHelperLuaBindings(text, 'bindings.lua', const {}), returnsNormally);
    });
  });
}
