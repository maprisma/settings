import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maprisma_manager/animations_card.dart';
import 'package:maprisma_manager/apps_page.dart';
import 'package:maprisma_manager/backend.dart' show ServiceError;
import 'package:maprisma_manager/displays_page.dart';
import 'package:maprisma_manager/effects_card.dart';
import 'package:maprisma_manager/jobs_model.dart';

void main() {
  testWidgets('AnimationsCard shows interactive animation previews when animations.get is unavailable', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ListView(
            children: [
              AnimationsCard(
                core: (method, [params = const {}]) async => throw ServiceError('unavailable', 'KDE'),
              ),
            ],
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('anim-preview-card')), findsOneWidget);
    expect(find.byKey(const ValueKey('anim-preview-popin')), findsOneWidget);
    expect(find.byKey(const ValueKey('anim-preview-slide')), findsOneWidget);
    expect(find.byKey(const ValueKey('anim-preview-fade')), findsOneWidget);
    expect(find.byKey(const ValueKey('anim-preview-slidefade')), findsOneWidget);
    expect(find.byKey(const ValueKey('anim-preview-replay')), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('anim-preview-popin')));
    await tester.pump(const Duration(milliseconds: 100));
    await tester.pumpAndSettle();
  });

  testWidgets('EffectsCard auto-expands single Background blur group on KDE', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ListView(
            children: [
              EffectsCard(
                core: (method, [params = const {}]) async {
                  if (method == 'appearance.effects.get' && params['group'] == null) {
                    return {'groups': ['Background blur']};
                  }
                  if (method == 'appearance.effects.get' && params['group'] == 'Background blur') {
                    return {
                      'group': 'Background blur',
                      'items': [
                        {'key': 'kde:blur:enabled', 'title': 'Blur behind transparent windows', 'kind': 'toggle', 'low': 0.0, 'high': 0.0, 'value': true, 'saved': true},
                        {'key': 'kde:blur:strength', 'title': 'Blur strength', 'kind': 'level', 'low': 1.0, 'high': 15.0, 'value': 12, 'saved': true},
                      ],
                    };
                  }
                  return {};
                },
              ),
            ],
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('effects-group-Background blur')), findsOneWidget);
    expect(find.byKey(const ValueKey('effect-kde:blur:enabled')), findsOneWidget);
    expect(find.byKey(const ValueKey('effect-kde:blur:strength')), findsOneWidget);
  });

  testWidgets('AppsPage shows filter tabs and category grouping cards', (tester) async {
    Future<Map<String, dynamic>> core(String method, [Map<String, dynamic> params = const {}]) async {
      return switch (method) {
        'apps.list' => {
          'desktop': 'kde',
          'apps': [
            {
              'id': 'maprisma',
              'name': 'Maprisma',
              'kind': 'Flutter app',
              'state': 'installed',
              'open': true,
              'bar': {'has': false},
              'sources': {'inputs': []},
              'updates': {'githubNew': 2},
            },
            {
              'id': 'mail',
              'name': 'Maprisma Mail',
              'kind': 'Flutter app',
              'state': 'installed',
              'open': true,
              'bar': {'has': false},
              'sources': {'inputs': []},
              'updates': {},
            },
            {
              'id': 'radio',
              'name': 'Maprisma Radio',
              'kind': 'Flutter app',
              'state': 'not_installed',
              'bar': {'has': false},
              'sources': {'inputs': []},
              'updates': {},
            },
          ],
          'discovered': const <String, dynamic>{},
        },
        'ai.helpers' => {'enabled': false, 'helpers': []},
        'compat.status' => {'findings': [], 'byApp': {}},
        _ => {},
      };
    }
    final jobs = JobsModel(core);
    addTearDown(jobs.dispose);

    await tester.pumpWidget(
      MaterialApp(
        home: AppsPage(core: core, jobs: jobs, checkOnStart: false),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('apps-tab-all')), findsOneWidget);
    expect(find.byKey(const ValueKey('apps-tab-categories')), findsOneWidget);
    expect(find.byKey(const ValueKey('apps-tab-updates')), findsOneWidget);
    expect(find.byKey(const ValueKey('apps-tab-newInstall')), findsOneWidget);
    expect(find.byKey(const ValueKey('apps-tab-installed')), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('apps-tab-categories')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('apps-category-ai')), findsOneWidget);
    expect(find.byKey(const ValueKey('apps-category-office')), findsOneWidget);
    expect(find.byKey(const ValueKey('apps-category-media')), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('apps-tab-updates')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('app-maprisma')), findsOneWidget);
    expect(find.byKey(const ValueKey('app-mail')), findsNothing);

    await tester.tap(find.byKey(const ValueKey('apps-tab-newInstall')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('app-radio')), findsOneWidget);
    expect(find.byKey(const ValueKey('app-maprisma')), findsNothing);
  });

  testWidgets('DisplaysPage on KDE shows display controls alongside KDE System Settings card', (tester) async {
    Future<Map<String, dynamic>> core(String method, [Map<String, dynamic> params = const {}]) async {
      return switch (method) {
        'native.get' => {
          'page': 'displays',
          'name': 'KDE System Settings',
          'links': [
            {'label': 'Displays', 'available': true},
            {'label': 'Night light', 'available': true},
          ],
        },
        'displays.get' => {
          'backend': 'kde',
          'monitors': [
            {
              'name': 'HDMI-A-1',
              'description': 'HDMI-A-1',
              'enabled': true,
              'mode': '3840x2160@60.00',
              'modes': ['3840x2160@60.00', '3840x2160@120.00'],
              'scale': 2.0,
              'transform': 0,
              'vrr': false,
              'position': '0x0',
              'mirror': null,
              'stored': {'vrr': 0, 'position': '0x0'},
            },
          ],
          'scales': [1.0, 1.5, 2.0],
          'positions': ['auto'],
        },
        _ => {},
      };
    }
    final jobs = JobsModel(core);
    addTearDown(jobs.dispose);

    await tester.pumpWidget(
      MaterialApp(
        home: DisplaysPage(core: core),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('display-arrangement-canvas')), findsOneWidget);
    expect(find.byKey(const ValueKey('display-HDMI-A-1')), findsOneWidget);
    expect(find.text('This is set in KDE System Settings'), findsOneWidget);
  });
}
