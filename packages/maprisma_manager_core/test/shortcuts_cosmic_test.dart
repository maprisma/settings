import 'dart:io';

import 'package:maprisma_manager_core/maprisma_manager_core.dart';
import 'package:maprisma_manager_core/src/shortcuts_cosmic.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

import 'support.dart';

const _defaults = '''{
    (modifiers: [Super], key: "Escape"): System(LockScreen),
    (modifiers: [Super], key: "q"): Close,
    (modifiers: [Super], key: "Left"): Focus(Left),
    (modifiers: [Super, Shift], key: "3"): MoveToWorkspace(3),
    (modifiers: [Super], key: "t"): System(Terminal),
    (modifiers: [Super], key: "b"): System(WebBrowser),
    (modifiers: [Super]): System(Launcher),
    (modifiers: [], key: "Print"): System(Screenshot),
}
''';

const _systemActions = '''{
    /// Locks the screen
    LockScreen: "loginctl lock-session",
    /// Opens the system default terminal
    Terminal: "cosmic-term",
    /// Takes a screenshot
    Screenshot: "cosmic-screenshot",
    /// Opens the system default web browser
    WebBrowser: "xdg-open http://",
}
''';

const _custom = '''{
    // Workspaces
    (modifiers: [Super], key: "0"): Workspace(10),
    (modifiers: [Super], key: "b"): Disable,

    // Window state
    (modifiers: [Super], key: "w"): Close,
    (modifiers: [Super, Shift], key: "Return", description: Some("Google Chrome (Maprisma Launcher)")): Spawn("/usr/bin/google-chrome-stable"),
    (modifiers: [Super], key: "c", description: Some("Copy")): Spawn("clip-key copy"),
}
''';

void main() {
  late World w;
  late Ctx ctx;
  late String customPath;
  late List<List<String>> started;

  CosmicShortcuts backend() => CosmicShortcuts(ctx, startDetached: (exe, [args = const []]) async {
        started.add([exe, ...args]);
        return true;
      });

  setUp(() {
    w = World.create();
    final env = w.env();
    ctx = Ctx(paths: Paths.fromEnvironment(env), environment: env);
    final sys = p.join(w.root, 'usr/share/cosmic/com.system76.CosmicSettings.Shortcuts/v1');
    w.writeFile(p.join(sys, 'defaults'), _defaults);
    w.writeFile(p.join(sys, 'system_actions'), _systemActions);
    customPath = p.join(w.home, '.config/cosmic/com.system76.CosmicSettings.Shortcuts/v1/custom');
    started = [];
  });
  tearDown(() => w.dispose());

  Map<String, dynamic> byCombo(List<Map<String, dynamic>> items, List<String> mods, String key) {
    final id = shortcutComboId(makeShortcutCombo(mods, key)!);
    return items.firstWhere((i) => shortcutComboId(i['combo'] as Map<String, dynamic>) == id);
  }

  bool has(List<Map<String, dynamic>> items, List<String> mods, String key) {
    final id = shortcutComboId(makeShortcutCombo(mods, key, allowMouse: true)!);
    return items.any((i) => shortcutComboId(i['combo'] as Map<String, dynamic>) == id);
  }

  test('read merges defaults and custom, hides Disable, modifier-only and ours', () async {
    w.writeFile(customPath, _custom.replaceFirst('{\n',
        '{\n    (modifiers: [Super], key: "x", description: Some("Mine (Maprisma Settings)")): Spawn("mine"),\n'));
    final items = await backend().read();

    final lock = byCombo(items, ['SUPER'], 'Escape');
    expect(lock['description'], 'Lock screen');
    expect(lock['action_kind'], 'native');
    expect(lock['action_value'], 'System(LockScreen)');
    expect(lock['origin'], 'cosmic');
    expect(lock['source_label'], 'COSMIC');

    expect(byCombo(items, ['SUPER'], 'Q')['description'], 'Close window');
    expect(byCombo(items, ['SUPER'], 'Left')['description'], 'Focus on left window');
    expect(byCombo(items, ['SUPER', 'SHIFT'], '3')['description'], 'Move window to workspace 3');
    expect(byCombo(items, [], 'Print')['description'], 'Take a screenshot');

    final ws = byCombo(items, ['SUPER'], '0');
    expect(ws['origin'], 'user');
    expect(ws['source_label'], 'Custom');
    expect(ws['action_value'], 'Workspace(10)');
    expect(ws['description'], 'Go to workspace 10');

    final chrome = byCombo(items, ['SUPER', 'SHIFT'], 'Return');
    expect(chrome['source_label'], 'Maprisma Launcher');
    expect(chrome['description'], 'Google Chrome');
    expect(chrome['action_kind'], 'command');
    expect(chrome['action_value'], '/usr/bin/google-chrome-stable');

    expect(byCombo(items, ['SUPER'], 'C')['description'], 'Copy');
    expect(has(items, ['SUPER'], 'B'), isFalse, reason: 'Disabled in custom');
    expect(has(items, ['SUPER'], 'X'), isFalse, reason: 'ours');
    expect(items.where((i) => '${i['action_value']}' == 'System(Launcher)'), isEmpty, reason: 'no key');
  });

  test('apply writes add/override/disable, keeps the rest byte for byte, is idempotent and undoes', () async {
    w.writeFile(customPath, _custom);
    final b = backend();
    final state = {
      'custom': [
        {'mods': ['SUPER', 'ALT'], 'key': 'N', 'description': 'Notes', 'action_kind': 'command', 'action_value': 'notes "x"'},
        {'mods': ['SUPER'], 'key': 'E', 'description': 'Editor', 'action_kind': 'launch', 'action_value': '/usr/share/applications/org.gnome.TextEditor.desktop'},
      ],
      'overrides': [
        {'orig_mods': ['SUPER'], 'orig_key': 'Q', 'mods': ['SUPER', 'SHIFT'], 'key': 'Q', 'description': 'Close window', 'action_kind': 'native', 'action_value': 'Close'},
      ],
      'disabled': [
        {'mods': [], 'key': 'Print', 'description': 'Take a screenshot'},
      ],
    };
    await b.apply(state);
    final text = File(customPath).readAsStringSync();
    expect(text, contains('(modifiers: [Super, Alt], key: "n", description: Some("Notes (Maprisma Settings)")): Spawn("notes \\"x\\""),'));
    expect(text, contains('Spawn("gtk-launch -- \'org.gnome.TextEditor.desktop\'")'));
    expect(text, contains('(modifiers: [Super, Shift], key: "q", description: Some("Close window (Maprisma Settings)")): Close,'));
    expect(text, contains('(modifiers: [Super], key: "q", description: Some("Moved: Close window (Maprisma Settings)")): Disable,'));
    expect(text, contains('(modifiers: [], key: "Print", description: Some("Disabled: Take a screenshot (Maprisma Settings)")): Disable,'));
    // The user's part follows ours unchanged.
    expect(text.endsWith(_custom.substring(1)), isTrue);

    // Read sees the desktop without ours: the moved and disabled defaults are still there.
    final items = await b.read();
    expect(has(items, ['SUPER'], 'Q'), isTrue);
    expect(has(items, [], 'Print'), isTrue);
    expect(has(items, ['SUPER', 'ALT'], 'N'), isFalse);

    await b.apply(state);
    expect(File(customPath).readAsStringSync(), text, reason: 'idempotent');

    await b.apply(const {'custom': [], 'overrides': [], 'disabled': []});
    expect(File(customPath).readAsStringSync(), _custom);
  });

  test('ours shadows a user entry on the same keys; it comes back when ours goes', () async {
    // The shadowed entries sit at the end of the map, one without a comma, and one in a gap-less line.
    const original = '{\n    (modifiers: [Super], key: "w"): Close,\n    /* keep */ (modifiers: [Super], key: "c", description: Some("Copy")): Spawn("clip-key copy"),(modifiers: [Super], key: "v"): Spawn(\n        "paste"\n    )\n}';
    w.writeFile(customPath, original);
    final b = backend();
    final state = {
      'custom': [
        {'mods': ['SUPER'], 'key': 'C', 'description': 'Calc', 'action_kind': 'command', 'action_value': 'calc'},
        {'mods': ['SUPER'], 'key': 'V', 'description': 'Vol', 'action_kind': 'native', 'action_value': 'System(VolumeRaise)'},
      ],
      'overrides': [],
      'disabled': [
        {'mods': ['SUPER'], 'key': 'W', 'description': 'Close window'},
      ],
    };
    await b.apply(state);
    final text = File(customPath).readAsStringSync();
    expect(text, contains('$cosmicShadowMarker: (modifiers: [Super], key: "w"): Close,'));
    expect(text, contains('$cosmicShadowMarker-nl: (modifiers: [Super], key: "c", description: Some("Copy")): Spawn("clip-key copy"),\n'));
    expect(text, contains('$cosmicShadowMarker-json: '));
    expect(text, isNot(contains('\n        "paste"')));
    // Exactly one live entry per key: ours.
    final items = await b.read();
    expect(byCombo(items, ['SUPER'], 'C')['description'], 'Copy', reason: 'read shows the user part without ours');

    await b.apply(state);
    expect(File(customPath).readAsStringSync(), text, reason: 'idempotent');

    await b.apply({'custom': [state['custom']!.first], 'overrides': [], 'disabled': []});
    final partly = File(customPath).readAsStringSync();
    expect(partly, contains('(modifiers: [Super], key: "w"): Close,\n'));
    expect(partly, isNot(contains('$cosmicShadowMarker: (modifiers: [Super], key: "w")')));
    expect(partly, contains('$cosmicShadowMarker-nl: (modifiers: [Super], key: "c"'));

    await b.apply(const {'custom': [], 'overrides': [], 'disabled': []});
    expect(File(customPath).readAsStringSync(), original);
  });

  test('a restored entry the user bound again meanwhile is dropped, not duplicated', () async {
    w.writeFile(customPath, '{\n    (modifiers: [Super], key: "w"): Close,\n}\n');
    final b = backend();
    final ours = {
      'custom': [
        {'mods': ['SUPER'], 'key': 'W', 'description': 'Web', 'action_kind': 'command', 'action_value': 'web'},
      ],
      'overrides': [],
      'disabled': [],
    };
    await b.apply(ours);
    // The user binds Super+W again by hand while ours is there.
    final edited = File(customPath).readAsStringSync().replaceFirst('\n}', '\n    (modifiers: [Super], key: "w"): Maximize,\n}');
    File(customPath).writeAsStringSync(edited);
    await b.apply(const {'custom': [], 'overrides': [], 'disabled': []});
    final back = File(customPath).readAsStringSync();
    expect(RegExp('key: "w"').allMatches(back).length, 1);
    expect(back, contains('Maximize'));
  });

  test('no file and nothing to write: no file; missing file is created for ours', () async {
    final b = backend();
    await b.apply(const {'custom': [], 'overrides': [], 'disabled': []});
    expect(File(customPath).existsSync(), isFalse);
    await b.apply({
      'custom': [],
      'overrides': [],
      'disabled': [
        {'mods': ['SUPER'], 'key': 'T', 'description': 'Open terminal'},
      ],
    });
    expect(File(customPath).readAsStringSync(),
        '{\n    (modifiers: [Super], key: "t", description: Some("Disabled: Open terminal (Maprisma Settings)")): Disable,\n}\n');
    expect(has(await b.read(), ['SUPER'], 'T'), isTrue);
  });

  test('refuses a symlink and a file it cannot parse, writing nothing', () async {
    final b = backend();
    final state = {
      'custom': [
        {'mods': ['SUPER'], 'key': 'N', 'description': 'n', 'action_kind': 'command', 'action_value': 'n'},
      ],
      'overrides': [],
      'disabled': [],
    };
    w.writeFile(customPath, '{\n    (modifiers: [Super], key: "w"): Close\n    (modifiers: [Super], key: "x"): Close,\n}\n');
    await expectLater(b.apply(state), throwsA(isA<RouteError>()));
    expect(File(customPath).readAsStringSync(), contains('Close\n    (mod'));
    await expectLater(b.read(), throwsA(isA<RouteError>()));

    File(customPath).deleteSync();
    final target = p.join(w.home, 'elsewhere');
    w.writeFile(target, '{\n}\n');
    Link(customPath).createSync(target);
    await expectLater(b.apply(state), throwsA(isA<RouteError>().having((e) => e.code, 'code', 'refused')));
    expect(File(target).readAsStringSync(), '{\n}\n');
  });

  test('validNative is strict', () {
    final b = backend();
    for (final ok in ['Close', 'Focus(Left)', 'System(LockScreen)', 'Workspace(3)', 'Name(Arg, 3)', 'Resizing(Outwards)']) {
      expect(b.validNative(ok), isTrue, reason: ok);
    }
    for (final bad in [
      '',
      'close',
      'Spawn("x")',
      'Spawn(x)',
      'Disable',
      'Focus(Left))',
      'Focus("Left")',
      'Focus(Left)\nClose',
      'Focus(Left), Close',
      'System(Lock Screen)',
      'Focus()',
    ]) {
      expect(b.validNative(bad), isFalse, reason: bad);
    }
  });

  test('test runs commands, launches and System actions detached; other native actions are refused', () async {
    final b = backend();
    await b.test('command', 'echo hi');
    expect(started.last.sublist(1), ['-c', 'echo hi']);
    await b.test('native', 'System(LockScreen)');
    expect(started.last.last, 'loginctl lock-session');
    await b.test('launch', '/usr/share/applications/foo.desktop');
    expect(started.last.last, "gtk-launch -- 'foo.desktop'");
    await expectLater(b.test('native', 'Focus(Left)'), throwsA(isA<RouteError>().having((e) => e.code, 'code', 'unavailable')));
    expect(await b.capture(true), isFalse);
  });

  test('builtin actions are native, valid and in known categories', () {
    final b = backend();
    final actions = b.builtinActions();
    expect(actions.length, greaterThan(30));
    for (final a in actions) {
      expect(b.validNative(a['value']!), isTrue, reason: a['value']);
      expect(editableShortcutCategories, contains(a['category']));
      expect(a['label'], isNotEmpty);
    }
    expect(actions.firstWhere((a) => a['value'] == 'System(LockScreen)')['label'], 'Lock screen');
    expect(actions.firstWhere((a) => a['value'] == 'Focus(Left)')['label'], 'Focus on left window');
  });

  test('ShortcutsService on COSMIC: add and disable go to custom, get lists them once', () async {
    w.writeFile(customPath, _custom);
    final svc = ShortcutsService(ctx, (exe, [args = const []]) async => true, nativeFor: (c) => backend());
    await svc.add({'mods': ['SUPER', 'ALT'], 'key': 'N', 'description': 'Notes', 'action_kind': 'command', 'action_value': 'notes'});
    await svc.disable({'mods': ['SUPER'], 'key': 'Escape'});
    final text = File(customPath).readAsStringSync();
    expect(text, contains('key: "n", description: Some("Notes (Maprisma Settings)")): Spawn("notes")'));
    expect(text, contains('key: "Escape", description: Some("Disabled: '));
    final got = await svc.get();
    final items = (got['items'] as List).cast<Map<String, dynamic>>();
    expect(items.where((i) => i['description'] == 'Notes').length, 1);
    final esc = items.where((i) => shortcutComboId(i['combo'] as Map<String, dynamic>) == shortcutComboId(makeShortcutCombo(['SUPER'], 'Escape')!));
    expect(esc.map((i) => i['entry_type']), ['disabled']);
  });

  test('probe: the real COSMIC files on this machine parse (read only)', () async {
    const real = '/usr/share/cosmic/com.system76.CosmicSettings.Shortcuts/v1/defaults';
    if (!File(real).existsSync()) return;
    final home = Platform.environment['HOME']!;
    final b = CosmicShortcuts(ctx,
        defaultsFile: real,
        systemActionsFile: '/usr/share/cosmic/com.system76.CosmicSettings.Shortcuts/v1/system_actions',
        customFile: p.join(home, '.config/cosmic/com.system76.CosmicSettings.Shortcuts/v1/custom'),
        userSystemActionsFile: p.join(home, '.config/cosmic/com.system76.CosmicSettings.Shortcuts/v1/system_actions'));
    final items = await b.read();
    expect(items, isNotEmpty);
    final bySource = <String, int>{};
    for (final i in items) {
      bySource['${i['source_label']}'] = (bySource['${i['source_label']}'] ?? 0) + 1;
    }
    // ignore: avoid_print
    print('real COSMIC shortcuts: ${items.length} $bySource');
    for (final i in items.take(4)) {
      // ignore: avoid_print
      print('  ${shortcutComboLabel(i['combo'] as Map<String, dynamic>)} -> ${i['description']} [${i['action_kind']} ${i['action_value']}] ${i['source_label']}');
    }
    for (final i in items.where((i) => i['source_label'] == 'Maprisma Launcher').take(2)) {
      // ignore: avoid_print
      print('  ${shortcutComboLabel(i['combo'] as Map<String, dynamic>)} -> ${i['description']} [${i['action_kind']} ${i['action_value']}] ${i['source_label']}');
    }
    // In memory only: the real file survives a round trip through our rewrite byte for byte.
    final customFile = File(b.customFile);
    if (!customFile.existsSync()) return;
    final realText = customFile.readAsStringSync();
    const empty = {'custom': [], 'overrides': [], 'disabled': []};
    expect(b.render(realText, empty), realText);
    final withOurs = b.render(realText, {
      'custom': [
        {'mods': ['SUPER'], 'key': 'C', 'description': 'Calc', 'action_kind': 'command', 'action_value': 'calc'},
      ],
      'overrides': [],
      'disabled': [
        {'mods': ['SUPER'], 'key': 'W', 'description': 'Close'},
      ],
    });
    expect(withOurs, contains(cosmicShadowMarker));
    expect(b.render(withOurs, empty), realText);
    expect(customFile.readAsStringSync(), realText, reason: 'never written');
  });
}
