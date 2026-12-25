import 'dart:convert';
import 'dart:io';

import 'package:maprisma_manager_core/maprisma_manager_core.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

import 'support.dart';

void main() {
  late World w;
  setUp(() => w = World.create());
  tearDown(() => w.dispose());

  String shellFile() => p.join(w.home, '.config/maprisma-shell/shell.json');
  Map<String, dynamic> stored() => jsonDecode(File(shellFile()).readAsStringSync()) as Map<String, dynamic>;

  /// A fake powerprofilesctl: `list` with the profile in $HOME/profile starred, `set` writes it.
  void profiles({String current = 'balanced'}) {
    w.writeFile(p.join(w.home, 'profile'), current);
    w.writeFile(p.join(w.fakeBin, 'powerprofilesctl'), r'''#!/bin/sh
read cur < "$HOME/profile"
case "$1" in
  list)
    for x in performance balanced power-saver; do
      if [ "$x" = "$cur" ]; then echo "* $x:"; else echo "  $x:"; fi
      echo "    CpuDriver:	amd_pstate"
      echo
    done ;;
  set)
    case "$2" in performance|balanced|power-saver) echo "$2" > "$HOME/profile" ;; *) echo "bad" >&2; exit 1 ;; esac ;;
esac
''', mode: '755');
  }

  test('Hyprland: the idle times (defaults without a file) and the profiles', () async {
    profiles(current: 'performance');
    final r = await w.core(desktop: 'Hyprland').call('power.get');
    expect(r['desktop'], 'hyprland');
    expect(r['native'], isNull);
    expect(r['idle'], allOf(containsPair('lock', 180), containsPair('screenOff', 300), containsPair('suspend', 600), containsPair('whilePlaying', false), containsPair('exists', false)));
    expect(r['profiles'], {'available': true, 'list': ['performance', 'balanced', 'power-saver'], 'current': 'performance'});
  });

  test('set_idle keeps the wallpaper and unknown keys, and bad values count as the shell reads them', () async {
    w.writeFile(shellFile(), jsonEncode({'wallpaper': '/w.jpg', 'idle': {'lock': -1, 'screenOff': 120, 'future': 1}, 'other': true}));
    final core = w.core(desktop: 'Hyprland');
    expect((await core.call('power.get'))['idle'], containsPair('lock', 180));
    final r = await core.call('power.set_idle', {'suspend': 0, 'whilePlaying': true});
    expect(r['idle'], allOf(containsPair('suspend', 0), containsPair('screenOff', 120), containsPair('whilePlaying', true)));
    // only the changed keys are written; the shell keeps reading the others as before
    expect(stored(), {
      'wallpaper': '/w.jpg',
      'idle': {'lock': -1, 'screenOff': 120, 'future': 1, 'suspend': 0, 'whilePlaying': true},
      'other': true,
    });
  });

  test('a number with a fraction counts, as the shell reads it, and stays untouched', () async {
    w.writeFile(shellFile(), '{"idle": {"lock": 60.0, "screenOff": 90.4}}');
    final core = w.core(desktop: 'Hyprland');
    expect((await core.call('power.get'))['idle'], allOf(containsPair('lock', 60), containsPair('screenOff', 90)));
    await core.call('power.set_idle', {'whilePlaying': true});
    expect((stored()['idle'] as Map)['lock'], 60.0);
    expect((stored()['idle'] as Map)['screenOff'], 90.4);
  });

  test('set_idle refuses bad values, a broken file and other desktops', () async {
    final core = w.core(desktop: 'Hyprland');
    for (final bad in [{'lock': -5}, {'lock': 1.5}, {'suspend': PowerService.idleMax + 1}, {'whilePlaying': 'yes'}, <String, dynamic>{}]) {
      await expectLater(core.call('power.set_idle', bad), throwsA(isA<RouteError>().having((e) => e.code, 'code', 'bad_params')));
    }
    w.writeFile(shellFile(), '{not json');
    await expectLater(core.call('power.set_idle', {'lock': 60}), throwsA(isA<RouteError>().having((e) => e.code, 'code', 'unreadable')));
    expect(File(shellFile()).readAsStringSync(), '{not json');
    expect((await core.call('power.get'))['idle'], contains('error'));
    await expectLater(w.core(desktop: 'COSMIC').call('power.set_idle', {'lock': 60}), throwsA(isA<RouteError>().having((e) => e.code, 'code', 'unavailable')));
  });

  test('set_profile: only a listed profile, through powerprofilesctl', () async {
    profiles();
    final core = w.core(desktop: 'Hyprland');
    final r = await core.call('power.set_profile', {'profile': 'power-saver'});
    expect((r['profiles'] as Map)['current'], 'power-saver');
    await expectLater(core.call('power.set_profile', {'profile': 'turbo'}), throwsA(isA<RouteError>().having((e) => e.code, 'code', 'bad_params')));
  });

  test('COSMIC and KDE: their own settings app, no idle times, profiles work via powerprofilesctl', () async {
    profiles();
    w.writeFile(p.join(w.fakeBin, 'cosmic-settings'), '#!/bin/sh\n', mode: '755');
    final cosmic = await w.core(desktop: 'COSMIC').call('power.get');
    expect(cosmic['native'], {'name': 'COSMIC Settings', 'available': true});
    expect(cosmic['idle'], isNull);
    expect((cosmic['profiles'] as Map)['available'], isTrue);
    final setRes = await w.core(desktop: 'COSMIC').call('power.set_profile', {'profile': 'balanced'});
    expect((setRes['profiles'] as Map)['current'], 'balanced');
    final kde = await w.core(desktop: 'KDE').call('power.get');
    expect(kde['native'], {'name': 'System Settings', 'available': false});
    expect((kde['profiles'] as Map)['available'], isTrue);
    await expectLater(w.core(desktop: 'KDE').call('power.open_native'), throwsA(isA<RouteError>().having((e) => e.code, 'code', 'unavailable')));
  });

  test('another desktop: profiles only; no powerprofilesctl: none', () async {
    final r = await w.core(desktop: 'sway').call('power.get');
    expect(r['desktop'], 'other');
    expect(r['idle'], isNull);
    expect(r['profiles'], isNull);
  });

  test('jobs keep Hyprland\'s socket name, so a restarted Maprisma Shell reaches Hyprland', () {
    final core = w.core(desktop: 'Hyprland', extra: {'HYPRLAND_INSTANCE_SIGNATURE': 'abc_1_2', 'SECRET_TOKEN': 'x'});
    final env = core.jobs.scriptEnv(findApp('shell')!.components.first);
    expect(env['HYPRLAND_INSTANCE_SIGNATURE'], 'abc_1_2');
    expect(env.containsKey('SECRET_TOKEN'), isFalse);
  });

  test('jobs keep KDE session variables, so restarted apps can open links via xdg-open', () {
    final core = w.core(desktop: 'KDE', extra: {
      'KDE_FULL_SESSION': 'true',
      'KDE_SESSION_VERSION': '6',
      'KDE_SESSION_UID': '1000',
      'KDE_APPLICATIONS_AS_SCOPE': '1',
      'SECRET_TOKEN': 'x',
    });
    final env = core.jobs.scriptEnv(findApp('shell')!.components.first);
    expect(env['KDE_FULL_SESSION'], 'true');
    expect(env['KDE_SESSION_VERSION'], '6');
    expect(env['KDE_SESSION_UID'], '1000');
    expect(env['KDE_APPLICATIONS_AS_SCOPE'], '1');
    expect(env.containsKey('SECRET_TOKEN'), isFalse);
  });
}
