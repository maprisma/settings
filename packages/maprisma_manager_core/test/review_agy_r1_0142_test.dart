// Hostile-input / regression tests for the agy round-1 findings on Maprisma Settings 0.14.2:
// Displays state only changes after a write went through, hyprland.json is read as untrusted
// (no Lua from its keys or strings), and the Hyprland files are never opened through a symlink,
// FIFO or folder.
import 'dart:convert';
import 'dart:io';

import 'package:maprisma_manager_core/maprisma_manager_core.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

import 'fakes.dart';
import 'support.dart';

void main() {
  late World w;
  setUp(() {
    w = World.create();
    fakeHypr(w);
  });
  tearDown(() => w.dispose());

  String hypr(String name) => p.join(w.home, '.config/hypr', name);
  String stateFile() => p.join(w.home, '.config/maprisma-settings/hyprland.json');
  String lua() => File(hypr('hypr-manager.lua')).readAsStringSync();
  Matcher refused() => throwsA(isA<RouteError>().having((e) => e.code, 'code', 'refused'));

  void linkUserFile() {
    Directory(hypr('')).createSync(recursive: true);
    Link(hypr('hypr-user.lua')).createSync(p.join(w.home, 'missing.lua'));
  }

  group('Displays: nothing changes before the write went through', () {
    test('a refused first change leaves nothing pending, and Maprisma Display can still store', () async {
      linkUserFile();
      final core = w.core(desktop: 'Hyprland');
      await expectLater(core.call('displays.set', {'output': 'HDMI-A-1', 'scale': 1.5}), refused());
      final g = await core.call('displays.get');
      expect(g['pending'], isFalse);
      expect(g['canUndo'], isFalse);
      Link(hypr('hypr-user.lua')).deleteSync();
      await core.call('displays.store', {'output': 'HDMI-A-1', 'scale': 1.25});
      expect(lua(), contains('scale = 1.25'));
    });

    test('a refused second change keeps the first one\'s countdown running', () async {
      final core = w.core(desktop: 'Hyprland');
      core.displays.keepFor = const Duration(milliseconds: 400);
      await core.call('displays.set', {'output': 'HDMI-A-1', 'scale': 1.5});
      File(hypr('hypr-user.lua')).deleteSync();
      linkUserFile();
      await expectLater(core.call('displays.set', {'output': 'HDMI-A-1', 'scale': 1.25}), refused());
      expect(lua(), contains('scale = 1.5'));
      Link(hypr('hypr-user.lua')).deleteSync();
      await Future<void>.delayed(const Duration(milliseconds: 900));
      // the first change's countdown went back by itself
      expect(lua(), isNot(contains('HDMI-A-1')));
      expect((await core.call('displays.get'))['pending'], isFalse);
    });

    test('a failed undo keeps the undo (it can be tried again) and the change stays pending', () async {
      final core = w.core(desktop: 'Hyprland');
      await core.call('displays.set', {'output': 'HDMI-A-1', 'scale': 1.5});
      File(hypr('hypr-user.lua')).deleteSync();
      linkUserFile();
      await expectLater(core.call('displays.undo'), refused());
      var g = await core.call('displays.get');
      expect(g['canUndo'], isTrue);
      expect(g['pending'], isTrue);
      Link(hypr('hypr-user.lua')).deleteSync();
      await core.call('displays.undo');
      expect(lua(), isNot(contains('HDMI-A-1')));
      g = await core.call('displays.get');
      expect(g['canUndo'], isFalse);
      expect(g['pending'], isFalse);
    });

    test('a failed automatic go-back is tried again after another countdown', () async {
      final core = w.core(desktop: 'Hyprland');
      core.displays.keepFor = const Duration(milliseconds: 300);
      await core.call('displays.set', {'output': 'HDMI-A-1', 'scale': 1.5});
      File(hypr('hypr-user.lua')).deleteSync();
      linkUserFile();
      await Future<void>.delayed(const Duration(milliseconds: 500));
      expect(lua(), contains('scale = 1.5')); // the go-back was refused
      Link(hypr('hypr-user.lua')).deleteSync();
      await Future<void>.delayed(const Duration(milliseconds: 600));
      expect(lua(), isNot(contains('HDMI-A-1')));
      expect((await core.call('displays.get'))['pending'], isFalse);
    });
  });

  group('hyprland.json is read as untrusted', () {
    void writeState(String json) => w.writeFile(stateFile(), json);

    test('hostile input keys, monitor names, strings and numbers never become Lua code', () async {
      writeState('''{
  "monitors": {
    "HDMI-A-1\\")os.execute(\\"touch /tmp/pwn\\")--": {"mode": "x\\u0001\\")os.execute(\\"id\\")--", "scale": 1e999, "vrr": true},
    "DP-9": "not a map",
    "DP-8": [1, 2]
  },
  "input": {
    "x = os.execute('touch /tmp/pwn') --": 1,
    "touchpad.y = os.exit() --": true,
    "kb_layout": "de\\n\\")os.execute(\\"id\\")--",
    "repeat_rate": 1e999,
    "sensitivity": {"a": 1}
  },
  "animations": {"base": {"windowsIn": {"bezier": "q\\u001b\\")os.execute(\\"id\\")--", "speed": 1e999}}, "windows": {"speed": 0, "enabled": true}}
}''');
      final core = w.core(desktop: 'Hyprland');
      final read = core.displays.hypr.read();
      expect((read['monitors'] as Map).keys, isNot(contains('DP-9')));
      expect((read['monitors'] as Map).keys, isNot(contains('DP-8')));
      expect((read['input'] as Map).keys, unorderedEquals(['kb_layout']));
      // a write of these values: every string is one Lua string, no stray code, no Infinity/NaN
      final text = HyprConfig.lua(read);
      expect(text, isNot(contains('os.execute("')));
      expect(text, isNot(contains('os.exit')));
      expect(text, isNot(contains('touch /tmp/pwn\')')));
      expect(text, isNot(contains('Infinity')));
      expect(text, isNot(contains('NaN')));
      expect(RegExp(r'[\x00-\x08\x0b-\x1f]').hasMatch(text), isFalse);
      // every line with a string has its quotes balanced after removing escaped ones
      for (final line in const LineSplitter().convert(text)) {
        final unescaped = line.replaceAll(r'\\', '').replaceAll(r'\"', '');
        expect('"'.allMatches(unescaped).length.isEven, isTrue, reason: line);
      }
      expect(text, contains(r'output = "HDMI-A-1\")os.execute(\"touch /tmp/pwn\")--"'));
      expect(text, isNot(contains('scale'))); // an infinite number is dropped on read
      expect(text, contains(r'bezier = "q\")os.execute(\"id\")--"')); // control character dropped, quotes escaped
      expect(text, contains('speed = 8, bezier')); // a zero factor counts as 1, an infinite base speed as 8
      // the pages and a change still work on top of such a file
      await core.call('displays.get');
      await core.call('input.get');
      await core.call('animations.get');
      await core.call('displays.set', {'output': 'HDMI-A-1', 'scale': 1.5});
      expect(lua(), contains('output = "HDMI-A-1"'));
      expect(lua(), isNot(contains('touchpad = {')));
    });

    test('a FIFO at hyprland.json reads as nothing stored and a change is refused (never blocks)', () async {
      Directory(p.dirname(stateFile())).createSync(recursive: true);
      expect(Process.runSync('mkfifo', [stateFile()]).exitCode, 0);
      final core = w.core(desktop: 'Hyprland');
      final g = await core.call('displays.get').timeout(const Duration(seconds: 5));
      expect((g['monitors'] as List).first['stored'], isEmpty);
      await expectLater(core.call('input.set', {'key': 'kb_layout', 'value': 'de,us'}).timeout(const Duration(seconds: 5)), refused());
      expect(File(hypr('hypr-manager.lua')).existsSync(), isFalse);
    });

    test('a huge hyprland.json reads as nothing stored', () {
      writeState('{"input": {"kb_layout": "${'a' * (HyprConfig.maxFileBytes + 10)}"}}');
      expect(w.core(desktop: 'Hyprland').displays.hypr.read()['input'], isEmpty);
    });

    test('a folder or FIFO at hypr-user.lua is refused before hyprland.json or hypr-manager.lua is written', () async {
      Directory(hypr('hypr-user.lua')).createSync(recursive: true);
      final core = w.core(desktop: 'Hyprland');
      await expectLater(core.call('input.set', {'key': 'kb_layout', 'value': 'de,us'}), refused());
      expect(File(stateFile()).existsSync(), isFalse);
      expect(File(hypr('hypr-manager.lua')).existsSync(), isFalse);
      Directory(hypr('hypr-user.lua')).deleteSync();
      expect(Process.runSync('mkfifo', [hypr('hypr-user.lua')]).exitCode, 0);
      await expectLater(core.call('input.set', {'key': 'kb_layout', 'value': 'de,us'}).timeout(const Duration(seconds: 5)), refused());
      expect(File(stateFile()).existsSync(), isFalse);
    });

    test('an unreadable (huge) hypr-user.lua is refused before anything is written', () async {
      w.writeFile(hypr('hypr-user.lua'), '-- ${'x' * (HyprConfig.maxFileBytes + 10)}\n');
      await expectLater(w.core(desktop: 'Hyprland').call('input.set', {'key': 'kb_layout', 'value': 'de,us'}), refused());
      expect(File(stateFile()).existsSync(), isFalse);
      expect(File(hypr('hypr-manager.lua')).existsSync(), isFalse);
    });
  });

  group('Animations: the writable check never opens through a symlink', () {
    test('a symlinked hypr-manager.lua counts as not writable and its target is untouched', () async {
      final target = File(p.join(w.home, 'elsewhere.lua'))..writeAsStringSync('-- keep\n');
      final before = target.statSync().modified;
      Directory(hypr('')).createSync(recursive: true);
      Link(hypr('hypr-manager.lua')).createSync(target.path);
      final core = w.core(desktop: 'Hyprland');
      expect((await core.call('animations.get'))['writable'], isFalse);
      await expectLater(core.call('animations.set', {'key': 'enabled', 'value': false}), throwsA(isA<RouteError>()));
      expect(target.readAsStringSync(), '-- keep\n');
      expect(target.statSync().modified, before);
    });
  });
}
