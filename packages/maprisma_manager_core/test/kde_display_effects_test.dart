import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:test/test.dart';

import 'support.dart';

void main() {
  late World w;
  late File logFile;

  setUp(() {
    w = World.create();
    logFile = File(p.join(w.home, 'calls.log'));
  });

  tearDown(() => w.dispose());

  void writeScript(String name, String body) => w.fake(name, 'set -e\n$body');

  test('KDE appearance.effects.get/set/reset manages kwinrc blur and qdbus6', () async {
    final configDir = Directory(p.join(w.home, '.config'))..createSync(recursive: true);
    File(p.join(configDir.path, 'kwinrc')).writeAsStringSync('[Plugins]\nblurEnabled=true\n\n[Effect-blur]\nBlurStrength=11\n');
    writeScript('kwriteconfig6', 'echo "kwriteconfig6 \$*" >> "${logFile.path}"');
    writeScript('qdbus6', '''
echo "qdbus6 \$*" >> "${logFile.path}"
if [ "\$3" = "org.kde.kwin.Effects.isEffectLoaded" ]; then
  echo "true"
  exit 0
fi
''');

    final core = w.core(desktop: 'KDE');
    final groups = await core.call('appearance.effects.get');
    expect(groups['groups'], ['Background blur']);

    final details = await core.call('appearance.effects.get', {'group': 'Background blur'});
    final items = (details['items'] as List).cast<Map>();
    expect(items.length, 2);
    expect(items[0]['key'], 'kde:blur:enabled');
    expect(items[0]['value'], isTrue);
    expect(items[1]['key'], 'kde:blur:strength');
    expect(items[1]['value'], 11);

    await core.call('appearance.effects.set', {'key': 'kde:blur:strength', 'value': 8});
    await core.call('appearance.effects.set', {'key': 'kde:blur:enabled', 'value': false});
    await core.call('appearance.effects.reset', {'key': 'kde:blur:strength'});

    final calls = logFile.readAsStringSync();
    expect(calls, contains('kwriteconfig6 --file kwinrc --group Effect-blur --key BlurStrength 8'));
    expect(calls, contains('kwriteconfig6 --file kwinrc --group Plugins --key blurEnabled false'));
    expect(calls, contains('org.kde.kwin.Effects.unloadEffect blur'));
    expect(calls, contains('kwriteconfig6 --file kwinrc --group Effect-blur --key BlurStrength --delete'));
  });

  test('KDE displays.get/set/keep/undo uses kscreen-doctor', () async {
    final kscreenJson = jsonEncode({
      'outputs': [
        {
          'name': 'HDMI-A-1',
          'connected': true,
          'enabled': true,
          'currentModeId': '1',
          'rotation': 1,
          'scale': 2,
          'vrrPolicy': 0,
          'pos': {'x': 0, 'y': 0},
          'size': {'width': 3840, 'height': 2160},
          'modes': [
            {'id': '1', 'refreshRate': 60, 'size': {'width': 3840, 'height': 2160}},
            {'id': '2', 'refreshRate': 120, 'size': {'width': 3840, 'height': 2160}},
          ],
        },
      ],
    });
    writeScript('kscreen-doctor', '''
if [ "\$1" = "-j" ]; then
  printf '%s\\n' '$kscreenJson'
  exit 0
fi
echo "kscreen-doctor \$*" >> "${logFile.path}"
''');

    final core = w.core(desktop: 'KDE');
    final g = await core.call('displays.get');
    expect(g['backend'], 'kde');
    final monitors = (g['monitors'] as List).cast<Map>();
    expect(monitors.length, 1);
    expect(monitors.first['name'], 'HDMI-A-1');
    expect(monitors.first['mode'], '3840x2160@60.00');
    expect(monitors.first['scale'], 2.0);

    final s = await core.call('displays.set', {'output': 'HDMI-A-1', 'mode': '3840x2160@120.00'});
    expect(s['canUndo'], isTrue);
    await core.call('displays.undo');
    final k = await core.call('displays.keep');
    expect(k['kept'], isFalse);

    final calls = logFile.readAsStringSync();
    expect(calls, contains('kscreen-doctor output.HDMI-A-1.mode.2'));
    expect(calls, contains('output.HDMI-A-1.mode.1'));
  });

  test('KDE displays.set auto-reverts on timeout and preserves flipped rotation', () async {
    final kscreenJson = jsonEncode({
      'outputs': [
        {
          'name': 'DP-1',
          'connected': true,
          'enabled': true,
          'currentModeId': '1',
          'rotation': 16,
          'scale': 1,
          'vrrPolicy': 0,
          'pos': {'x': 0, 'y': 0},
          'size': {'width': 2560, 'height': 1440},
          'modes': [
            {'id': '1', 'refreshRate': 60, 'size': {'width': 2560, 'height': 1440}},
            {'id': '2', 'refreshRate': 144, 'size': {'width': 2560, 'height': 1440}},
          ],
        },
      ],
    });
    writeScript('kscreen-doctor', '''
if [ "\$1" = "-j" ]; then
  printf '%s\\n' '$kscreenJson'
  exit 0
fi
echo "kscreen-doctor \$*" >> "${logFile.path}"
''');

    final core = w.core(desktop: 'KDE');
    core.displays.keepFor = const Duration(milliseconds: 60);
    await core.call('displays.set', {'output': 'DP-1', 'mode': '2560x1440@144.00'});
    await Future<void>.delayed(const Duration(milliseconds: 180));

    final calls = logFile.readAsStringSync();
    expect(calls, contains('output.DP-1.mode.2'));
    expect(calls, contains('output.DP-1.mode.1'));
    expect(calls, contains('output.DP-1.rotation.flipped'));
  });
}
