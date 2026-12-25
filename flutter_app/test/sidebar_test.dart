// The sidebar (COSMIC Settings' layout): Apps, Bar, Power, Settings; the Power page on Hyprland
// (Maprisma Shell's idle times, the power profile) and on COSMIC (only a link to COSMIC
// Settings). With MAPRISMA_SHOTS=<folder> it saves PNGs of the pages.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maprisma_manager/app.dart';
import 'package:maprisma_manager/core_call.dart';
import 'package:maprisma_manager/home.dart';
import 'package:maprisma_manager/jobs_model.dart';
import 'package:maprisma_manager_core/maprisma_manager_core.dart';
import 'package:path/path.dart' as p;

import '../../packages/maprisma_manager_core/test/support.dart';
import 'page_shots.dart';

const _dark = {'background': '#1a2234', 'foreground': '#cdd6ee', 'accent': '#4dd6c8', 'muted': '#a0a9c0'};

void main() {
  test('sidebar symbols: no page and no group shares a symbol', () {
    final pages = [for (final s in Section.values) ManagerHomeState.icon(s)];
    final pagesOn = [for (final s in Section.values) ManagerHomeState.icon(s, on: true)];
    final groups = [for (final (topic, _) in ManagerHomeState.topics) Sidebar.groupIcon(NavGroup(topic: topic))];
    final all = [...pages, ...groups.toSet()];
    expect(all.toSet().length, all.length, reason: 'a symbol is used twice');
    expect(pagesOn.toSet().length, pagesOn.length);
    expect(groups.toSet().intersection(pagesOn.toSet()), isEmpty);
  });

  test('sidebar groups: the default groups by topic hold every page once', () {
    final groups = ManagerHomeState.defaultGroups();
    final all = [for (final g in groups) ...g.pages];
    expect(all.toSet(), {for (final s in Section.values) s.name});
    expect(all.length, Section.values.length);
    expect(groups.last.pages, ['settings']);
    expect(groups.last.shown, '');
    expect([for (final g in groups.take(groups.length - 1)) g.shown].every((n) => n.isNotEmpty), isTrue);
    expect(groups.first.toJson()['topic'], 'apps');
    expect(ManagerHomeState.mergeGroups([for (final g in groups) g.toJson()]).map((g) => g.shown), groups.map((g) => g.shown));
  });

  test('sidebar groups: an older flat order becomes groups, new pages come in, pages move between groups', () {
    final legacy = ManagerHomeState.groupsFromOrder(ManagerHomeState.mergeOrder(['apps', '-', 'settings']));
    expect(legacy.length, 2);
    expect(legacy.last.pages, ['settings']);
    final merged = ManagerHomeState.mergeGroups([
      {'name': 'A', 'pages': ['settings', 'gone', 'power']},
      {'name': '', 'collapsed': true, 'pages': ['systemApps', 'settings']},
    ]);
    expect(merged.first.pages.take(3), ['settings', 'power', 'optimize']);
    expect(merged.last.collapsed, isTrue);
    expect(merged.expand((g) => g.pages).toSet(), {for (final s in Section.values) s.name});
    final g = [NavGroup(pages: ['a', 'b', 'c']), NavGroup(pages: ['d'])];
    expect(Sidebar.movedPage(g, 'a', 0, 2).first.pages, ['b', 'a', 'c']);
    expect(Sidebar.movedPage(g, 'a', 1, 1).last.pages, ['d', 'a']);
    expect(Sidebar.split(g, 0, 0).map((x) => x.pages), [['a'], ['b', 'c'], ['d']]);
    expect(Sidebar.deleted(g, 0).single.pages, ['a', 'b', 'c', 'd']);
    expect(Sidebar.deleted(g, 1).single.pages, ['a', 'b', 'c', 'd']);
    expect(Sidebar.withNewGroup(g, 'N', page: 'd').map((x) => x.pages), [['a', 'b', 'c'], <String>[], ['d']]);
    expect(g.first.pages, ['a', 'b', 'c'], reason: 'the input is never changed');
  });

  test('a saved order: unknown pages go, new pages come in after the page they follow', () {
    final merged = ManagerHomeState.mergeOrder(['settings', '-', '-', 'gone', 'power', 'systemApps']);
    expect(merged.take(4), ['settings', '-', 'power', 'optimize']);
    expect(merged.where((e) => e != '-').toSet(), {for (final s in Section.values) s.name});
    expect(ManagerHomeState.groupsFromOrder(ManagerHomeState.mergeOrder(null)).map((g) => g.pages), ManagerHomeState.defaultGroups().map((g) => g.pages));
  });
  group('Linux desktop', _desktopTests,
      skip: Platform.isWindows ? 'Requires POSIX shell, chmod and symlinks' : false);
}

void _desktopTests() {
  late World w;
  setUpAll(loadShotFonts);
  setUp(() {
    configureLanguage('en');
    w = World.create();
    w.writeFile(p.join(w.home, 'profile'), 'balanced');
    w.writeFile(p.join(w.fakeBin, 'powerprofilesctl'), r'''#!/bin/sh
read cur < "$HOME/profile"
case "$1" in
  list) for x in performance balanced power-saver; do if [ "$x" = "$cur" ]; then echo "* $x:"; else echo "  $x:"; fi; echo; done ;;
  set) echo "$2" > "$HOME/profile" ;;
esac
''', mode: '755');
    w.writeFile(p.join(w.fakeBin, 'cosmic-settings'), '#!/bin/sh\n', mode: '755');
  });
  tearDown(() => w.dispose());

  String shellFile() => p.join(w.home, '.config/maprisma-shell/shell.json');

  CoreCall call(CoreService core) {
    final inner = inProcess(core);
    return (m, [params = const {}]) async {
      final r = await Zone.root.run(() => inner(m, params).then<Object>((v) => v, onError: (Object e) => _Failed(e)));
      if (r is _Failed) throw r.error;
      return r as Map<String, dynamic>;
    };
  }

  Future<void> settle(WidgetTester tester, [int rounds = 6]) async {
    for (var i = 0; i < rounds; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 60)));
      await tester.pump(const Duration(milliseconds: 200));
    }
  }

  Future<void> open(WidgetTester tester, String desktop, double width) async {
    tester.view.physicalSize = Size(width, 720);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final core = w.core(desktop: desktop);
    final jobs = JobsModel(call(core), every: const Duration(milliseconds: 200));
    addTearDown(jobs.dispose);
    await tester.pumpWidget(ManagerApp(core: call(core), look: const {'colors': _dark}, checkOnStart: false, relook: null, jobs: jobs, screenshots: p.join(w.dir, 'shots')));
    await settle(tester);
  }

  /// A page from the sidebar (in a condensed window through the toggle first).
  Future<void> nav(WidgetTester tester, String page) async {
    if (find.byKey(const ValueKey('nav-toggle')).evaluate().isNotEmpty) {
      await tester.tap(find.byKey(const ValueKey('nav-toggle')));
      await settle(tester, 2);
    }
    // The sidebar scrolls (all entries can be reordered, Settings too): down to the entry first.
    final entry = find.byKey(ValueKey('nav-$page'));
    if (entry.evaluate().isEmpty) {
      // (a drag on the entries would move them: scroll the list itself)
      final list = tester.state<ScrollableState>(find.descendant(of: find.byKey(const ValueKey('sidebar')), matching: find.byWidgetPredicate((w) => w is Scrollable && w.axisDirection == AxisDirection.down)).first);
      list.position.jumpTo(list.position.maxScrollExtent);
      await tester.pump();
    }
    await tester.tap(entry);
    await settle(tester);
  }

  testWidgets('the sidebar groups: pages dragged, a group split, named, folded, moved, deleted, a new one, reset in Settings', (tester) async {
    await open(tester, 'Hyprland', 900);
    List<Map> saved() => ((jsonDecode(File(w.paths.settingsFile).readAsStringSync()) as Map)['sidebar_groups'] as List?)?.cast<Map>() ?? const [];
    List<List<String>> pages() => [for (final g in saved()) (g['pages'] as List).cast<String>()];
    double y(String key) => tester.getCenter(find.byKey(ValueKey(key))).dy;
    Future<void> menu(String target, String item) async {
      await tester.tap(find.byKey(ValueKey(target)), buttons: kSecondaryButton);
      await settle(tester, 2);
      await tester.tap(find.byKey(ValueKey(item)));
      await settle(tester);
    }

    Future<void> name(String text) async {
      await tester.enterText(find.byKey(const ValueKey('nav-group-name')), text);
      await tester.tap(find.byKey(const ValueKey('nav-group-name-ok')));
      await settle(tester);
    }

    // The default groups by topic, named in the window's language; Settings last on its own.
    expect(find.text('Apps & Windows'), findsOneWidget);
    expect(find.text('Network'), findsOneWidget);
    expect(find.byKey(const ValueKey('nav-group-icon-0')), findsOneWidget);
    // (only with real letters: the test font draws every letter as a wide box)
    if (shotsDir != null) expect(find.byKey(const ValueKey('sidebar-sideways')), findsNothing, reason: 'the default width fits every name');
    if (shotsDir != null) await saveShot(tester, 'sidebar-topics-900');

    // The sidebar's edge: dragged 60 px wider, saved; a double-click puts the default back.
    final before = tester.getSize(find.byKey(const ValueKey('sidebar'))).width;
    await tester.drag(find.byKey(const ValueKey('sidebar-resizer')), const Offset(60, 0));
    await settle(tester, 2);
    final wider = tester.getSize(find.byKey(const ValueKey('sidebar'))).width;
    expect(wider, greaterThan(before + 30));
    expect((jsonDecode(File(w.paths.settingsFile).readAsStringSync()) as Map)['sidebar_width'], (wider - 8).round()); // the size has the 8 px margin
    if (shotsDir != null) await saveShot(tester, 'sidebar-wide-900');
    // Wide enough: no sideways scrolling; narrowed to the least, the names scroll sideways.
    if (shotsDir != null) expect(find.byKey(const ValueKey('sidebar-sideways')), findsNothing);
    final narrow = await tester.startGesture(tester.getCenter(find.byKey(const ValueKey('sidebar-resizer'))));
    for (var i = 0; i < 20; i++) {
      await narrow.moveBy(const Offset(-20, 0));
      await tester.pump(const Duration(milliseconds: 16));
    }
    await narrow.up();
    await settle(tester, 2);
    expect(find.byKey(const ValueKey('sidebar-sideways')), findsOneWidget);
    final sideways = tester.state<ScrollableState>(find.descendant(of: find.byKey(const ValueKey('sidebar')), matching: find.byWidgetPredicate((w) => w is Scrollable && w.axisDirection == AxisDirection.right)));
    expect(sideways.position.maxScrollExtent, greaterThan(0));
    sideways.position.jumpTo(sideways.position.maxScrollExtent);
    await tester.pump();
    if (shotsDir != null) await saveShot(tester, 'sidebar-narrow-900');
    await tester.tap(find.byKey(const ValueKey('sidebar-resizer')));
    await tester.pump(const Duration(milliseconds: 50));
    await tester.tap(find.byKey(const ValueKey('sidebar-resizer')));
    await settle(tester, 2);
    expect(tester.getSize(find.byKey(const ValueKey('sidebar'))).width, closeTo(before, 1));
    expect(jsonDecode(File(w.paths.settingsFile).readAsStringSync()) as Map, isNot(contains('sidebar_width')));

    // Network below Bluetooth: drag it down past Bluetooth's middle (rows are 32 + 8).
    expect(y('nav-network'), lessThan(y('nav-bluetooth')));
    final drag = await tester.startGesture(tester.getCenter(find.byKey(const ValueKey('nav-network'))));
    await tester.pump(const Duration(milliseconds: 50));
    for (var i = 0; i < 10; i++) {
      await drag.moveBy(const Offset(0, 5));
      await tester.pump(const Duration(milliseconds: 30));
    }
    await drag.up();
    await settle(tester);
    expect(y('nav-network'), greaterThan(y('nav-bluetooth')));
    expect(pages()[1], ['bluetooth', 'network']);
    expect(saved()[1]['topic'], 'network');

    // A new group below Apps (the page menu), then it gets a name and folds.
    await menu('nav-systemApps', 'nav-menu-add');
    expect(pages().first, ['systemApps']);
    expect(pages()[1], ['apps', 'plugins', 'applications', 'notifications', 'shortcuts']);
    await menu('nav-group-1', 'nav-menu-rename');
    await name('My pages');
    expect(saved()[1]['name'], 'My pages');
    expect(find.text('My pages'), findsOneWidget);
    if (shotsDir != null) await saveShot(tester, 'sidebar-groups-900');
    await tester.tap(find.byKey(const ValueKey('nav-group-fold-1')));
    await settle(tester);
    expect(saved()[1]['collapsed'], isTrue);
    expect(find.byKey(const ValueKey('nav-apps')), findsNothing);
    await tester.tap(find.byKey(const ValueKey('nav-group-fold-1')));
    await settle(tester);
    expect(find.byKey(const ValueKey('nav-apps')), findsOneWidget);

    // Moved up above the first group, then deleted: its pages go to the group below.
    await menu('nav-group-1', 'nav-menu-up');
    expect(saved().first['name'], 'My pages');
    await menu('nav-group-0', 'nav-menu-delete');
    await tester.tap(find.byKey(const ValueKey('nav-delete-confirm')));
    await settle(tester);
    expect(saved().length, 7);
    expect(pages().first, ['apps', 'plugins', 'applications', 'notifications', 'shortcuts', 'systemApps']);

    // New group at the bottom: empty, a place to drop pages.
    final list = tester.state<ScrollableState>(find.descendant(of: find.byKey(const ValueKey('sidebar')), matching: find.byWidgetPredicate((w) => w is Scrollable && w.axisDirection == AxisDirection.down)).first);
    list.position.jumpTo(list.position.maxScrollExtent);
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('nav-new-group')));
    await settle(tester, 2);
    await name('Later');
    expect(saved().last, {'name': 'Later', 'collapsed': false, 'pages': <String>[]});
    list.position.jumpTo(list.position.maxScrollExtent);
    await tester.pump();
    expect(find.byKey(const ValueKey('nav-group-empty-7')), findsOneWidget);

    // Settings › Sidebar › Reset to default: the saved groups are removed.
    await nav(tester, 'settings');
    await tester.ensureVisible(find.byKey(const ValueKey('settings-sidebar-reset')));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('settings-sidebar-reset')));
    await settle(tester);
    expect(saved(), isEmpty);
    expect(find.text('Later'), findsNothing);
    final top = tester.state<ScrollableState>(find.descendant(of: find.byKey(const ValueKey('sidebar')), matching: find.byWidgetPredicate((w) => w is Scrollable && w.axisDirection == AxisDirection.down)).first);
    top.position.jumpTo(0);
    await tester.pump();
    expect(find.text('Apps & Windows'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Optimize: the Mirrors, Network and Bluetooth cards', (tester) async {
    w.fake('cachyos-rate-mirrors', 'exit 0');
    w.fake('rate-mirrors', 'exit 0');
    w.fake('pkexec', r'"$@"');
    w.fake('bluetoothctl', 'exit 0');
    w.fake('dig', 'echo ";; Query time: 12 msec"');
    w.fake('systemctl', r"""case "$1" in show) printf 'UnitFileState=enabled\nActiveState=active\nNextElapseUSecRealtime=@1795819962\nLastTriggerUSec=@1794955968\n' ;; esac""");
    w.fake('nmcli', r"""case "$*" in
  "-t -f NAME,UUID,TYPE,DEVICE connection show --active") printf 'Home:u1:802-11-wireless:wlan0\n' ;;
  "-t -g ipv4.ignore-auto-dns,ipv4.dns,802-11-wireless.powersave connection show u1") printf 'no\n\n0\n' ;;
  *"device show wlan0") printf 'IP4.DNS[1]:192.168.1.1\n' ;;
esac""");
    w.writeFile(p.join(w.root, 'etc/pacman.d/mirrorlist'), '# FINISHED AT: 2026-11-17 23:53:15.954687384 +01:00\nServer = https://a.example/\$repo/os/\$arch\n');
    w.writeFile(p.join(w.root, 'etc/pacman.d/cachyos-mirrorlist'), 'Server = https://c.example/\$arch/\$repo\n');
    w.writeFile(p.join(w.root, 'etc/bluetooth/main.conf'), '[General]\n#FastConnectable = false\n[Policy]\n#AutoEnable=true\n');
    w.writeFile(p.join(w.proc, 'sys/net/ipv4/tcp_congestion_control'), 'cubic\n');
    w.writeFile(p.join(w.proc, 'sys/net/ipv4/tcp_available_congestion_control'), 'reno cubic bbr\n');
    w.writeFile(p.join(w.proc, 'sys/net/core/default_qdisc'), 'fq_codel\n');
    await open(tester, 'Hyprland', 900);
    await nav(tester, 'optimize');
    for (final k in ['optimize-mirrors', 'optimize-network', 'mirrors-rank-now', 'mirrors-list-arch', 'net-dns', 'net-bbr', 'net-powersave']) {
      expect(find.byKey(ValueKey(k)), findsOneWidget, reason: k);
    }
    await tester.ensureVisible(find.byKey(const ValueKey('net-dns-test-button')));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('net-dns-test-button')));
    // eight dig runs: under a loaded test run they take a while
    for (var i = 0; i < 40 && find.textContaining('Google 12 ms').evaluate().isEmpty; i++) {
      await settle(tester, 1);
    }
    expect(find.textContaining('Google 12 ms'), findsOneWidget);
    if (shotsDir != null) await saveShot(tester, 'optimize-900');
    await tester.scrollUntilVisible(find.byKey(const ValueKey('bt-FastConnectable')), 200, scrollable: find.descendant(of: find.byKey(const ValueKey('optimize-page')), matching: find.byType(Scrollable)).first);
    expect(find.byKey(const ValueKey('optimize-bluetooth')), findsOneWidget);
    if (shotsDir != null) await saveShot(tester, 'optimize-bluetooth-900');
  });

  for (final width in [900.0, 600.0]) {
    testWidgets('Hyprland at ${width.round()} px: the sidebar, the Power page writes shell.json and sets the profile', (tester) async {
      w.writeFile(shellFile(), jsonEncode({'wallpaper': '/w.jpg', 'idle': {'lock': 180, 'screenOff': 300, 'suspend': 600, 'whilePlaying': false}}));
      await open(tester, 'Hyprland', width);
      final condensed = width < 648;
      // condensed: the sidebar hides behind the toggle and covers the window when shown
      expect(find.byKey(const ValueKey('sidebar')), condensed ? findsNothing : findsOneWidget);
      if (shotsDir != null) await saveShot(tester, 'sidebar-apps-${width.round()}');
      if (condensed) {
        await tester.tap(find.byKey(const ValueKey('nav-toggle')));
        await settle(tester, 2);
        if (shotsDir != null) await saveShot(tester, 'sidebar-open-${width.round()}');
        await tester.tap(find.byKey(const ValueKey('nav-toggle')));
        await settle(tester, 2);
      }
      // the list's filter has the keyboard; on another page Esc must not reach the hidden list:
      // it goes back to Apps (rule 5a) with the filter as it was
      await tester.enterText(find.byKey(const ValueKey('system-filter')), 'firefox');
      await settle(tester, 2);
      await nav(tester, 'power');
      expect(find.byKey(const ValueKey('sidebar')), condensed ? findsNothing : findsOneWidget);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await settle(tester, 2);
      expect(find.byKey(const ValueKey('power-page')), findsNothing);
      expect(tester.widget<TextField>(find.byKey(const ValueKey('system-filter'), skipOffstage: false)).controller!.text, 'firefox');
      await nav(tester, 'power');
      for (final s in ['Power mode', 'Power saving options', 'Extended battery life', 'High performance']) {
        expect(find.text(s), findsOneWidget, reason: s);
      }
      expect(find.text('10 minutes'), findsOneWidget);
      if (shotsDir != null) await saveShot(tester, 'power-hyprland-${width.round()}');

      await tester.tap(find.byKey(const ValueKey('profile-power-saver')));
      await settle(tester);
      expect(File(p.join(w.home, 'profile')).readAsStringSync().trim(), 'power-saver');

      await tester.tap(find.text('10 minutes'));
      await settle(tester, 2);
      await tester.tap(find.text('Never').last);
      await settle(tester);
      final stored = jsonDecode(File(shellFile()).readAsStringSync()) as Map;
      expect(stored['wallpaper'], '/w.jpg');
      expect((stored['idle'] as Map)['suspend'], 0);

      await tester.ensureVisible(find.byKey(const ValueKey('idle-whilePlaying')));
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('idle-whilePlaying')));
      await settle(tester);
      expect(((jsonDecode(File(shellFile()).readAsStringSync()) as Map)['idle'] as Map)['whilePlaying'], isTrue);

      // Ctrl+, the settings; Ctrl+1 back to Apps; Ctrl+2 to Maprisma Apps
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.comma);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await settle(tester);
      expect(find.byKey(const ValueKey('settings-page')), findsOneWidget);
      if (shotsDir != null) await saveShot(tester, 'settings-${width.round()}');
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.digit1);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await settle(tester);
      expect(find.byKey(const ValueKey('settings-page')), findsNothing);
      expect(find.byKey(const ValueKey('system-apps-title')), findsOneWidget);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.digit2);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await settle(tester);
      expect(find.byKey(const ValueKey('apps-title')), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('COSMIC: the Power page shows Power mode and COSMIC Settings link; Settings: F12 and Corners are saved', (tester) async {
    await open(tester, 'COSMIC', 900);
    await nav(tester, 'power');
    expect(find.text('Power mode'), findsOneWidget);
    expect(find.text('This is set in COSMIC Settings'), findsOneWidget);
    expect(find.text('Power saving options'), findsNothing);
    if (shotsDir != null) await saveShot(tester, 'power-cosmic-900');

    await nav(tester, 'settings');
    await tester.tap(find.byKey(const ValueKey('settings-screenshot-key')));
    await settle(tester);
    expect(Settings.load(w.paths).screenshotKey, isFalse);
    await tester.tap(find.text('Like windows'));
    await settle(tester, 2);
    await tester.tap(find.text('Square').last);
    await settle(tester);
    expect(Settings.load(w.paths).corners, 'square');
    expect(tester.takeException(), isNull);
  });

  // Rule 5a: Esc on a side page goes back to Apps; on Apps (the filter has the keyboard) it
  // hides the window as --toggle does; a dialog takes its own Esc first.
  testWidgets('Esc: side page back to Apps, then the window hides; a dialog first', (tester) async {
    final calls = <String>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(const MethodChannel('maprisma-manager/window'), (call) async {
      calls.add(call.method);
      return null;
    });
    addTearDown(() => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(const MethodChannel('maprisma-manager/window'), null));
    await open(tester, 'hyprland', 900);
    await nav(tester, 'power');
    expect(find.byKey(const ValueKey('power-page')), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await settle(tester, 2);
    expect(find.byKey(const ValueKey('power-page')), findsNothing);
    expect(calls, isNot(contains('hide')));
    showDialog<void>(context: tester.element(find.byKey(const ValueKey('sidebar'))), builder: (_) => const AlertDialog(content: Text('a dialog')));
    await settle(tester, 2);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await settle(tester, 2);
    expect(find.text('a dialog'), findsNothing);
    expect(calls, isNot(contains('hide')));
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await settle(tester, 2);
    expect(calls, contains('hide'));
  });

  testWidgets('header legend button opens and closes Navigation & sidebar legend', (tester) async {
    await open(tester, 'Hyprland', 900);
    expect(find.byKey(const ValueKey('nav-legend')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('nav-legend')));
    await settle(tester, 2);
    expect(find.byKey(const ValueKey('sidebar-legend-dialog')), findsOneWidget);
    expect(find.text('Drag groups & pages'), findsOneWidget);
    expect(find.text('Pinned pages'), findsOneWidget);
    await tester.tap(find.text('Close'));
    await settle(tester, 2);
    expect(find.byKey(const ValueKey('sidebar-legend-dialog')), findsNothing);
  });
}

final class _Failed {
  _Failed(this.error);
  final Object error;
}
