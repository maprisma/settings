import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maprisma_manager/app.dart';
import 'package:maprisma_manager/core_call.dart';
import 'package:maprisma_manager/home.dart';
import 'package:maprisma_manager/jobs_model.dart';
import 'package:maprisma_manager/shortcuts_page.dart' show shortcutsForApp;
import 'package:maprisma_manager_core/maprisma_manager_core.dart';
import 'package:path/path.dart' as p;

import '../../packages/maprisma_manager_core/test/fakes.dart';
import '../../packages/maprisma_manager_core/test/support.dart';

const _dark = {'background': '#1a2234', 'foreground': '#cdd6ee', 'accent': '#4dd6c8', 'muted': '#a0a9c0'};

class _Failed {
  _Failed(this.error);
  final Object error;
}

void main() {
  test('sectionNamed resolves shortcuts and aliases', () {
    expect(ManagerHomeState.sectionNamed('shortcuts'), Section.shortcuts);
    expect(ManagerHomeState.sectionNamed('keybindings'), Section.shortcuts);
    expect(ManagerHomeState.sectionNamed('hotkeys'), Section.shortcuts);
    expect(ManagerHomeState.sectionNamed('keys'), Section.shortcuts);
  });
  group('Linux desktop', _desktopTests,
      skip: Platform.isWindows ? 'Requires POSIX shell, chmod and symlinks' : false);
}

void _desktopTests() {
  late World w;

  setUp(() {
    configureLanguage('en');
    w = World.create();
    fakePactl(w);
    fakeHypr(w);
    fakeNmcli(w);
    fakeNetTools(w);
    fakeBluetoothctl(w);
    fakeSystem(w);
    w.writeFile(p.join(w.home, '.config/hypr/hypr-user.lua'), '-- user\n');
    w.writeFile(p.join(w.home, 'hypr-binds.txt'), '''
bind
\tlocked: 0
\tmouse: 0
\tmodmask: 64
\tsubmap:
\tkey: Return
\tkeycode: 0
\tdescription: Terminal
\tdispatcher: exec
\targ: ghostty
''');
    w.fake('hyprctl', r'''
echo "$*" >> "$HOME/hyprctl.log"
case "$1" in
  binds) /bin/cat "$HOME/hypr-binds.txt" ;;
  configerrors) echo "" ;;
  submap) echo "default" ;;
  reload|dispatch|eval) echo "ok" ;;
  monitors) echo "[]" ;;
  *) echo "{}" ;;
esac
''');
    w.fake('cosmic-settings', r'echo "$*" >> "$HOME/cosmic.log"');
    w.fake('systemsettings', r'echo "$*" >> "$HOME/kde.log"');
    w.fake('setsid', r'exec "$@"');
  });

  tearDown(() => w.dispose());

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
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
      await tester.pump(const Duration(milliseconds: 150));
    }
  }

  Future<CoreService> openApp(WidgetTester tester, String desktop, {String? page, CoreCall Function(CoreCall)? wrap}) async {
    tester.view.physicalSize = const Size(1180, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final core = w.core(desktop: desktop, extra: {'XDG_DATA_DIRS': p.join(w.home, '.local/share'), 'XDG_SESSION_TYPE': 'wayland'});
    final jobs = JobsModel(call(core), every: const Duration(milliseconds: 200));
    addTearDown(jobs.dispose);
    await tester.pumpWidget(ManagerApp(
      core: wrap == null ? call(core) : wrap(call(core)),
      look: const {'colors': _dark},
      checkOnStart: false,
      relook: null,
      jobs: jobs,
      page: page,
    ));
    await settle(tester, 10);
    return core;
  }

  testWidgets('Hyprland: lists subcategory cards, adds Maprisma app shortcut, tests it, neutral delete, resizes dialog', (tester) async {
    w.install('settings');
    w.install('launcher');
    final core = await openApp(tester, 'Hyprland', page: 'shortcuts');

    expect(find.byKey(const ValueKey('shortcuts-page')), findsOneWidget);
    expect(find.byKey(const ValueKey('shortcuts-new')), findsOneWidget);
    expect(find.byKey(const ValueKey('shortcuts-group-apps')), findsOneWidget);
    expect(find.text('Terminal'), findsOneWidget);

    // Open New shortcut dialog.
    await tester.tap(find.byKey(const ValueKey('shortcuts-new')));
    await settle(tester, 6);
    expect(find.byKey(const ValueKey('shortcut-dialog-box')), findsOneWidget);

    // Resize dialog via corner grip and verify shortcut_dialog_size is saved.
    final beforeSize = tester.getSize(find.byKey(const ValueKey('shortcut-dialog-box')));
    final grip = find.byKey(const ValueKey('shortcut-dialog-resize-grip'));
    expect(grip, findsOneWidget);
    await tester.drag(grip, const Offset(80, 50));
    await settle(tester, 4);
    final afterSize = tester.getSize(find.byKey(const ValueKey('shortcut-dialog-box')));
    expect(afterSize.width, greaterThan(beforeSize.width));
    final savedSettings = await tester.runAsync(() => core.call('settings.get'));
    expect(savedSettings!['shortcut_dialog_size'], isA<List>());

    // Switch to Application target tab and verify installed Maprisma apps appear.
    await tester.tap(find.text('Application'));
    await settle(tester, 4);
    expect(find.text('Maprisma Settings'), findsWidgets);
    expect(find.text('Maprisma Launcher'), findsWidgets);

    // Pick Maprisma Launcher.
    await tester.ensureVisible(find.text('Maprisma Launcher').last);
    await tester.tap(find.text('Maprisma Launcher').last);
    await settle(tester, 2);

    // Pick key 'L' in the A-Z key grid.
    await tester.ensureVisible(find.text('L').last);
    await tester.tap(find.text('L').last);
    await settle(tester, 2);

    // Click Test in dialog -> verifies Hyprland 0.56 hl.dsp.exec_cmd dispatch.
    await tester.ensureVisible(find.byKey(const ValueKey('shortcut-test-btn')));
    await tester.tap(find.byKey(const ValueKey('shortcut-test-btn')));
    await settle(tester, 4);
    final logAfterTest = File(p.join(w.home, 'hyprctl.log')).readAsStringSync();
    expect(logAfterTest, contains('dispatch hl.dsp.exec_cmd('));
    expect(logAfterTest, contains('maprisma-launcher'));

    // Click Assign -> saves shortcut and closes dialog.
    await tester.ensureVisible(find.byKey(const ValueKey('shortcut-apply-btn')));
    await tester.tap(find.byKey(const ValueKey('shortcut-apply-btn')));
    await settle(tester, 8);
    expect(find.byKey(const ValueKey('shortcut-dialog-box')), findsNothing);
    expect(find.text('Maprisma Launcher'), findsWidgets);

    // Delete icon on custom shortcut is neutral (not error/red).
    final deleteFinder = find.byIcon(Icons.delete_outline);
    expect(deleteFinder, findsAtLeastNWidgets(1));
    final iconButton = tester.widget<IconButton>(find.ancestor(of: deleteFinder.first, matching: find.byType(IconButton)));
    expect(iconButton.color, isNull);

    expect(tester.takeException(), isNull);
  });

  testWidgets('a change failing with an unexpected error (not a ServiceError) does not leave the page busy', (tester) async {
    await openApp(
      tester,
      'Hyprland',
      page: 'shortcuts',
      wrap: (inner) => (m, [params = const {}]) {
        if (m == 'shortcuts.disable') throw const FileSystemException('disk gone');
        return inner(m, params);
      },
    );
    bool newEnabled() => tester.widget<ButtonStyleButton>(find.byKey(const ValueKey('shortcuts-new'))).onPressed != null;
    expect(newEnabled(), isTrue);

    final disable = find.byTooltip('Disable shortcut');
    expect(disable, findsAtLeastNWidgets(1));
    await tester.ensureVisible(disable.first);
    final uncaught = <Object>[];
    await runZonedGuarded(() => tester.tap(disable.first), (e, _) => uncaught.add(e));
    await settle(tester, 4);

    expect(uncaught, [isA<FileSystemException>()]); // still goes on to the app's error handlers
    expect(newEnabled(), isTrue); // busy was reset: the page's buttons work again
    expect(tester.widget<IconButton>(find.ancestor(of: disable.first, matching: find.byType(IconButton)).first).onPressed, isNotNull);
  });

  testWidgets('COSMIC: Shortcuts page shows native link above its own list', (tester) async {
    await openApp(tester, 'COSMIC', page: 'shortcuts');
    expect(find.text('This is set in COSMIC Settings'), findsOneWidget);
    expect(find.byKey(const ValueKey('native-open-0')), findsOneWidget);
    // The list works on this desktop too (KDE / COSMIC backends of shortcuts.get).
    expect(find.byKey(const ValueKey('shortcuts-search')), findsOneWidget);
    expect(find.text('Hyprland is not reachable'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('KDE: Shortcuts page shows native link above its own list', (tester) async {
    await openApp(tester, 'KDE', page: 'shortcuts');
    expect(find.text('This is set in System Settings'), findsOneWidget);
    expect(find.byKey(const ValueKey('native-open-0')), findsOneWidget);
    // The list works on this desktop too (KDE / COSMIC backends of shortcuts.get).
    expect(find.byKey(const ValueKey('shortcuts-search')), findsOneWidget);
    expect(find.text('Hyprland is not reachable'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  test('shortcutsForApp matches executable position, launch binaries, and excludes settings --page', () {
    final items = [
      {
        'id': 's1',
        'entry_type': 'custom',
        'action_kind': 'command',
        'action_value': 'uwsm-app -t service -- /usr/bin/maprisma-settings',
        'combo': {'mods': ['SUPER'], 'key': 'S'},
      },
      {
        'id': 's2',
        'entry_type': 'custom',
        'action_kind': 'command',
        'action_value': '/usr/bin/maprisma-settings --page displays',
        'combo': {'mods': ['SUPER', 'SHIFT'], 'key': 'D'},
      },
      {
        'id': 'echo',
        'entry_type': 'custom',
        'category': 'apps',
        'description': 'Maprisma Settings',
        'action_kind': 'command',
        'action_value': 'echo maprisma-settings',
        'combo': {'mods': ['SUPER'], 'key': 'E'},
      },
      {
        'id': 'env_u',
        'entry_type': 'custom',
        'action_kind': 'command',
        'action_value': 'env -u maprisma-settings echo hi',
        'combo': {'mods': ['SUPER'], 'key': 'U'},
      },
      {
        'id': 'bin_launch',
        'entry_type': 'custom',
        'action_kind': 'launch',
        'action_value': '/home/uwe/Applications/Maprisma-Radio-1.0.AppImage',
        'combo': {'mods': ['SUPER'], 'key': 'R'},
      },
    ];
    final settingsApp = {
      'id': 'settings',
      'name': 'Maprisma Settings',
      'program': '/usr/bin/maprisma-settings',
    };
    expect(
      shortcutsForApp(items, settingsApp, isMaprisma: true).map((e) => e['id']).toList(),
      ['s1'],
    );
    final radioApp = {
      'id': 'radio',
      'name': 'Maprisma Radio',
      'file': '/home/uwe/Applications/Maprisma-Radio-1.0.AppImage',
    };
    expect(
      shortcutsForApp(items, radioApp, isMaprisma: true).map((e) => e['id']).toList(),
      ['bin_launch'],
    );
  });
}
