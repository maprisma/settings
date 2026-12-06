import 'dart:convert';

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

  test('an empty home lists nothing and fails nowhere', () async {
    for (final d in ['KDE', 'COSMIC', 'Hyprland', 'GNOME']) {
      expect(await items(d), isEmpty, reason: d);
    }
  });
}
