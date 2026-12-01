import 'dart:convert';
import 'dart:io';

import 'package:maprisma_manager_core/maprisma_manager_core.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

import 'support.dart';

void _fakeHyprctl(World w, {String binds = '', String configErrors = ''}) {
  w.writeFile(p.join(w.home, 'hypr-binds.txt'), binds);
  w.writeFile(p.join(w.home, 'hypr-errors.txt'), configErrors);
  w.fake('hyprctl', r'''
echo "$*" >> "$HOME/hyprctl.log"
case "$1" in
  binds) /bin/cat "$HOME/hypr-binds.txt" ;;
  configerrors) /bin/cat "$HOME/hypr-errors.txt" ;;
  submap) echo "maprisma-settings-capture" ;;
  reload|dispatch|eval) echo "ok" ;;
  *) exit 0 ;;
esac
''');
}

void main() {
  tearDown(() => configureLanguage('en'));

  group('shortcut helpers', () {
    test('parses, normalizes, formats, and detects collisions', () {
      final a = parseShortcutCombo('SUPER + SHIFT + K');
      expect(a, isNotNull);
      expect(a!['mods'], ['SUPER', 'SHIFT']);
      expect(a['key'], 'K');
      expect(shortcutComboString(a), 'SUPER + SHIFT + K');
      expect(shortcutComboLabel(a), 'Super + Shift + K');

      final b = makeShortcutCombo(['shift', 'meta'], 'k');
      expect(b, isNotNull);
      expect(shortcutComboId(a), shortcutComboId(b!));
      expect(shortcutsCollide(a, b), isTrue);

      final chord = makeShortcutCombo(['SUPER'], 'K', then: 'N');
      expect(chord, isNotNull);
      expect(chord!['then'], 'N');
      expect(shortcutComboLabel(chord), 'Super + K, N');

      final leader = makeShortcutCombo(['SUPER'], 'K')!;
      expect(shortcutsCollide(leader, chord), isTrue);
      final otherChord = makeShortcutCombo(['SUPER'], 'K', then: 'M')!;
      expect(shortcutsCollide(chord, otherChord), isFalse);

      expect(parseShortcutCombo('SUPER + bad;key'), isNull);
    });

    test('validates shortcutDialogSize', () {
      expect(shortcutDialogSize([680, 740]), [680, 740]);
      expect(shortcutDialogSize([100, 100]), [460, 420]);
      expect(shortcutDialogSize([5000, 5000]), [1600, 1200]);
      expect(shortcutDialogSize('bad'), isNull);
      expect(shortcutDialogSize([600]), isNull);
    });

    test('validates safe Omarchy Lua expressions including -- inside quotes', () {
      expect(isSafeOmarchyExpr('{ omarchy = "browser --private" }'), isTrue);
      expect(isSafeOmarchyExpr('hl.dsp.close_window()'), isTrue);
      expect(isSafeOmarchyExpr('hl.dsp.window.close()'), isTrue);
      expect(isSafeOmarchyExpr('hl.dsp.focus({ workspace = "1" })'), isTrue);
      expect(isSafeOmarchyExpr('hl.dsp.window.move({ into_group = "l" })'), isTrue);
      expect(isSafeOmarchyExpr('hl.dsp.window.move({ out_of_group = true })'), isTrue);
      expect(isSafeOmarchyExpr('hl.dsp.window.resize({ x = -40, y = 0 })'), isTrue);
      expect(isSafeOmarchyExpr('o.workspaces.move_window(1, false)'), isTrue);
      expect(isSafeOmarchyExpr('o.launch_terminal()'), isTrue);
      expect(isSafeOmarchyExpr('o.universal_paste'), isTrue);
      expect(isSafeOmarchyExpr('hl.dsp.layout("togglesplit")'), isTrue);

      // Hostile inputs and grammar violations
      expect(isSafeOmarchyExpr('os.execute("rm -rf /")'), isFalse);
      expect(isSafeOmarchyExpr('hl.dsp.close_window(); os.exit()'), isFalse);
      expect(isSafeOmarchyExpr('{ omarchy = "browser" } -- comment'), isFalse);
      expect(isSafeOmarchyExpr('hl.dsp.window.close() or _G["o".."s"].execute("id")'), isFalse);
      expect(isSafeOmarchyExpr('hl.dsp.focus((function() return 1 end)())'), isFalse);
      expect(isSafeOmarchyExpr('hl.dsp.focus(debug.getinfo(1))'), isFalse);
      expect(isSafeOmarchyExpr('hl.dsp.focus(loadstring("return 1"))'), isFalse);
      expect(isSafeOmarchyExpr('hl.dsp.focus(pcall(x))'), isFalse);
      expect(isSafeOmarchyExpr('hl.dsp.focus(xpcall(x, y))'), isFalse);
      expect(isSafeOmarchyExpr('hl.dsp.focus(rawget(_G, "os"))'), isFalse);
      expect(isSafeOmarchyExpr('hl.dsp.focus(rawset(_G, "x", 1))'), isFalse);
      expect(isSafeOmarchyExpr('hl.dsp.focus(getfenv(0))'), isFalse);
      expect(isSafeOmarchyExpr('hl.dsp.focus(setfenv(0, {}))'), isFalse);
      expect(isSafeOmarchyExpr('hl.dsp.focus("a" .. "b")'), isFalse);
      expect(isSafeOmarchyExpr('hl.dsp.focus({ nested = { a = 1 } })'), isFalse);
      expect(isSafeOmarchyExpr('hl.dsp.focus(unquoted_var)'), isFalse);
      expect(isSafeOmarchyExpr('hl.dsp.focus("bad\x07ctrl")'), isFalse);
      expect(isSafeOmarchyExpr('hl.dsp.focus("bad\nnewline")'), isFalse);
      expect(isSafeOmarchyExpr('hl.dsp.focus("unbalanced))'), isFalse);
      expect(isSafeOmarchyExpr('hl.dsp.focus({ a = 1 }) or true'), isFalse);
      expect(isSafeOmarchyExpr('o.workspaces.focus(1) or _G["os"]'), isFalse);
      expect(isSafeOmarchyExpr('hl.dsp.window..close()'), isFalse);
    });

    test('detects shortcut conflicts and formats Markdown cheat sheet', () {
      final items = <Map<String, dynamic>>[
        {
          'entry_type': 'custom',
          'category': 'apps',
          'description': 'Terminal | Main',
          'combo': {'mods': ['SUPER'], 'key': 'Return'},
          'summary': 'ghostty',
        },
        {
          'entry_type': 'omarchy',
          'category': 'windows',
          'description': 'Close window',
          'combo': {'mods': ['SUPER'], 'key': 'Q'},
          'summary': 'window.close()',
        },
        {
          'entry_type': 'custom',
          'category': 'custom',
          'description': 'Duplicate Terminal',
          'combo': {'mods': ['SUPER'], 'key': 'Return'},
          'summary': 'kitty',
        },
        {
          'entry_type': 'disabled',
          'category': 'disabled',
          'description': 'Disabled Duplicate',
          'combo': {'mods': ['SUPER'], 'key': 'Q'},
          'summary': 'ignored',
        },
      ];

      final conflicts = findShortcutConflictIndices(items);
      expect(conflicts, {0, 2});

      final md = formatMarkdownCheatSheet(items);
      expect(md, contains('# Keyboard Shortcuts'));
      expect(md, contains('| Category | Shortcut | Description | Action |'));
      expect(md, contains(r'| apps | `Super + Enter` | Terminal \| Main | `ghostty` |'));
      expect(md, contains('| windows | `Super + Q` | Close window | `window.close()` |'));
      expect(md, isNot(contains('Disabled Duplicate')));
    });

    test('parses live hyprctl binds plain-text output', () {
      const sample = '''
bind
\tlocked: 0
\tmouse: 0
\trelease: 0
\trepeat: 0
\tmodmask: 64
\tsubmap:
\tkey: Return
\tkeycode: 0
\tdescription: Terminal
\tdispatcher: exec
\targ: ghostty

bind
\tlocked: 0
\tmouse: 0
\tmodmask: 65
\tsubmap:
\tkey: Q
\tkeycode: 0
\tdescription: Close window
\tdispatcher: killactive
\targ:
''';
      final parsed = parseLiveHyprBinds(sample);
      expect(parsed, hasLength(2));
      expect(parsed[0]['combo']['mods'], ['SUPER']);
      expect(parsed[0]['combo']['key'], 'Return');
      expect(parsed[0]['description'], 'Terminal');
      expect(parsed[0]['dispatcher'], 'exec');
      expect(parsed[0]['arg'], 'ghostty');
      expect(parsed[1]['combo']['mods'], ['SUPER', 'SHIFT']);
      expect(parsed[1]['combo']['key'], 'Q');
      expect(parsed[1]['dispatcher'], 'killactive');
    });

    test('categorizes shortcuts into subcategory groups', () {
      expect(categorizeShortcut({'origin': 'maprisma_settings', 'entry_type': 'custom', 'description': 'Foo'}), 'custom');
      expect(categorizeShortcut({'entry_type': 'omarchy', 'description': 'Browser', 'action_value': 'firefox'}), 'apps');
      expect(categorizeShortcut({'entry_type': 'omarchy', 'description': 'Switch to workspace 1', 'action_value': 'workspace 1'}), 'navigation');
      expect(categorizeShortcut({'entry_type': 'omarchy', 'description': 'Close active window', 'action_value': 'killactive'}), 'windows');
      expect(categorizeShortcut({'entry_type': 'omarchy', 'description': 'Screenshot region', 'action_value': 'omarchy-cmd-screenshot'}), 'media');
      expect(categorizeShortcut({'entry_type': 'omarchy', 'description': 'Clipboard history', 'action_value': 'cliphist'}), 'clipboard');
      expect(categorizeShortcut({'entry_type': 'omarchy', 'description': 'Omarchy menu', 'action_value': 'omarchy-menu'}), 'system');
    });

    test('keeps live Lua binds without a description', () {
      const sample = '''
bind
\tflags: release
\tmodmask: 64
\tsubmap:
\tkey: SUPER_L
\tkeycode: 0
\tdescription:
\tdispatcher: HL.Dispatcher(global)
\targ: 14

bind
\tflags:
\tmodmask: 65
\tsubmap:
\tkey: 1
\tkeycode: 0
\tdescription:
\tdispatcher: function: 0x55
\targ: 31
''';
      final parsed = parseLiveHyprBinds(sample);
      expect(parsed, hasLength(2));
      expect(parsed[0]['flags'], 'release');
      expect(liveDispatcherLabel('HL.Dispatcher(global)', '14'), 'Global');
      expect(liveDispatcherLabel('function: 0x55', '31'), 'Lua function');
    });

    test('parses plain hl.bind with the description in the options table', () {
      const lua = '''
-- Close all windows
hl.bind("CTRL + ALT + Delete", function()
    hl.dispatch(hl.dsp.window.close())
end)
hl.bind("SUPER + SHIFT + A", hl.dsp.exec_cmd("claude"), { description = "Claude Code" })
hl.bind("SUPER + TAB", hl.dsp.focus({ workspace = "m+1" }))
o.bind("SUPER + B", "Browser", { omarchy = "browser" })
hl.bind("SUPER + ALT + D", hl.dsp.exec_cmd("dictation --hold"), { description = "Dictation" })
hl.bind("SUPER + ALT + D", hl.dsp.exec_cmd("dictation --release"), { release = true })
''';
      final (binds, _) = parseLuaBindings(lua, 'hypr-user.lua');
      final byKey = {for (final b in binds) shortcutComboLabel(b['combo'] as Map<String, dynamic>): b};
      expect(byKey['Super + Ctrl + Alt + Delete'] ?? byKey['Ctrl + Alt + Delete'], isNotNull);
      expect((byKey['Ctrl + Alt + Delete'])!['description'], 'Close all windows');
      expect(byKey['Super + Shift + A']!['description'], 'Claude Code');
      expect(byKey['Super + Shift + A']!['action_value'], 'claude');
      expect(byKey['Super + Tab']!['description'], 'Go to next workspace');
      expect(byKey['Super + B']!['description'], 'Browser');
      expect(byKey['Super + Alt + D']!['action_value'], 'dictation --hold');
      expect(binds.where((b) => shortcutComboLabel(b['combo'] as Map<String, dynamic>) == 'Super + Alt + D'), hasLength(1));
    });

    test('parses helper binds with vars, loops and pairs tables', () {
      final vars = parseLuaVars('''
return {
    terminal   = "foot",
    kbTerminal = "SUPER + T",
    kbGoToWs   = "SUPER",
    kbOff      = {},
    kbClose    = { "SUPER + W", "SUPER + Q" },
}
''');
      expect(vars['kbClose'], ['SUPER + W', 'SUPER + Q']);
      expect(vars['kbOff'], isEmpty);
      const lua = '''
local function create_bind(keybinds, action, flags)
    for _, key in ipairs(flatten_keybinds(keybinds)) do
        hl.bind(key, action, flags)
    end
end
create_bind(vars.kbTerminal, hl.dsp.exec_cmd(vars.terminal))
create_bind(vars.kbOff, hl.dsp.window.close())
create_bind(vars.kbCloseWindow, hl.dsp.window.close())
create_bind({ vars.kbClose, "XF86AudioMute" }, hl.dsp.window.close())
for i = 1, 10 do
    local key = i % 10
    create_bind(extend_keybind(vars.kbGoToWs, key), fn.wsaction("focus", "", i))
end
for _, dir in ipairs({ "left", "right" }) do
    create_bind("SUPER + " .. dir, hl.dsp.focus({ direction = dir }))
end
local dirs = { left = "l", up = "u" }
for dir, short in pairs(dirs) do
    hl.bind("SUPER + CTRL + " .. dir, hl.dsp.window.move({ monitor = short }))
end
create_bind(
    "XF86AudioRaiseVolume",
    hl.dsp.exec_cmd("wpctl set-volume @DEFAULT_AUDIO_SINK@ " .. (vars.max / 100) .. "%+")
)
''';
      final binds = parseHelperLuaBindings(lua, 'hyprland/keybinds.lua', vars);
      final byKey = {for (final b in binds) shortcutComboLabel(b['combo'] as Map<String, dynamic>): b};
      expect(byKey['Super + T']!['description'], 'Terminal');
      expect(byKey['Super + T']!['action_kind'], 'command');
      expect(byKey['Super + T']!['action_value'], 'foot');
      expect(byKey['Super + W'], isNotNull);
      expect(byKey['Super + Q'], isNotNull);
      expect(byKey['Super + 1']!['description'], 'Switch to workspace 1');
      expect(byKey['Super + 0']!['description'], 'Switch to workspace 10');
      expect(byKey['Super + Left']!['description'], 'Focus on left window');
      expect(byKey['Super + Ctrl + Up']!['description'], 'Move window to monitor up');
      expect(byKey['Vol+']!['description'], 'Volume up');
      // `kbOff = {}` and an unknown variable bind nothing; `hl.bind(key, …)` in the helper is skipped.
      expect(binds.length, 1 + 3 + 10 + 2 + 2 + 1);
    });
  });

  group('ShortcutsService', () {
    late World w;
    setUp(() {
      w = World.create();
      _fakeHyprctl(w);
    });
    tearDown(() => w.dispose());

    test('targets discovers installed Maprisma apps, Omarchy plugins, and desktop apps', () async {
      // Install Maprisma Settings ('manager') and Maprisma Launcher ('launcher').
      w.install('manager');
      w.install('launcher');

      // Install a standalone GTK plugin (with *-toggle), a short-id plugin, and a QML panel plugin.
      final pluginsDir = p.join(w.home, '.config/omarchy/plugins');
      w.writeFile(
        p.join(pluginsDir, 'ubruckhaus.ai-agents-map/manifest.json'),
        jsonEncode({'id': 'ubruckhaus.ai-agents-map', 'name': 'AI Agents Map', 'description': 'Agent monitor'}),
      );
      w.writeFile(p.join(pluginsDir, 'ubruckhaus.ai-agents-map/ai-agents-map-toggle'), '#!/bin/sh\n', mode: '755');

      w.writeFile(
        p.join(pluginsDir, 'ubruckhaus.ai-playground/manifest.json'),
        jsonEncode({'id': 'ubruckhaus.ai-playground', 'name': 'AI Playground', 'description': 'Chat with LLMs'}),
      );
      w.writeFile(p.join(pluginsDir, 'ubruckhaus.ai-playground/ai-playground'), '#!/bin/sh\n', mode: '755');

      w.writeFile(
        p.join(pluginsDir, 'ubruckhaus.hue-lights/manifest.json'),
        jsonEncode({'id': 'ubruckhaus.hue-lights', 'name': 'Hue Lights', 'description': 'Philips Hue control', 'kinds': ['panel']}),
      );

      // Install a .desktop app with an extra Desktop Action.
      w.writeFile(p.join(w.home, '.local/share/applications/org.example.Editor.desktop'), '''
[Desktop Entry]
Type=Application
Name=Example Editor
Comment=Code editor
Exec=example-editor %F
Actions=new-window;

[Desktop Action new-window]
Name=New Window
Exec=example-editor --new-window
''');

      final core = w.core(desktop: 'Hyprland', extra: {'XDG_DATA_DIRS': p.join(w.home, '.local/share')});
      final res = await core.call('shortcuts.targets');
      final apps = (res['apps'] as List).cast<Map<String, dynamic>>();
      final builtins = (res['builtins'] as List).cast<Map<String, dynamic>>();

      expect(builtins, isNotEmpty);

      // Installed Maprisma apps are present with their commands.
      final settingsTarget = apps.where((a) => a['desktop_id'] == 'maprisma:settings').firstOrNull;
      expect(settingsTarget, isNotNull);
      expect(settingsTarget!['name'], 'Maprisma Settings');
      expect(settingsTarget['subtitle'], 'Maprisma app');
      final settingsActions = (settingsTarget['actions'] as List).cast<Map<String, dynamic>>();
      expect(settingsActions.any((a) => '${a['action_value']}'.contains('--page shortcuts')), isTrue);

      final launcherTarget = apps.where((a) => a['desktop_id'] == 'maprisma:launcher').firstOrNull;
      expect(launcherTarget, isNotNull);
      expect(launcherTarget!['name'], 'Maprisma Launcher');

      // Uninstalled Maprisma apps (e.g. mail) are NOT included.
      expect(apps.any((a) => a['desktop_id'] == 'maprisma:mail'), isFalse);

      // Omarchy plugins use the right toggle launcher for each type.
      final aiMap = apps.where((a) => a['desktop_id'] == 'ubruckhaus.ai-agents-map').firstOrNull;
      expect(aiMap, isNotNull);
      expect(aiMap!['action_value'], contains('ai-agents-map-toggle'));

      final aiPlay = apps.where((a) => a['desktop_id'] == 'ubruckhaus.ai-playground').firstOrNull;
      expect(aiPlay, isNotNull);
      expect(aiPlay!['action_value'], contains('ai-playground'));
      expect(aiPlay['action_value'], contains('--toggle'));

      final hue = apps.where((a) => a['desktop_id'] == 'ubruckhaus.hue-lights').firstOrNull;
      expect(hue, isNotNull);
      expect(hue!['action_value'], 'omarchy-shell shell toggle ubruckhaus.hue-lights');

      // Desktop app + action discovered.
      final editor = apps.where((a) => a['desktop_id'] == 'org.example.Editor.desktop').firstOrNull;
      expect(editor, isNotNull);
      expect(editor!['action_kind'], 'launch');
      expect(editor['action_value'], endsWith('org.example.Editor.desktop'));
      expect((editor['actions'] as List).length, 1);
      expect((editor['actions'] as List).first['action_value'], endsWith('org.example.Editor.desktop:new-window'));
    });

    test('add, update, remove, disable, restore, undo write Lua, hook hypr-user.lua, and reload', () async {
      final hyprUser = File(p.join(w.home, '.config/hypr/hypr-user.lua'))..createSync(recursive: true);
      hyprUser.writeAsStringSync('-- user hypr config\n');

      final core = w.core(desktop: 'Hyprland');
      final added = await core.call('shortcuts.add', {
        'mods': ['SUPER', 'SHIFT'],
        'key': 'M',
        'description': 'Maprisma Settings',
        'action_kind': 'command',
        'action_value': 'maprisma-settings --page shortcuts',
        'category': 'apps',
      });
      final items = (added['items'] as List).cast<Map<String, dynamic>>();
      final mine = items.where((e) => e['entry_type'] == 'custom').toList();
      expect(mine, hasLength(1));
      expect(mine.first['description'], 'Maprisma Settings');
      expect(mine.first['category'], 'apps');
      expect(added['canUndo'], isTrue);

      // Generated Lua and hypr-user.lua hook exist.
      final luaFile = File(p.join(w.home, '.config/hypr', shortcutsLuaName));
      expect(luaFile.existsSync(), isTrue);
      final luaText = luaFile.readAsStringSync();
      expect(luaText, contains('SUPER + SHIFT + M'));
      expect(luaText, contains('maprisma-settings --page shortcuts'));
      expect(hyprUser.readAsStringSync(), contains(hookMarker));

      final logLines = File(p.join(w.home, 'hyprctl.log')).readAsLinesSync();
      expect(logLines, contains('reload'));

      // Update description and combo.
      final id = mine.first['id'] as String;
      final updated = await core.call('shortcuts.update', {
        'id': id,
        'mods': ['SUPER', 'ALT'],
        'key': 'M',
        'description': 'Open Maprisma Settings',
        'action_kind': 'command',
        'action_value': 'maprisma-settings',
        'category': 'custom',
      });
      final updatedMine = (updated['items'] as List).cast<Map<String, dynamic>>().where((e) => e['id'] == id).first;
      expect(shortcutComboString(updatedMine['combo'] as Map<String, dynamic>), 'SUPER + ALT + M');
      expect(updatedMine['description'], 'Open Maprisma Settings');

      // Remove and undo.
      final removed = await core.call('shortcuts.remove', {'id': id});
      expect((removed['items'] as List).where((e) => e['id'] == id), isEmpty);

      final undone = await core.call('shortcuts.undo');
      expect((undone['items'] as List).where((e) => e['id'] == id), hasLength(1));

      // Disable and restore an external combo.
      final disabled = await core.call('shortcuts.disable', {
        'mods': ['SUPER'],
        'key': 'T',
        'description': 'Terminal',
      });
      expect((disabled['items'] as List).where((e) => e['entry_type'] == 'disabled'), hasLength(1));
      final restored = await core.call('shortcuts.restore', {'mods': ['SUPER'], 'key': 'T'});
      expect((restored['items'] as List).where((e) => e['entry_type'] == 'disabled'), isEmpty);
    });

    test('rolls back shortcuts.json and Lua when hyprctl configerrors fails', () async {
      final hyprUser = File(p.join(w.home, '.config/hypr/hypr-user.lua'))..createSync(recursive: true);
      hyprUser.writeAsStringSync('-- user\n');
      w.fake('hyprctl', r'''
echo "$*" >> "$HOME/hyprctl.log"
case "$1" in
  binds) echo "" ;;
  configerrors)
    if [ -s "$HOME/.config/hypr/maprisma-settings-shortcuts.lua" ]; then
      echo "Lua syntax error in shortcuts"
    fi
    ;;
  reload|dispatch|eval) echo "ok" ;;
  *) exit 0 ;;
esac
''');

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

      final after = await core.call('shortcuts.get');
      expect((after['items'] as List).where((e) => e['entry_type'] == 'custom'), isEmpty);
    });

    test('testAction uses Hyprland 0.56 Lua hl.dsp.exec_cmd dispatch', () async {
      final core = w.core(desktop: 'Hyprland');
      final r = await core.call('shortcuts.test', {
        'action_kind': 'command',
        'action_value': '/home/uwe/.local/bin/maprisma-settings --page shortcuts',
      });
      expect(r['ok'], isTrue);
      final log = File(p.join(w.home, 'hyprctl.log')).readAsStringSync();
      expect(log, contains('dispatch hl.dsp.exec_cmd('));
      expect(log, contains('maprisma-settings --page shortcuts'));
      expect(log, isNot(contains('dispatch exec ')));
    });

    test('capture enters and exits capture submap', () async {
      final core = w.core(desktop: 'Hyprland');
      expect((await core.call('shortcuts.capture', {'enabled': true}))['capturing'], isTrue);
      expect((await core.call('shortcuts.capture', {'enabled': false}))['capturing'], isFalse);
      final log = File(p.join(w.home, 'hyprctl.log')).readAsStringSync();
      expect(log, contains('hl.dsp.submap("$captureSubmap")'));
      expect(log, contains('hl.dsp.submap("reset")'));
    });

    test('settings.set persists shortcut_dialog_size and native.get handles shortcuts page', () async {
      final cosmic = w.core(desktop: 'COSMIC');
      final nativeCosmic = await cosmic.call('native.get', {'page': 'shortcuts'});
      expect(nativeCosmic['name'], 'COSMIC Settings');
      expect((nativeCosmic['links'] as List), hasLength(1));

      final kde = w.core(desktop: 'KDE');
      final nativeKde = await kde.call('native.get', {'page': 'shortcuts'});
      expect(nativeKde['name'], 'System Settings');
      expect((nativeKde['links'] as List), hasLength(1));

      final hypr = w.core(desktop: 'Hyprland');
      final nativeHypr = await hypr.call('native.get', {'page': 'shortcuts'});
      expect(nativeHypr['name'], isNull);
      expect((nativeHypr['links'] as List), isEmpty);

      await hypr.call('settings.set', {'key': 'shortcut_dialog_size', 'value': [720, 780]});
      final settings = await hypr.call('settings.get');
      expect(settings['shortcut_dialog_size'], [720, 780]);
    });
  });
}
