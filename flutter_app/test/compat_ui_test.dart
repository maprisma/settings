import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maprisma_manager/apps_page.dart';
import 'package:maprisma_manager/jobs_model.dart';
import 'package:maprisma_manager/settings_page.dart';

void main() {
  testWidgets('AppsPage distinguishes Update needed (unsolved compat) vs Update (real update) with hover tooltips', (tester) async {
    var dismissed = false;
    Future<Map<String, dynamic>> core(String route, [Map<String, dynamic> params = const {}]) async {
      return switch (route) {
        'apps.list' => {
          'desktop': 'cosmic',
          'apps': [
            {
              'id': 'bluetooth',
              'name': 'Maprisma Bluetooth Monitor',
              'kind': 'rust',
              'state': 'installed',
              'supportedHere': true,
              'versions': {'installed': '0.5.0'},
              'updates': {},
              'bar': {'has': false},
              'sources': {},
              'repos': [],
              'components': [],
            },
            {
              'id': 'wlan',
              'name': 'Maprisma WLAN Monitor',
              'kind': 'rust',
              'state': 'installed',
              'supportedHere': true,
              'versions': {'installed': '0.4.0'},
              'updates': {},
              'bar': {'has': false},
              'sources': {},
              'repos': [],
              'components': [],
            },
            {
              'id': 'theme',
              'name': 'Maprisma Theme',
              'kind': 'flutter',
              'state': 'installed',
              'supportedHere': true,
              'versions': {'installed': '0.9.0'},
              'updates': {
                'releaseNew': {'tag': 'v0.9.1', 'version': '0.9.1', 'installed': '0.9.0', 'installable': true},
              },
              'bar': {'has': false},
              'sources': {},
              'repos': [],
              'components': [],
            },
          ],
          'discovered': {'apps': []},
        },
        'ai.helpers' => {'enabled': false, 'helpers': []},
        'compat.status' => {
          'desktop': 'cosmic',
          'bannerDismissed': dismissed,
          'findings': [
            {
              'key': 'advisory:cosmic-1.12:bluetooth',
              'id': 'cosmic-1.12',
              'app': 'bluetooth',
              'source': 'advisory',
              'status': 'fix_available',
              'fixedIn': '0.6.0',
              'kind': 'fix_available',
              'severity': 'warning',
              'title': 'COSMIC 1.12 applet check',
              'hint': 'COSMIC upgraded to 1.12; update to 0.6.0.',
            },
            {
              'key': 'advisory:cosmic-1.12-note:wlan',
              'id': 'cosmic-1.12-note',
              'app': 'wlan',
              'source': 'advisory',
              'status': 'investigating',
              'kind': 'known_issue',
              'severity': 'warning',
              'title': 'COSMIC 1.12 wireless note',
              'hint': 'Investigating minor issue.',
            },
          ],
          'byApp': {
            'bluetooth': [
              {
                'key': 'advisory:cosmic-1.12:bluetooth',
                'id': 'cosmic-1.12',
                'app': 'bluetooth',
                'source': 'advisory',
                'status': 'fix_available',
                'fixedIn': '0.6.0',
                'kind': 'fix_available',
                'severity': 'warning',
                'title': 'COSMIC 1.12 applet check',
                'hint': 'COSMIC upgraded to 1.12; update to 0.6.0.',
              },
            ],
            'wlan': [
              {
                'key': 'advisory:cosmic-1.12-note:wlan',
                'id': 'cosmic-1.12-note',
                'app': 'wlan',
                'source': 'advisory',
                'status': 'investigating',
                'kind': 'known_issue',
                'severity': 'warning',
                'title': 'COSMIC 1.12 wireless note',
                'hint': 'Investigating minor issue.',
              },
            ],
          },
        },
        'compat.dismiss' => () {
          dismissed = true;
          return {
            'desktop': 'cosmic',
            'bannerDismissed': true,
            'findings': [
              {
                'key': 'advisory:cosmic-1.12:bluetooth',
                'id': 'cosmic-1.12',
                'app': 'bluetooth',
                'kind': 'known_issue',
                'severity': 'warning',
                'title': 'COSMIC 1.12 applet check',
                'hint': 'COSMIC upgraded to 1.12; fix pending.',
              },
            ],
            'byApp': {
              'bluetooth': [
                {
                  'key': 'advisory:cosmic-1.12:bluetooth',
                  'id': 'cosmic-1.12',
                  'app': 'bluetooth',
                  'kind': 'known_issue',
                  'severity': 'warning',
                  'title': 'COSMIC 1.12 applet check',
                  'hint': 'COSMIC upgraded to 1.12; fix pending.',
                },
              ],
            },
          };
        }(),
        _ => {},
      };
    }

    final jobs = JobsModel(core);
    addTearDown(jobs.dispose);

    await tester.pumpWidget(MaterialApp(
      home: AppsPage(core: core, jobs: jobs, checkOnStart: false),
    ));
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('compat-banner')), findsOneWidget);

    // Actionable compatibility issue (fixedIn known) shows "Update needed" pill with descriptive Tooltip.
    final compatPill = find.byKey(const ValueKey('pill-compat-bluetooth'));
    expect(compatPill, findsOneWidget);
    expect(find.descendant(of: compatPill, matching: find.text('Update needed')), findsOneWidget);
    expect(find.byKey(const ValueKey('pill-update-bluetooth')), findsNothing);
    final compatTooltip = tester.widget<Tooltip>(find.ancestor(of: compatPill, matching: find.byType(Tooltip)).first);
    expect(compatTooltip.message, contains('Desktop compatibility issue'));
    expect(compatTooltip.message, contains('COSMIC 1.12 applet check'));

    // Non-breaking advisory with no fix yet shows "Compatibility note" (NOT "Update needed").
    final notePill = find.byKey(const ValueKey('pill-compat-wlan'));
    expect(notePill, findsOneWidget);
    expect(find.descendant(of: notePill, matching: find.text('Compatibility note')), findsOneWidget);
    expect(find.descendant(of: notePill, matching: find.text('Update needed')), findsNothing);

    // Real available update shows "Update available" pill (not "Update needed") with release Tooltip.
    final updatePill = find.byKey(const ValueKey('pill-update-theme'));
    expect(updatePill, findsOneWidget);
    expect(find.descendant(of: updatePill, matching: find.text('Update available')), findsOneWidget);
    expect(find.byKey(const ValueKey('pill-compat-theme')), findsNothing);
    final updateTooltip = tester.widget<Tooltip>(find.ancestor(of: updatePill, matching: find.byType(Tooltip)).first);
    expect(updateTooltip.message, contains('v0.9.1'));

    // Filter to affected apps only.
    await tester.tap(find.byKey(const ValueKey('compat-banner-filter')));
    await tester.pumpAndSettle();
    expect(find.text('Maprisma Bluetooth Monitor'), findsOneWidget);
    expect(find.text('Maprisma Theme'), findsNothing);

    // Dismiss hides banner.
    await tester.tap(find.byKey(const ValueKey('compat-banner-dismiss')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('compat-banner')), findsNothing);
  });

  testWidgets('ManagerSettingsPage exposes background compatibility toggle and Check now', (tester) async {
    final calls = <(String, Map<String, dynamic>)>[];
    Future<Map<String, dynamic>> core(String route, [Map<String, dynamic> params = const {}]) async {
      calls.add((route, params));
      if (route == 'compat.check') return {'findings': []};
      return {};
    }

    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: ManagerSettingsPage(
          core: core,
          languageSetting: 'auto',
          cornersSetting: 'windows',
          screenshotKey: true,
          compatBackground: true,
        ),
      ),
    ));
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('settings-compat-background')), findsOneWidget);
    final checkBtn = find.byKey(const ValueKey('settings-compat-check-now'));
    await tester.ensureVisible(checkBtn);
    await tester.pumpAndSettle();
    await tester.tap(checkBtn);
    await tester.pumpAndSettle();
    expect(calls.any((c) => c.$1 == 'compat.check'), isTrue);
  });
}
