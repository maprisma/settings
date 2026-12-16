import 'dart:convert';
import 'dart:io';

import 'package:maprisma_manager_core/maprisma_manager_core.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

import 'fakes.dart';
import 'support.dart';

void _fakeBin(World w, String name, String script) {
  final f = File(p.join(w.fakeBin, name))..writeAsStringSync(script);
  chmod(f.path, '755');
}

void main() {
  late World w;
  setUp(() => w = World.create());
  tearDown(() => w.dispose());

  test('KDE Plasma: reads kwinrc borderWidth, writes via kwriteconfig6 and reconfigures KWin', () async {
    final kwinrc = File(p.join(w.home, '.config/kwinrc'))
      ..parent.createSync(recursive: true)
      ..writeAsStringSync('[Script-maprisma-tiling]\nborderWidth=5\n');
    final log = File(p.join(w.home, 'kde.log'));
    _fakeBin(w, 'kwriteconfig6', '#!/bin/sh\necho "kwriteconfig6 \$*" >> "${log.path}"\n');
    _fakeBin(w, 'qdbus6', '#!/bin/sh\necho "qdbus6 \$*" >> "${log.path}"\n');

    final core = w.core(desktop: 'KDE');
    final initial = await core.call('appearance.border.get', {});
    expect(initial['desktop'], 'kde');
    expect(initial['width'], 5);
    expect(initial['overridden'], isTrue);

    kwinrc.writeAsStringSync('[Script-maprisma-tiling]\nborderWidth=1\n');
    final updated = await core.call('appearance.border.set', {'width': 1});
    expect(updated['width'], 1);

    final lines = log.readAsLinesSync();
    expect(lines[0], contains('kwriteconfig6 --file kwinrc --group Script-maprisma-tiling --key borderWidth 1'));
    expect(lines[1], contains('qdbus6 org.kde.KWin /KWin reconfigure'));

    kwinrc.writeAsStringSync('[Script-maprisma-tiling]\nborderWidth=3\n');
    final reset = await core.call('appearance.border.reset', {});
    expect(reset['width'], 3);
    expect(reset['overridden'], isFalse);
  });

  test('COSMIC: reads and writes active_hint for Dark, Light, and Builder', () async {
    final darkHint = File(p.join(w.home, '.config/cosmic/com.system76.CosmicTheme.Dark/v1/active_hint'))
      ..parent.createSync(recursive: true)
      ..writeAsStringSync('4\n');
    final lightHint = File(p.join(w.home, '.config/cosmic/com.system76.CosmicTheme.Light/v1/active_hint'))
      ..parent.createSync(recursive: true)
      ..writeAsStringSync('4\n');
    final darkBuilder = File(p.join(w.home, '.config/cosmic/com.system76.CosmicTheme.Dark.Builder/v1/active_hint'))
      ..parent.createSync(recursive: true)
      ..writeAsStringSync('4\n');

    final core = w.core(desktop: 'COSMIC');
    final initial = await core.call('appearance.border.get', {});
    expect(initial['desktop'], 'cosmic');
    expect(initial['width'], 4);

    final updated = await core.call('appearance.border.set', {'width': 1});
    expect(updated['width'], 1);
    expect(darkHint.readAsStringSync().trim(), '1');
    expect(lightHint.readAsStringSync().trim(), '1');
    expect(darkBuilder.readAsStringSync().trim(), '1');

    final reset = await core.call('appearance.border.reset', {});
    expect(reset['width'], 3);
    expect(darkHint.readAsStringSync().trim(), '3');
  });

  test('Hyprland: reads hyprctl border_size, writes hypr-manager.lua, and resets', () async {
    fakeHypr(w);
    _fakeBin(w, 'hyprctl', '''#!/bin/sh
if [ "\$1" = "getoption" ] && [ "\$2" = "general:border_size" ]; then
  echo '{"option":"general:border_size","int":2,"set":true}'
  exit 0
fi
echo "\$*" >> "${p.join(w.home, 'hyprctl.log')}"
''');

    final core = w.core(desktop: 'Hyprland');
    final initial = await core.call('appearance.border.get', {});
    expect(initial['desktop'], 'hyprland');
    expect(initial['width'], 2);
    expect(initial['overridden'], isFalse);

    final updated = await core.call('appearance.border.set', {'width': 1});
    expect(updated['width'], 1);
    expect(updated['overridden'], isTrue);

    final lua = File(p.join(w.home, '.config/hypr/hypr-manager.lua')).readAsStringSync();
    expect(lua, contains('border_size = 1'));
    final state = jsonDecode(File(p.join(w.home, '.config/maprisma-settings/hyprland.json')).readAsStringSync()) as Map;
    expect(state['border_size'], 1);

    final reset = await core.call('appearance.border.reset', {});
    expect(reset['width'], 2);
    expect(reset['overridden'], isFalse);
    expect(File(p.join(w.home, '.config/hypr/hypr-manager.lua')).readAsStringSync(), isNot(contains('border_size')));
  });

  test('rejects invalid widths and unsupported desktops', () async {
    final other = w.core(desktop: 'Sway');
    await expectLater(
      other.call('appearance.border.get', {}),
      throwsA(isA<RouteError>().having((e) => e.code, 'code', 'unavailable')),
    );

    Directory(p.join(w.home, '.config/cosmic')).createSync(recursive: true);
    final cosmic = w.core(desktop: 'COSMIC');
    for (final bad in [-1, 17, 'wide']) {
      await expectLater(
        cosmic.call('appearance.border.set', {'width': bad}),
        throwsA(isA<RouteError>().having((e) => e.code, 'code', 'bad_request')),
      );
    }
  });
}
