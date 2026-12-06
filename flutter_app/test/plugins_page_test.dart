// The Plugins page against fake core answers: sections per kind, the desktop's built-in plugins
// hidden until asked for, filter, details and the folder. `--page plugins` opens it.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maprisma_manager/app.dart';
import 'package:maprisma_manager/home.dart';
import 'package:maprisma_manager_core/maprisma_manager_core.dart';

import 'page_shots.dart';

const _dark = {'background': '#1a2234', 'foreground': '#cdd6ee', 'accent': '#4dd6c8', 'muted': '#a0a9c0'};

Map<String, dynamic> _item(String kind, String section, String id, String name, {String version = '', String description = '', String source = 'user', String? state, String path = '/p', List<String> agents = const [], List<String> actions = const []}) => {
  'key': '$kind:$id',
  'kind': kind,
  'section': section,
  'id': id,
  'name': name,
  'version': version,
  'description': description,
  'icon': '',
  'source': source,
  'state': state,
  'path': path,
  'agents': agents,
  'detail': '',
  'actions': actions,
};

final _items = [
  _item('kde_widget', 'desktop', 'com.maprisma.panel', 'Maprisma Icons', version: '1.0', description: 'The Maprisma apps in one row', state: 'in_use', actions: ['remove']),
  _item('kde_widget', 'desktop', 'org.kde.plasma.folder', 'Folder', source: 'system', state: 'not_used'),
  _item('kwin_script', 'desktop', 'maprisma-tiling', 'Maprisma Tiling', version: '1.0', description: 'Omarchy-style tiling', state: 'on', actions: ['disable', 'remove']),
  _item('kwin_effect', 'desktop', 'cube', 'Cube', source: 'system', state: 'off'),
  _item('maprisma_addon', 'maprisma', 'agent-claude', 'Claude Code', version: '2', description: 'Watches Claude Code', source: 'system', state: 'on'),
  _item('maprisma_addon', 'maprisma', 'agent-codex', 'Codex', version: '1', source: 'system', state: 'off', actions: ['enable']),
  _item('skill', 'ai', 'pdf', 'pdf', description: 'Work with PDF files', agents: ['claude', 'codex', 'shared']),
  _item('mcp', 'ai', 'ai-monitor', 'ai-monitor', description: 'maprisma-ai-monitor-mcp', path: '', agents: ['claude', 'gemini']),
];

void main() {
  setUpAll(loadShotFonts);
  setUp(() => configureLanguage('en'));

  Future<List<(String, Map<String, dynamic>)>> open(WidgetTester tester) async {
    tester.view.physicalSize = const Size(1100, 1300);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final calls = <(String, Map<String, dynamic>)>[];
    Future<Map<String, dynamic>> core(String method, [Map<String, dynamic> params = const {}]) async {
      calls.add((method, params));
      return switch (method) {
        'settings.get' => {'language': 'en'},
        'apps.list' => {'apps': <Object>[], 'desktop': 'kde'},
        'plugins.list' => {'desktop': 'kde', 'items': _items},
        'plugins.open_folder' => {'opened': true},
        'plugins.act' => {'key': params['key'], 'action': params['action']},
        'jobs.list' => {'jobs': <Object>[]},
        _ => {},
      };
    }

    await tester.pumpWidget(ManagerApp(core: core, look: const {'colors': _dark}, checkOnStart: false, relook: null, page: 'plugins'));
    await tester.pumpAndSettle();
    return calls;
  }

  test('Plugins sits in Apps & Windows after Maprisma Apps, with a symbol of its own', () {
    final apps = ManagerHomeState.defaultGroups().first;
    expect(apps.topic, 'apps');
    expect(apps.pages.indexOf('plugins'), apps.pages.indexOf('apps') + 1);
    expect(ManagerHomeState.sectionNamed('plugins'), Section.plugins);
    final icons = [for (final s in Section.values) ManagerHomeState.icon(s)];
    expect(icons.where((i) => i == ManagerHomeState.icon(Section.plugins)), hasLength(1));
  });

  testWidgets('sections per kind, built-in ones on request, filter, details, folder', (tester) async {
    final calls = await open(tester);
    expect(find.byKey(const ValueKey('plugins-page')), findsOneWidget);
    for (final k in ['kde_widget', 'kwin_script', 'maprisma_addon', 'skill', 'mcp']) {
      expect(find.byKey(ValueKey('plugins-section-$k')), findsOneWidget, reason: k);
    }
    // KDE's own widgets and effects wait behind the button; Maprisma's packaged add-ons don't
    expect(find.byKey(const ValueKey('plugin-kde_widget:org.kde.plasma.folder')), findsNothing);
    expect(find.byKey(const ValueKey('plugins-section-kwin_effect')), findsNothing);
    expect(find.byKey(const ValueKey('plugin-maprisma_addon:agent-codex')), findsOneWidget);
    expect(find.text('In use'), findsOneWidget);
    expect(find.text('Show built-in plugins (2)'), findsOneWidget);
    expect(find.descendant(of: find.byKey(const ValueKey('plugin-skill:pdf')), matching: find.text('Codex')), findsOneWidget);
    if (shotsDir != null) await saveShot(tester, 'page-plugins');

    await tester.tap(find.byKey(const ValueKey('plugins-built-in')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('plugin-kde_widget:org.kde.plasma.folder')), findsOneWidget);
    expect(find.byKey(const ValueKey('plugins-section-kwin_effect')), findsOneWidget);

    await tester.enterText(find.byKey(const ValueKey('plugins-filter')), 'tiling');
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('plugin-kwin_script:maprisma-tiling')), findsOneWidget);
    expect(find.byKey(const ValueKey('plugin-kde_widget:com.maprisma.panel')), findsNothing);

    await tester.tap(find.byKey(const ValueKey('plugin-kwin_script:maprisma-tiling')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('plugin-details')), findsOneWidget);
    expect(find.text('Omarchy-style tiling'), findsWidgets);
    await tester.tap(find.text('Open folder'));
    await tester.pumpAndSettle();
    expect(calls.where((c) => c.$1 == 'plugins.open_folder').single.$2, {'key': 'kwin_script:maprisma-tiling'});

    await tester.enterText(find.byKey(const ValueKey('plugins-filter')), 'nothing like this');
    await tester.pumpAndSettle();
    expect(find.text('No plugin matches "nothing like this"'), findsOneWidget);
  });

  testWidgets('actions from the menu: switch off, an add-on on, uninstall only after asking', (tester) async {
    final calls = await open(tester);
    Future<void> pick(String key, String action) async {
      await tester.tap(find.descendant(of: find.byKey(ValueKey('plugin-$key')), matching: find.byIcon(Icons.more_vert)));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(ValueKey('plugin-menu-$action')));
      await tester.pumpAndSettle();
    }

    List<Map<String, dynamic>> acts() => [for (final c in calls) if (c.$1 == 'plugins.act') c.$2];
    final loads = calls.where((c) => c.$1 == 'plugins.list').length;

    await pick('kwin_script:maprisma-tiling', 'disable');
    expect(acts(), [{'key': 'kwin_script:maprisma-tiling', 'action': 'disable'}]);
    expect(find.text('"Maprisma Tiling" is off'), findsOneWidget);
    expect(calls.where((c) => c.$1 == 'plugins.list').length, loads + 1, reason: 'the list is read again');

    await pick('maprisma_addon:agent-codex', 'enable');
    expect(acts().last, {'key': 'maprisma_addon:agent-codex', 'action': 'enable'});
    expect(find.text('Saved. Maprisma uses it from its next start.'), findsOneWidget);

    // Uninstall asks first (the widget is on a panel: the question says so); Cancel does nothing
    await pick('kde_widget:com.maprisma.panel', 'remove');
    expect(find.byKey(const ValueKey('plugin-remove-dialog')), findsOneWidget);
    expect(find.textContaining('on a panel or the desktop'), findsOneWidget);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(acts(), hasLength(2));
    await pick('kde_widget:com.maprisma.panel', 'remove');
    await tester.tap(find.byKey(const ValueKey('plugin-remove-confirm')));
    await tester.pumpAndSettle();
    expect(acts().last, {'key': 'kde_widget:com.maprisma.panel', 'action': 'remove'});
    expect(find.text('"Maprisma Icons" is uninstalled'), findsOneWidget);
  });
}
