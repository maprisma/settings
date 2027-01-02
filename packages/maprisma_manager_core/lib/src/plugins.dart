import 'dart:convert';
import 'dart:io';

import 'package:maprisma_core_kit/files.dart' show withFileLock;
import 'package:path/path.dart' as p;

import 'bar_cosmic.dart';
import 'catalog_model.dart';
import 'context.dart';
import 'translations.dart';

/// The Plugins page (read side): everything that plugs into something on this PC, in four
/// sections.
///
/// * `desktop`: the desktop's own plugins, only for the desktop running: KDE widgets
///   (plasmoids, in use when placed in a panel or on the desktop) and KWin scripts and effects
///   (on/off in kwinrc [Plugins]); COSMIC panel applets (.desktop files with X-CosmicApplet, in
///   the panel or not); Hyprland plugins (`hyprctl plugin list`).
/// * `maprisma`: Maprisma's signed add-ons (~/.local/share/maprisma/addons, on/off in
///   ~/.config/maprisma/settings.json `addons_enabled` / `addons_off`).
/// * `ai`: AI agent plugins: Claude Code plugins (installed_plugins.json, `enabledPlugins`),
///   skills (Claude, Codex, Gemini, the shared ~/.agents folder) and MCP servers (Claude, Gemini,
///   Codex): one row per name with the agents that have it. Only names and commands are read:
///   never an MCP server's environment or arguments (they may hold keys).
/// * `omarchy`: Omarchy shell plugins (~/.config/omarchy/plugins and $OMARCHY_PATH/shell/plugins,
///   on/off from `omarchy-shell shell listPlugins` when it runs).
///
/// Files go through the paths (a temporary HOME and root in tests); nothing is changed here.
final class PluginsService {
  PluginsService(this.ctx);
  final Ctx ctx;

  String get _home => ctx.paths.home;
  String get _config => ctx.paths.config;
  String get _data => ctx.paths.data;

  static const _maxFile = 512 * 1024;

  String? _text(String path, {int max = _maxFile}) {
    try {
      final f = File(path);
      if (f.lengthSync() > max) return null;
      return f.readAsStringSync();
    } on FileSystemException {
      return null;
    }
  }

  Object? _json(String path, {int max = _maxFile}) {
    final t = _text(path, max: max);
    if (t == null) return null;
    try {
      return jsonDecode(t);
    } on FormatException {
      return null;
    }
  }

  List<Directory> _dirs(String path) {
    try {
      return [
        for (final e in Directory(path).listSync(followLinks: true))
          if (e is Directory) e,
      ]..sort((a, b) => a.path.compareTo(b.path));
    } on FileSystemException {
      return const [];
    }
  }

  List<File> _files(String path, String ending) {
    try {
      return [
        for (final e in Directory(path).listSync(followLinks: true))
          if (e is File && e.path.endsWith(ending)) e,
      ]..sort((a, b) => a.path.compareTo(b.path));
    } on FileSystemException {
      return const [];
    }
  }

  /// `[Group]` → key → value of an INI file (KDE's rc files, .desktop files).
  static Map<String, Map<String, String>> ini(String text) {
    final out = <String, Map<String, String>>{};
    var group = '';
    for (final raw in const LineSplitter().convert(text)) {
      final line = raw.trim();
      if (line.isEmpty || line.startsWith('#') || line.startsWith(';')) {
        continue;
      }
      if (line.startsWith('[') && line.endsWith(']')) {
        group = line.substring(1, line.length - 1);
        continue;
      }
      final eq = line.indexOf('=');
      if (eq <= 0) continue;
      out.putIfAbsent(group, () => {})[line.substring(0, eq).trim()] = line
          .substring(eq + 1)
          .trim();
    }
    return out;
  }

  static Map<String, Object?> _item({
    required String kind,
    required String section,
    required String id,
    required String name,
    String version = '',
    String description = '',
    String icon = '',
    String source = 'user',
    String? state,
    String path = '',
    List<String> agents = const [],
    String detail = '',
  }) => {
    'key': '$kind:$id',
    'kind': kind,
    'section': section,
    'id': id,
    'name': name.isEmpty ? id : name,
    'version': version,
    'description': description,
    'icon': icon,
    'source': source,
    'state': state,
    'path': path,
    'agents': agents,
    'detail': detail,
  };

  Future<Map<String, Object?>> list() async {
    final items = <Map<String, Object?>>[];
    switch (ctx.desktop) {
      case DesktopId.kde:
        items
          ..addAll(kdeWidgets())
          ..addAll(kwinPackages('scripts', 'kwin_script'))
          ..addAll(kwinPackages('effects', 'kwin_effect'));
      case DesktopId.cosmic:
        items.addAll(cosmicApplets());
      case DesktopId.hyprland:
        items.addAll(await hyprPlugins());
      default:
        break;
    }
    items
      ..addAll(maprismaAddons())
      ..addAll(claudePlugins())
      ..addAll(skills())
      ..addAll(mcpServers())
      ..addAll(await omarchyPlugins());
    for (final i in items) {
      i['actions'] = actionsFor(i);
    }
    return {'desktop': ctx.desktop.name, 'items': items};
  }

  /// Explicit check only. Never fetch into a plugin checkout or execute its
  /// transport configuration. Compare public default-branch history in a
  /// disposable bare repo. Unknown ancestry must not be offered as an update.
  Future<Map<String, dynamic>> checkUpdates() async {
    final updates = <String>[], unknown = <String>[];
    final pending = (await omarchyPlugins()).where((i) => i['source'] == 'user').toList();
    const env = {
      'GIT_TERMINAL_PROMPT': '0', 'GIT_OPTIONAL_LOCKS': '0', 'GIT_NO_LAZY_FETCH': '1',
      'GIT_CONFIG_NOSYSTEM': '1', 'GIT_CONFIG_GLOBAL': '/dev/null', 'GIT_CONFIG_COUNT': '0',
      'GIT_ASKPASS': '/bin/false', 'GIT_ALLOW_PROTOCOL': 'https',
    };
    Future<bool?> behind(Map i) async {
      final dir = i['path'] as String;
      if (p.basename(dir) != i['id'] || FileSystemEntity.typeSync('$dir/.git', followLinks: false) != FileSystemEntityType.directory) return null;
      Future<String?> read(List<String> args) async {
        final res = await ctx.runner.run(['git', '-c', 'core.fsmonitor=false', '-c', 'core.hooksPath=/dev/null', '-C', dir,...args], extraEnv:env);
        return res.ok ? res.stdout.trim() : null;
      }
      final repo = await read(['config','--local','--get','remote.origin.url']);
      if (repo == null || !RegExp(r'^https://github\.com/[a-zA-Z0-9_-]+/[a-zA-Z0-9_.-]+/?$').hasMatch(repo) || repo.contains('..')) return null;
      final head = await read(['rev-parse','--verify','HEAD']);
      if (head == null || !RegExp(r'^[0-9a-f]{40}$').hasMatch(head)) return null;
      final scratch = await Directory.systemTemp.createTemp('settings-check-');
      try {
        Future<String?> git(List<String> args) async {
          final r = await ctx.runner.run(['git','-c','credential.helper=','-c','core.hooksPath=/dev/null',...args], cwd:scratch.path,extraEnv:env,timeout:const Duration(seconds:15));
          return r.ok ? r.stdout.trim() : null;
        }
        final tip = (await git(['ls-remote','--exit-code','--',repo,'HEAD']))?.split('\t').first;
        if(tip==null)return null;
        if(tip==head)return false;
        if(await git(['init','--bare','--quiet','.'])==null)return null;
        if(await git(['fetch','--no-tags','--no-recurse-submodules','--depth=100','--filter=tree:0','--',repo,'HEAD'])==null)return null;
        final history=await git(['rev-list','FETCH_HEAD']);
        if(history==null || !history.split('\n').contains(head))return null;
        if(history.split('\n').first==head)return false;
        if(await read(['status','--porcelain','--untracked-files=normal'])!='')return null;
        return true;
      }finally{await scratch.delete(recursive:true);}
    }
    Future<void> worker() async {
      while(pending.isNotEmpty){
        final i=pending.removeLast(), key=i['key'] as String;
        try{
          final status=await behind(i);
          if(status==true)updates.add(key);
          if(status==null)unknown.add(key);
        }on FileSystemException{unknown.add(key);}
      }
    }
    await Future.wait([for(var n=0;n<4;n++)worker()]);
    return {'updates':updates,'unavailable':unknown};
  }

  // ---- Actions ----

  bool _has(String tool) => ctx.runner.which(tool) != null;

  /// What can be done to [i] here: `enable` / `disable` (the one that changes its state),
  /// `update`, `remove` (only what the user installed, never the desktop's or a package's own),
  /// and `bar` (a COSMIC applet: placed on the Bar page). Each only when its tool is there.
  List<String> actionsFor(Map<String, Object?> i) {
    final state = i['state'], user = i['source'] == 'user';
    final toggle = [if (state == 'off') 'enable', if (state == 'on') 'disable'];
    return switch (i['kind']) {
      'kwin_script' || 'kwin_effect' => [
        if (_has('kwriteconfig6')) ...toggle,
        if (user && _has('kpackagetool6')) 'remove',
      ],
      'kde_widget' => [if (user && _has('kpackagetool6')) 'remove'],
      'cosmic_applet' => ['bar'],
      'maprisma_addon' => toggle,
      'claude_plugin' => [if (_has('claude')) ...[...toggle, 'update', 'remove']],
      'mcp' => [if (_has('claude') && (i['agents'] as List).contains('claude')) 'remove'],
      'omarchy_plugin' => [
        if (_has('omarchy')) ...[...toggle, 'update', if (user) 'remove'],
      ],
      _ => const <String>[],
    };
  }

  /// Runs [action] on the plugin [key] (as plugins.list gave it); the action must be one of its
  /// `actions`. Returns the plugin as it is afterwards (null: gone).
  Future<Map<String, Object?>> act(String key, String action) async {
    final before = ((await list())['items'] as List).cast<Map<String, Object?>>();
    final i = before.where((x) => x['key'] == key).firstOrNull;
    if (i == null) throw RouteError('not_found', trf('no plugin {0}', [key]));
    if (!(i['actions'] as List).contains(action) || action == 'bar') {
      throw RouteError('bad_params', trf('{0} can not do "{1}" here', [i['name'], action]));
    }
    final id = i['id'] as String, on = action == 'enable';
    switch ('${i['kind']}:$action') {
      case 'kwin_script:enable' || 'kwin_script:disable' || 'kwin_effect:enable' || 'kwin_effect:disable':
        await _run(['kwriteconfig6', '--file', 'kwinrc', '--group', 'Plugins', '--key', '${id}Enabled', '$on']);
        // KWin loads or unloads it now; without a running KWin it does so at the next start.
        if (_has('qdbus6')) await ctx.runner.run(['qdbus6', 'org.kde.KWin', '/KWin', 'reconfigure'], timeout: const Duration(seconds: 8));
      case 'kwin_script:remove':
        await _run(['kpackagetool6', '--type', 'KWin/Script', '--remove', id]);
      case 'kwin_effect:remove':
        await _run(['kpackagetool6', '--type', 'KWin/Effect', '--remove', id]);
      case 'kde_widget:remove':
        await _run(['kpackagetool6', '--type', 'Plasma/Applet', '--remove', id]);
      case 'maprisma_addon:enable' || 'maprisma_addon:disable':
        _setAddon(id, on);
      case 'claude_plugin:enable' || 'claude_plugin:disable' || 'claude_plugin:update':
        await _run(['claude', 'plugin', action, id], timeout: const Duration(minutes: 2));
      case 'claude_plugin:remove':
        await _run(['claude', 'plugin', 'uninstall', id], timeout: const Duration(minutes: 2));
      case 'mcp:remove':
        await _run(['claude', 'mcp', 'remove', id, '--scope', 'user']);
      case 'omarchy_plugin:enable' || 'omarchy_plugin:disable':
        await _run(['omarchy', 'plugin', action, id]);
      case 'omarchy_plugin:update':
        await _run(['omarchy', 'plugin', 'update', id, '--yes'], timeout: const Duration(minutes: 3));
      case 'omarchy_plugin:remove':
        await _run(['omarchy', 'plugin', 'remove', id, '--yes'], timeout: const Duration(minutes: 2));
      default:
        throw RouteError('bad_params', action);
    }
    final after = ((await list())['items'] as List).cast<Map<String, Object?>>();
    return {'key': key, 'action': action, 'item': after.where((x) => x['key'] == key).firstOrNull};
  }

  Future<void> _run(List<String> argv, {Duration timeout = const Duration(seconds: 30)}) async {
    final r = await ctx.runner.run(argv, timeout: timeout);
    if (r.ok) return;
    final lines = '${r.stderr}\n${r.stdout}'.split('\n').map((l) => l.trim()).where((l) => l.isNotEmpty).toList();
    throw RouteError('failed', lines.isEmpty ? trf('{0} ended with code {1}', [argv.first, r.code]) : lines.last);
  }

  /// Maprisma's add-on switch: `addons_enabled` and `addons_off` in ~/.config/maprisma/settings.json,
  /// under the lock Maprisma takes for it (flock on settings.json.lock), every other key kept.
  void _setAddon(String id, bool on) {
    final file = p.join(_config, 'maprisma/settings.json');
    withFileLock('$file.lock', () {
      Object? saved;
      try {
        saved = jsonDecode(File(file).readAsStringSync());
      } on PathNotFoundException {
        saved = <String, Object?>{};
      } on FormatException {
        throw RouteError('failed', tr("Maprisma's settings file is not readable"));
      }
      if (saved is! Map) throw RouteError('failed', tr("Maprisma's settings file is not readable"));
      final m = Map<String, Object?>.from(saved);
      List<String> ids(String k) => [...((m[k] as List?) ?? const []).whereType<String>()];
      final enabled = ids('addons_enabled')..remove(id);
      final off = ids('addons_off')..remove(id);
      if (on) {
        enabled.add(id);
      } else {
        off.add(id);
      }
      m['addons_enabled'] = enabled..sort();
      m['addons_off'] = off..sort();
      atomicWrite(file, '${const JsonEncoder.withIndent('  ').convert(m)}\n');
    });
  }

  // ---- KDE ----

  /// A KPackage's metadata.json: KPlugin.{Id, Name, Description, Icon, Version, EnabledByDefault}.
  Map<String, Object?>? _kpackage(Directory dir) {
    final m = _json(p.join(dir.path, 'metadata.json'));
    if (m is! Map || m['KPlugin'] is! Map) return null;
    final k = m['KPlugin'] as Map;
    String s(String key) => k[key] is String ? k[key] as String : '';
    return {
      'id': s('Id').isEmpty ? p.basename(dir.path) : s('Id'),
      'name': s('Name'),
      'description': s('Description'),
      'icon': s('Icon'),
      'version': s('Version'),
      'enabledByDefault': k['EnabledByDefault'] == true,
    };
  }

  /// Plasma widgets: user ones and the system's packaged ones; in use when an applet of that
  /// plugin sits in plasma-org.kde.plasma.desktop-appletsrc.
  List<Map<String, Object?>> kdeWidgets() {
    final placed = <String>{};
    final rc = _text(
      p.join(_config, 'plasma-org.kde.plasma.desktop-appletsrc'),
    );
    if (rc != null) {
      for (final m in RegExp(
        r'^plugin=(.+)$',
        multiLine: true,
      ).allMatches(rc)) {
        placed.add(m.group(1)!.trim());
      }
    }
    final seen = <String>{};
    final out = <Map<String, Object?>>[];
    for (final (root, source) in [
      (p.join(_data, 'plasma/plasmoids'), 'user'),
      (ctx.paths.sys('/usr/share/plasma/plasmoids'), 'system'),
    ]) {
      for (final dir in _dirs(root)) {
        final k = _kpackage(dir);
        if (k == null || !seen.add(k['id'] as String)) continue;
        out.add(
          _item(
            kind: 'kde_widget',
            section: 'desktop',
            id: k['id'] as String,
            name: k['name'] as String,
            version: k['version'] as String,
            description: k['description'] as String,
            icon: k['icon'] as String,
            source: source,
            state: placed.contains(k['id']) ? 'in_use' : 'not_used',
            path: dir.path,
          ),
        );
      }
    }
    return out;
  }

  /// KWin scripts or effects ([folder] `scripts` / `effects`): on/off from kwinrc [Plugins]
  /// `<id>Enabled`, else the package's EnabledByDefault.
  List<Map<String, Object?>> kwinPackages(String folder, String kind) {
    final plugins =
        ini(_text(p.join(_config, 'kwinrc')) ?? '')['Plugins'] ?? const {};
    final seen = <String>{};
    final out = <Map<String, Object?>>[];
    for (final (root, source) in [
      (p.join(_data, 'kwin', folder), 'user'),
      (ctx.paths.sys('/usr/share/kwin/$folder'), 'system'),
    ]) {
      for (final dir in _dirs(root)) {
        final k = _kpackage(dir);
        if (k == null || !seen.add(k['id'] as String)) continue;
        final set = plugins['${k['id']}Enabled'];
        final on = set == null ? k['enabledByDefault'] == true : set == 'true';
        out.add(
          _item(
            kind: kind,
            section: 'desktop',
            id: k['id'] as String,
            name: k['name'] as String,
            version: k['version'] as String,
            description: k['description'] as String,
            icon: k['icon'] as String,
            source: source,
            state: on ? 'on' : 'off',
            path: dir.path,
          ),
        );
      }
    }
    return out;
  }

  // ---- COSMIC ----

  /// Panel applets: .desktop files with X-CosmicApplet=true (user before system); in the panel
  /// when the panel's or the dock's plugins_wings / plugins_center name them.
  List<Map<String, Object?>> cosmicApplets() {
    final inPanel = <String>{};
    for (final instance in ['Panel', 'Dock']) {
      for (final ids in CosmicPanelConfig.read(
        ctx.paths,
        instance,
      ).layout.areas.values) {
        inPanel.addAll(ids);
      }
    }
    final seen = <String>{};
    final out = <Map<String, Object?>>[];
    for (final (root, source) in [
      (ctx.paths.apps, 'user'),
      (ctx.paths.sys('/usr/share/applications'), 'system'),
    ]) {
      for (final f in _files(root, '.desktop')) {
        final entry = ini(_text(f.path, max: 64 * 1024) ?? '')['Desktop Entry'];
        if (entry == null || entry['X-CosmicApplet'] != 'true') continue;
        final id = p.basenameWithoutExtension(f.path);
        if (!seen.add(id)) continue;
        out.add(
          _item(
            kind: 'cosmic_applet',
            section: 'desktop',
            id: id,
            name: entry['Name'] ?? id,
            description: entry['Comment'] ?? '',
            icon: entry['Icon'] ?? '',
            source: source,
            state: inPanel.contains(id) ? 'in_use' : 'not_used',
            path: f.path,
          ),
        );
      }
    }
    return out;
  }

  // ---- Hyprland ----

  /// Plugins Hyprland has loaded (`hyprctl plugin list -j`: name, author, version, description).
  Future<List<Map<String, Object?>>> hyprPlugins() async {
    if (ctx.runner.which('hyprctl') == null) return const [];
    final r = await ctx.runner.run([
      'hyprctl',
      'plugin',
      'list',
      '-j',
    ], timeout: const Duration(seconds: 5));
    if (!r.ok) return const [];
    Object? list;
    try {
      list = jsonDecode(r.stdout);
    } on FormatException {
      return const [];
    }
    if (list is! List) return const [];
    return [
      for (final e in list)
        if (e is Map && e['name'] is String)
          _item(
            kind: 'hypr_plugin',
            section: 'desktop',
            id: e['name'] as String,
            name: e['name'] as String,
            version: '${e['version'] ?? ''}',
            description: '${e['description'] ?? ''}',
            state: 'on',
          ),
    ];
  }

  // ---- Maprisma ----

  /// Maprisma's add-ons: addon.json in ~/.local/share/maprisma/addons/ID, then the package's
  /// /usr/lib/maprisma/addons (the user's copy wins); on when the id is in
  /// `addons_enabled` and not in `addons_off`.
  List<Map<String, Object?>> maprismaAddons() {
    final settings = _json(p.join(_config, 'maprisma/settings.json'));
    final enabled = settings is Map && settings['addons_enabled'] is List
        ? {...(settings['addons_enabled'] as List).whereType<String>()}
        : <String>{};
    final off = settings is Map && settings['addons_off'] is List
        ? {...(settings['addons_off'] as List).whereType<String>()}
        : <String>{};
    final out = <Map<String, Object?>>[];
    final seen = <String>{};
    for (final (root, source) in [
      (p.join(_data, 'maprisma/addons'), 'user'),
      (ctx.paths.sys('/usr/lib/maprisma/addons'), 'system'),
    ]) {
      for (final dir in _dirs(root)) {
        final a = _json(p.join(dir.path, 'addon.json'));
        if (a is! Map) continue;
        final id = a['id'] is String ? a['id'] as String : p.basename(dir.path);
        if (!seen.add(id)) continue;
        out.add(
          _item(
            kind: 'maprisma_addon',
            section: 'maprisma',
            id: id,
            name: '${a['name'] ?? id}',
            version: '${a['version'] ?? ''}',
            description: '${a['summary'] ?? a['description'] ?? ''}',
            source: source,
            state: enabled.contains(id) && !off.contains(id) ? 'on' : 'off',
            path: dir.path,
            detail: '${a['kind'] ?? ''}',
          ),
        );
      }
    }
    return out;
  }

  // ---- AI agents ----

  /// Claude Code plugins: ~/.claude/plugins/installed_plugins.json (`plugins`: "name@market" →
  /// one install or a list of them), on/off from ~/.claude/settings.json `enabledPlugins`.
  List<Map<String, Object?>> claudePlugins() {
    final installed = _json(
      p.join(_home, '.claude/plugins/installed_plugins.json'),
    );
    if (installed is! Map || installed['plugins'] is! Map) return const [];
    final settings = _json(p.join(_home, '.claude/settings.json'));
    final enabled = settings is Map && settings['enabledPlugins'] is Map
        ? settings['enabledPlugins'] as Map
        : const {};
    final out = <Map<String, Object?>>[];
    for (final MapEntry(:key, :value)
        in (installed['plugins'] as Map).entries) {
      if (key is! String) continue;
      final install = value is List
          ? (value.isEmpty ? null : value.first)
          : value;
      final m = install is Map ? install : const {};
      final at = key.indexOf('@');
      out.add(
        _item(
          kind: 'claude_plugin',
          section: 'ai',
          id: key,
          name: at > 0 ? key.substring(0, at) : key,
          version: '${m['version'] ?? ''}',
          description: at > 0 ? key.substring(at + 1) : '',
          source: '${m['scope'] ?? 'user'}',
          state: enabled[key] == false ? 'off' : 'on',
          path: '${m['installPath'] ?? ''}',
          agents: const ['claude'],
        ),
      );
    }
    return out;
  }

  /// SKILL.md's front matter: name and description.
  Map<String, String> _frontMatter(String text) {
    final out = <String, String>{};
    final lines = const LineSplitter().convert(text);
    if (lines.isEmpty || lines.first.trim() != '---') return out;
    for (final line in lines.skip(1)) {
      if (line.trim() == '---') break;
      final colon = line.indexOf(':');
      if (colon <= 0 || line.startsWith(' ')) continue;
      var v = line.substring(colon + 1).trim();
      if (v.length >= 2 &&
          (v.startsWith('"') && v.endsWith('"') ||
              v.startsWith("'") && v.endsWith("'"))) {
        v = v.substring(1, v.length - 1);
      }
      out[line.substring(0, colon).trim()] = v;
    }
    return out;
  }

  /// Skills: one row per skill name with the agents whose skill folder has it (Claude, Codex,
  /// Gemini; "shared" for ~/.agents/skills, which the others link to).
  List<Map<String, Object?>> skills() {
    final roots = [
      ('claude', p.join(_home, '.claude/skills')),
      ('codex', p.join(_home, '.codex/skills')),
      ('gemini', p.join(_home, '.gemini/config/skills')),
      ('shared', p.join(_home, '.agents/skills')),
    ];
    final byName = <String, Map<String, Object?>>{};
    for (final (agent, root) in roots) {
      for (final dir in _dirs(root)) {
        final text = _text(p.join(dir.path, 'SKILL.md'), max: 256 * 1024);
        if (text == null) continue;
        final fm = _frontMatter(text);
        final name = (fm['name'] ?? '').isNotEmpty
            ? fm['name']!
            : p.basename(dir.path);
        final row = byName.putIfAbsent(name, () {
          var path = dir.path;
          try {
            path = dir.resolveSymbolicLinksSync();
          } on FileSystemException {
            // a dangling link: its own path
          }
          return _item(
            kind: 'skill',
            section: 'ai',
            id: name,
            name: name,
            description: fm['description'] ?? '',
            path: path,
            agents: <String>[],
          );
        });
        if ((row['description'] as String).isEmpty && (fm['description'] ?? '').isNotEmpty) {
          row['description'] = fm['description'];
        }
        final agents = row['agents'] as List<String>;
        if (!agents.contains(agent)) agents.add(agent);
      }
    }
    final out = byName.values.toList()
      ..sort(
        (a, b) => (a['name'] as String).toLowerCase().compareTo(
          (b['name'] as String).toLowerCase(),
        ),
      );
    return out;
  }

  /// MCP servers: one row per name with the agents that have it configured (Claude
  /// ~/.claude.json `mcpServers`, Gemini ~/.gemini/config/mcp_config.json, Codex config.toml
  /// `[mcp_servers.NAME]`). Only the program's name is shown, never arguments or environment.
  List<Map<String, Object?>> mcpServers() {
    final byName = <String, Map<String, Object?>>{};
    void add(String agent, String name, Object? spec) {
      final m = spec is Map ? spec : const {};
      final command = m['command'] is String
          ? p.basename(m['command'] as String)
          : (m['url'] is String
                ? Uri.tryParse(m['url'] as String)?.host ?? ''
                : '');
      final type = '${m['type'] ?? (m['url'] != null ? 'http' : 'stdio')}';
      final row = byName.putIfAbsent(
        name,
        () => _item(
          kind: 'mcp',
          section: 'ai',
          id: name,
          name: name,
          description: command,
          detail: type,
          agents: <String>[],
        ),
      );
      final agents = row['agents'] as List<String>;
      if (!agents.contains(agent)) agents.add(agent);
    }

    for (final (agent, file) in [
      ('claude', p.join(_home, '.claude.json')),
      ('gemini', p.join(_home, '.gemini/config/mcp_config.json')),
      ('gemini', p.join(_home, '.gemini/settings.json')),
    ]) {
      final j = _json(file, max: 16 * 1024 * 1024);
      if (j is Map && j['mcpServers'] is Map) {
        for (final e in (j['mcpServers'] as Map).entries) {
          if (e.key is String) add(agent, e.key as String, e.value);
        }
      }
    }
    final toml = _text(p.join(_home, '.codex/config.toml'));
    if (toml != null) {
      String? current;
      for (final line in const LineSplitter().convert(toml)) {
        final head = RegExp(
          r'^\s*\[mcp_servers\.("?)([^"\]]+)\1\]\s*$',
        ).firstMatch(line);
        if (head != null) {
          current = head.group(2);
          add('codex', current!, const {});
          continue;
        }
        if (line.trim().startsWith('[')) {
          current = null;
          continue;
        }
        final cmd = RegExp(r'^\s*command\s*=\s*"([^"]*)"').firstMatch(line);
        if (current != null &&
            cmd != null &&
            (byName[current]!['description'] as String).isEmpty) {
          byName[current]!['description'] = p.basename(cmd.group(1)!);
        }
      }
    }
    final out = byName.values.toList()
      ..sort(
        (a, b) => (a['name'] as String).toLowerCase().compareTo(
          (b['name'] as String).toLowerCase(),
        ),
      );
    return out;
  }

  // ---- Omarchy ----

  /// Omarchy shell plugins: manifest.json in ~/.config/omarchy/plugins/ID (and the system's
  /// $OMARCHY_PATH/shell/plugins); on/off from `omarchy-shell shell listPlugins` when it runs.
  Future<List<Map<String, Object?>>> omarchyPlugins() async {
    final system = ctx.environment['OMARCHY_PATH'] ?? '/usr/share/omarchy';
    final roots = [
      (p.join(_config, 'omarchy/plugins'), 'user'),
      (p.join(ctx.paths.sys(system), 'shell/plugins'), 'system'),
    ];
    final manifests = <String, (Map, String, String)>{};
    for (final (root, source) in roots) {
      for (final dir in _dirs(root)) {
        final m = _json(p.join(dir.path, 'manifest.json'), max: 256 * 1024);
        if (m is! Map || m['id'] is! String) continue;
        manifests.putIfAbsent(m['id'] as String, () => (m, source, dir.path));
      }
    }
    if (manifests.isEmpty) return const [];
    final enabled = <String, bool>{};
    if (ctx.runner.which('omarchy-shell') != null) {
      final r = await ctx.runner.run([
        'omarchy-shell',
        'shell',
        'listPlugins',
      ], timeout: const Duration(seconds: 5));
      if (r.ok) {
        try {
          final list = jsonDecode(r.stdout);
          if (list is List) {
            for (final e in list) {
              if (e is Map && e['id'] is String) {
                enabled[e['id'] as String] = e['enabled'] == true;
              }
            }
          }
        } on FormatException {
          // no states: shown without
        }
      }
    }
    return [
      for (final MapEntry(key: id, value: (m, source, path))
          in manifests.entries)
        _item(
          kind: 'omarchy_plugin',
          section: 'omarchy',
          id: id,
          name: '${m['name'] ?? id}',
          version: '${m['version'] ?? ''}',
          description: '${m['description'] ?? ''}',
          source: source,
          state: enabled.containsKey(id) ? (enabled[id]! ? 'on' : 'off') : null,
          path: path,
        ),
    ];
  }
}
