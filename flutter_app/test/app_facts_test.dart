// The list's sections: an app whose bar icon is another app's (barVia) follows that app.
import 'package:flutter_test/flutter_test.dart';
import 'package:maprisma_manager/app_facts.dart';

void main() {
  App app(String id, {String state = 'installed', Map<String, dynamic>? bar, String? via}) => {
    'id': id,
    'name': 'App $id',
    'kind': 'k',
    'state': state,
    'bar': bar ?? {'has': false, 'state': 'none'},
    if (via != null) 'barVia': {'id': via, 'name': 'App $via'},
  };
  List<String> ids(List<App> apps) => [
    for (final (t, l) in sections(apps, 'hyprland')) '$t: ${[for (final a in l) a['id']].join(', ')}',
  ];

  test('a barVia app follows its host in the host\'s section and names it', () {
    final apps = [
      app('maprisma', via: 'control'),
      app('hue', bar: {'has': true, 'state': 'in', 'zone': 'right'}),
      app('control', bar: {'has': true, 'state': 'in', 'zone': 'right'}),
      app('tiling'),
    ];
    expect(ids(apps), [
      'In the bar: hue, control, maprisma',
      'Not in the bar: ',
      'No bar icon: tiling',
      'Not installed: ',
    ]);
    expect(subtitle(apps.first, 'hyprland'), contains('bar icon: App control'));
  });

  test('without its host (not installed or filtered out) it stays under No bar icon', () {
    expect(ids([app('maprisma', via: 'control'), app('control', state: 'notInstalled', bar: {'has': true, 'state': 'out'})])[2],
        'No bar icon: maprisma');
    expect(ids([app('maprisma', via: 'control')])[2], 'No bar icon: maprisma');
  });

  test('Update all: marked apps of this desktop, password first, Settings last; dirty, repair and other desktops left out', () {
    App up(String id, {String kind = 'k', bool here = true, bool dirty = false, bool repair = false, bool differs = true, Map? release}) => {
      ...app(id),
      'kind': kind,
      'supportedHere': here,
      'repair': repair,
      'repos': [{'repo': 'maprisma-$id', 'dirty': dirty}],
      'updates': {'sourceDiffers': differs, 'releaseNew': ?release},
    };
    final plan = updateAllPlan([
      up('settings'),
      up('video'),
      up('narrator', dirty: true),
      up('tiling', here: false),
      up('hue', repair: true),
      up('launcher', differs: false),
      up('theme', differs: false, release: {'tag': 'v0.5.0', 'installable': true}),
      up('maprisma', kind: 'pacman package maprisma-bin'),
      {...up('wlan'), 'state': 'absent'},
    ]);
    expect([for (final s in plan.steps) '${s.app['id']}:${s.kind}'], ['maprisma:update', 'video:update', 'theme:release', 'settings:update']);
    expect(plan.steps[2].options, {'tag': 'v0.5.0'});
    expect([for (final (a, why) in plan.skipped) '${a['id']}: $why'], ['narrator: uncommitted changes in maprisma-narrator', 'hue: needs Repair first']);
  });

  test('non-installable newer release with unknown build still offers Update and joins Update all', () {
    final radio = {
      ...app('radio'),
      'supportedHere': true,
      'repair': false,
      'repos': [{'repo': 'maprisma-radio', 'dirty': false}],
      'updates': {
        'buildUnknown': true,
        'sourceDiffers': null,
        'upstreamNew': 0,
        'githubNew': 0,
        'releaseNew': {'tag': 'v0.9.1', 'version': '0.9.1', 'installed': '0.2.0', 'installable': false},
      },
    };
    expect(updateReasons(radio), isNotEmpty);
    expect(canUpdate(radio), isTrue);
    expect(newerRelease(radio), isNull);
    final plan = updateAllPlan([radio]);
    expect([for (final s in plan.steps) '${s.app['id']}:${s.kind}'], ['radio:update']);
  });

  test('releaseInstallable is false when the latest release has no Linux assets (ready: false)', () {
    final maprisma = {
      ...app('maprisma'),
      'sources': {
        'release': {'tag': 'v2.4.7'},
        'releaseInstall': {'supported': true, 'ready': false},
      },
    };
    expect(releaseInstallable(maprisma), isFalse);
    final ready = {
      ...app('maprisma'),
      'sources': {
        'release': {'tag': 'v2.4.7'},
        'releaseInstall': {'supported': true, 'ready': true},
      },
    };
    expect(releaseInstallable(ready), isTrue);
  });

  test('Update all does not skip repos with only untracked files, but skips tracked changes', () {
    App up(String id, {required bool dirty, required int dirtyTracked, required int untracked}) => {
      ...app(id),
      'supportedHere': true,
      'repair': false,
      'repos': [
        {'repo': 'maprisma-$id', 'dirty': dirty, 'dirtyTracked': dirtyTracked, 'untracked': untracked},
      ],
      'updates': {'sourceDiffers': true, 'upstreamNew': 1},
    };
    final plan = updateAllPlan([
      up('wlan', dirty: true, dirtyTracked: 0, untracked: 3),
      up('hue', dirty: true, dirtyTracked: 1, untracked: 0),
    ]);
    expect([for (final s in plan.steps) '${s.app['id']}:${s.kind}'], ['wlan:update']);
    expect([for (final (a, why) in plan.skipped) '${a['id']}: $why'], ['hue: uncommitted changes in maprisma-hue']);
  });
}
