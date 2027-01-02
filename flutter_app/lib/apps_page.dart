import 'package:maprisma_manager_core/maprisma_manager_core.dart' show canonicalAppId, displayNameForApp, selfApp, tr, trf;
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'ai_dialog.dart';
import 'app_facts.dart';
import 'app_icon.dart';
import 'backend.dart' show ServiceError;
import 'bar_editor.dart';
import 'core_call.dart';
import 'details_dialog.dart';
import 'icon_picker.dart';
import 'job_sheet.dart';
import 'jobs_model.dart';
import 'remove_dialog.dart';
import 'package:maprisma_ui/settings.dart' show pageTitleStyle;
import 'shortcuts_page.dart'
    show
        AppShortcutChip,
        openAddShortcutForApp,
        openEditShortcutItem,
        resetOrRemoveShortcut,
        shortcutsForApp;
import 'theme.dart';
import 'window.dart';

enum _AppsTab { all, categories, updates, newInstall, installed }

/// The Maprisma apps in one filterable list, as Maprisma Launcher's Plugins page lists Omarchy's
/// plugins: sections by bar state, a ⋮ menu per app (also on right-click), update marks with the
/// number of new commits, and the log sheet of the jobs at the bottom.
class AppsPage extends StatefulWidget {
  const AppsPage({super.key, required this.core, required this.jobs, this.onRestart, this.checkOnStart = true, this.onOpenBar, this.onDesktop, this.onBack});

  /// The bar button and Ctrl+B open the sidebar's Bar page (null: the bar editor as a page of its own).
  final VoidCallback? onOpenBar;

  /// Esc with nothing to clear goes back to the top Apps page when embedded in the sidebar.
  final VoidCallback? onBack;

  /// The desktop apps.list names (the sidebar has no Bar page on 'other').
  final ValueChanged<String>? onDesktop;
  final CoreCall core;
  final JobsModel jobs;

  /// The Manager's own update is staged: quit so the helper can swap it in.
  final VoidCallback? onRestart;

  /// git fetch + GitHub refresh (at most every 30 minutes) when the page opens.
  final bool checkOnStart;
  @override
  State<AppsPage> createState() => AppsPageState();
}

class AppsPageState extends State<AppsPage> {
  List<App> apps = [];

  /// New Maprisma apps the catalog doesn't know (apps.list's `discovered`): shown, cloneable.
  List<Map<String, dynamic>> discovered = [];
  String desktop = 'cosmic';
  bool loading = true;
  bool checking = false;
  String? error;
  String query = '';

/// The legend's choice: only apps with this mark (legendMarks); null: all. Esc or a second
  /// click clears it, as in Maprisma Launcher.
  String? markFilter;
  _AppsTab _tab = _AppsTab.all;
  bool sheet = false;
  final filter = TextEditingController();
  final filterFocus = FocusNode();

  /// ai.helpers: Settings › Let AI do the updates, its helper and the toolbar's AI button.
  Map<String, dynamic> ai = const {};
  List<Map> get aiReady => [for (final h in (ai['helpers'] as List?) ?? const []) if ((h as Map)['signed_in'] == true) h];
  bool get aiOn => ai['enabled'] == true && aiReady.isNotEmpty;

  /// icons.get per app (whether its bar icon was changed): fetched in the background.
  final Map<String, Map<String, dynamic>> icons = {};

  /// compat.status / compat.check result: desktop/system upgrade compatibility hints per installed app.
  Map<String, dynamic> compat = const {};

  /// Shortcuts loaded in the background so app rows and menus show & manage shortcuts.
  List<Map<String, dynamic>> _shortcuts = const [];
  Map<String, String> _keycodeMap = const {};

  @override
  void initState() {
    super.initState();
    widget.jobs.onFinished = _jobEnded;
    widget.jobs.addListener(_jobsChanged);
    unawaited(_load().then((_) {
      if (widget.checkOnStart) unawaited(checkUpdates());
    }));
  }

  @override
  void dispose() {
    widget.jobs.removeListener(_jobsChanged);
    filter.dispose();
    filterFocus.dispose();
    super.dispose();
  }

  void _jobsChanged() {
    if (mounted) setState(() {});
  }

  Future<void> _load({bool refreshCompat = true}) async {
    try {
      final r = await widget.core('apps.list');
      if (!mounted) return;
      setState(() {
        apps = [for (final x in r['apps'] as List) Map<String, dynamic>.from(x as Map)];
        discovered = [
          for (final x in ((r['discovered'] as Map?)?['apps'] as List?) ?? const [])
            if (x is Map) Map<String, dynamic>.from(x),
        ];
        desktop = '${r['desktop'] ?? 'other'}';
        loading = false;
        error = null;
      });
      widget.onDesktop?.call(desktop);
      unawaited(_loadIcons());
      unawaited(_loadAi());
      unawaited(_loadShortcuts());
      if (refreshCompat) unawaited(_loadCompat());
    } on ServiceError catch (e) {
      if (mounted) {
        setState(() {
          loading = false;
          error = trf('The list could not be read ({0}{1})', [e.code, e.reason == null ? '' : ': ${e.reason}']);
        });
      }
    }
  }

  Future<void> reload() => _load();

  Future<void> reloadShortcuts() => _loadShortcuts();

  Future<void> _loadAi() async {
    try {
      final r = await widget.core('ai.helpers');
      if (mounted) setState(() => ai = r);
    } on ServiceError {
      if (mounted) setState(() => ai = const {});
    }
  }

  Future<void> _loadShortcuts() async {
    try {
      final r = await widget.core('shortcuts.get');
      if (!mounted) return;
      setState(() {
        _shortcuts = [
          for (final x in (r['items'] as List?) ?? const [])
            if (x is Map) Map<String, dynamic>.from(x),
        ];
        _keycodeMap = {
          for (final e in ((r['keycodeMap'] as Map?) ?? const {}).entries) '${e.key}': '${e.value}',
        };
      });
    } on Object {
      // Optional in minimal test doubles.
    }
  }

  Future<void> _loadCompat({bool force = false}) async {
    try {
      final r = force
          ? await widget.core('compat.check', {'force': true})
          : await widget.core('compat.status');
      if (mounted) setState(() => compat = r);
    } on Object {
      // Older cores or minimal test doubles may omit compat.*.
    }
  }

  Future<void> _dismissCompatBanner() async {
    try {
      final r = await widget.core('compat.dismiss', {'banner': true});
      if (mounted) setState(() => compat = r);
    } on Object {
      if (mounted) setState(() => compat = {...compat, 'bannerDismissed': true});
    }
  }

  Future<void> openAi() async {
    await showDialog<void>(context: context, barrierDismissible: false, builder: (_) => AiDialog(core: widget.core));
    await _load();
  }

  Future<void> _loadIcons() async {
    for (final a in [...apps]) {
      if (!installed(a) || !hasBar(a)) continue;
      try {
        final r = await widget.core('icons.get', {'app': a['id'], 'limit': 1});
        icons[a['id'] as String] = r;
      } on ServiceError {
        icons.remove(a['id']);
      }
    }
    if (mounted) setState(() {});
  }

  /// "Check for updates": git fetch and the GitHub facts (forced from the button).
  bool _incomplete = false;
  Future<void> checkUpdates({bool force = false}) async {
    if (checking) return;
    setState(() => checking = true);
    try {
      _incomplete = false;
      final installedRepos = {
        for (final app in apps.where(installed))
          for (final input in ((app['sources'] as Map?)?['inputs'] as List? ?? const []).whereType<Map>())
            if (input['github'] is Map) input['github']['repo'],
      };
      Future<void> check(String route) async {
        try {
          final result = await widget.core(route, {'force': force});
          for (final row in [result['org'], result['user'], ...?result['repos'] as List?].whereType<Map>()) {
            if (row['status'] == 404 && row['repo'] != null && !installedRepos.contains(row['repo'])) continue;
            if (row['error'] != null || (route == 'github.refresh' && row['skipped'] != null && row['skipped'] != 'recent')) {
              _incomplete = true;
            }
          }
        } on Object {
          _incomplete = true;
        }
      }
      await Future.wait([
        check('git.fetch'), check('github.refresh'),
        if (force) _loadCompat(force: true),
      ]);
      await _load(refreshCompat: !force);
      if (force && mounted) {
        final n = apps.where((a) => updateReasons(a).isNotEmpty).length;
        if (error != null) _incomplete = true;
        tell([
          if (n > 0) n == 1 ? tr('1 app has an update') : trf('{0} apps have updates', [n]),
          if (n == 0 && !_incomplete) tr('Everything is up to date'),
          if (_incomplete) tr('Some update sources could not be checked'),
        ].join(' · '));
      }
    } finally {
      if (mounted) setState(() => checking = false);
    }
  }

  void tell(String text) => ScaffoldMessenger.of(context)
    ..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(content: Text(text)));

  void _jobEnded(JobView j) {
    unawaited(_load());
    if (!mounted) return;
    final r = j.result;
    if (canonicalAppId(j.app) == selfApp && r['restart'] == true) {
      // Jobs this window already started finish first (the core starts no new one meanwhile).
      if (widget.jobs.busy) {
        tell(tr('Maprisma Settings restarts with the new build when the other jobs have finished'));
        void waitThem() {
          if (widget.jobs.busy) return;
          widget.jobs.removeListener(waitThem);
          Timer(const Duration(milliseconds: 1500), () => widget.onRestart?.call());
        }

        widget.jobs.addListener(waitThem);
        return;
      }
      tell(tr('Maprisma Settings restarts with the new build…'));
      Timer(const Duration(milliseconds: 1500), () => widget.onRestart?.call());
      return;
    }
    if (r['reopened'] == false) {
      tell(trf('{0} updated but could not be reopened', [j.name]));
      return;
    }
    tell(switch (j.state) {
      'succeeded' => r['up_to_date'] == true ? trf('{0} is up to date', [j.name]) : trf('{0}: done', [j.name]),
      'cancelled' => trf('{0}: cancelled, nothing was changed', [j.name]),
      _ => '${j.name}: ${r['message'] ?? r['code'] ?? j.state}',
    });
  }

  Future<void> _do(String route, Map<String, dynamic> params, {String? done}) async {
    try {
      await widget.core(route, params);
      if (done != null) tell(done);
    } on ServiceError catch (e) {
      tell(trf('That did not work ({0}){1}', [e.code, e.reason == null || e.reason!.isEmpty ? '' : ': ${e.reason}']));
    }
    await _load();
  }

  bool _running(App a) => a['id'] != selfApp && (a['running'] as num? ?? 0) > 0;

  Future<void> startJob(App a, String kind, {Map<String, dynamic> options = const {}, bool batch = false}) async {
    if (kind == 'update' || kind == 'release') {
      final running = _running(a);
      if (running && !batch) {
        final go = await showDialog<bool>(context: context, builder: (ctx) => AlertDialog(
          title: Text(trf('Stop and update {0}?', [a['name']])),
          content: Text(tr('Save your work first. Running processes may be forced to stop. Open windows will be reopened after a successful update.')),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text(tr('Cancel'))),
            FilledButton(onPressed: () => Navigator.pop(ctx, true), child: Text(tr('Stop and update'))),
          ],
        ));
        if (go != true || !mounted) return;
      }
      options = {...options, 'confirm_running': running};
    }
    try {
      await widget.jobs.start(
        app: a['id'] as String,
        name: '${a['name']}',
        kind: kind,
        options: options,
        password: needsPassword(a),
      );
      if (mounted) setState(() => sheet = true);
    } on ServiceError catch (e) {
      tell('${a['name']}: ${e.reason ?? e.code}');
    }
  }

  /// "Update all": asks once with the list (and what is left out), then queues one job per app;
  /// the core runs them one after another. `scope`: one category line's apps (null: all, Ctrl+U).
  Future<void> updateAll([List<App>? scope]) async {
    final plan = updateAllPlan(scope ?? apps);
    if (plan.steps.isEmpty) {
      if (plan.skipped.isEmpty) {
        tell(_incomplete ? tr('Some update sources could not be checked') : tr('Everything is up to date'));
        return;
      }
      final scheme = Theme.of(context).colorScheme;
      await showDialog<void>(
        context: context,
        builder: (context) => AlertDialog(
          title: Text(tr('Nothing can be updated by "Update all"')),
          content: SizedBox(
            width: 420,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(tr('Left out:'), style: const TextStyle(fontWeight: FontWeight.w700)),
                  for (final (a, why) in plan.skipped)
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 2),
                      child: Text('• ${a['name']}: $why', style: TextStyle(color: scheme.onSurfaceVariant)),
                    ),
                ],
              ),
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(context), child: Text(tr('Close'))),
          ],
        ),
      );
      return;
    }
    final password = plan.steps.any((s) => needsPassword(s.app));
    final scheme = Theme.of(context).colorScheme;
    final go = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(plan.steps.length == 1 ? tr('Update 1 app?') : trf('Update {0} apps?', [plan.steps.length])),
        content: SizedBox(
          width: 420,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                for (final st in plan.steps)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 2),
                    child: Text('• ${st.app['name']}${st.kind == 'release' ? '  (${trf('release {0}', ['${st.options['tag']}'])})' : ''}'),
                  ),
                if (plan.steps.any((s) => _running(s.app)))
                  Text(trf('Save your work. These apps may be forced to stop and their windows will reopen after updating: {0}',
                    [plan.steps.where((s) => _running(s.app)).map((s) => s.app['name']).join(', ')])),
                if (password) ...[
                  const SizedBox(height: 10),
                  Text(tr('Maprisma asks for your password first.'), style: TextStyle(color: scheme.onSurfaceVariant)),
                ],
                if (plan.skipped.isNotEmpty) ...[
                  const SizedBox(height: 12),
                  Text(tr('Left out:'), style: const TextStyle(fontWeight: FontWeight.w700)),
                  for (final (a, why) in plan.skipped)
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 2),
                      child: Text('• ${a['name']}: $why', style: TextStyle(color: scheme.onSurfaceVariant)),
                    ),
                ],
              ],
            ),
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: Text(tr('Cancel'))),
          FilledButton(key: const ValueKey('update-all-go'), onPressed: () => Navigator.pop(context, true), child: Text(tr('Update all'))),
        ],
      ),
    );
    if (go != true || !mounted) return;
    for (final st in plan.steps) {
      await startJob(st.app, st.kind, options: st.options, batch: true);
      if (!mounted) return;
    }
  }

  /// Move left/right inside its area (the bar's real order, read from bar.get).
  Future<void> _nudge(App a, int by) async {
    try {
      final bar = await widget.core('bar.get');
      final areas = bar['areas'] as Map? ?? const {};
      final id = (a['bar'] as Map)['id'];
      for (final area in ['left', 'center', 'right']) {
        final list = (areas[area] as List?) ?? [];
        final i = list.indexWhere((e) => (e as Map)['app'] == a['id'] || e['id'] == id);
        if (i < 0) continue;
        final to = i + by;
        if (to < 0 || to >= list.length) {
          tell(trf('It is already at the {0} of the {1} area', [by < 0 ? tr('start') : tr('end'), zoneName(area)]));
          return;
        }
        await _do('bar.move', {'app': a['id'], 'area': area, 'index': to, 'revision': bar['revision']});
        return;
      }
      tell(tr('It is not in the bar'));
    } on ServiceError catch (e) {
      tell(trf('That did not work ({0})', [e.code]));
    }
  }

  Future<void> _openGithub(App a) async {
    final url = githubUrl(a);
    if (url == null) return;
    await _do('links.open', {'url': url});
  }

  Future<void> openBarEditor() async {
    if (widget.onOpenBar != null) return widget.onOpenBar!();
    await Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => BarEditorPage(core: widget.core, apps: apps)));
    await _load();
  }

  Future<void> openDetails(App a) async {
    await showDialog<void>(context: context, builder: (_) => DetailsDialog(core: widget.core, app: a, desktop: desktop));
  }

  Future<void> _changeIcon(App a) async {
    final changed = await showDialog<bool>(context: context, builder: (_) => IconPicker(core: widget.core, app: a));
    if (changed == true) {
      icons.remove(a['id']);
      await _load();
    }
  }

  Future<void> _uninstall(App a) async {
    final go = await showDialog<Map<String, dynamic>>(context: context, builder: (_) => RemoveDialog(core: widget.core, app: a));
    if (go != null) await startJob(a, 'remove', options: go);
  }

  List<PopupMenuEntry<String>> menuItems(App a) {
    final inst = installed(a);
    final here = supportedHere(a);
    final support = a['support'] as Map? ?? const {};
    final busy = widget.jobs.jobs.any((j) => j.app == a['id'] && !j.finished);
    final canInstall = here && support['install'] != false && !busy;
    final rel = latestRelease(a);
    final newer = newerRelease(a);
    final bar = a['bar'] as Map? ?? {};
    final barHere = desktop != 'other' && hasBar(a) && inst;
    final icon = icons[a['id']];
    final folder = mainFolder(a);
    final appShortcuts = inst ? shortcutsForApp(_shortcuts, a, isMaprisma: true) : const <Map<String, dynamic>>[];
    PopupMenuItem<String> item(String value, String text, {bool enabled = true, IconData? icon}) =>
        PopupMenuItem(value: value, enabled: enabled, child: Text(text));
    return [
      item('open', tr('Open'), enabled: inst && a['open'] == true),
      if (inst && appShortcuts.isNotEmpty) ...[
        item('shortcut-edit', tr('Edit shortcut…')),
        item(
          'shortcut-reset',
          appShortcuts.first['entry_type'] == 'override' ? tr('Reset shortcut') : tr('Remove shortcut'),
        ),
        item('shortcut', tr('Add another shortcut')),
      ] else if (inst)
        item('shortcut', tr('Add shortcut')),
      item('details', tr('Details…')),
      PopupMenuDivider(),
      if (!inst) ...[
        item('install', tr('Install'), enabled: canInstall),
        if (releaseInstallable(a)) item('release', trf('Install release {0}', [rel!['tag']]), enabled: canInstall),
      ] else ...[
        if (canUpdate(a)) item('update', tr('Update'), enabled: canInstall),
        if (newer != null) item('release', trf('Update to release {0}', [newer['tag']]), enabled: canInstall),
        if (needsRepair(a) || a['state'] == 'partial')
          item('reinstall', tr('Repair'), enabled: canInstall)
        else
          item('reinstall', tr('Reinstall'), enabled: canInstall),
      ],
      if (barHere) ...[
        PopupMenuDivider(),
        if (bar['state'] == 'in') ...[
          item('out', tr('Take out of the bar')),
          item('left1', tr('Move left')),
          item('right1', tr('Move right')),
          for (final area in ['left', 'center', 'right'])
            if (bar['zone'] != area) item('in:$area', trf('Move to the {0} area', [zoneName(area)])),
        ] else
          for (final area in ['left', 'center', 'right']) item('in:$area', trf('Put into the bar: {0}', [zoneName(area)])),
        item('icon', tr('Change icon…')),
        item('reseticon', tr('Reset icon'), enabled: icon == null || icon['current'] != 'original'),
      ],
      const PopupMenuDivider(),
      item('github', tr('Open on GitHub'), enabled: githubUrl(a) != null),
      item('copyurl', tr('Copy GitHub URL'), enabled: githubUrl(a) != null),
      item('copyfolder', tr('Copy folder path'), enabled: folder?['path'] != null),
      if (inst) ...[
        const PopupMenuDivider(),
        item('remove', tr('Uninstall…'), enabled: !busy),
      ],
    ];
  }

  Future<void> menu(App a, Offset at) async {
    final choice = await showMenu<String>(
      context: context,
      position: RelativeRect.fromLTRB(at.dx, at.dy, at.dx, at.dy),
      items: menuItems(a),
    );
    if (choice != null) await act(a, choice);
  }

  Future<void> act(App a, String choice) async {
    switch (choice) {
      case 'open':
        await _do('apps.open', {'id': a['id']});
      case 'shortcut':
        if (await openAddShortcutForApp(context, widget.core, app: a)) unawaited(_loadShortcuts());
      case 'shortcut-edit':
        final list = shortcutsForApp(_shortcuts, a, isMaprisma: true);
        if (list.isNotEmpty && await openEditShortcutItem(context, widget.core, item: list.first)) {
          unawaited(_loadShortcuts());
        }
      case 'shortcut-reset':
        final list = shortcutsForApp(_shortcuts, a, isMaprisma: true);
        if (list.isNotEmpty &&
            await resetOrRemoveShortcut(context, widget.core, item: list.first, keycodeMap: _keycodeMap)) {
          unawaited(_loadShortcuts());
        }
      case 'details':
        await openDetails(a);
      case 'install' || 'update' || 'reinstall':
        await startJob(a, choice);
      case 'release':
        final tag = (newerRelease(a) ?? latestRelease(a))?['tag'];
        await startJob(a, 'release', options: {'tag': ?tag});
      case 'out':
        await _do('bar.remove', {'app': a['id']}, done: trf('{0} is out of the bar', [a['name']]));
      case 'left1':
        await _nudge(a, -1);
      case 'right1':
        await _nudge(a, 1);
      case final String c when c.startsWith('in:'):
        await _do('bar.place', {'app': a['id'], 'area': c.substring(3)}, done: trf('{0}: bar, {1}', [a['name'], zoneName(c.substring(3))]));
      case 'icon':
        await _changeIcon(a);
      case 'reseticon':
        await _do('icons.reset', {'app': a['id']}, done: trf('{0}: the original icon is back', [a['name']]));
        icons.remove(a['id']);
        unawaited(_loadIcons());
      case 'github':
        await _openGithub(a);
      case 'copyurl':
        await Clipboard.setData(ClipboardData(text: githubUrl(a)!));
        tell(tr('Copied'));
      case 'copyfolder':
        await Clipboard.setData(ClipboardData(text: '${mainFolder(a)!['path']}'));
        tell(tr('Copied'));
      case 'remove':
        await _uninstall(a);
    }
  }

  /// A new app's ⋮ menu: add to catalog, clone (GitHub only), its GitHub page, its folder.
  Future<void> _newMenu(Map<String, dynamic> n, Offset at) async {
    final gh = n['github'] as Map?;
    final folder = n['folder'] as String?;
    final canAddToCatalog = folder != null || (gh != null && gh['ready'] == true);
    PopupMenuItem<String> item(String value, String text, {bool enabled = true}) =>
        PopupMenuItem(value: value, enabled: enabled, child: Text(text));
    final choice = await showMenu<String>(
      context: context,
      position: RelativeRect.fromLTRB(at.dx, at.dy, at.dx, at.dy),
      items: [
        if (canAddToCatalog) item('add_catalog', tr('Add to catalog')),
        if (folder == null && gh != null)
          n['cloneTo'] != null ? item('clone', trf('Clone into {0}', [n['cloneTo']])) : item('clone', trf('Not cloneable: {0}', [n['cloneBlocked']]), enabled: false),
        if (folder != null) item('folder', tr('Open folder')),
        item('github', tr('Open on GitHub'), enabled: gh != null),
        PopupMenuDivider(),
        item('copyurl', tr('Copy GitHub URL'), enabled: gh != null),
        item('copyfolder', tr('Copy folder path'), enabled: folder != null),
      ],
    );
    switch (choice) {
      case 'add_catalog':
        await _addToCatalog(n);
      case 'clone':
        await _clone(n);
      case 'folder':
        await _do('discovered.open_folder', {'name': n['name']});
      case 'github':
        await _do('links.open', {'url': gh!['url']});
      case 'copyurl':
        await Clipboard.setData(ClipboardData(text: '${gh!['url']}'));
        tell(tr('Copied'));
      case 'copyfolder':
        await Clipboard.setData(ClipboardData(text: folder!));
        tell(tr('Copied'));
    }
  }

  Future<void> _addToCatalog(Map<String, dynamic> n) async {
    final label = _newTitle(n);
    try {
      await widget.core('discovered.add_to_catalog', {'name': n['name']});
      tell(trf('{0} added to catalog', [label]));
      await _load();
    } on ServiceError catch (e) {
      tell(trf('{0} could not be added ({1}){2}', [label, e.code, e.reason == null || e.reason!.isEmpty ? '' : ': ${e.reason}']));
    }
  }

  bool cloning = false;

  String _newTitle(Map<String, dynamic> n) {
    final dn = n['displayName'];
    if (dn is String && dn.isNotEmpty) return dn;
    final raw = '${n['name'] ?? ''}';
    final formatted = displayNameForApp(raw);
    return formatted.isEmpty ? raw : formatted;
  }

  Future<void> _clone(Map<String, dynamic> n) async {
    if (cloning) return;
    setState(() => cloning = true);
    final gh = n['github'] as Map;
    final label = _newTitle(n);
    tell(trf('Cloning {0}…', [gh['repo']]));
    try {
      final r = await widget.core('discovered.clone', {'repo': gh['repo']});
      tell(trf('{0} is in {1}', [label, r['folder']]));
    } on ServiceError catch (e) {
      tell(trf('{0} could not be cloned ({1}){2}', [label, e.code, e.reason == null || e.reason!.isEmpty ? '' : ': ${e.reason}']));
    } finally {
      if (mounted) setState(() => cloning = false);
    }
    await _load();
  }

  Future<void> _installNew(Map<String, dynamic> n) async {
    final label = _newTitle(n);
    try {
      final res = await widget.core('discovered.add_to_catalog', {'name': n['name']});
      await _load();
      if (!mounted) return;
      final addedId = res['id'] is String ? res['id'] as String : null;
      final added = apps.where((a) => addedId != null && a['id'] == addedId).firstOrNull ??
          apps.where((a) => '${a['name']}'.toLowerCase() == label.toLowerCase()).firstOrNull;
      if (added != null) {
        await startJob(added, 'install');
      } else {
        tell(trf('{0} added to catalog', [label]));
      }
    } on ServiceError catch (e) {
      tell(trf('{0} could not be installed ({1}){2}', [label, e.code, e.reason == null || e.reason!.isEmpty ? '' : ': ${e.reason}']));
    }
  }

  Widget _newRow(Map<String, dynamic> n) {
    final scheme = Theme.of(context).colorScheme;
    final gh = n['github'] as Map?;
    final folder = n['folder'] as String?;
    final canInstall = folder != null || (gh != null && gh['ready'] == true);
    final rel = gh?['release'] as Map?;
    final releaseTag = rel?['tag'] is String && (rel!['tag'] as String).isNotEmpty ? rel['tag'] as String : null;
    final about = [
      if (gh?['description'] is String && (gh!['description'] as String).isNotEmpty) gh['description'],
      folder ?? trf('on GitHub only: {0}', [gh?['url']]),
    ].join(' · ');
    return GestureDetector(
      onSecondaryTapDown: (d) => _newMenu(n, d.globalPosition),
      child: ListTile(
        key: ValueKey('new-${n['name']}'),
        leading: Icon(folder == null && gh != null ? Icons.cloud_download_outlined : Icons.fiber_new_outlined, color: scheme.onSurfaceVariant),
        title: Row(
          children: [
            Flexible(child: Text(_newTitle(n), overflow: TextOverflow.ellipsis)),
            if (releaseTag != null) ...[
              const SizedBox(width: 8),
              Text(releaseTag, style: Theme.of(context).textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant)),
            ],
            if (gh?['public'] == false) _sourceChip(tr('private')),
          ],
        ),
        subtitle: Row(
          children: [
            Flexible(child: Text(about, maxLines: 1, overflow: TextOverflow.ellipsis)),
            if (folder != null) _sourceChip(tr('Folder')),
            if (gh != null) _sourceChip(tr('GitHub')),
          ],
        ),
        trailing: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (canInstall)
              TextButton(
                key: ValueKey('new-install-${n['name']}'),
                style: TextButton.styleFrom(
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                  minimumSize: const Size(0, 32),
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                ),
                onPressed: cloning ? null : () => _installNew(n),
                child: Text(tr('Install')),
              ),
            if (folder == null && gh != null && n['cloneTo'] != null)
              TextButton(
                style: TextButton.styleFrom(
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                  minimumSize: const Size(0, 32),
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                ),
                onPressed: cloning ? null : () => _clone(n),
                child: Text(tr('Clone')),
              ),
            if (folder == null && gh != null)
              IconButton(
                tooltip: tr('Open on GitHub'),
                icon: const Icon(Icons.open_in_new, size: 18),
                padding: EdgeInsets.zero,
                constraints: const BoxConstraints(minWidth: 32, minHeight: 32),
                onPressed: () => _do('links.open', {'url': gh['url']}),
              ),
            Builder(
              builder: (context) => IconButton(
                tooltip: tr('Actions'),
                icon: Icon(Icons.more_vert, size: 18),
                padding: EdgeInsets.zero,
                constraints: const BoxConstraints(minWidth: 32, minHeight: 32),
                onPressed: () {
                  final box = context.findRenderObject()! as RenderBox;
                  _newMenu(n, box.localToGlobal(box.size.bottomLeft(Offset.zero)));
                },
              ),
            ),
          ],
        ),
        onTap: () => folder != null ? _do('discovered.open_folder', {'name': n['name']}) : (gh != null ? _do('links.open', {'url': gh['url']}) : null),
      ),
    );
  }

  bool _busy(App a) => widget.jobs.jobs.any((j) => j.app == a['id'] && !j.finished);

  /// The legend (Maprisma Launcher's legend_popover): every mark as it looks and what it means;
  /// a click shows only those apps.
  Future<void> _legend(Offset at) async {
    final scheme = Theme.of(context).colorScheme;
    final marks = markColors(context);
    final rows = [
      ('update', Icon(Icons.arrow_circle_up, size: 16, color: marks.update), tr('Update: a real update is available now')),
      ('compat', Icon(Icons.report_problem_outlined, size: 16, color: marks.fresh), tr('Update needed: an unsolved desktop compatibility issue affects this app')),
      ('partial', Icon(Icons.incomplete_circle, size: 16, color: marks.fresh), tr('Partly installed: a part or a prerequisite is missing')),
      ('unknown', Icon(Icons.help_outline, size: 16, color: scheme.onSurfaceVariant), tr('Build unknown: installed before Maprisma Settings (Reinstall records it)')),
      ('repair', Icon(Icons.warning_amber_rounded, size: 16, color: scheme.error), tr('Needs repair: the last job was interrupted or failed')),
      ('job', const SizedBox(width: 12, height: 12, child: CircularProgressIndicator(strokeWidth: 2, value: 0.75)), tr('A job is running for it')),
    ];
    final choice = await showMenu<String>(
      context: context,
      position: RelativeRect.fromLTRB(at.dx, at.dy, at.dx, at.dy),
      items: [
        PopupMenuItem(enabled: false, child: Text(tr('What the marks mean'))),
        for (final (id, mark, text) in rows)
          PopupMenuItem(
            key: ValueKey('legend-$id'),
            value: id,
            child: Tooltip(
              message: tr('Show only these (click again or Esc: all)'),
              child: Row(
                children: [
                  SizedBox(width: 22, child: Center(child: mark)),
                  const SizedBox(width: 8),
                  Flexible(child: Text(text)),
                  if (markFilter == id) const Padding(padding: EdgeInsets.only(left: 8), child: Icon(Icons.check, size: 16)),
                ],
              ),
            ),
          ),
      ],
    );
    if (choice == null || !mounted) return;
    setState(() => markFilter = markFilter == choice ? null : choice);
  }

  Widget _refreshButton(Key key) {
    final scheme = Theme.of(context).colorScheme;
    return Tooltip(
      message: tr('Refresh GitHub app list (F5)'),
      child: TextButton.icon(
        key: key,
        style: TextButton.styleFrom(foregroundColor: scheme.onSurfaceVariant, visualDensity: VisualDensity.compact),
        onPressed: checking ? null : () => checkUpdates(force: true),
        icon: checking
            ? const SizedBox(width: 14, height: 14, child: CircularProgressIndicator(strokeWidth: 2))
            : const Icon(Icons.refresh, size: 16),
        label: Text(tr('Refresh')),
      ),
    );
  }

  /// A category line: its title, and on the right its own "Update all (N)" (only its apps), drawn
  /// like the rows' update mark. Also surfaces skipped updates so the user can see why.
  Widget _sectionLine(String title, List<App> items, {required bool narrow, required bool running, bool showRefresh = false}) {
    final plan = updateAllPlan(items);
    final n = plan.steps.length;
    final s = plan.skipped.length;
    final show = n > 0 || s > 0;
    final scheme = Theme.of(context).colorScheme;
    final color = n > 0 ? markColors(context).update : scheme.onSurfaceVariant;
    final tooltip = switch ((n > 0, s)) {
      (true, 0) => trf('Update the apps of "{0}" (Ctrl+U: all)', [title]),
      (true, 1) => trf('Update the apps of "{0}" (Ctrl+U: all) · 1 skipped', [title]),
      (true, _) => trf('Update the apps of "{0}" (Ctrl+U: all) · {1} skipped', [title, s]),
      (false, 1) => tr('1 update skipped — click to see why'),
      (false, _) => trf('{0} updates skipped — click to see why', [s]),
    };
    final label = n > 0
        ? (narrow ? '$n' : trf('Update all ({0})', [n]))
        : (narrow ? '$s' : (s == 1 ? tr('1 skipped') : trf('{0} skipped', [s])));
    final hasTrailing = show || showRefresh;
    return Padding(
      padding: EdgeInsets.fromLTRB(12, 12, hasTrailing ? 4 : 12, hasTrailing ? 0 : 4),
      child: Row(
        children: [
          Expanded(child: Text(title, style: TextStyle(fontWeight: FontWeight.w700))),
          if (show)
            Tooltip(
              message: tooltip,
              child: TextButton.icon(
                key: ValueKey('update-all-$title'),
                style: TextButton.styleFrom(foregroundColor: color, visualDensity: VisualDensity.compact),
                onPressed: running && n > 0 ? null : () => updateAll(items),
                icon: Icon(n > 0 ? Icons.arrow_circle_up : Icons.info_outline, size: 16, color: (running && n > 0) ? null : color),
                label: Text(label),
              ),
            ),
          if (showRefresh) _refreshButton(const ValueKey('refresh-not-installed')),
        ],
      ),
    );
  }

  Widget _mark(String tooltip, IconData icon, Color color) => Padding(
    padding: const EdgeInsets.only(left: 8),
    child: Tooltip(message: tooltip, child: Icon(icon, size: 16, color: color)),
  );

  Widget _statusPill({
    required Key key,
    required String label,
    required String tooltip,
    required IconData icon,
    required Color color,
    bool compact = false,
  }) => Padding(
    padding: const EdgeInsets.only(left: 8),
    child: Tooltip(
      message: tooltip,
      waitDuration: const Duration(milliseconds: 250),
      child: compact
          ? Icon(icon, key: key, size: 16, color: color)
          : Container(
              key: key,
              padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
              decoration: BoxDecoration(
                color: color.withValues(alpha: 0.14),
                borderRadius: BorderRadius.circular(cornerSizes(context).control),
                border: Border.all(color: color.withValues(alpha: 0.45)),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(icon, size: 13, color: color),
                  const SizedBox(width: 4),
                  Text(
                    label,
                    style: Theme.of(context).textTheme.labelSmall?.copyWith(
                      color: color,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ],
              ),
            ),
    ),
  );

  Widget _sourceChip(String text) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      margin: const EdgeInsets.only(left: 8),
      padding: EdgeInsets.symmetric(horizontal: 8, vertical: 1),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(cornerSizes(context).control),
        border: Border.all(color: scheme.outlineVariant),
      ),
      child: Text(text, style: Theme.of(context).textTheme.labelSmall?.copyWith(color: scheme.onSurfaceVariant)),
    );
  }

  Widget _row(App a) {
    final scheme = Theme.of(context).colorScheme;
    final marks = markColors(context);
    final inst = installed(a);
    final version = '${(a['versions'] as Map?)?['installed'] ?? ''}';
    final reasons = updateReasons(a);
    final job = widget.jobs.jobs.where((j) => j.app == a['id'] && !j.finished).firstOrNull;
    final icon = a['icon'] as Map? ?? {};
    final missing = missingParts(a);
    final compatItems = inst ? compatFindingsFor(compat, '${a['id']}') : const <Map<String, dynamic>>[];
    final compatBreaking = compatItems.any((f) => f['severity'] == 'breaking');
    // Only show "Update available" when a real local/remote update can actually be installed.
    final hasRealUpdate = reasons.isNotEmpty;
    final compatDetails = [
      for (final f in compatItems)
        [
          if ('${f['title'] ?? ''}'.isNotEmpty) '${f['title']}',
          if ('${f['hint'] ?? ''}'.isNotEmpty && f['hint'] != f['title']) '${f['hint']}',
        ].join(': '),
    ].where((s) => s.isNotEmpty).join('\n');
    final updateTooltip = [
      if (reasons.isNotEmpty) reasons.join('\n'),
      if (compatItems.isNotEmpty && compatDetails.isNotEmpty) trf('Fixes compatibility issue:\n{0}', [compatDetails]),
    ].join('\n');
    final unsolvedCompat = compatItems.isNotEmpty && !hasRealUpdate;
    final hasKnownFix = compatItems.any((f) => f['fixedIn'] is String && (f['fixedIn'] as String).isNotEmpty);
    final hasLocalFailure = compatItems.any((f) => f['source'] == 'local');
    final needsCompatUpdate = compatBreaking || hasKnownFix || hasLocalFailure;
    final unsolvedTooltip = hasKnownFix
        ? trf('Desktop compatibility issue (refresh updates to install the fix):\n{0}', [compatDetails])
        : trf(
            'Unsolved desktop compatibility issue (no update available yet):\n{0}',
            [compatDetails.isEmpty ? tr('A desktop or system upgrade may affect this app.') : compatDetails],
          );
    return GestureDetector(
      onSecondaryTapDown: (d) => menu(a, d.globalPosition),
      child: Builder(
        builder: (rowContext) => Focus(
          canRequestFocus: false,
          skipTraversal: true,
          onKeyEvent: (_, event) {
            // The menu key (or Shift+F10) opens the ⋮ menu of the focused row.
            final k = event.logicalKey;
            if (event is KeyDownEvent &&
                (k == LogicalKeyboardKey.contextMenu || (k == LogicalKeyboardKey.f10 && HardwareKeyboard.instance.isShiftPressed))) {
              final box = rowContext.findRenderObject()! as RenderBox;
              menu(a, box.localToGlobal(box.size.centerRight(Offset.zero) - const Offset(40, 0)));
              return KeyEventResult.handled;
            }
            return KeyEventResult.ignored;
          },
          child: ListTile(
            key: ValueKey('app-${a['id']}'),
            leading: AppIcon(icon['file'] as String?, symbolic: icon['symbolic'] == true, dim: !inst),
            title: Row(
              children: [
                Flexible(child: Text('${a['name']}', overflow: TextOverflow.ellipsis)),
                if (version.isNotEmpty) ...[
                  const SizedBox(width: 8),
                  Text(version, style: Theme.of(context).textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant)),
                ],
                if (hasRealUpdate)
                  _statusPill(
                    key: ValueKey('pill-update-${a['id']}'),
                    label: tr('Update available'),
                    tooltip: updateTooltip.isEmpty ? tr('Update available') : updateTooltip,
                    icon: Icons.arrow_circle_up,
                    color: marks.update,
                    compact: MediaQuery.sizeOf(context).width < 560,
                  ),
                if (unsolvedCompat)
                  _statusPill(
                    key: ValueKey('pill-compat-${a['id']}'),
                    label: needsCompatUpdate ? tr('Update needed') : tr('Compatibility note'),
                    tooltip: unsolvedTooltip,
                    icon: compatBreaking
                        ? Icons.error_outline
                        : (needsCompatUpdate ? Icons.report_problem_outlined : Icons.info_outline),
                    color: compatBreaking ? scheme.error : marks.fresh,
                    compact: MediaQuery.sizeOf(context).width < 560,
                  ),
                if (a['state'] == 'partial')
                  _mark(
                    trf('Partly installed{0}{1}', [missing.isEmpty ? '' : trf(': no {0}', [missing.join(', ')]), prerequisitesMissing(a).isEmpty ? '' : trf(' (missing: {0})', [prerequisitesMissing(a).join(', ')])]),
                    Icons.incomplete_circle,
                    marks.fresh,
                  ),
                if (inst && buildUnknown(a))
                  _mark(tr('Installed before Maprisma Settings: the build is unknown (Reinstall records it)'), Icons.help_outline, scheme.onSurfaceVariant),
                if (needsRepair(a))
                  _mark(
                    trf('The last job was interrupted or failed while it changed files: {0}', [(a['job'] as Map?)?['result']?['message'] ?? tr('Repair reinstalls it')]),
                    Icons.warning_amber_rounded,
                    scheme.error,
                  ),
                if (job != null)
                  Padding(
                    padding: const EdgeInsets.only(left: 8),
                    child: Tooltip(
                      message: '${job.title}: ${phaseName(job.phase)}',
                      child: SizedBox(width: 14, height: 14, child: CircularProgressIndicator(strokeWidth: 2)),
                    ),
                  ),
              ],
            ),
            subtitle: Row(
              children: [
                Flexible(child: Text(subtitle(a, desktop), maxLines: 1, overflow: TextOverflow.ellipsis)),
                for (final c in sourceChips(a)) _sourceChip(c),
                if (inst)
                  () {
                    final sc = shortcutsForApp(_shortcuts, a, isMaprisma: true);
                    return AppShortcutChip(
                      key: ValueKey('app-shortcut-${a['id']}'),
                      shortcuts: sc,
                      keycodeMap: _keycodeMap,
                      onTap: sc.isEmpty
                          ? null
                          : () async {
                              if (await openEditShortcutItem(context, widget.core, item: sc.first)) {
                                unawaited(_loadShortcuts());
                              }
                            },
                    );
                  }(),
              ],
            ),
            trailing: Row(mainAxisSize: MainAxisSize.min, children: [
              if (hasRealUpdate)
                IconButton.filledTonal(key: ValueKey('update-row-${a['id']}'), tooltip: tr('Update'),
                  icon: const Icon(Icons.system_update_alt, size: 18), onPressed: job != null ? null : () {
                    final st = updateAllPlan([a]).steps.firstOrNull;
                    if (st == null) {
                      unawaited(updateAll([a]));
                    } else {
                      unawaited(startJob(a, st.kind, options: st.options));
                    }
                  }),
              Builder(
              builder: (context) => IconButton(
                tooltip: tr('App actions'),
                icon: Icon(Icons.more_vert, size: 18),
                onPressed: () {
                  final box = context.findRenderObject()! as RenderBox;
                  menu(a, box.localToGlobal(box.size.bottomLeft(Offset.zero)));
                },
              ),
            )]),
            // As the Plugins page: a click opens it (its window); the details otherwise.
            onTap: () => inst && a['open'] == true ? act(a, 'open') : openDetails(a),
          ),
        ),
      ),
    );
  }

  KeyEventResult _keys(FocusNode _, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    final k = event.logicalKey;
    if (k == LogicalKeyboardKey.escape) {
      // A menu above the page that didn't get the focus: Esc closes it.
      if (ModalRoute.of(context)?.isCurrent == false) {
        Navigator.of(context).maybePop();
        return KeyEventResult.handled;
      }
      // Esc: the filter first, then the legend's choice, then the log sheet, then the window.
      if (filter.text.isNotEmpty) {
        filter.clear();
        setState(() => query = '');
        filterFocus.requestFocus();
        return KeyEventResult.handled;
      }
      if (markFilter != null) {
        setState(() => markFilter = null);
        return KeyEventResult.handled;
      }
      if (sheet) {
        setState(() => sheet = false);
        return KeyEventResult.handled;
      }
      // Then back to the top Apps page (or hide the window when standalone).
      if (filterFocus.hasPrimaryFocus) {
        if (widget.onBack != null) {
          widget.onBack!();
        } else {
          unawaited(AppWindow.hide());
        }
        return KeyEventResult.handled;
      }
      return KeyEventResult.ignored; // esc_close.dart hides the window
    }
    if (k == LogicalKeyboardKey.f5 || (k == LogicalKeyboardKey.keyR && HardwareKeyboard.instance.isControlPressed)) {
      unawaited(checkUpdates(force: true));
      return KeyEventResult.handled;
    }
    if (k == LogicalKeyboardKey.keyB && HardwareKeyboard.instance.isControlPressed) {
      unawaited(openBarEditor());
      return KeyEventResult.handled;
    }
    if (k == LogicalKeyboardKey.keyU && HardwareKeyboard.instance.isControlPressed) {
      if (!widget.jobs.busy) unawaited(updateAll());
      return KeyEventResult.handled;
    }
    if (k == LogicalKeyboardKey.keyL && HardwareKeyboard.instance.isControlPressed) {
      setState(() => sheet = !sheet);
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  Widget _categoryCard(AppCategory category, List<App> items, {required bool narrow, required bool running}) {
    final scheme = Theme.of(context).colorScheme;
    final title = appCategoryTitle(category);
    final plan = updateAllPlan(items);
    final n = plan.steps.length;
    final icon = switch (category) {
      AppCategory.ai => Icons.auto_awesome_outlined,
      AppCategory.office => Icons.work_outline,
      AppCategory.media => Icons.music_note_outlined,
      AppCategory.desktop => Icons.desktop_windows_outlined,
      AppCategory.other => Icons.apps_outlined,
    };
    return Card(
      key: ValueKey('apps-category-${category.name}'),
      margin: const EdgeInsets.symmetric(horizontal: 4, vertical: 6),
      elevation: 0,
      color: scheme.surfaceContainerLow,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: BorderSide(color: scheme.outlineVariant.withValues(alpha: 0.5)),
      ),
      clipBehavior: Clip.antiAlias,
      child: ExpansionTile(
        initiallyExpanded: true,
        shape: const Border(),
        collapsedShape: const Border(),
        leading: Icon(icon, size: 20, color: scheme.primary),
        title: Row(
          children: [
            Flexible(
              child: Text(
                title,
                style: Theme.of(context).textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w700),
                overflow: TextOverflow.ellipsis,
              ),
            ),
            const SizedBox(width: 8),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 1),
              decoration: BoxDecoration(
                color: scheme.surfaceContainerHighest,
                borderRadius: BorderRadius.circular(10),
              ),
              child: Text('${items.length}', style: Theme.of(context).textTheme.labelSmall),
            ),
          ],
        ),
        trailing: n > 0
            ? TextButton.icon(
                key: ValueKey('category-update-all-${category.name}'),
                style: TextButton.styleFrom(
                  foregroundColor: markColors(context).update,
                  visualDensity: VisualDensity.compact,
                ),
                onPressed: running ? null : () => updateAll(items),
                icon: Icon(Icons.arrow_circle_up, size: 16, color: running ? null : markColors(context).update),
                label: Text(narrow ? '$n' : trf('Update all ({0})', [n])),
              )
            : null,
        children: [
          for (final x in items) _row(x),
        ],
      ),
    );
  }

  Widget _tabChip(_AppsTab tab, String label, {int? count}) {
    final selected = _tab == tab;
    return ChoiceChip(
      key: ValueKey('apps-tab-${tab.name}'),
      label: Text(count != null && count > 0 ? '$label ($count)' : label),
      selected: selected,
      visualDensity: VisualDensity.compact,
      onSelected: (_) => setState(() => _tab = tab),
    );
  }

  Widget _buildTabList({
    required List<App> shown,
    required List<(String, List<App>)> secs,
    required List<Map<String, dynamic>> shownNew,
    required List<Map<String, dynamic>> shownGithubNotInstalled,
    required List<Map<String, dynamic>> shownLocalNew,
    required String notInstalledTitle,
    required bool narrow,
    required bool running,
    required ColorScheme scheme,
  }) {
    if (_tab == _AppsTab.categories) {
      return ListView(
        key: const ValueKey('app-list'),
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
        children: [
          for (final cat in appCategoryOrder)
            if (shown.any((a) => appCategory(a) == cat))
              _categoryCard(
                cat,
                [for (final a in shown) if (appCategory(a) == cat) a],
                narrow: narrow,
                running: running,
              ),
          if (shown.isEmpty)
            Padding(
              padding: const EdgeInsets.all(24),
              child: Center(child: Text(trf('No app matches "{0}"', [query]), style: TextStyle(color: scheme.onSurfaceVariant))),
            ),
        ],
      );
    }
    if (_tab == _AppsTab.updates) {
      final needsUpdate = [for (final a in shown) if (needsAttention(a, compat: compat)) a];
      return ListView(
        key: const ValueKey('app-list'),
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
        children: [
          if (needsUpdate.isEmpty)
            Padding(
              padding: const EdgeInsets.all(24),
              child: Center(
                child: Text(
                  query.trim().isNotEmpty
                      ? trf('No app matches "{0}"', [query])
                      : (markFilter != null ? tr('No matching apps') : _incomplete ? tr('Some update sources could not be checked') : tr('Everything is up to date')),
                  style: TextStyle(color: scheme.onSurfaceVariant),
                ),
              ),
            )
          else
            for (final cat in appCategoryOrder)
              if (needsUpdate.any((a) => appCategory(a) == cat))
                _categoryCard(
                  cat,
                  [for (final a in needsUpdate) if (appCategory(a) == cat) a],
                  narrow: narrow,
                  running: running,
                ),
        ],
      );
    }
    if (_tab == _AppsTab.newInstall) {
      final notInstalled = [for (final a in shown) if (!installed(a)) a];
      return ListView(
        key: const ValueKey('app-list'),
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
        children: [
          for (final cat in appCategoryOrder)
            if (notInstalled.any((a) => appCategory(a) == cat))
              _categoryCard(
                cat,
                [for (final a in notInstalled) if (appCategory(a) == cat) a],
                narrow: narrow,
                running: running,
              ),
          if (shownGithubNotInstalled.isNotEmpty) ...[
            _sectionLine(tr('New from GitHub'), const [], narrow: narrow, running: running, showRefresh: true),
            for (final n in shownGithubNotInstalled) _newRow(n),
          ],
          if (shownLocalNew.isNotEmpty) ...[
            _sectionLine(tr('New, not in the catalog'), const [], narrow: narrow, running: running, showRefresh: true),
            for (final n in shownLocalNew) _newRow(n),
          ],
          if (notInstalled.isEmpty && shownGithubNotInstalled.isEmpty && shownLocalNew.isEmpty)
            Padding(
              padding: const EdgeInsets.all(24),
              child: Center(
                child: Text(
                  query.trim().isNotEmpty
                      ? trf('No app matches "{0}"', [query])
                      : (markFilter != null ? tr('No matching apps') : tr('All catalog apps are installed')),
                  style: TextStyle(color: scheme.onSurfaceVariant),
                ),
              ),
            ),
        ],
      );
    }
    if (_tab == _AppsTab.installed) {
      final inst = [for (final a in shown) if (installed(a)) a];
      return ListView(
        key: const ValueKey('app-list'),
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
        children: [
          for (final cat in appCategoryOrder)
            if (inst.any((a) => appCategory(a) == cat))
              _categoryCard(
                cat,
                [for (final a in inst) if (appCategory(a) == cat) a],
                narrow: narrow,
                running: running,
              ),
          if (inst.isEmpty)
            Padding(
              padding: const EdgeInsets.all(24),
              child: Center(child: Text(trf('No app matches "{0}"', [query]), style: TextStyle(color: scheme.onSurfaceVariant))),
            ),
        ],
      );
    }
    return ListView(
      key: const ValueKey('app-list'),
      padding: EdgeInsets.symmetric(horizontal: 8),
      children: [
        for (final (title, items) in secs)
          if (items.isNotEmpty || (title == notInstalledTitle && shownGithubNotInstalled.isNotEmpty)) ...[
            _sectionLine(title, items, narrow: narrow, running: running, showRefresh: title == notInstalledTitle),
            for (final x in items) _row(x),
            if (title == notInstalledTitle)
              for (final n in shownGithubNotInstalled) _newRow(n),
          ],
        if (shownLocalNew.isNotEmpty) ...[
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 12, 4, 0),
            child: Row(
              children: [
                Expanded(child: Text(tr('New, not in the catalog'), style: TextStyle(fontWeight: FontWeight.w700))),
                _refreshButton(const ValueKey('refresh-new-apps')),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 4, 12, 4),
            child: Text(
              tr('Found in the projects folder or the maprisma GitHub org. Maprisma Settings can install them once they have a catalog entry.'),
              style: Theme.of(context).textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
            ),
          ),
          for (final n in shownLocalNew) _newRow(n),
        ],
        if (shown.isEmpty && shownNew.isEmpty)
          Padding(
            padding: const EdgeInsets.all(24),
            child: Center(child: Text(trf('No app matches "{0}"', [query]), style: TextStyle(color: scheme.onSurfaceVariant))),
          ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final shown = [
      for (final a in apps)
        if (matches(a, query) && (markFilter == null || hasMark(a, markFilter!, busy: _busy(a), compat: compat))) a,
    ];
    final installedIds = {for (final a in apps) if (installed(a)) '${a['id']}'};
    final compatFindings = [
      for (final f in (compat['findings'] as List?) ?? const [])
        if (f is Map<String, dynamic> &&
            installedIds.contains('${f['app']}') &&
            (f['severity'] == 'warning' || f['severity'] == 'breaking'))
          f,
    ];
    final compatAppCount = {for (final f in compatFindings) '${f['app']}'}.length;
    final compatHasBreaking = compatFindings.any((f) => f['severity'] == 'breaking');
    final compatNeedsUpdate = compatFindings.any((f) =>
        f['severity'] == 'breaking' ||
        f['source'] == 'local' ||
        (f['fixedIn'] is String && (f['fixedIn'] as String).isNotEmpty));
    final showCompatBanner = compatFindings.isNotEmpty && compat['bannerDismissed'] != true;
    final q = query.trim().toLowerCase();
    final shownNew = [
      for (final n in discovered)
        if (markFilter == null)
          if (q.isEmpty ||
              '${n['name']}'.toLowerCase().contains(q) ||
              _newTitle(n).toLowerCase().contains(q))
            n,
    ];
    bool isReadyGithubApp(Map<String, dynamic> n) =>
        n['folder'] == null && n['github'] is Map && (n['github'] as Map)['ready'] == true;
    final shownGithubNotInstalled = [
      for (final n in shownNew)
        if (isReadyGithubApp(n)) n,
    ]..sort((a, b) => _newTitle(a).toLowerCase().compareTo(_newTitle(b).toLowerCase()));
    final shownLocalNew = [
      for (final n in shownNew)
        if (!isReadyGithubApp(n)) n,
    ];
    final secs = sections(shown, desktop);
    final notInstalledTitle = tr('Not installed');
    final allPlan = updateAllPlan(apps);
    final allN = allPlan.steps.length;
    final allS = allPlan.skipped.length;
    final running = widget.jobs.busy;
    final narrow = MediaQuery.sizeOf(context).width < 560;
    final allColor = allN > 0 ? markColors(context).update : scheme.onSurfaceVariant;
    final allTooltip = switch ((allN > 0, allS)) {
      (true, 0) => tr('Update all apps (Ctrl+U)'),
      (true, 1) => tr('Update all apps (Ctrl+U) · 1 skipped'),
      (true, _) => trf('Update all apps (Ctrl+U) · {0} skipped', [allS]),
      (false, 1) => tr('1 update skipped — click to see why'),
      (false, _) => trf('{0} updates skipped — click to see why', [allS]),
    };
    final allLabel = allN > 0
        ? (narrow ? '$allN' : trf('Update all ({0})', [allN]))
        : (narrow ? '$allS' : (allS == 1 ? tr('1 skipped') : trf('{0} skipped', [allS])));
    return Scaffold(
      body: Focus(
        autofocus: true,
        onKeyEvent: _keys,
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
              child: Row(
                children: [
                  // In a narrow window the title gives way to the toolbar's buttons.
                  Expanded(
                    child: Text(
                      tr('Maprisma Apps'),
                      key: const ValueKey('apps-title'),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: pageTitleStyle(context),
                    ),
                  ),
                  if (allN > 0 || allS > 0)
                    Tooltip(
                      message: allTooltip,
                      child: TextButton.icon(
                        key: const ValueKey('update-all'),
                        style: TextButton.styleFrom(foregroundColor: allColor, visualDensity: VisualDensity.compact),
                        onPressed: running && allN > 0 ? null : () => updateAll(),
                        icon: Icon(allN > 0 ? Icons.arrow_circle_up : Icons.info_outline, size: 16, color: (running && allN > 0) ? null : allColor),
                        label: Text(allLabel),
                      ),
                    ),
                  if (aiOn)
                    IconButton(
                      key: const ValueKey('ai-button'),
                      tooltip: tr('Let AI do the updates'),
                      onPressed: openAi,
                      icon: Badge(
                        isLabelVisible: ai['busy'] == true,
                        smallSize: 7,
                        backgroundColor: markColors(context).update,
                        child: const Icon(Icons.auto_awesome),
                      ),
                    ),
                  Builder(
                    builder: (context) => IconButton(
                      key: const ValueKey('legend'),
                      tooltip: tr('What the marks mean'),
                      isSelected: markFilter != null,
                      onPressed: () {
                        final box = context.findRenderObject()! as RenderBox;
                        _legend(box.localToGlobal(box.size.bottomLeft(Offset.zero)));
                      },
                      icon: const Icon(Icons.info_outline),
                      selectedIcon: const Icon(Icons.filter_alt),
                    ),
                  ),
                  IconButton(
                    key: const ValueKey('refresh-apps'),
                    tooltip: tr('Check for updates (F5)'),
                    onPressed: checking ? null : () => checkUpdates(force: true),
                    icon: checking
                        ? const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2))
                        : const Icon(Icons.refresh),
                  ),
                  IconButton(
                    tooltip: tr('Job log (Ctrl+L)'),
                    isSelected: sheet,
                    onPressed: widget.jobs.jobs.isEmpty ? null : () => setState(() => sheet = !sheet),
                    icon: Badge(
                      isLabelVisible: running,
                      smallSize: 7,
                      backgroundColor: markColors(context).update,
                      child: const Icon(Icons.terminal),
                    ),
                  ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 4),
              child: TextField(
                key: ValueKey('filter'),
                controller: filter,
                focusNode: filterFocus,
                autofocus: true,
                decoration: InputDecoration(hintText: tr('Type to filter'), prefixIcon: Icon(Icons.search, size: 20)),
                onChanged: (v) => setState(() => query = v),
                onSubmitted: (_) {
                  final first = secs.expand((s) => s.$2).firstOrNull;
                  if (first != null) unawaited(openDetails(first));
                },
              ),
            ),
            if (!loading && error == null)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 2, 16, 6),
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: Wrap(
                      spacing: 6,
                      children: [
                        _tabChip(_AppsTab.all, tr('All'), count: apps.length),
                        _tabChip(_AppsTab.categories, tr('Categories')),
                        _tabChip(
                          _AppsTab.updates,
                          tr('Update needed'),
                          count: apps.where((a) => needsAttention(a, compat: compat)).length,
                        ),
                        _tabChip(
                          _AppsTab.newInstall,
                          tr('New / Install'),
                          count: apps.where((a) => !installed(a)).length + discovered.length,
                        ),
                        _tabChip(
                          _AppsTab.installed,
                          tr('Installed'),
                          count: apps.where(installed).length,
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            if (showCompatBanner)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 4, 16, 4),
                child: Material(
                  key: const ValueKey('compat-banner'),
                  color: (compatHasBreaking ? scheme.errorContainer : scheme.tertiaryContainer).withValues(alpha: 0.7),
                  borderRadius: BorderRadius.circular(cornerSizes(context).control),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                    child: Row(
                      children: [
                        Icon(
                          compatHasBreaking ? Icons.error_outline : Icons.report_problem_outlined,
                          size: 18,
                          color: compatHasBreaking ? scheme.onErrorContainer : scheme.onTertiaryContainer,
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Text(
                            compatNeedsUpdate
                                ? (compatAppCount == 1
                                    ? tr('Desktop compatibility: 1 installed app may need an update.')
                                    : trf('Desktop compatibility: {0} installed apps may need an update.', [compatAppCount]))
                                : (compatAppCount == 1
                                    ? tr('Desktop compatibility: 1 installed app has a compatibility note.')
                                    : trf('Desktop compatibility: {0} installed apps have compatibility notes.', [compatAppCount])),
                            style: Theme.of(context).textTheme.bodySmall?.copyWith(
                              color: compatHasBreaking ? scheme.onErrorContainer : scheme.onTertiaryContainer,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                        TextButton(
                          key: const ValueKey('compat-banner-filter'),
                          onPressed: () => setState(() => markFilter = markFilter == 'compat' ? null : 'compat'),
                          child: Text(markFilter == 'compat' ? tr('Show all') : tr('Show affected')),
                        ),
                        IconButton(
                          key: const ValueKey('compat-banner-dismiss'),
                          tooltip: tr('Dismiss'),
                          icon: const Icon(Icons.close, size: 16),
                          onPressed: _dismissCompatBanner,
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            Expanded(
              child: loading
                  ? const Center(child: CircularProgressIndicator())
                  : error != null
                  ? Center(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(error!, style: TextStyle(color: scheme.error)),
                          const SizedBox(height: 8),
                          TextButton(onPressed: _load, child: Text(tr('Try again'))),
                        ],
                      ),
                    )
                  : _buildTabList(
                      shown: shown,
                      secs: secs,
                      shownNew: shownNew,
                      shownGithubNotInstalled: shownGithubNotInstalled,
                      shownLocalNew: shownLocalNew,
                      notInstalledTitle: notInstalledTitle,
                      narrow: narrow,
                      running: running,
                      scheme: scheme,
                    ),
            ),
            if (sheet && widget.jobs.shown != null)
              JobSheet(
                jobs: widget.jobs,
                height: narrow ? 220 : 260,
                onClose: () => setState(() => sheet = false),
              ),
          ],
        ),
      ),
    );
  }
}
