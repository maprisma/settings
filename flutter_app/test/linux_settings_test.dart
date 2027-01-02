import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maprisma_manager/app.dart';
import 'package:maprisma_manager/jobs_model.dart';
import 'package:maprisma_manager/theme_effects.dart';
import 'package:maprisma_manager_core/maprisma_manager_core.dart';

void main() {
  setUp(() => configureLanguage('en'));
  Future<List<(String, Map<String, dynamic>)>> open(
    WidgetTester tester,
    String page,
  ) async {
    final calls = <(String, Map<String, dynamic>)>[];
    Future<Map<String, dynamic>> core(
      String method, [
      Map<String, dynamic> args = const {},
    ]) async {
      calls.add((method, args));
      return switch (method) {
        'settings.get' => {'language': 'en'},
        'apps.list' => {
          'desktop': 'hyprland',
          'apps': [
            {
              'id': 'mail',
              'name': 'Maprisma Mail',
              'state': 'installed',
              'kind': 'flutter',
              'running': 1,
              'open': true,
              'bar': {'has': false},
              'repos': [],
              'sources': {'inputs': []},
              'updates': {
                'releaseNew': {
                  'tag': 'v1.2.3',
                  'installed': '1.2.2',
                  'installable': true,
                },
              },
            },
          ],
        },
        'system_apps.list' => {'apps': []},
        'plugins.list' => {
          'items': [
            {
              'key': 'omarchy_plugin:demo',
              'kind': 'omarchy_plugin',
              'section': 'omarchy',
              'id': 'demo',
              'name': 'Demo',
              'source': 'user',
              'actions': ['update'],
            },
          ],
        },
        'plugins.check_updates' => {
          'updates': ['omarchy_plugin:demo'],
          'unavailable': [],
        },
        'jobs.start' => {'id': 'test', 'state': 'running', 'phase': 'prepare'},
        'jobs.get' => {
          'id': 'test',
          'state': 'succeeded',
          'result': {'ok': true},
          'finished': true,
        },
        'jobs.log' => {'finished': true, 'text': ''},
        'theme.list' => {
          'themes': [
            {'name': 'Cloud', 'slug': 'cloud', 'current': true},
          ],
        },
        'theme.wallpapers.list' => {
          'current': true,
          'wallpapers': [
            for (final name in ['mountain', 'forest', 'coast'])
              {
                'name': name,
                'path': '/nonexistent/$name.png',
                'hidden': name == 'forest',
              },
          ],
        },
        _ => {},
      };
    }

    tester.view.physicalSize = const Size(1024, 840);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final jobs = JobsModel(core);
    addTearDown(jobs.dispose);
    await tester.pumpWidget(
      ManagerApp(
        core: core,
        jobs: jobs,
        page: page,
        checkOnStart: false,
        relook: null,
      ),
    );
    await tester.pumpAndSettle();
    return calls;
  }

  testWidgets(
    'Mail update asks before stopping a running app, then queues the release without launching Mail',
    (tester) async {
      final calls = await open(tester, 'apps');
      final update = find.byKey(const ValueKey('update-row-mail'));
      await tester.tap(update);
      await tester.pumpAndSettle();
      expect(find.text('Stop and update Maprisma Mail?'), findsOneWidget);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(
        calls.where((c) => c.$1 == 'jobs.start' || c.$1 == 'apps.open'),
        isEmpty,
      );
      await tester.tap(update);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Stop and update'));
      await tester.pumpAndSettle();
      expect(calls.where((c) => c.$1 == 'apps.open'), isEmpty);
      expect(calls.singleWhere((c) => c.$1 == 'jobs.start').$2, {
        'app': 'mail',
        'kind': 'release',
        'options': {'tag': 'v1.2.3', 'confirm_running': true},
      });
    },
  );
  testWidgets('Plugin update is confirmed before running Omarchy', (
    tester,
  ) async {
    final calls = await open(tester, 'plugins');
    await tester.tap(find.byTooltip('Check Omarchy plugins for updates'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Update available'));
    await tester.pumpAndSettle();
    expect(calls.where((c) => c.$1 == 'plugins.act'), isEmpty);
    await tester.tap(find.text('Update'));
    await tester.pumpAndSettle();
    expect(calls.singleWhere((c) => c.$1 == 'plugins.act').$2, {
      'key': 'omarchy_plugin:demo',
      'action': 'update',
    });
  });
  testWidgets(
    'Wallpaper filters hidden images and applies only the selected path',
    (tester) async {
      final calls = await open(tester, 'wallpaper');
      expect(find.text('forest'), findsNothing);
      await tester.tap(find.byTooltip('Show hidden wallpapers'));
      await tester.pumpAndSettle();
      expect(find.text('forest'), findsOneWidget);
      await tester.enterText(
        find.byType(TextField).hitTestable().first,
        'coast',
      );
      await tester.pumpAndSettle();
      expect(find.text('mountain'), findsNothing);
      await tester.tap(find.byTooltip('Set wallpaper'));
      await tester.pumpAndSettle();
      expect(calls.singleWhere((c) => c.$1 == 'theme.set_wallpaper').$2, {
        'slug': 'cloud',
        'path': '/nonexistent/coast.png',
      });
    },
  );

  testWidgets(
    'Theme effects validate color input and cancel without changing stored values',
    (tester) async {
      final data = {
        'name': 'Summer',
        'in_use': false,
        'look': {'text_color': '#333333'},
        'caps': ['mono_font', 'blur'],
        'fonts': {
          'mono_font': ['Example'],
        },
        'text_color': {'theme': '#ffffff', 'background': '#111111'},
      };
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (ctx) => TextButton(
                onPressed: () => showDialog<Map<String, dynamic>>(
                  context: ctx,
                  builder: (_) => ThemeEffects(data: data),
                ),
                child: const Text('Edit'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Edit'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), 'abc');
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<FilledButton>(find.widgetWithText(FilledButton, 'Save'))
            .onPressed,
        isNull,
      );
      await tester.tap(find.text('Reset'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect((data['look'] as Map)['text_color'], '#333333');
    },
  );
}
