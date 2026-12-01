// Hostile-input / regression tests for the open Lows of the agy reviews (2026-12-01), fixed in
// Maprisma Settings 0.14.2.
import 'dart:async';
import 'dart:io';

import 'package:maprisma_manager_core/maprisma_manager_core.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

import 'fakes.dart';
import 'support.dart';

void _fakeShortcutsHyprctl(World w) {
  w.fake('hyprctl', r'''
case "$1" in
  binds) echo "" ;;
  configerrors) ;;
  reload) echo ok ;;
  *) exit 0 ;;
esac
''');
}

void main() {
  tearDown(() => configureLanguage('en'));

  group('ipc values', () {
    test('a segment starting with "-" is refused (never an omarchy-shell option)', () {
      for (final e in [
        '{ ipc = "-q.toggle" }',
        '{ ipc = "shell.-q" }',
        '{ ipc = "a.-b.c" }',
        '{ ipc = "_x.toggle" }',
      ]) {
        expect(isSafeOmarchyExpr(e), isFalse, reason: e);
        expect(omarchyTableAction(e), isNotNull, reason: e); // the shape parses; the value is what fails
      }
      for (final e in ['{ ipc = "notifications.dismissAll" }', '{ ipc = "omarchy.dock.apps" }', '{ ipc = "a-b.c_d" }']) {
        expect(isSafeOmarchyExpr(e), isTrue, reason: e);
      }
    });

    test('a rendered bind never lowers such a value into a command (a safe one still is)', () {
      final w = World.create();
      addTearDown(w.dispose);
      final svc = w.core(desktop: 'Hyprland').shortcuts;
      Map<String, dynamic> bind(String id, String key, String value) => {
            'id': id,
            'mods': ['SUPER'],
            'key': key,
            'then': 'O',
            'description': id,
            'action_kind': 'omarchy_expr',
            'action_value': value,
          };
      final lua = svc.renderLua({
        'custom': [bind('ok', 'U', '{ ipc = "notifications.dismissAll" }'), bind('bad', 'I', '{ ipc = "-q.toggle" }')],
      });
      expect(lua, contains("omarchy-shell 'notifications' 'dismissAll'"));
      expect(lua, isNot(contains("'-q'")));
      expect(lua, isNot(contains('-q.toggle')));
    });
  });

  group('numeric for-loops near the largest integer', () {
    const maxInt = 9223372036854775807;

    test('a loop starting within 40 of the largest integer does not wrap around', () {
      final text = 'for i = ${maxInt - 5}, $maxInt do\n'
          '  create_bind("SUPER + " .. i, hl.dsp.exec_cmd("x"))\n'
          'end\n';
      final sw = Stopwatch()..start();
      final binds = parseHelperLuaBindings(text, 'binds.lua', const {});
      expect(sw.elapsed, lessThan(const Duration(seconds: 5)));
      // six iterations at most (max-5 … max), none from a wrapped negative counter
      expect(binds.length, lessThanOrEqualTo(6));
      for (final b in binds) {
        expect('$b', isNot(contains('-9223372036854775808')));
      }
    });

    test('a single-iteration loop at the largest integer runs once', () {
      final text = 'for i = $maxInt, $maxInt do\n'
          '  create_bind("SUPER + " .. i, hl.dsp.exec_cmd("x"))\n'
          'end\n';
      expect(parseHelperLuaBindings(text, 'binds.lua', const {}).length, lessThanOrEqualTo(1));
    });

    test('ordinary loops still expand (1..3, capped at 40)', () {
      const small = 'for i = 1, 3 do\n  create_bind("SUPER + " .. i, hl.dsp.exec_cmd("x"))\nend\n';
      expect(parseHelperLuaBindings(small, 'binds.lua', const {}).length, 3);
      const big = 'for i = 1, 1000 do\n  create_bind("SUPER + " .. i, hl.dsp.exec_cmd("x"))\nend\n';
      expect(parseHelperLuaBindings(big, 'binds.lua', const {}).length, 40);
    });
  });

  group('ApplicationsService reads .desktop files capped', () {
    late World w;
    setUp(() => w = World.create());
    tearDown(() => w.dispose());

    ApplicationsService svc() => ApplicationsService(Ctx(paths: w.paths, environment: w.env(desktop: 'Hyprland', extra: {'XDG_DATA_DIRS': p.join(w.home, 'none')})));

    test('a huge .desktop file and a FIFO named *.desktop are skipped, not read', () {
      final apps = p.join(w.home, '.local/share/applications');
      w.writeFile(p.join(apps, 'good.desktop'), '[Desktop Entry]\nType=Application\nName=Good\nExec=good\n');
      w.writeFile(p.join(apps, 'huge.desktop'), '[Desktop Entry]\nType=Application\nName=Huge\nExec=huge\n${'#' * (maxDesktopFileBytes + 10)}\n');
      expect(Process.runSync('mkfifo', [p.join(apps, 'fifo.desktop')]).exitCode, 0);
      final sw = Stopwatch()..start();
      final ids = svc().installedApps().keys;
      expect(sw.elapsed, lessThan(const Duration(seconds: 5)));
      expect(ids, contains('good.desktop'));
      expect(ids, isNot(contains('huge.desktop')));
      expect(ids, isNot(contains('fifo.desktop')));
    });

    test('autostart entries: a FIFO and a huge file do not stall the list; toggling a huge one is refused', () {
      final auto = w.paths.autostart;
      w.writeFile(p.join(auto, 'ok.desktop'), '[Desktop Entry]\nType=Application\nName=Ok\nExec=ok\n');
      w.writeFile(p.join(auto, 'huge.desktop'), '[Desktop Entry]\nName=Huge\n${'#' * (maxDesktopFileBytes + 10)}\n');
      expect(Process.runSync('mkfifo', [p.join(auto, 'fifo.desktop')]).exitCode, 0);
      final s = svc();
      final files = [for (final e in (s.autostart()['entries'] as List).cast<Map<String, dynamic>>()) e['file']];
      expect(files, ['ok.desktop']);
      expect(() => s.setAutostart({'file': 'huge.desktop', 'on': false}), throwsA(isA<RouteError>()));
      expect(() => s.setAutostart({'file': 'fifo.desktop', 'on': false}), throwsA(isA<RouteError>()));
    });

    test('readTextCapped: limit, invalid UTF-8 and missing files read as null', () {
      final f = File(p.join(w.home, 'x.txt'))..writeAsStringSync('abc');
      expect(readTextCapped(f, maxBytes: 3), 'abc');
      expect(readTextCapped(f, maxBytes: 2), isNull);
      File(p.join(w.home, 'bad.txt')).writeAsBytesSync([0xff, 0xfe]);
      expect(readTextCapped(File(p.join(w.home, 'bad.txt'))), isNull);
      expect(readTextCapped(File(p.join(w.home, 'missing'))), isNull);
    });
  });

  group('the state lock file', () {
    late World w;
    setUp(() {
      w = World.create();
      _fakeShortcutsHyprctl(w);
      w.writeFile(p.join(w.home, '.config/hypr/hyprland.lua'), '-- main\n');
    });
    tearDown(() => w.dispose());

    Map<String, dynamic> add() => {'mods': ['SUPER', 'SHIFT'], 'key': 'X', 'description': 'x', 'action_kind': 'command', 'action_value': 'echo hi'};

    test('a symlinked lock file is refused (its target is neither created nor opened)', () async {
      Directory(w.paths.managerState).createSync(recursive: true);
      final target = p.join(w.home, 'elsewhere', 'lock-target');
      Link(p.join(w.paths.managerState, 'lock')).createSync(target);
      await expectLater(w.core(desktop: 'Hyprland').call('shortcuts.add', add()),
          throwsA(isA<RouteError>().having((e) => e.code, 'code', 'refused')));
      expect(File(target).existsSync(), isFalse);
      expect(Directory(p.dirname(target)).existsSync(), isFalse);
    });

    test('a FIFO lock file is refused instead of blocking every change', () async {
      Directory(w.paths.managerState).createSync(recursive: true);
      expect(Process.runSync('mkfifo', [p.join(w.paths.managerState, 'lock')]).exitCode, 0);
      await expectLater(
        w.core(desktop: 'Hyprland').call('shortcuts.add', add()).timeout(const Duration(seconds: 5)),
        throwsA(isA<RouteError>().having((e) => e.code, 'code', 'refused')),
      );
    });

    test('a refused lock does not wedge the queue: the next change runs once the lock is a file again', () async {
      Directory(w.paths.managerState).createSync(recursive: true);
      final link = Link(p.join(w.paths.managerState, 'lock'))..createSync(p.join(w.home, 'nowhere'));
      final core = w.core(desktop: 'Hyprland');
      await expectLater(core.call('shortcuts.add', add()), throwsA(isA<RouteError>()));
      link.deleteSync();
      await core.call('shortcuts.add', add());
      expect(File(p.join(w.paths.managerState, 'lock')).statSync().type, FileSystemEntityType.file);
    });
  });

  group('HyprConfig (displays, input, animations)', () {
    late World w;
    setUp(() {
      w = World.create();
      fakeHypr(w);
    });
    tearDown(() => w.dispose());

    String hypr(String name) => p.join(w.home, '.config/hypr', name);
    String stateFile() => p.join(w.home, '.config/maprisma-settings/hyprland.json');

    for (final which in ['hypr-manager.lua', 'hypr-user.lua', 'hyprland.json']) {
      test('a symlinked $which is refused and nothing is written through it', () async {
        final target = File(p.join(w.home, 'elsewhere-$which'))..writeAsStringSync('-- keep\n');
        final path = which == 'hyprland.json' ? stateFile() : hypr(which);
        Directory(p.dirname(path)).createSync(recursive: true);
        Link(path).createSync(target.path);
        final core = w.core(desktop: 'Hyprland');
        await expectLater(core.call('input.set', {'key': 'kb_layout', 'value': 'de,us'}),
            throwsA(isA<RouteError>().having((e) => e.code, 'code', 'refused')));
        expect(target.readAsStringSync(), '-- keep\n');
        expect(FileSystemEntity.isLinkSync(path), isTrue);
        // checked before any write: none of our other files appeared either
        for (final other in [stateFile(), hypr('hypr-manager.lua'), hypr('hypr-user.lua')]) {
          if (other != path) expect(FileSystemEntity.typeSync(other, followLinks: false), FileSystemEntityType.notFound, reason: other);
        }
      });
    }

    test('a dangling hypr-user.lua link is refused too', () async {
      Directory(hypr('')).createSync(recursive: true);
      Link(hypr('hypr-user.lua')).createSync(p.join(w.home, 'missing.lua'));
      await expectLater(w.core(desktop: 'Hyprland').call('displays.set', {'output': 'HDMI-A-1', 'scale': 1.5}),
          throwsA(isA<RouteError>().having((e) => e.code, 'code', 'refused')));
      expect(File(p.join(w.home, 'missing.lua')).existsSync(), isFalse);
    });

    test('input, displays and animations writes wait for the shared state lock (the one Shortcuts takes)', () async {
      final core = w.core(desktop: 'Hyprland');
      final release = Completer<void>();
      final held = Completer<void>();
      final holder = withStateLock(w.paths, () async {
        held.complete();
        await release.future;
      });
      await held.future;
      var done = false;
      final change = core.call('input.set', {'key': 'kb_layout', 'value': 'de,us'}).then((r) {
        done = true;
        return r;
      });
      await Future<void>.delayed(const Duration(milliseconds: 300));
      expect(done, isFalse);
      expect(File(hypr('hypr-manager.lua')).existsSync(), isFalse);
      release.complete();
      await holder;
      await change;
      expect(File(hypr('hypr-manager.lua')).readAsStringSync(), contains('kb_layout = "de,us"'));
    });

    test('a store from another process waits for the lock held across processes', () async {
      // the lock is a POSIX record lock (fcntl, as Dart's lockSync takes it): another process holds it
      final lock = p.join(w.paths.managerState, 'lock');
      Directory(w.paths.managerState).createSync(recursive: true);
      final holder = await Process.start('/usr/bin/python3', [
        '-I',
        '-c',
        'import fcntl, sys, time\nf = open(sys.argv[1], "a")\nfcntl.lockf(f, fcntl.LOCK_EX)\nprint("locked", flush=True)\ntime.sleep(1)',
        lock,
      ]);
      await holder.stdout.first;
      final sw = Stopwatch()..start();
      await w.core(desktop: 'Hyprland').call('displays.store', {'output': 'HDMI-A-1', 'scale': 1.5});
      expect(sw.elapsed, greaterThan(const Duration(milliseconds: 500)));
      await holder.exitCode;
    });
  });
}
