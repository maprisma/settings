import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:maprisma_manager_core/maprisma_manager_core.dart' show tr, trf;
import 'package:maprisma_ui/settings.dart';

import 'backend.dart' show ServiceError;
import 'core_call.dart';
import 'desktop_page.dart';
import 'theme.dart';

/// One plugin as `plugins.list` gives it.
typedef PluginItem = Map<String, dynamic>;

/// The Plugins page, laid out like Apps: a filter, then one section per kind of plugin: the
/// desktop's own (KDE widgets and KWin scripts and effects, COSMIC applets, Hyprland plugins),
/// Maprisma's add-ons, the AI agents' plugins, skills and MCP servers, and Omarchy's plugins.
/// The desktop's built-in plugins are hidden until "Show built-in plugins". A row's ⋮ (or a
/// right-click) switches it on or off, updates or removes it (what `plugins.list` offers for it;
/// removing asks first), shows its details, opens its folder or copies its name.
class PluginsPage extends StatefulWidget {
  const PluginsPage({super.key, required this.core, this.onOpenBar});
  final CoreCall core;

  /// Opens the Bar page (a COSMIC applet is put in or taken out of the panel there).
  final VoidCallback? onOpenBar;
  @override
  State<PluginsPage> createState() => PluginsPageState();
}

class PluginsPageState extends State<PluginsPage> with RoutePage {
  @override
  CoreCall get core => widget.core;
  @override
  String get getRoute => 'plugins.list';

  final filter = TextEditingController();
  final filterFocus = FocusNode();
  String query = '';
  bool builtIn = false;

  /// The plugin an action runs on (its row shows a spinner).
  String? busy;
  bool checking = false;
  final updates = <String>{};

  Future<void> checkUpdates() async {
    if (checking || busy != null) return;
    setState(() => checking = true);
    try {
      final r = await core('plugins.check_updates');
      if (!mounted) return;
      updates..clear()..addAll((r['updates'] as List).cast<String>());
      final skipped = (r['unavailable'] as List).length;
      tellOn(this, skipped == 0 ? trf('Plugin updates available: {0}', [updates.length]) :
        trf('{0} plugin updates available · {1} could not be checked', [updates.length, skipped]));
    } on ServiceError catch (e) {
      tellOn(this, failure(e));
    } finally {
      if (mounted) setState(() => checking = false);
    }
  }

  @override
  void dispose() {
    filter.dispose();
    filterFocus.dispose();
    super.dispose();
  }

  /// The kinds in the page's order, with their section title and symbol.
  static const kinds = [
    'kde_widget', 'kwin_script', 'kwin_effect', 'cosmic_applet', 'hypr_plugin', //
    'maprisma_addon', 'claude_plugin', 'skill', 'mcp', 'omarchy_plugin',
  ];

  static String kindTitle(String kind) => switch (kind) {
    'kde_widget' => tr('KDE widgets'),
    'kwin_script' => tr('KWin scripts'),
    'kwin_effect' => tr('KWin effects'),
    'cosmic_applet' => tr('COSMIC panel applets'),
    'hypr_plugin' => tr('Hyprland plugins'),
    'maprisma_addon' => tr('Maprisma add-ons'),
    'claude_plugin' => tr('Claude Code plugins'),
    'skill' => tr('AI skills'),
    'mcp' => tr('MCP servers'),
    'omarchy_plugin' => tr('Omarchy plugins'),
    _ => kind,
  };

  static IconData kindIcon(String kind) => switch (kind) {
    'kde_widget' => Icons.widgets_outlined,
    'kwin_script' => Icons.integration_instructions_outlined,
    'kwin_effect' => Icons.auto_awesome_outlined,
    'cosmic_applet' => Icons.view_agenda_outlined,
    'hypr_plugin' => Icons.settings_input_component_outlined,
    'maprisma_addon' => Icons.hub_outlined,
    'claude_plugin' => Icons.smart_toy_outlined,
    'skill' => Icons.school_outlined,
    'mcp' => Icons.dns_outlined,
    'omarchy_plugin' => Icons.dashboard_customize_outlined,
    _ => Icons.extension_outlined,
  };

  static String agentName(String agent) => switch (agent) {
    'claude' => 'Claude',
    'codex' => 'Codex',
    'gemini' => 'Gemini',
    'shared' => tr('Shared'),
    _ => agent,
  };

  /// "On", "Off", "In use", "Not in use" for a state; '' when the kind has none.
  static String stateName(String? state) => switch (state) {
    'on' => tr('On'),
    'off' => tr('Off'),
    'in_use' => tr('In use'),
    'not_used' => tr('Not in use'),
    _ => '',
  };

  List<PluginItem> get items => [for (final i in (data?['items'] as List?) ?? const []) (i as Map).cast<String, dynamic>()];

  bool _matches(PluginItem i, String q) {
    final words = q.toLowerCase().split(RegExp(r'\s+')).where((w) => w.isNotEmpty);
    final text = [i['name'], i['id'], i['description'], kindTitle('${i['kind']}'), ...?(i['agents'] as List?)].join(' ').toLowerCase();
    return words.every(text.contains);
  }

  /// A built-in plugin of the desktop (KDE's, COSMIC's): hidden unless [builtIn].
  bool _builtIn(PluginItem i) => i['source'] == 'system' && i['section'] == 'desktop';

  List<(String, List<PluginItem>)> sections(List<PluginItem> shown) => [
    for (final k in kinds) (k, [for (final i in shown) if (i['kind'] == k) i]),
  ];

  Future<void> _openFolder(PluginItem i) async {
    try {
      await core('plugins.open_folder', {'key': i['key']});
    } on ServiceError catch (e) {
      tellOn(this, failure(e));
    }
  }

  Future<void> showDetails(PluginItem i) => showDialog<void>(
    context: context,
    builder: (context) {
      final scheme = Theme.of(context).colorScheme;
      Widget line(String label, String value) => value.trim().isEmpty
          ? const SizedBox.shrink()
          : Padding(
              padding: const EdgeInsets.symmetric(vertical: 3),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  SizedBox(width: 110, child: Text(label, style: TextStyle(color: scheme.onSurfaceVariant))),
                  Expanded(child: SelectableText(value)),
                ],
              ),
            );
      final agents = [for (final a in (i['agents'] as List?) ?? const []) agentName('$a')];
      return AlertDialog(
        key: const ValueKey('plugin-details'),
        title: Row(children: [Icon(kindIcon('${i['kind']}')), const SizedBox(width: 10), Expanded(child: Text('${i['name']}'))]),
        content: SizedBox(
          width: 480,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                line(tr('Kind'), kindTitle('${i['kind']}')),
                line(tr('Id'), '${i['id']}'),
                line(tr('Version'), '${i['version'] ?? ''}'),
                line(tr('State'), stateName(i['state'] as String?)),
                line(tr('From'), i['source'] == 'system' ? tr('Built in') : tr('Installed by you')),
                line(tr('Used by'), agents.join(', ')),
                line(tr('Description'), '${i['description'] ?? ''}'),
                line(tr('Folder'), '${i['path'] ?? ''}'),
              ],
            ),
          ),
        ),
        actions: [
          if ('${i['path'] ?? ''}'.isNotEmpty)
            TextButton(
              onPressed: () {
                Navigator.of(context).pop();
                unawaited(_openFolder(i));
              },
              child: Text(tr('Open folder')),
            ),
          FilledButton(onPressed: () => Navigator.of(context).pop(), child: Text(tr('Close'))),
        ],
      );
    },
  );

  static List<String> actionsOf(PluginItem i) => [for (final a in (i['actions'] as List?) ?? const []) '$a'];

  static String actionName(String action, PluginItem i) => switch (action) {
    'enable' => i['kind'] == 'omarchy_plugin' ? tr('Put in the bar') : tr('Switch on'),
    'disable' => i['kind'] == 'omarchy_plugin' ? tr('Take out of the bar') : tr('Switch off'),
    'update' => tr('Update'),
    'remove' => i['kind'] == 'mcp' ? tr('Remove from Claude…') : tr('Uninstall…'),
    'bar' => tr('Arrange on the Bar page'),
    _ => action,
  };

  static IconData actionIcon(String action) => switch (action) {
    'enable' => Icons.toggle_on_outlined,
    'disable' => Icons.toggle_off_outlined,
    'update' => Icons.arrow_circle_up,
    'remove' => Icons.delete_outline,
    'bar' => Icons.view_week_outlined,
    _ => Icons.play_arrow_outlined,
  };

  /// What removing [i] does, for the question before it.
  static String removeNote(PluginItem i) => switch (i['kind']) {
    'kde_widget' => i['state'] == 'in_use'
        ? tr('It is on a panel or the desktop now; Plasma shows a note in its place until you take it off.')
        : tr('Its files are deleted.'),
    'kwin_script' || 'kwin_effect' => tr('KWin stops using it and its files are deleted.'),
    'claude_plugin' => tr('Claude Code uninstalls it; you can install it again from its marketplace.'),
    'mcp' => tr("Claude Code forgets this server; the program itself and other agents' settings stay."),
    'omarchy_plugin' => tr('Omarchy takes it out of the bar and deletes its folder.'),
    _ => '',
  };

  Future<void> run(PluginItem i, String action) async {
    if (busy != null || checking) return;
    if (action == 'update' && i['kind'] == 'omarchy_plugin') {
      final ok = await showDialog<bool>(context: context, builder: (ctx) => AlertDialog(
        title: Text(trf('Update {0}?', [i['name']])),
        content: Text(tr('Omarchy will install the latest code from the plugin repository and reload the shell if needed.')),
        actions: [TextButton(onPressed: () => Navigator.pop(ctx), child: Text(tr('Cancel'))),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: Text(tr('Update')))],
      ));
      if (!mounted || ok != true) return;
    }
    if (action == 'bar') {
      widget.onOpenBar?.call();
      return;
    }
    if (action == 'remove') {
      final ok = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          key: const ValueKey('plugin-remove-dialog'),
          title: Text(trf('Uninstall "{0}"?', [i['name']])),
          content: Text(removeNote(i)),
          actions: [
            TextButton(onPressed: () => Navigator.of(context).pop(false), child: Text(tr('Cancel'))),
            FilledButton(
              key: const ValueKey('plugin-remove-confirm'),
              style: FilledButton.styleFrom(backgroundColor: Theme.of(context).colorScheme.error, foregroundColor: Theme.of(context).colorScheme.onError),
              onPressed: () => Navigator.of(context).pop(true),
              child: Text(tr('Uninstall')),
            ),
          ],
        ),
      );
      if (ok != true || !mounted) return;
    }
    setState(() => busy = '${i['key']}');
    try {
      await core('plugins.act', {'key': i['key'], 'action': action});
      if (!mounted) return;
      if (action == 'update' || action == 'remove') updates.remove(i['key']);
      tellOn(this, switch (action) {
        'remove' => trf('"{0}" is uninstalled', [i['name']]),
        'update' => trf('"{0}" is up to date', [i['name']]),
        _ when i['kind'] == 'maprisma_addon' => tr('Saved. Maprisma uses it from its next start.'),
        'enable' => trf('"{0}" is on', [i['name']]),
        _ => trf('"{0}" is off', [i['name']]),
      });
    } on ServiceError catch (e) {
      tellOn(this, failure(e));
    } finally {
      if (mounted) setState(() => busy = null);
    }
    await load();
  }

  Future<void> menu(PluginItem i, Offset at) async {
    final hasPath = '${i['path'] ?? ''}'.isNotEmpty;
    final actions = actionsOf(i);
    final choice = await showMenu<String>(
      context: context,
      position: RelativeRect.fromLTRB(at.dx, at.dy, at.dx, at.dy),
      items: [
        for (final a in actions)
          PopupMenuItem(
            key: ValueKey('plugin-menu-$a'),
            value: 'act:$a',
            enabled: busy == null,
            child: _menuLine(actionIcon(a), actionName(a, i)),
          ),
        if (actions.isNotEmpty) const PopupMenuDivider(),
        PopupMenuItem(value: 'details', child: _menuLine(Icons.info_outline, tr('Details…'))),
        if (hasPath) PopupMenuItem(value: 'folder', child: _menuLine(Icons.folder_open_outlined, tr('Open folder'))),
        PopupMenuItem(value: 'copy', child: _menuLine(Icons.copy, tr('Copy the name'))),
      ],
    );
    if (!mounted) return;
    if (choice != null && choice.startsWith('act:')) return run(i, choice.substring(4));
    switch (choice) {
      case 'details':
        await showDetails(i);
      case 'folder':
        await _openFolder(i);
      case 'copy':
        await Clipboard.setData(ClipboardData(text: '${i['id']}'));
        if (mounted) tellOn(this, tr('Copied'));
    }
  }

  Widget _menuLine(IconData icon, String text) => Row(children: [Icon(icon, size: 18), const SizedBox(width: 12), Text(text)]);

  Widget _chip(String text, {Key? key}) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      key: key,
      margin: const EdgeInsets.only(left: 8),
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 1),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(cornerSizes(context).control),
        border: Border.all(color: scheme.outlineVariant),
      ),
      child: Text(text, style: Theme.of(context).textTheme.labelSmall?.copyWith(color: scheme.onSurfaceVariant)),
    );
  }

  Widget _state(String? state) {
    final text = stateName(state);
    if (text.isEmpty) return const SizedBox.shrink();
    final on = state == 'on' || state == 'in_use';
    final color = on ? markColors(context).running : Theme.of(context).colorScheme.outline;
    return Padding(
      padding: const EdgeInsets.only(left: 8),
      child: Tooltip(
        message: text,
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(on ? Icons.circle : Icons.circle_outlined, size: 9, color: color),
            const SizedBox(width: 4),
            Text(text, style: Theme.of(context).textTheme.labelSmall?.copyWith(color: color)),
          ],
        ),
      ),
    );
  }

  Widget _sectionLine(String kind, List<PluginItem> items) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      key: ValueKey('plugins-section-$kind'),
      padding: const EdgeInsets.fromLTRB(12, 14, 12, 4),
      child: Row(
        children: [
          Icon(kindIcon(kind), size: 18, color: scheme.primary),
          const SizedBox(width: 8),
          Flexible(child: Text(kindTitle(kind), style: const TextStyle(fontWeight: FontWeight.w700), overflow: TextOverflow.ellipsis)),
          const SizedBox(width: 6),
          Text('${items.length}', style: Theme.of(context).textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant)),
        ],
      ),
    );
  }

  Widget _row(PluginItem i) {
    final scheme = Theme.of(context).colorScheme;
    final version = '${i['version'] ?? ''}'.trim();
    final desc = '${i['description'] ?? ''}'.trim();
    final agents = [for (final a in (i['agents'] as List?) ?? const []) '$a'];
    return GestureDetector(
      onSecondaryTapDown: (d) => menu(i, d.globalPosition),
      child: Builder(
        builder: (rowContext) => Focus(
          canRequestFocus: false,
          skipTraversal: true,
          onKeyEvent: (_, event) {
            final k = event.logicalKey;
            if (event is KeyDownEvent &&
                (k == LogicalKeyboardKey.contextMenu || (k == LogicalKeyboardKey.f10 && HardwareKeyboard.instance.isShiftPressed))) {
              final box = rowContext.findRenderObject()! as RenderBox;
              unawaited(menu(i, box.localToGlobal(box.size.centerRight(Offset.zero) - const Offset(40, 0))));
              return KeyEventResult.handled;
            }
            return KeyEventResult.ignored;
          },
          child: ListTile(
            key: ValueKey('plugin-${i['key']}'),
            leading: Icon(kindIcon('${i['kind']}'), color: scheme.onSurfaceVariant),
            title: Row(
              children: [
                Flexible(child: Text('${i['name']}', overflow: TextOverflow.ellipsis)),
                if (version.isNotEmpty) ...[
                  const SizedBox(width: 8),
                  Text(version, style: Theme.of(context).textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant)),
                ],
                _state(i['state'] as String?),
                if (busy == i['key'])
                  const Padding(padding: EdgeInsets.only(left: 8), child: SizedBox(width: 14, height: 14, child: CircularProgressIndicator(strokeWidth: 2))),
              ],
            ),
            subtitle: Row(
              children: [
                Flexible(child: Text(desc.isEmpty ? '${i['id']}' : desc, maxLines: 1, overflow: TextOverflow.ellipsis)),
                if (i['source'] == 'system') _chip(tr('Built in')),
                for (final a in agents) _chip(agentName(a)),
              ],
            ),
            trailing: Row(mainAxisSize: MainAxisSize.min, children: [
              if (updates.contains(i['key']) && actionsOf(i).contains('update'))
                IconButton.filledTonal(tooltip: tr('Update available'), icon: const Icon(Icons.system_update_alt, size: 18),
                  onPressed: busy != null || checking ? null : () => run(i, 'update')),
              Builder(
              builder: (context) => IconButton(
                tooltip: tr('Plugin actions'),
                icon: const Icon(Icons.more_vert, size: 18),
                onPressed: () {
                  final box = context.findRenderObject()! as RenderBox;
                  unawaited(menu(i, box.localToGlobal(box.size.bottomLeft(Offset.zero))));
                },
              ),
            )]),
            onTap: () => showDetails(i),
          ),
        ),
      ),
    );
  }

  KeyEventResult _keys(FocusNode _, KeyEvent event) {
    if (event is KeyDownEvent && event.logicalKey == LogicalKeyboardKey.escape && query.isNotEmpty) {
      filter.clear();
      setState(() => query = '');
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final all = items;
    final hidden = builtIn ? 0 : all.where(_builtIn).length;
    final shown = [
      for (final i in all)
        if ((builtIn || !_builtIn(i)) && _matches(i, query)) i,
    ];
    final secs = sections(shown);
    return Scaffold(
      body: Focus(
        onKeyEvent: _keys,
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
              child: Row(
                children: [
                  Expanded(
                    child: Text(tr('Plugins'), key: const ValueKey('plugins-title'), maxLines: 1, overflow: TextOverflow.ellipsis, style: pageTitleStyle(context)),
                  ),
                  IconButton(
                    key: const ValueKey('plugins-built-in'),
                    tooltip: builtIn ? tr('Hide built-in plugins') : trf('Show built-in plugins ({0})', [all.where(_builtIn).length]),
                    isSelected: builtIn,
                    onPressed: () => setState(() => builtIn = !builtIn),
                    icon: const Icon(Icons.inventory_2_outlined),
                    selectedIcon: const Icon(Icons.inventory_2),
                  ),
                  if (all.any((i) => i['kind'] == 'omarchy_plugin' && i['source'] == 'user'))
                    IconButton(tooltip: tr('Check Omarchy plugins for updates'),
                      onPressed: checking || busy != null ? null : checkUpdates,
                      icon: checking ? const SizedBox.square(dimension: 16, child: CircularProgressIndicator(strokeWidth: 2)) : const Icon(Icons.system_update_alt)),
                  ...reloadActions(),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 4),
              child: TextField(
                key: const ValueKey('plugins-filter'),
                controller: filter,
                focusNode: filterFocus,
                decoration: InputDecoration(hintText: tr('Type to filter'), prefixIcon: const Icon(Icons.search, size: 20)),
                onChanged: (v) => setState(() => query = v),
                onSubmitted: (_) {
                  final first = secs.expand((s) => s.$2).firstOrNull;
                  if (first != null) unawaited(showDetails(first));
                },
              ),
            ),
            Expanded(
              child: data == null
                  ? ListView(children: loadingOrError(context))
                  : ListView(
                      key: const ValueKey('plugins-list'),
                      padding: const EdgeInsets.symmetric(horizontal: 8),
                      children: [
                        for (final (kind, list) in secs)
                          if (list.isNotEmpty) ...[_sectionLine(kind, list), for (final i in list) _row(i)],
                        if (shown.isEmpty)
                          Padding(
                            padding: const EdgeInsets.all(24),
                            child: Center(
                              child: Text(
                                query.trim().isEmpty ? tr('No plugins found') : trf('No plugin matches "{0}"', [query]),
                                style: TextStyle(color: scheme.onSurfaceVariant),
                              ),
                            ),
                          ),
                        if (hidden > 0 && query.trim().isEmpty)
                          Padding(
                            padding: const EdgeInsets.fromLTRB(12, 12, 12, 16),
                            child: TextButton.icon(
                              key: const ValueKey('plugins-show-built-in'),
                              onPressed: () => setState(() => builtIn = true),
                              icon: const Icon(Icons.inventory_2_outlined, size: 18),
                              label: Text(trf('Show built-in plugins ({0})', [hidden])),
                            ),
                          ),
                      ],
                    ),
            ),
          ],
        ),
      ),
    );
  }
}
