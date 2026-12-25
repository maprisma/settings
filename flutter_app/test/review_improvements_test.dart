import 'dart:async';
import 'dart:io';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maprisma_manager/app.dart';
import 'package:maprisma_manager/core_call.dart';
import 'package:maprisma_manager/home.dart';
import 'package:maprisma_manager/jobs_model.dart';
import 'package:maprisma_manager/shortcuts_page.dart';
import 'package:maprisma_manager/theme.dart';
import 'package:maprisma_manager_core/maprisma_manager_core.dart';
import 'package:path/path.dart' as p;

import '../../packages/maprisma_manager_core/test/fakes.dart';
import '../../packages/maprisma_manager_core/test/support.dart';

const _dark = {'background': '#1a2234', 'foreground': '#cdd6ee', 'accent': '#4dd6c8', 'muted': '#a0a9c0'};
const _light = {'background': '#eff1f5', 'foreground': '#4c4f69', 'accent': '#1e66f5', 'green': '#a6e3a1', 'orange': '#fab387', 'yellow': '#f9e2af', 'red': '#f38ba8'};

class _Failed {
  _Failed(this.error);
  final Object error;
}

void main() {
  tearDown(() => configureLanguage('en'));

  group('WCAG contrast for MarkColors and onError', () {
    test('light and dark themes guarantee >= 4.5:1 contrast for MarkColors and WCAG onError', () {
      for (final (label, brightness, palette, skin) in [
        ('light pastel', Brightness.light, _light, 'native'),
        ('dark', Brightness.dark, _dark, 'native'),
        ('light default empty', Brightness.light, const <String, dynamic>{}, 'native'),
        ('dark default empty', Brightness.dark, const <String, dynamic>{}, 'native'),
        ('synthwave skin over light', Brightness.light, _light, 'synthwave'),
      ]) {
        final theme = appTheme(brightness, palette, 12, skin: skin);
        final marks = theme.extension<MarkColors>()!;
        final surface = theme.colorScheme.surface;
        final container = theme.colorScheme.surfaceContainer;

        for (final (name, color) in [
          ('running', marks.running),
          ('update', marks.update),
          ('fresh', marks.fresh),
          ('error', marks.error),
        ]) {
          expect(
            contrastRatio(color, surface),
            greaterThanOrEqualTo(4.5),
            reason: '$label $name vs surface',
          );
          expect(
            contrastRatio(color, container),
            greaterThanOrEqualTo(4.5),
            reason: '$label $name vs surfaceContainer',
          );
        }

        final err = theme.colorScheme.error;
        final expectedOnError = err.computeLuminance() > 0.179 ? Colors.black : Colors.white;
        expect(theme.colorScheme.onError, expectedOnError, reason: '$label onError');
      }
    });
  });

  group('Sidebar separator normalization', () {
    test('normalizeSeparators removes leading, trailing, and consecutive separators', () {
      expect(
        ManagerHomeState.normalizeSeparators(['-', '-', 'systemApps', '-', '-', 'apps', '-']),
        ['systemApps', '-', 'apps'],
      );
      expect(ManagerHomeState.normalizeSeparators(['-', '-']), isEmpty);
      expect(
        ManagerHomeState.mergeOrder(['-', 'settings', '-', '-', 'power', '-']).first,
        isNot('-'),
      );
      expect(
        ManagerHomeState.mergeOrder(['-', 'settings', '-', '-', 'power', '-']).last,
        isNot('-'),
      );
    });
  });

  group('Power-user UI flows & fixes', () {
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

    testWidgets('ShortcutDialog.isCapturing blocks F12 screenshot handler and captures F12', (tester) async {
      tester.view.physicalSize = const Size(1180, 1000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      final shotDir = p.join(w.dir, 'shots');
      final core = w.core(desktop: 'Hyprland', extra: {'XDG_DATA_DIRS': p.join(w.home, '.local/share')});
      final jobs = JobsModel(call(core), every: const Duration(milliseconds: 200));
      addTearDown(jobs.dispose);

      await tester.pumpWidget(ManagerApp(
        core: call(core),
        look: const {'colors': _dark},
        checkOnStart: false,
        relook: null,
        jobs: jobs,
        screenshots: shotDir,
        page: 'shortcuts',
      ));
      await settle(tester, 8);
      expect(ShortcutDialog.isCapturing, isFalse);

      // Open New shortcut dialog and turn on Record key.
      await tester.tap(find.byKey(const ValueKey('shortcuts-new')));
      await settle(tester, 4);
      expect(find.byKey(const ValueKey('shortcut-dialog-box')), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('shortcut-record-btn')));
      await settle(tester, 2);
      expect(ShortcutDialog.isCapturing, isTrue);

      // Press F12 while capturing: must NOT open Screenshot saved dialog or save a PNG.
      await tester.sendKeyEvent(LogicalKeyboardKey.f12);
      await settle(tester, 4);
      expect(find.text('Screenshot saved'), findsNothing);
      expect(Directory(shotDir).existsSync(), isFalse);
      // F12 was captured as the key in the shortcut dialog.
      expect(find.descendant(of: find.byKey(const ValueKey('shortcut-capture-box')), matching: find.text('F12')), findsOneWidget);

      // Closing dialog via Esc resets ShortcutDialog.isCapturing.
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await settle(tester, 3);
      expect(find.byKey(const ValueKey('shortcut-dialog-box')), findsNothing);
      expect(ShortcutDialog.isCapturing, isFalse);
      expect(tester.takeException(), isNull);
    });

    testWidgets('Ctrl+K Quick Search jumps to sections by keyword (e.g. BBR -> Optimize)', (tester) async {
      tester.view.physicalSize = const Size(1180, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      final core = w.core(desktop: 'Hyprland');
      final jobs = JobsModel(call(core), every: const Duration(milliseconds: 200));
      addTearDown(jobs.dispose);

      await tester.pumpWidget(ManagerApp(
        core: call(core),
        look: const {'colors': _dark},
        checkOnStart: false,
        relook: null,
        jobs: jobs,
      ));
      await settle(tester, 6);

      // Open Quick Search via Ctrl+K.
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyK);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await settle(tester, 3);
      expect(find.byKey(const ValueKey('quick-search-dialog')), findsOneWidget);

      // Type "BBR" -> Optimize matches -> press Enter to jump straight there.
      await tester.enterText(find.byKey(const ValueKey('quick-search-field')), 'BBR');
      await settle(tester, 2);
      expect(find.byKey(const ValueKey('quick-search-item-optimize')), findsOneWidget);
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await settle(tester, 6);
      expect(find.byKey(const ValueKey('quick-search-dialog')), findsNothing);
      expect(find.byKey(const ValueKey('optimize-page')), findsOneWidget);

      // Also opens from sidebar button and jumps to Shortcuts via HDR/hotkeys.
      await tester.tap(find.byKey(const ValueKey('nav-quick-search')));
      await settle(tester, 3);
      expect(find.byKey(const ValueKey('quick-search-dialog')), findsOneWidget);
      await tester.enterText(find.byKey(const ValueKey('quick-search-field')), 'HDR');
      await settle(tester, 2);
      await tester.tap(find.byKey(const ValueKey('quick-search-item-displays')));
      await settle(tester, 6);
      expect(find.byKey(const ValueKey('displays-page')), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('Theme page search (Ctrl+F) and Favorites filter chip narrow themes', (tester) async {
      tester.view.physicalSize = const Size(1180, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      Future<Map<String, dynamic>> fakeCore(String method, [Map<String, dynamic> params = const {}]) async {
        switch (method) {
          case 'theme.list':
            return {
              'themes': [
                {'slug': 'nord', 'name': 'Nord', 'mode': 'dark', 'current': true, 'favorite': true, 'colors': const {}},
                {'slug': 'latte', 'name': 'Catppuccin Latte', 'mode': 'light', 'current': false, 'favorite': false, 'colors': const {}},
                {'slug': 'gruvbox', 'name': 'Gruvbox Dark', 'mode': 'dark', 'current': false, 'favorite': true, 'colors': const {}},
              ],
              'settings': const {'preview_flip_3d': false, 'preview_big_auto_rotate': false},
            };
          case 'apps.list':
            return {'apps': <Map<String, dynamic>>[], 'desktop': 'hyprland'};
          case 'system_apps.list':
            return {'apps': <Map<String, dynamic>>[], 'updates': const {}};
          default:
            return {};
        }
      }

      final jobs = JobsModel(fakeCore, every: const Duration(milliseconds: 200));
      addTearDown(jobs.dispose);
      await tester.pumpWidget(ManagerApp(
        core: fakeCore,
        look: const {'colors': _dark},
        checkOnStart: false,
        relook: null,
        jobs: jobs,
        page: 'theme',
      ));
      await settle(tester, 5);

      expect(find.byKey(const ValueKey('theme-nord')), findsOneWidget);
      expect(find.byKey(const ValueKey('theme-latte')), findsOneWidget);
      expect(find.byKey(const ValueKey('theme-gruvbox')), findsOneWidget);

      // Toggle Favorites chip -> hides non-favorite Latte.
      await tester.tap(find.byKey(const ValueKey('theme-favorites-chip')));
      await settle(tester, 2);
      expect(find.byKey(const ValueKey('theme-nord')), findsOneWidget);
      expect(find.byKey(const ValueKey('theme-gruvbox')), findsOneWidget);
      expect(find.byKey(const ValueKey('theme-latte')), findsNothing);

      // Ctrl+F focuses Theme search; entering "gruv" narrows to Gruvbox.
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyF);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await settle(tester, 2);
      final field = tester.widget<TextField>(find.byKey(const ValueKey('theme-search')));
      expect(field.focusNode!.hasFocus, isTrue);

      await tester.enterText(find.byKey(const ValueKey('theme-search')), 'gruv');
      await settle(tester, 2);
      expect(find.byKey(const ValueKey('theme-gruvbox')), findsOneWidget);
      expect(find.byKey(const ValueKey('theme-nord')), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('Shortcuts Conflicts pill filters collisions & Copy cheat sheet copies Markdown', (tester) async {
      tester.view.physicalSize = const Size(1180, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      String? copiedText;
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'Clipboard.setData') {
          copiedText = (call.arguments as Map)['text'] as String?;
        }
        return null;
      });
      addTearDown(() => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, null));

      Future<Map<String, dynamic>> fakeCore(String method, [Map<String, dynamic> params = const {}]) async {
        if (method == 'native.get') {
          return {'name': null, 'links': <Map<String, dynamic>>[]};
        }
        if (method == 'shortcuts.get') {
          return {
            'desktop': 'hyprland',
            'backend': 'hyprland',
            'liveOk': true,
            'canUndo': false,
            'keycodeMap': const <String, String>{},
            'items': [
              {
                'id': 'a1',
                'entry_type': 'custom',
                'category': 'apps',
                'description': 'Terminal One',
                'combo': {'mods': ['SUPER'], 'key': 'Return'},
                'action_kind': 'command',
                'action_value': 'ghostty',
                'summary': 'ghostty',
                'can_rebind': true,
              },
              {
                'id': 'a2',
                'entry_type': 'omarchy',
                'is_original': true,
                'category': 'apps',
                'description': 'Terminal Two',
                'combo': {'mods': ['SUPER'], 'key': 'Return'},
                'action_kind': 'command',
                'action_value': 'kitty',
                'summary': 'kitty',
                'can_rebind': true,
              },
              {
                'id': 'w1',
                'entry_type': 'omarchy',
                'is_original': true,
                'category': 'windows',
                'description': 'Close window',
                'combo': {'mods': ['SUPER'], 'key': 'Q'},
                'action_kind': 'omarchy_expr',
                'action_value': 'hl.dsp.window.close()',
                'summary': 'window.close()',
                'can_rebind': true,
              },
            ],
          };
        }
        return {};
      }

      await tester.pumpWidget(MaterialApp(
        theme: appTheme(Brightness.dark, _dark, 12),
        home: Scaffold(body: ShortcutsPage(core: fakeCore)),
      ));
      await settle(tester, 5);

      // Conflicts pill shows count (2).
      expect(find.text('Conflicts (2)'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('shortcuts-filter-conflicts')));
      await settle(tester, 2);
      expect(find.text('Terminal One'), findsOneWidget);
      expect(find.text('Terminal Two'), findsOneWidget);
      expect(find.text('Close window'), findsNothing);

      // Copy cheat sheet copies a Markdown table and shows toast feedback.
      await tester.tap(find.byKey(const ValueKey('shortcuts-copy-cheatsheet')));
      await settle(tester, 2);
      expect(copiedText, isNotNull);
      expect(copiedText, contains('| Category | Shortcut | Description | Action |'));
      expect(copiedText, contains('Terminal One'));
      expect(copiedText, contains('Close window'));
      expect(find.text('Shortcut cheat sheet copied to clipboard.'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('Global F5 / Ctrl+R refreshes active page and Esc/Ctrl+B on Bar returns to Apps', (tester) async {
      tester.view.physicalSize = const Size(1180, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      var powerLoads = 0;
      Future<Map<String, dynamic>> fakeCore(String method, [Map<String, dynamic> params = const {}]) async {
        switch (method) {
          case 'power.get':
            powerLoads++;
            return {'profiles': {'available': false}, 'idle': null, 'native': null};
          case 'bar.get':
            return {'kind': 'maprismaBar', 'panel': 'bar', 'revision': '1', 'areas': {'left': [], 'center': [], 'right': []}, 'out': []};
          case 'apps.list':
            return {'apps': <Map<String, dynamic>>[], 'desktop': 'hyprland'};
          case 'system_apps.list':
            return {'apps': <Map<String, dynamic>>[], 'updates': const {}};
          default:
            return {};
        }
      }

      final jobs = JobsModel(fakeCore, every: const Duration(milliseconds: 200));
      addTearDown(jobs.dispose);
      await tester.pumpWidget(ManagerApp(
        core: fakeCore,
        look: const {'colors': _dark},
        checkOnStart: false,
        relook: null,
        jobs: jobs,
        page: 'power',
      ));
      await settle(tester, 5);
      final initialLoads = powerLoads;
      expect(initialLoads, greaterThanOrEqualTo(1));

      // F5 refreshes the open Power page.
      await tester.sendKeyEvent(LogicalKeyboardKey.f5);
      await settle(tester, 3);
      expect(powerLoads, initialLoads + 1);

      // Ctrl+R also refreshes the open Power page.
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyR);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await settle(tester, 3);
      expect(powerLoads, initialLoads + 2);

      // Ctrl+B opens Bar; Ctrl+B again returns to Section.systemApps (Apps).
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyB);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await settle(tester, 3);
      expect(find.byKey(const ValueKey('bar-page')), findsOneWidget);

      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyB);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await settle(tester, 3);
      expect(find.byKey(const ValueKey('bar-page')), findsNothing);
      expect(find.byKey(const ValueKey('system-apps-title')), findsOneWidget);

      // Right-click on Settings (last item) disables "Add a separator below".
      final list = tester.state<ScrollableState>(
        find.descendant(of: find.byKey(const ValueKey('sidebar')), matching: find.byWidgetPredicate((w) => w is Scrollable && w.axisDirection == AxisDirection.down)).first,
      );
      list.position.jumpTo(list.position.maxScrollExtent);
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('nav-settings')), buttons: kSecondaryButton);
      await settle(tester, 2);
      final addItem = tester.widget<PopupMenuItem<String>>(find.byKey(const ValueKey('nav-menu-add')));
      expect(addItem.enabled, isFalse);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await settle(tester, 2);
      expect(tester.takeException(), isNull);
    });

    testWidgets('Apps menu offers App actions submenu (Private Window) and Add shortcut submenu', (tester) async {
      tester.view.physicalSize = const Size(1180, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      Map<String, dynamic>? openedParams;
      Future<Map<String, dynamic>> fakeCore(String method, [Map<String, dynamic> params = const {}]) async {
        switch (method) {
          case 'apps.list':
            return {'apps': <Map<String, dynamic>>[], 'desktop': 'hyprland'};
          case 'system_apps.list':
            return {
              'apps': [
                {
                  'id': 'pacman:firefox.desktop',
                  'desktopId': 'firefox.desktop',
                  'desktopPath': '/usr/share/applications/firefox.desktop',
                  'name': 'Firefox',
                  'source': 'pacman',
                  'canOpen': true,
                  'exec': 'firefox %u',
                  'actions': [
                    {'id': 'new-window', 'name': 'Open a New Window'},
                    {'id': 'new-private-window', 'name': 'Open a New Private Window'},
                  ],
                },
              ],
            };
          case 'system_apps.open':
            openedParams = Map<String, dynamic>.from(params);
            return {'ok': true};
          case 'shortcuts.get':
            return {'backend': 'hyprland', 'items': const <Map<String, dynamic>>[], 'keycodeMap': const <String, String>{}};
          case 'shortcuts.targets':
            return {
              'apps': [
                {
                  'name': 'Firefox',
                  'desktop_id': 'firefox.desktop',
                  'desktop_path': '/usr/share/applications/firefox.desktop',
                  'action_kind': 'launch',
                  'action_value': '/usr/share/applications/firefox.desktop',
                  'actions': [
                    {
                      'id': 'new-window',
                      'name': 'Open a New Window',
                      'action_kind': 'launch',
                      'action_value': '/usr/share/applications/firefox.desktop:new-window',
                    },
                    {
                      'id': 'new-private-window',
                      'name': 'Open a New Private Window',
                      'action_kind': 'launch',
                      'action_value': '/usr/share/applications/firefox.desktop:new-private-window',
                    },
                  ],
                },
              ],
              'builtins': const <Map<String, dynamic>>[],
            };
          default:
            return {};
        }
      }

      final jobs = JobsModel(fakeCore, every: const Duration(milliseconds: 200));
      addTearDown(jobs.dispose);
      await tester.pumpWidget(ManagerApp(
        core: fakeCore,
        look: const {'colors': _dark},
        checkOnStart: false,
        relook: null,
        jobs: jobs,
      ));
      await settle(tester, 6);

      // Open Firefox ⋮ menu -> App actions submenu -> Open a New Private Window.
      await tester.tap(find.byTooltip('App actions'));
      await settle(tester, 3);
      expect(find.text('App actions'), findsOneWidget);
      expect(find.text('Add shortcut'), findsOneWidget);

      await tester.tap(find.text('App actions'));
      await settle(tester, 3);
      expect(find.text('Open a New Private Window'), findsOneWidget);
      await tester.tap(find.text('Open a New Private Window'));
      await settle(tester, 3);
      expect(openedParams, {'id': 'pacman:firefox.desktop', 'action': 'new-private-window'});

      // Open Firefox ⋮ menu -> Add shortcut submenu -> Open a New Private Window -> opens ShortcutDialog pre-filled.
      await tester.tap(find.byTooltip('App actions'));
      await settle(tester, 3);
      await tester.tap(find.text('Add shortcut'));
      await settle(tester, 3);
      expect(find.text('Open Firefox'), findsOneWidget);
      expect(find.text('Open a New Private Window'), findsOneWidget);
      await tester.tap(find.text('Open a New Private Window'));
      await settle(tester, 5);
      expect(find.byKey(const ValueKey('shortcut-dialog-box')), findsOneWidget);
      expect(find.text('Open a New Private Window'), findsWidgets);

      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await settle(tester, 3);
      expect(tester.takeException(), isNull);
    });
  }, skip: Platform.isWindows ? 'Requires POSIX shell, chmod and symlinks' : false);
}
