import 'dart:convert';
import 'dart:io';

import 'package:maprisma_manager_core/maprisma_manager_core.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

import 'support.dart';

void main() {
  late World w;
  setUp(() => w = World.create());
  tearDown(() => w.dispose());

  String home(String rel) => p.join(w.home, rel);
  String sys(String abs) => p.join(w.root, abs.substring(1));
  void json(String path, Object value) => w.writeFile(path, jsonEncode(value));

  Future<List<Map<String, dynamic>>> items(String desktop) async {
    final r = await w.core(desktop: desktop).call('plugins.list');
    return [for (final i in r['items'] as List) (i as Map).cast<String, dynamic>()];
  }

  Map<String, dynamic> one(List<Map<String, dynamic>> all, String key) => all.firstWhere((i) => i['key'] == key);

  void kpackage(String dir, String id, String name, {bool? byDefault}) => json(p.join(dir, id, 'metadata.json'), {
    'KPlugin': {'Id': id, 'Name': name, 'Version': '1.0', 'Description': '$name text', if (byDefault != null) 'EnabledByDefault': byDefault},
  });

  test('KDE: widgets in use when placed, KWin scripts on/off from kwinrc, the user copy wins', () async {
    kpackage(home('.local/share/plasma/plasmoids'), 'com.maprisma.panel', 'Maprisma Icons');
    kpackage(sys('/usr/share/plasma/plasmoids'), 'org.kde.plasma.folder', 'Folder');
    kpackage(sys('/usr/share/plasma/plasmoids'), 'com.maprisma.panel', 'Old copy');
    w.writeFile(home('.config/plasma-org.kde.plasma.desktop-appletsrc'), '[Containments][1][Applets][5]\nplugin=com.maprisma.panel\n');
    kpackage(home('.local/share/kwin/scripts'), 'maprisma-tiling', 'Maprisma Tiling');
    kpackage(sys('/usr/share/kwin/scripts'), 'minimizeall', 'Minimize all', byDefault: true);
    kpackage(sys('/usr/share/kwin/effects'), 'cube', 'Cube');
    w.writeFile(home('.config/kwinrc'), '[Plugins]\nmaprisma-tilingEnabled=true\nminimizeallEnabled=false\n');

    final all = await items('KDE');
    expect(one(all, 'kde_widget:com.maprisma.panel'), allOf(containsPair('name', 'Maprisma Icons'), containsPair('source', 'user'), containsPair('state', 'in_use'), containsPair('section', 'desktop')));
    expect(one(all, 'kde_widget:org.kde.plasma.folder'), allOf(containsPair('source', 'system'), containsPair('state', 'not_used')));
    expect(all.where((i) => i['key'] == 'kde_widget:com.maprisma.panel'), hasLength(1));
    expect(one(all, 'kwin_script:maprisma-tiling')['state'], 'on');
    expect(one(all, 'kwin_script:minimizeall')['state'], 'off', reason: 'kwinrc beats EnabledByDefault');
    expect(one(all, 'kwin_effect:cube')['state'], 'off');
    expect(all.where((i) => i['kind'] == 'cosmic_applet'), isEmpty, reason: 'only the running desktop');
  });

  test('COSMIC: applets in the panel or the dock, other .desktop files left out', () async {
    w.writeFile(home('.local/share/applications/io.maprisma.Radio.desktop'), '[Desktop Entry]\nName=Radio\nComment=Web radio\nIcon=radio-symbolic\nX-CosmicApplet=true\n');
    w.writeFile(sys('/usr/share/applications/com.system76.CosmicAppletTime.desktop'), '[Desktop Entry]\nName=Date and time\nX-CosmicApplet=true\n');
    w.writeFile(sys('/usr/share/applications/firefox.desktop'), '[Desktop Entry]\nName=Firefox\n');
    w.writeFile(home('.config/cosmic/com.system76.CosmicPanel.Dock/v1/plugins_center'), 'Some([\n    "io.maprisma.Radio",\n])\n');

    final all = await items('COSMIC');
    expect(one(all, 'cosmic_applet:io.maprisma.Radio'), allOf(containsPair('name', 'Radio'), containsPair('state', 'in_use'), containsPair('icon', 'radio-symbolic')));
    expect(one(all, 'cosmic_applet:com.system76.CosmicAppletTime'), allOf(containsPair('source', 'system'), containsPair('state', 'not_used')));
    expect(all.where((i) => i['id'] == 'firefox'), isEmpty);
  });

  test('Maprisma add-ons: user and package folders, on unless switched off', () async {
    json(home('.local/share/maprisma/addons/agent-claude/addon.json'), {'id': 'agent-claude', 'name': 'Claude Code', 'version': '2', 'summary': 'Watches Claude', 'kind': 'agent'});
    json(sys('/usr/lib/maprisma/addons/agent-claude/addon.json'), {'id': 'agent-claude', 'name': 'Old', 'version': '1'});
    json(sys('/usr/lib/maprisma/addons/agent-codex/addon.json'), {'id': 'agent-codex', 'name': 'Codex', 'version': '1'});
    json(home('.config/maprisma/settings.json'), {'addons_enabled': ['agent-claude', 'agent-codex'], 'addons_off': ['agent-codex']});

    final all = await items('COSMIC');
    expect(one(all, 'maprisma_addon:agent-claude'), allOf(containsPair('version', '2'), containsPair('source', 'user'), containsPair('state', 'on'), containsPair('description', 'Watches Claude')));
    expect(one(all, 'maprisma_addon:agent-codex'), allOf(containsPair('source', 'system'), containsPair('state', 'off')));
  });

  test('AI: Claude plugins, skills and MCP servers per agent; MCP arguments and environment never read out', () async {
    json(home('.claude/plugins/installed_plugins.json'), {
      'version': 2,
      'plugins': {
        'easel@official': [{'scope': 'user', 'version': '1.2.0', 'installPath': '/x'}],
        'docs@official': [{'scope': 'user', 'version': '0.1'}],
      },
    });
    json(home('.claude/settings.json'), {'enabledPlugins': {'docs@official': false}});
    w.writeFile(home('.agents/skills/pdf/SKILL.md'), '---\nname: pdf\ndescription: "Work with PDF files"\n---\nbody');
    w.writeFile(home('.claude/skills/pdf/SKILL.md'), '---\nname: pdf\n---\n');
    w.writeFile(home('.codex/skills/pdf/SKILL.md'), '---\nname: pdf\n---\n');
    w.writeFile(home('.claude/skills/notes/README.md'), 'not a skill');
    json(home('.claude.json'), {
      'mcpServers': {
        'ai-monitor': {'type': 'stdio', 'command': '/opt/bin/ai-monitor-mcp', 'args': ['--token', 'SECRET'], 'env': {'KEY': 'SECRET'}},
        'web': {'url': 'https://mcp.example.com/sse'},
      },
    });
    json(home('.gemini/config/mcp_config.json'), {'mcpServers': {'ai-monitor': {'command': 'ai-monitor-mcp'}}});
    w.writeFile(home('.codex/config.toml'), '[tui]\nx = 1\n\n[mcp_servers.solid]\ncommand = "/usr/bin/solid-mcp"\nargs = ["--key", "SECRET"]\n');

    final all = await items('KDE');
    expect(one(all, 'claude_plugin:easel@official'), allOf(containsPair('name', 'easel'), containsPair('version', '1.2.0'), containsPair('state', 'on'), containsPair('section', 'ai')));
    expect(one(all, 'claude_plugin:docs@official')['state'], 'off');
    final pdf = one(all, 'skill:pdf');
    expect(pdf['description'], 'Work with PDF files');
    expect(pdf['agents'], unorderedEquals(['claude', 'codex', 'shared']));
    expect(all.where((i) => i['key'] == 'skill:notes'), isEmpty);
    expect(one(all, 'mcp:ai-monitor'), allOf(containsPair('description', 'ai-monitor-mcp'), containsPair('agents', ['claude', 'gemini'])));
    expect(one(all, 'mcp:web'), allOf(containsPair('description', 'mcp.example.com'), containsPair('detail', 'http')));
    expect(one(all, 'mcp:solid'), allOf(containsPair('description', 'solid-mcp'), containsPair('agents', ['codex'])));
    expect(jsonEncode(all), isNot(contains('SECRET')));
  });

  test('Omarchy plugins: manifests, on/off from the running shell', () async {
    json(home('.config/omarchy/plugins/wlan/manifest.json'), {'id': 'ubruckhaus.wlan-monitor', 'name': 'WLAN Monitor', 'version': '0.11.0', 'description': 'Wi-Fi'});
    json(home('.config/omarchy/plugins/hue/manifest.json'), {'id': 'ubruckhaus.hue', 'name': 'Hue Lights', 'version': '1.0'});
    w.writeFile(p.join(w.fakeBin, 'omarchy-shell'), '#!/bin/sh\necho \'[{"id":"ubruckhaus.wlan-monitor","enabled":true},{"id":"ubruckhaus.hue","enabled":false}]\'\n', mode: '755');

    final all = await items('Hyprland');
    expect(one(all, 'omarchy_plugin:ubruckhaus.wlan-monitor'), allOf(containsPair('name', 'WLAN Monitor'), containsPair('state', 'on'), containsPair('section', 'omarchy')));
    expect(one(all, 'omarchy_plugin:ubruckhaus.hue')['state'], 'off');
  });

  test('plugin checks offer only a clean ancestor and never fetch in the installed checkout', () async {
    final folder = home('.config/omarchy/plugins/demo');
    final repo = w.repo('plugin');
    final parent = w.head('plugin');
    w.writeFile(p.join(repo, 'manifest.json'), '{"id":"demo"}');
    w.git(repo, ['add', '.']);
    w.git(repo, ['commit', '-qm', 'manifest']);
    Directory(folder).parent.createSync(recursive: true);
    w.git(w.home, ['clone', '-q', repo, folder]);
    w.git(folder, ['remote', 'set-url', 'origin', 'https://github.com/test/demo.git']);
    w.writeFile(p.join(repo, 'new'), 'update');
    w.git(repo, ['add', '.']);
    w.git(repo, ['commit', '-qm', 'update']);
    final git = Link(p.join(w.fakeBin, 'git'));
    final realGit = git.targetSync();
    final latest = w.head('plugin');
    git.deleteSync();
    w.fake('git', '''
case " \$* " in
  *" ls-remote "*) echo "$latest\tHEAD";;
  *" fetch "*)
    [ "\$PWD" != "$folder" ] || exit 1
    GIT_ALLOW_PROTOCOL=file exec "$realGit" fetch -q "$repo" HEAD;;
  *) exec "$realGit" "\$@";;
esac''');
    final core = w.core();
    const key = 'omarchy_plugin:demo';
    expect((await core.call('plugins.check_updates'))['updates'], [key]);
    expect(File(p.join(folder, '.git/FETCH_HEAD')).existsSync(), false);
    w.writeFile(p.join(folder, 'local'), 'keep');
    expect((await core.call('plugins.check_updates'))['unavailable'], [key]);
    expect(w.git(folder, ['rev-parse', 'HEAD~1']).stdout.toString().trim(), parent);
  });

  group('actions', () {
    // A fake tool: its arguments go to $HOME/calls, one line per call; FAIL=1 makes it fail.
    void tool(String name) => w.fake(name, r'''
echo "${0##*/} $*" >> "$HOME/calls"
if [ -n "$FAIL" ]; then echo "it broke" >&2; exit 3; fi''');
    List<String> calls() {
      final f = File(home('calls'));
      return f.existsSync() ? f.readAsLinesSync() : const [];
    }

    Future<Map<String, dynamic>> act(String desktop, String key, String action, {Map<String, String> extra = const {}}) =>
        w.core(desktop: desktop, extra: extra).call('plugins.act', {'key': key, 'action': action});

    test('KDE: KWin scripts switched with kwriteconfig6 and reloaded; only the user\'s own can be removed', () async {
      kpackage(home('.local/share/kwin/scripts'), 'maprisma-tiling', 'Maprisma Tiling');
      kpackage(sys('/usr/share/kwin/scripts'), 'minimizeall', 'Minimize all');
      kpackage(home('.local/share/plasma/plasmoids'), 'com.maprisma.panel', 'Maprisma Icons');
      w.writeFile(home('.config/kwinrc'), '[Plugins]\nmaprisma-tilingEnabled=true\n');
      for (final t in ['kwriteconfig6', 'qdbus6', 'kpackagetool6']) {
        tool(t);
      }
      final all = await items('KDE');
      expect(one(all, 'kwin_script:maprisma-tiling')['actions'], ['disable', 'remove']);
      expect(one(all, 'kwin_script:minimizeall')['actions'], ['enable']);
      expect(one(all, 'kde_widget:com.maprisma.panel')['actions'], ['remove']);

      await act('KDE', 'kwin_script:maprisma-tiling', 'disable');
      expect(calls(), ['kwriteconfig6 --file kwinrc --group Plugins --key maprisma-tilingEnabled false', 'qdbus6 org.kde.KWin /KWin reconfigure']);
      await act('KDE', 'kde_widget:com.maprisma.panel', 'remove');
      expect(calls().last, 'kpackagetool6 --type Plasma/Applet --remove com.maprisma.panel');
      await expectLater(act('KDE', 'kwin_script:minimizeall', 'remove'), throwsA(isA<RouteError>()));
      await expectLater(act('KDE', 'kwin_script:minimizeall', 'disable'), throwsA(isA<RouteError>()), reason: 'already off');
    });

    test('a failing tool reports its last line', () async {
      kpackage(home('.local/share/kwin/scripts'), 'maprisma-tiling', 'Maprisma Tiling');
      tool('kpackagetool6');
      await expectLater(
        act('KDE', 'kwin_script:maprisma-tiling', 'remove', extra: {'FAIL': '1'}),
        throwsA(isA<RouteError>().having((e) => e.message, 'message', 'it broke')),
      );
    });

    test('Maprisma add-ons: on/off written to Maprisma\'s settings, other keys kept', () async {
      json(sys('/usr/lib/maprisma/addons/agent-codex/addon.json'), {'id': 'agent-codex', 'name': 'Codex'});
      json(sys('/usr/lib/maprisma/addons/agent-claude/addon.json'), {'id': 'agent-claude', 'name': 'Claude'});
      json(home('.config/maprisma/settings.json'), {'language': 'de', 'addons_enabled': ['agent-claude', 'agent-codex'], 'addons_off': ['agent-codex']});
      final on = await act('COSMIC', 'maprisma_addon:agent-codex', 'enable');
      expect((on['item'] as Map)['state'], 'on');
      var saved = jsonDecode(File(home('.config/maprisma/settings.json')).readAsStringSync()) as Map;
      expect(saved, {'language': 'de', 'addons_enabled': ['agent-claude', 'agent-codex'], 'addons_off': <String>[]});
      await act('COSMIC', 'maprisma_addon:agent-claude', 'disable');
      saved = jsonDecode(File(home('.config/maprisma/settings.json')).readAsStringSync()) as Map;
      expect(saved['addons_off'], ['agent-claude']);
      expect(saved['addons_enabled'], ['agent-codex']);
    });

    test('Claude plugins and MCP servers through the claude command; COSMIC applets go to the Bar page', () async {
      json(home('.claude/plugins/installed_plugins.json'), {'plugins': {'easel@official': [{'version': '1'}]}});
      json(home('.claude.json'), {'mcpServers': {'ai-monitor': {'command': 'x'}}});
      json(home('.gemini/config/mcp_config.json'), {'mcpServers': {'only-gemini': {'command': 'y'}}});
      w.writeFile(home('.local/share/applications/io.maprisma.Radio.desktop'), '[Desktop Entry]\nName=Radio\nX-CosmicApplet=true\n');
      var all = await items('COSMIC');
      expect(one(all, 'claude_plugin:easel@official')['actions'], isEmpty, reason: 'no claude command');
      tool('claude');
      all = await items('COSMIC');
      expect(one(all, 'claude_plugin:easel@official')['actions'], ['disable', 'update', 'remove']);
      expect(one(all, 'mcp:ai-monitor')['actions'], ['remove']);
      expect(one(all, 'mcp:only-gemini')['actions'], isEmpty);
      expect(one(all, 'cosmic_applet:io.maprisma.Radio')['actions'], ['bar']);
      await act('COSMIC', 'claude_plugin:easel@official', 'remove');
      await act('COSMIC', 'mcp:ai-monitor', 'remove');
      expect(calls(), ['claude plugin uninstall easel@official', 'claude mcp remove ai-monitor --scope user']);
      await expectLater(act('COSMIC', 'cosmic_applet:io.maprisma.Radio', 'bar'), throwsA(isA<RouteError>()));
    });

    test('Omarchy plugins through the omarchy command; the system\'s own are not removed', () async {
      json(home('.config/omarchy/plugins/wlan/manifest.json'), {'id': 'ubruckhaus.wlan-monitor', 'name': 'WLAN Monitor'});
      w.fake('omarchy-shell', 'echo \'[{"id":"ubruckhaus.wlan-monitor","enabled":true}]\'');
      tool('omarchy');
      expect(one(await items('Hyprland'), 'omarchy_plugin:ubruckhaus.wlan-monitor')['actions'], ['disable', 'update', 'remove']);
      await act('Hyprland', 'omarchy_plugin:ubruckhaus.wlan-monitor', 'update');
      await act('Hyprland', 'omarchy_plugin:ubruckhaus.wlan-monitor', 'remove');
      expect(calls(), ['omarchy plugin update ubruckhaus.wlan-monitor --yes', 'omarchy plugin remove ubruckhaus.wlan-monitor --yes']);
    });
  });

  test('an empty home lists nothing and fails nowhere', () async {
    for (final d in ['KDE', 'COSMIC', 'Hyprland', 'GNOME']) {
      expect(await items(d), isEmpty, reason: d);
    }
  });
}
